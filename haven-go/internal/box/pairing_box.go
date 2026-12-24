package box

import (
	"context"
	"errors"
	"log"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/nbd-wtf/go-nostr"
)

// Pairing is the box's two-scan pairing (Desktop Vaults plan §2.3, Tron N1,
// N4): the box is side A. The owner, signed in to the box web UI, asks for a
// code (Start); the UI shows it as a QR; the phone scans it and sends its
// hello to the finder relays; the box opens the hello (PairCrypto, nv-mesh
// holds the key), the UI shows the 4 check words, the device's name and the
// role confirm; the owner taps "They match" and Add (Confirm, one call that
// carries the role shown); the box stores the device in its paired set and
// sends the check-words ack. A box has no camera, so the ack always carries
// `w` and the phone needs its own tap too (contract §3, §5).
//
// Nothing here touches an account key, and nothing is published but the
// ack, signed by the box's mesh key. One pairing runs at a time: a new
// Start by the same account cancels the old one, and a "yes" given to the
// old one then adds nothing (PairAsk).
type Pairing struct {
	Mesh   MeshID
	Crypto PairCrypto
	Relays PairRelays
	Paired *PairedSet
	// Accounts: every account whose devices may pair (hex): the box's
	// counted accounts (Devices.counted). The caller's own account is the
	// active one; a hello for another counted account is "switchTo".
	Accounts func() []string
	// Name is what the code calls the box; "Nostr Vault box" when empty.
	Name string
	// Now is the clock (unix s); time.Now when nil.
	Now func() int64

	mu  sync.Mutex
	run *pairRun
}

// PairAsk is who asks and what their screen shows. Two screens can reach
// the same account's pairing (the web app and the box's terminal,
// local_socket.go), and a new Start replaces the old run, so an answer
// counts only for the run it was given to.
type PairAsk struct {
	Account  string // hex
	Terminal bool   // the box's own terminal, not the web app
	// Run is the PairStatus.Run shown. The terminal must send it; the web
	// app may leave it out, and then answers the web app's run only.
	Run string
	// Device (npub) and Role are the ones shown with the check words. Confirm
	// always needs Role; Device follows Run's rule.
	Device string
	Role   string
}

type pairRun struct {
	id       string // random, new for every Start
	terminal bool   // started from the box's terminal
	session  *PairingSession
	code     string
	by       string // the account that started it (npub)
	byHex    string // the same, hex: only this caller may read, confirm or cancel the run
	started  int64
	cancel   context.CancelFunc
	seen     map[string]bool
	// outcome of the last hello that did not open the session: a
	// "refuse:<why>" or "abort", for the UI
	refusal string
	// linked: the device was stored and the ack sent
	linked bool
	acked  int // relays that took the ack
	err    string
}

// PairStatus is GET /api/box/pair.
type PairStatus struct {
	// State: idle, waiting (code shown), hello (device found: confirm),
	// linked, expired, aborted; busy when another account's pairing is
	// live (nothing of it is shown).
	State string `json:"state"`
	// Run names this pairing: Confirm and Cancel send it back (PairAsk).
	Run  string `json:"run,omitempty"`
	Code string `json:"code,omitempty"`
	Box  struct {
		Npub string `json:"npub"`
	} `json:"box"`
	// StartedAt is when the code was shown; ExpiresAt when this step runs
	// out (the code's life while waiting, the confirm window after a hello).
	StartedAt int64 `json:"startedAt,omitempty"`
	ExpiresAt int64 `json:"expiresAt,omitempty"`
	// Device, Words (4 BIP-39 indexes) and ConfirmText come with a hello.
	Device      *PairDevice `json:"device,omitempty"`
	Words       []int       `json:"words,omitempty"`
	ConfirmText string      `json:"confirmText,omitempty"`
	// Refusal is the last hello's refusal word (otherOwner, switchTo…) or
	// "abort"; the UI has the wording.
	Refusal string `json:"refusal,omitempty"`
	Acked   int    `json:"acked,omitempty"`
	Error   string `json:"error,omitempty"`
	// Unsaved: in the answer to a confirm, the device was added but the mesh
	// can't let it in yet (DevicesReport.Unsaved).
	Unsaved bool `json:"unsaved,omitempty"`
}

// ErrNoMesh: nv-mesh has not made the box's key yet.
var ErrNoMesh = errors.New("the box's mesh is starting; try again in a moment")

// ErrNotReady: Confirm before a hello, or after the pairing ended.
var ErrNotReady = errors.New("no device is waiting to be added")

// ErrRoleMismatch: Confirm named another role than the hello's.
var ErrRoleMismatch = errors.New("the device's role changed; read the code again")

// ErrReplaced: the answer was for another pairing than the one running now.
var ErrReplaced = errors.New("another pairing was started in place of this one; nothing was added")

// ErrDeviceChanged: Confirm named another device than the one waiting.
var ErrDeviceChanged = errors.New("another device is waiting now; nothing was added")

// ErrNotYours: another signed-in account started the pairing that is
// running (Tron #2502 must-fix: the live code and secret, the confirm and
// the cancel are the starter's alone).
var ErrNotYours = errors.New("another account on this box is pairing a device right now; try again when it is done")

// ErrNoAck: the device was stored but no finder relay took the ack, so the
// phone will not hear back.
var ErrNoAck = errors.New("no relay took the answer to the phone; remove the device and pair again")

func (p *Pairing) now() int64 {
	if p.Now != nil {
		return p.Now()
	}
	return time.Now().Unix()
}

// Start shows a fresh code for the caller's account.
// While another account's pairing is live (code shown or a device waiting),
// it is refused: a Start would otherwise cancel that run.
func (p *Pairing) Start(ctx context.Context, ask PairAsk) (PairStatus, error) {
	npub, boxHex, ok := p.Mesh.Read()
	if !ok {
		return PairStatus{}, ErrNoMesh
	}
	byHex := strings.ToLower(ask.Account)
	byNpub := mustNpub(byHex)
	var accounts []string
	if p.Accounts != nil {
		for _, a := range p.Accounts() {
			accounts = append(accounts, mustNpub(a))
		}
	}
	now := p.now()
	secret := newPairSecret()
	name := p.Name
	if name == "" {
		name = "Nostr Vault box"
	}
	run := &pairRun{
		id:       nostr.GeneratePrivateKey()[:32],
		terminal: ask.Terminal,
		session:  NewPairingSession(secret, now, boxHex, byNpub, accounts),
		code:     BuildPairCode(PairCodeArgs{M: npub, N: name, R: "mac", O: byNpub, S: secret}),
		by:       byNpub,
		byHex:    byHex,
		started:  now,
		seen:     map[string]bool{},
	}
	lctx, cancel := context.WithCancel(context.WithoutCancel(ctx))
	run.cancel = cancel
	// The check for another account's live run and the swap happen under
	// one lock, so two Starts cannot both pass the check (Tron #2502).
	p.mu.Lock()
	if old := p.run; old != nil && old.byHex != byHex && p.live(old) {
		p.mu.Unlock()
		cancel()
		return PairStatus{State: "busy"}, ErrNotYours
	}
	if p.run != nil && p.run.cancel != nil {
		p.run.cancel()
	}
	p.run = run
	p.mu.Unlock()
	if p.Relays != nil {
		go p.listen(lctx, run, boxHex, now-30)
	}
	ask.Run = run.id
	return p.Status(ask), nil
}

// listen follows the finder relays for this run's hellos until it ends.
func (p *Pairing) listen(ctx context.Context, run *pairRun, boxHex string, since int64) {
	defer run.cancel()
	// The whole run is bounded: a code lives 180 s, then a hello has 180 s.
	ctx, cancel := context.WithTimeout(ctx, time.Duration(pairCodeLifetime+pairScanWindow+30)*time.Second)
	defer cancel()
	p.Relays.Listen(ctx, boxHex, since, func(ev *nostr.Event) {
		if p.Hello(ctx, run, ev) == "stop" {
			cancel()
		}
	})
}

// live: the run still shows a code or waits for a confirm.
func (p *Pairing) live(r *pairRun) bool {
	if r.linked {
		return false
	}
	st := r.session.State()
	return (st == "waiting" || st == "camera") && !r.session.Expired(p.now())
}

// shows: r is the run on the asker's screen.
func (r *pairRun) shows(ask PairAsk) bool {
	if r.terminal != ask.Terminal {
		return false
	}
	return r.id == ask.Run || (ask.Run == "" && !ask.Terminal)
}

// mine: the run a caller may act on, or ErrNotYours, ErrReplaced or
// ErrNotReady.
func (p *Pairing) mine(ask PairAsk) (*pairRun, error) {
	r := p.run
	if r == nil {
		return nil, ErrNotReady
	}
	if r.byHex != strings.ToLower(ask.Account) {
		return nil, ErrNotYours
	}
	if !r.shows(ask) {
		return nil, ErrReplaced
	}
	return r, nil
}

// Hello feeds one relay event to run's session. "stop" when the run is
// over (aborted, expired), else the session's outcome word. A device the
// box already pairs under another role is refused here, at the hello, so
// the owner is told before the code is spent (contract §2, Tron 1).
func (p *Pairing) Hello(ctx context.Context, run *pairRun, ev *nostr.Event) string {
	if ev == nil || ev.Kind != PairHelloKind || p.Crypto == nil {
		return "ignore:notHello"
	}
	p.mu.Lock()
	if run.seen[ev.ID] || run.linked {
		p.mu.Unlock()
		return "ignoreDuplicate"
	}
	run.seen[ev.ID] = true
	p.mu.Unlock()
	octx, cancel := context.WithTimeout(ctx, 20*time.Second)
	sender, content, err := p.Crypto.PairOpen(octx, ev)
	cancel()
	if err != nil {
		return "ignore:notHello" // not to us, bad signature, or nv-mesh is away
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if h := ParsePairHello(content); h != nil && p.Paired != nil && run.session.State() == "waiting" {
		known, _ := p.Paired.List()
		existing := make([]PairKnownDevice, 0, len(known))
		for _, k := range known {
			if k.Role != "" {
				existing = append(existing, PairKnownDevice{Npub: k.Npub, Role: k.Role})
			}
		}
		if rc := PairRoleCheck(mustNpub(sender), h.R, existing); strings.HasPrefix(rc, "refuseOtherRole:") {
			run.refusal = "refuseOtherRole"
			return "refuse:refuseOtherRole"
		}
	}
	out := run.session.ReceiveHello(sender, content, p.now())
	switch {
	case out == "abort":
		run.refusal = "abort"
		return "stop"
	case out == "expired":
		return "stop"
	case len(out) > 7 && out[:7] == "refuse:":
		run.refusal = out[7:]
	}
	return out
}

// Confirm is the owner's "They match" and Add in one: ask carries what the
// UI showed (the run, the device, its role), so a confirm never adds another
// device, or one as something else. It stores the device, then sends the
// ack. Only the account that started the run may confirm it. Callers use
// API.confirmPairing, which also hands the change on.
func (p *Pairing) Confirm(ctx context.Context, ask PairAsk) (PairStatus, error) {
	p.mu.Lock()
	run, err := p.mine(ask)
	if err != nil {
		p.mu.Unlock()
		return p.Status(ask), err
	}
	if run.session.Sender() == "" || run.linked {
		p.mu.Unlock()
		return p.Status(ask), ErrNotReady
	}
	now := p.now()
	if ask.Device != mustNpub(run.session.Sender()) && (ask.Device != "" || ask.Terminal) {
		p.mu.Unlock()
		return p.Status(ask), ErrDeviceChanged
	}
	if run.session.State() == "camera" && run.session.hello.R != ask.Role {
		p.mu.Unlock()
		return p.Status(ask), ErrRoleMismatch
	}
	out := run.session.AcceptWithoutScan(now)
	if out != "confirm" {
		p.mu.Unlock()
		return p.Status(ask), ErrNotReady
	}
	dev := cleanDevice(*run.session.Device)
	ack := run.session.Ack()
	p.mu.Unlock()

	// Seal first: a box whose mesh is away stores nothing (the phone would
	// never hear back and the code is spent either way).
	sealed, err := p.Crypto.PairAck(ctx, dev.Npub, ack)
	if err != nil {
		p.setErr(run, pairErr(err))
		return p.Status(ask), err
	}
	if p.Paired != nil {
		if err := p.Paired.Add(PairedDevice{Npub: dev.Npub, Name: dev.Name, Role: dev.Role, PairedAt: now, By: run.by}); err != nil {
			p.setErr(run, err.Error())
			return p.Status(ask), err
		}
	}
	took := 0
	if p.Relays != nil {
		took = p.Relays.Publish(ctx, sealed)
	}
	p.mu.Lock()
	run.linked, run.acked = true, took
	if took == 0 {
		run.err = ErrNoAck.Error()
	}
	p.mu.Unlock()
	if run.cancel != nil {
		run.cancel()
	}
	log.Printf("box: paired %s (%s) by two-scan pairing; ack taken by %d relays", dev.Role, PairShortAddress(dev.Npub), took)
	// This run's own status: another may have started while the ack was sent.
	var st PairStatus
	st.Box.Npub, _, _ = p.Mesh.Read()
	p.mu.Lock()
	st = p.show(run, st)
	p.mu.Unlock()
	if took == 0 {
		return st, ErrNoAck
	}
	return st, nil
}

func (p *Pairing) setErr(run *pairRun, msg string) {
	p.mu.Lock()
	run.err = msg
	p.mu.Unlock()
}

// Cancel ends the caller's pairing; nothing is stored. Another account's
// run, or one that replaced the caller's, is left alone (ErrNotYours,
// ErrReplaced).
func (p *Pairing) Cancel(ask PairAsk) (PairStatus, error) {
	p.mu.Lock()
	run, err := p.mine(ask)
	if errors.Is(err, ErrNotYours) || errors.Is(err, ErrReplaced) {
		p.mu.Unlock()
		return p.Status(ask), err
	}
	p.run = nil
	p.mu.Unlock()
	if run != nil && run.cancel != nil {
		run.cancel()
	}
	return p.Status(ask), nil
}

// Status is the caller's pairing as the UI shows it. Another account's live
// run, or the same account's on its other screen, reads as "busy" with
// nothing of it shown: no code, no secret, no device.
func (p *Pairing) Status(ask PairAsk) PairStatus {
	var st PairStatus
	st.Box.Npub, _, _ = p.Mesh.Read()
	p.mu.Lock()
	defer p.mu.Unlock()
	run := p.run
	if run == nil {
		st.State = "idle"
		return st
	}
	if run.byHex != strings.ToLower(ask.Account) || !run.shows(ask) {
		if p.live(run) {
			st.State = "busy"
		} else {
			st.State = "idle"
		}
		return st
	}
	return p.show(run, st)
}

// show fills st with run as its own UI sees it. Callers hold p.mu.
func (p *Pairing) show(run *pairRun, st PairStatus) PairStatus {
	now := p.now()
	s := run.session
	st.Run = run.id
	st.StartedAt, st.Refusal, st.Acked, st.Error = run.started, run.refusal, run.acked, run.err
	switch {
	case run.linked:
		st.State = "linked"
		dev := cleanDevice(*s.Device)
		st.Device = &dev
	case s.State() == "aborted":
		st.State = "aborted"
	case s.State() == "expired" || s.State() == "done" || s.Expired(now):
		st.State = "expired"
	case s.State() == "camera":
		st.State = "hello"
		dev := cleanDevice(PairDevice{Npub: mustNpub(s.Sender()), Name: s.hello.N, Role: s.hello.R})
		st.Device = &dev
		st.Words = PairCheckWordIndexes(s.OwnMesh, s.Sender(), s.Secret)
		st.ConfirmText = PairRoleConfirmText(dev.Role, dev.Name)
		st.ExpiresAt = s.helloAt + pairScanWindow
	default:
		st.State = "waiting"
		st.Code = run.code
		st.ExpiresAt = s.CreatedAt + pairCodeLifetime
	}
	return st
}

func cleanDevice(d PairDevice) PairDevice {
	d.Name = CleanDeviceName(d.Name)
	return d
}

// CleanDeviceName makes a name a device chose for itself safe to print next
// to the check words: spaces and line breaks become single spaces, and
// control, format and direction characters go, so it can't move the cursor,
// change colours or reorder the line.
func CleanDeviceName(name string) string {
	name = strings.Map(func(r rune) rune {
		switch {
		case unicode.IsSpace(r):
			return ' '
		case r == unicode.ReplacementChar, unicode.In(r, unicode.C, unicode.Zl, unicode.Zp):
			return -1
		}
		return r
	}, name)
	return strings.Join(strings.Fields(name), " ")
}
