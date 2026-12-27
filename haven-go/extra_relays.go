package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"maps"
	"math"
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
	extraRelayBudget = 5 * time.Minute
	extraRelayDial   = 10 * time.Second
	extraRelayQuiet  = 10 * time.Second
	extraRelayStart  = 3 * time.Second // the normal inbox dials first
	extraRelayPage   = 500
	extraSkipSignIn  = 7 * 24 * time.Hour
	extraSkipDead    = 24 * time.Hour
	// A relay that ignores the page size is read on to the end of its answer,
	// to these limits.
	extraAnswerMax      = 5000
	extraAnswerMaxBytes = 16 << 20
	extraOrderMin       = 10             // too few say nothing about the order
	extraNoListFor      = 24 * time.Hour // how long "no Never Connect list" is believed
	extraRelaysFile     = "db/extra_relays.json"
	extraHeldFile       = "db/extra_relays_held.json"
	extraRelaysRecent   = liveDMWindow // a wrap's backdate, and a late delivery
)

// extraRelaysWellKnown are asked after an account's own relays, best first,
// and only while the person has that switched on (extra_relays_switch.go).
// Each answered an ask for messages without a sign-in on 2026-12-27; the last
// four also offer one, so they may be keeping some back. nos.lol is here only
// to be read, never a default anywhere (Logen). Not relay.damus.io.
var extraRelaysWellKnown = []string{
	"wss://relay.primal.net",
	"wss://relay.btcforplebs.com",
	"wss://relay.snort.social",
	"wss://relay.nos.social",
	"wss://relay.ditto.pub",
	"wss://nos.lol",
	"wss://nostr.bitcoiner.social",
	"wss://nostr.mom",
	"wss://offchain.pub",
}

var (
	errExtraSignIn = errors.New("wants a sign-in")
	errExtraClosed = errors.New("closed the ask")
	errExtraSilent = errors.New("no answer")
	errExtraFlood  = errors.New("sent far more than asked for")
	errExtraOrder  = errors.New("sent its oldest messages first")
	errExtraStore  = errors.New("a message could not be stored")
)

// extraRelays is one relay cycle's checks.
type extraRelays struct {
	reading   func() []string // the relays the inbox reads already
	wellKnown []string
	known     *extraSwitch                                // whether wellKnown may be asked
	knew      bool                                        // and whether it could at the last check
	allowed   func(url string) bool                       // a public address, by its look
	resolves  func(ctx context.Context, url string) error // and by where its name leads
	// ask is a lookup on the seed relays, and whether any and all of them answered.
	ask      func(ctx context.Context, f nostr.Filter) (found []*nostr.Event, answered, all bool)
	wdbInbox eventstore.RelayWrapper
	wdbChat  eventstore.RelayWrapper
	start    time.Duration
	quiet    time.Duration
	state    *extraRelayState
	held     *extraHeld
	rejects  *tempRejects
	rest     time.Time // nothing is due before this

	storing sync.Mutex // relays are read at once, their messages stored one by one
}

func newExtraRelays(appfs afero.Fs, reading func() []string, wdbInbox, wdbChat eventstore.RelayWrapper, rejects *tempRejects) *extraRelays {
	return &extraRelays{
		reading: reading, wellKnown: extraRelaysWellKnown, known: extraWellKnownSwitch,
		allowed: extraRelayAllowed, resolves: extraRelayResolves, ask: extraAskSeeds,
		wdbInbox: wdbInbox, wdbChat: wdbChat,
		start: extraRelayStart, quiet: extraRelayQuiet, state: openExtraRelayState(appfs, extraRelaysFile), held: openExtraHeld(appfs, extraHeldFile), rejects: rejects,
	}
}

// loop checks at the start, each time the app comes back on screen, and when
// the well-known relays are switched on. A host that never says it is back (the
// Mac app, a standalone relay) gets the start's and the switch's only.
func (x *extraRelays) loop(ctx context.Context) {
	for ctx.Err() == nil && appForeground.wait(ctx) {
		on, cancel := appForeground.context(ctx)
		select {
		case <-on.Done():
		case <-time.After(x.start):
			for on.Err() == nil {
				x.known.load()
				_, switched := x.known.gate.state()
				x.check(on)
				for wellKnown := false; !wellKnown && on.Err() == nil; {
					select {
					case <-on.Done():
					case <-switched:
						wellKnown, switched = x.known.gate.state()
					}
				}
			}
		}
		<-on.Done()
		cancel()
	}
}

// check asks every relay that is due, all at once so the radio is on once.
func (x *extraRelays) check(ctx context.Context) {
	accounts := slices.Sorted(maps.Keys(whitelist()))
	x.state.prune(accounts, time.Now())
	notifier := &batchNotifier{}
	if x.recheckHeld(ctx, accounts, notifier) > 0 {
		finishRound(notifier, false)
	}
	known, _ := x.known.load()
	if known && !x.knew {
		x.rest = time.Time{}
	}
	x.knew = known
	if time.Now().Before(x.rest) {
		return
	}
	lists, ok := x.accountLists(ctx, accounts)
	if !ok {
		log.Println("📬 extra relays: Never Connect list unknown, not asking anyone")
		return
	}
	asks := x.due(x.pick(accounts, lists))
	if len(asks) == 0 || ctx.Err() != nil {
		return
	}
	// Switched off, what is asked of the well-known relays ends at once; what
	// is asked of a person's own goes on.
	whileOn, cancel := x.known.gate.context(ctx)
	defer cancel()
	var wg sync.WaitGroup
	var mu sync.Mutex
	failed := map[string]error{}
	stored, cut := 0, 0
	for relay, forAccounts := range asks {
		var own, others []string // the accounts that list it, and the rest
		for _, account := range forAccounts {
			if accountListsRelay(lists[account], relay) {
				own = append(own, account)
			} else {
				others = append(others, account)
			}
		}
		wg.Add(1)
		runsafe.Go("extraRelays.read", func() {
			defer wg.Done()
			until := time.Now().Add(extraRelayBudget)
			rctx, cancel := context.WithDeadline(ctx, until)
			defer cancel()
			n, err := x.readRelay(rctx, relay, own, notifier)
			if err == nil && len(others) > 0 {
				kctx, cancel := context.WithDeadline(whileOn, until)
				defer cancel()
				var more int
				if x.known.gate.isOn() {
					more, err = x.readRelay(kctx, relay, others, notifier)
				}
				n += more
				rctx = kctx
			}
			mu.Lock()
			defer mu.Unlock()
			stored += n
			if err != nil && rctx.Err() == nil {
				failed[relay] = err
			} else if len(own) == 0 && whileOn.Err() != nil {
				cut++
			}
		})
	}
	wg.Wait()
	for relay, err := range failed {
		switch {
		case errors.Is(err, errExtraStore): // not the relay's doing
		case errors.Is(err, errExtraSignIn):
			x.state.skip(relay, time.Now().Add(extraSkipSignIn))
		case len(failed) < len(asks)-cut: // else it may be this device that is offline
			x.state.skip(relay, time.Now().Add(extraSkipDead))
		}
	}
	x.state.save()
	if len(failed) == 0 && ctx.Err() == nil && (!known || whileOn.Err() == nil) {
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
	// Never Connect is one list for the whole device in the apps.
	never := map[string]bool{}
	for _, account := range accounts {
		if ev := lists[account][nostr.KindBlockedRelayList]; ev != nil {
			for t := range ev.Tags.FindAll("relay") {
				never[extraRelayHost(t[1])] = true
			}
		}
	}
	var wellKnown []string
	if x.known.gate.isOn() {
		wellKnown = x.wellKnown
	}
	now := time.Now()
	wanted := map[string][]string{}
	longest := 0
	for _, account := range accounts {
		for _, raw := range slices.Concat(listedRelays(lists[account]), wellKnown) {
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
			if slices.ContainsFunc(dmKinds, func(kind int) bool { return x.state.due(relay, account, kind, now) }) {
				out[relay] = append(out[relay], account)
			}
		}
	}
	return out
}

// accountLists is each account's relay lists and its Never Connect list. It
// says no when it can't tell whether there is a Never Connect list.
func (x *extraRelays) accountLists(ctx context.Context, accounts []string) (map[string]map[int]*nostr.Event, bool) {
	lists := accountRelayLists(ctx, accounts)
	keep := func(ev *nostr.Event) {
		if ev == nil || ev.Kind != nostr.KindBlockedRelayList || !slices.Contains(accounts, ev.PubKey) {
			return
		}
		if lists[ev.PubKey] == nil {
			lists[ev.PubKey] = map[int]*nostr.Event{}
		}
		if cur := lists[ev.PubKey][ev.Kind]; cur == nil || ev.CreatedAt > cur.CreatedAt {
			lists[ev.PubKey][ev.Kind] = ev
		}
	}
	if outboxDB == nil {
		return nil, false
	}
	ch, err := outboxDB.QueryEvents(ctx, nostr.Filter{Kinds: []int{nostr.KindBlockedRelayList}, Authors: accounts})
	if err != nil {
		return nil, false
	}
	for ev := range ch {
		keep(ev)
	}
	var unknown []string
	for _, account := range accounts {
		if lists[account][nostr.KindBlockedRelayList] == nil && !x.state.hasNoList(account, time.Now()) {
			unknown = append(unknown, account)
		}
	}
	if len(unknown) > 0 {
		found, answered, all := x.ask(ctx, nostr.Filter{Kinds: []int{nostr.KindBlockedRelayList}, Authors: unknown})
		if !answered {
			return nil, false
		}
		for _, ev := range found {
			keep(ev)
		}
		for _, account := range unknown {
			if all && lists[account][nostr.KindBlockedRelayList] == nil {
				x.state.setNoList(account, time.Now())
			}
		}
	}
	return lists, ctx.Err() == nil
}

func extraAskSeeds(ctx context.Context, f nostr.Filter) (found []*nostr.Event, answered, all bool) {
	if pool == nil {
		return nil, false, false
	}
	ctx, cancel := context.WithTimeout(ctx, accountRelayListTimeout)
	defer cancel()
	seeds := importRelays()
	n := fetchAnswered(ctx, seeds, f, func(ev nostr.RelayEvent) { found = append(found, ev.Event) })
	return found, n > 0, n == len(seeds)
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

func accountListsRelay(byKind map[int]*nostr.Event, relay string) bool {
	return slices.ContainsFunc(listedRelays(byKind), func(r string) bool { return nostr.NormalizeURL(r) == relay })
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

// readRelay asks one relay for each account in turn, and returns how many
// messages were new.
func (x *extraRelays) readRelay(ctx context.Context, url string, accounts []string, notifier *batchNotifier) (stored int, err error) {
	if len(accounts) == 0 {
		return 0, nil
	}
	if err := x.resolves(ctx, url); err != nil {
		return 0, err
	}
	for _, account := range accounts {
		n, err := x.readAccount(ctx, url, account, notifier)
		stored += n
		if err != nil {
			return stored, err
		}
	}
	return stored, nil
}

// readAccount asks for one account over a connection of its own: two accounts
// on one connection would tell the relay they belong together.
func (x *extraRelays) readAccount(ctx context.Context, url, account string, notifier *batchNotifier) (int, error) {
	relay := nostr.NewRelay(ctx, url, nostr.WithRequestHeader{"User-Agent": []string{config.UserAgent}},
		nostr.WithNoticeHandler(func(string) {}))
	dctx, cancel := context.WithTimeout(ctx, extraRelayDial)
	err := relay.Connect(dctx)
	cancel()
	if err != nil {
		if ctx.Err() == nil {
			relayStatuses.dialFailed(url, err)
		}
		return 0, err
	}
	defer relay.Close()
	relayStatuses.dialOK(url)
	r := &extraRead{x: x, relay: relay, url: url, account: account, notifier: notifier}
	err = r.run(ctx)
	return r.stored, err
}

// extraRead reads one account's messages from one relay.
type extraRead struct {
	x            *extraRelays
	relay        *nostr.Relay
	url, account string
	notifier     *batchNotifier
	stored       int
}

// run reads each kind by itself, with a place of its own: a relay may limit
// each kind apart, and one page can't tell how far down it is complete for both.
// Wraps first, they are what is written today.
func (r *extraRead) run(ctx context.Context) error {
	var failed error
	for _, kind := range []int{nostr.KindGiftWrap, nostr.KindEncryptedDirectMessage} {
		if !r.x.state.due(r.url, r.account, kind, time.Now()) {
			continue
		}
		err := r.runKind(ctx, kind)
		if failed == nil {
			failed = err
		}
		switch {
		case err == nil, errors.Is(err, errExtraStore), errors.Is(err, errExtraSignIn):
		case errors.Is(err, errExtraClosed) && relayStatuses.blocked(r.url) == nil:
		default:
			return failed // the line, or the relay wants no more asks at all
		}
		// The relay may refuse one kind only, and a store may fail for one.
	}
	return failed
}

func (r *extraRead) runKind(ctx context.Context, kind int) error {
	start := time.Now().Unix()
	mark := r.x.state.read(r.url, r.account, kind)
	if mark.Through > start || mark.Top > start {
		mark = extraRelayRead{} // the clock was ahead then: when it was is unknown
	}
	recent := func(t int64) int64 { return max(t-int64(extraRelaysRecent/time.Second), 0) }
	if mark.Until == 0 {
		// Everything since the last read, or all of it the first time. Cut
		// short, what is left goes from Until down.
		mark.Top = start
		if err := r.window(ctx, kind, recent(mark.Through), 0, func(oldest int64) {
			mark.Until = oldest
			r.x.state.setRead(r.url, r.account, kind, mark)
		}); err != nil {
			return err
		}
	} else {
		// The last read stopped at Until: first what is new since, then the rest.
		if err := r.window(ctx, kind, recent(mark.Top), 0, func(int64) {}); err != nil {
			return err
		}
		mark.Top = start
		r.x.state.setRead(r.url, r.account, kind, mark)
		if err := r.window(ctx, kind, recent(mark.Through), mark.Until, func(oldest int64) {
			mark.Until = oldest
			r.x.state.setRead(r.url, r.account, kind, mark)
		}); err != nil {
			return err
		}
	}
	r.x.state.setRead(r.url, r.account, kind, extraRelayRead{Through: mark.Top, At: time.Now().Unix()})
	return nil
}

// window pages from until (0: the newest) down to since, until a page brings
// nothing new. A relay may send fewer than asked for without saying so, so a
// short page proves nothing. at is told where it goes on from
// (extra_relays_page.go).
func (r *extraRead) window(ctx context.Context, kind int, since, until int64, at func(oldest int64)) error {
	p := extraPaging{until: until, seen: map[string]bool{}}
	for {
		from := nostr.Timestamp(since)
		f := nostr.Filter{Kinds: []int{kind}, Tags: nostr.TagMap{"p": []string{r.account}}, Limit: extraRelayPage}
		if since > 0 {
			f.Since = &from
		}
		if p.until > 0 {
			to := nostr.Timestamp(p.until)
			f.Until = &to
		}
		page, err := r.page(ctx, f)
		if err != nil {
			for _, ev := range page {
				_ = r.take(ctx, ev) // it still arrived; how far this got doesn't move
			}
			r.x.held.save()
			return err
		}
		if len(page) == 0 {
			return nil
		}
		var failed error
		for _, ev := range page {
			if !p.seen[ev.ID] {
				if err := r.take(ctx, ev); err != nil {
					failed = err // the rest of the page may still be stored
				}
			}
		}
		if err := r.x.held.save(); err != nil && failed == nil {
			failed = errExtraStore
		}
		if failed != nil {
			return failed
		}
		if !p.next(page) || p.until < since {
			return nil
		}
		at(p.until)
	}
}

// extraWantsSignIn: this relay won't answer without a sign-in, which an extra
// relay never gets.
func extraWantsSignIn(reason string) bool {
	return nostr.IsAuthRequired(reason) || nostr.HasReason(reason, "restricted")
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
	size := 0
	for {
		select {
		case ev, ok := <-sub.Events:
			if !ok {
				return page, errExtraSilent
			}
			page = append(page, ev)
			size += len(ev.Content)
			if len(page) > extraAnswerMax || size > extraAnswerMaxBytes {
				return page, errExtraFlood
			}
			quiet.Reset(r.x.quiet)
		case <-sub.EndOfStoredEvents:
			// A line that drops can lose messages go-nostr had yet to hand
			// over, and the end still comes through.
			if sub.Context.Err() != nil {
				return page, errExtraSilent
			}
			// Oldest first, a cut answer leaves out the newest, and the paging
			// goes the other way.
			if extraOldestFirst(page) {
				return page, errExtraOrder
			}
			return page, nil
		case reason := <-sub.ClosedReason:
			if extraWantsSignIn(reason) {
				return page, errExtraSignIn
			}
			relayStatuses.noteClosed(r.url, reason)
			return page, fmt.Errorf("%w: %s", errExtraClosed, reason)
		case <-quiet.C:
			return page, errExtraSilent
		case <-ctx.Done():
			return page, context.Cause(ctx)
		}
	}
}

// extraOldestFirst goes by most neighbours: one that arrived live can be first
// or last with any date, and some swap places on their way here.
func extraOldestFirst(page []*nostr.Event) bool {
	up, down := 0, 0
	for i := 1; i < len(page); i++ {
		switch {
		case page[i].CreatedAt > page[i-1].CreatedAt:
			up++
		case page[i].CreatedAt < page[i-1].CreatedAt:
			down++
		}
	}
	return len(page) >= extraOrderMin && up > down
}

// extraNeverStored: the stores refuse ev however often it comes, as the normal
// inbox finds out too (eventstore's internal/binary/limits.go). Counted as a
// failure, one such message would keep a relay's place where it is for good.
// One dated ahead still comes once its time has: every later ask includes it.
func extraNeverStored(ev *nostr.Event) bool {
	if len(ev.Content) > math.MaxUint16 || len(ev.Tags) > math.MaxUint16 || isFutureEvent(ev, nostr.Now()) {
		return true
	}
	return slices.ContainsFunc(ev.Tags, func(t nostr.Tag) bool {
		return len(t) > math.MaxUint8 || slices.ContainsFunc(t, func(s string) bool { return len(s) > math.MaxUint16 })
	})
}

func (r *extraRead) take(ctx context.Context, ev *nostr.Event) error {
	stored, err := r.x.take(ctx, nostr.RelayEvent{Event: ev, Relay: r.relay}, r.notifier)
	if stored {
		r.stored++
	}
	return err
}

// take stores ev by the same rules as any other message, and says whether it
// was new. A kind 4 from a stranger or someone blocked is refused as elsewhere,
// but kept aside still encrypted: this relay won't be asked for that date
// again, and asking for it by id would tell the relay you wrote to them. An
// error means ev is neither stored nor settled.
func (x *extraRelays) take(ctx context.Context, ev nostr.RelayEvent, notifier *batchNotifier) (stored bool, err error) {
	x.storing.Lock()
	defer x.storing.Unlock()
	if ctx.Err() != nil {
		return false, ctx.Err()
	}
	if extraNeverStored(ev.Event) {
		log.Printf("📬 extra relays: a message that can't be stored, going on without it: %s", ev.ID)
		return false, nil
	}
	c := classifyInboxEvent(ctx, ev.Event)
	if !c.accept {
		if ev.Kind == nostr.KindEncryptedDirectMessage && !c.reason.permanent() {
			x.held.hold(ev.Event)
		}
		return false, ctx.Err()
	}
	db := x.wdbInbox
	if c.chat {
		db = x.wdbChat
	}
	if isDuplicate(ctx, db, ev.Event) || isDeleted(ctx, db.Store, ev.Event) {
		return false, ctx.Err()
	}
	processInboxEvent(ctx, ev, x.wdbInbox, x.wdbChat, notifier, x.rejects, false)
	if !isDuplicate(ctx, db, ev.Event) {
		return false, errExtraStore
	}
	return true, nil
}

// recheckHeld stores the kept messages whose author may write here by now. It
// asks no relay. It returns how many it stored.
func (x *extraRelays) recheckHeld(ctx context.Context, accounts []string, notifier *batchNotifier) (stored int) {
	may := rejectRecheck(ctx)
	for _, ev := range x.held.all(accounts, time.Now()) {
		if ctx.Err() != nil {
			break
		}
		if !may(rejectEntry{ts: ev.CreatedAt, pubkey: ev.PubKey, accounts: taggedAccounts(ev), kind: ev.Kind}) {
			continue
		}
		// Its last copy: it goes only once the store has it.
		isNew, err := x.take(ctx, nostr.RelayEvent{Event: ev}, notifier)
		if err != nil || !classifyInboxEvent(ctx, ev).accept {
			continue
		}
		x.held.drop(ev.ID)
		if isNew {
			stored++
		}
	}
	x.held.save()
	return stored
}
