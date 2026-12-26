package trustrank

import (
	"io"
	"os"
	"path/filepath"
	"slices"
)

// Own lists: the store is shared by every account on the device, but an
// account is ranked from only the lists its own walk asked for in the pass
// under way. Without this, a second account's lists moved the first one's
// scores (measured 2026-12-26: one extra account put 74 to 403 more people
// over the 55 bar). Lists from the account's earlier passes do not count
// either: another account may have read them again since, and a score must
// not depend on that.
//
// The raters the feed walk asked for are in own_lists_<account>.bin, those
// the globe step asked for in globe_only_<account>.bin (store_globe.go); a
// rater is in at most one. Both are emptied when a pass starts and kept
// through a pause. The feed's graph is the first set, the globe's is both.

func ownListsFile(owner string) string { return "own_lists_" + owner + ".bin" }

type ownSet struct {
	set   map[[32]byte]bool
	dirty bool // not on disk yet; Checkpoint writes it
}

// loadSet reads a file of 32-byte pubkeys; a missing one is empty.
func (s *Store) loadSet(owner, name string) map[[32]byte]bool {
	set := map[[32]byte]bool{}
	if !validAccount(owner) {
		return set
	}
	b, err := os.ReadFile(filepath.Join(s.dir, name))
	if err != nil {
		return set
	}
	for i := 0; i+32 <= len(b); i += 32 {
		set[[32]byte(b[i:i+32])] = true
	}
	return set
}

// ownLocked loads owner's feed lists on first use. s.mu is held.
func (s *Store) ownLocked(owner string) *ownSet {
	if o := s.own[owner]; o != nil {
		return o
	}
	o := &ownSet{set: s.loadSet(owner, ownListsFile(owner))}
	if s.own == nil {
		s.own = map[string]*ownSet{}
	}
	s.own[owner] = o
	return o
}

// AddOwn records raters as asked for by owner's feed walk, so their lists
// count in owner's feed. It is on disk after the next Checkpoint: the place
// saved there is never past a rater that is not recorded.
func (s *Store) AddOwn(owner string, raters []string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	o := s.ownLocked(owner)
	for _, pk := range raters {
		if k, ok := pubkeyBytes(pk); ok && !o.set[k] {
			o.set[k], o.dirty = true, true
		}
	}
}

// Asked reports whether owner's feed walk (feed) or globe step (globe)
// asked for rater's list.
func (s *Store) Asked(owner, rater string) (feed, globe bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	k, ok := pubkeyBytes(rater)
	if !ok {
		return false, false
	}
	return s.ownLocked(owner).set[k], s.marksLocked(owner).set[k]
}

// forgetAsked empties both of owner's sets, for a new pass. The lists stay.
func (s *Store) forgetAsked(owner string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	o, m := s.ownLocked(owner), s.marksLocked(owner)
	if len(o.set) > 0 {
		o.set, o.dirty = map[[32]byte]bool{}, true
	}
	if len(m.set) == 0 {
		return nil
	}
	m.set = map[[32]byte]bool{}
	return s.saveMarksLocked(owner)
}

// saveOwn writes owner's feed set if it changed.
func (s *Store) saveOwn(owner string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	o := s.own[owner]
	if o == nil || !o.dirty {
		return nil
	}
	if err := s.saveSet(owner, ownListsFile(owner), o.set); err != nil {
		return err
	}
	o.dirty = false
	return nil
}

// FeedGraph is the lists owner's feed walk asked for.
func (s *Store) FeedGraph(owner string) (*Graph, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.graphLocked(s.ownLocked(owner).set)
}

// GlobeGraph is FeedGraph plus the lists owner's globe step asked for.
func (s *Store) GlobeGraph(owner string) (*Graph, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.graphLocked(s.ownLocked(owner).set, s.marksLocked(owner).set)
}

// graphLocked builds a graph from the stored lists of the raters in sets.
// People are numbered in pubkey order, not store order, so sums are added
// in the same order, and a score is the same to the last bit, whatever else
// the store holds. s.mu is held.
func (s *Store) graphLocked(sets ...map[[32]byte]bool) (*Graph, error) {
	var raters []uint32
	for _, set := range sets {
		for k := range set {
			if id, ok := s.ids[k]; ok {
				if _, stored := s.latest[id]; stored {
					raters = append(raters, id)
				}
			}
		}
	}
	slices.Sort(raters)
	raters = slices.Compact(raters)

	type list struct{ follows, mutes []uint32 }
	lists := make([]list, len(raters))
	used := make([]bool, len(s.keys))
	for i, r := range raters {
		f, m, err := s.readListLocked(s.latest[r])
		if err != nil {
			return nil, err
		}
		lists[i] = list{f, m}
		used[r] = true
		for _, id := range f {
			used[id] = true
		}
		for _, id := range m {
			used[id] = true
		}
	}
	var order []uint32
	for id, u := range used {
		if u {
			order = append(order, uint32(id))
		}
	}
	return s.newGraph(order, raters, func(i int) ([]uint32, []uint32) {
		l := lists[i]
		lists[i] = list{}
		return l.follows, l.mutes
	}), nil
}

// readListLocked reads one stored list's follow and mute numbers.
func (s *Store) readListLocked(e entry) (follows, mutes []uint32, err error) {
	var ids []uint32
	r := io.NewSectionReader(s.listsF, e.off, e.size)
	nf, err := followCount(r)
	if err != nil {
		return nil, nil, err
	}
	if _, _, _, ok := readRecord(r, uint32(len(s.keys)), &ids); !ok {
		return nil, nil, damaged(e)
	}
	return ids[:nf], ids[nf:], nil
}
