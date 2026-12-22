package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"sort"
	"sync/atomic"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The Vault tab reads its rows straight from the in-process stores instead
// of over the local relay socket (Logen 2026-11-14): no port, no TLS, no log
// line to wait for, so a return or an account switch reads in tens of ms
// even while iOS has the listening port closed. Live updates stay on the
// socket. The read goes through the same read rules as the socket's /
// (outbox) and /inbox (Tara's guards, nv-parity 2026-11-14):
//   - only outbox and inbox; never private, chat or lists;
//   - blocked people hidden (hideBlacklistedQuery), brought-over accounts
//     hidden (hideBroughtQuery / hideBroughtInboxQuery); no caller identity
//     is taken, so nothing is read as a private reader;
//   - not ready (no live cycle, import cycle, a store closing) answers
//     errVaultReadNotReady, and the app reads over the socket as today.

var errVaultReadNotReady = errors.New("vault read not ready")

const (
	// vaultReadMaxLimit caps each filter: the Vault asks 400 notes / 200
	// other, its account chips up to 1000 (the relay's MaxLimit) on "load
	// more".
	vaultReadMaxLimit = 1000
	// vaultReadMaxFilters: the app sends 4.
	vaultReadMaxFilters = 8
	vaultReadTimeout    = 5 * time.Second
)

type vaultReadRequest struct {
	Filters []nostr.Filter `json:"filters"`
	// IfNot: the Version of the caller's last answer for these filters. When
	// the stores and the read rules are as they were then, the answer is
	// Unchanged with no events (V-D11/V-D13: a Vault tab entry or tick re-read
	// the whole window every time).
	IfNot string `json:"if_not,omitempty"`
}

type vaultReadAnswer struct {
	Events    []*nostr.Event `json:"events"`
	Version   string         `json:"version,omitempty"`
	Unchanged bool           `json:"unchanged,omitempty"`
	Error     string         `json:"error,omitempty"`
}

// vaultReadVersion names the state a read sees: which outbox and inbox are
// open, how many writes each has finished, and the rules that hide rows
// (owner, blocks, accounts, brought-over). Taken before the read, so a write
// landing during it moves the next version and that read is whole again.
// Empty (never matched) when a store is not gated, which counts no writes.
func vaultReadVersion(out, in DBBackend) string {
	o, ok1 := out.(*gatedDB)
	i, ok2 := in.(*gatedDB)
	if !ok1 || !ok2 {
		return ""
	}
	h := fnv.New64a()
	add := func(parts ...string) {
		for _, p := range parts {
			h.Write([]byte(p))
			h.Write([]byte{0})
		}
	}
	sorted := func(m map[string]struct{}) []string {
		out := make([]string, 0, len(m))
		for k := range m {
			out = append(out, k)
		}
		sort.Strings(out)
		return out
	}
	add(config.OwnerPubKey, "|wl")
	add(sorted(whitelist())...)
	add("|bl")
	bl := blacklistedPubkeys()
	sort.Strings(bl)
	add(bl...)
	add("|ab")
	blocks := accountBlocks()
	accounts := make([]string, 0, len(blocks))
	for a := range blocks {
		accounts = append(accounts, a)
	}
	sort.Strings(accounts)
	for _, a := range accounts {
		add(a, ":")
		add(sorted(blocks[a])...)
	}
	add("|br")
	add(sorted(broughtAccounts())...)
	return fmt.Sprintf("%p.%d.%p.%d.%x", o, o.changes.Load(), i, i.changes.Load(), h.Sum64())
}

type vaultQuery func(context.Context, nostr.Filter) (chan *nostr.Event, error)

// vaultReadStores: the open outbox and inbox the read asks (vaultQueriesFor
// adds the socket's read rules), or not ready.
func vaultReadStores() (out, in DBBackend, err error) {
	c := relayLC.current.Load()
	if c == nil || c.server == nil { // server == nil: import cycle
		return nil, nil, errVaultReadNotReady
	}
	dbMu.Lock()
	out, in = outboxDB, inboxDB
	dbMu.Unlock()
	if out == nil || in == nil || storeClosing(out) || storeClosing(in) {
		return nil, nil, errVaultReadNotReady
	}
	return out, in, nil
}

// vaultQueriesFor wraps the two stores in the socket's read rules for /
// (wireOutboxReads) and /inbox (init.go): search-aware query, blocked
// hidden, brought-over hidden.
func vaultQueriesFor(out, in DBBackend) (outbox, inbox vaultQuery, closing func() bool) {
	closing = func() bool { return storeClosing(out) || storeClosing(in) }
	outbox = hideBroughtQuery(hideBlacklistedQuery(searchableQuery(out)))
	inbox = hideBroughtInboxQuery(scopeInboxQuery(withOwnerQuotes(hideBlacklistedQuery(searchableQuery(in)))))
	return outbox, inbox, closing
}

func storeClosing(db DBBackend) bool {
	if g, ok := db.(*gatedDB); ok {
		return g.isClosing()
	}
	return false
}

// readVault runs each filter on both stores and returns the events, one per
// id, newest first.
func readVault(ctx context.Context, req vaultReadRequest, outbox, inbox vaultQuery, closing func() bool) ([]*nostr.Event, error) {
	if len(req.Filters) == 0 || len(req.Filters) > vaultReadMaxFilters {
		return nil, errors.New("vault read: 1 to 8 filters")
	}
	seen := map[string]struct{}{}
	var events []*nostr.Event
	for _, f := range req.Filters {
		if f.Search != "" {
			return nil, errors.New("vault read: no search")
		}
		if f.Limit <= 0 || f.Limit > vaultReadMaxLimit {
			f.Limit = vaultReadMaxLimit
		}
		for _, q := range []vaultQuery{outbox, inbox} {
			ch, err := q(ctx, f)
			if err != nil {
				return nil, err
			}
			for ev := range ch {
				if _, dup := seen[ev.ID]; dup {
					continue
				}
				seen[ev.ID] = struct{}{}
				events = append(events, ev)
			}
		}
	}
	// A read cut off by a stop returns part of the rows with no error.
	if ctx.Err() != nil || closing() {
		return nil, errVaultReadNotReady
	}
	sort.SliceStable(events, func(i, j int) bool { return events[i].CreatedAt > events[j].CreatedAt })
	return events, nil
}

// queryVault is QueryVaultC without the C: request JSON in, answer JSON out.
func queryVault(requestJSON string) []byte {
	answer := func(a vaultReadAnswer) []byte {
		b, _ := json.Marshal(a)
		return b
	}
	var req vaultReadRequest
	if err := json.Unmarshal([]byte(requestJSON), &req); err != nil {
		return answer(vaultReadAnswer{Error: "vault read: " + err.Error()})
	}
	out, in, err := vaultReadStores()
	if err != nil {
		return answer(vaultReadAnswer{Error: err.Error()})
	}
	c := relayLC.current.Load()
	if c == nil {
		return answer(vaultReadAnswer{Error: errVaultReadNotReady.Error()})
	}
	ctx, cancel := context.WithTimeout(c.ctx, vaultReadTimeout)
	defer cancel()
	a, err := readVaultIfChanged(ctx, req, out, in)
	if err != nil {
		return answer(vaultReadAnswer{Error: err.Error()})
	}
	marks := !a.Unchanged && vaultReadMarks.Add(1) <= 2 // the launch's first reads only
	if marks {
		startupMark(fmt.Sprintf("vault query read %d", len(a.Events)))
	}
	b, err := json.Marshal(a)
	if err != nil {
		return answer(vaultReadAnswer{Error: err.Error()})
	}
	// Answered: background setup may start (first_vault_read.go).
	c.markVaultRead()
	if marks {
		startupMark(fmt.Sprintf("vault query encoded %d KB", len(b)/1024))
	}
	return b
}

// readVaultIfChanged reads [req] from [out] and [in], or answers Unchanged
// when req.IfNot is the version they are still at.
func readVaultIfChanged(ctx context.Context, req vaultReadRequest, out, in DBBackend) (vaultReadAnswer, error) {
	version := vaultReadVersion(out, in)
	if version != "" && req.IfNot == version {
		return vaultReadAnswer{Events: []*nostr.Event{}, Version: version, Unchanged: true}, nil
	}
	outbox, inbox, closing := vaultQueriesFor(out, in)
	events, err := readVault(ctx, req, outbox, inbox, closing)
	if err != nil {
		return vaultReadAnswer{}, err
	}
	if events == nil {
		events = []*nostr.Event{}
	}
	return vaultReadAnswer{Events: events, Version: version}, nil
}

// vaultReadMarks counts reads, so only the launch's first ones log marks.
var vaultReadMarks atomic.Int32
