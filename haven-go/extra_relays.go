package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"maps"
	"net"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"

	"github.com/barrydeen/haven/pkg/runsafe"
)

// Extra relays: a message that sits only on a relay the inbox doesn't read
// never arrives. Staying connected to more relays costs too much battery, so
// a few more are asked for messages only, when the app opens or comes back on
// screen, and then left (Logen 2026-12-27; the rule every platform shares is
// PLANS/NV_EXTRA_RELAYS_RULE_2026_12_27.md).
//
// They get connections of their own, outside the pool: the pool signs in to
// the owner's relays, and an extra relay is never signed in to. Nothing is
// written to one, and none is added to a list.
const (
	extraRelaysPerAccount = 6
	extraRelaysInAll      = 12
	// extraRelayEvery: a relay read to the end is left alone this long.
	extraRelayEvery = time.Hour
	// extraRelayBudget bounds one relay's part of a check. A longer history
	// goes on from there at the next one.
	extraRelayBudget  = 5 * time.Minute
	extraRelayDial    = 10 * time.Second
	extraRelayQuiet   = 10 * time.Second
	extraRelayStart   = 3 * time.Second // the normal inbox dials first
	extraRelayPage    = 500
	extraSkipSignIn   = 7 * 24 * time.Hour
	extraSkipDead     = 24 * time.Hour
	extraRefusedMax   = 500
	extraRefusedDrop  = 90 * 24 * time.Hour
	extraRelaysFile   = "db/extra_relays.json"
	extraRelaysRecent = liveDMWindow // a wrap's backdate, and a late delivery
)

// extraRelaysWellKnown are asked after an account's own relays, best first.
// Each answered an ask for messages without a sign-in on 2026-12-27; the last
// three also offer one, so they may be keeping some back. Not
// relay.damus.io or nos.lol: neither is ever a default.
var extraRelaysWellKnown = []string{
	"wss://relay.primal.net",
	"wss://relay.btcforplebs.com",
	"wss://relay.snort.social",
	"wss://relay.nos.social",
	"wss://relay.ditto.pub",
	"wss://nostr.bitcoiner.social",
	"wss://nostr.mom",
	"wss://offchain.pub",
}

var (
	errExtraSignIn = errors.New("wants a sign-in")
	errExtraSilent = errors.New("no answer")
)

// extraRelays is one relay cycle's checks.
type extraRelays struct {
	reading   func() []string // the relays the inbox reads already
	wellKnown []string
	allowed   func(url string) bool                       // a public address, by its look
	resolves  func(ctx context.Context, url string) error // and by where its name leads
	wdbInbox  eventstore.RelayWrapper
	wdbChat   eventstore.RelayWrapper
	start     time.Duration
	quiet     time.Duration
	state     *extraRelayState
	rejects   *tempRejects
	rest      time.Time // nothing is due before this

	storing sync.Mutex // relays are read at once, their messages stored one by one
}

func newExtraRelays(appfs afero.Fs, reading func() []string, wdbInbox, wdbChat eventstore.RelayWrapper, rejects *tempRejects) *extraRelays {
	return &extraRelays{
		reading: reading, wellKnown: extraRelaysWellKnown,
		allowed: extraRelayAllowed, resolves: extraRelayResolves,
		wdbInbox: wdbInbox, wdbChat: wdbChat,
		start: extraRelayStart, quiet: extraRelayQuiet, state: openExtraRelayState(appfs, extraRelaysFile), rejects: rejects,
	}
}

// loop checks at the start and each time the app comes back on screen. A host
// that never says so (the Mac app, a standalone relay) gets the start's only.
func (x *extraRelays) loop(ctx context.Context) {
	for ctx.Err() == nil && appForeground.wait(ctx) {
		on, cancel := appForeground.context(ctx)
		select {
		case <-on.Done():
		case <-time.After(x.start):
			x.check(on)
		}
		<-on.Done()
		cancel()
	}
}

// check asks every relay that is due, all at once so the radio is on once.
func (x *extraRelays) check(ctx context.Context) {
	if time.Now().Before(x.rest) {
		return
	}
	accounts := slices.Sorted(maps.Keys(whitelist()))
	x.state.prune(accounts, time.Now())
	asks := x.due(x.pick(accounts, x.accountLists(ctx, accounts)))
	if len(asks) == 0 || ctx.Err() != nil {
		return
	}
	notifier := &batchNotifier{}
	var wg sync.WaitGroup
	var mu sync.Mutex
	failed := map[string]error{}
	stored := 0
	for relay, forAccounts := range asks {
		wg.Add(1)
		runsafe.Go("extraRelays.read", func() {
			defer wg.Done()
			rctx, cancel := context.WithTimeout(ctx, extraRelayBudget)
			defer cancel()
			n, err := x.readRelay(rctx, relay, forAccounts, notifier)
			mu.Lock()
			defer mu.Unlock()
			stored += n
			if err != nil && rctx.Err() == nil {
				failed[relay] = err
			}
		})
	}
	wg.Wait()
	for relay, err := range failed {
		switch {
		case errors.Is(err, errExtraSignIn):
			x.state.skip(relay, time.Now().Add(extraSkipSignIn))
		case len(failed) < len(asks): // else it may be this device that is offline
			x.state.skip(relay, time.Now().Add(extraSkipDead))
		}
	}
	x.state.save()
	if len(failed) == 0 && ctx.Err() == nil {
		x.rest = time.Now().Add(extraRelayEvery)
	}
	log.Printf("📬 extra relays: asked %d, %d failed, %d messages", len(asks), len(failed), stored)
	if stored > 0 {
		finishRound(notifier, false) // the person is looking at the app
	}
}

// pick chooses the relays and the accounts each is asked for: an account's own
// lists before the well-known ones, at most extraRelaysPerAccount each and
// extraRelaysInAll together, the accounts taking turns.
func (x *extraRelays) pick(accounts []string, lists map[string]map[int]*nostr.Event) map[string][]string {
	taken := map[string]bool{}
	for _, r := range slices.Concat(x.reading(), config.DesktopVaultURLs) {
		taken[nostr.NormalizeURL(r)] = true
	}
	own := map[string]bool{extraRelayHost(config.RelayURL): true}
	for _, v := range config.DesktopVaultURLs {
		own[extraRelayHost(v)] = true
	}
	now := time.Now()
	wanted := map[string][]string{}
	longest := 0
	for _, account := range accounts {
		never := map[string]bool{}
		if ev := lists[account][nostr.KindBlockedRelayList]; ev != nil {
			for t := range ev.Tags.FindAll("relay") {
				never[extraRelayHost(t[1])] = true
			}
		}
		for _, raw := range slices.Concat(listedRelays(lists[account]), x.wellKnown) {
			if len(wanted[account]) == extraRelaysPerAccount {
				break
			}
			relay := nostr.NormalizeURL(raw)
			host := extraRelayHost(relay)
			if taken[relay] || own[host] || never[host] || slices.Contains(wanted[account], relay) ||
				!x.allowed(relay) || relayStatuses.blocked(relay) != nil || x.state.skipped(relay, now) {
				continue
			}
			wanted[account] = append(wanted[account], relay)
		}
		longest = max(longest, len(wanted[account]))
	}
	picked := map[string][]string{}
	for i := range longest {
		for _, account := range accounts {
			if i >= len(wanted[account]) {
				continue
			}
			relay := wanted[account][i]
			if picked[relay] == nil && len(picked) == extraRelaysInAll {
				continue
			}
			picked[relay] = append(picked[relay], account)
		}
	}
	return picked
}

// due leaves out what was read to the end less than extraRelayEvery ago.
func (x *extraRelays) due(picked map[string][]string) map[string][]string {
	now := time.Now()
	out := map[string][]string{}
	for relay, accounts := range picked {
		for _, account := range accounts {
			if age := now.Sub(time.Unix(x.state.read(relay, account).At, 0)); age < 0 || age >= extraRelayEvery {
				out[relay] = append(out[relay], account)
			}
		}
	}
	return out
}

// accountLists is each account's relay lists and its Never Connect list.
func (x *extraRelays) accountLists(ctx context.Context, accounts []string) map[string]map[int]*nostr.Event {
	lists := accountRelayLists(ctx, accounts)
	if outboxDB == nil {
		return lists
	}
	ch, err := outboxDB.QueryEvents(ctx, nostr.Filter{Kinds: []int{nostr.KindBlockedRelayList}, Authors: accounts})
	if err != nil {
		return lists
	}
	for ev := range ch {
		if lists[ev.PubKey] == nil {
			lists[ev.PubKey] = map[int]*nostr.Event{}
		}
		if cur := lists[ev.PubKey][ev.Kind]; cur == nil || ev.CreatedAt > cur.CreatedAt {
			lists[ev.PubKey][ev.Kind] = ev
		}
	}
	return lists
}

// listedRelays is every relay an account publishes: its message relays, then
// where it reads, then where it writes.
func listedRelays(byKind map[int]*nostr.Event) []string {
	var dms, write []string
	if ev := byKind[nostr.KindDMRelayList]; ev != nil {
		for t := range ev.Tags.FindAll("relay") {
			dms = append(dms, t[1])
		}
	}
	if ev := byKind[nostr.KindRelayListMetadata]; ev != nil {
		for t := range ev.Tags.FindAll("r") {
			if len(t) > 2 && t[2] == "write" {
				write = append(write, t[1])
			}
		}
	}
	return slices.Concat(dms, inboxRelaysOf(byKind), write)
}

// extraRelayHost is raw's host name, "" when it has none.
func extraRelayHost(raw string) string {
	u, err := url.Parse(nostr.NormalizeURL(raw))
	if err != nil {
		return ""
	}
	return strings.TrimSuffix(strings.ToLower(u.Hostname()), ".")
}

// extraRelayAllowed: a public wss:// relay. Not this device, its network or
// the mesh.
func extraRelayAllowed(relay string) bool {
	host := extraRelayHost(relay)
	if host == "" || !strings.HasPrefix(relay, "wss://") || host == "localhost" || isFipsRelayKey(relay) {
		return false
	}
	for _, suffix := range []string{".localhost", ".local", ".onion"} {
		if strings.HasSuffix(host, suffix) {
			return false
		}
	}
	ip := net.ParseIP(host)
	return ip == nil || !forwardIPIsPrivate(ip)
}

// extraRelayResolves refuses a name that leads to a private address.
func extraRelayResolves(ctx context.Context, relay string) error {
	ctx, cancel := context.WithTimeout(ctx, extraRelayDial)
	defer cancel()
	addrs, err := net.DefaultResolver.LookupIPAddr(ctx, extraRelayHost(relay))
	if err != nil {
		return err
	}
	for _, a := range addrs {
		if forwardIPIsPrivate(a.IP) {
			return fmt.Errorf("%s leads to a private address", extraRelayHost(relay))
		}
	}
	return nil
}

// readRelay asks one relay for each account in turn over one connection, and
// closes it. It returns how many messages were new.
func (x *extraRelays) readRelay(ctx context.Context, url string, accounts []string, notifier *batchNotifier) (stored int, err error) {
	if err := x.resolves(ctx, url); err != nil {
		return 0, err
	}
	relay := nostr.NewRelay(ctx, url, nostr.WithRequestHeader{"User-Agent": []string{config.UserAgent}},
		nostr.WithNoticeHandler(func(string) {}))
	dctx, cancel := context.WithTimeout(ctx, extraRelayDial)
	err = relay.Connect(dctx)
	cancel()
	if err != nil {
		if ctx.Err() == nil {
			relayStatuses.dialFailed(url, err)
		}
		return 0, err
	}
	defer relay.Close()
	relayStatuses.dialOK(url)
	for _, account := range accounts {
		r := &extraRead{x: x, relay: relay, url: url, account: account, notifier: notifier}
		err = r.run(ctx)
		stored += r.stored
		if err != nil {
			return stored, err
		}
	}
	return stored, nil
}

// extraRead reads one account's messages from one relay.
type extraRead struct {
	x            *extraRelays
	relay        *nostr.Relay
	url, account string
	notifier     *batchNotifier
	stored       int
}

func (r *extraRead) run(ctx context.Context) error {
	if err := r.refusedBefore(ctx); err != nil {
		return err
	}
	start := time.Now().Unix()
	mark := r.x.state.read(r.url, r.account)
	recent := func(t int64) int64 { return max(t-int64(extraRelaysRecent/time.Second), 0) }
	if mark.Until == 0 {
		// Everything since the last read, or all of it the first time. Cut
		// short, what is left goes from Until down.
		mark.Top = start
		if err := r.window(ctx, recent(mark.Through), 0, func(oldest int64) {
			mark.Until = oldest
			r.x.state.setRead(r.url, r.account, mark)
		}); err != nil {
			return err
		}
	} else {
		// The last read stopped at Until: first what is new since, then the rest.
		if err := r.window(ctx, recent(mark.Top), 0, func(int64) {}); err != nil {
			return err
		}
		mark.Top = start
		r.x.state.setRead(r.url, r.account, mark)
		if err := r.window(ctx, recent(mark.Through), mark.Until, func(oldest int64) {
			mark.Until = oldest
			r.x.state.setRead(r.url, r.account, mark)
		}); err != nil {
			return err
		}
	}
	r.x.state.setRead(r.url, r.account, extraRelayRead{Through: mark.Top, At: time.Now().Unix()})
	return nil
}

// window pages from until (0: the newest) down to since, until a page brings
// nothing new. A relay may send fewer than asked for without saying so, so a
// short page proves nothing. at is told how far down it has got.
func (r *extraRead) window(ctx context.Context, since, until int64, at func(oldest int64)) error {
	seen := map[string]bool{}
	largest := 0
	for {
		from := nostr.Timestamp(since)
		f := nostr.Filter{Kinds: slices.Clone(dmKinds), Tags: nostr.TagMap{"p": []string{r.account}}, Limit: extraRelayPage}
		if since > 0 {
			f.Since = &from
		}
		if until > 0 {
			to := nostr.Timestamp(until)
			f.Until = &to
		}
		page, err := r.page(ctx, f)
		if err != nil {
			for _, ev := range page {
				r.take(ctx, ev) // it still arrived; how far this got doesn't move
			}
			return err
		}
		if len(page) == 0 {
			return nil
		}
		fresh, oldest := 0, int64(page[0].CreatedAt)
		for _, ev := range page {
			oldest = min(oldest, int64(ev.CreatedAt))
			if !seen[ev.ID] {
				seen[ev.ID] = true
				fresh++
				r.take(ctx, ev)
			}
		}
		if ctx.Err() != nil {
			return ctx.Err() // some of the page may not be stored
		}
		if fresh == 0 {
			if len(page) < largest {
				return nil // it has room for more, so there is no more
			}
			oldest-- // that second filled the page: go past it
		}
		largest = max(largest, len(page))
		if oldest < since || oldest <= 0 {
			return nil
		}
		until = oldest
		at(oldest)
	}
}

// extraWantsSignIn: some relays put a word of their own before the reason
// (relay.nostr.net: "ERROR: auth-required: ...").
func extraWantsSignIn(reason string) bool {
	return strings.Contains(reason, "auth-required:") || strings.Contains(reason, "restricted:")
}

// page is one REQ: what came, and an error unless the relay ended its answer.
func (r *extraRead) page(ctx context.Context, f nostr.Filter) ([]*nostr.Event, error) {
	ctx, cancel := context.WithTimeout(ctx, importPageMax)
	defer cancel()
	sub, err := r.relay.Subscribe(ctx, nostr.Filters{f})
	if err != nil {
		return nil, err
	}
	defer sub.Unsub()
	quiet := time.NewTimer(r.x.quiet)
	defer quiet.Stop()
	var page []*nostr.Event
	for {
		select {
		case ev, ok := <-sub.Events:
			if !ok {
				return page, errExtraSilent
			}
			page = append(page, ev)
			if f.Limit > 0 && len(page) >= f.Limit {
				return page, nil
			}
			quiet.Reset(r.x.quiet)
		case <-sub.EndOfStoredEvents:
			return page, nil
		case reason := <-sub.ClosedReason:
			if extraWantsSignIn(reason) {
				return page, errExtraSignIn
			}
			relayStatuses.noteClosed(r.url, reason)
			return page, fmt.Errorf("closed: %s", reason)
		case <-quiet.C:
			return page, errExtraSilent
		case <-ctx.Done():
			return page, context.Cause(ctx)
		}
	}
}

// take stores ev by the same rules as any other message. A stranger's kind 4
// is refused as elsewhere; its id is kept, since this relay won't be asked for
// that date again and the person may follow or write to them later.
func (r *extraRead) take(ctx context.Context, ev *nostr.Event) {
	if ctx.Err() != nil {
		return
	}
	r.x.storing.Lock()
	defer r.x.storing.Unlock()
	if ev.Kind == nostr.KindEncryptedDirectMessage && classifyInboxEvent(ctx, ev).reason == rejectNotInWot {
		r.x.state.refuse(ev.ID, extraRefusal{Relay: r.url, Account: r.account, Pubkey: ev.PubKey, At: int64(ev.CreatedAt)})
		return
	}
	db := r.x.wdbInbox
	if ev.Kind == nostr.KindGiftWrap {
		db = r.x.wdbChat
	}
	if isDuplicate(ctx, db, ev) {
		return
	}
	processInboxEvent(ctx, nostr.RelayEvent{Event: ev, Relay: r.relay}, r.x.wdbInbox, r.x.wdbChat, r.notifier, r.x.rejects, false)
	if isDuplicate(ctx, db, ev) {
		r.stored++
	}
}

// refusedBefore fetches the refused messages whose author may now write here.
func (r *extraRead) refusedBefore(ctx context.Context) error {
	may := rejectRecheck(ctx)
	ids := r.x.state.refusals(r.url, r.account, func(e extraRefusal) bool {
		return may(rejectEntry{ts: nostr.Timestamp(e.At), pubkey: e.Pubkey, accounts: []string{e.Account}, kind: nostr.KindEncryptedDirectMessage})
	})
	for some := range slices.Chunk(ids, 100) {
		page, err := r.page(ctx, nostr.Filter{IDs: some, Kinds: []int{nostr.KindEncryptedDirectMessage}, Tags: nostr.TagMap{"p": []string{r.account}}})
		if err != nil {
			return err
		}
		r.x.state.forgetRefusals(some)
		for _, ev := range page {
			r.take(ctx, ev)
		}
	}
	return nil
}
