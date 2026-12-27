package main

import (
	"context"
	"encoding/json"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

func TestWellKnownRelaysAreOffUnlessTheFileSaysOn(t *testing.T) {
	s := testSwitch(t, false)
	is := func(want bool, when string) {
		t.Helper()
		if on, known := s.load(); on != want || s.gate.isOn() != want || !known {
			t.Errorf("%s: on %v, want %v", when, on, want)
		}
	}
	is(false, "no file, as after an update")
	for _, raw := range []string{"", "{", "{}", `{"on":"yes"}`, `{"on":1}`, "null", `{"on":false}`} {
		if err := os.WriteFile(s.path(), []byte(raw), 0o600); err != nil {
			t.Fatal(err)
		}
		is(false, "a file with "+raw)
	}
	if err := s.set(true); err != nil {
		t.Fatal(err)
	}
	s = &extraSwitch{path: s.path, gate: newForegroundGate(false)}
	is(true, "switched on, after a restart")
	if err := s.set(false); err != nil {
		t.Fatal(err)
	}
	is(false, "switched off")

	// Not known yet, or not to be saved: it says so, and is off.
	nowhere := &extraSwitch{path: func() string { return "" }, gate: newForegroundGate(false)}
	if on, known := nowhere.load(); on || known || nowhere.set(true) == nil {
		t.Error("a setting without a place to be was taken")
	}
	path := s.path() + "/x" // below a file
	if err := os.WriteFile(s.path(), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	s.path = func() string { return path }
	if s.set(true) == nil || s.gate.isOn() {
		t.Error("on, but not saved")
	}
}

// One setting for the device: the file sits in the folder every account shares.
func TestWellKnownRelaySettingForTheApps(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("DATABASE_PATH", dir+"/data/")
	if got := extraSwitchPath(); got != dir+"/"+extraSwitchFile {
		t.Errorf("the setting is at %s", got)
	}
	s := testSwitch(t, true)
	var got struct {
		On, Ready bool
		Relays    []string
	}
	if err := json.Unmarshal([]byte(s.json()), &got); err != nil || !got.On || !got.Ready || !slices.Equal(got.Relays, extraRelaysWellKnown) {
		t.Errorf("the apps get %s", s.json())
	}
	if !slices.Contains(got.Relays, "wss://nos.lol") || strings.Contains(s.json(), "damus") {
		t.Errorf("the list is %v", got.Relays)
	}
}

func TestWellKnownRelaysSwitchedOffAreNotContacted(t *testing.T) {
	now := nostr.Now()
	known := newExtraFake(t, 500)
	f, x, _ := extraFixture(t, known.url)
	x.known = testSwitch(t, false)
	wrap, other := extraWrap(t, f.a, now), extraWrap(t, f.b, now)
	own := newExtraFake(t, 500, wrap)
	known.add(other)
	save(t, outboxDB, relayListOf(t, f.aSK, nostr.KindDMRelayList, nostr.Tag{"relay", own.url}))
	var lookups []string
	x.resolves = func(_ context.Context, url string) error { lookups = append(lookups, url); return nil }

	x.check(f.ctx)
	if !stores(t, chatDB, wrap) {
		t.Error("the message on the account's own relay did not arrive")
	}
	if known.conns != 0 || !slices.Equal(lookups, []string{own.url}) {
		t.Errorf("switched off, a well-known relay was dialled %d times; looked up: %v", known.conns, lookups)
	}

	// On works at the next check, within the hour's rest too.
	if err := x.known.set(true); err != nil {
		t.Fatal(err)
	}
	asked := len(own.asked())
	x.check(f.ctx)
	if !stores(t, chatDB, other) || len(own.asked()) != asked {
		t.Errorf("switched on: arrived %v, the own relay asked %d more times", stores(t, chatDB, other), len(own.asked())-asked)
	}

	// Someone who lists a well-known relay has it asked for them alone.
	if err := x.known.set(false); err != nil {
		t.Fatal(err)
	}
	both := newExtraFake(t, 500)
	x.wellKnown = []string{both.url}
	list := relayListOf(t, f.aSK, nostr.KindRelayListMetadata, nostr.Tag{"r", both.url})
	save(t, outboxDB, list)
	x.rest = time.Time{}
	x.check(f.ctx)
	if asks := both.asked(); len(asks) != len(dmKinds) || asks[0].Tags["p"][0] != f.a || asks[1].Tags["p"][0] != f.a {
		t.Errorf("asked %v, want only for the account that lists it", asks)
	}
}

func TestSwitchingOffStopsTheAsksUnderWay(t *testing.T) {
	now := nostr.Now()
	known, shared, own := newExtraFake(t, 500), newExtraFake(t, 500), newExtraFake(t, 500)
	f, x, _ := extraFixture(t, known.url, shared.url)
	x.quiet = 5 * time.Second
	wrap, onShared := extraWrap(t, f.a, now), extraWrap(t, f.a, now-5)
	own.add(wrap)
	shared.add(onShared)
	save(t, outboxDB, relayListOf(t, f.aSK, nostr.KindDMRelayList, nostr.Tag{"relay", own.url}, nostr.Tag{"relay", shared.url}))
	off := make(chan struct{})
	hold := make(chan struct{})
	t.Cleanup(func() { close(hold) })
	known.page = func(int) string {
		if err := x.known.set(false); err != nil {
			t.Error(err)
		}
		close(off)
		<-hold
		return ""
	}
	slow := func(int) string { <-off; time.Sleep(200 * time.Millisecond); return "" }
	own.page, shared.page = slow, slow

	started := time.Now()
	x.check(f.ctx)
	if took := time.Since(started); took > 3*time.Second {
		t.Errorf("the check went on for %v", took)
	}
	if !stores(t, chatDB, wrap) || !stores(t, chatDB, onShared) || placeOf(x, own.url, f.a).At == 0 {
		t.Error("the person's own relays were cut off too")
	}
	if n := len(known.asked()); n != 1 {
		t.Errorf("the well-known relay was asked %d times, want the one that was cut", n)
	}
	for _, ask := range shared.asked() {
		if ask.Tags["p"][0] != f.a {
			t.Error("a relay A lists was asked for B after switching off")
		}
	}
	if x.state.skipped(known.url, time.Now()) || placeOf(x, known.url, f.a).At != 0 {
		t.Error("being switched off was held against the relay, or taken for its answer")
	}

	// Back on, it is asked again.
	known.mu.Lock()
	known.page = nil
	known.mu.Unlock()
	if err := x.known.set(true); err != nil {
		t.Fatal(err)
	}
	x.check(f.ctx)
	if placeOf(x, known.url, f.a).At == 0 || placeOf(x, shared.url, f.b).At == 0 {
		t.Error("switched on again, the well-known relays were not read")
	}
}

// The Mac never reports coming back on screen, so the switch itself starts a check.
func TestSwitchingOnChecksWithoutARestart(t *testing.T) {
	known := newExtraFake(t, 500)
	f, x, _ := extraFixture(t, known.url)
	x.known = testSwitch(t, false)
	wrap := extraWrap(t, f.a, nostr.Now())
	known.add(wrap)
	ctx, stop := context.WithCancel(f.ctx)
	done := make(chan struct{})
	go func() { defer close(done); x.loop(ctx) }()
	time.Sleep(300 * time.Millisecond)
	if n := len(known.asked()); n != 0 {
		t.Fatalf("asked %d times while off", n)
	}
	for _, on := range []bool{true, false, true} {
		if err := x.known.set(on); err != nil {
			t.Fatal(err)
		}
	}
	for range 150 {
		if placeOf(x, known.url, f.a).At > 0 && placeOf(x, known.url, f.b).At > 0 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	time.Sleep(200 * time.Millisecond)
	stop()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("the loop outlived its relay cycle")
	}
	if !stores(t, chatDB, wrap) {
		t.Error("switched on, the message did not come")
	}
}
