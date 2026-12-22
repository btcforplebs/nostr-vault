package box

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
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"
)

const archyTestCode = "0123456789abcdef0123456789abcdef"

func npubFor(t *testing.T, k testKey) string {
	t.Helper()
	n, err := nip19.EncodePublicKey(k.pk)
	if err != nil {
		t.Fatal(err)
	}
	return n
}

func archyEnv(dir string, extra map[string]string) func(string) (string, bool) {
	env := map[string]string{"NV_MODE": "archy", "NV_DATA_DIR": dir, "NV_SETUP_CODE": archyTestCode, "NV_PUBLIC_PORT": "8790", "NV_UPDATE_VIA": "archy"}
	for k, v := range extra {
		env[k] = v
	}
	return func(k string) (string, bool) { v, ok := env[k]; return v, ok }
}

// archyBox is a front on 127.0.0.1 with a stand-in engine that answers 200 to
// a paired device's request and 401 to the rest.
type archyBox struct {
	t     *testing.T
	cfg   Config
	front *ArchyFront
	base  string
	owner testKey
	node  testKey
	now   time.Time
}

func newArchyBox(t *testing.T) *archyBox {
	t.Helper()
	cfg, err := ConfigFromLookup(archyEnv(t.TempDir(), nil))
	if err != nil {
		t.Fatal(err)
	}
	b := &archyBox{t: t, cfg: cfg, owner: newTestKey(t), node: newTestKey(t), now: time.Now()}
	npub, hexKey, err := LoadVaultID(cfg.MeshNpubFile)
	if err != nil {
		t.Fatal(err)
	}
	now := func() time.Time { return b.now }
	d := &ArchyDevices{
		VaultNpub: npub, VaultHex: hexKey, Now: now,
		Paired: &PairedSet{Path: filepath.Join(cfg.BoxDir(), "paired-devices.json")},
		Engine: &EngineDevices{Mesh: MeshID{NpubFile: cfg.MeshNpubFile}, From: cfg.MeshDevicesFile, To: filepath.Join(cfg.BoxDir(), "engine.json")},
	}
	health := &EngineHealth{Now: now}
	b.front = &ArchyFront{Devices: d, Health: health,
		Setup: &ArchySetup{Code: cfg.SetupCode, OwnerFile: cfg.OwnerFile(), NodeFile: filepath.Join(cfg.BoxDir(), "archy-node"),
			Port: cfg.PublicPort, Devices: d, Now: now, Claimed: func(string, string) { health.note(true) }},
		Engine: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if !signedBy(r, d.Has, now()) {
				http.Error(w, "engine: stranger", http.StatusUnauthorized)
				return
			}
			_, _ = io.Copy(io.Discard, r.Body)
			fmt.Fprint(w, "engine: ok")
		})}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	srv := b.front.Server()
	go srv.Serve(ln)
	t.Cleanup(func() { srv.Close() })
	b.base = "http://" + ln.Addr().String()
	return b
}

func (b *archyBox) post(form url.Values) (int, string) {
	b.t.Helper()
	return b.postProto(form, "https")
}

// postProto posts to the setup page with these X-Forwarded-Proto headers, as
// Archy's gate sets it.
func (b *archyBox) postProto(form url.Values, proto ...string) (int, string) {
	b.t.Helper()
	req, _ := http.NewRequest("POST", b.base+"/setup", strings.NewReader(form.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header["X-Forwarded-Proto"] = proto
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		b.t.Fatal(err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, string(body)
}

var (
	sessionRe = regexp.MustCompile(`name="s" value="([0-9a-f]{64})"`)
	linkRe    = regexp.MustCompile(`href="(nostrvault:[^"]+)"`)
)

// claim sets the vault up and returns the page's session.
func (b *archyBox) claim() string {
	b.t.Helper()
	st, page := b.post(url.Values{"npub": {npubFor(b.t, b.owner)}, "node": {npubFor(b.t, b.node)}, "code": {archyTestCode}})
	m := sessionRe.FindStringSubmatch(page)
	if st != 200 || m == nil {
		b.t.Fatalf("claim: %d %s", st, page)
	}
	return m[1]
}

// link asks the page for a new QR and returns the link's fields.
func (b *archyBox) link(session string) url.Values {
	b.t.Helper()
	st, page := b.post(url.Values{"do": {"add"}, "s": {session}})
	m := linkRe.FindStringSubmatch(page)
	if st != 200 || m == nil || !strings.Contains(page, "<svg") {
		b.t.Fatalf("add page: %d %s", st, page)
	}
	u, err := url.Parse(strings.ReplaceAll(m[1], "&amp;", "&"))
	if err != nil || u.Scheme != "nostrvault" || u.Host != "archy" {
		b.t.Fatalf("link %q: %v", m[1], err)
	}
	return u.Query()
}

type addOpts struct {
	code, vault, body, signedBody, path string
	at                                  time.Time
	forge                               bool // sign with another key
}

func (b *archyBox) add(k testKey, o addOpts) (int, map[string]any, *nostr.Event) {
	b.t.Helper()
	if o.vault == "" {
		o.vault = b.front.Devices.VaultHex
	}
	if o.body == "" {
		o.body = `{"v":1,"name":"My iPhone","role":"phone"}`
	}
	if o.signedBody == "" {
		o.signedBody = o.body
	}
	if o.path == "" {
		o.path = ArchyDevicesPath
	}
	if o.at.IsZero() {
		o.at = b.now
	}
	sum := sha256.Sum256([]byte(o.signedBody))
	at := strconv.FormatInt(o.at.Unix(), 10)
	ev := nostr.Event{Kind: 27235, CreatedAt: nostr.Timestamp(o.at.Unix()), Tags: nostr.Tags{
		{"u", "http://anything" + o.path}, {"method", "POST"}, {"p", o.vault}, {"payload", hex.EncodeToString(sum[:])},
		{"proof", archyProof(o.code, "nv-archy-add-v1", b.front.Devices.VaultHex, k.pk, at)},
	}}
	if o.forge {
		_ = ev.Sign(newTestKey(b.t).sk)
		ev.PubKey = k.pk
		ev.ID = ev.GetID()
	} else if err := ev.Sign(k.sk); err != nil {
		b.t.Fatal(err)
	}
	raw, _ := json.Marshal(ev)
	req, _ := http.NewRequest("POST", b.base+ArchyDevicesPath, strings.NewReader(o.body))
	req.Header.Set("Authorization", "Nostr "+base64.StdEncoding.EncodeToString(raw))
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		b.t.Fatal(err)
	}
	defer resp.Body.Close()
	out := map[string]any{}
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, out, &ev
}

func (b *archyBox) paired() []string {
	b.t.Helper()
	in, err := b.front.Devices.Engine.Build()
	if err != nil {
		b.t.Fatal(err)
	}
	out := []string{}
	for _, d := range in.Devices {
		out = append(out, d.Npub)
	}
	return out
}

// deviceGet is a signed read by k.
func (b *archyBox) deviceGet(c *http.Client, k testKey) (int, error) {
	ev := k.sign(b.t, nostr.Event{Kind: 24242, CreatedAt: nostr.Timestamp(b.now.Unix()), Tags: nostr.Tags{{"t", "get"}, {"expiration", strconv.FormatInt(b.now.Unix()+60, 10)}}})
	raw, _ := json.Marshal(ev)
	req, _ := http.NewRequest("GET", b.base+"/"+strings.Repeat("a", 64), nil)
	req.Header.Set("Authorization", "Nostr "+base64.StdEncoding.EncodeToString(raw))
	resp, err := c.Do(req)
	if err != nil {
		return 0, err
	}
	resp.Body.Close()
	return resp.StatusCode, nil
}

func TestArchyProofVector(t *testing.T) {
	const code = "00112233445566778899aabbccddeeff"
	v, d, e := strings.Repeat("11", 32), strings.Repeat("22", 32), strings.Repeat("33", 32)
	if got := archyProof(code, "nv-archy-add-v1", v, d, "1797969143"); got != "47b719902854c821699c761bb9dd652b734d32b89a98dbffb985f3656f1a2fb4" {
		t.Errorf("add proof %s", got)
	}
	if got := archyProof(code, "nv-archy-ok-v1", v, d, e); got != "0171a8ebcf8906dcec0028ce8fd48fd8665ecab4cdf6fc9fa2d52c18c1a1686f" {
		t.Errorf("ok proof %s", got)
	}
}

func TestArchyPairAndRemove(t *testing.T) {
	b := newArchyBox(t)
	s := b.claim()
	q := b.link(s)
	if q.Get("v") != "1" || q.Get("node") != npubFor(t, b.node) || q.Get("port") != "8790" || q.Get("vault") != b.front.Devices.VaultNpub || q.Get("owner") != npubFor(t, b.owner) || len(q.Get("code")) != 32 {
		t.Fatalf("link %v", q)
	}
	phone, other := newTestKey(t), newTestKey(t)
	st, out, ev := b.add(phone, addOpts{code: q.Get("code")})
	want := archyProof(q.Get("code"), "nv-archy-ok-v1", b.front.Devices.VaultHex, phone.pk, ev.ID)
	if st != 200 || out["ok"] != true || out["proof"] != want || out["vault"] != b.front.Devices.VaultNpub || out["owner"] != npubFor(t, b.owner) {
		t.Fatalf("add: %d %v", st, out)
	}
	if got := b.paired(); len(got) != 1 || got[0] != npubFor(t, phone) {
		t.Fatalf("engine's set %v", got)
	}
	// The reply got lost: the same device may ask again, no other may.
	if st, _, _ := b.add(phone, addOpts{code: q.Get("code")}); st != 200 {
		t.Fatalf("retry: %d", st)
	}
	if st, out, _ := b.add(other, addOpts{code: q.Get("code")}); st != 403 || out["error"] != "wrong_code" {
		t.Fatalf("second device on a used code: %d %v", st, out)
	}
	if st, err := b.deviceGet(http.DefaultClient, phone); st != 200 || err != nil {
		t.Fatalf("paired read: %d %v", st, err)
	}
	// Remove asks first, then takes effect at once, code included.
	rm := url.Values{"do": {"remove"}, "s": {s}, "npub": {npubFor(t, phone)}}
	if st, page := b.post(rm); st != 200 || !strings.Contains(page, "Remove My iPhone?") || len(b.paired()) != 1 {
		t.Fatalf("confirm: %d %s", st, page)
	}
	rm.Set("sure", "yes")
	if st, _ := b.post(rm); st != 200 || len(b.paired()) != 0 {
		t.Fatalf("remove: %d %v", st, b.paired())
	}
	if st, _, _ := b.add(phone, addOpts{code: q.Get("code")}); st != 403 || len(b.paired()) != 0 {
		t.Fatalf("removed device came back with its old code: %d", st)
	}
}

func TestArchyStrangerCannotAddADevice(t *testing.T) {
	b := newArchyBox(t)
	k := newTestKey(t)
	if st, out, _ := b.add(k, addOpts{code: "x"}); st != 503 || out["error"] != "not_set_up" {
		t.Fatalf("before the claim: %d %v", st, out)
	}
	code := b.link(b.claim()).Get("code")
	for name, c := range map[string]struct {
		k    testKey
		o    addOpts
		st   int
		code string
	}{
		"no code":       {k, addOpts{}, 403, "wrong_code"},
		"wrong code":    {k, addOpts{code: strings.Repeat("0", 32)}, 403, "wrong_code"},
		"setup code":    {k, addOpts{code: archyTestCode}, 403, "wrong_code"},
		"account key":   {b.owner, addOpts{code: code}, 409, "account_key"},
		"other vault":   {k, addOpts{code: code, vault: k.pk}, 401, "bad_auth"},
		"changed body":  {k, addOpts{code: code, signedBody: `{"v":1}`}, 401, "bad_auth"},
		"other path":    {k, addOpts{code: code, path: "/upload"}, 401, "bad_auth"},
		"old":           {k, addOpts{code: code, at: b.now.Add(-6 * time.Minute)}, 401, "bad_auth"},
		"future":        {k, addOpts{code: code, at: b.now.Add(6 * time.Minute)}, 401, "bad_auth"},
		"bad signature": {k, addOpts{code: code, forge: true}, 401, "bad_auth"},
		"unknown role":  {k, addOpts{code: code, body: `{"v":1,"role":"browser"}`}, 400, "bad_request"},
		"huge body":     {k, addOpts{code: code, body: `{"v":1,"role":"phone","name":"` + strings.Repeat("a", 5000) + `"}`}, 400, "bad_request"},
	} {
		if st, out, _ := b.add(c.k, c.o); st != c.st || out["error"] != c.code || out["ok"] != false {
			t.Errorf("%s: %d %v, want %d %s", name, st, out, c.st, c.code)
		}
	}
	b.now = b.now.Add(archyCodeTTL)
	if st, out, _ := b.add(k, addOpts{code: code}); st != 403 {
		t.Errorf("expired code: %d %v", st, out)
	}
	if got := b.paired(); len(got) != 0 {
		t.Fatalf("a stranger got in: %v", got)
	}
}

func TestArchySetupPageNeedsTheCode(t *testing.T) {
	b := newArchyBox(t)
	thief := newTestKey(t)
	claim := url.Values{"do": {"claim"}, "npub": {npubFor(t, thief)}, "node": {npubFor(t, b.node)}}
	for _, c := range []string{"", "wrong", archyTestCode[:31], archyTestCode + "0"} {
		claim.Set("code", c)
		if st, _ := b.post(claim); st != 403 {
			t.Fatalf("claim with %q: %d", c, st)
		}
	}
	if _, err := os.Stat(b.cfg.OwnerFile()); !os.IsNotExist(err) {
		t.Fatalf("owner saved: %v", err)
	}
	b.claim()
	// Claimed: not even the right code changes the owner.
	claim.Set("code", archyTestCode)
	if st, _ := b.post(claim); st != 409 {
		t.Fatalf("second claim: %d", st)
	}
	if raw, _ := os.ReadFile(b.cfg.OwnerFile()); strings.TrimSpace(string(raw)) != npubFor(t, b.owner) {
		t.Fatalf("owner is now %s", raw)
	}
	for _, do := range []string{"add", "remove", "node", ""} {
		for _, s := range []string{"", strings.Repeat("0", 64)} {
			st, page := b.post(url.Values{"do": {do}, "s": {s}, "npub": {npubFor(t, thief)}, "node": {npubFor(t, thief)}})
			if st != 403 || strings.Contains(page, "nostrvault:") || strings.Contains(page, npubFor(t, b.owner)) {
				t.Errorf("%q with session %q: %d", do, s, st)
			}
		}
	}
	if len(b.front.Devices.codes) != 0 {
		t.Error("a stranger opened a code")
	}
}

func TestArchySessionEnds(t *testing.T) {
	b := newArchyBox(t)
	s := b.claim()
	b.now = b.now.Add(archySessionTTL + time.Second)
	if st, _ := b.post(url.Values{"do": {"add"}, "s": {s}}); st != 403 {
		t.Fatalf("old session: %d", st)
	}
}

// A stranger sends wrong codes without end, all from the address everyone
// shares: the owner's right code still works.
func TestArchyWrongCodesNeverLockTheOwnerOut(t *testing.T) {
	b := newArchyBox(t)
	b.claim()
	for i := 0; i < claimMaxFailsAll+20; i++ {
		if st, _ := b.post(url.Values{"do": {"open"}, "code": {"guess" + strconv.Itoa(i)}}); st != 403 {
			t.Fatalf("guess %d: %d", i, st)
		}
	}
	if st, page := b.post(url.Values{"do": {"open"}, "code": {archyTestCode}}); st != 200 || !strings.Contains(page, "Your devices") {
		t.Fatalf("the owner after a flood: %d", st)
	}
}

// Strangers hold more connections than the box keeps: a paired device's open
// request goes on, a new one gets in, and the setup page loads.
func TestArchyConnectionFlood(t *testing.T) {
	b := newArchyBox(t)
	phone := newTestKey(t)
	if st, _, _ := b.add(phone, addOpts{code: b.link(b.claim()).Get("code")}); st != 200 {
		t.Fatal(st)
	}
	http.DefaultClient.CloseIdleConnections()

	// A paired upload under way, its body half sent.
	pr, pw := io.Pipe()
	ev := phone.sign(t, nostr.Event{Kind: 24242, CreatedAt: nostr.Timestamp(b.now.Unix()), Tags: nostr.Tags{{"t", "upload"}}})
	raw, _ := json.Marshal(ev)
	req, _ := http.NewRequest("PUT", b.base+"/upload", pr)
	req.Header.Set("Authorization", "Nostr "+base64.StdEncoding.EncodeToString(raw))
	done := make(chan error, 1)
	go func() {
		resp, err := (&http.Client{Transport: &http.Transport{}}).Do(req)
		if err == nil {
			resp.Body.Close()
			if resp.StatusCode != 200 {
				err = fmt.Errorf("status %d", resp.StatusCode)
			}
		}
		done <- err
	}()
	if _, err := pw.Write(bytes.Repeat([]byte("a"), 1000)); err != nil {
		t.Fatal(err)
	}
	time.Sleep(100 * time.Millisecond)

	addr := strings.TrimPrefix(b.base, "http://")
	var conns []net.Conn
	defer func() {
		for _, c := range conns {
			c.Close()
		}
	}()
	for i := 0; i < ArchyConnMax+50; i++ {
		c, err := net.Dial("tcp", addr)
		if err != nil {
			t.Fatal(err)
		}
		c.(*net.TCPConn).SetLinger(0)             // or the ports stay taken for other tests
		fmt.Fprint(c, "GET /health HTTP/1.1\r\n") // and never the rest
		conns = append(conns, c)
	}
	time.Sleep(200 * time.Millisecond)
	closed := 0
	for _, c := range conns {
		c.SetReadDeadline(time.Now().Add(time.Millisecond))
		_, err := c.Read(make([]byte, 1))
		if ne, ok := err.(net.Error); !ok || !ne.Timeout() {
			closed++
		}
	}
	if closed < 50 {
		t.Errorf("%d strangers' connections closed, want 50 or more", closed)
	}
	fresh := &http.Client{Transport: &http.Transport{DisableKeepAlives: true}, Timeout: 5 * time.Second}
	if err := inAFlood(func() error {
		if st, err := b.deviceGet(fresh, phone); st != 200 {
			return fmt.Errorf("%d %v", st, err)
		}
		return nil
	}); err != nil {
		t.Errorf("paired device in the flood: %v", err)
	}
	if err := inAFlood(func() error {
		req, _ := http.NewRequest("GET", b.base+"/setup", nil)
		req.Header.Set("X-Forwarded-Proto", "https")
		resp, err := fresh.Do(req)
		if err != nil {
			return err
		}
		if resp.StatusCode != 200 {
			return fmt.Errorf("status %d", resp.StatusCode)
		}
		return resp.Body.Close()
	}); err != nil {
		t.Errorf("setup page in the flood: %v", err)
	}
	pw.Write([]byte("rest"))
	pw.Close()
	if err := <-done; err != nil {
		t.Errorf("the paired upload was cut: %v", err)
	}
}

// inAFlood: at the cap one try can be the unlucky one, ten can't.
func inAFlood(try func() error) (err error) {
	for i := 0; i < 10; i++ {
		if err = try(); err == nil {
			return nil
		}
	}
	return err
}

// The owner sends the form a little after its headers, and hundreds of
// strangers connect in between.
func TestArchySlowOwnerInAFlood(t *testing.T) {
	b := newArchyBox(t)
	b.claim()
	addr := strings.TrimPrefix(b.base, "http://")
	form := url.Values{"do": {"open"}, "code": {archyTestCode}}.Encode()
	owner, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer owner.Close()
	fmt.Fprintf(owner, "POST /setup HTTP/1.1\r\nHost: x\r\nX-Forwarded-Proto: https\r\nContent-Length: %d\r\n\r\n", len(form))
	for i := 0; i < 600; i++ {
		c, err := net.Dial("tcp", addr)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
	}
	time.Sleep(100 * time.Millisecond)
	io.WriteString(owner, form)
	owner.SetReadDeadline(time.Now().Add(5 * time.Second))
	got := make([]byte, 15)
	if _, err := io.ReadFull(owner, got); err != nil || string(got) != "HTTP/1.1 200 OK" {
		t.Fatalf("the owner got %q %v", got, err)
	}
}

// Past the cap any connection may go, not always the oldest.
func TestArchyGuardClosesAtRandom(t *testing.T) {
	oldest := 0
	for i := 0; i < 300; i++ {
		g := newConnGuard(8)
		conns := make([]net.Conn, 9)
		for j := range conns {
			c, other := net.Pipe()
			defer other.Close()
			conns[j] = c
			g.add(c)
		}
		if len(g.open) != 8 || len(g.at) != 8 {
			t.Fatalf("%d open, %d placed, want 8", len(g.open), len(g.at))
		}
		if _, held := g.at[conns[0]]; !held {
			oldest++
		}
		for _, c := range conns {
			g.drop(c)
			c.Close()
		}
		if len(g.open) != 0 || len(g.at) != 0 {
			t.Fatal("connections left behind")
		}
	}
	if oldest == 0 || oldest > 100 { // 33 expected
		t.Fatalf("the oldest was closed %d times in 300", oldest)
	}
}

// The set was saved but the engine's copy wasn't (a full disk): the code is
// used all the same.
func TestArchyCodeIsUsedWhenPublishFails(t *testing.T) {
	b := newArchyBox(t)
	code := b.link(b.claim()).Get("code")
	phone, other := newTestKey(t), newTestKey(t)
	from := b.front.Devices.Engine.From
	b.front.Devices.Engine.From = filepath.Join(b.cfg.BoxDir(), "missing", "x.json")
	if st, _, _ := b.add(phone, addOpts{code: code}); st != 503 {
		t.Fatalf("add with a failing publish: %d", st)
	}
	b.front.Devices.Engine.From = from
	if st, _, _ := b.add(other, addOpts{code: code}); st != 403 {
		t.Errorf("another device on the same code: %d", st)
	}
	if st, _, _ := b.add(phone, addOpts{code: code}); st != 200 {
		t.Errorf("the same device again: %d", st)
	}
}

func TestArchyFrontRoutes(t *testing.T) {
	b := newArchyBox(t)
	c := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	health := func(want string, status int) {
		t.Helper()
		resp, err := c.Get(b.base + "/health")
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		var out map[string]any
		_ = json.NewDecoder(resp.Body).Decode(&out)
		if resp.StatusCode != status || out["state"] != want || out["app"] != "nostr-vault" || out["api"] != float64(1) {
			t.Fatalf("health %d %v, want %s", resp.StatusCode, out, want)
		}
	}
	get := func(path string) (int, http.Header) {
		t.Helper()
		req, _ := http.NewRequest("GET", b.base+path, nil)
		req.Header.Set("X-Forwarded-Proto", "https")
		resp, err := c.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode, resp.Header
	}
	health("setup", 200)
	if st, _ := get("/upload"); st != 503 {
		t.Fatalf("engine reached before the claim: %d", st)
	}
	b.claim()
	health("ready", 200)
	b.front.Health.note(false)
	health("starting", 200)
	b.now = b.now.Add(engineDownAfter + time.Second)
	health("down", 503)
	b.front.Health.note(true)
	if st, h := get("/"); st != 303 || h.Get("Location") != "/setup" {
		t.Fatalf("/ = %d %v", st, h)
	}
	if _, h := get("/setup"); h.Get("X-Frame-Options") != "DENY" || !strings.Contains(h.Get("Content-Security-Policy"), "default-src 'none'") {
		t.Fatalf("setup headers %v", h)
	}
	// Loopback, unsigned: a stranger like any other. No box API here either.
	for _, p := range []string{"/upload", "/" + strings.Repeat("a", 64), "/api/box/status", "/private"} {
		if st, _ := get(p); st != 401 {
			t.Errorf("unsigned %s: %d", p, st)
		}
	}
}

func TestArchyConfig(t *testing.T) {
	dir := t.TempDir()
	owner, thief := npubFor(t, newTestKey(t)), npubFor(t, newTestKey(t))
	load := func(extra map[string]string) (Config, error) { return ConfigFromLookup(archyEnv(dir, extra)) }
	for name, extra := range map[string]map[string]string{
		"short code":                     {"NV_SETUP_CODE": archyTestCode[:31]},
		"no code":                        {"NV_SETUP_CODE": ""},
		"no port":                        {"NV_PUBLIC_PORT": ""},
		"NV_OWNER on an unclaimed vault": {"NV_OWNER": thief},
	} {
		if _, err := load(extra); err == nil {
			t.Errorf("%s: started", name)
		}
	}
	c, err := load(map[string]string{"NV_WEB_DIR": "/web", "NV_RELAY_URL": "wss://x", "NV_ENGINE_PORT": "8081", "NV_MESH_DEVICES": "/elsewhere"})
	if err != nil || !c.Archy || c.OwnerHex != "" || c.WebDir != "" || c.RelayURL != "" || c.MoveRoot != "" || !strings.HasPrefix(c.MeshDevicesFile, c.BoxDir()) {
		t.Fatalf("%+v %v", c, err)
	}
	if err := WriteOwnerFile(c.OwnerFile(), owner); err != nil {
		t.Fatal(err)
	}
	if _, err := load(map[string]string{"NV_OWNER": thief}); err == nil {
		t.Error("NV_OWNER replaced the claimed owner")
	}
	if c, err = load(map[string]string{"NV_OWNER": owner}); err != nil || c.OwnerNpub != owner {
		t.Errorf("the same owner: %v %v", c.OwnerNpub, err)
	}
	if _, _, err := LoadVaultID(c.MeshNpubFile); err != nil {
		t.Fatal(err)
	}
	env := EngineEnv(c, "/v")
	if env["HAVEN_ARCHY"] != "1" || env["HAVEN_MESH_NPUB"] == "" {
		t.Errorf("engine env %v", env)
	}
	for k, v := range env {
		if strings.Contains(v, ".fips") || k == "HAVEN_MESH_PLAIN_PORT" || k == "HAVEN_SERVICE_URL_FROM_HOST" || k == "HAVEN_BEHIND_PROXY" {
			t.Errorf("%s=%s in Archy mode", k, v)
		}
	}
}

func TestArchyOffIsUnchanged(t *testing.T) {
	owner := npubFor(t, newTestKey(t))
	c, err := ConfigFromEnv(func(k string) string {
		return map[string]string{"NV_OWNER": owner, "NV_DATA_DIR": "/data"}[k]
	})
	if err != nil || c.Archy || c.MeshNpubFile != "/data/mesh/npub" || c.MeshDevicesFile != "/data/mesh-devices.json" || c.MoveRoot != "/mnt" {
		t.Fatalf("%+v %v", c, err)
	}
	env := EngineEnv(c, "/v")
	if _, set := env["HAVEN_ARCHY"]; set || env["HAVEN_MESH_PLAIN_PORT"] != "8081" || env["HAVEN_SERVICE_URL_FROM_HOST"] != "1" || env["HAVEN_BEHIND_PROXY"] != "1" {
		t.Fatalf("engine env %v", env)
	}
	if _, err := ConfigFromEnv(func(k string) string { return map[string]string{"NV_OWNER": owner, "NV_MODE": "arch"}[k] }); err == nil {
		t.Error("an unknown NV_MODE started")
	}
}

func TestArchyVaultID(t *testing.T) {
	path := filepath.Join(t.TempDir(), "box", "vault-id")
	n1, h1, err := LoadVaultID(path)
	if err != nil {
		t.Fatal(err)
	}
	if n2, h2, err := LoadVaultID(path); err != nil || n1 != n2 || h1 != h2 {
		t.Fatalf("the vault ID changed: %s %s %v", n1, n2, err)
	}
	if b, _ := os.ReadFile(path); strings.TrimSpace(string(b)) != n1 {
		t.Fatalf("file holds %q", b)
	}
	if err := CheckWritable(filepath.Dir(path)); err != nil {
		t.Fatal(err)
	}
	os.Chmod(filepath.Dir(path), 0o500)
	if err := CheckWritable(filepath.Dir(path)); err == nil {
		t.Error("a read-only data folder passed")
	}
	os.Chmod(filepath.Dir(path), 0o700)
	os.WriteFile(path, []byte("broken"), 0o600)
	if _, _, err := LoadVaultID(path); err == nil {
		t.Fatal("a broken vault ID was replaced")
	}
	if b, _ := os.ReadFile(path); string(b) != "broken" {
		t.Fatal("a broken vault ID was overwritten")
	}
}

func TestArchyHostHint(t *testing.T) {
	for in, want := range map[string]string{
		"192.168.1.20:8790": "192.168.1.20", "10.0.0.5": "10.0.0.5", "Archy.local:8790": "archy.local",
		"127.0.0.1:8790": "", "8.8.8.8": "", "[fd00::1]:8790": "", "vault.example.com": "", "abc.onion": "", "a&b.local": "", ".local": "",
	} {
		if got := archyHostHint(in); got != want {
			t.Errorf("%q = %q, want %q", in, got, want)
		}
	}
}

func TestArchyUnreadableSetFailsClosed(t *testing.T) {
	b := newArchyBox(t)
	os.WriteFile(b.front.Devices.Paired.Path, []byte("{"), 0o600)
	if err := b.front.Devices.Publish(); err == nil {
		t.Fatal("published from a broken paired set")
	}
	if b.front.Devices.Has(b.owner.pk) {
		t.Fatal("trusted a key from a broken set")
	}
}
