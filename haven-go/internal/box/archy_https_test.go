package box

import (
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"testing"
)

// visit sends one request as Archy's gate would and follows nothing.
func (b *archyBox) visit(method, path, host string, h http.Header) (*http.Response, string) {
	b.t.Helper()
	req, _ := http.NewRequest(method, b.base+path, nil)
	req.Host = host
	for k, v := range h {
		req.Header[k] = v
	}
	resp, err := http.DefaultTransport.RoundTrip(req)
	if err != nil {
		b.t.Fatal(err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	return resp, string(body)
}

func TestArchySetupVisitsGoToHTTPS(t *testing.T) {
	b := newArchyBox(t)
	for _, claimed := range []bool{false, true} {
		if claimed {
			b.claim()
		}
		for _, host := range []string{"192.168.1.20:18185", "archy.local:18185", "[fd00::1]:18185"} {
			for _, path := range []string{"/", "/setup"} {
				for _, method := range []string{"GET", "HEAD"} {
					// What the gate only passes on must not count.
					resp, _ := b.visit(method, path, host, http.Header{"X-Forwarded-Proto": {"http"},
						"X-Forwarded-Host": {"evil.example"}, "Forwarded": {"proto=https;host=evil.example"}})
					if got := resp.Header.Get("Location"); resp.StatusCode != 302 || got != "https://"+host+"/setup" {
						t.Errorf("claimed %v: %s %s on %s: %d to %q", claimed, method, path, host, resp.StatusCode, got)
					}
					if resp.Header.Get("Cache-Control") != "no-store" || resp.Header.Get("Strict-Transport-Security") != "" {
						t.Errorf("%s: %v", path, resp.Header)
					}
				}
			}
		}
		// Over HTTPS the page is served, not sent round again.
		if resp, page := b.visit("GET", "/setup", "archy.local:18185", http.Header{"X-Forwarded-Proto": {"https"}}); resp.StatusCode != 200 || !strings.Contains(page, `name="code"`) {
			t.Errorf("claimed %v: /setup over HTTPS: %d", claimed, resp.StatusCode)
		}
		// Not said, or said twice: no form to fill in, and no redirect loop.
		for _, proto := range [][]string{nil, {""}, {"ftp"}, {"https, http"}, {"https", "http"}, {"https", "https"}} {
			resp, page := b.visit("GET", "/setup", "archy.local:18185", http.Header{"X-Forwarded-Proto": proto})
			if resp.StatusCode != 403 || strings.Contains(page, "<form") {
				t.Errorf("claimed %v: /setup with %q: %d", claimed, proto, resp.StatusCode)
			}
		}
	}
}

func TestArchyOnlyTheSetupPageIsRedirected(t *testing.T) {
	b := newArchyBox(t)
	b.claim()
	plain := http.Header{"X-Forwarded-Proto": {"http"}}
	with := func(k, v string) http.Header {
		h := plain.Clone()
		h.Set(k, v)
		return h
	}
	for _, c := range []struct {
		method, path string
		h            http.Header
		want         int
	}{
		{"GET", "/health", plain, 200},
		{"POST", ArchyDevicesPath, plain, 400},
		{"GET", ArchyDevicesPath, plain, 405},
		{"GET", "/" + strings.Repeat("a", 64), plain, 401},
		{"PUT", "/upload", plain, 401},
		{"POST", "/copy/v2/start", plain, 401},
		{"GET", "/files", with("Upgrade", "websocket"), 401},
		{"GET", "/", with("Upgrade", "websocket"), 401},
		{"GET", "/", with("Authorization", "Nostr x"), 401},
	} {
		if resp, _ := b.visit(c.method, c.path, "archy.local:18185", c.h); resp.StatusCode != c.want || resp.Header.Get("Location") != "" {
			t.Errorf("%s %s: %d to %q, want %d", c.method, c.path, resp.StatusCode, resp.Header.Get("Location"), c.want)
		}
	}
	// A device adds itself over FIPS, which the gate calls http.
	if st, out, _ := b.add(newTestKey(t), addOpts{code: b.link(b.openSetup()).Get("code")}); st != 200 {
		t.Errorf("add device: %d %v", st, out)
	}
}

// openSetup enters the setup code and returns the page's session.
func (b *archyBox) openSetup() string {
	b.t.Helper()
	st, page := b.post(url.Values{"do": {"open"}, "code": {archyTestCode}})
	m := sessionRe.FindStringSubmatch(page)
	if st != 200 || m == nil {
		b.t.Fatalf("open: %d %s", st, page)
	}
	return m[1]
}

func TestArchySetupCodeOnlyOverHTTPS(t *testing.T) {
	b := newArchyBox(t)
	notHTTPS := [][]string{nil, {"http"}, {""}, {"https, http"}, {"http", "https"}, {"https", "https"}}
	claim := url.Values{"npub": {npubFor(t, b.owner)}, "node": {npubFor(t, b.node)}, "code": {archyTestCode}}
	for _, proto := range notHTTPS {
		if st, page := b.postProto(claim, proto...); st != 403 || !strings.Contains(page, "over HTTPS") {
			t.Errorf("claim with %q: %d", proto, st)
		}
	}
	if _, err := os.Stat(b.cfg.OwnerFile()); !os.IsNotExist(err) {
		t.Fatalf("claimed over plain HTTP: %v", err)
	}
	s := b.claim()
	for _, proto := range notHTTPS {
		for _, form := range []url.Values{
			{"do": {"open"}, "code": {archyTestCode}}, {"do": {"add"}, "s": {s}}, {"do": {"node"}, "s": {s}, "node": {npubFor(t, newTestKey(t))}},
		} {
			if st, page := b.postProto(form, proto...); st != 403 || strings.Contains(page, `name="s"`) || strings.Contains(page, "nostrvault:") {
				t.Errorf("%s with %q: %d", form.Get("do"), proto, st)
			}
		}
	}
	if len(b.front.Devices.codes) != 0 || b.front.Setup.node() != npubFor(t, b.node) {
		t.Error("a plain HTTP form changed something")
	}
	// Refused forms don't end the owner's own session.
	b.link(s)
}

func TestArchySetupPageSaysWhereThingsAre(t *testing.T) {
	b := newArchyBox(t)
	_, claim := b.visit("GET", "/setup", "archy.local", http.Header{"X-Forwarded-Proto": {"https"}})
	for _, want := range []string{"F*ck IPs Mesh", "is a different key", "certificate"} {
		if !strings.Contains(claim, want) {
			t.Errorf("the claim page doesn't say %q", want)
		}
	}
	b.claim()
	if _, page := b.post(url.Values{"do": {"open"}, "code": {archyTestCode}}); !strings.Contains(page, "Tor address") || !strings.Contains(page, "F*ck IPs Mesh") {
		t.Error("the device page doesn't say how to turn off Tor or where the node's npub is")
	}
}
