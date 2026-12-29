package trustrank

import (
	"encoding/binary"
	"os"
	"path/filepath"
)

// Checks: when relays last answered for each person's list, whichever
// account asked (checks.bin). The list's own date does not say: a copy
// another account read a month ago may have been replaced since. A refresh
// asks for only what is newer when the list was checked since the account's
// last pass, and reads it in full otherwise.
//
// The file is records of pubkey, checked, full (uint32 Unix seconds),
// appended at a checkpoint after the lists are on disk, the newest per
// person last; it is rewritten when it is mostly old records. A person with
// no list is recorded too.

const checksFile = "checks.bin"

const checkRec = 32 + 4 + 4

type check struct {
	at   uint32 // relays last answered, for the whole list or only newer ones
	full uint32 // last read in full
}

// checksLocked loads checks.bin on first use. s.mu is held.
func (s *Store) checksLocked() map[[32]byte]check {
	if s.checks != nil {
		return s.checks
	}
	s.checks = map[[32]byte]check{}
	b, _ := os.ReadFile(filepath.Join(s.dir, checksFile)) // none: nothing known
	n := len(b) / checkRec
	for i := 0; i < n; i++ {
		r := b[i*checkRec:]
		s.checks[[32]byte(r[:32])] = check{binary.LittleEndian.Uint32(r[32:]), binary.LittleEndian.Uint32(r[36:])}
	}
	s.checkRecs = n
	return s.checks
}

// Checked is when relays last answered for pk's list, and when it was last
// read in full (Unix seconds, 0: not known).
func (s *Store) Checked(pk string) (at, full int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	k, ok := pubkeyBytes(pk)
	if !ok {
		return 0, 0
	}
	c := s.checksLocked()[k]
	return int64(c.at), int64(c.full)
}

// SetChecked records that relays answered at `at` for pk's list; full: it
// was asked for whole. On disk after the next Checkpoint.
func (s *Store) SetChecked(pk string, at int64, full bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	k, ok := pubkeyBytes(pk)
	if !ok || at <= 0 {
		return
	}
	c := s.checksLocked()[k]
	c.at = uint32(at)
	if full {
		c.full = uint32(at)
	}
	s.setCheckLocked(k, c)
}

func (s *Store) setCheckLocked(k [32]byte, c check) {
	s.checks[k] = c
	if s.newChecks == nil {
		s.newChecks = map[[32]byte]bool{}
	}
	s.newChecks[k] = true
}

// assumeChecked raises every stored list's check time to at least `at`: a
// store from before checks were kept says nothing, and the build that filled
// it took its lists as current at the account's last pass.
func (s *Store) assumeChecked(at int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	checks := s.checksLocked()
	for id := range s.latest {
		k := s.keys[id]
		if c := checks[k]; int64(c.at) < at {
			c.at = uint32(at)
			s.setCheckLocked(k, c)
		}
	}
}

// saveChecks puts new checks on disk. Call it after the lists are synced: a
// check must never be ahead of its list.
func (s *Store) saveChecks() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.newChecks) == 0 {
		return nil
	}
	rec := func(b []byte, k [32]byte) []byte {
		c := s.checks[k]
		b = append(b, k[:]...)
		b = binary.LittleEndian.AppendUint32(b, c.at)
		return binary.LittleEndian.AppendUint32(b, c.full)
	}
	path := filepath.Join(s.dir, checksFile)
	if n := s.checkRecs + len(s.newChecks); n > 1000 && n > 3*len(s.checks) {
		b := make([]byte, 0, len(s.checks)*checkRec)
		for k := range s.checks {
			b = rec(b, k)
		}
		if err := writeWhole(path, b); err != nil {
			return err
		}
		s.checkRecs, s.newChecks = len(s.checks), nil
		return nil
	}
	var b []byte
	for k := range s.newChecks {
		b = rec(b, k)
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE, 0o600)
	if err != nil {
		return err
	}
	// Written after the last whole record, so a half-written one is replaced.
	if _, err = f.WriteAt(b, int64(s.checkRecs)*checkRec); err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	s.checkRecs += len(s.newChecks)
	s.newChecks = nil
	return nil
}
