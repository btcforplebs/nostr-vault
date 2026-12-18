package main

import (
	"context"
	"fmt"
	"slices"
	"testing"

	"github.com/nbd-wtf/go-nostr"

	"github.com/barrydeen/haven/pkg/wot"
)

// The quote pull asks #q and kind-1 #e on chunks of your note ids, every
// filter with kinds, at most 10 filters for the capped id list.
func TestInboxQuoteFiltersChunkWithKinds(t *testing.T) {
	ids := make([]string, ownerQuoteIDsMax)
	for i := range ids {
		ids[i] = fmt.Sprintf("%064x", i)
	}
	fs := inboxQuoteFilters(ids, nil)
	if len(fs) != 10 {
		t.Fatalf("filters = %d, want 10", len(fs))
	}
	seen := 0
	for _, f := range fs {
		if len(f.Kinds) == 0 {
			t.Errorf("filter without kinds: %v", f)
		}
		if vals, ok := f.Tags["e"]; ok {
			if !slices.Equal(f.Kinds, []int{nostr.KindTextNote}) {
				t.Errorf("#e filter kinds = %v, want [1]", f.Kinds)
			}
			seen += len(vals)
		} else if len(f.Tags["q"]) == 0 {
			t.Errorf("filter neither #q nor #e: %v", f)
		}
		if n := len(f.Tags["q"]) + len(f.Tags["e"]); n > ownerQuoteChunk {
			t.Errorf("chunk of %d ids", n)
		}
	}
	if seen != len(ids) {
		t.Errorf("#e filters carry %d ids, want %d", seen, len(ids))
	}
	if len(inboxQuoteFilters(nil, nil)) != 0 {
		t.Error("filters for no ids")
	}
}

// A p-less quote of an owner post (noStrudel q, Primal mention-e) is kept
// for the owner and typed "quote"; a p-less reply or a quote of someone
// else's post is not.
func TestClassifyKeepsPlessQuotesOfOwnerPosts(t *testing.T) {
	owner := hexid('0')
	stranger := hexid('1')
	other := hexid('2')
	setupSyncConfig(owner)
	wot.MarkReady(wot.NewCycle(), stubWot{allow: false})

	saved := outboxDB
	t.Cleanup(func() { outboxDB = saved })
	db := newTestBackend(t, "outbox")
	if err := db.Init(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(db.Close)
	outboxDB = db

	ctx := context.Background()
	ownerPost := &nostr.Event{ID: hexid('a'), PubKey: owner, Kind: nostr.KindTextNote, CreatedAt: nostr.Now(), Tags: nostr.Tags{}}
	otherPost := &nostr.Event{ID: hexid('b'), PubKey: other, Kind: nostr.KindTextNote, CreatedAt: nostr.Now(), Tags: nostr.Tags{}}
	for _, ev := range []*nostr.Event{ownerPost, otherPost} {
		if err := db.SaveEvent(ctx, ev); err != nil {
			t.Fatal(err)
		}
	}
	ev := func(id byte, tags nostr.Tags) *nostr.Event {
		return &nostr.Event{ID: hexid(id), PubKey: stranger, Kind: nostr.KindTextNote, CreatedAt: nostr.Now(), Tags: tags}
	}
	cases := []struct {
		name   string
		ev     *nostr.Event
		accept bool
	}{
		{"q only (noStrudel)", ev('c', nostr.Tags{{"q", ownerPost.ID}}), true},
		{"mention e only (Primal)", ev('d', nostr.Tags{{"e", ownerPost.ID, "", "mention"}}), true},
		{"reply e, no p", ev('e', nostr.Tags{{"e", ownerPost.ID, "", "root"}}), false},
		{"q of someone else's post", ev('f', nostr.Tags{{"q", otherPost.ID}}), false},
	}
	for _, c := range cases {
		got := classifyInboxEvent(ctx, c.ev)
		if got.accept != c.accept {
			t.Errorf("%s: accept = %v, want %v (reason %v)", c.name, got.accept, c.accept, got.reason)
			continue
		}
		if c.accept && (got.recipient != owner || !got.notify) {
			t.Errorf("%s: recipient %q notify %v", c.name, got.recipient, got.notify)
		}
		if c.accept && !quotesPostBy(ctx, c.ev, owner) {
			t.Errorf("%s: not typed as a quote", c.name)
		}
	}

	if got := ownerQuoteTargets(ctx, []string{owner}); !slices.Equal(got, []string{ownerPost.ID}) {
		t.Errorf("ownerQuoteTargets = %v", got)
	}
}

// An inbox read for the owner's #p also returns stored p-less quotes of the
// owner's posts, newest first within the limit; other reads are untouched.
func TestWithOwnerQuotesMergesInboxRead(t *testing.T) {
	owner := hexid('0')
	stranger := hexid('1')
	setupSyncConfig(owner)

	saved := outboxDB
	t.Cleanup(func() { outboxDB = saved })
	out := newTestBackend(t, "outbox")
	in := newTestBackend(t, "inbox")
	for _, db := range []DBBackend{out, in} {
		if err := db.Init(); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(db.Close)
	}
	outboxDB = out
	quoteTargetsCache.key = ""

	ctx := context.Background()
	now := nostr.Now()
	ownerPost := &nostr.Event{ID: hexid('a'), PubKey: owner, Kind: nostr.KindTextNote, CreatedAt: now - 100, Tags: nostr.Tags{}}
	if err := out.SaveEvent(ctx, ownerPost); err != nil {
		t.Fatal(err)
	}
	tagged := &nostr.Event{ID: hexid('b'), PubKey: stranger, Kind: nostr.KindTextNote, CreatedAt: now - 30, Tags: nostr.Tags{{"p", owner}}}
	quote := &nostr.Event{ID: hexid('c'), PubKey: stranger, Kind: nostr.KindTextNote, CreatedAt: now - 10, Tags: nostr.Tags{{"e", ownerPost.ID, "", "mention"}}}
	reply := &nostr.Event{ID: hexid('d'), PubKey: stranger, Kind: nostr.KindTextNote, CreatedAt: now - 5, Tags: nostr.Tags{{"e", ownerPost.ID, "", "root"}}}
	for _, ev := range []*nostr.Event{tagged, quote, reply} {
		if err := in.SaveEvent(ctx, ev); err != nil {
			t.Fatal(err)
		}
	}
	query := withOwnerQuotes(in.QueryEvents)
	read := func(f nostr.Filter) []string {
		ch, err := query(ctx, f)
		if err != nil {
			t.Fatal(err)
		}
		var ids []string
		for ev := range ch {
			ids = append(ids, ev.ID)
		}
		return ids
	}
	if got := read(nostr.Filter{Kinds: []int{1, 7}, Tags: nostr.TagMap{"p": {owner}}, Limit: 10}); !slices.Equal(got, []string{quote.ID, tagged.ID}) {
		t.Errorf("owner read = %v, want quote then tagged", got)
	}
	if got := read(nostr.Filter{Kinds: []int{1}, Tags: nostr.TagMap{"p": {owner}}, Limit: 1}); !slices.Equal(got, []string{quote.ID}) {
		t.Errorf("limit 1 read = %v", got)
	}
	if got := read(nostr.Filter{Kinds: []int{7}, Tags: nostr.TagMap{"p": {owner}}, Limit: 10}); len(got) != 0 {
		t.Errorf("reactions read = %v, want none", got)
	}
	if got := read(nostr.Filter{Kinds: []int{1}, Tags: nostr.TagMap{"p": {stranger}}, Limit: 10}); len(got) != 0 {
		t.Errorf("non-account read = %v, want none", got)
	}
}
