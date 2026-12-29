package main

import (
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/barrydeen/haven/internal/box"
)

// The child half: takes the port as havend does, answers one connection twice over (claim mode closes its listener,
// then the vault opens one), and says what is left in its environment.
func TestMain(m *testing.M) {
	if want := os.Getenv("NV_PORT_TEST_CHILD"); want != "" {
		n, _ := strconv.Atoi(want)
		p, err := openBoxPort(box.Config{Port: n})
		if err != nil {
			fmt.Println("error:", err)
			os.Exit(0)
		}
		fmt.Printf("left:%s%s%s\n", os.Getenv("NV_PORT_HANDED"), os.Getenv("LISTEN_PID"), os.Getenv("LISTEN_FDS"))
		for i := 0; i < 2; i++ {
			ln, err := p.listen()
			if err != nil {
				fmt.Println("error:", err)
				os.Exit(0)
			}
			c, err := ln.Accept()
			if err != nil {
				fmt.Println("error:", err)
				os.Exit(0)
			}
			fmt.Fprintf(c, "hello %d", i)
			c.Close()
			ln.Close()
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

func held(t *testing.T) (*net.TCPListener, *os.File, int) {
	t.Helper()
	ln, err := net.Listen("tcp", ":0")
	if err != nil {
		t.Fatal(err)
	}
	f, err := ln.(*net.TCPListener).File()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.Close(); ln.Close() })
	return ln.(*net.TCPListener), f, ln.Addr().(*net.TCPAddr).Port
}

// child runs this test binary as havend's stand-in; systemd's LISTEN_PID is the process's own, so a shell sets it.
func child(port int, fd *os.File, env string) *exec.Cmd {
	cmd := exec.Command("/bin/sh", "-c", env+` exec "$0"`, os.Args[0])
	cmd.Env = []string{"NV_PORT_TEST_CHILD=" + strconv.Itoa(port), "PATH=/usr/bin:/bin"}
	if fd != nil {
		cmd.ExtraFiles = []*os.File{fd}
	}
	return cmd
}

func TestTheHandedPortStaysOpen(t *testing.T) {
	for name, env := range map[string]string{
		"systemd": "export NV_PORT_HANDED=systemd LISTEN_FDS=1 LISTEN_PID=$$;",
		"parent":  "export NV_PORT_HANDED=parent;",
	} {
		t.Run(name, func(t *testing.T) {
			_, fd, port := held(t)
			cmd := child(port, fd, env)
			out, err := cmd.StdoutPipe()
			if err != nil {
				t.Fatal(err)
			}
			if err := cmd.Start(); err != nil {
				t.Fatal(err)
			}
			for i := 0; i < 2; i++ {
				c, err := net.DialTimeout("tcp", "127.0.0.1:"+strconv.Itoa(port), 30*time.Second)
				if err != nil {
					t.Fatal(err)
				}
				c.SetDeadline(time.Now().Add(10 * time.Second))
				if b, _ := io.ReadAll(c); string(b) != fmt.Sprintf("hello %d", i) {
					t.Fatalf("answer %d: %q", i, b)
				}
				c.Close()
			}
			b, _ := io.ReadAll(out)
			cmd.Wait()
			if strings.TrimSpace(string(b)) != "left:" {
				t.Fatalf("the settings are still there for the engine: %q", b)
			}
			// It has ended, and the port is still taken.
			if other, err := net.Listen("tcp", ":"+strconv.Itoa(port)); err == nil {
				other.Close()
				t.Fatal("the port was free after the vault ended")
			}
		})
	}
}

func TestNoHandedPortIsAnError(t *testing.T) {
	_, fd, port := held(t)
	for name, c := range map[string]struct {
		port int
		fd   *os.File
		env  string
		says string
	}{
		"systemd gave none":      {port, nil, "export NV_PORT_HANDED=systemd;", "didn't hand over"},
		"for another process":    {port, fd, "export NV_PORT_HANDED=systemd LISTEN_FDS=1 LISTEN_PID=1;", "didn't hand over"},
		"the parent gave none":   {port, nil, "export NV_PORT_HANDED=parent;", "the handed port"},
		"another port":           {port + 1, fd, "export NV_PORT_HANDED=parent;", "nostr-vault-setup --port"},
		"a setting nobody knows": {port, fd, "export NV_PORT_HANDED=yes;", "must be systemd or parent"},
	} {
		t.Run(name, func(t *testing.T) {
			out, _ := child(c.port, c.fd, c.env).Output()
			if !strings.HasPrefix(string(out), "error:") || !strings.Contains(string(out), c.says) {
				t.Fatalf("said %q, want an error with %q", out, c.says)
			}
		})
	}
}

func TestWithoutAHandedPortItOpensItsOwn(t *testing.T) {
	free, err := net.Listen("tcp", ":0")
	if err != nil {
		t.Fatal(err)
	}
	n := free.Addr().(*net.TCPAddr).Port
	free.Close()
	p, err := openBoxPort(box.Config{Port: n})
	if err != nil {
		t.Fatal(err)
	}
	mine, err := p.listen()
	if err != nil {
		t.Fatal(err)
	}
	mine.Close()
}
