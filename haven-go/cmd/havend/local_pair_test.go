package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"io"
	"net"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"rsc.io/qr"

	"github.com/barrydeen/haven/internal/box"
)

// syncBuf is the terminal's screen.
type syncBuf struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (s *syncBuf) Write(p []byte) (int, error) { s.mu.Lock(); defer s.mu.Unlock(); return s.b.Write(p) }
func (s *syncBuf) String() string              { s.mu.Lock(); defer s.mu.Unlock(); return s.b.String() }

type termTest struct {
	t      *testing.T
	screen *syncBuf
	keys   *io.PipeWriter
	stop   chan os.Signal
	vault  net.Conn
	asks   *bufio.Scanner
	result chan error
}

func startTerm(t *testing.T, width int) *termTest {
	t.Helper()
	ours, vault := net.Pipe()
	in, keys := io.Pipe()
	tt := &termTest{t: t, screen: &syncBuf{}, keys: keys, stop: make(chan os.Signal, 1), vault: vault, asks: bufio.NewScanner(vault), result: make(chan error, 1)}
	t.Cleanup(func() { vault.Close(); keys.Close() })
	s := &pairScreen{conn: &localConn{Conn: ours, in: bufio.NewReader(ours)}, in: in, out: tt.screen, stop: tt.stop, width: func() int { return width }}
	go func() { err := s.run(); ours.Close(); tt.result <- err }()
	if a := tt.ask(); a.Op != "pair" {
		t.Fatalf("first ask %+v", a)
	}
	return tt
}

func (tt *termTest) ask() box.LocalAsk {
	tt.t.Helper()
	tt.vault.SetReadDeadline(time.Now().Add(5 * time.Second))
	var a box.LocalAsk
	if !tt.asks.Scan() || json.Unmarshal(tt.asks.Bytes(), &a) != nil {
		tt.t.Fatalf("no ask: %v; screen:\n%s", tt.asks.Err(), tt.screen)
	}
	return a
}

func (tt *termTest) tell(a box.LocalAnswer) {
	b, _ := json.Marshal(a)
	tt.vault.SetWriteDeadline(time.Now().Add(5 * time.Second))
	if _, err := tt.vault.Write(append(b, '\n')); err != nil {
		tt.t.Fatal(err)
	}
}

func (tt *termTest) end() error {
	tt.t.Helper()
	select {
	case err := <-tt.result:
		return err
	case <-time.After(5 * time.Second):
		tt.t.Fatalf("still running; screen:\n%s", tt.screen)
		return nil
	}
}

const testCode = "nvpair:v1?m=npub1u7y4y2vlzv5xvkpljqjqa4kwfkjnfxh7zkfgtdxhu5sj6yjfd0ys2n5gfd&n=Nostr%20Vault%20box&r=mac&o=npub1xtscya34g58tk0z605fvr788k263gsu6cy9x0mhnm87echrgufzsevkk5s&s=AAAAAAAAAAAAAAAAAAAAAA"

func waiting() box.LocalAnswer {
	return box.LocalAnswer{Pairing: &box.PairStatus{State: "waiting", Run: "r1", Code: testCode}}
}

func hello(name string) box.LocalAnswer {
	st := &box.PairStatus{State: "hello", Run: "r1", Words: []int{0, 1, 2046, 2047},
		Device: &box.PairDevice{Npub: "npub1phone0000000000", Name: name, Role: "phone"}}
	st.Box.Npub = "npub1boxbox000000wxyz"
	return box.LocalAnswer{Pairing: st}
}

func TestPairScreenYes(t *testing.T) {
	tt := startTerm(t, 80)
	tt.tell(waiting())
	tt.tell(hello("Logen's iPhone"))
	tt.keys.Write([]byte("yes\n"))
	if a := tt.ask(); a != (box.LocalAsk{Op: "confirm", Run: "r1", Device: "npub1phone0000000000", Role: "phone"}) {
		t.Fatalf("the yes names %+v", a)
	}
	st := hello("Logen's iPhone").Pairing
	st.State = "linked"
	tt.tell(box.LocalAnswer{Pairing: st})
	if err := tt.end(); err != nil {
		t.Fatal(err)
	}
	screen := tt.screen.String()
	// The code as a picture and as text; the name, role and words together,
	// before the question.
	for _, want := range []string{"\x1b[0;30;47m", testCode, "Linked Logen's iPhone"} {
		if !strings.Contains(screen, want) {
			t.Errorf("screen lacks %q", want)
		}
	}
	_, after, _ := strings.Cut(screen, "wants to be added.")
	block, _, asked := strings.Cut(after, "Type yes")
	for _, want := range []string{"Logen's iPhone", "Add Logen's iPhone as another of your phones.", "abandon  ability  zone  zoo"} {
		if !asked || !strings.Contains(block, want) {
			t.Errorf("the question lacks %q:\n%s", want, block)
		}
	}
}

func TestPairScreenAnythingButYesStops(t *testing.T) {
	for _, typed := range []string{"\n", "y\n", "no\n", "yes please\n"} {
		tt := startTerm(t, 80)
		tt.tell(waiting())
		tt.tell(hello("x"))
		tt.keys.Write([]byte(typed))
		if a := tt.ask(); a.Op != "cancel" {
			t.Fatalf("%q sent %+v", typed, a)
		}
		if err := tt.end(); err != errStopped {
			t.Fatalf("%q: %v", typed, err)
		}
	}
	// A closed terminal is no yes either.
	tt := startTerm(t, 80)
	tt.tell(hello("x"))
	tt.keys.Close()
	if a := tt.ask(); a.Op != "cancel" {
		t.Fatalf("a closed terminal sent %+v", a)
	}
}

func TestPairScreenCtrlCHangsUp(t *testing.T) {
	for _, state := range []box.LocalAnswer{waiting(), hello("x")} {
		tt := startTerm(t, 80)
		tt.tell(state)
		tt.stop <- os.Interrupt
		if err := tt.end(); err != errStopped {
			t.Fatal(err)
		}
		if tt.asks.Scan() {
			t.Fatalf("Ctrl-C sent %s", tt.asks.Text())
		}
	}
}

func TestPairScreenNeedsWordsAndPrintsNamesClean(t *testing.T) {
	tt := startTerm(t, 80)
	h := hello("x")
	h.Pairing.Words = []int{1, 2, 3}
	tt.tell(h)
	if err := tt.end(); err == nil || strings.Contains(tt.screen.String(), "Type yes") {
		t.Fatalf("asked with no words: %v", err)
	}
	tt = startTerm(t, 40) // too narrow for the picture: the text alone
	tt.tell(waiting())
	tt.tell(hello("\x1b[2Jevil\r\n\u202ename"))
	tt.keys.Write([]byte("\n"))
	tt.ask()
	tt.end()
	if s := tt.screen.String(); strings.ContainsAny(s, "\x1b\r\u202e") || !strings.Contains(s, "[2Jevil name wants to be added.") || !strings.Contains(s, testCode) {
		t.Fatalf("screen:\n%q", s)
	}
}

func TestPairScreenSaysWhyItEnded(t *testing.T) {
	for want, a := range map[string]box.LocalAnswer{
		"expired":        {Pairing: &box.PairStatus{State: "expired"}},
		"Another device": {Pairing: &box.PairStatus{State: "aborted", Refusal: "abort"}},
		"in place of":    {Error: box.ErrReplaced.Error()},
	} {
		tt := startTerm(t, 80)
		tt.tell(a)
		if err := tt.end(); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%s: %v", want, err)
		}
	}
	tt := startTerm(t, 80)
	tt.vault.Close()
	if err := tt.end(); err != errNoAnswer {
		t.Fatal(err)
	}
}

// The picture is the code: read back from the half blocks, square by square.
func TestTerminalQRIsTheCode(t *testing.T) {
	out, cols := terminalQR(testCode)
	q, err := qr.Encode(testCode, qr.L)
	if err != nil {
		t.Fatal(err)
	}
	if cols != q.Size+8 || cols > 80 {
		t.Fatalf("%d columns", cols)
	}
	lines := strings.Split(strings.TrimSuffix(out, "\n"), "\n")
	for i, line := range lines {
		line = strings.TrimSuffix(strings.TrimPrefix(line, "\x1b[0;30;47m"), "\x1b[0m")
		row := []rune(line)
		if len(row) != cols {
			t.Fatalf("line %d has %d columns", i, len(row))
		}
		for x, c := range row {
			top, bottom := q.Black(x-4, 2*i-4), q.Black(x-4, 2*i-3)
			if (c == '█' || c == '▀') != top || (c == '█' || c == '▄') != bottom {
				t.Fatalf("square %d,%d is %q", x, i, c)
			}
		}
	}
}
