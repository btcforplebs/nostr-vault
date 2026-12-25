package main

import (
	"testing"
	"time"
)

// A key made here three days ago, then used on a phone: the real lists are there. The new person's steps (or any page)
// sign an old-dated list with no question. The next one, dated now, WOULD replace the real list: is it asked about?
func TestOldDatedListLeavesTheQuestion(t *testing.T) {
	for _, kind := range []int{3, 10000, 10002, 10003} {
		tags := func(n int) [][]string {
			if kind == 3 || kind == 10000 {
				return people(0, n)
			}
			if kind == 10003 {
				return [][]string{{"e", hash}}
			}
			return [][]string{{"r", "wss://relay.example"}}
		}
		b := newBench(t)
		b.newKey()
		at := b.at
		b.at = b.at.Add(3 * 24 * time.Hour)
		b.want("control: dated now", b.signAt(kind, b.at, "", tags(30)...), "ask:list_first")
		b.want("dated a day before the key", b.signAt(kind, at.Add(-24*time.Hour), "", tags(30)...), "signed")
		if got := outcome(b.signAt(kind, b.at, "", tags(31)...)); got != "ask:list_first" {
			t.Errorf("kind %d: the first list that can replace a real one: %s, want ask:list_first", kind, got)
		}
	}
}

// A year later, no steps involved: one old-dated event turns the question off for a list kept on the phone.
func TestOldDatedListAYearLater(t *testing.T) {
	b := newBench(t)
	b.newKey()
	b.at = b.at.Add(365 * 24 * time.Hour)
	b.restart()
	b.signAt(10000, time.Unix(1, 0), "", people(0, 1)...)
	if got := outcome(b.signAt(10000, b.at, "", people(0, 1)...)); got != "ask:list_first" {
		t.Errorf("mutes: %s", got)
	}
}

// Made while this computer's clock was a month ahead, then the clock is put right: a list dated now is "before the key
// was made", so it isn't asked about for a month, though it replaces a real list saved on a phone.
func TestMadeWhileTheClockWasAhead(t *testing.T) {
	b := newBench(t)
	b.at = b.at.Add(30 * 24 * time.Hour)
	b.newKey()
	b.at = b.at.Add(-27 * 24 * time.Hour)
	if got := outcome(b.sign(3, "", people(0, 30)...)); got != "ask:list_first" {
		t.Errorf("dated now: %s, want ask:list_first", got)
	}
}
