package main

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"

	"github.com/barrydeen/haven/pkg/wot"
)

// fakeMac is an in-process khatru relay standing in for the owner's Mac. One
// store serves both the base URL and /inbox, which is enough here: the two
// copies use disjoint filters (authors=owner vs #p=owner).
type fakeMac struct {
	url   string
	store eventstore.RelayWrapper
}

func newFakeMac(t *testing.T, negentropy bool, capLimit int, reject ...func(context.Context, nostr.Filter) (bool, string)) *fakeMac {
	t.Helper()
	store := newTestStore(t)
	rl := khatru.NewRelay()
	rl.Negentropy = negentropy
	rl.StoreEvent = append(rl.StoreEvent, store.Store.SaveEvent)
	rl.QueryEvents = append(rl.QueryEvents, store.Store.QueryEvents)
	if capLimit > 0 {
		// Mimic a relay that silently caps every REQ, the failure mode the
		// old single-request import hit.
		rl.OverwriteFilter = append(rl.OverwriteFilter, func(_ context.Context, f *nostr.Filter) {
			if f.Limit == 0 || f.Limit > capLimit {
				f.Limit = capLimit
			}
		})
	}
	rl.RejectFilter = append(rl.RejectFilter, reject...)
	srv := httptest.NewServer(rl)
	t.Cleanup(srv.Close)
	return &fakeMac{url: "ws" + strings.TrimPrefix(srv.URL, "http"), store: store}
}

// seed signs and stores n events on the fake Mac, spread evenly over
// [from, to), and returns their IDs.
func (m *fakeMac) seed(t *testing.T, sk string, n int, from, to time.Time, tags nostr.Tags) map[string]bool {
	t.Helper()
	ids := make(map[string]bool, n)
	span := to.Sub(from)
	for i := 0; i < n; i++ {
		ev := nostr.Event{
			Kind:      nostr.KindTextNote,
			CreatedAt: nostr.Timestamp(from.Add(span * time.Duration(i) / time.Duration(n)).Unix()),
			Tags:      tags,
			Content:   "note",
		}
		if err := ev.Sign(sk); err != nil {
			t.Fatal(err)
		}
		if err := m.store.Store.SaveEvent(context.Background(), &ev); err != nil {
			t.Fatal(err)
		}
		ids[ev.ID] = true
	}
	return ids
}

type macFixture struct {
	fill                 *macBackfiller
	outbox, inbox, chat  eventstore.RelayWrapper
	ownerIDs, mentionIDs map[string]bool
}

func setupMacFixture(t *testing.T, mac *fakeMac) *macFixture {
	t.Helper()
	ownerSK, authorSK := nostr.GeneratePrivateKey(), nostr.GeneratePrivateKey()
	owner, _ := nostr.GetPublicKey(ownerSK)

	prevCfg, prevFs, prevPool := config, fs, pool
	t.Cleanup(func() { config, fs, pool = prevCfg, prevFs, prevPool })
	setupSyncConfig(owner)
	config.DesktopVaultURLs = []string{mac.url}
	fs = afero.NewMemMapFs()
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	pool = nostr.NewSimplePool(ctx)
	wot.MarkReady(wot.NewCycle(), stubWot{allow: true})

	// Years of history, well past the 30-day catch-up window, plus a burst of
	// 700 in one quarter so a single slice/page exceeds a relay's cap.
	now := time.Now()
	start := now.AddDate(-4, 0, 0)
	burst := now.AddDate(0, -6, 0)
	f := &macFixture{
		ownerIDs:   mac.seed(t, ownerSK, 900, start, now, nil),
		mentionIDs: mac.seed(t, authorSK, 1200, start, now, nostr.Tags{{"p", owner}}),
	}
	for id := range mac.seed(t, authorSK, 700, burst, burst.Add(30*24*time.Hour), nostr.Tags{{"p", owner}}) {
		f.mentionIDs[id] = true
	}
	f.outbox, f.inbox, f.chat = newTestStore(t), newTestStore(t), newTestStore(t)
	tombs := newTestTombs(t)
	notifier := &batchNotifier{}
	rejects := &tempRejects{}
	f.fill = &macBackfiller{
		pTags:      []string{owner},
		inboxNeg:   &inboxNegStore{inbox: f.inbox, chat: f.chat, tombs: tombs, rejects: rejects, notifier: notifier},
		outboxNeg:  &outboxNegStore{outbox: f.outbox, tombs: tombs},
		wdbInbox:   f.inbox,
		wdbChat:    f.chat,
		wdbOutbox:  f.outbox,
		notifier:   notifier,
		rejects:    rejects,
		now:        time.Now,
		negEnabled: true,
	}
	return f
}

func assertHasAll(t *testing.T, label string, store eventstore.RelayWrapper, want map[string]bool) {
	t.Helper()
	ctx := eventstore.SetNegentropy(context.Background())
	got, err := store.QuerySync(ctx, nostr.Filter{})
	if err != nil {
		t.Fatal(err)
	}
	have := make(map[string]bool, len(got))
	for _, ev := range got {
		have[ev.ID] = true
	}
	missing := 0
	for id := range want {
		if !have[id] {
			missing++
		}
	}
	if missing > 0 {
		t.Fatalf("%s: %d of %d events missing locally", label, missing, len(want))
	}
}

func TestMacBackfillNegentropyCopiesEverything(t *testing.T) {
	skipWithoutSockets(t)
	mac := newFakeMac(t, true, 0)
	f := setupMacFixture(t, mac)

	f.fill.runIfNeeded(context.Background(), false)

	st := loadMacSyncStatus(mac.url)
	if st.State != "done" || st.Method != "negentropy" || st.Missing != 0 {
		t.Fatalf("status = %+v, want done/negentropy/0 missing", st)
	}
	if st.Posts != len(f.ownerIDs) || st.Mentions != len(f.mentionIDs) {
		t.Fatalf("copied %d posts / %d mentions, want %d / %d", st.Posts, st.Mentions, len(f.ownerIDs), len(f.mentionIDs))
	}
	assertHasAll(t, "posts", f.outbox, f.ownerIDs)
	assertHasAll(t, "mentions", f.inbox, f.mentionIDs)

	// A finished copy is not repeated for the same Mac...
	st.Posts = -7
	saveMacSyncStatus(st)
	f.fill.runIfNeeded(context.Background(), false)
	if loadMacSyncStatus(mac.url).Posts != -7 {
		t.Fatal("completed backfill re-ran without force")
	}
	// ...but a forced check re-runs and finds nothing new and nothing missing.
	f.fill.runIfNeeded(context.Background(), true)
	if st := loadMacSyncStatus(mac.url); st.State != "done" || st.Posts != 0 || st.Mentions != 0 || st.Missing != 0 {
		t.Fatalf("forced re-check status = %+v, want done with 0 copied / 0 missing", st)
	}
}

func TestMacBackfillCheckReportsMissing(t *testing.T) {
	skipWithoutSockets(t)
	mac := newFakeMac(t, true, 0)
	f := setupMacFixture(t, mac)
	// A store that accepts nothing: every event stays missing, and the check
	// pass has to say so instead of reporting success.
	f.fill.outboxNeg = &refusingStore{inner: f.fill.outboxNeg}

	f.fill.runIfNeeded(context.Background(), false)

	st := loadMacSyncStatus(mac.url)
	if st.State != "incomplete" || st.Missing != len(f.ownerIDs) {
		t.Fatalf("status = %+v, want incomplete with %d missing", st, len(f.ownerIDs))
	}
}

func TestMacBackfillSupersededReplaceableIsNotMissing(t *testing.T) {
	skipWithoutSockets(t)
	mac := newFakeMac(t, true, 0)
	f := setupMacFixture(t, mac)
	// The Mac kept two versions of someone's follow list (both tag the owner);
	// the phone keeps only the newer one, so the older can never be stored.
	sk := nostr.GeneratePrivateKey()
	for _, age := range []time.Duration{48 * time.Hour, time.Hour} {
		ev := nostr.Event{Kind: nostr.KindFollowList, CreatedAt: nostr.Timestamp(time.Now().Add(-age).Unix()), Tags: nostr.Tags{{"p", f.fill.pTags[0]}}}
		if err := ev.Sign(sk); err != nil {
			t.Fatal(err)
		}
		if err := mac.store.Store.SaveEvent(context.Background(), &ev); err != nil {
			t.Fatal(err)
		}
	}

	f.fill.runIfNeeded(context.Background(), false)

	if st := loadMacSyncStatus(mac.url); st.State != "done" || st.Missing != 0 {
		t.Fatalf("status = %+v, want done with 0 missing", st)
	}
}

func TestMacBackfillPagedFallbackPassesRelayCap(t *testing.T) {
	skipWithoutSockets(t)
	mac := newFakeMac(t, false, 100)
	f := setupMacFixture(t, mac)
	// NIP-77 stays enabled: the copy must find out on its own (NEG-OPEN
	// timeout on the first slice) and fall back.

	f.fill.runIfNeeded(context.Background(), false)

	st := loadMacSyncStatus(mac.url)
	if st.State != "done" || st.Method != "paged" || st.Missing != -1 {
		t.Fatalf("status = %+v, want done/paged/-1", st)
	}
	assertHasAll(t, "posts", f.outbox, f.ownerIDs)
	assertHasAll(t, "mentions", f.inbox, f.mentionIDs)
}

func TestDesktopVaultURLList(t *testing.T) {
	got := desktopVaultURLList(" wss://mac.example.com/ ", "wss://box.example.com/,  wss://mac.example.com\nws://192.168.4.20:3355 ,")
	want := []string{"wss://mac.example.com", "wss://box.example.com", "ws://192.168.4.20:3355"}
	if !slices.Equal(got, want) {
		t.Fatalf("got %q, want %q", got, want)
	}
	if got := desktopVaultURLList("", " , "); len(got) != 0 {
		t.Fatalf("blank values gave %q", got)
	}

	prev := config
	t.Cleanup(func() { config = prev })
	config.DesktopVaultURLs = desktopVaultURLList("wss://mac.example.com", "")
	vs := desktopVaults()
	if len(vs) != 1 || vs[0].base != "wss://mac.example.com" || vs[0].inbox != "wss://mac.example.com/inbox" {
		t.Fatalf("got %+v", vs)
	}
	config.DesktopVaultURLs = nil
	if vs := desktopVaults(); len(vs) != 0 {
		t.Fatalf("unset Vaults gave %+v", vs)
	}
}

// The status file name keeps the scheme, so ws:// and wss:// to one host have
// separate files, and stays short enough to write.
func TestMacSyncStatusFile(t *testing.T) {
	for base, want := range map[string]string{
		"wss://mac.example.com":       "mac_sync_status-wss_mac.example.com.json",
		"ws://192.168.4.20:3355":      "mac_sync_status-ws_192.168.4.20_3355.json",
		"wss://box.example.com/relay": "mac_sync_status-wss_box.example.com_relay.json",
	} {
		if got := macSyncStatusFile(base); got != want {
			t.Errorf("macSyncStatusFile(%q) = %q, want %q", base, got, want)
		}
	}
	if a, b := macSyncStatusFile("ws://h"), macSyncStatusFile("wss://h"); a == b {
		t.Fatalf("ws and wss share %q", a)
	}
	long := "wss://h.example.com/" + strings.Repeat("p", 300)
	got := macSyncStatusFile(long)
	if len(got) > 255 {
		t.Fatalf("name is %d bytes", len(got))
	}
	if got == macSyncStatusFile(long+"q") {
		t.Fatal("two long URLs share a file")
	}
	if got != macSyncStatusFile(long) {
		t.Fatal("long name is not stable")
	}
}

// Every Vault has its own status file; the first listed one is also the shared
// file today's apps read. A phone updated from the one-slot build still has
// only the shared file: it counts for the Vault it names and for no other.
func TestMacSyncStatusPerVault(t *testing.T) {
	prevCfg, prevFs := config, fs
	t.Cleanup(func() { config, fs = prevCfg, prevFs })
	fs = afero.NewMemMapFs()
	mac, box := "wss://mac.example.com", "wss://box.example.com"
	config.DesktopVaultURLs = []string{mac, box}

	saveMacSyncStatus(macSyncStatus{MacURL: mac, State: "done", Posts: 3})
	saveMacSyncStatus(macSyncStatus{MacURL: box, State: "incomplete", Posts: 1})
	if st := loadMacSyncStatus(mac); st.State != "done" || st.Posts != 3 {
		t.Fatalf("mac: %+v", st)
	}
	if st := loadMacSyncStatus(box); st.State != "incomplete" || st.Posts != 1 {
		t.Fatalf("box: %+v", st)
	}
	data, err := afero.ReadFile(fs, macSyncStatusPath)
	var shared macSyncStatus
	if err != nil || json.Unmarshal(data, &shared) != nil || shared.MacURL != mac || shared.State != "done" {
		t.Fatalf("shared file does not hold the first Vault: %s %v", data, err)
	}

	// Only the shared file, from the one-slot build.
	fs = afero.NewMemMapFs()
	data, _ = json.Marshal(macSyncStatus{MacURL: mac, State: "done"})
	if err := afero.WriteFile(fs, macSyncStatusPath, data, 0o644); err != nil {
		t.Fatal(err)
	}
	if st := loadMacSyncStatus(mac); st.State != "done" {
		t.Fatalf("shared file not used for the Vault it names: %+v", st)
	}
	if st := loadMacSyncStatus(box); st.MacURL != "" || st.State != "" {
		t.Fatalf("shared file used for another Vault: %+v", st)
	}
	// The fallback moved the status to the Mac's own file, so the Mac keeps
	// it once another Vault is listed first and takes over the shared file.
	config.DesktopVaultURLs = []string{box, mac}
	saveMacSyncStatus(macSyncStatus{MacURL: box, State: "running"})
	if st := loadMacSyncStatus(mac); st.MacURL != mac || st.State != "done" {
		t.Fatalf("mac status lost after another Vault took the shared file: %+v", st)
	}
}

// Two listed Vaults are both copied, each with its own status, and a second
// launch copies neither again.
func TestMacBackfillCopiesEveryVault(t *testing.T) {
	skipWithoutSockets(t)
	mac := newFakeMac(t, true, 0)
	f := setupMacFixture(t, mac)
	box := newFakeMac(t, true, 0)
	owner := f.fill.pTags[0]
	now := time.Now()
	boxIDs := box.seed(t, nostr.GeneratePrivateKey(), 40, now.AddDate(-2, 0, 0), now, nostr.Tags{{"p", owner}})
	config.DesktopVaultURLs = []string{mac.url, box.url}

	if !f.fill.runIfNeeded(context.Background(), false) {
		t.Fatal("no copy ran")
	}
	assertHasAll(t, "mac mentions", f.inbox, f.mentionIDs)
	assertHasAll(t, "box mentions", f.inbox, boxIDs)
	for _, v := range desktopVaults() {
		if st := loadMacSyncStatus(v.base); st.MacURL != v.base || st.State != "done" {
			t.Fatalf("%s: %+v", v.base, st)
		}
	}
	if st := loadMacSyncStatus(box.url); st.Mentions != len(boxIDs) {
		t.Fatalf("box status counts %d mentions, seeded %d", st.Mentions, len(boxIDs))
	}
	if f.fill.runIfNeeded(context.Background(), false) {
		t.Fatal("finished copies ran again")
	}
}

// refusingStore lists its inner store's events but never stores new ones.
type refusingStore struct{ inner nostr.RelayStore }

func (s *refusingStore) QuerySync(ctx context.Context, f nostr.Filter) ([]*nostr.Event, error) {
	return s.inner.QuerySync(ctx, f)
}
func (s *refusingStore) QueryEvents(ctx context.Context, f nostr.Filter) (chan *nostr.Event, error) {
	return s.inner.QueryEvents(ctx, f)
}
func (s *refusingStore) Publish(context.Context, nostr.Event) error {
	return context.DeadlineExceeded
}

func TestMacBackfillPagedWalkCutShortIsNotDone(t *testing.T) {
	skipWithoutSockets(t)
	// A Mac that answers the first page and then refuses every older one: the
	// walk must not be recorded as a finished copy.
	mac := newFakeMac(t, false, 100, func(_ context.Context, f nostr.Filter) (bool, string) {
		return f.Until != nil, "blocked: try later"
	})
	f := setupMacFixture(t, mac)
	f.fill.negEnabled = false

	f.fill.runIfNeeded(context.Background(), false)

	st := loadMacSyncStatus(mac.url)
	if st.State == "done" || st.Error == "" {
		t.Fatalf("status = %+v, want incomplete with an error", st)
	}
	if st.Posts != 100 {
		t.Fatalf("copied %d posts, want the first page (100)", st.Posts)
	}
}

func TestMacBackfillRejectsAreNotCountedAsCopied(t *testing.T) {
	skipWithoutSockets(t)
	mac := newFakeMac(t, true, 0)
	f := setupMacFixture(t, mac)
	// Nobody is in the WoT: every mention is rejected (a cached stub), none stored.
	wot.MarkReady(wot.NewCycle(), stubWot{members: map[string]bool{}})

	f.fill.runIfNeeded(context.Background(), false)
	st := loadMacSyncStatus(mac.url)
	if st.State != "done" || st.Missing != 0 || st.Mentions != 0 {
		t.Fatalf("status = %+v, want done, 0 missing, 0 mentions copied", st)
	}

	// The catch-up loop prunes the reject stubs; a later check re-downloads
	// those rejects and must still not report them as copied.
	f.fill.rejects.prune(nostr.Timestamp(time.Now().Add(time.Hour).Unix()))
	f.fill.runIfNeeded(context.Background(), true)
	if st := loadMacSyncStatus(mac.url); st.State != "done" || st.Mentions != 0 || st.Posts != 0 {
		t.Fatalf("re-check status = %+v, want done with nothing copied", st)
	}
}

func TestMacBackfillIncompleteRetriesDaily(t *testing.T) {
	skipWithoutSockets(t)
	mac := newFakeMac(t, true, 0)
	f := setupMacFixture(t, mac)
	base := desktopVaults()[0].base
	prev := macSyncStatus{MacURL: base, State: "incomplete", Missing: 1, FinishedAt: time.Now().Add(-time.Hour).Unix()}
	saveMacSyncStatus(prev)
	f.fill.runIfNeeded(context.Background(), false)
	if st := loadMacSyncStatus(base); st.StartedAt != 0 {
		t.Fatalf("clean incomplete copy from an hour ago re-ran: %+v", st)
	}
	prev.FinishedAt = time.Now().Add(-25 * time.Hour).Unix()
	saveMacSyncStatus(prev)
	f.fill.runIfNeeded(context.Background(), false)
	if st := loadMacSyncStatus(base); st.State != "done" {
		t.Fatalf("day-old incomplete copy did not re-run: %+v", st)
	}
}

// A check tapped while the startup copy runs is answered by that copy. A second
// run would overwrite its counts with a pass that finds nothing new.
func TestMacCheckDuringCopyIsAnsweredByIt(t *testing.T) {
	mac := newFakeMac(t, true, 0)
	f := setupMacFixture(t, mac)
	checks := make(chan struct{}, 1)
	checks <- struct{}{} // tapped while the copy was running
	f.fill.runAndSettle(context.Background(), false, checks)
	st := loadMacSyncStatus(mac.url)
	if st.State != "done" || st.Posts == 0 {
		t.Fatalf("startup copy: %+v", st)
	}
	select {
	case <-checks:
		t.Fatal("a check answered by the copy that just ran is still queued")
	default:
	}

	// No copy ran (already done, not forced): a pending check stays queued.
	checks <- struct{}{}
	f.fill.runAndSettle(context.Background(), false, checks)
	if len(checks) != 1 {
		t.Fatal("a check was dropped although no copy ran")
	}
}

// The failure line says why, without the Vault URLs (a loopback mesh base
// holds an ingress token). LogePhone 2026-12-18 logged only "failed: 0 posts,
// 0 mentions, missing 0 (negentropy)".
func TestMacCopyResultLineCarriesTheError(t *testing.T) {
	base := "http://127.0.0.1:41234/tok3n"
	inbox := base + "/inbox"
	st := macSyncStatus{State: "failed", Method: "negentropy",
		Error: "posts: dial " + base + ": connection refused; mentions: dial " + inbox + ": connection refused"}
	got := macCopyResultLine(st, base, inbox)
	want := "🖥️ Mac relay copy failed: 0 posts, 0 mentions, missing 0 (negentropy): " +
		"posts: dial <mac relay>: connection refused; mentions: dial <mac relay>: connection refused"
	if got != want {
		t.Fatalf("got  %q\nwant %q", got, want)
	}
	if strings.Contains(got, "tok3n") {
		t.Fatal("token in the log line")
	}
	done := macSyncStatus{State: "done", Posts: 3, Mentions: 1, Method: "negentropy"}
	if got := macCopyResultLine(done, base, inbox); got != "🖥️ Mac relay copy done: 3 posts, 1 mentions, missing 0 (negentropy)" {
		t.Fatalf("done line changed: %q", got)
	}
}
