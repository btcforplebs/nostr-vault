package main

// Reading the bunker link: typed or pasted at a prompt that doesn't show it,
// or on standard input. Never an argument, never the environment, never a file.

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"os/exec"
	"strconv"

	"github.com/barrydeen/haven/internal/linuxrelease"
)

const maxLink = 4096

func askLink(ctx context.Context) (linuxrelease.Link, error) {
	if info, err := os.Stdin.Stat(); err == nil && info.Mode()&os.ModeCharDevice != 0 {
		if err := stty("-echo"); err != nil {
			return linuxrelease.Link{}, errors.New("can't hide what you paste here, so the link isn't asked for")
		}
		defer func() { _ = stty("echo"); fmt.Println() }()
		fmt.Print("If all of that is right, paste a new bunker:// link and press Enter (it isn't shown): ")
	}
	type answer struct {
		line string
		err  error
	}
	got := make(chan answer, 1)
	go func() {
		line, err := bufio.NewReader(io.LimitReader(os.Stdin, maxLink)).ReadString('\n')
		if errors.Is(err, io.EOF) && line != "" {
			err = nil
		}
		got <- answer{line, err}
	}()
	select {
	case <-ctx.Done():
		return linuxrelease.Link{}, errors.New("stopped")
	case a := <-got:
		if a.err != nil {
			return linuxrelease.Link{}, errors.New("no bunker link was given")
		}
		return linuxrelease.ParseLink(a.line)
	}
}

func stty(arg string) error {
	cmd := exec.Command("stty", arg)
	cmd.Stdin = os.Stdin
	return cmd.Run()
}

// showPage prints a page the signer wants opened. It opens nothing itself.
func showPage(link string) {
	u, err := url.Parse(link)
	if err != nil || u.Scheme != "https" || u.Host == "" {
		fmt.Println("The signer asked to open a page that isn't https. Left out.")
		return
	}
	fmt.Println("The signer asks you to open this page:", strconv.Quote(u.String()))
}
