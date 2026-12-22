//go:build !(js && wasm)

package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"
)

// Archy mode: every request reaches the vault from one address (here
// 127.0.0.1, as behind Archy's gate), so only a paired device's signature
// lets one in. All keys are throwaway.

type archyUnderTest struct {
	*havenUnderTest
	url                    string
	vault, phone, stranger testKey
}

func startArchy(t *testing.T) *archyUnderTest {
	t.Helper()
	vault, phone, stranger := newTestKey(t), newTestKey(t), newTestKey(t)
	npub, _ := nip19.EncodePublicKey(vault.pk)
	t.Setenv("HAVEN_MESH_NPUB", npub)
	archyMode = true // before initRelays, as main does
	t.Cleanup(func() { archyMode = false })
	h := startPublishHaven(t)
	pairMeshDevices(t, vault, phone)
	prev := onMeshDeviceUnpaired
	t.Cleanup(func() { onMeshDeviceUnpaired = prev })
	s := newArchyServer(func() {})
	s.closeOnUnpair()
	srv := httptest.NewUnstartedServer(s)
	srv.Config.ConnContext = s.connContext
	srv.Start()
	t.Cleanup(srv.Close)
	return &archyUnderTest{h, srv.URL, vault, phone, stranger}
}

func (a *archyUnderTest) token(t *testing.T, k testKey, verb, sha string) string {
	t.Helper()
	return deviceBlobAuth(t, k, verb, sha, a.vault.pk, time.Now().Add(4*time.Minute))
}

func (a *archyUnderTest) do(t *testing.T, method, path, auth string, body []byte) (int, []byte) {
	t.Helper()
	r, _ := http.NewRequest(method, a.url+path, bytes.NewReader(body))
	if auth != "" {
		r.Header.Set("Authorization", auth)
	}
	resp, err := http.DefaultClient.Do(r)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, b
}

func archySha(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

func TestArchyPairedDeviceUploadsReadsDeletes(t *testing.T) {
	a := startArchy(t)
	body := []byte("a photo")
	sha := archySha(body)
	if code, b := a.do(t, "PUT", "/upload", a.token(t, a.phone, "upload", sha), body); code != 200 {
		t.Fatalf("upload: %d %s", code, b)
	}
	get := a.token(t, a.phone, "get", sha)
	if code, b := a.do(t, "GET", "/"+sha, get, nil); code != 200 || !bytes.Equal(b, body) {
		t.Fatalf("get: %d %q", code, b)
	}
	if code, _ := a.do(t, "GET", "/"+sha, get, nil); code != http.StatusConflict {
		t.Fatalf("the same token again: %d, want 409", code)
	}
	if code, b := a.do(t, "DELETE", "/"+sha, a.token(t, a.phone, "delete", sha), nil); code != 200 {
		t.Fatalf("delete: %d %s", code, b)
	}
	if code, _ := a.do(t, "GET", "/"+sha, a.token(t, a.phone, "get", sha), nil); code != 404 {
		t.Fatalf("after the delete: %d, want 404", code)
	}
}

// A blob a public note names is open to anyone on the mesh door. Not here.
func TestArchyStrangerGetsNothing(t *testing.T) {
	a := startArchy(t)
	body := []byte("a posted photo")
	sha := archySha(body)
	if code, b := a.do(t, "PUT", "/upload", a.token(t, a.phone, "upload", sha), body); code != 200 {
		t.Fatalf("upload: %d %s", code, b)
	}
	note := nostr.Event{Kind: 1, CreatedAt: nostr.Now(), Content: "https://x.example/" + sha}
	note.Sign(a.ownerSK)
	ws, code := dialDoorAs(t, a.url, "/?pulled=1", a.token(t, a.phone, "publish", ""))
	if code != 0 {
		t.Fatalf("the phone's websocket: %d", code)
	}
	if ok, msg := ws.publish(note); !ok {
		t.Fatalf("the phone's note: %s", msg)
	}

	other := []byte("a stranger's file")
	for name, auth := range map[string]func(verb, sha string) string{
		"unsigned":   func(string, string) string { return "" },
		"stranger":   func(v, s string) string { return a.token(t, a.stranger, v, s) },
		"not base64": func(string, string) string { return "Nostr %%%" },
	} {
		for _, c := range []struct{ method, path, verb, sha string }{
			{"GET", "/" + sha, "get", sha}, {"HEAD", "/" + sha, "get", sha}, {"DELETE", "/" + sha, "delete", sha},
			{"PUT", "/upload", "upload", archySha(other)}, {"HEAD", "/upload", "upload", archySha(other)},
			{"GET", "/list/" + a.owner, "list", ""}, {"GET", "/", "get", ""}, {"PUT", "/mirror", "upload", archySha(other)},
			{"GET", "/static/x", "get", ""},
		} {
			if code, b := a.do(t, c.method, c.path, auth(c.verb, c.sha), other); code != http.StatusUnauthorized {
				t.Errorf("%s: %s %s = %d %s, want 401", name, c.method, c.path, code, b)
			}
		}
		for _, p := range []string{"/", "/files", "/inbox", "/private", "/chat", "/feed", "/lists"} {
			if _, code := dialDoorAs(t, a.url, p, auth("publish", "")); code != http.StatusUnauthorized {
				t.Errorf("%s: websocket %s = %d, want 401", name, p, code)
			}
		}
	}
	// A forged token: the phone's key, a stranger's signature.
	var ev nostr.Event
	raw, _ := base64.StdEncoding.DecodeString(strings.TrimPrefix(a.token(t, a.stranger, "get", sha), "Nostr "))
	json.Unmarshal(raw, &ev)
	ev.PubKey = a.phone.pk
	ev.ID = ev.GetID()
	raw, _ = json.Marshal(ev)
	if code, _ := a.do(t, "GET", "/"+sha, "Nostr "+base64.StdEncoding.EncodeToString(raw), nil); code != http.StatusUnauthorized {
		t.Errorf("forged phone token: %d, want 401", code)
	}
	if code, _ := a.do(t, "GET", "/"+sha, a.token(t, a.phone, "get", sha), nil); code != 200 {
		t.Errorf("the phone, after all that: %d, want 200", code)
	}
}

func TestArchyCopyNeedsAPairedDevice(t *testing.T) {
	a := startArchy(t)
	prev := copyV2
	copyV2 = newTestCopyServer(failingBuild)
	t.Cleanup(func() { copyV2 = prev })
	start := func(k testKey) (int, []byte) {
		return a.do(t, "POST", "/copy/v2/start", "Nostr "+deviceStartProof(t, k, a.vault.pk, nostr.Now()), nil)
	}
	for _, p := range []string{"/copy/v2/start", "/copy/v2/rank-start", "/copy/v2/nudge"} {
		if code, _ := a.do(t, "POST", p, "", nil); code != 401 {
			t.Errorf("unsigned %s: %d, want 401", p, code)
		}
	}
	for _, p := range []string{"/copy/v2/sync/ids?store=private", "/copy/v2/sync/trust", "/copy/v2/" + strings.Repeat("a", 32)} {
		if code, _ := a.do(t, "GET", p, "", nil); code != 401 {
			t.Errorf("no token on %s: %d, want 401", p, code)
		}
		if code, _ := a.do(t, "GET", p, "Bearer "+strings.Repeat("a", 64), nil); code != 401 {
			t.Errorf("made-up token on %s: %d, want 401", p, code)
		}
	}
	if code, _ := start(a.stranger); code != 403 {
		t.Errorf("a stranger's start: %d, want 403", code)
	}
	if code, _ := start(testKey{sk: a.ownerSK, pk: a.owner}); code != 403 {
		t.Errorf("the account key's start: %d, want 403", code)
	}
	code, b := start(a.phone)
	var got struct{ Token string }
	if json.Unmarshal(b, &got); code != 200 || got.Token == "" {
		t.Fatalf("the phone's start: %d %s", code, b)
	}
	if code, b := a.do(t, "GET", "/copy/v2/sync/ids?store=nope", "Bearer "+got.Token, nil); code != 400 {
		t.Errorf("the phone's token: %d %s, want it let in (400, unknown store)", code, b)
	}
}

func TestArchyRefusesTheAccountKey(t *testing.T) {
	a := startArchy(t)
	owner := testKey{sk: a.ownerSK, pk: a.owner}
	body := []byte("signed by the account")
	sha := archySha(body)
	for _, c := range []struct{ method, path, verb string }{
		{"PUT", "/upload", "upload"}, {"GET", "/" + sha, "get"}, {"HEAD", "/" + sha, "get"}, {"DELETE", "/" + sha, "delete"},
	} {
		if code, _ := a.do(t, c.method, c.path, a.token(t, owner, c.verb, sha), body); code != http.StatusForbidden {
			t.Errorf("account-signed %s %s: %d, want 403", c.method, c.path, code)
		}
	}
	if _, code := dialDoorAs(t, a.url, "/", a.token(t, owner, "publish", "")); code != http.StatusForbidden {
		t.Errorf("account-signed websocket: %d, want 403", code)
	}
}

// The name to sign is the vault's own, whatever Host the client sent.
func TestArchyAuthNameIgnoresHost(t *testing.T) {
	a := startArchy(t)
	npub, _ := nip19.EncodePublicKey(a.vault.pk)
	for _, host := range []string{"127.0.0.1:8080", "evil.example", npub + ".fips"} {
		r := markMesh(httptest.NewRequest("GET", "/files", nil))
		r.Host = host
		if got := filesRelay.ServiceURLFor(r); got != "http://"+npub+"/files" {
			t.Errorf("Host %s: /files AUTH name %q", host, got)
		}
		r.URL.Path = "/"
		if got := outboxRelay.ServiceURLFor(r); !strings.Contains(got, ".invalid") {
			t.Errorf("Host %s: AUTH on / names %q, want none that can be signed", host, got)
		}
	}
	signIn := func(k testKey, name string) bool {
		ws, code := dialDoorAs(t, a.url, "/files", a.token(t, a.phone, "files", ""))
		if code != 0 {
			t.Fatalf("/files: %d", code)
		}
		return archyAuth(t, ws, k, name)
	}
	if !signIn(a.phone, "ws://"+npub+"/files") {
		t.Error("the phone could not sign in to /files with the vault's name")
	}
	if signIn(a.phone, "ws"+strings.TrimPrefix(a.url, "http")+"/files") {
		t.Error("/files took an AUTH that names the dialled address")
	}
}

// archyAuth answers the relay's challenge as k and reports whether a read is
// then allowed.
func archyAuth(t *testing.T, ws *meshWS, k testKey, name string) bool {
	t.Helper()
	ws.c.SetReadDeadline(time.Now().Add(5 * time.Second))
	asked := false
	for {
		_, msg, err := ws.c.ReadMessage()
		if err != nil {
			t.Fatalf("reading /files: %v", err)
		}
		var f []json.RawMessage
		json.Unmarshal(msg, &f)
		var kind, arg string
		json.Unmarshal(f[0], &kind)
		json.Unmarshal(f[1], &arg)
		switch kind {
		case "AUTH":
			if asked {
				continue
			}
			ev := k.sign(t, nostr.Event{Kind: 22242, CreatedAt: nostr.Now(), Tags: nostr.Tags{{"relay", name}, {"challenge", arg}}})
			ws.c.WriteJSON([]any{"AUTH", ev})
		case "OK":
			asked = true
			ws.c.WriteJSON([]any{"REQ", "q", map[string]any{"kinds": []int{1063}}})
		case "EOSE":
			return true
		case "CLOSED":
			return false
		}
	}
}

// On /files the account key may not read either, even over a device's socket.
func TestArchyFilesNotForTheAccount(t *testing.T) {
	a := startArchy(t)
	npub, _ := nip19.EncodePublicKey(a.vault.pk)
	ws, code := dialDoorAs(t, a.url, "/files", a.token(t, a.phone, "files", ""))
	if code != 0 {
		t.Fatalf("/files: %d", code)
	}
	if archyAuth(t, ws, testKey{sk: a.ownerSK, pk: a.owner}, "ws://"+npub+"/files") {
		t.Error("the account key read /files")
	}
}

// Strangers use up nothing a paired device needs: not the relay's connection
// limit, and not another device's.
func TestArchyFloodDoesNotBlockADevice(t *testing.T) {
	a := startArchy(t)
	tablet := newTestKey(t)
	if err := meshDevices.set(meshSetJSON(t, a.vault, a.phone, tablet)); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 300; i++ {
		if _, code := dialDoorAs(t, a.url, "/", ""); code != 401 {
			t.Fatalf("stranger %d: %d", i, code)
		}
	}
	// One device runs into its own limit; the other is not held up by it.
	limited := false
	for i := 0; i < 40 && !limited; i++ {
		_, code := dialDoorAs(t, a.url, "/", a.token(t, tablet, "publish", ""))
		limited = code != 0
	}
	if !limited {
		t.Fatal("no limit per device at all")
	}
	if _, code := dialDoorAs(t, a.url, "/", a.token(t, a.phone, "publish", "")); code != 0 {
		t.Fatalf("the phone after the flood: %d", code)
	}
}

func TestArchyRemovedDeviceIsCutOff(t *testing.T) {
	a := startArchy(t)
	ws, code := dialDoorAs(t, a.url, "/", a.token(t, a.phone, "publish", ""))
	if code != 0 {
		t.Fatalf("websocket: %d", code)
	}
	if err := meshDevices.set(meshSetJSON(t, a.vault)); err != nil {
		t.Fatal(err)
	}
	ws.c.SetReadDeadline(time.Now().Add(3 * time.Second))
	for {
		_, _, err := ws.c.ReadMessage()
		if err == nil {
			continue
		}
		if ne, ok := err.(interface{ Timeout() bool }); ok && ne.Timeout() {
			t.Fatal("a removed device's websocket stayed open")
		}
		break
	}
	if code, _ := a.do(t, "GET", "/"+strings.Repeat("a", 64), a.token(t, a.phone, "get", strings.Repeat("a", 64)), nil); code != 401 {
		t.Fatalf("a removed device's request: %d, want 401", code)
	}
}

// A token is good for this vault, this action and this file, once.
// archyServer and the handler behind it both check this.
func TestArchyTokenMustFit(t *testing.T) {
	a := startArchy(t)
	body := []byte("keep me")
	sha := archySha(body)
	if code, b := a.do(t, "PUT", "/upload", a.token(t, a.phone, "upload", sha), body); code != 200 {
		t.Fatalf("upload: %d %s", code, b)
	}
	in := func(d time.Duration) time.Time { return time.Now().Add(d) }
	for name, auth := range map[string]string{
		"another vault": deviceBlobAuth(t, a.phone, "delete", sha, a.stranger.pk, in(time.Minute)),
		"a get token":   a.token(t, a.phone, "get", sha),
		"another file":  a.token(t, a.phone, "delete", strings.Repeat("a", 64)),
		"expired":       deviceBlobAuth(t, a.phone, "delete", sha, a.vault.pk, in(-time.Minute)),
	} {
		if code, _ := a.do(t, "DELETE", "/"+sha, auth, nil); code < 400 {
			t.Errorf("delete with %s: %d", name, code)
		}
	}
	if code, _ := a.do(t, "GET", "/"+sha, a.token(t, a.phone, "get", sha), nil); code != 200 {
		t.Fatalf("the file is gone: %d", code)
	}
}

// Removing a device ends the upload and the downloads it has under way.
func TestArchyRemoveEndsTransfers(t *testing.T) {
	a := startArchy(t)
	send := func(method, path, auth string, body io.Reader, size int64) (*http.Response, error) {
		r, _ := http.NewRequest(method, a.url+path, body)
		r.Header.Set("Authorization", auth)
		if body != nil {
			r.ContentLength = size
		}
		return (&http.Client{Transport: &http.Transport{}, Timeout: 20 * time.Second}).Do(r)
	}
	big := bytes.Repeat([]byte("0123456789abcdef"), 4<<20) // 64 MiB
	sha := archySha(big)
	if code, b := a.do(t, "PUT", "/upload", a.token(t, a.phone, "upload", sha), big); code != 200 {
		t.Fatalf("upload: %d %s", code, b)
	}

	// A download, by device token.
	get, err := send("GET", "/"+sha, a.token(t, a.phone, "get", sha), nil, 0)
	if err != nil || get.StatusCode != 200 {
		t.Fatalf("download: %v %v", get, err)
	}
	defer get.Body.Close()
	if _, err := io.ReadFull(get.Body, make([]byte, 1<<20)); err != nil {
		t.Fatal(err)
	}

	// An upload, half sent.
	half := []byte(strings.Repeat("never kept ", 50000))
	halfSha := archySha(half)
	pr, pw := io.Pipe()
	put := make(chan int, 1)
	go func() {
		resp, err := send("PUT", "/upload", a.token(t, a.phone, "upload", halfSha), pr, int64(len(half)))
		if err != nil {
			put <- 0
			return
		}
		resp.Body.Close()
		put <- resp.StatusCode
	}()
	if _, err := pw.Write(half[:len(half)/2]); err != nil {
		t.Fatal(err)
	}
	time.Sleep(200 * time.Millisecond)

	if err := meshDevices.set(meshSetJSON(t, a.vault)); err != nil {
		t.Fatal(err)
	}
	if n, err := io.Copy(io.Discard, get.Body); err == nil {
		t.Errorf("a removed device read the remaining %d bytes", n)
	}
	go func() { pw.Write(half[len(half)/2:]); pw.Close() }()
	if code := <-put; code >= 200 && code < 300 {
		t.Errorf("a removed device's upload: %d", code)
	}
	if _, err := fs.Stat(config.BlossomPath + halfSha); err == nil {
		t.Error("a removed device's upload was kept")
	}
}

// The same for a request on a copy token: its body, and its connection.
func TestArchyRemoveEndsACopyRequest(t *testing.T) {
	a := startArchy(t)
	prev := copyV2
	copyV2 = newTestCopyServer(failingBuild)
	t.Cleanup(func() { copyV2 = prev })
	code, b := a.do(t, "POST", "/copy/v2/start", "Nostr "+deviceStartProof(t, a.phone, a.vault.pk, nostr.Now()), nil)
	var got struct{ Token string }
	if json.Unmarshal(b, &got); code != 200 || got.Token == "" {
		t.Fatalf("start: %d %s", code, b)
	}
	c, err := net.Dial("tcp", strings.TrimPrefix(a.url, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	fmt.Fprintf(c, "PUT /copy/v2/sync/device HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer %s\r\nContent-Length: 4000\r\n\r\n{\"proof\":", got.Token)
	timedOut := func(wait time.Duration) bool {
		c.SetReadDeadline(time.Now().Add(wait))
		_, err := c.Read(make([]byte, 1))
		ne, ok := err.(net.Error)
		return ok && ne.Timeout()
	}
	if !timedOut(300 * time.Millisecond) {
		t.Fatal("the copy request ended before the device was removed")
	}
	if err := meshDevices.set(meshSetJSON(t, a.vault)); err != nil {
		t.Fatal(err)
	}
	if timedOut(3 * time.Second) {
		t.Error("a removed device's copy request is still open")
	}
}

// All of an upload is here, and the device is removed before it is kept.
func TestArchyBodyEndsWithTheDevice(t *testing.T) {
	vault, phone := newTestKey(t), newTestKey(t)
	pairMeshDevices(t, vault, phone)
	read := func() error {
		_, err := io.ReadAll(&archyBody{ReadCloser: io.NopCloser(strings.NewReader("all here")), device: phone.pk})
		return err
	}
	if err := read(); err != nil {
		t.Fatalf("paired: %v", err)
	}
	if err := meshDevices.set(meshSetJSON(t, vault)); err != nil {
		t.Fatal(err)
	}
	if read() == nil {
		t.Error("a removed device's body read to its end")
	}
}

func TestArchyOnlyServesDevicePaths(t *testing.T) {
	a := startArchy(t)
	for _, p := range []string{"/private", "/chat", "/inbox", "/feed", "/lists"} {
		if _, code := dialDoorAs(t, a.url, p, a.token(t, a.phone, "publish", "")); code != 404 {
			t.Errorf("websocket %s: %d, want 404", p, code)
		}
	}
	if code, _ := a.do(t, "GET", "/list/"+a.owner, a.token(t, a.phone, "list", ""), nil); code != 404 {
		t.Errorf("/list: %d, want 404", code)
	}
}

// Off, the shared rules this mode touches are as they were.
func TestArchyOffChangesNothing(t *testing.T) {
	vault := newTestKey(t)
	npub, _ := nip19.EncodePublicKey(vault.pk)
	t.Setenv("HAVEN_MESH_NPUB", npub)
	if got := meshAuthURL("/"); got != "http://"+npub+".fips/" {
		t.Errorf("mesh AUTH name: %q", got)
	}
	r := httptest.NewRequest("GET", "/files", nil)
	r.Header.Set("Upgrade", "websocket")
	if _, _, _, ok := meshDeviceVerb(r); ok {
		t.Error("/files wants a device token outside Archy mode")
	}
}
