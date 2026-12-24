package main

import (
	"os"

	"golang.org/x/sys/unix"
)

// ttyFlush drops what was typed and not yet read, so a "yes" typed before
// the words were shown doesn't answer for them.
func ttyFlush(f *os.File) { _ = unix.IoctlSetInt(int(f.Fd()), unix.TCFLSH, unix.TCIFLUSH) }
