package main

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/barrydeen/haven/internal/box"
)

// pairScreen is one pairing on a terminal: the code, then the device's name,
// role and check words, then the person's own yes.
type pairScreen struct {
	conn  *localConn
	in    io.Reader // the terminal itself (/dev/tty)
	out   io.Writer
	stop  <-chan os.Signal
	width func() int // columns; 0 when unknown
	flush func()     // drops what was typed before the question
}

var (
	errStopped = errors.New("Stopped. Nothing was added.")
	errMaybe   = errors.New("Stopped while the device was being added. List the devices to see whether it was.")
)

type pairAnswer struct {
	box.LocalAnswer
	err error
}

func (s *pairScreen) run() error {
	_ = s.conn.send(box.LocalAsk{Op: "pair"}) // a hang-up shows in read
	answers := make(chan pairAnswer)
	done := make(chan struct{})
	defer close(done)
	go func() {
		for {
			a, err := s.conn.read()
			select {
			case answers <- pairAnswer{a, err}:
			case <-done:
				return
			}
			if err != nil {
				return
			}
		}
	}()

	var typed chan string // nil until the question is asked
	var shown *box.PairStatus
	codeShown, refusal, said := false, "", false
	for {
		select {
		case <-s.stop:
			fmt.Fprintln(s.out)
			if said {
				return errMaybe
			}
			return errStopped
		case line := <-typed:
			if said {
				continue
			}
			if !strings.EqualFold(strings.TrimSpace(line), "yes") {
				_ = s.conn.send(box.LocalAsk{Op: "cancel"})
				return errStopped
			}
			said = true
			fmt.Fprintln(s.out, "Adding it…")
			// What was on this screen, so the vault can refuse if it changed.
			if err := s.conn.send(box.LocalAsk{Op: "confirm", Run: shown.Run, Device: shown.Device.Npub, Role: shown.Device.Role}); err != nil {
				return errMaybe
			}
		case a := <-answers:
			if a.err != nil {
				if said {
					return errMaybe
				}
				return a.err
			}
			if a.Error != "" {
				if shown != nil {
					fmt.Fprintln(s.out)
				}
				return errors.New(a.Error)
			}
			st := a.Pairing
			if st == nil {
				return errNoAnswer
			}
			if st.Refusal != refusal {
				refusal = st.Refusal
				if line := refusalLine(refusal); line != "" {
					fmt.Fprintln(s.out, "\n"+line)
				}
			}
			switch st.State {
			case "waiting":
				if !codeShown {
					codeShown = true
					s.showCode(st.Code)
				}
			case "hello":
				if shown != nil {
					continue
				}
				words := box.PairWords(st.Words)
				if st.Device == nil || words == nil || box.PairRoleConfirmText(st.Device.Role, "x") == "" {
					return errors.New("the vault sent no check words, so nothing was added")
				}
				shown = st
				s.showDevice(st, words)
				if s.flush != nil {
					s.flush()
				}
				typed = make(chan string, 1)
				go func(ch chan<- string) {
					line, _ := bufio.NewReader(s.in).ReadString('\n')
					ch <- line
				}(typed)
			case "linked":
				if st.Unsaved {
					fmt.Fprintf(s.out, "\nLinked %s, but Nostr Vault couldn't save the change, so it can't reach your vault yet.\nNostr Vault keeps trying. Check that the disk isn't full or read-only.\nTap They match on it too, then Add.\n", deviceName(st.Device.Name))
					return nil
				}
				fmt.Fprintf(s.out, "\nLinked %s. Tap They match on it too, then Add.\n", deviceName(st.Device.Name))
				return nil
			case "aborted":
				return errors.New("\nAnother device tried to use this code. Nothing was added. Start again, and only show the code to your own device.")
			default:
				return errors.New("\nThis code has expired. Nothing was added. Run it again for a new one.")
			}
		}
	}
}

func (s *pairScreen) showCode(code string) {
	fmt.Fprint(s.out, "On your phone, open Nostr Vault: Vault Mesh › Add a device, then scan this code.\nOnly show it to your own device.\n\n")
	qr, need := terminalQR(code)
	if w := s.width(); qr != "" && (w == 0 || w >= need) {
		fmt.Fprintln(s.out, qr)
		fmt.Fprintln(s.out, "Can't scan it? Paste this into the phone instead:")
	} else {
		fmt.Fprintf(s.out, "This window is too narrow for the picture (it needs %d columns). Paste this into the phone,\nor stop with Ctrl-C, widen the window and run it again:\n", need)
	}
	fmt.Fprintf(s.out, "\n%s\n\nThe code works for 3 minutes. Waiting for the phone… (Ctrl-C stops)\n", code)
}

// showDevice puts everything the yes is about in one place.
func (s *pairScreen) showDevice(st *box.PairStatus, words []string) {
	name := deviceName(st.Device.Name)
	fmt.Fprintf(s.out, "\n%s wants to be added.\n\n", name)
	fmt.Fprintf(s.out, "  Device:  %s, %s\n", name, box.PairShortAddress(st.Device.Npub))
	fmt.Fprintf(s.out, "  Role:    %s\n", box.PairRoleConfirmText(st.Device.Role, name))
	fmt.Fprintf(s.out, "  Words:   %s\n\n", strings.Join(words, "  "))
	fmt.Fprintf(s.out, "Check that your phone shows the same four words and %s.\n", box.PairShortAddress(st.Box.Npub))
	fmt.Fprint(s.out, "Type yes to add it, or anything else to stop: ")
}

// refusalLine: a phone that tried and was turned away while the code waits
// (the phones' and web app's lines, web-vault/src/net/mesh-pairing.js).
func refusalLine(why string) string {
	switch why {
	case "otherOwner":
		return "A device signed in to another account tried the code. Only the owner's devices can be linked here: sign in as the owner on it."
	case "switchTo":
		return "That device belongs to another account on this box. Pair it from the web app, signed in as that account."
	case "refuseOtherRole":
		return "That device is already added here as something else. Remove it first, then pair it again."
	}
	return ""
}
