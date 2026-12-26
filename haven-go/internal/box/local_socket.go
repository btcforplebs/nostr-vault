package box

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// LocalSocket is how the box's own terminal pairs, lists and removes devices
// with no web browser and no account key: `havend pair`, `devices` and
// `unpair` (cmd/havend/local_cmd.go; the packages' nostr-vault-setup --pair,
// --devices, --unpair) ask the running vault over a Unix socket in havend's
// runtime dir. It acts for the owner's account, through the same Pairing and
// the same add and remove as the web app (devices_paired.go).
//
// Root only: whoever is root on the box already owns the vault. The kernel
// names the caller (SO_PEERCRED), and any other uid, havend's own included
// (the engine runs as it), is hung up on without a word. That does not hold
// against a taken-over havend uid, which can write the paired set itself.
//
// One JSON line per message. `devices` and `unpair` get one answer. `pair`
// keeps the connection: each change of the pairing is sent, `confirm` and
// `cancel` come back, and a connection that ends (Ctrl-C, a closed window)
// ends the pairing with it.
type LocalSocket struct {
	Path string // Config.LocalSocketPath
	// API is nil while the box has no owner (claim mode): every ask is then
	// told so.
	API *API
	// PeerUID is the caller's uid; SO_PEERCRED when nil.
	PeerUID func(*net.UnixConn) (int, error)
	// Poll is how often a pairing is looked at; 300 ms when 0.
	Poll time.Duration
}

// LocalAsk is one message to the socket.
type LocalAsk struct {
	Op   string `json:"op"` // pair, confirm, cancel, devices, unpair
	Npub string `json:"npub,omitempty"`
	// What the terminal showed, with confirm (PairAsk).
	Run    string `json:"run,omitempty"`
	Device string `json:"device,omitempty"`
	Role   string `json:"role,omitempty"`
}

// LocalAnswer is one message from it. Error ends the connection.
type LocalAnswer struct {
	Error   string         `json:"error,omitempty"`
	Pairing *PairStatus    `json:"pairing,omitempty"`
	Devices *DevicesReport `json:"devices,omitempty"`
	Removed string         `json:"removed,omitempty"`
}

const (
	localMaxLine  = 4096
	localMaxConns = 8
	localIOWait   = 15 * time.Second
)

var (
	errLocalNoOwner = errors.New("this box has no owner yet: open its address in a browser and claim it with the setup code first")
	errLocalBusy    = errors.New("another account on this box is pairing a device right now; try again when it is done")
	// The terminal's ErrNotSeeded: it names the way out from here too.
	errLocalNotSeeded = errors.New("this box has never paired a device itself, so it lets in the devices on your media server list and can't remove one here. " +
		"Remove the device on your phone, in Vault Mesh. Or pair a phone with this box first: from then on the box keeps its own list, and devices can be removed here")
)

// LocalSocketPath is the socket, beside the engine's (EngineControlSocket).
func (c Config) LocalSocketPath() string { return filepath.Join(c.ControlDir(), "local.sock") }

// Start listens and serves until stop, which waits for the socket to close.
func (s *LocalSocket) Start(ctx context.Context) (stop func(), err error) {
	// A socket left by a killed havend; the dir is havend's alone.
	if fi, err := os.Lstat(s.Path); err == nil {
		if fi.Mode()&os.ModeSocket == 0 {
			return nil, fmt.Errorf("%s is not a socket", s.Path)
		}
		if err := os.Remove(s.Path); err != nil {
			return nil, err
		}
	}
	ln, err := net.ListenUnix("unix", &net.UnixAddr{Name: s.Path, Net: "unix"})
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(s.Path, 0o600); err != nil {
		ln.Close()
		return nil, err
	}
	ctx, cancel := context.WithCancel(ctx)
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		slots := make(chan struct{}, localMaxConns)
		for {
			c, err := ln.AcceptUnix()
			if err != nil {
				if ctx.Err() == nil && !errors.Is(err, net.ErrClosed) {
					log.Printf("box: local socket: %v", err)
					time.Sleep(time.Second)
					continue
				}
				return
			}
			select {
			case slots <- struct{}{}:
			default:
				c.Close()
				continue
			}
			wg.Add(1)
			go func() {
				defer func() { <-slots; wg.Done() }()
				s.serve(ctx, c)
			}()
		}
	}()
	return func() { cancel(); ln.Close(); wg.Wait() }, nil
}

// serve answers one connection.
func (s *LocalSocket) serve(ctx context.Context, c *net.UnixConn) {
	defer c.Close()
	peer := s.PeerUID
	if peer == nil {
		peer = peerUID
	}
	if uid, err := peer(c); err != nil || uid != 0 {
		log.Printf("box: local socket: refused uid %d (%v); it answers root only", uid, err)
		return
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer context.AfterFunc(ctx, func() { c.Close() })()

	in := bufio.NewScanner(c)
	in.Buffer(make([]byte, 0, localMaxLine), localMaxLine)
	_ = c.SetReadDeadline(time.Now().Add(localIOWait))
	var ask LocalAsk
	if !in.Scan() || json.Unmarshal(in.Bytes(), &ask) != nil {
		return
	}
	_ = c.SetReadDeadline(time.Time{})
	if s.API == nil {
		sendLocal(c, LocalAnswer{Error: errLocalNoOwner.Error()})
		return
	}
	switch ask.Op {
	case "devices":
		rep := cleanReport(s.API.Devices.Report(ctx))
		sendLocal(c, LocalAnswer{Devices: &rep})
	case "unpair":
		sendLocal(c, s.unpair(ask.Npub))
	case "pair":
		s.pair(ctx, cancel, c, in)
	default:
		sendLocal(c, LocalAnswer{Error: fmt.Sprintf("unknown ask %q", ask.Op)})
	}
}

func (s *LocalSocket) unpair(npub string) LocalAnswer {
	_, npub, err := ParseOwner(npub)
	if err != nil {
		return LocalAnswer{Error: "that isn't a device's npub (npub1…)"}
	}
	rep, err := s.API.removePaired(npub)
	if errors.Is(err, ErrNotSeeded) {
		err = errLocalNotSeeded
	}
	if err != nil {
		return LocalAnswer{Error: err.Error()}
	}
	log.Printf("box: removed %s from the box's terminal", PairShortAddress(npub))
	rep = cleanReport(rep)
	return LocalAnswer{Removed: npub, Devices: &rep}
}

// pair runs one pairing for as long as its connection lasts.
func (s *LocalSocket) pair(ctx context.Context, hangup func(), c *net.UnixConn, in *bufio.Scanner) {
	p := s.API.Pairing
	if p == nil {
		sendLocal(c, LocalAnswer{Error: "this box does not pair devices itself yet"})
		return
	}
	ask := PairAsk{Account: s.API.Auth.OwnerHex, Terminal: true}
	st, err := p.Start(ctx, ask)
	if errors.Is(err, ErrNotYours) {
		err = errLocalBusy
	}
	if err != nil {
		sendLocal(c, LocalAnswer{Error: err.Error()})
		return
	}
	ask.Run = st.Run
	// However this ends, the run ends too. A linked run has nothing to
	// cancel, and one that replaced it is left alone.
	defer p.Cancel(ask)

	asks := make(chan LocalAsk)
	go func() {
		defer hangup() // the terminal is gone
		for in.Scan() {
			var a LocalAsk
			if json.Unmarshal(in.Bytes(), &a) != nil {
				return
			}
			select {
			case asks <- a:
			case <-ctx.Done():
				return
			}
		}
	}()
	tick := time.NewTicker(orDur(s.Poll, 300*time.Millisecond))
	defer tick.Stop()
	var last []byte
	for {
		if st.Run != ask.Run {
			sendLocal(c, LocalAnswer{Error: ErrReplaced.Error()})
			return
		}
		if now, _ := json.Marshal(st); !bytes.Equal(now, last) {
			last = now
			if !sendLocal(c, LocalAnswer{Pairing: &st}) {
				return
			}
		}
		if st.State != "waiting" && st.State != "hello" {
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
			st = p.Status(ask)
		case a := <-asks:
			if a.Op != "confirm" {
				return
			}
			// What the terminal showed, not what this side holds now.
			yes := ask
			yes.Run, yes.Device, yes.Role = a.Run, a.Device, a.Role
			// Not ctx: a terminal closed after its yes must not leave the
			// device stored here with no answer sent to the phone.
			cctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), time.Minute)
			st, err := s.API.confirmPairing(cctx, yes)
			cancel()
			switch {
			case errors.Is(err, ErrNotYours):
				err = ErrReplaced
			case errors.Is(err, ErrPairedOtherRole), errors.Is(err, ErrNoAck):
			case err != nil && st.Error != "":
				err = errors.New(st.Error)
			}
			out := LocalAnswer{Pairing: &st}
			if err != nil {
				out.Error = err.Error()
			}
			sendLocal(c, out)
			return
		}
	}
}

func sendLocal(c *net.UnixConn, a LocalAnswer) bool {
	b, err := json.Marshal(a)
	if err != nil {
		return false
	}
	_ = c.SetWriteDeadline(time.Now().Add(localIOWait))
	_, err = c.Write(append(b, '\n'))
	return err == nil
}

// cleanReport: names stored before CleanDeviceName, or typed elsewhere, are
// cleaned on the way to a terminal too.
func cleanReport(r DevicesReport) DevicesReport {
	r.Devices = append([]MeshEntry(nil), r.Devices...)
	for i := range r.Devices {
		r.Devices[i].Name = CleanDeviceName(r.Devices[i].Name)
	}
	return r
}
