package main

import (
	"os"

	"golang.org/x/sys/unix"
)

// ttyWidth is the terminal's columns, 0 when it doesn't say.
func ttyWidth(f *os.File) int {
	ws, err := unix.IoctlGetWinsize(int(f.Fd()), unix.TIOCGWINSZ)
	if err != nil {
		return 0
	}
	return int(ws.Col)
}
