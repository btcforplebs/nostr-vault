package main

import (
	"fmt"
	"log"
	"net"
	"os"
	"strconv"
	"syscall"

	"github.com/barrydeen/haven/internal/box"
)

// firstHandedFD is where systemd puts the first socket it hands over (sd_listen_fds), and the Linux app's window too.
const firstHandedFD = 3

// boxPort is the box's port. havend opens it itself (a container), or is handed it already open by whoever keeps it
// (NV_PORT_HANDED: "systemd" for nostr-vault-port.socket, "parent" for the Flatpak's window). A port that is kept
// stays taken while havend is stopped or starting again, so no other user of the computer can serve a page there.
type boxPort struct {
	addr   string
	handed *os.File
}

// openBoxPort takes the handed port over. Told that it is handed one, havend never opens the port itself: that would
// free it again at the next stop. The settings are cleared, so the engine doesn't take them for its own.
func openBoxPort(cfg box.Config) (*boxPort, error) {
	p := &boxPort{addr: net.JoinHostPort("", strconv.Itoa(cfg.Port))}
	from, pid, fds := os.Getenv("NV_PORT_HANDED"), os.Getenv("LISTEN_PID"), os.Getenv("LISTEN_FDS")
	for _, k := range []string{"NV_PORT_HANDED", "LISTEN_PID", "LISTEN_FDS", "LISTEN_FDNAMES"} {
		os.Unsetenv(k)
	}
	switch from {
	case "":
		return p, nil
	case "systemd":
		if pid != strconv.Itoa(os.Getpid()) || fds != "1" {
			return nil, fmt.Errorf("systemd didn't hand over port %d: is another program using it? (systemctl status nostr-vault-port.socket)", cfg.Port)
		}
	case "parent":
	default:
		return nil, fmt.Errorf("NV_PORT_HANDED must be systemd or parent, not %q", from)
	}
	syscall.CloseOnExec(firstHandedFD)
	p.handed = os.NewFile(firstHandedFD, "port")
	ln, err := p.listen()
	if err != nil {
		return nil, fmt.Errorf("the handed port: %w", err)
	}
	defer ln.Close()
	if a, ok := ln.Addr().(*net.TCPAddr); !ok || a.Port != cfg.Port {
		return nil, fmt.Errorf("the handed port is %s, but NV_PORT is %d: change it with nostr-vault-setup --port %d", ln.Addr(), cfg.Port, cfg.Port)
	}
	log.Printf("box: port %d handed over by %s", cfg.Port, from)
	return p, nil
}

// listen is a listener of its own each time: claim mode closes its one, and the vault then opens another. Closing a
// handed one leaves the port open where it came from.
func (p *boxPort) listen() (net.Listener, error) {
	if p.handed == nil {
		return net.Listen("tcp", p.addr)
	}
	return net.FileListener(p.handed)
}
