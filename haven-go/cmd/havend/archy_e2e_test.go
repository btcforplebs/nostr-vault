//go:build havend_e2e

package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/barrydeen/haven/internal/box"
	"github.com/nbd-wtf/go-nostr"
)

// Archy mode end to end, with the real engine: claim, pair by the QR's link,
// upload, read and publish as a paired device, every stranger refused, a
// restart, and a removed device cut off. Everything listens on 127.0.0.1.
func TestArchyEndToEnd(t *testing.T) {
	dir := t.TempDir()
	engine, data := filepath.Join(dir, "haven-engine"), filepath.Join(dir, "data")
	build(t, engine, "-tags", "nolmdb", ".")
	vault := filepath.Join(data, "vault")
	os.MkdirAll(vault, 0o700)
	for _, f := range []string{"relays_import.json", "relays_blastr.json", "relays_dm.json"} {
		os.WriteFile(filepath.Join(vault, f), []byte("[]"), 0o600)
	}
	t.Setenv("NV_TRUST_RANK", "off")
	const setupCode = "0123456789abcdef0123456789abcdef"
	owner, node, phone, stranger := newKey(t), newKey(t), newKey(t), newKey(t)
	port, enginePort := freePort(t), freePort(t)
	base := "http://127.0.0.1:" + strconv.Itoa(port)

	start := func() (stop func()) {
		env := map[string]string{
			"NV_MODE": "archy", "NV_SETUP_CODE": setupCode, "NV_PUBLIC_PORT": "8790", "NV_UPDATE_VIA": "archy", "NV_DATA_DIR": data,
			"NV_PORT": strconv.Itoa(port), "NV_ENGINE_PORT": strconv.Itoa(enginePort), "NV_ENGINE_BIN": engine,
		}
		cfg, err := box.ConfigFromLookup(func(k string) (string, bool) { v, ok := env[k]; return v, ok })
		if err != nil {
			t.Fatal(err)
		}
		ln, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port))
		if err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithCancel(context.Background())
		done := make(chan error, 1)
		go func() { done <- runArchy(ctx, cfg, ln) }()
		return func() {
			cancel()
			if err := <-done; err != nil {
				t.Errorf("runArchy: %v", err)
			}
		}
	}
	state := func() string {
		resp, err := http.Get(base + "/health")
		if err != nil {
			return ""
		}
		defer resp.Body.Close()
		var out map[string]any
		_ = json.NewDecoder(resp.Body).Decode(&out)
		s, _ := out["state"].(string)
		return s
	}
	page := func(form url.Values) (int, string) {
		resp, err := http.PostForm(base+"/setup", form)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return resp.StatusCode, string(b)
	}

	stop := start()
	defer func() { stop() }()
	waitFor(t, func() bool { return state() == "setup" })
	claim := url.Values{"npub": {owner.npub}, "node": {node.npub}, "code": {"wrong"}}
	if st, _ := page(claim); st != 403 {
		t.Fatalf("wrong setup code: %d", st)
	}
	claim.Set("code", setupCode)
	st, html := page(claim)
	m := regexp.MustCompile(`name="s" value="([0-9a-f]+)"`).FindStringSubmatch(html)
	if st != 200 || m == nil {
		t.Fatalf("claim: %d %s", st, html)
	}
	waitFor(t, func() bool { return state() == "ready" })

	// The QR's link, then the device adds itself.
	_, html = page(url.Values{"do": {"add"}, "s": {m[1]}})
	l := regexp.MustCompile(`href="(nostrvault:[^"]+)"`).FindStringSubmatch(html)
	if l == nil {
		t.Fatal(html)
	}
	u, _ := url.Parse(strings.ReplaceAll(l[1], "&amp;", "&"))
	q := u.Query()
	vaultNpub := q.Get("vault")
	vaultHex, _, err := box.ParseOwner(vaultNpub)
	if err != nil {
		t.Fatal(err)
	}
	body := []byte(`{"v":1,"name":"Phone","role":"phone"}`)
	sum := sha256.Sum256(body)
	now := nostr.Now()
	mac := hmac.New(sha256.New, []byte(q.Get("code")))
	io.WriteString(mac, "nv-archy-add-v1\n"+vaultHex+"\n"+phone.pk+"\n"+strconv.FormatInt(int64(now), 10))
	header := func(k key, kind int, at nostr.Timestamp, tags nostr.Tags) string {
		ev := nostr.Event{Kind: kind, CreatedAt: at, Tags: tags}
		ev.Sign(k.sk)
		b, _ := json.Marshal(ev)
		return "Nostr " + base64.StdEncoding.EncodeToString(b)
	}
	do := func(method, path, auth string, body []byte) (int, string) {
		req, _ := http.NewRequest(method, base+path, bytes.NewReader(body))
		if auth != "" {
			req.Header.Set("Authorization", auth)
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return resp.StatusCode, string(b)
	}
	if st, out := do("POST", "/archy/v1/devices", header(phone, 27235, now, nostr.Tags{
		{"u", "http://h/archy/v1/devices"}, {"method", "POST"}, {"p", vaultHex}, {"payload", hex.EncodeToString(sum[:])}, {"proof", hex.EncodeToString(mac.Sum(nil))},
	}), body); st != 200 {
		t.Fatalf("add device: %d %s", st, out)
	}

	token := func(k key, verb, x string) string {
		tags := nostr.Tags{{"t", verb}, {"p", vaultHex}, {"expiration", strconv.FormatInt(time.Now().Unix()+120, 10)}}
		if x != "" {
			tags = append(tags, nostr.Tag{"x", x})
		}
		return header(k, 24242, nostr.Now(), tags)
	}
	blob := append([]byte("\x89PNG\r\n\x1a\n"), bytes.Repeat([]byte("nv"), 500)...)
	bs := sha256.Sum256(blob)
	x := hex.EncodeToString(bs[:])
	if st, out := do("PUT", "/upload", token(phone, "upload", x), blob); st != 200 && st != 201 {
		t.Fatalf("paired upload: %d %s", st, out)
	}
	if st, out := do("GET", "/"+x, token(phone, "get", x), nil); st != 200 || out != string(blob) {
		t.Fatalf("paired read: %d", st)
	}
	// Strangers, straight from loopback, and the account key.
	for name, k := range map[string]key{"stranger": stranger, "account": owner} {
		want := 401
		if name == "account" {
			want = 403
		}
		if st, _ := do("GET", "/"+x, token(k, "get", x), nil); st != want {
			t.Errorf("%s read: %d, want %d", name, st, want)
		}
		if st, _ := do("PUT", "/upload", token(k, "upload", x), blob); st != want {
			t.Errorf("%s upload: %d, want %d", name, st, want)
		}
	}
	for _, p := range []string{"/" + x, "/list/" + owner.pk, "/api/box/status", "/upload"} {
		if st, _ := do("GET", p, "", nil); st != 401 {
			t.Errorf("unsigned %s: %d", p, st)
		}
	}
	if st, _ := do("POST", "/copy/v2/start", header(stranger, 27235, nostr.Now(), nostr.Tags{{"u", base + "/copy/v2/start"}, {"method", "POST"}, {"p", vaultHex}}), nil); st < 400 {
		t.Errorf("stranger's copy: %d", st)
	}

	// The relay: a paired device publishes the owner's note and reads it back.
	dial := func(auth string) (*nostr.Relay, error) {
		h := http.Header{}
		if auth != "" {
			h.Set("Authorization", auth)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		r := nostr.NewRelay(context.Background(), "ws://127.0.0.1:"+strconv.Itoa(port)+"/?pulled=1", nostr.WithRequestHeader(h))
		return r, r.Connect(ctx)
	}
	if _, err := dial(""); err == nil {
		t.Error("an unsigned websocket opened")
	}
	if _, err := dial(token(stranger, "publish", "")); err == nil {
		t.Error("a stranger's websocket opened")
	}
	r, err := dial(token(phone, "publish", ""))
	if err != nil {
		t.Fatalf("paired websocket: %v", err)
	}
	note := nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: "archy"}
	note.Sign(owner.sk)
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	if err := r.Publish(ctx, note); err != nil {
		t.Fatalf("paired publish: %v", err)
	}
	if got, err := r.QuerySync(ctx, nostr.Filter{IDs: []string{note.ID}}); err != nil || len(got) != 1 {
		t.Fatalf("paired note read: %v %v", got, err)
	}

	// A restart: same vault ID, straight to ready, the device still works.
	r.Close()
	stop()
	stop = start()
	waitFor(t, func() bool { return state() == "ready" })
	if st, _ := do("GET", "/"+x, token(phone, "get", x), nil); st != 200 {
		t.Fatalf("paired read after a restart: %d", st)
	}
	if r, err = dial(token(phone, "publish", "")); err != nil {
		t.Fatal(err)
	}
	_, html = page(url.Values{"do": {"open"}, "code": {setupCode}})
	if m = regexp.MustCompile(`name="s" value="([0-9a-f]+)"`).FindStringSubmatch(html); m == nil {
		t.Fatal(html)
	}
	if st, _ := page(url.Values{"do": {"remove"}, "sure": {"yes"}, "s": {m[1]}, "npub": {phone.npub}}); st != 200 {
		t.Fatalf("remove: %d", st)
	}
	if st, _ := do("GET", "/"+x, token(phone, "get", x), nil); st != 401 {
		t.Errorf("removed device reads: %d", st)
	}
	select {
	case <-r.Context().Done():
	case <-time.After(5 * time.Second):
		t.Error("the removed device's websocket is still open")
	}
}
