// Package linuxrelease makes, signs and checks nostr-vault-linux.signed.json,
// the list that proves a Linux release is ours. internal/box/update_check.go
// is the other side: what a vault takes. Its test
// (internal/box/signed_release_test.go) runs this package's list through it.
package linuxrelease

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/nbd-wtf/go-nostr"
)

// The same as in internal/box/update_check.go.
const (
	SignedName = "nostr-vault-linux.signed.json"
	Kind       = 30078
	D          = "app.nostrvault.linux.release"

	maxPackage = 1 << 30
	maxNotes   = 4000 // the whole event has to fit in one NIP-44 message, twice escaped
)

// List is the signed event's content.
type List struct {
	Tag     string          `json:"tag"`
	Version string          `json:"version"`
	Notes   string          `json:"notes"`
	Image   string          `json:"image,omitempty"`
	Files   map[string]File `json:"files"`
}

type File struct {
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
}

var (
	tagForm     = regexp.MustCompile(`^v\d{1,6}\.\d{1,6}\.\d{1,6}-linux$`)
	versionForm = regexp.MustCompile(`^(\d{1,6}\.\d{1,6}\.\d{1,6})\+\d{1,9}$`)
	namedFor    = regexp.MustCompile(`^nostr-vault[-_](\d+\.\d+\.\d+)(?:\+|_p)(\d+)[-_]`)
	sha256Form  = regexp.MustCompile(`^[0-9a-f]{64}$`)
	sigForm     = regexp.MustCompile(`^[0-9a-f]{128}$`)
	imageForm   = regexp.MustCompile(`^ghcr\.io/btcforplebs/nostr-vault-linux@sha256:[0-9a-f]{64}$`)
)

// Kinds are what a release holds. Each package kind has two files, one per
// machine; "image" is the Docker image.
var Kinds = []string{"deb", "rpm", "arch", "alpine", "flatpak", "image"}

// packageNames are the names a vault looks for (internal/box/update_command.go).
func packageNames(kind, version string) []string {
	switch kind {
	case "deb":
		return []string{"nostr-vault_" + version + "_amd64.deb", "nostr-vault_" + version + "_arm64.deb"}
	case "rpm":
		return perMachine("nostr-vault-"+version+"-1.", ".rpm")
	case "arch":
		return perMachine("nostr-vault-"+version+"-1-", ".pkg.tar.zst")
	case "alpine":
		return perMachine("nostr-vault-"+strings.Replace(version, "+", "_p", 1)+"-r0.", ".apk")
	case "flatpak":
		return perMachine("nostr-vault-"+version+"-", ".flatpak")
	}
	return nil
}

func perMachine(before, after string) []string {
	return []string{before + "x86_64" + after, before + "aarch64" + after}
}

// versionOf reads the one version all the packages are named for.
func versionOf(names []string) (string, error) {
	version := ""
	for _, n := range names {
		m := namedFor.FindStringSubmatch(n)
		if m == nil {
			continue
		}
		v := m[1] + "+" + m[2]
		if version != "" && v != version {
			return "", fmt.Errorf("the release has packages of two versions, %s and %s", version, v)
		}
		version = v
	}
	if version == "" {
		return "", errors.New("the release has no Nostr Vault package")
	}
	return version, nil
}

// check holds a list to the rules a vault holds it to.
func (l List) check(tag string) error {
	if !tagForm.MatchString(tag) {
		return fmt.Errorf("%q is not a Linux release tag (vX.Y.Z-linux; vaults skip betas)", tag)
	}
	v := versionForm.FindStringSubmatch(l.Version)
	if l.Tag != tag || v == nil || "v"+v[1]+"-linux" != tag {
		return fmt.Errorf("the list is for %q (version %q), not %s", l.Tag, l.Version, tag)
	}
	if l.Image != "" && !imageForm.MatchString(l.Image) {
		return fmt.Errorf("%q is not our image by digest", l.Image)
	}
	if len(l.Files) == 0 {
		return errors.New("the list names no package")
	}
	for name, f := range l.Files {
		known := slices.ContainsFunc(Kinds, func(k string) bool { return slices.Contains(packageNames(k, l.Version), name) })
		if !known {
			return fmt.Errorf("%q is not a package a vault looks for", name)
		}
		if !sha256Form.MatchString(f.SHA256) || f.Size <= 0 || f.Size > maxPackage {
			return fmt.Errorf("no good size and sha256 for %s", name)
		}
	}
	_, err := CleanNotes(l.Notes)
	return err
}

// CleanNotes checks "what's new". The owner reads it as plain text, so
// nothing invisible may be in it.
func CleanNotes(s string) (string, error) {
	s = strings.TrimSpace(strings.ReplaceAll(s, "\r\n", "\n"))
	switch {
	case s == "":
		return "", errors.New("the notes are empty")
	case len(s) > maxNotes:
		return "", fmt.Errorf("the notes are %d bytes, the most is %d", len(s), maxNotes)
	case !utf8.ValidString(s):
		return "", errors.New("the notes are not UTF-8 text")
	}
	for _, r := range s {
		if r != '\n' && r != '\u200d' && !unicode.IsGraphic(r) { // U+200D joins emoji
			return "", fmt.Errorf("the notes hold a character nobody can see (%U)", r)
		}
	}
	return s, nil
}

// event is the unsigned event for a list.
func (l List) event(key string, at nostr.Timestamp) (nostr.Event, error) {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false) // what the signer shows stays readable
	if err := enc.Encode(l); err != nil {
		return nostr.Event{}, err
	}
	return nostr.Event{PubKey: key, CreatedAt: at, Kind: Kind, Tags: nostr.Tags{{"d", D}}, Content: strings.TrimSpace(b.String())}, nil
}

// Verify checks a signed file as a vault does: signed by key, as a Linux
// release, for tag.
func Verify(raw []byte, key, tag string) (List, error) {
	var ev nostr.Event
	if err := json.Unmarshal(raw, &ev); err != nil {
		return List{}, fmt.Errorf("not a signed list: %w", err)
	}
	if ev.PubKey != key {
		return List{}, errors.New("signed by another key")
	}
	if ok, err := ev.CheckSignature(); err != nil || !ok || !ev.CheckID() {
		return List{}, errors.New("the signature does not match")
	}
	if ev.Kind != Kind || ev.Tags.GetD() != D {
		return List{}, fmt.Errorf("signed, but not as a Linux release (kind %d)", ev.Kind)
	}
	var l List
	if err := json.Unmarshal([]byte(ev.Content), &l); err != nil {
		return List{}, fmt.Errorf("the list inside can't be read: %w", err)
	}
	return l, l.check(tag)
}
