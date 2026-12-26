package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"

	"github.com/barrydeen/haven/pkg/wot"
)

// newsFixture turns the file on for owner '0' with a second account 'b', and
// returns a reader of what is on disk.
func newsFixture(t *testing.T, now time.Time) (path string, read func() map[string]int64) {
	t.Helper()
	skipWithoutFS(t)
	owner := hexid('0')
	setupSyncConfig(owner)
	config.WhitelistedPubKeys[hexid('b')] = struct{}{}
	config.OwnerNpub, _ = nip19.EncodePublicKey(owner)
	wot.MarkReady(wot.NewCycle(), stubWot{allow: true})
	path = filepath.Join(t.TempDir(), "news.json")
	prev := boxNews
	boxNews = &boxNewsFile{now: func() time.Time { return now }}
	t.Cleanup(func() { boxNews = prev })
	boxNews.open(path)
	return path, func() map[string]int64 {
		b, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		var m map[string]int64
		if err := json.Unmarshal(b, &m); err != nil || len(m) != 4 || m["v"] != 1 {
			t.Fatalf("the file holds more or less than the three times: %s (%v)", b, err)
		}
		return m
	}
}

func newsEvent(kind int, author string, at time.Time, tags ...nostr.Tag) *nostr.Event {
	return &nostr.Event{ID: hexid('e'), PubKey: author, Kind: kind, Content: "secret words", CreatedAt: nostr.Timestamp(at.Unix()),
		Tags: append(nostr.Tags{{"p", hexid('0')}}, tags...)}
}

func TestNewsSaysWhenAndNothingElse(t *testing.T) {
	now := time.Now()
	path, read := newsFixture(t, now)
	me, ann := []string{hexid('0')}, hexid('1')
	old := now.Add(-3 * time.Hour)

	boxNews.note(newsEvent(1, ann, old), false, me)
	if m := read(); m["mentions"] != old.Unix() || m["replies"] != 0 || m["dms"] != 0 {
		t.Fatalf("a synced mention keeps its own time: %v", m)
	}
	boxNews.note(newsEvent(1, ann, now.Add(-5*time.Minute)), false, me)
	boxNews.note(newsEvent(1, ann, old, nostr.Tag{"e", hexid('a')}), false, me)
	if m := read(); m["mentions"] != now.Unix() || m["replies"] != old.Unix() {
		t.Fatalf("fresh counts as now, a reply as a reply: %v", m)
	}
	// Older news never moves a time back.
	boxNews.note(newsEvent(1, ann, old), false, me)
	if m := read(); m["mentions"] != now.Unix() {
		t.Fatalf("moved back: %v", m)
	}
	// A wrap's date is random: only one seen as it was sent is news now.
	boxNews.note(newsEvent(nostr.KindGiftWrap, ann, now.Add(-20*time.Hour)), false, me)
	if m := read(); m["dms"] != now.Add(-20*time.Hour).Unix() {
		t.Fatalf("synced wrap: %v", m)
	}
	boxNews.note(newsEvent(nostr.KindGiftWrap, ann, now.Add(-30*time.Hour)), true, me)
	if m := read(); m["dms"] != now.Unix() {
		t.Fatalf("live wrap: %v", m)
	}
	fi, err := os.Stat(path)
	if err != nil || fi.Mode().Perm() != 0o644 {
		t.Fatalf("mode %v %v: the tray couldn't read it", fi.Mode(), err)
	}
}

func TestNewsSkipsOwnOthersAndOtherKinds(t *testing.T) {
	now := time.Now()
	_, read := newsFixture(t, now)
	me := []string{hexid('0')}
	boxNews.note(newsEvent(1, hexid('0'), now), false, me)                   // the owner's own
	boxNews.note(newsEvent(1, hexid('b'), now), false, me)                   // their other account
	boxNews.note(newsEvent(1, hexid('1'), now), false, []string{hexid('b')}) // to another account only
	boxNews.note(newsEvent(nostr.KindReaction, hexid('1'), now), false, me)  // not one of the three
	boxNews.note(newsEvent(nostr.KindFollowList, hexid('1'), now), false, me)
	if m := read(); m["mentions"]+m["replies"]+m["dms"] != 0 {
		t.Fatalf("news from what should be quiet: %v", m)
	}
}

// Through the store an event really arrives by: one from a blocked or muted
// person (the box's block list holds both) and one already held say nothing.
func TestNewsFollowsTheInboxRules(t *testing.T) {
	now := time.Now()
	_, read := newsFixture(t, now)
	s := &inboxNegStore{inbox: newTestStore(t), chat: newTestStore(t), tombs: newTestTombs(t), rejects: &tempRejects{}, notifier: &batchNotifier{}}
	blocked := newsEvent(1, hexid('2'), now)
	prev := blacklistOverride.Swap(&map[string]struct{}{hexid('2'): {}}) // what the box pushes when the app blocks or mutes
	t.Cleanup(func() { blacklistOverride.Store(prev) })
	if err := s.Publish(context.Background(), *blocked); err != nil {
		t.Fatal(err)
	}
	if m := read(); m["mentions"] != 0 {
		t.Fatalf("a blocked person's note is news: %v", m)
	}
	ok := newsEvent(1, hexid('1'), now)
	ok.ID = hexid('d')
	if err := s.Publish(context.Background(), *ok); err != nil {
		t.Fatal(err)
	}
	if m := read(); m["mentions"] != now.Unix() {
		t.Fatalf("a mention isn't: %v", m)
	}
}

func TestNewsSurvivesARestartAndABadFile(t *testing.T) {
	now := time.Now()
	path, read := newsFixture(t, now)
	boxNews.note(newsEvent(1, hexid('1'), now), false, []string{hexid('0')})
	boxNews.open(path)
	if m := read(); m["mentions"] != now.Unix() {
		t.Fatalf("lost on restart: %v", m)
	}
	for _, bad := range []string{"not json", `{"mentions":99999999999,"replies":-5}`} {
		_ = os.WriteFile(path, []byte(bad), 0o644)
		boxNews.open(path)
		if m := read(); m["mentions"] > now.Unix() || m["replies"] != 0 {
			t.Fatalf("%s: %v", bad, m)
		}
	}
	// Unset: nothing is written.
	boxNews.open("")
	boxNews.note(newsEvent(1, hexid('1'), now), false, []string{hexid('0')})
}
