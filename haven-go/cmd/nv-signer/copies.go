package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The signer's own copies of the account's lists, in <state>/<pubkey>.lists.
// Entries are kept as keyed hashes, because a list's private entries are in
// here too: the file says how much of a list is left, not who is on it.

const (
	// A key made here has no lists anywhere yet, so for this long its first
	// ones aren't asked about.
	newFor = time.Hour
	// Event ids kept per list, so a deletion that names one is noticed.
	maxIDs = 50
)

type listCopy struct {
	// Entries: the hash, and when it was taken out (Unix time; 0 while it
	// is in the list).
	Entries   map[string]int64  `json:"entries"`
	Lightning map[string]string `json:"lightning,omitempty"`
	IDs       []string          `json:"ids,omitempty"`
	// Early: only signed dated before the key was made. It replaced nothing,
	// so the first one that can is still asked about.
	Early bool `json:"early,omitempty"`
}

type copies struct {
	MadeAt int64             `json:"madeAt,omitempty"`
	Lists  map[int]*listCopy `json:"lists"`
	// Sites: the websites a login other than for reading was agreed to, hidden.
	Sites []string `json:"sites,omitempty"`
	// Wallet: the link in the last wallet backup agreed to, hidden.
	Wallet string `json:"wallet,omitempty"`

	path string
	mac  []byte
}

func copiesPath(dir, pubkey string) string { return filepath.Join(dir, pubkey+".lists") }

func newCopies(dir, pubkey string) *copies {
	return &copies{Lists: map[int]*listCopy{}, path: copiesPath(dir, pubkey)}
}

// loadCopies reads the account's copies. A missing or damaged file means no
// copy, so each list is asked about once.
func loadCopies(dir, pubkey string, key []byte) *copies {
	c := newCopies(dir, pubkey)
	if data, err := os.ReadFile(c.path); err == nil {
		if json.Unmarshal(data, c) != nil {
			c = newCopies(dir, pubkey)
		}
	}
	if c.Lists == nil {
		c.Lists = map[int]*listCopy{}
	}
	for kind, l := range c.Lists {
		if l == nil || l.Entries == nil {
			delete(c.Lists, kind)
		}
	}
	h := hmac.New(sha256.New, key)
	h.Write([]byte("nv-signer list copies v1"))
	c.mac = h.Sum(nil)
	return c
}

func (c *copies) isNew(now time.Time) bool {
	age := now.Unix() - c.MadeAt
	return c.MadeAt != 0 && age >= 0 && age < int64(newFor/time.Second)
}

// inMade: a key made here that hasn't signed a profile, a follow list or a
// relay list yet. The window reads the same from the file (nv_keys.py, made)
// and tells the page, which then offers a new person's first steps.
func (c *copies) inMade() bool {
	return c.MadeAt != 0 && c.Lists[0] == nil && c.Lists[3] == nil && c.Lists[10002] == nil
}

// broughtIn takes "made here" off a key someone brings in, also when it is
// here already: it may have lists elsewhere by now.
func (s *signer) broughtIn(pubkey string, key []byte) error {
	if s.account != nil && s.account.pubkey == pubkey {
		s.account.copies.MadeAt = 0 // or its next save would put it back
	}
	c := loadCopies(s.dir, pubkey, key)
	if c.MadeAt == 0 {
		return nil
	}
	c.MadeAt = 0
	return c.save()
}

func (c *copies) hide(entry string) string {
	h := hmac.New(sha256.New, c.mac)
	h.Write([]byte(entry))
	return base64.RawStdEncoding.EncodeToString(h.Sum(nil)[:12])
}

func (c *copies) hideAll(entries []string) []string {
	out := make([]string, 0, len(entries))
	for _, e := range entries {
		out = append(out, c.hide(e))
	}
	slices.Sort(out)
	return slices.Compact(out)
}

// keep remembers a signed list. After a yes the new version is the copy.
// Without a question, what it took out still counts for a while.
func (c *copies) keep(ev *nostr.Event, change *listChange, asked bool, now time.Time) error {
	old := c.Lists[ev.Kind]
	next := &listCopy{Entries: map[string]int64{}, Lightning: change.lightning, Early: change.early && !asked}
	if old != nil {
		next.IDs = old.IDs
		if !asked {
			for e, removed := range old.Entries {
				if removed == 0 {
					removed = now.Unix()
				}
				if now.Unix()-removed < int64(removedCounts/time.Second) {
					next.Entries[e] = removed
				}
			}
		}
	}
	for _, e := range change.entries {
		next.Entries[e] = 0
	}
	next.IDs = append(slices.Clone(next.IDs), ev.ID)
	if over := len(next.IDs) - maxIDs; over > 0 {
		next.IDs = next.IDs[over:]
	}
	c.Lists[ev.Kind] = next
	return c.save()
}

// keepFirst is keep for a key still in made: the record is on the disk, or
// nothing was signed and the next try starts from what was there.
func (c *copies) keepFirst(ev *nostr.Event, change *listChange, asked bool, now time.Time) error {
	old, had := c.Lists[ev.Kind]
	err := c.keep(ev, change, asked, now)
	if err != nil {
		if delete(c.Lists, ev.Kind); had {
			c.Lists[ev.Kind] = old
		}
	}
	return err
}

func (c *copies) knowsSite(site string) bool { return slices.Contains(c.Sites, c.hide(site)) }

// keepSite remembers a yes for a website.
func (c *copies) keepSite(site string) error {
	if c.knowsSite(site) {
		return nil
	}
	c.Sites = append(c.Sites, c.hide(site))
	return c.save()
}

func (c *copies) knowsWallet(link string) bool { return c.Wallet == c.hide("wallet\x00"+link) }

// keepWallet remembers a yes for a wallet link, in place of the one before.
func (c *copies) keepWallet(link string) error {
	c.Wallet = c.hide("wallet\x00" + link)
	return c.save()
}

// kindOf is the kind of a list signed here, by event id.
func (c *copies) kindOf(id string) (int, bool) {
	id = strings.ToLower(id)
	for kind, l := range c.Lists {
		if slices.Contains(l.IDs, id) {
			return kind, true
		}
	}
	return 0, false
}

// save writes the file whole or not at all.
func (c *copies) save() error {
	data, err := json.Marshal(c)
	if err != nil {
		return err
	}
	dir := filepath.Dir(c.path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".lists-*") // 0600
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(data)
	if err = errors.Join(err, f.Sync(), f.Close()); err != nil {
		return err
	}
	if err := os.Rename(f.Name(), c.path); err != nil {
		return err
	}
	if d, err := os.Open(dir); err == nil {
		_ = d.Sync() // some disks can't; the file itself is written
		_ = d.Close()
	}
	return nil
}

func removeCopies(dir, pubkey string) error {
	if err := os.Remove(copiesPath(dir, pubkey)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}
