//go:build !linux

package box

import (
	"errors"
	"net"
)

// peerUID: the box is Linux; elsewhere (tests, a dev build) nobody is root.
func peerUID(*net.UnixConn) (int, error) {
	return -1, errors.New("the caller's uid is only read on Linux")
}
