package trustrank

import "sort"

// seedOwn works out which stored lists this account's walk asked for, for a
// checkpoint from before that was recorded (State.OwnLists false). Until
// then every account on the device was ranked from every stored list, so
// two accounts moved each other's scores.
//
// It walks the stored lists again with the same rules as a pass, asking no
// relay: start from the owner's list alone, rank, record the readers, and so
// on out, then the globe step. The scores come out as if the other accounts
// were not there, and nothing is downloaded again. A reader with no stored
// list is not recorded, so the pass asks for them in full.
//
// An account that never finished a pass is walked only as far as its
// checkpoint, and one that never started one gets nothing: its first pass
// must go as it would in an empty store.
func (c *Crawler) seedOwn(st State) error {
	if err := c.Store.forgetAsked(c.Owner); err != nil {
		return err
	}
	ranked := st.FullAt > 0 || st.RefreshAt > 0 || st.Capped
	if !ranked && st.Hop <= 1 && st.Last == "" && st.Globe == 0 {
		return nil
	}
	upTo := func(readers []string) []string { // the checkpoint's place
		return readers[:sort.Search(len(readers), func(i int) bool { return readers[i] > st.Last })]
	}
	h := 1
	for ; h <= c.Params.MaxHop; h++ {
		if !ranked && st.Globe > 0 && h >= st.Hop {
			break // the feed walk ended here; the globe step was under way
		}
		here := !ranked && h == st.Hop
		readers, walk, err := c.readers(h, here && st.Last != "")
		if err != nil {
			return err
		}
		if !walk {
			break
		}
		if here {
			readers = upTo(readers)
		}
		c.Store.AddOwn(c.Owner, c.stored(readers, false))
		if here {
			return nil
		}
	}
	if _, stored := c.Store.CreatedAt(c.Owner); !stored {
		return nil
	}
	for ring := max(1, h-1); ring < c.globeHop(); ring++ {
		readers, err := c.globeReaders(ring)
		if err != nil {
			return err
		}
		here := !ranked && ring == st.Globe
		if here {
			readers = upTo(readers)
		}
		if err := c.Store.MarkGlobe(c.Owner, c.stored(readers, true)); err != nil {
			return err
		}
		if here || len(readers) == 0 {
			return nil
		}
	}
	return nil
}

// stored is the readers with a stored list; notFeed leaves out the ones the
// feed walk asked for.
func (c *Crawler) stored(readers []string, notFeed bool) []string {
	var out []string
	for _, pk := range readers {
		if _, ok := c.Store.CreatedAt(pk); !ok {
			continue
		}
		if feed, _ := c.Store.Asked(c.Owner, pk); notFeed && feed {
			continue
		}
		out = append(out, pk)
	}
	return out
}
