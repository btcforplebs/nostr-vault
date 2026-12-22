// Package qr draws a QR code as SVG. The encoder is rsc.io/qr's (README.md).
package qr

import (
	"errors"
	"fmt"
	"strings"

	"github.com/barrydeen/haven/internal/qr/coding"
)

// SVG is text as a QR code: black on white with the four-module quiet zone,
// error correction level M, scaled by whatever holds it.
func SVG(text string) (string, error) {
	enc := coding.String(text)
	v := coding.Version(coding.MinVersion)
	for ; v <= coding.MaxVersion; v++ {
		if enc.Bits(v) <= v.DataBytes(coding.M)*8 {
			break
		}
	}
	if v > coding.MaxVersion {
		return "", errors.New("text too long for a QR code")
	}
	plan, err := coding.NewPlan(v, coding.M, 0)
	if err != nil {
		return "", err
	}
	code, err := plan.Encode(enc)
	if err != nil {
		return "", err
	}
	const quiet = 4
	var b strings.Builder
	side := code.Size + 2*quiet
	fmt.Fprintf(&b, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" shape-rendering="crispEdges" role="img" aria-label="QR code"><path fill="#fff" d="M0 0h%dv%dH0z"/><path fill="#000" d="`, side, side, side, side)
	for y := 0; y < code.Size; y++ {
		for x := 0; x < code.Size; x++ {
			if code.Black(x, y) {
				fmt.Fprintf(&b, "M%d %dh1v1h-1z", x+quiet, y+quiet)
			}
		}
	}
	b.WriteString(`"/></svg>`)
	return b.String(), nil
}
