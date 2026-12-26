package box

import (
	"net"
	"os"
	"path/filepath"
	"testing"
)

func TestPeerUIDIsTheKernels(t *testing.T) {
	path := filepath.Join(t.TempDir(), "s")
	l, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go net.Dial("unix", path)
	c, err := l.AcceptUnix()
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if uid, err := peerUID(c); err != nil || uid != os.Getuid() {
		t.Fatalf("uid %d %v, want %d", uid, err, os.Getuid())
	}
}
