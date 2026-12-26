package trustrank

import "sort"

// beginOwn gets the store's record of what this account asked for ready
// (store_own.go). A new pass starts with an empty one, so it goes, and
// ranks, as it would in an empty store. A resumed one goes on with its own.
//
// A checkpoint from before the record was kept (State.OwnLists false) comes
// from a build that ranked every account from every stored list, so two
// accounts on one device moved each other's scores. Its next pass puts that
// right without reading the lists again: the stored lists are taken as
// current at the account's last pass (last), as that build took them, so a
// refresh still asks only for newer ones; and a pass under way gets its
// record back from the stored lists.
func (c *Crawler) beginOwn(st *State, last int64) error {
	underWay := st.Hop > 1 || st.Last != "" || st.Globe > 0
	if underWay && st.OwnLists {
		return nil
	}
	if err := c.Store.forgetAsked(c.Owner); err != nil {
		return err
	}
	if !st.OwnLists {
		// A refresh is due a day after the last pass, so never less.
		c.Store.assumeChecked(min(last, c.now().Add(-refreshFloor).Unix()))
		if underWay {
			if err := c.replay(*st); err != nil {
				return err
			}
		}
		st.OwnLists = true
	}
	return c.Store.Checkpoint(c.Dir, *st)
}

// replay walks the stored lists as far as st's place with a pass's own
// rules, asking no relay, and records the readers on the way.
func (c *Crawler) replay(st State) error {
	upTo := func(readers []string) []string {
		return readers[:sort.Search(len(readers), func(i int) bool { return readers[i] > st.Last })]
	}
	for h := 1; h <= st.Hop && h <= c.Params.MaxHop; h++ {
		here := h == st.Hop
		if here && st.Globe > 0 {
			break // the feed walk ended before this hop
		}
		readers, walk, err := c.readers(h, !here || st.Last != "")
		if err != nil {
			return err
		}
		if !walk {
			break
		}
		if here {
			readers = upTo(readers)
		}
		c.Store.AddOwn(c.Owner, readers)
	}
	if _, stored := c.Store.CreatedAt(c.Owner); !stored || st.Globe == 0 {
		return nil
	}
	for ring := max(1, st.Hop-1); ring <= st.Globe; ring++ {
		readers, err := c.globeReaders(ring)
		if err != nil {
			return err
		}
		if ring == st.Globe {
			readers = upTo(readers)
		}
		var marks []string
		for _, pk := range readers {
			if feed, _ := c.Store.Asked(c.Owner, pk); !feed {
				marks = append(marks, pk)
			}
		}
		if err := c.Store.MarkGlobe(c.Owner, marks); err != nil {
			return err
		}
	}
	return nil
}
