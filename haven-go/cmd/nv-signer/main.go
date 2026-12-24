// Command nv-signer holds the Linux app's account key and signs with it.
//
// The app's window starts it and talks to it over its stdin and stdout, one
// JSON object per line (README.md). It opens no socket and uses no network.
// It ends when its stdin closes.
package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"time"
)

// maxLine is the longest request read. A follow list of 30,000 people is
// about 2.5 MB.
const maxLine = 8 << 20

// endGrace is how long a request already running may finish once stdin has
// closed: the window waits for this program to end before it restarts.
const endGrace = 2 * time.Second

var errTooLong = errors.New("line too long")

func main() {
	state := flag.String("state", "", "folder for the signer's own list copies (0700)")
	flag.Usage = func() {
		fmt.Fprintln(os.Stderr, "nv-signer is started by the Nostr Vault app. It reads requests on stdin.")
		flag.PrintDefaults()
	}
	flag.Parse()
	// Nothing after the flags: a key or password must never be an argument.
	if *state == "" || flag.NArg() > 0 {
		flag.Usage()
		os.Exit(2)
	}
	if err := harden(); err != nil {
		fmt.Fprintln(os.Stderr, "nv-signer: can't switch off crash files, so it won't hold a key")
		os.Exit(1)
	}
	if err := serve(os.Stdin, os.Stdout, newSigner(*state, time.Now), func() {
		time.AfterFunc(endGrace, func() { os.Exit(0) })
	}); err != nil {
		os.Exit(1) // the window is gone, or the pipe broke
	}
}

// serve answers each line of in on out, in order, until in ends. ended is
// called as soon as in has ended, while a request may still be running.
func serve(in io.Reader, out io.Writer, s *signer, ended func()) error {
	type line struct {
		data []byte
		err  error
	}
	lines := make(chan line)
	go func() {
		defer close(lines)
		r := bufio.NewReaderSize(in, 64<<10)
		for {
			data, err := readLine(r, maxLine)
			if err != nil && !errors.Is(err, errTooLong) {
				ended()
				return
			}
			lines <- line{data, err}
		}
	}()
	enc := json.NewEncoder(out)
	enc.SetEscapeHTML(false)
	defer s.close()
	for l := range lines {
		res := response{Error: fail("too_long", "The request is too long.")}
		if l.err == nil {
			res = s.handle(l.data)
		}
		if err := enc.Encode(res); err != nil {
			return err
		}
	}
	return nil
}

// readLine reads up to a newline. A line over max is read to its end and
// dropped, so the next one is still understood. A last line with no newline
// is a request cut off by the window closing: it is not answered.
func readLine(r *bufio.Reader, max int) ([]byte, error) {
	var out []byte
	long := false
	for {
		part, err := r.ReadSlice('\n')
		if len(out)+len(part) > max {
			long, out = true, nil
		}
		if !long {
			out = append(out, part...)
		}
		switch {
		case errors.Is(err, bufio.ErrBufferFull):
			continue
		case err != nil:
			return nil, err
		case long:
			return nil, errTooLong
		}
		return out, nil
	}
}
