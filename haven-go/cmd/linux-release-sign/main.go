// linux-release-sign makes nostr-vault-linux.signed.json for a published Linux
// release, with one signature from a NIP-46 bunker. README.md has the steps.
//
//	linux-release-sign sign   -tag T -key NPUB -sums FILE -notes FILE [-out DIR] [-without KINDS] [-wait 5m]
//	linux-release-sign check  -tag T -key NPUB [-out DIR]
//	linux-release-sign upload -tag T -key NPUB [-out DIR]
//
// sign writes the file and publishes nothing. upload is the only command that
// changes anything online.
package main

import (
	"bytes"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/barrydeen/haven/internal/linuxrelease"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"
)

// Strings, so a test build can point them at 127.0.0.1 (-ldflags -X).
var (
	repo         = "btcforplebs/nostr-vault"
	releasesAPI  = "https://api.github.com/repos/btcforplebs/nostr-vault/releases"
	releaseFiles = "https://github.com/btcforplebs/nostr-vault/releases/download/"
	registry     = "https://ghcr.io"
)

func main() {
	log.SetOutput(io.Discard) // the relay library logs what relays send
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := run(ctx, os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "linux-release-sign:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string) error {
	// Arguments are in the process list and the shell's history.
	for _, a := range args {
		a = strings.ToLower(a)
		if strings.Contains(a, "bunker:") || strings.Contains(a, "nsec1") || strings.Contains(a, "ncryptsec1") {
			return errors.New("never put a bunker link or a key on the command line: it is in your shell's history now, so cancel that link in your signer. The tool asks for the link itself")
		}
	}
	if len(args) == 0 || !slices.Contains([]string{"sign", "check", "upload"}, args[0]) {
		return errors.New("usage: sign | check | upload, then -h for the options")
	}
	f := flag.NewFlagSet(args[0], flag.ContinueOnError)
	tag := f.String("tag", "", "the published release, vX.Y.Z-linux")
	keyText := f.String("key", "", "the release key's npub")
	dir := f.String("out", ".", "the folder "+linuxrelease.SignedName+" is in")
	var sums, notes, without *string
	var wait *time.Duration
	if args[0] == "sign" {
		sums = f.String("sums", "", "SHA256SUMS as the build made it, not downloaded from the release")
		notes = f.String("notes", "", "a text file with what's new")
		without = f.String("without", "", "what this release leaves out, by comma: "+strings.Join(linuxrelease.Kinds, ", "))
		wait = f.Duration("wait", 5*time.Minute, "how long to wait for each answer of the signer")
	}
	if err := f.Parse(args[1:]); errors.Is(err, flag.ErrHelp) {
		return nil
	} else if err != nil {
		return err
	}
	if f.NArg() > 0 {
		return errors.New("there is text after the options that belongs to none of them")
	}
	key, err := publicKey(*keyText)
	if err != nil {
		return err
	}
	src := linuxrelease.Source{API: releasesAPI, Files: releaseFiles, Registry: registry,
		Say: func(format string, a ...any) { fmt.Printf(format+"\n", a...) }}
	path := filepath.Join(*dir, linuxrelease.SignedName)
	if args[0] != "sign" {
		return checkOrUpload(ctx, src, args[0] == "upload", path, key, *tag)
	}

	if _, err := os.Lstat(path); err == nil {
		return fmt.Errorf("%s is already there: move it away first", path)
	}
	built, err := readSums(*sums)
	if err != nil {
		return err
	}
	words, err := os.ReadFile(*notes)
	if err != nil {
		return fmt.Errorf("-notes: %w", err)
	}
	var leftOut []string
	if *without != "" {
		leftOut = strings.Split(*without, ",")
	}
	list, err := src.Make(ctx, *tag, string(words), built, leftOut)
	if err != nil {
		return err
	}
	show(list)
	link, err := askLink(ctx)
	if err != nil {
		return err
	}
	raw, err := linuxrelease.Asker{Wait: *wait, Say: func(s string) { fmt.Println(s) }, OnAuth: showPage}.Sign(ctx, link, key, list)
	if err != nil {
		return fmt.Errorf("%w. No file was written", err)
	}
	if err := writeNew(path, raw); err != nil {
		return err
	}
	fmt.Printf("\nSigned: %s\nNothing is online yet. To publish it, run upload.\n", path)
	return nil
}

func checkOrUpload(ctx context.Context, src linuxrelease.Source, upload bool, path, key, tag string) error {
	raw, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	list, err := linuxrelease.Verify(raw, key, tag)
	if err != nil {
		return fmt.Errorf("%s: %w", path, err)
	}
	online, err := src.Matches(ctx, list)
	if err != nil {
		return err
	}
	show(list)
	fmt.Println("The signature is good, and it matches the published release.")
	if online {
		there, err := src.SignedFile(ctx, tag)
		if err != nil {
			return err
		}
		if !bytes.Equal(there, raw) {
			return fmt.Errorf("%s already has another %s", tag, linuxrelease.SignedName)
		}
		fmt.Println("The release already has this file.")
		return nil
	}
	if !upload {
		fmt.Println("The release does not have the file yet.")
		return nil
	}
	// No --clobber: gh refuses to replace a file. Uploading doesn't touch "Latest".
	cmd := exec.CommandContext(ctx, "gh", "release", "upload", tag, path, "-R", repo)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("gh release upload: %w", err)
	}
	fmt.Println("Uploaded. Run check once more to see that the release hands out this file.")
	return nil
}

func show(l linuxrelease.List) {
	fmt.Printf("\n%s, version %s\n\nWhat's new:\n%s\n\n", l.Tag, l.Version, l.Notes)
	names := make([]string, 0, len(l.Files))
	for n := range l.Files {
		names = append(names, n)
	}
	slices.Sort(names)
	for _, n := range names {
		fmt.Printf("%s  %10d  %s\n", l.Files[n].SHA256, l.Files[n].Size, n)
	}
	if l.Image == "" {
		fmt.Print("Docker image: none\n\n")
		return
	}
	fmt.Printf("Docker image: %s\nOnly GitHub vouches for this image: it was not compared with a build of our own.\n\n", l.Image)
}

func publicKey(s string) (string, error) {
	if kind, v, err := nip19.Decode(s); err == nil && kind == "npub" {
		s, _ = v.(string)
	}
	if !nostr.IsValidPublicKey(s) {
		return "", errors.New("-key needs the release key's npub")
	}
	return s, nil
}

var sumLine = regexp.MustCompile(`^([0-9a-f]{64}) [ *](?:\./)?(\S+)$`)

func readSums(path string) (map[string]string, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("-sums: %w", err)
	}
	sums := map[string]string{}
	for line := range strings.Lines(string(b)) {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		m := sumLine.FindStringSubmatch(line)
		if m == nil {
			return nil, fmt.Errorf("-sums: %s is not a SHA256SUMS file", path)
		}
		if old, ok := sums[m[2]]; ok && old != m[1] {
			return nil, fmt.Errorf("-sums: %s is in it twice", m[2])
		}
		sums[m[2]] = m[1]
	}
	return sums, nil
}

// writeNew writes the whole file or none, and never over another one.
func writeNew(path string, b []byte) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), ".signed-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.Write(b)
	if err = errors.Join(err, tmp.Chmod(0o644), tmp.Sync(), tmp.Close()); err != nil {
		return err
	}
	return os.Link(tmp.Name(), path)
}
