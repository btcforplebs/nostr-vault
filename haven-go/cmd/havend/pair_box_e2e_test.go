//go:build havend_e2e && linux

// A real pair and unpair from the terminal of an installed box: the package,
// its services and its own nv-mesh, with a test phone made here. It runs as
// root inside a throwaway container or VM only, never on a box in use: it
// pairs and removes devices there. Both sides meet on a relay this test runs
// on loopback, so the box is set up with that one alone:
//
//	nostr-vault-setup --owner <throwaway npub> --sd-ok
//	printf 'NV_MESH_RELAYS=ws://127.0.0.1:7447\nNV_DIRECTORY_RELAYS=ws://127.0.0.1:1\n' >>/etc/nostr-vault/vault.env
//	systemctl restart nostr-vault nostr-vault-mesh
//	NV_PAIR_E2E=1 ./havend.test -test.run TestPairFromTheTerminal -test.v
//
// Build it with: go test -c -tags havend_e2e -o havend.test ./cmd/havend/
package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip44"
	"golang.org/x/sys/unix"

	"github.com/barrydeen/haven/internal/box"
)

const (
	pairRelay  = "ws://127.0.0.1:7447"
	pairEngine = "http://127.0.0.1:3355"
	pairEnv    = "/etc/nostr-vault/vault.env"
)

// ptyRun is a command with a terminal of its own.
type ptyRun struct {
	t      *testing.T
	pty    *os.File
	screen *syncBuf
	exit   chan error
}

func onTerminal(t *testing.T, line string) *ptyRun {
	t.Helper()
	pty, err := os.OpenFile("/dev/ptmx", os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	fd := int(pty.Fd())
	n, err := unix.IoctlGetInt(fd, unix.TIOCGPTN)
	if err == nil {
		err = unix.IoctlSetPointerInt(fd, unix.TIOCSPTLCK, 0)
	}
	if err == nil {
		err = unix.IoctlSetWinsize(fd, unix.TIOCSWINSZ, &unix.Winsize{Row: 50, Col: 100})
	}
	if err != nil {
		t.Fatal(err)
	}
	tty, err := os.OpenFile("/dev/pts/"+strconv.Itoa(n), os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("sh", "-c", line)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = tty, tty, tty
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Setctty: true}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	tty.Close()
	r := &ptyRun{t, pty, &syncBuf{}, make(chan error, 1)}
	go io.Copy(r.screen, pty)
	go func() { r.exit <- cmd.Wait() }()
	t.Cleanup(func() { pty.Close() })
	return r
}

func (r *ptyRun) wait(want string) string {
	r.t.Helper()
	for end := time.Now().Add(30 * time.Second); time.Now().Before(end); time.Sleep(20 * time.Millisecond) {
		if s := r.screen.String(); strings.Contains(s, want) {
			return s
		}
	}
	r.t.Fatalf("no %q on the terminal:\n%s", want, r.screen)
	return ""
}

func (r *ptyRun) end() error {
	r.t.Helper()
	select {
	case err := <-r.exit:
		time.Sleep(50 * time.Millisecond) // the last lines
		return err
	case <-time.After(45 * time.Second):
		r.t.Fatalf("still running:\n%s", r.screen)
		return nil
	}
}

var codeOnScreen = regexp.MustCompile(`nvpair:v1\?\S+`)

func (r *ptyRun) code() box.PairCode {
	r.t.Helper()
	c, refusal := box.ParsePairCode(codeOnScreen.FindString(r.wait("Waiting for the phone")), "")
	if refusal != "" {
		r.t.Fatalf("the code: %s", refusal)
	}
	return c
}

func boxNpubAndHex(t *testing.T, npub string) (string, string) {
	t.Helper()
	hexKey, npub, err := box.ParseOwner(npub)
	if err != nil {
		t.Fatal(err)
	}
	return npub, hexKey
}

// scan is the phone reading the code: its hello, sealed to the box.
func (k key) scan(t *testing.T, c box.PairCode, name string) {
	t.Helper()
	_, boxHex := boxNpubAndHex(t, c.Mesh)
	ck, err := nip44.GenerateConversationKey(boxHex, k.sk)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now().Unix()
	sealed, err := nip44.Encrypt(box.PairHelloJSON(c.Secret, name, "phone", c.Owner, now), ck)
	if err != nil {
		t.Fatal(err)
	}
	ev := nostr.Event{Kind: box.PairHelloKind, CreatedAt: nostr.Timestamp(now), Tags: nostr.Tags{{"p", boxHex}}, Content: sealed}
	if err := ev.Sign(k.sk); err != nil {
		t.Fatal(err)
	}
	r, err := nostr.RelayConnect(context.Background(), pairRelay)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	if err := r.Publish(context.Background(), ev); err != nil {
		t.Fatal(err)
	}
}

// startCopy asks the engine for a copy with the phone's mesh key.
func (k key) startCopy(t *testing.T, boxHex string) (int, string, string) {
	t.Helper()
	ev := nostr.Event{Kind: 27235, CreatedAt: nostr.Now(), Tags: nostr.Tags{{"u", pairEngine + "/copy/v2/start"}, {"method", "POST"}, {"p", boxHex}}, Content: hex.EncodeToString([]byte(time.Now().String()))}
	ev.Sign(k.sk)
	b, _ := json.Marshal(ev)
	code, body := engineAsk(t, "POST", "/copy/v2/start", "Nostr "+base64.StdEncoding.EncodeToString(b))
	var out struct{ ID, Token string }
	json.Unmarshal(body, &out)
	return code, out.ID, out.Token
}

func engineAsk(t *testing.T, method, path, auth string) (int, []byte) {
	t.Helper()
	req, _ := http.NewRequest(method, pairEngine+path, nil)
	req.Header.Set("Authorization", auth)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, b
}

func setup(t *testing.T, args ...string) (string, error) {
	t.Helper()
	b, err := exec.Command("nostr-vault-setup", args...).CombinedOutput()
	return string(b), err
}

// boxState is what pairing must leave alone: the settings file and the
// running programs.
func boxState(t *testing.T) string {
	t.Helper()
	b, err := os.ReadFile(pairEnv)
	if err != nil {
		t.Fatal(err)
	}
	fi, _ := os.Stat(pairEnv)
	out := fmt.Sprintf("%x %v", b, fi.ModTime())
	for _, p := range []string{"havend", "haven-engine", "nv-mesh"} {
		pid, err := exec.Command("pgrep", "-x", p).Output()
		if err != nil {
			t.Fatalf("%s is not running", p)
		}
		out += " " + strings.TrimSpace(string(pid))
	}
	return out
}

func TestPairFromTheTerminal(t *testing.T) {
	if os.Getenv("NV_PAIR_E2E") != "1" {
		t.Skip("NV_PAIR_E2E=1 on a throwaway box only")
	}
	env, err := os.ReadFile(pairEnv)
	if err != nil || !bytes.Contains(env, []byte("NV_MESH_RELAYS="+pairRelay+"\n")) {
		t.Fatalf("the box must use %s alone (%v)", pairRelay, err)
	}
	data := "/var/lib/nostr-vault"
	relay := khatru.NewRelay()
	acks := make(chan *nostr.Event, 16)
	relay.OnEphemeralEvent = append(relay.OnEphemeralEvent, func(_ context.Context, ev *nostr.Event) { acks <- ev })
	srv := &http.Server{Addr: strings.TrimPrefix(pairRelay, "ws://"), Handler: relay}
	go srv.ListenAndServe()
	defer srv.Close()

	was := boxState(t)
	phone := newKey(t)
	files := func() (mesh, engine bool) {
		m, _ := os.ReadFile(filepath.Join(data, "mesh-devices.json"))
		e, _ := os.ReadFile(filepath.Join(data, "box", "engine-mesh-devices.json"))
		return bytes.Contains(m, []byte(phone.npub)), bytes.Contains(e, []byte(phone.npub))
	}

	// Root alone gets an answer.
	if out, err := setup(t, "--devices"); err != nil || !strings.Contains(out, "No devices") {
		t.Fatalf("root: %v %s", err, out)
	}
	for _, name := range []string{"nvvault", "nvmesh", "nobody"} {
		u, err := user.Lookup(name)
		if err != nil {
			t.Fatal(err)
		}
		out, err := exec.Command("setpriv", "--reuid="+u.Uid, "--regid="+u.Gid, "--clear-groups", "/usr/lib/nostr-vault/havend", "devices").CombinedOutput()
		if err == nil || !strings.Contains(string(out), "root") {
			t.Errorf("%s: %v %s", name, err, out)
		}
	}
	// Never paired: nothing to remove here, and it says where.
	if out, err := setup(t, "--unpair", phone.npub); err == nil || !strings.Contains(out, "on your phone") {
		t.Fatalf("unpair before pairing: %v %s", err, out)
	}

	// Ctrl-C, "no" and a piped yes add nothing, with a phone waiting.
	for _, c := range []struct{ line, keys, says string }{
		{"nostr-vault-setup --pair", "\x03", "Nothing was added"},
		{"nostr-vault-setup --pair", "no\n", "Nothing was added"},
		{"yes | nostr-vault-setup --pair", "\n", "Nothing was added"},
	} {
		r := onTerminal(t, c.line)
		phone.scan(t, r.code(), "Test phone")
		r.wait("Type yes")
		time.Sleep(time.Second) // a piped yes would have answered by now
		if m, e := files(); m || e || strings.Contains(r.screen.String(), "Adding") {
			t.Fatalf("%s added it with no yes typed:\n%s", c.line, r.screen)
		}
		r.pty.WriteString(c.keys)
		if err := r.end(); err == nil {
			t.Errorf("%s then %q ended well", c.line, c.keys)
		}
		if m, e := files(); m || e || !strings.Contains(r.screen.String(), c.says) {
			t.Fatalf("%s then %q: mesh %v, engine %v\n%s", c.line, c.keys, m, e, r.screen)
		}
	}

	// The whole pairing. A yes typed before the words doesn't count.
	for len(acks) > 0 {
		<-acks
	}
	r := onTerminal(t, "nostr-vault-setup --pair")
	c := r.code()
	_, boxHex := boxNpubAndHex(t, c.Mesh)
	r.pty.WriteString("yes\n")
	time.Sleep(300 * time.Millisecond)
	phone.scan(t, c, "\x1b[2JTest\r\nphone\u202e")
	screen := r.wait("Type yes")
	words := strings.Join(box.PairWords(box.PairCheckWordIndexes(boxHex, phone.pk, c.Secret)), "  ")
	if !strings.Contains(screen, words) || !strings.Contains(screen, "Add [2JTest phone as another of your phones.") || strings.Contains(screen, "\u202e") {
		t.Fatalf("want the phone's words %q, its role and a clean name:\n%s", words, screen)
	}
	time.Sleep(time.Second)
	if m, _ := files(); m {
		t.Fatal("the early yes added it")
	}
	r.pty.WriteString("yes\n")
	if err := r.end(); err != nil {
		t.Fatalf("pair: %v\n%s", err, r.screen)
	}
	t.Logf("the terminal:\n%s", r.screen)
	if m, e := files(); !m || !e {
		t.Fatalf("right after pairing: mesh %v, engine %v", m, e)
	}
	// The phone gets its answer from the box's mesh key.
	for heard := false; !heard; {
		select {
		case ev := <-acks:
			if ev.PubKey != boxHex {
				continue // the phone's own hello
			}
			ck, _ := nip44.GenerateConversationKey(boxHex, phone.sk)
			plain, err := nip44.Decrypt(ev.Content, ck)
			ack := box.ParsePairAck(plain)
			if err != nil || ack == nil || !ack.W || ack.D != box.PairAckDigest(c.Secret, boxHex, phone.pk, "") {
				t.Fatalf("the box's answer: %v %q", err, plain)
			}
			heard = true
		case <-time.After(10 * time.Second):
			t.Fatal("the phone got no answer")
		}
	}

	// The engine lets it copy, until it is removed.
	var status int
	var id, token string
	for i := 0; i < 20; i++ { // the engine reads its file every few seconds
		if status, id, token = phone.startCopy(t, boxHex); status == 200 {
			break
		}
		time.Sleep(500 * time.Millisecond)
	}
	if status != 200 || token == "" {
		t.Fatalf("a paired phone's copy: %d", status)
	}
	if code, b := engineAsk(t, "GET", "/copy/v2/"+id, "Bearer "+token); code != 200 {
		t.Fatalf("its token: %d %s", code, b)
	}
	if out, _ := setup(t, "--devices"); !strings.Contains(out, phone.npub) || !strings.Contains(out, "[2JTest phone (phone or tablet)") {
		t.Fatalf("devices: %s", out)
	}
	out, err := setup(t, "--unpair", phone.npub)
	if err != nil {
		t.Fatalf("unpair: %v %s", err, out)
	}
	if m, e := files(); m || e {
		t.Fatalf("right after unpairing: mesh %v, engine %v", m, e)
	}
	start := time.Now()
	for {
		code, _ := engineAsk(t, "GET", "/copy/v2/"+id, "Bearer "+token)
		if code == 401 || code == 403 {
			t.Logf("unpair: %s; the token is refused (%d) after %s", strings.TrimSpace(out), code, time.Since(start).Round(time.Millisecond))
			break
		}
		if time.Since(start) > 10*time.Second {
			t.Fatalf("a removed phone's token still works: %d", code)
		}
		time.Sleep(100 * time.Millisecond)
	}
	if code, _, _ := phone.startCopy(t, boxHex); code != 403 {
		t.Fatalf("a removed phone starts a copy: %d", code)
	}
	if out, _ := setup(t, "--devices"); !strings.Contains(out, "No devices") {
		t.Fatalf("devices after unpairing: %s", out)
	}
	if now := boxState(t); now != was {
		t.Fatalf("pairing changed the settings or restarted something:\n%s\n%s", was, now)
	}
}
