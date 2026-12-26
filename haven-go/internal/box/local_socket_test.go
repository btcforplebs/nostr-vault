package box

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The box's terminal (local_socket.go), over a real Unix socket with the
// caller's uid faked: root, unless a test says otherwise.

type localBox struct {
	sock *LocalSocket
	uid  atomic.Int64
	stop func()
}

func startLocalBox(t *testing.T, api *API) *localBox {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "nvlocal") // a Unix path is short on a Mac
	if err != nil {
		t.Fatal(err)
	}
	b := &localBox{}
	b.sock = &LocalSocket{Path: filepath.Join(dir, "local.sock"), API: api, Poll: 5 * time.Millisecond,
		PeerUID: func(*net.UnixConn) (int, error) {
			if b.uid.Load() < 0 {
				return 0, errors.New("no credentials")
			}
			return int(b.uid.Load()), nil
		}}
	if b.stop, err = b.sock.Start(context.Background()); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { b.stop(); os.RemoveAll(dir) })
	return b
}

type localTerm struct {
	t  *testing.T
	c  net.Conn
	in *bufio.Scanner
}

func (b *localBox) dial(t *testing.T, ask LocalAsk) *localTerm {
	t.Helper()
	c, err := net.Dial("unix", b.sock.Path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	term := &localTerm{t, c, bufio.NewScanner(c)}
	term.in.Buffer(nil, 1<<20)
	term.send(ask)
	return term
}

func (l *localTerm) send(ask LocalAsk) {
	b, _ := json.Marshal(ask)
	l.c.Write(append(b, '\n')) // a hang-up shows in next
}

// next is the next answer; false when the vault hung up.
func (l *localTerm) next() (LocalAnswer, bool) {
	l.t.Helper()
	l.c.SetReadDeadline(time.Now().Add(5 * time.Second))
	var a LocalAnswer
	if !l.in.Scan() {
		if err := l.in.Err(); errors.Is(err, os.ErrDeadlineExceeded) {
			l.t.Fatal("no answer and no hang-up")
		}
		return a, false
	}
	if err := json.Unmarshal(l.in.Bytes(), &a); err != nil {
		l.t.Fatal(err)
	}
	return a, true
}

// state reads on to the pairing state want.
func (l *localTerm) state(want string) PairStatus {
	l.t.Helper()
	for {
		a, ok := l.next()
		if !ok || a.Pairing == nil || a.Error != "" {
			l.t.Fatalf("waiting for %s: %+v (open %v)", want, a, ok)
		}
		if a.Pairing.State == want {
			return *a.Pairing
		}
	}
}

// yes answers for what st showed, and gives the vault's answer to it.
func (l *localTerm) yes(st PairStatus) LocalAnswer {
	l.t.Helper()
	l.send(LocalAsk{Op: "confirm", Run: st.Run, Device: st.Device.Npub, Role: st.Device.Role})
	for {
		a, ok := l.next()
		if !ok {
			l.t.Fatal("hung up with no answer to the yes")
		}
		if a.Error != "" || (a.Pairing != nil && a.Pairing.State != "hello") {
			return a
		}
	}
}

func pairSecret(t *testing.T, st PairStatus) string {
	t.Helper()
	code, refusal := ParsePairCode(st.Code, "")
	if refusal != "" {
		t.Fatalf("code %q: %s", st.Code, refusal)
	}
	return code.Secret
}

func pairedNpubs(t *testing.T, api *API) []string {
	t.Helper()
	n, err := api.Pairing.Paired.Npubs()
	if err != nil {
		t.Fatal(err)
	}
	return n
}

func eventually(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for i := 0; i < 500; i++ {
		if ok() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal(what)
}

func TestLocalSocketAnswersRootOnly(t *testing.T) {
	_, _, api, _, _, _ := pairingAPI(t)
	b := startLocalBox(t, api)
	if a, ok := b.dial(t, LocalAsk{Op: "devices"}).next(); !ok || a.Devices == nil {
		t.Fatalf("root got %+v (%v)", a, ok)
	}
	// havend's own uid (the engine's), nv-mesh's and a person's.
	for _, uid := range []int64{10002, 10001, 1000} {
		b.uid.Store(uid)
		for _, op := range []string{"devices", "pair", "unpair"} {
			if a, ok := b.dial(t, LocalAsk{Op: op}).next(); ok {
				t.Errorf("uid %d got an answer to %s: %+v", uid, op, a)
			}
		}
	}
	b.uid.Store(-1)
	if a, ok := b.dial(t, LocalAsk{Op: "devices"}).next(); ok {
		t.Errorf("an unknown caller got %+v", a)
	}
	if fi, err := os.Stat(b.sock.Path); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("socket mode %v %v", fi.Mode(), err)
	}
	if st := api.Pairing.Status(PairAsk{Account: api.Auth.OwnerHex}); st.State != "idle" {
		t.Fatalf("a refused caller started a pairing: %+v", st)
	}
}

// Add and remove from the terminal go the whole way at once: the set, nv-mesh's
// file and the engine's.
func TestLocalPairThenUnpair(t *testing.T) {
	_, owner, api, _, relays, now := pairingAPI(t)
	engine := &EngineDevices{Mesh: api.Mesh, From: api.Devices.DevicesFile, To: filepath.Join(t.TempDir(), "engine.json")}
	api.Devices.Changed = func() { engine.Sync() }
	b := startLocalBox(t, api)
	phone := newTestKey(t)
	nPhone := npubOf(t, phone)

	// Never paired: the lists decide, and a remove says so and does nothing.
	if a, _ := b.dial(t, LocalAsk{Op: "unpair", Npub: nPhone}).next(); a.Error != errLocalNotSeeded.Error() || a.Removed != "" {
		t.Fatalf("unpair on a box that never paired: %+v", a)
	}

	term := b.dial(t, LocalAsk{Op: "pair"})
	st := term.state("waiting")
	<-relays.listening
	relays.in <- helloEvent(t, phone, pairSecret(t, st), "Logen's iPhone", "phone", npubOf(t, owner), now.Load())
	st = term.state("hello")
	if PairWords(st.Words) == nil || st.Device.Npub != nPhone || st.ConfirmText != "Add Logen's iPhone as another of your phones." {
		t.Fatalf("hello: %+v", st)
	}
	if a := term.yes(st); a.Error != "" || a.Pairing.State != "linked" {
		t.Fatalf("yes: %+v", a)
	}
	if eng, _ := engine.Paired(); !slices.Equal(readDevicesFile(t, api.Devices.DevicesFile), []string{nPhone}) || !slices.Equal(eng, []string{nPhone}) {
		t.Fatalf("after pairing: mesh %v, engine %v", readDevicesFile(t, api.Devices.DevicesFile), eng)
	}
	if a, _ := b.dial(t, LocalAsk{Op: "devices"}).next(); len(a.Devices.Devices) != 1 || a.Devices.Devices[0].Name != "Logen's iPhone" {
		t.Fatalf("devices: %+v", a)
	}

	if a, _ := b.dial(t, LocalAsk{Op: "unpair", Npub: npubOf(t, newTestKey(t))}).next(); a.Error != ErrDeviceNotPaired.Error() {
		t.Fatalf("unpair a stranger: %+v", a)
	}
	if a, _ := b.dial(t, LocalAsk{Op: "unpair", Npub: "nope"}).next(); a.Error == "" {
		t.Fatalf("unpair nonsense: %+v", a)
	}
	if a, _ := b.dial(t, LocalAsk{Op: "unpair", Npub: nPhone}).next(); a.Error != "" || a.Removed != nPhone {
		t.Fatalf("unpair: %+v", a)
	}
	if eng, _ := engine.Paired(); len(readDevicesFile(t, api.Devices.DevicesFile)) != 0 || len(eng) != 0 || len(pairedNpubs(t, api)) != 0 {
		t.Fatalf("after unpairing: mesh %v, engine %v, set %v", readDevicesFile(t, api.Devices.DevicesFile), eng, pairedNpubs(t, api))
	}
}

// A new start by the same account takes over; the yes given to the old
// pairing adds nothing, in both directions.
func TestLocalAndWebPairingNeverAnswerForEachOther(t *testing.T) {
	srv, owner, api, _, relays, now := pairingAPI(t)
	b := startLocalBox(t, api)
	ownerNpub := npubOf(t, owner)

	// The terminal shows a phone; the web app starts its own, and a phone
	// answers that one too.
	term := b.dial(t, LocalAsk{Op: "pair"})
	st := term.state("waiting")
	<-relays.listening
	relays.in <- helloEvent(t, newTestKey(t), pairSecret(t, st), "Terminal's", "phone", ownerNpub, now.Load())
	st = term.state("hello")
	_, web := pairStatus(t, srv, owner, "POST", "/api/box/pair", nil)
	if web.State != "waiting" || web.Run == "" || web.Run == st.Run {
		t.Fatalf("web start: %+v", web)
	}
	<-relays.listening
	webPhone := newTestKey(t)
	api.Pairing.Hello(context.Background(), api.Pairing.run, helloEvent(t, webPhone, pairSecret(t, web), "Web's", "phone", ownerNpub, now.Load()))
	if a := term.yes(st); a.Error != ErrReplaced.Error() {
		t.Fatalf("the terminal's old yes: %+v", a)
	}
	if n := pairedNpubs(t, api); len(n) != 0 {
		t.Fatalf("the terminal's old yes added %v", n)
	}
	// Even a yes sent straight at the pairing, before the terminal hears.
	for _, ask := range []PairAsk{
		{Account: owner.pk, Terminal: true, Run: st.Run, Device: st.Device.Npub, Role: "phone"},
		{Account: owner.pk, Terminal: true, Device: npubOf(t, webPhone), Role: "phone"},
		{Account: owner.pk, Terminal: true, Run: web.Run, Device: npubOf(t, webPhone), Role: "phone"},
	} {
		if _, err := api.Pairing.Confirm(context.Background(), ask); !errors.Is(err, ErrReplaced) {
			t.Fatalf("%+v: %v", ask, err)
		}
	}
	// The terminal's end left the web app's pairing alone.
	if ps := api.Pairing.Status(PairAsk{Account: owner.pk}); ps.State != "hello" || ps.Device.Name != "Web's" {
		t.Fatalf("the web app's pairing: %+v", ps)
	}

	// Now the terminal takes over from the web app.
	term = b.dial(t, LocalAsk{Op: "pair"})
	st = term.state("waiting")
	<-relays.listening
	// The web app sees nothing of it: no code to show, no device to confirm.
	if ps := api.Pairing.Status(PairAsk{Account: owner.pk}); ps.State != "busy" || ps.Code != "" || ps.Run != "" {
		t.Fatalf("web's view of the terminal's pairing: %+v", ps)
	}
	phone := newTestKey(t)
	relays.in <- helloEvent(t, phone, pairSecret(t, st), "Terminal's", "phone", ownerNpub, now.Load())
	st = term.state("hello")
	for _, body := range []string{`{"role":"phone"}`, `{"role":"phone","run":"` + web.Run + `"}`, `{"role":"phone","run":"` + st.Run + `"}`} {
		if code, _ := pairStatus(t, srv, owner, "POST", "/api/box/pair/confirm", []byte(body)); code != 409 {
			t.Fatalf("the web app's old yes %s: %d", body, code)
		}
	}
	if code, _ := pairStatus(t, srv, owner, "POST", "/api/box/pair/cancel", nil); code != 409 {
		t.Fatalf("the web app's old cancel: %d", code)
	}
	if n := pairedNpubs(t, api); len(n) != 0 {
		t.Fatalf("the web app's old yes added %v", n)
	}
	if a := term.yes(st); a.Error != "" || !slices.Equal(pairedNpubs(t, api), []string{npubOf(t, phone)}) {
		t.Fatalf("the terminal's own yes: %+v, paired %v", a, pairedNpubs(t, api))
	}
}

func TestLocalYesNamesTheDeviceShown(t *testing.T) {
	for name, change := range map[string]func(*PairStatus){
		"another device": func(st *PairStatus) { st.Device.Npub = npubOf(t, newTestKey(t)) },
		"no device":      func(st *PairStatus) { st.Device.Npub = "" },
		"another role":   func(st *PairStatus) { st.Device.Role = "mac" },
		"another run":    func(st *PairStatus) { st.Run = "0" },
		"no run":         func(st *PairStatus) { st.Run = "" },
	} {
		t.Run(name, func(t *testing.T) {
			_, owner, api, _, relays, now := pairingAPI(t)
			term := startLocalBox(t, api).dial(t, LocalAsk{Op: "pair"})
			st := term.state("waiting")
			<-relays.listening
			relays.in <- helloEvent(t, newTestKey(t), pairSecret(t, st), "x", "phone", npubOf(t, owner), now.Load())
			st = term.state("hello")
			change(&st)
			if a := term.yes(st); a.Error == "" || len(pairedNpubs(t, api)) != 0 {
				t.Fatalf("added: %+v", a)
			}
		})
	}
}

func TestLocalPairingWaitsForAnotherAccount(t *testing.T) {
	_, owner, api, _, relays, now := pairingAPI(t)
	other := newTestKey(t)
	api.Pairing.Accounts = func() []string { return []string{owner.pk, other.pk} }
	b := startLocalBox(t, api)
	ask := PairAsk{Account: other.pk}
	st, err := api.Pairing.Start(context.Background(), ask)
	if err != nil {
		t.Fatal(err)
	}
	<-relays.listening
	if a, _ := b.dial(t, LocalAsk{Op: "pair"}).next(); a.Error != errLocalBusy.Error() || a.Pairing != nil {
		t.Fatalf("the terminal over another account's pairing: %+v", a)
	}
	phone := newTestKey(t)
	relays.in <- helloEvent(t, phone, pairSecret(t, st), "Theirs", "phone", npubOf(t, other), now.Load())
	eventually(t, "the other account's pairing stopped", func() bool { return api.Pairing.Status(ask).State == "hello" })
	ask.Role = "phone"
	if _, err := api.confirmPairing(context.Background(), ask); err != nil || !slices.Equal(pairedNpubs(t, api), []string{npubOf(t, phone)}) {
		t.Fatalf("the other account's pairing did not finish: %v", err)
	}
}

const (
	nastyName = "\x1b[2J\x1b]0;x\aMy\r\nphone\u202e\u2066 \u200fgnp\u200b\u0085"
	cleanedIt = "[2J]0;xMy phone gnp"
)

func TestDeviceNamesPrintClean(t *testing.T) {
	for in, want := range map[string]string{
		nastyName:             cleanedIt,
		"Logen's iPhone":      "Logen's iPhone",
		"  Zoë’s 電話 📱 ":       "Zoë’s 電話 📱",
		"\u202e\x00\u2028":    "",
		"bad \xff\xfe bytes ": "bad bytes",
	} {
		if got := CleanDeviceName(in); got != want {
			t.Errorf("CleanDeviceName(%q) = %q, want %q", in, got, want)
		}
	}

	_, owner, api, _, relays, now := pairingAPI(t)
	b := startLocalBox(t, api)
	term := b.dial(t, LocalAsk{Op: "pair"})
	st := term.state("waiting")
	<-relays.listening
	relays.in <- helloEvent(t, newTestKey(t), pairSecret(t, st), nastyName, "phone", npubOf(t, owner), now.Load())
	st = term.state("hello")
	if st.Device.Name != cleanedIt || !strings.Contains(st.ConfirmText, "Add "+cleanedIt+" as") {
		t.Fatalf("shown: %q, %q", st.Device.Name, st.ConfirmText)
	}
	if a := term.yes(st); a.Error != "" {
		t.Fatalf("yes: %+v", a)
	}
	// Stored clean, and a name stored before this is cleaned when listed.
	list, _ := api.Pairing.Paired.List()
	if list[0].Name != cleanedIt {
		t.Fatalf("stored %q", list[0].Name)
	}
	if err := api.Pairing.Paired.Add(PairedDevice{Npub: npubOf(t, newTestKey(t)), Name: "old\x1b[31m", Role: "phone", PairedAt: 1}); err != nil {
		t.Fatal(err)
	}
	api.Devices.PairedChanged()
	if a, _ := b.dial(t, LocalAsk{Op: "devices"}).next(); a.Devices.Devices[1].Name != "old[31m" {
		t.Fatalf("listed %q", a.Devices.Devices[1].Name)
	}
}

func TestClosingTheTerminalEndsThePairing(t *testing.T) {
	_, owner, api, _, relays, now := pairingAPI(t)
	b := startLocalBox(t, api)
	idle := func() bool {
		api.Pairing.mu.Lock()
		defer api.Pairing.mu.Unlock()
		return api.Pairing.run == nil
	}
	for _, step := range []string{"waiting", "hello", "cancel", "stop"} {
		term := b.dial(t, LocalAsk{Op: "pair"})
		st := term.state("waiting")
		<-relays.listening
		secret := pairSecret(t, st)
		if step == "hello" {
			relays.in <- helloEvent(t, newTestKey(t), secret, "x", "phone", npubOf(t, owner), now.Load())
			term.state("hello")
		}
		switch step {
		case "cancel":
			term.send(LocalAsk{Op: "cancel"})
		case "stop":
			b.stop()
		default:
			term.c.Close()
		}
		eventually(t, "still pairing after "+step, idle)
	}
	if len(pairedNpubs(t, api)) != 0 {
		t.Fatal("something was added")
	}
}

func TestLocalSocketBeforeTheBoxIsReady(t *testing.T) {
	// No owner yet (claim mode).
	b := startLocalBox(t, nil)
	for _, op := range []string{"pair", "devices", "unpair"} {
		if a, ok := b.dial(t, LocalAsk{Op: op}).next(); !ok || a.Error != errLocalNoOwner.Error() {
			t.Fatalf("%s with no owner: %+v %v", op, a, ok)
		}
	}
	// No mesh key yet.
	_, _, api, _, _, _ := pairingAPI(t)
	api.Pairing.Mesh = MeshID{NpubFile: filepath.Join(t.TempDir(), "none")}
	b = startLocalBox(t, api)
	if a, _ := b.dial(t, LocalAsk{Op: "pair"}).next(); a.Error != ErrNoMesh.Error() {
		t.Fatalf("no mesh: %+v", a)
	}
}

func TestLocalSocketStartsOverAStaleSocketOnly(t *testing.T) {
	b := startLocalBox(t, nil)
	b.stop()
	l, err := net.ListenUnix("unix", &net.UnixAddr{Name: b.sock.Path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	l.SetUnlinkOnClose(false) // as a killed havend leaves it
	l.Close()
	if b.stop, err = b.sock.Start(context.Background()); err != nil {
		t.Fatal(err)
	}
	b.stop()
	os.WriteFile(b.sock.Path, []byte("a file"), 0o600)
	if _, err := b.sock.Start(context.Background()); err == nil {
		t.Fatal("took over a plain file")
	}
}

// slowRelays holds a publish until the test lets it go, as a slow finder
// relay does.
type slowRelays struct {
	*fakeRelays
	sending, release chan struct{}
}

func (s *slowRelays) Publish(ctx context.Context, ev *nostr.Event) int {
	close(s.sending)
	<-s.release
	return s.fakeRelays.Publish(ctx, ev)
}

// Another pairing may start while a yes is still being sent. The yes is
// answered for its own pairing: the device was added, and the change is
// handed on.
func TestYesIsAnsweredForItsOwnPairing(t *testing.T) {
	for _, c := range []struct {
		name         string
		otherAccount bool
		took         int
		wantErr      string
	}{
		{"same account", false, 0, ""},
		{"another account", true, 0, ""},
		{"no relay took the ack", false, -1, ErrNoAck.Error()},
	} {
		t.Run(c.name, func(t *testing.T) {
			_, owner, api, _, relays, now := pairingAPI(t)
			relays.took = c.took
			slow := &slowRelays{relays, make(chan struct{}), make(chan struct{})}
			release := sync.OnceFunc(func() { close(slow.release) })
			t.Cleanup(release)
			api.Pairing.Relays = slow
			var changed atomic.Int32
			api.Devices.Changed = func() { changed.Add(1) }
			next := PairAsk{Account: owner.pk}
			if c.otherAccount {
				other := newTestKey(t)
				next.Account = other.pk
				api.Pairing.Accounts = func() []string { return []string{owner.pk, other.pk} }
			}

			term := startLocalBox(t, api).dial(t, LocalAsk{Op: "pair"})
			st := term.state("waiting")
			<-relays.listening
			phone := newTestKey(t)
			relays.in <- helloEvent(t, phone, pairSecret(t, st), "Phone", "phone", npubOf(t, owner), now.Load())
			st = term.state("hello")
			term.send(LocalAsk{Op: "confirm", Run: st.Run, Device: st.Device.Npub, Role: st.Device.Role})
			select {
			case <-slow.sending:
			case <-time.After(5 * time.Second):
				t.Fatal("the yes was never sent")
			}
			second, err := api.Pairing.Start(context.Background(), next)
			if err != nil || second.State != "waiting" || second.Run == st.Run {
				t.Fatalf("second start: %+v %v", second, err)
			}
			release()

			a, ok := term.next()
			if !ok || a.Pairing == nil || a.Error != c.wantErr {
				t.Fatalf("answer to the yes: %+v (open %v), want error %q", a, ok, c.wantErr)
			}
			if a.Pairing.State != "linked" || a.Pairing.Run != st.Run || a.Pairing.Device == nil || a.Pairing.Device.Npub != npubOf(t, phone) {
				t.Errorf("answer to the yes: %+v, want this phone linked in run %s", *a.Pairing, st.Run)
			}
			if a.Pairing.Code != "" {
				t.Error("the answer shows the other pairing's code")
			}
			if n := changed.Load(); n != 1 {
				t.Errorf("the change was handed on %d times, want 1", n)
			}
			want := []string{npubOf(t, phone)}
			if got := pairedNpubs(t, api); !slices.Equal(got, want) {
				t.Errorf("paired %v, want %v", got, want)
			}
			if got := readDevicesFile(t, api.Devices.DevicesFile); !slices.Equal(got, want) {
				t.Errorf("mesh file %v, want %v", got, want)
			}
			// The second pairing goes on untouched.
			if ps := api.Pairing.Status(next); ps.State != "waiting" || ps.Run != second.Run {
				t.Errorf("the second pairing: %+v", ps)
			}
		})
	}
}
