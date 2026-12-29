package trustrank

import (
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
)

// Globe-only lists (Logen 2026-11-23): the globe step (globewalk.go) reads
// lists the depth rule did not, to find ring 5 for the globe. Those lists
// must never move a feed score (their mutes would lower people in rings
// 1-3), so each one is marked here and the feed's graph is built without
// them (store_own.go).
//
// Marks are each account's own (Tron, #2489): one account's globe step must
// never take a list out of another account's feed. They are keyed by
// pubkey, not by store number, in globe_only_<account>.bin (32 bytes each),
// written whole through a temp file and a rename; PruneAccounts removes the
// file when the account signs out.

func globeMarksFile(owner string) string { return "globe_only_" + owner + ".bin" }

type globeMarks struct {
	set map[[32]byte]bool
}

// marksLocked loads owner's marks on first use. s.mu is held.
func (s *Store) marksLocked(owner string) *globeMarks {
	if m := s.globe[owner]; m != nil {
		return m
	}
	m := &globeMarks{set: s.loadSet(owner, globeMarksFile(owner))}
	if s.globe == nil {
		s.globe = map[string]*globeMarks{}
	}
	s.globe[owner] = m
	return m
}

// saveMarksLocked writes owner's marks through a temp file and a rename.
// s.mu is held.
func (s *Store) saveMarksLocked(owner string) error {
	return s.saveSet(owner, globeMarksFile(owner), s.globe[owner].set)
}

// saveSet writes a file of owner's 32-byte pubkeys whole.
func (s *Store) saveSet(owner, name string, set map[[32]byte]bool) error {
	if !validAccount(owner) {
		return fmt.Errorf("trustrank: %s is for a bad account %q", name, owner)
	}
	buf := make([]byte, 0, len(set)*32)
	for k := range set {
		buf = append(buf, k[:]...)
	}
	return writeWhole(filepath.Join(s.dir, name), buf)
}

// writeWhole writes a file through a temp file and a rename.
func writeWhole(path string, b []byte) error {
	tmp := path + ".tmp"
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	if _, err = f.Write(b); err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, path)
}

func pubkeyBytes(pk string) ([32]byte, bool) {
	var k [32]byte
	if len(pk) != 64 {
		return k, false
	}
	_, err := hex.Decode(k[:], []byte(pk))
	return k, err == nil
}

// MarkGlobe marks raters' lists as read for owner's globe only. Call it
// before their lists are stored.
func (s *Store) MarkGlobe(owner string, raters []string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	m := s.marksLocked(owner)
	changed := false
	for _, pk := range raters {
		if k, ok := pubkeyBytes(pk); ok && !m.set[k] {
			m.set[k], changed = true, true
		}
	}
	if !changed {
		return nil
	}
	return s.saveMarksLocked(owner)
}

// GlobeOnly reports whether rater's list is marked as read for owner's
// globe only.
func (s *Store) GlobeOnly(owner, rater string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	k, ok := pubkeyBytes(rater)
	return ok && s.marksLocked(owner).set[k]
}

// GlobeMarks is how many lists are marked for owner.
func (s *Store) GlobeMarks(owner string) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.marksLocked(owner).set)
}
