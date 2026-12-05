package main

import (
	"context"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// V-D11/V-D13: a read that names the version of its last answer gets
// Unchanged while the stores and read rules are as they were, and the whole
// window again once a write, a delete or a block moves them.
func TestVaultReadIfChangedSkipsAnUnchangedStore(t *testing.T) {
	skipWithoutSockets(t)
	h := startHaven(t)
	t.Cleanup(func() { blacklistOverride.Store(nil) })
	now := time.Now().Unix()
	req := vaultReadRequest{Filters: []nostr.Filter{{Kinds: []int{1}}}}
	read := func(t *testing.T, ifNot string) vaultReadAnswer {
		t.Helper()
		r := req
		r.IfNot = ifNot
		a, err := readVaultIfChanged(context.Background(), r, outboxDB, inboxDB)
		if err != nil {
			t.Fatal(err)
		}
		return a
	}

	first := signedAt(t, h.ownerSK, 1, "first", now-100)
	saveAll(t, outboxDB, first)
	a := read(t, "")
	if a.Unchanged || len(a.Events) != 1 || a.Version == "" {
		t.Fatalf("first read: unchanged=%v events=%d version=%q", a.Unchanged, len(a.Events), a.Version)
	}

	same := read(t, a.Version)
	if !same.Unchanged || len(same.Events) != 0 || same.Version != a.Version {
		t.Fatalf("nothing changed: unchanged=%v events=%d version=%q", same.Unchanged, len(same.Events), same.Version)
	}

	// A note stored late, dated before the newest held, still shows (Logen 11-14).
	friendSK := nostr.GeneratePrivateKey()
	late := signedAt(t, friendSK, 1, "late", now-5000)
	late.Tags = nostr.Tags{{"p", h.owner}}
	if err := late.Sign(friendSK); err != nil {
		t.Fatal(err)
	}
	saveAll(t, inboxDB, late)
	b := read(t, a.Version)
	if b.Unchanged || len(b.Events) != 2 || b.Version == a.Version {
		t.Fatalf("after an inbox write: unchanged=%v events=%d", b.Unchanged, len(b.Events))
	}

	if err := outboxDB.DeleteEvent(context.Background(), first); err != nil {
		t.Fatal(err)
	}
	c := read(t, b.Version)
	if c.Unchanged || len(c.Events) != 1 {
		t.Fatalf("after a delete: unchanged=%v events=%d", c.Unchanged, len(c.Events))
	}

	_, friend := friendSK, late.PubKey
	UpdateBlacklist(map[string]struct{}{friend: {}})
	d := read(t, c.Version)
	if d.Unchanged || len(d.Events) != 0 {
		t.Fatalf("after a block: unchanged=%v events=%d", d.Unchanged, len(d.Events))
	}
	if again := read(t, d.Version); !again.Unchanged {
		t.Fatal("blocked and unchanged since: read again")
	}
}

// A store that is not gated counts no writes: never Unchanged.
func TestVaultReadVersionNeedsGatedStores(t *testing.T) {
	if v := vaultReadVersion(nil, nil); v != "" {
		t.Fatalf("ungated stores got version %q", v)
	}
}
