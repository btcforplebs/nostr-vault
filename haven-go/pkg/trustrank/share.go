package trustrank

import (
	"context"
	"time"
)

// Sharing: each list is downloaded once for every account on the device.
// The store notes when relays were last asked for each person
// (store_checks.go), so an account whose walk reaches a list another
// account just read uses the stored one. Only the download is shared: the
// list still counts only for accounts whose own walk reached it
// (store_own.go), so the scores are the ones a pass that asked for
// everything itself would give.

// need is what a pass has to ask relays about one person.
type need int

const (
	needNothing need = iota // checked a moment ago: use what is stored
	needNewer               // ask only for a list newer than the stored one
	needWhole               // ask for the whole list
)

// needs decides pk's ask. last is when this account's last finished pass
// started. floor (needNewer only) is the time nothing older needs asking.
func (c *Crawler) needs(pk string, refresh bool, last int64) (ask Ask, n need, floor int64) {
	ask.Pubkey = pk
	now := c.now().Unix()
	recent := func(t int64, d time.Duration) bool {
		return t > 0 && t <= now && now-t < int64(d/time.Second)
	}
	have, stored := c.Store.CreatedAt(pk)
	at, whole := c.Store.Checked(pk)
	if !refresh && !recent(whole, c.FreshWhole) {
		return ask, needWhole, 0 // a full pass reads every list again
	}
	if recent(at, c.FreshCheck) {
		return ask, needNothing, 0
	}
	if refresh {
		// A list this account skipped in its last pass was checked up to
		// FreshCheck before that pass. One nobody checked since then is
		// read whole: the floor could hide a change to it.
		if at == 0 || at < last-int64(c.FreshCheck/time.Second) {
			return ask, needWhole, 0
		}
		if last > 0 {
			at = min(at, last)
		}
	}
	if stored {
		ask.Since = have + 1
	} // else no relay had a list: asking for it whole costs next to nothing
	return ask, needNewer, max(1, at-int64(refreshFloor/time.Second))
}

// batch is the next run of readers and what to ask about them.
type batch struct {
	people []string
	asks   map[string]Ask // the ones a relay is asked for
	whole  []Ask
	newer  []Ask
	floor  int64 // for newer
}

// nextBatch takes readers in order until either kind of ask fills one REQ.
// People who need nothing take no room, so a run of them is one batch.
func (c *Crawler) nextBatch(readers []string, refresh bool, last int64) batch {
	b := batch{asks: map[string]Ask{}}
	maxWhole, maxNewer := max(1, c.Fetch.Batch(false)), max(1, c.Fetch.Batch(true))
	for _, pk := range readers {
		ask, n, floor := c.needs(pk, refresh, last)
		switch n {
		case needWhole:
			if len(b.whole) == maxWhole {
				return b
			}
			b.whole = append(b.whole, ask)
		case needNewer:
			if len(b.newer) == maxNewer {
				return b
			}
			b.newer = append(b.newer, ask)
			if b.floor == 0 || floor < b.floor {
				b.floor = floor
			}
		}
		if n != needNothing {
			b.asks[pk] = ask
		}
		b.people = append(b.people, pk)
	}
	return b
}

// fetch asks for a batch: the whole lists and the newer ones in a REQ each,
// so each is sized, and learned from, by what its own kind costs.
func (c *Crawler) fetch(ctx context.Context, b batch) (map[string]List, error) {
	got := map[string]List{}
	for _, part := range []struct {
		asks  []Ask
		floor int64
	}{{b.whole, 0}, {b.newer, b.floor}} {
		if len(part.asks) == 0 {
			continue
		}
		lists, err := c.Fetch.Fetch(ctx, part.asks, part.floor)
		if err != nil {
			return nil, err
		}
		for pk, l := range lists {
			got[pk] = l
		}
	}
	return got, nil
}
