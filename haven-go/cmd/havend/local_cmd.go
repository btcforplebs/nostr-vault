package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/barrydeen/haven/internal/box"
)

// The box's own terminal: `havend pair`, `havend devices` and
// `havend unpair <npub>` ask the running vault over its root-only socket
// (box/local_socket.go). They read no settings and change none.

func isLocalCommand(name string) bool {
	return name == "pair" || name == "devices" || name == "unpair"
}

// localCommand runs one of them and returns the exit code.
func localCommand(args []string) int {
	var err error
	switch {
	case args[0] == "pair" && len(args) == 1:
		err = pairCommand()
	case args[0] == "devices" && len(args) == 1:
		err = devicesCommand(os.Stdout)
	case args[0] == "unpair" && len(args) == 2:
		err = unpairCommand(os.Stdout, args[1])
	default:
		err = errors.New("usage: havend pair | havend devices | havend unpair <npub>")
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return 0
}

// errNoAnswer: the vault hung up without a word, as it does on anyone but
// root, or stopped.
var errNoAnswer = errors.New("the vault didn't answer: run this as root (sudo), and check that the vault is running")

// localConn is a connection to the running vault.
type localConn struct {
	net.Conn
	in *bufio.Reader
}

// localSocketPaths: havend's runtime dir, or box/run under the data dir,
// where it falls back to (box.PrepareControlDir).
func localSocketPaths(getenv func(string) string) []string {
	dir := strings.TrimSpace(getenv("NV_BOX_RUN_DIR"))
	if dir != "" {
		return []string{box.Config{RunDir: dir}.LocalSocketPath()}
	}
	data := getenv("NV_DATA_DIR")
	if data == "" {
		data = "/data"
	}
	return []string{
		box.Config{RunDir: box.DefaultRunDir}.LocalSocketPath(),
		box.Config{DataDir: filepath.Clean(data)}.LocalSocketPath(),
	}
}

func dialLocal() (*localConn, error) {
	var last error
	for _, path := range localSocketPaths(os.Getenv) {
		c, err := net.DialTimeout("unix", path, 5*time.Second)
		if err == nil {
			return &localConn{Conn: c, in: bufio.NewReader(c)}, nil
		}
		if errors.Is(err, fs.ErrPermission) {
			return nil, errors.New("only root can do this: run it with sudo")
		}
		last = err
	}
	return nil, fmt.Errorf("the vault isn't running here, or is too old for this (%v)", last)
}

func (c *localConn) send(a box.LocalAsk) error {
	b, err := json.Marshal(a)
	if err != nil {
		return err
	}
	_, err = c.Write(append(b, '\n'))
	return err
}

func (c *localConn) read() (box.LocalAnswer, error) {
	var a box.LocalAnswer
	line, err := c.in.ReadBytes('\n')
	if err != nil {
		return a, errNoAnswer
	}
	if err := json.Unmarshal(line, &a); err != nil {
		return a, errNoAnswer
	}
	return a, nil
}

// askLocal is one ask with one answer.
func askLocal(ask box.LocalAsk) (box.LocalAnswer, error) {
	c, err := dialLocal()
	if err != nil {
		return box.LocalAnswer{}, err
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(45 * time.Second))
	// A failed send is a hang-up too: read says so.
	_ = c.send(ask)
	a, err := c.read()
	if err == nil && a.Error != "" {
		err = errors.New(a.Error)
	}
	return a, err
}

func devicesCommand(out io.Writer) error {
	a, err := askLocal(box.LocalAsk{Op: "devices"})
	if err != nil {
		return err
	}
	if a.Devices == nil {
		return errNoAnswer
	}
	writeDevices(out, *a.Devices)
	return nil
}

// roleWords are the web app's (web-vault/src/box/pair-device.js ROLE).
var roleWords = map[string]string{"mac": "computer", "phone": "phone or tablet", "homeVault": "spare phone", "browser": "browser"}

// unsavedLine is the web app's (web-vault/src/box/pair-device.js UNSAVED).
const unsavedLine = "Nostr Vault couldn't save the last change to this list, and keeps trying. Until it's saved, a device you removed can still reach your vault, and one you added can't. Check that the disk isn't full or read-only."

func writeDevices(out io.Writer, r box.DevicesReport) {
	if len(r.Devices) == 0 {
		fmt.Fprintln(out, "No devices are paired with this box.")
	} else {
		title := "Devices this box lets in:"
		if r.Unsaved {
			title = "Devices on this box's list:"
		}
		fmt.Fprintln(out, title)
	}
	for _, d := range r.Devices {
		line := deviceName(d.Name)
		if w := roleWords[d.Role]; w != "" {
			line += " (" + w + ")"
		}
		if d.PairedAt > 0 {
			line += ", added " + time.Unix(d.PairedAt, 0).Format("2006-01-02")
		}
		fmt.Fprintf(out, "\n  %s\n  %s\n", line, d.Npub)
	}
	if r.Unsaved {
		fmt.Fprintln(out, "\n"+unsavedLine)
	}
	if !r.Paired && len(r.Devices) > 0 {
		fmt.Fprintln(out, "\nThey come from your media server list. Remove one on your phone, in Vault Mesh.")
	}
}

// deviceName is safe to print: the vault cleaned it, and this does again.
func deviceName(name string) string {
	if n := box.CleanDeviceName(name); n != "" {
		return n
	}
	return "Unnamed device"
}

func unpairCommand(out io.Writer, npub string) error {
	a, err := askLocal(box.LocalAsk{Op: "unpair", Npub: npub})
	if err != nil {
		return err
	}
	return sayUnpaired(out, a)
}

// sayUnpaired: removed, or an error when the vault could not save it. The
// device then still gets in, all the way (box.DevicesReport.Unsaved).
func sayUnpaired(out io.Writer, a box.LocalAnswer) error {
	if a.Devices != nil && a.Devices.Unsaved {
		return fmt.Errorf("%s is off your list, but Nostr Vault couldn't save the change, so it can still reach your vault.\n"+
			"Nostr Vault keeps trying. Check that the disk isn't full or read-only, then run this again.", a.Removed)
	}
	fmt.Fprintf(out, "Removed %s. It loses its access to this box within a few seconds.\nRemove this box on that device too, in Vault Mesh.\n", a.Removed)
	return nil
}

// pairCommand talks to the person on the terminal itself, never through
// stdin or stdout: a pipe can't say yes for them, nor hide the words.
func pairCommand() error {
	tty, err := os.OpenFile("/dev/tty", os.O_RDWR, 0)
	if err != nil {
		return errors.New("pairing needs a terminal, to show the code and ask you: run it in one (with docker exec, add -it)")
	}
	defer tty.Close()
	c, err := dialLocal()
	if err != nil {
		return err
	}
	defer c.Close() // ends the pairing in the vault, whatever happens here
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	s := &pairScreen{conn: c, in: tty, out: tty, stop: stop, width: func() int { return ttyWidth(tty) }, flush: func() { ttyFlush(tty) }}
	return s.run()
}
