package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/barrydeen/haven/internal/linuxrelease"
	"github.com/barrydeen/haven/internal/linuxrelease/releasetest"
	"github.com/nbd-wtf/go-nostr/nip19"
)

// bench points the tool at a release on 127.0.0.1, with a gh that only copies
// the file into that release.
type bench struct {
	*testing.T
	r        *releasetest.Release
	b        *releasetest.Bunker
	dir, key string
}

func newBench(t *testing.T) bench {
	r, b := releasetest.NewRelease(t), releasetest.NewBunker(t)
	api, files, reg := releasesAPI, releaseFiles, registry
	t.Cleanup(func() { releasesAPI, releaseFiles, registry = api, files, reg })
	releasesAPI, releaseFiles, registry = r.API, r.Files, r.Registry
	dir := t.TempDir()
	var sums strings.Builder
	for n, s := range r.Sums {
		fmt.Fprintf(&sums, "%s  %s\n", s, n)
	}
	for n, s := range map[string]string{"SUMS": sums.String(), "notes": "Two fixes\n", "gh": "#!/bin/sh\necho \"$*\" >>" + dir + "/gh.log\n"} {
		if err := os.WriteFile(filepath.Join(dir, n), []byte(s), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", dir+":"+os.Getenv("PATH"))
	key, _ := nip19.EncodePublicKey(b.Key)
	return bench{t, r, b, dir, key}
}

// run gives the tool in on standard input.
func (b bench) run(cmd, in string, more ...string) error {
	b.Helper()
	p := filepath.Join(b.dir, "stdin")
	os.WriteFile(p, []byte(in), 0o600)
	f, err := os.Open(p)
	if err != nil {
		b.Fatal(err)
	}
	defer f.Close()
	old := os.Stdin
	defer func() { os.Stdin = old }()
	os.Stdin = f
	args := []string{cmd, "-tag", releasetest.Tag, "-key", b.key, "-out", b.dir}
	if cmd == "sign" {
		args = append(args, "-sums", b.dir+"/SUMS", "-notes", b.dir+"/notes", "-wait", "60s")
	}
	return run(b.Context(), append(args, more...))
}

func (b bench) read(name string) string {
	s, _ := os.ReadFile(filepath.Join(b.dir, name))
	return string(s)
}

func TestSignThenUpload(t *testing.T) {
	b := newBench(t)
	if err := b.run("sign", b.b.Link); err != nil {
		t.Fatal(err)
	}
	raw := b.read(linuxrelease.SignedName)
	if _, err := linuxrelease.Verify([]byte(raw), b.b.Key, releasetest.Tag); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(raw, b.b.Secret) {
		t.Fatal("the link's secret is in the file")
	}
	// Signing and checking publish nothing.
	if err := b.run("check", ""); err != nil || b.read("gh.log") != "" {
		t.Fatalf("%v, gh got %q", err, b.read("gh.log"))
	}
	// A second run never writes over the file, and asks for nothing.
	n := len(b.b.Asked())
	if err := b.run("sign", b.b.Link); err == nil || len(b.b.Asked()) != n || b.read(linuxrelease.SignedName) != raw {
		t.Fatalf("second run: %v", err)
	}
	if err := b.run("upload", ""); err != nil {
		t.Fatal(err)
	}
	want := "release upload " + releasetest.Tag + " " + b.dir + "/" + linuxrelease.SignedName + " -R btcforplebs/nostr-vault\n"
	if got := b.read("gh.log"); got != want {
		t.Fatalf("gh got %q, want %q", got, want)
	}
	// It is up: nothing is uploaded again. Another file there is an error.
	b.r.Set(linuxrelease.SignedName, []byte(raw))
	if err := b.run("upload", ""); err != nil || b.read("gh.log") != want {
		t.Fatalf("%v, gh got %q", err, b.read("gh.log"))
	}
	b.r.Set(linuxrelease.SignedName, []byte("other"))
	if err := b.run("check", ""); err == nil {
		t.Fatal("missed another signed file on the release")
	}
}

func TestUploadRefuses(t *testing.T) {
	b := newBench(t)
	if err := b.run("sign", b.b.Link); err != nil {
		t.Fatal(err)
	}
	b.r.Set(releasetest.Deb, []byte("another package"))
	if err := b.run("upload", ""); err == nil || b.read("gh.log") != "" {
		t.Fatalf("changed package: %v", err)
	}
	b.r.Set(releasetest.Deb, []byte("the package "+releasetest.Deb))
	path := filepath.Join(b.dir, linuxrelease.SignedName)
	os.WriteFile(path, []byte(strings.Replace(b.read(linuxrelease.SignedName), "Two", "Six", 1)), 0o644)
	if err := b.run("upload", ""); err == nil || b.read("gh.log") != "" {
		t.Fatalf("changed file: %v", err)
	}
}

func TestSignWritesNothingOnError(t *testing.T) {
	for name, c := range map[string]struct {
		in   func(b bench) string
		more []string
	}{
		"no link":        {func(bench) string { return "" }, nil},
		"a key instead":  {func(bench) string { return "nsec1secretwords" }, nil},
		"a wrong secret": {func(b bench) string { return b.b.Link + "x" }, nil},
		"another key":    {func(b bench) string { return b.b.Link }, []string{"-key", "npub1xtscya34g58tk0z605fvr788k263gsu6cy9x0mhnm87echrgufzsevkk5s"}},
		"no such kind":   {func(b bench) string { return b.b.Link }, []string{"-without", "snap"}},
	} {
		t.Run(name, func(t *testing.T) {
			b := newBench(t)
			err := b.run("sign", c.in(b), c.more...)
			if err == nil || strings.Contains(err.Error(), "secretwords") || strings.Contains(err.Error(), b.b.Secret) {
				t.Fatal(err)
			}
			if left, _ := filepath.Glob(b.dir + "/*signed*"); b.read(linuxrelease.SignedName) != "" || len(left) != 0 {
				t.Fatalf("left %v", left)
			}
			if left, _ := filepath.Glob(b.dir + "/.signed*"); len(left) != 0 {
				t.Fatalf("left %v", left)
			}
		})
	}
}

func TestSecretsOnTheCommandLine(t *testing.T) {
	for _, a := range []string{"bunker://abc?secret=words", "-notes=BUNKER://words", "nsec1words", "ncryptsec1words"} {
		if err := run(t.Context(), []string{"sign", a}); err == nil || !strings.Contains(err.Error(), "never put") || strings.Contains(err.Error(), "words") {
			t.Errorf("%q: %v", a, err)
		}
	}
	if _, err := publicKey("nsec1words"); err == nil || strings.Contains(err.Error(), "words") {
		t.Error(err)
	}
}

// The screen says whose word the image's digest is, and only when there is one.
func TestShowSaysWhoVouchesForTheImage(t *testing.T) {
	for image, want := range map[string]bool{"": false, "ghcr.io/btcforplebs/nostr-vault-linux@sha256:ab": true} {
		f, err := os.Create(filepath.Join(t.TempDir(), "out"))
		if err != nil {
			t.Fatal(err)
		}
		old := os.Stdout
		os.Stdout = f
		show(linuxrelease.List{Image: image})
		os.Stdout = old
		f.Close()
		if b, _ := os.ReadFile(f.Name()); strings.Contains(string(b), "Only GitHub vouches") != want {
			t.Errorf("image %q: %s", image, b)
		}
	}
}
