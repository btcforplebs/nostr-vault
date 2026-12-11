package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// loadPostsRequest is LoadPostsC's ask: the next page older than Until of
// Authors' notes of Kinds (A-X2: a second account's Following, the Articles
// / Polls / Media feeds, a profile's tabs). Scroll names the scroll whose
// cursors it continues; empty: one named after the authors and kinds.
type loadPostsRequest struct {
	Authors []string        `json:"authors"`
	Kinds   []int           `json:"kinds,omitempty"` // empty: the feed kinds
	Until   nostr.Timestamp `json:"until"`
	Scroll  string          `json:"scroll,omitempty"`
}

const (
	loadPostsMaxAuthors = 5000
	loadPostsMaxKinds   = 20
	loadPostsMaxScroll  = 200
)

var errLoadPostsRequest = errors.New("bad request")

// loadAuthors loads the next page older than req.Until of req.Authors' notes,
// with loadPosts' rules: the 7 s budget, a cursor per (relay, chunk), one
// re-plan. Only the owner's, the vault accounts' and the follows' notes of
// feed kinds go to /feed; everything else comes back in Events (#3525).
func loadAuthors(ctx context.Context, req loadPostsRequest) loadResult {
	authors, kinds, scroll, err := req.normal()
	if err != nil {
		return loadResult{Error: err.Error()}
	}
	start := time.Now()
	env := routeEnvFor(listsCtx(ctx), authors, feedSyncRelays())
	set := map[string]bool{}
	for _, a := range authors {
		set[a] = true
	}
	keeps := feedKeeps(ctx)
	return loadPostsOf(ctx, start, env, authors, kinds, req.Until, bookFor(scroll, req.Until),
		func(ev *nostr.Event) bool { return keeps(ev.PubKey) },
		func(ev *nostr.Event) bool { return set[ev.PubKey] && slices.Contains(kinds, ev.Kind) })
}

// normal checks req and fills its defaults.
func (req loadPostsRequest) normal() (authors []string, kinds []int, scroll string, err error) {
	if len(req.Authors) == 0 || len(req.Authors) > loadPostsMaxAuthors {
		return nil, nil, "", errLoadPostsRequest
	}
	for _, a := range req.Authors {
		if !nostr.IsValidPublicKey(a) {
			return nil, nil, "", errors.New("bad pubkey")
		}
	}
	authors = sortedUnique(req.Authors)
	kinds = slices.Clone(req.Kinds)
	if len(kinds) == 0 {
		kinds = slices.Clone(feedKinds)
	}
	if len(kinds) > loadPostsMaxKinds {
		return nil, nil, "", errLoadPostsRequest
	}
	for _, k := range kinds {
		// Regular and addressable notes only: no profiles (0), follow
		// lists (3), other replaceable lists (10000-19999) or ephemeral
		// kinds (Tron, #3530 low).
		if k < 0 || k == 0 || k == 3 || (k >= 10000 && k < 30000) || k > 39999 {
			return nil, nil, "", errors.New("bad kind")
		}
	}
	slices.Sort(kinds)
	kinds = slices.Compact(kinds)
	if req.Until <= 0 {
		return nil, nil, "", errLoadPostsRequest
	}
	if len(req.Scroll) > loadPostsMaxScroll {
		return nil, nil, "", errLoadPostsRequest
	}
	scroll = req.Scroll
	if scroll == "" {
		h := sha256.New()
		h.Write([]byte(strings.Join(authors, ",")))
		for _, k := range kinds {
			h.Write([]byte{byte(k >> 24), byte(k >> 16), byte(k >> 8), byte(k)})
		}
		scroll = "posts:" + hex.EncodeToString(h.Sum(nil)[:8])
	} else {
		scroll = "app:" + scroll // never one of the engine's own scrolls
	}
	return authors, kinds, scroll, nil
}
