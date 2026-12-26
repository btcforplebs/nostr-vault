package main

import (
	"strings"

	"rsc.io/qr"
)

// terminalQR draws code as a QR in half blocks, two rows of squares a line,
// and says how many columns it takes. Its colours are set, dark on light
// with the standard 4-square margin, so it scans on a dark terminal too.
// Empty when the code can't be drawn.
func terminalQR(code string) (string, int) {
	q, err := qr.Encode(code, qr.L)
	if err != nil {
		return "", 0
	}
	const margin = 4
	n := q.Size + 2*margin
	dark := func(x, y int) bool { return q.Black(x-margin, y-margin) } // false outside the code
	var b strings.Builder
	for y := 0; y < n; y += 2 {
		b.WriteString("\x1b[0;30;47m")
		for x := 0; x < n; x++ {
			switch top, bottom := dark(x, y), dark(x, y+1); {
			case top && bottom:
				b.WriteString("█")
			case top:
				b.WriteString("▀")
			case bottom:
				b.WriteString("▄")
			default:
				b.WriteString(" ")
			}
		}
		b.WriteString("\x1b[0m\n")
	}
	return b.String(), n
}
