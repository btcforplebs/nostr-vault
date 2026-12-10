package box

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The shape web-vault's build writes (src/security/headers.js hostHeaders), cut down.
const testHeaders = `{
  "headers": {
    "Content-Security-Policy": "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; frame-ancestors 'self'",
    "X-Frame-Options": "SAMEORIGIN",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer"
  },
  "files": { "napplet-frame.html": { "Content-Security-Policy": "default-src 'none'; frame-ancestors 'self'; sandbox allow-scripts" } }
}`

func writeWebHeaders(t *testing.T, dir string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, HeadersFile), []byte(testHeaders), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestWebAppSendsSecurityHeaders(t *testing.T) {
	web := t.TempDir()
	os.WriteFile(filepath.Join(web, "index.html"), []byte("app"), 0o644)
	os.WriteFile(filepath.Join(web, "app.js"), []byte("js"), 0o644)
	os.WriteFile(filepath.Join(web, "napplet-frame.html"), []byte("loader"), 0o644)
	writeWebHeaders(t, web)
	h, err := WebApp(web)
	if err != nil {
		t.Fatal(err)
	}
	const appCSP = "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; frame-ancestors 'self'"
	const loaderCSP = "default-src 'none'; frame-ancestors 'self'; sandbox allow-scripts"
	for _, c := range []struct {
		path, csp string
		code      int
	}{
		{"/", appCSP, 200},
		{"/index.html", appCSP, 301}, // FileServer sends /index.html on to /
		{"/app.js", appCSP, 200},
		{"/settings/relays", appCSP, 200}, // the app shell for one of its routes
		{"/missing.js", appCSP, 404},
		{"/napplet-frame.html", loaderCSP, 200},
		{"/sub/../napplet-frame.html", loaderCSP, 200},
	} {
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, c.path, nil))
		if rec.Code != c.code {
			t.Errorf("%s: code %d, want %d", c.path, rec.Code, c.code)
		}
		got := rec.Header()
		if got.Get("Content-Security-Policy") != c.csp {
			t.Errorf("%s: CSP %q, want %q", c.path, got.Get("Content-Security-Policy"), c.csp)
		}
		for k, v := range map[string]string{"X-Frame-Options": "SAMEORIGIN", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer"} {
			if got.Get(k) != v {
				t.Errorf("%s: %s %q, want %q", c.path, k, got.Get(k), v)
			}
		}
	}
}

func TestWebAppRefusesNoCSP(t *testing.T) {
	web := t.TempDir()
	os.WriteFile(filepath.Join(web, "index.html"), []byte("app"), 0o644)
	if _, err := WebApp(web); err == nil {
		t.Fatal("a web app with no nv-headers.json was served")
	}
	for _, bad := range []string{`{`, `{"headers":{"X-Frame-Options":"DENY"}}`, `{"headers":{"Content-Security-Policy":"default-src 'self'"},"files":{"napplet-frame.html":{}}}`,
		`{"headers":{"Content-Security-Policy":"default-src 'self'"},"napplet":{"base":"/","files":{"napplet-frame.html":{"Content-Security-Policy":"default-src 'none'; frame-ancestors 'self'"}}}}`,
		`{"headers":{"Content-Security-Policy":"default-src 'self'"},"napplet":{"base":"","files":{"napplet-sw.js":{}}}}`} {
		os.WriteFile(filepath.Join(web, HeadersFile), []byte(bad), 0o644)
		if _, err := WebApp(web); err == nil {
			t.Errorf("served with %s", bad)
		}
	}
}

// Tron's #3445 review (M1): the box opened at localhost puts outside napplets on http://n-<id>.localhost:PORT. That
// origin gets the napplet loader with its own policy (frame-ancestors = the vault there, allow-same-origin) and the
// service worker, nothing else, and never the app's headers (X-Frame-Options would stop the frame). testdata is the
// box build's real nv-headers.json (web-vault test/security-headers.test.mjs keeps it current).
func TestWebAppNappletOrigin(t *testing.T) {
	web := t.TempDir()
	os.WriteFile(filepath.Join(web, "index.html"), []byte("app"), 0o644)
	os.WriteFile(filepath.Join(web, "napplet-frame.html"), []byte("loader"), 0o644)
	os.WriteFile(filepath.Join(web, "napplet-sw.js"), []byte("sw"), 0o644)
	os.WriteFile(filepath.Join(web, "app.js"), []byte("js"), 0o644)
	b, err := os.ReadFile("testdata/nv-headers.json")
	if err != nil {
		t.Fatal(err)
	}
	os.WriteFile(filepath.Join(web, HeadersFile), b, 0o644)
	h, err := WebApp(web)
	if err != nil {
		t.Fatal(err)
	}
	get := func(host, p string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodGet, p, nil)
		req.Host = host
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec
	}
	const napplet = "n-0123456789abcdef0123456789abcdef.localhost:8080"

	rec := get(napplet, "/napplet-frame.html")
	csp := rec.Header().Get("Content-Security-Policy")
	if rec.Code != 200 || rec.Body.String() != "loader" {
		t.Fatalf("loader: %d %q", rec.Code, rec.Body.String())
	}
	for _, want := range []string{
		"frame-ancestors http://localhost:8080 http://127.0.0.1:8080; sandbox allow-scripts allow-same-origin",
		"worker-src blob: http://" + napplet + "/napplet-sw.js;",
		"media-src blob: data: http://" + napplet + "/nv-stream/;",
		"connect-src 'none'",
	} {
		if !strings.Contains(csp, want) {
			t.Errorf("loader CSP lacks %q:\n%s", want, csp)
		}
	}
	if strings.Contains(csp, "{{") || strings.Contains(csp, "frame-ancestors 'self'") {
		t.Errorf("loader CSP: %s", csp)
	}
	if v := rec.Header().Get("X-Frame-Options"); v != "" {
		t.Errorf("napplet origin sent X-Frame-Options %q", v)
	}
	if v := rec.Header().Get("Referrer-Policy"); v != "no-referrer" {
		t.Errorf("Referrer-Policy %q", v)
	}

	rec = get(napplet, "/napplet-sw.js")
	if rec.Code != 200 || rec.Header().Get("Service-Worker-Allowed") != "/" || rec.Header().Get("X-Frame-Options") != "" {
		t.Errorf("sw: %d %v", rec.Code, rec.Header())
	}
	// Nothing else on a napplet origin: not the app, its assets, its routes or its headers file.
	for _, p := range []string{"/", "/index.html", "/app.js", "/settings", "/nv-headers.json", "/vault/napplet-frame.html", "/x/../napplet-sw.js/.."} {
		if rec := get(napplet, p); rec.Code != 404 {
			t.Errorf("napplet origin %s: %d", p, rec.Code)
		}
	}
	// Upper case is the same host; 127.0.0.1 is no napplet host; a napplet label on another parent isn't answered as one.
	if rec := get(strings.ToUpper(napplet), "/napplet-frame.html"); !strings.Contains(rec.Header().Get("Content-Security-Policy"), "frame-ancestors http://localhost:8080 ") {
		t.Errorf("upper-case host: %v", rec.Header())
	}
	for _, host := range []string{"localhost:8080", "127.0.0.1:8080", "n-0123456789abcdef0123456789abcdef.evil.example", "n-0123.localhost:8080", "x.n-0123456789abcdef0123456789abcdef.localhost"} {
		rec := get(host, "/napplet-frame.html")
		if !strings.Contains(rec.Header().Get("Content-Security-Policy"), "frame-ancestors 'self'; sandbox allow-scripts") || rec.Header().Get("X-Frame-Options") != "SAMEORIGIN" {
			t.Errorf("%s: %v", host, rec.Header())
		}
	}
}
