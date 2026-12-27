package main

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

// extraFake is a relay that holds events, caps its answers and notes each ask.
type extraFake struct {
	url    string
	mu     sync.Mutex
	events []*nostr.Event
	asks   []nostr.Filter
	conns  int
	writes int
	page   func(n int) (refusal string) // before the n-th answer

	live func(n int, page []*nostr.Event) []*nostr.Event // what the n-th answer becomes

	ignoreLimit, oldestFirst bool
	perKind                  map[int]int // a limit for each kind apart
}

func newExtraFake(t *testing.T, limit int, events ...*nostr.Event) *extraFake {
	t.Helper()
	skipWithoutSockets(t)
	r := &extraFake{events: events}
	rl := khatru.NewRelay()
	rl.OnConnect = append(rl.OnConnect, func(context.Context) {
		r.mu.Lock()
		defer r.mu.Unlock()
		r.conns++
	})
	rl.RejectFilter = append(rl.RejectFilter, func(_ context.Context, f nostr.Filter) (bool, string) {
		r.mu.Lock()
		r.asks = append(r.asks, f)
		n, page := len(r.asks), r.page
		r.mu.Unlock()
		if page == nil {
			return false, ""
		}
		why := page(n)
		return why != "", why
	})
	rl.RejectEvent = append(rl.RejectEvent, func(context.Context, *nostr.Event) (bool, string) {
		r.mu.Lock()
		defer r.mu.Unlock()
		r.writes++
		return true, "no"
	})
	rl.QueryEvents = append(rl.QueryEvents, func(_ context.Context, f nostr.Filter) (chan *nostr.Event, error) {
		r.mu.Lock()
		defer r.mu.Unlock()
		var out []*nostr.Event
		for _, ev := range r.events {
			if f.Matches(ev) {
				out = append(out, ev)
			}
		}
		slices.SortStableFunc(out, func(a, b *nostr.Event) int { return cmp.Compare(b.CreatedAt, a.CreatedAt) })
		if r.oldestFirst {
			slices.Reverse(out)
		}
		var page []*nostr.Event
		sent := map[int]int{} // by kind, or all under 0
		for _, ev := range out {
			of, limit := 0, limit
			if r.perKind != nil {
				of, limit = ev.Kind, r.perKind[ev.Kind]
			}
			if i := sent[of]; i < limit && (f.Limit == 0 || r.ignoreLimit || i < f.Limit) {
				page = append(page, ev)
			}
			sent[of]++
		}
		if r.live != nil {
			page = r.live(len(r.asks), page)
		}
		ch := make(chan *nostr.Event, len(page))
		for _, ev := range page {
			ch <- ev
		}
		close(ch)
		return ch, nil
	})
	srv := httptest.NewServer(rl)
	t.Cleanup(srv.Close)
	r.url = nostr.NormalizeURL("ws" + strings.TrimPrefix(srv.URL, "http"))
	return r
}

func (r *extraFake) asked() []nostr.Filter {
	r.mu.Lock()
	defer r.mu.Unlock()
	return slices.Clone(r.asks)
}

func (r *extraFake) add(evs ...*nostr.Event) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.events = append(r.events, evs...)
}

func extraWrap(t *testing.T, to string, at nostr.Timestamp) *nostr.Event {
	t.Helper()
	ev := &nostr.Event{Kind: nostr.KindGiftWrap, CreatedAt: at, Tags: nostr.Tags{{"p", to}}, Content: "x"}
	if err := ev.Sign(nostr.GeneratePrivateKey()); err != nil {
		t.Fatal(err)
	}
	return ev
}

func relayListOf(t *testing.T, sk string, kind int, tags ...nostr.Tag) *nostr.Event {
	t.Helper()
	ev := &nostr.Event{Kind: kind, CreatedAt: nostr.Now() - 60, Tags: tags}
	if err := ev.Sign(sk); err != nil {
		t.Fatal(err)
	}
	return ev
}

// extraFixture is a check on loopback relays: a is an account with a key, and
// so is b (newDMFixture's b has none and can publish no list).
func extraFixture(t *testing.T, wellKnown ...string) (dmFixture, *extraRelays, string) {
	t.Helper()
	f := newDMFixture(t)
	delete(config.WhitelistedPubKeys, f.b)
	bSK := nostr.GeneratePrivateKey()
	f.b, _ = nostr.GetPublicKey(bSK)
	config.WhitelistedPubKeys[f.b] = struct{}{}
	relayStatuses.resetForTest()
	t.Cleanup(relayStatuses.resetForTest)
	prev := pool
	pool = nil
	t.Cleanup(func() { pool = prev })
	x := newExtraRelays(afero.NewMemMapFs(), func() []string { return nil },
		eventstore.RelayWrapper{Store: inboxDB}, eventstore.RelayWrapper{Store: chatDB}, &tempRejects{})
	x.wellKnown = wellKnown
	x.known = testSwitch(t, true)
	x.allowed = func(string) bool { return true }
	x.resolves = func(context.Context, string) error { return nil }
	x.never = newNeverConnectLists()
	x.never.ask = func(context.Context, nostr.Filter) ([]*nostr.Event, bool, bool) { return nil, true, true }
	x.start, x.quiet = 0, 500*time.Millisecond
	return f, x, bSK
}

// placeOf is how far the wraps were read, unfinished while either kind is.
func placeOf(x *extraRelays, relay, account string) extraRelayRead {
	mark := x.state.read(relay, account, nostr.KindGiftWrap)
	mark.At = min(mark.At, x.state.read(relay, account, nostr.KindEncryptedDirectMessage).At)
	return mark
}

func setPlace(x *extraRelays, relay, account string, mark extraRelayRead) {
	for _, kind := range dmKinds {
		x.state.setRead(relay, account, kind, mark)
	}
}

func testSwitch(t *testing.T, on bool) *extraSwitch {
	t.Helper()
	path := filepath.Join(t.TempDir(), extraSwitchFile)
	s := &extraSwitch{path: func() string { return path }, gate: newForegroundGate(false)}
	if err := s.set(on); err != nil {
		t.Fatal(err)
	}
	return s
}

func stores(t *testing.T, db DBBackend, ev *nostr.Event) bool {
	t.Helper()
	return isDuplicate(context.Background(), eventstore.RelayWrapper{Store: db}, ev)
}

func TestMessagesOnlyOnAnExtraRelayArrive(t *testing.T) {
	now := nostr.Now()
	known := newExtraFake(t, 500)
	f, x, _ := extraFixture(t, known.url)
	wrap, old := extraWrap(t, f.a, now-40*3600), dm(t, f.aSK, f.b, now-400*day, "old")
	listed := newExtraFake(t, 500, wrap)
	read := newExtraFake(t, 500)
	known.add(old)
	save(t, outboxDB, relayListOf(t, f.aSK, nostr.KindRelayListMetadata, nostr.Tag{"r", listed.url, "write"}, nostr.Tag{"r", read.url}))
	x.reading = func() []string { return []string{read.url} }

	x.check(f.ctx)
	if !stores(t, chatDB, wrap) || !stores(t, inboxDB, old) {
		t.Fatalf("arrived: the wrap on the account's own relay %v, the kind 4 on a well-known one %v, want both", stores(t, chatDB, wrap), stores(t, inboxDB, old))
	}
	if n := len(read.asked()); n != 0 {
		t.Errorf("a relay the inbox reads already was asked %d times", n)
	}
	for _, ask := range slices.Concat(listed.asked(), known.asked()) {
		if len(ask.Kinds) != 1 || !slices.Contains(dmKinds, ask.Kinds[0]) || len(ask.Tags["p"]) != 1 {
			t.Errorf("asked for %v, want only one account's messages", ask)
		}
	}

	// Within the hour nobody is asked, also not after a restart.
	asked := len(listed.asked())
	x.check(f.ctx)
	again := newExtraRelays(x.state.fs, x.reading, x.wdbInbox, x.wdbChat, x.rejects)
	again.wellKnown, again.known, again.allowed, again.resolves, again.never = x.wellKnown, x.known, x.allowed, x.resolves, x.never
	again.check(f.ctx)
	if n := len(listed.asked()); n != asked {
		t.Fatalf("asked %d more times within the hour", n-asked)
	}

	// Later only what is new is asked for, less a wrap's backdate.
	mark := placeOf(again, listed.url, f.a)
	mark.At -= int64(extraRelayEvery / time.Second)
	setPlace(again, listed.url, f.a, mark)
	late := extraWrap(t, f.a, now-50*3600)
	listed.add(late)
	again.check(f.ctx)
	if !stores(t, chatDB, late) {
		t.Error("a wrap backdated by 50 h, sent after the first check, did not arrive")
	}
	next := listed.asked()[asked]
	if next.Since == nil || int64(*next.Since) != mark.Through-int64(extraRelaysRecent/time.Second) {
		t.Errorf("the next check asked since %v, want 54 h before %d", next.Since, mark.Through)
	}
	if listed.writes+known.writes > 0 {
		t.Error("something was written to an extra relay")
	}
}

func TestBadExtraRelaysDoNoHarm(t *testing.T) {
	now := nostr.Now()
	silent, signIn, good := newExtraFake(t, 500), newExtraFake(t, 500), newExtraFake(t, 500)
	gone := newExtraFake(t, 500)
	f, x, _ := extraFixture(t, silent.url, signIn.url, "ws://127.0.0.1:1", gone.url, good.url)
	delete(config.WhitelistedPubKeys, f.b) // one account: which ask is whose is then plain
	stop := make(chan struct{})
	t.Cleanup(func() { close(stop) })
	silent.page = func(int) string { <-stop; return "" }
	signIn.page = func(int) string { return "ERROR: auth-required: who are you" }
	wrap := extraWrap(t, f.a, now)
	good.add(wrap)
	// The account's own relay: the pool would sign in to it.
	save(t, outboxDB, relayListOf(t, f.aSK, nostr.KindDMRelayList, nostr.Tag{"relay", signIn.url}))

	// A page that goes missing half way: what came is kept, the mark stays.
	part := extraWrap(t, f.a, now-100)
	gone.add(part)
	hold := make(chan struct{})
	t.Cleanup(func() { close(hold) })
	gone.page = func(n int) string {
		if n > 1 {
			<-hold
		}
		return ""
	}

	started := time.Now()
	x.check(f.ctx)
	if took := time.Since(started); took > 5*time.Second {
		t.Errorf("the check took %v", took)
	}
	if !stores(t, chatDB, wrap) || !stores(t, chatDB, part) {
		t.Error("a message on a good relay did not arrive beside the bad ones")
	}
	if placeOf(x, good.url, f.a).At == 0 {
		t.Error("the good relay is not marked as read")
	}
	for name, url := range map[string]string{"silent": silent.url, "sign-in": signIn.url, "dead": "ws://127.0.0.1:1", "cut off": gone.url} {
		if got := placeOf(x, url, f.a); got.At != 0 || got.Through != 0 {
			t.Errorf("%s relay marked as read: %+v", name, got)
		}
		if !x.state.skipped(url, time.Now().Add(23*time.Hour)) {
			t.Errorf("%s relay is asked again within a day", name)
		}
	}
	if !x.state.skipped(signIn.url, time.Now().Add(6*24*time.Hour)) {
		t.Error("the sign-in relay is asked again within the week")
	}
	if n := len(signIn.asked()); n != len(dmKinds) {
		t.Errorf("the sign-in relay was asked %d times, want once per kind", n)
	}
}

func TestAllExtraRelaysFailingIsBeingOffline(t *testing.T) {
	f, x, _ := extraFixture(t, "ws://127.0.0.1:1", "ws://127.0.0.1:2")
	x.check(f.ctx)
	if x.state.skipped("ws://127.0.0.1:1", time.Now()) || x.state.skipped("ws://127.0.0.1:2", time.Now()) {
		t.Fatal("relays were left out for a day by a device that was offline")
	}
	if !x.rest.IsZero() {
		t.Fatal("the next return to the app would not try again")
	}
}

func TestExtraRelaysKeepAccountsApart(t *testing.T) {
	now := nostr.Now()
	shared := newExtraFake(t, 500)
	f, x, bSK := extraFixture(t, shared.url)
	toA, toB := extraWrap(t, f.a, now), extraWrap(t, f.b, now)
	ofA, ofB := newExtraFake(t, 500, toA, toB), newExtraFake(t, 500, toB)
	save(t, outboxDB, relayListOf(t, f.aSK, nostr.KindDMRelayList, nostr.Tag{"relay", ofA.url}))
	save(t, outboxDB, relayListOf(t, bSK, nostr.KindDMRelayList, nostr.Tag{"relay", ofB.url}))
	x.check(f.ctx)

	about := func(r *extraFake) (accounts []string) {
		for _, ask := range r.asked() {
			for _, p := range ask.Tags["p"] {
				if !slices.Contains(accounts, p) {
					accounts = append(accounts, p)
				}
			}
			if len(ask.Tags["p"]) != 1 {
				t.Errorf("one ask named %d accounts", len(ask.Tags["p"]))
			}
		}
		slices.Sort(accounts)
		return accounts
	}
	both := []string{f.a, f.b}
	slices.Sort(both)
	if got := about(ofA); !slices.Equal(got, []string{f.a}) {
		t.Errorf("A's relay was asked about %v, want only A", got)
	}
	if got := about(ofB); !slices.Equal(got, []string{f.b}) {
		t.Errorf("B's relay was asked about %v, want only B", got)
	}
	if got := about(shared); !slices.Equal(got, both) {
		t.Errorf("the well-known relay was asked about %v, want both", got)
	}
	if shared.conns != 2 || len(shared.asked()) != 4 {
		t.Errorf("%d asks over %d connections, want one connection per account", len(shared.asked()), shared.conns)
	}
	if !stores(t, chatDB, toA) || !stores(t, chatDB, toB) {
		t.Error("a message did not arrive")
	}
	if placeOf(x, ofA.url, f.b).At != 0 || placeOf(x, ofA.url, f.a).At == 0 {
		t.Error("the marks of A's relay are not A's alone")
	}
	// An account taken off the device leaves nothing behind.
	x.state.prune([]string{f.a}, time.Now())
	if placeOf(x, shared.url, f.b).At != 0 || placeOf(x, shared.url, f.a).At == 0 {
		t.Error("removing B did not drop exactly B's marks")
	}
}

func TestALongExtraReadGoesOnWhereItStopped(t *testing.T) {
	now := nostr.Now()
	f, x, _ := extraFixture(t)
	var evs []*nostr.Event
	for i := range 450 {
		evs = append(evs, extraWrap(t, f.a, now-nostr.Timestamp(i/3)*day)) // three a second, 150 days
	}
	relay := newExtraFake(t, 100, evs...) // caps at 100 without saying so
	x.wellKnown = []string{relay.url}
	ctx, leave := context.WithCancel(f.ctx)
	relay.page = func(n int) string {
		if n == 4 { // the other account may have come first, with one ask per kind
			leave() // the person leaves the app
		}
		return ""
	}
	x.check(ctx)
	mark := placeOf(x, relay.url, f.a)
	if mark.At != 0 || mark.Through != 0 || mark.Until == 0 {
		t.Fatalf("cut short, the mark is %+v, want unfinished with a place to go on", mark)
	}
	if x.state.skipped(relay.url, time.Now()) {
		t.Fatal("leaving the app put the relay on hold")
	}
	fresh := extraWrap(t, f.a, now+1)
	relay.add(fresh)
	x.check(f.ctx)
	for i, ev := range append(evs, fresh) {
		if !stores(t, chatDB, ev) {
			t.Fatalf("message %d of %d is missing", i, len(evs)+1)
		}
	}
	deep := 0
	for _, ask := range relay.asked()[4:] {
		if ask.Kinds[0] == nostr.KindGiftWrap && ask.Tags["p"][0] == f.a && ask.Until == nil && ask.Since == nil {
			deep++
		}
	}
	if deep > 0 {
		t.Error("the second check started the whole read again")
	}
	if got := placeOf(x, relay.url, f.a); got.At == 0 || got.Until != 0 || got.Through < int64(now) {
		t.Errorf("read to the end, the mark is %+v", got)
	}
}

// later makes x due again, as an hour later.
func later(x *extraRelays, relay, account string) {
	mark := placeOf(x, relay, account)
	if mark.At > 0 {
		mark.At = 1
		setPlace(x, relay, account, mark)
	}
	x.rest = time.Time{}
}

func TestAStrangersKind4OnAnExtraRelayComesOnceYouWrite(t *testing.T) {
	now := nostr.Now()
	f, x, _ := extraFixture(t)
	blockedSK := nostr.GeneratePrivateKey()
	blocked, _ := nostr.GetPublicKey(blockedSK)
	config.BlacklistedPubKeys[blocked] = struct{}{}
	theirs, other := dm(t, f.sSK, f.a, now-90*3600, "hi"), dm(t, nostr.GeneratePrivateKey(), f.a, now-90*3600, "buy")
	fromBlocked := dm(t, blockedSK, f.a, now-90*3600, "hey")
	relay := newExtraFake(t, 500, theirs, other, fromBlocked)
	x.wellKnown = []string{relay.url}
	x.check(f.ctx)
	if stores(t, inboxDB, theirs) || stores(t, inboxDB, other) || stores(t, inboxDB, fromBlocked) {
		t.Fatal("a kind 4 from a stranger or someone blocked was let in")
	}
	asked := len(relay.asked())

	// Answered over NIP-17, or by kind 4: theirs is stored on the next return,
	// also after a restart, and no relay is asked for it.
	save(t, chatDB, extraWrap(t, f.stranger, now))
	x.held = openExtraHeld(x.state.fs, extraHeldFile)

	// While nothing can be stored it is not let go.
	good := x.wdbInbox
	x.wdbInbox = eventstore.RelayWrapper{Store: fullDisk{inboxDB}}
	x.check(f.ctx)
	x.wdbInbox = good
	if stores(t, inboxDB, theirs) || len(x.held.data) != 3 {
		t.Fatalf("with a full disk %d are held, want all 3", len(x.held.data))
	}
	x.check(f.ctx)
	if !stores(t, inboxDB, theirs) || stores(t, inboxDB, other) || stores(t, inboxDB, fromBlocked) {
		t.Fatal("after writing to them, want theirs stored and nobody else's")
	}
	delete(config.BlacklistedPubKeys, blocked)
	save(t, outboxDB, dm(t, f.aSK, blocked, now, "sorry"))
	x.check(f.ctx)
	if !stores(t, inboxDB, fromBlocked) {
		t.Error("unblocked and written to, their message did not come")
	}
	if n := len(relay.asked()); n != asked {
		t.Errorf("the relay was asked %d more times", n-asked)
	}
	for _, ask := range relay.asked() {
		if len(ask.IDs) > 0 {
			t.Error("a relay was asked for one message by its id")
		}
	}
	if len(x.held.data) != 1 {
		t.Errorf("%d messages are held, want only the other stranger's", len(x.held.data))
	}
}

func TestHeldMessagesAreBounded(t *testing.T) {
	now := time.Now()
	h := openExtraHeld(afero.NewMemMapFs(), extraHeldFile)
	put := func(id string, at int, size int, seen time.Time) {
		h.hold(&nostr.Event{ID: id, CreatedAt: nostr.Timestamp(at), Tags: nostr.Tags{{"p", "a"}}, Content: strings.Repeat("x", size)})
		m := h.data[id]
		m.Seen = seen.Unix()
		h.data[id] = m
	}
	for i := range extraHeldMax + 5 {
		put(fmt.Sprint(i), i, 10, now)
	}
	put("huge", 1<<30, extraHeldMaxBytes+1, now)
	if err := h.save(); err != nil {
		t.Fatal(err)
	}
	if _, oldest := h.data["0"]; oldest || h.data["huge"].Event != nil || len(h.data) < extraHeldMax-1 {
		t.Errorf("%d held, the oldest still there: %v", len(h.data), oldest)
	}
	put("long ago", 1, 10, now.Add(-extraHeldFor-time.Hour))
	if n := len(h.all([]string{"a"}, now)); n != len(h.data) || h.data["long ago"].Event != nil {
		t.Error("one held too long was kept")
	}
	if n := len(h.all([]string{"b"}, now)); n != 0 || len(h.data) != 0 {
		t.Error("messages stayed after their account was removed")
	}
}

// fullDisk is a store that takes nothing.
type fullDisk struct{ DBBackend }

func (fullDisk) SaveEvent(context.Context, *nostr.Event) error { return errors.New("disk full") }

func TestAMessageThatIsNotStoredIsAskedForAgain(t *testing.T) {
	now := nostr.Now()
	f, x, _ := extraFixture(t)
	wrap := extraWrap(t, f.a, now-90*3600)
	relay := newExtraFake(t, 500, wrap)
	x.wellKnown = []string{relay.url}
	good := x.wdbChat
	x.wdbChat = eventstore.RelayWrapper{Store: fullDisk{chatDB}}
	x.check(f.ctx)
	if mark := placeOf(x, relay.url, f.a); mark != (extraRelayRead{}) {
		t.Errorf("with a full disk the place moved: %+v", mark)
	}
	if x.state.skipped(relay.url, time.Now()) {
		t.Error("the relay is left out for this device's full disk")
	}
	x.wdbChat = good
	later(x, relay.url, f.a)
	x.check(f.ctx)
	if !stores(t, chatDB, wrap) {
		t.Error("the message did not come once there was room")
	}
}

func TestExtraRelaysThatIgnoreTheLimit(t *testing.T) {
	for _, tc := range []struct {
		name        string
		n           int
		oldestFirst bool
		read        bool // to the end, so its place moves
	}{{"newest first", 1500, false, true}, {"oldest first", 1500, true, false}, {"far too many", extraAnswerMax + 100, false, false}} {
		t.Run(tc.name, func(t *testing.T) {
			f, x, _ := extraFixture(t)
			delete(config.WhitelistedPubKeys, f.b)
			var evs []*nostr.Event
			now := nostr.Now()
			for i := range tc.n {
				evs = append(evs, extraWrap(t, f.a, now-nostr.Timestamp(i+1)*600))
			}
			relay := newExtraFake(t, 1<<30, evs...)
			relay.ignoreLimit, relay.oldestFirst = true, tc.oldestFirst
			good := newExtraFake(t, 500)
			x.wellKnown = []string{relay.url, good.url}
			x.check(f.ctx)
			if mark := placeOf(x, relay.url, f.a); (mark.At > 0) != tc.read || !tc.read && mark != (extraRelayRead{}) {
				t.Errorf("its place is %+v", mark)
			}
			if x.state.skipped(relay.url, time.Now()) == tc.read {
				t.Errorf("left out for a day: %v", !tc.read)
			}
			if tc.n <= extraAnswerMax {
				for i, ev := range evs {
					if !stores(t, chatDB, ev) {
						t.Fatalf("message %d of %d is missing", i, tc.n)
					}
				}
			}
		})
	}
}

func TestAClockThatWasAhead(t *testing.T) {
	now := nostr.Now()
	f, x, _ := extraFixture(t)
	wrap := extraWrap(t, f.a, now-20*day)
	relay := newExtraFake(t, 500, wrap)
	x.wellKnown = []string{relay.url}
	ahead := time.Now().Add(10 * 24 * time.Hour)
	setPlace(x, relay.url, f.a, extraRelayRead{Through: ahead.Unix(), At: ahead.Unix()})
	x.state.skip(relay.url, ahead.Add(extraSkipSignIn))
	x.check(f.ctx)
	if mark := placeOf(x, relay.url, f.a); !stores(t, chatDB, wrap) || mark.Through > time.Now().Unix() {
		t.Errorf("arrived %v, its place is %+v", stores(t, chatDB, wrap), mark)
	}
}

func TestNeverConnectHoldsForEveryAccount(t *testing.T) {
	relay, asked := newExtraFake(t, 500), 0
	f, x, bSK := extraFixture(t, relay.url)
	block := relayListOf(t, f.aSK, nostr.KindBlockedRelayList, nostr.Tag{"relay", relay.url})
	// B wants it, and A's list is not on this device yet.
	save(t, outboxDB, relayListOf(t, bSK, nostr.KindDMRelayList, nostr.Tag{"relay", relay.url}))
	x.never.ask = func(context.Context, nostr.Filter) ([]*nostr.Event, bool, bool) { asked++; return nil, false, false }
	x.check(f.ctx)
	if n := relay.conns; n != 0 {
		t.Fatalf("not knowing whether it is on the Never Connect list, it was dialled %d times", n)
	}
	x.never.ask = func(_ context.Context, q nostr.Filter) ([]*nostr.Event, bool, bool) {
		asked++
		if !slices.Equal(q.Kinds, []int{nostr.KindBlockedRelayList}) {
			t.Errorf("asked for %v", q)
		}
		return []*nostr.Event{block}, true, true
	}
	x.check(f.ctx)
	save(t, outboxDB, block)
	x.check(f.ctx)
	if n := relay.conns; n != 0 {
		t.Fatalf("a relay account A blocked was dialled %d times", n)
	}
	if asked != 2 {
		t.Errorf("looked for the lists %d times, want 2: B has none, A's is stored", asked)
	}
}

func TestPickExtraRelays(t *testing.T) {
	f, x, _ := extraFixture(t, "wss://known1.example", "wss://known2.example", "wss://known3.example")
	x.allowed = extraRelayAllowed
	x.reading = func() []string { return []string{"wss://read.example/"} }
	config.RelayURL = "wss://me.example"
	config.DesktopVaultURLs = []string{"wss://vault.example/x"}
	tags := func(kind int, name string, urls ...string) *nostr.Event {
		ev := &nostr.Event{Kind: kind}
		for _, u := range urls {
			ev.Tags = append(ev.Tags, nostr.Tag{name, u})
		}
		return ev
	}
	list := tags(nostr.KindRelayListMetadata, "r", "wss://b.example", "wss://read.example", "wss://me.example/inbox", "wss://vault.example")
	list.Tags = append(nostr.Tags{{"r", "wss://w.example", "write"}}, list.Tags...)
	got := x.pick([]string{f.a}, map[string]map[int]*nostr.Event{f.a: {
		nostr.KindDMRelayList:       tags(nostr.KindDMRelayList, "relay", "wss://a.example", "ws://10.0.0.2", "wss://never.example"),
		nostr.KindRelayListMetadata: list,
		nostr.KindBlockedRelayList:  tags(nostr.KindBlockedRelayList, "relay", "wss://never.example/", "wss://known2.example"),
	}})
	want := []string{"wss://a.example", "wss://b.example", "wss://known1.example", "wss://known3.example", "wss://w.example"}
	if keys := slices.Sorted(mapKeys(got)); !slices.Equal(keys, want) {
		t.Errorf("picked %v, want %v", keys, want)
	}

	// Six for an account, its own first; twelve in all, taking turns.
	accounts, lists := []string{}, map[string]map[int]*nostr.Event{}
	for i := range 3 {
		account, own := hexid(byte('1'+i)), []string{}
		for j := range 9 {
			own = append(own, fmt.Sprintf("wss://r%d-%d.example", i, j))
		}
		accounts = append(accounts, account)
		lists[account] = map[int]*nostr.Event{nostr.KindDMRelayList: tags(nostr.KindDMRelayList, "relay", own...)}
	}
	one := x.pick(accounts[:1], lists)
	if len(one) != extraRelaysPerAccount || one["wss://known1.example"] != nil {
		t.Errorf("one account got %v, want 6 of its own", one)
	}
	all, each := x.pick(accounts, lists), map[string]int{}
	for _, for_ := range all {
		each[for_[0]]++
	}
	if len(all) != extraRelaysInAll || each[accounts[0]] != 4 || each[accounts[2]] != 4 {
		t.Errorf("three accounts got %d relays, %v each, want 12 and 4", len(all), each)
	}
}

func TestExtraRelayAllowed(t *testing.T) {
	for url, want := range map[string]bool{
		"wss://relay.example": true, "wss://relay.example:444/x": true, "wss://8.8.8.8": true,
		"ws://relay.example": false, "wss://localhost": false, "wss://localhost.": false, "wss://127.0.0.1:8080": false,
		"wss://10.1.2.3": false, "wss://192.168.1.4": false, "wss://100.64.1.1": false, "wss://169.254.0.1": false,
		"wss://[::1]": false, "wss://[fd00::1]": false, "wss://[::ffff:10.0.0.1]": false, "wss://x@127.0.0.1": false,
		"wss://box.local": false, "wss://abc.onion": false, "wss://npub1x.fips": false, "wss://npub1x.fips:443": false, "": false,
	} {
		if got := extraRelayAllowed(nostr.NormalizeURL(url)); got != want {
			t.Errorf("%q allowed: %v, want %v", url, got, want)
		}
	}
	skipWithoutSockets(t)
	if err := extraRelayResolves(context.Background(), "wss://localhost"); err == nil {
		t.Error("a name that leads to this device was let through")
	}
}

// At the start and on each return to the screen, and never while off it.
func TestExtraRelaysRunOnlyOnScreen(t *testing.T) {
	relay := newExtraFake(t, 500)
	f, x, _ := extraFixture(t, relay.url)
	prev := appForeground
	appForeground = newForegroundGate(false)
	t.Cleanup(func() { appForeground = prev })
	ctx, stop := context.WithCancel(f.ctx)
	done := make(chan struct{})
	go func() { defer close(done); x.loop(ctx) }()

	time.Sleep(200 * time.Millisecond)
	if n := len(relay.asked()); n != 0 {
		t.Fatalf("asked %d times before the app was on screen", n)
	}
	appForeground.set(true)
	for range 100 {
		if placeOf(x, relay.url, f.a).At > 0 && placeOf(x, relay.url, f.b).At > 0 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if n := len(relay.asked()); n != 4 {
		t.Fatalf("asked %d times on opening, want once per account and kind", n)
	}
	time.Sleep(200 * time.Millisecond)
	stop()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("the loop outlived its relay cycle")
	}
}

func TestAMessageThatCanNeverBeStoredHoldsNothingUp(t *testing.T) {
	now := nostr.Now()
	long := strings.Repeat("x", 1<<16)
	for name, bad := range map[string]nostr.Event{
		"too long":      {Content: long},
		"a long tag":    {Tags: nostr.Tags{{"t", long}}},
		"a full tag":    {Tags: nostr.Tags{make(nostr.Tag, 256)}},
		"dated ahead":   {CreatedAt: now + 3600},
		"far too ahead": {CreatedAt: 1 << 33},
	} {
		for _, kind := range dmKinds {
			t.Run(fmt.Sprint(name, " ", kind), func(t *testing.T) {
				f, x, _ := extraFixture(t)
				delete(config.WhitelistedPubKeys, f.b)
				x.wdbInbox.Store = &gatedDB{inner: inboxDB}
				x.wdbChat.Store = &gatedDB{inner: chatDB}
				bad := bad
				bad.Kind, bad.CreatedAt = kind, max(bad.CreatedAt, now)
				bad.Tags = append(nostr.Tags{{"p", f.a}}, bad.Tags...)
				if err := bad.Sign(f.aSK); err != nil {
					t.Fatal(err)
				}
				older := extraWrap(t, f.a, now-90*3600)
				relay := newExtraFake(t, 1, &bad, older) // one to a page
				x.wellKnown = []string{relay.url}
				x.check(f.ctx)
				if !stores(t, chatDB, older) || placeOf(x, relay.url, f.a).At == 0 {
					t.Errorf("the older message arrived: %v, its place: %+v", stores(t, chatDB, older), placeOf(x, relay.url, f.a))
				}
			})
		}
	}
}

func TestOneFailedStoreKeepsThePlaceButNotTheRest(t *testing.T) {
	now := nostr.Now()
	f, x, _ := extraFixture(t)
	bad, good := extraWrap(t, f.a, now-90*3600), extraWrap(t, f.a, now-91*3600)
	relay := newExtraFake(t, 500, bad, good)
	x.wellKnown = []string{relay.url}
	x.wdbChat = eventstore.RelayWrapper{Store: refusesOne{chatDB, bad.ID}}
	x.check(f.ctx)
	if !stores(t, chatDB, good) || placeOf(x, relay.url, f.a) != (extraRelayRead{}) {
		t.Errorf("the one behind it arrived: %v, the place: %+v", stores(t, chatDB, good), placeOf(x, relay.url, f.a))
	}
}

type refusesOne struct {
	DBBackend
	id string
}

func (s refusesOne) SaveEvent(ctx context.Context, ev *nostr.Event) error {
	if ev.ID == s.id {
		return errors.New("i/o error")
	}
	return s.DBBackend.SaveEvent(ctx, ev)
}

func TestExtraOldestFirst(t *testing.T) {
	run := func(kind, n int, from, step nostr.Timestamp) (page []*nostr.Event) {
		for i := range n {
			page = append(page, &nostr.Event{Kind: kind, CreatedAt: from + nostr.Timestamp(i)*step})
		}
		return page
	}
	for name, tc := range map[string]struct {
		page []*nostr.Event
		want bool
	}{
		"nothing":               {nil, false},
		"two that swapped":      {run(1059, 2, 100, 1), false},
		"newest first":          {run(1059, 50, 1000, -1), false},
		"oldest first":          {run(1059, 50, 1000, 1), true},
		"an old one came first": {slices.Concat(run(1059, 1, 5, 1), run(1059, 50, 1000, -1)), false},
		"a new one came last":   {slices.Concat(run(1059, 50, 1000, -1), run(1059, 1, 2000, 1)), false},
	} {
		if got := extraOldestFirst(tc.page); got != tc.want {
			t.Errorf("%s: %v, want %v", name, got, tc.want)
		}
	}
}

// One seed relay that didn't answer may be the one with the list.
func TestNoNeverConnectListIsRememberedOnlyWhenAllAnswered(t *testing.T) {
	f, x, _ := extraFixture(t)
	for _, all := range []bool{false, true} {
		x.never.ask = func(context.Context, nostr.Filter) ([]*nostr.Event, bool, bool) { return nil, true, all }
		if _, ok := x.accountLists(f.ctx, []string{f.a}); !ok || x.never.hasNoList(f.a) != all {
			t.Errorf("all answered %v: usable %v, remembered %v", all, ok, x.never.hasNoList(f.a))
		}
	}
}
