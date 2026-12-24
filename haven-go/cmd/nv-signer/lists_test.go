package main

import (
	"fmt"
	"os"
	"strings"
	"testing"
	"time"
)

func people(from, to int) (tags [][]string) {
	for i := from; i < to; i++ {
		tags = append(tags, []string{"p", fmt.Sprintf("%064x", i+1)})
	}
	return tags
}

// first saves a list that has no copy here yet, with the yes it needs.
func (b *bench) first(kind int, content string, tags ...[]string) {
	b.Helper()
	r := b.sign(kind, content, tags...)
	b.want("first save", r, "ask:list_first")
	b.yes(r)
}

func TestNoCopyYetAsksOnceWithTheCount(t *testing.T) {
	b := newBench(t)
	r := b.sign(3, "", people(0, 25)...)
	b.want("no copy", r, "ask:list_first")
	if w := r.Ask.Why[0]; w.Now != 25 || w.Kind != 3 {
		t.Errorf("the question says %+v", w)
	}
	b.want("no", b.answer(r, false), "no:declined")
	b.want("after a no, still no copy", b.sign(3, "", people(0, 25)...), "ask:list_first")
	b.first(3, "", people(0, 25)...)
	b.want("now there is one", b.sign(3, "", people(0, 26)...), "signed")
	b.restart()
	b.want("after a restart", b.sign(3, "", people(0, 27)...), "signed")
	b.want("each list has its own", b.sign(10000, "", people(0, 1)...), "ask:list_first")
}

func TestListShrinkLimit(t *testing.T) {
	for _, c := range []struct {
		was, now int
		want     string
	}{
		{10, 5, "signed"}, {10, 4, "ask:list_shrank"},
		{11, 6, "signed"}, {11, 5, "ask:list_shrank"},
		{200, 100, "signed"}, {200, 99, "ask:list_shrank"},
		{9, 1, "signed"}, {9, 0, "ask:list_emptied"}, // under 10, only an empty one asks
		{1, 0, "ask:list_emptied"}, {200, 0, "ask:list_emptied"},
	} {
		b := newBench(t)
		b.first(3, "", people(0, c.was)...)
		r := b.sign(3, "", people(0, c.now)...)
		b.want(fmt.Sprintf("%d to %d", c.was, c.now), r, c.want)
		if r.Ask != nil && r.Ask.Why[0].Was != c.was {
			t.Errorf("%d to %d: the question says %+v", c.was, c.now, r.Ask.Why[0])
		}
	}
}

// The entries count, not how many there are.
func TestListSwappedForOthersAsks(t *testing.T) {
	b := newBench(t)
	b.first(3, "", people(0, 20)...)
	b.want("same length, other people", b.sign(3, "", people(100, 120)...), "ask:list_shrank")
	b.want("the same ones named twice", b.sign(3, "", append(people(0, 5), people(0, 5)...)...), "ask:list_shrank")
	b.want("only a title left", b.sign(3, "", []string{"title", "x"}, []string{"d", "y"}), "ask:list_emptied")
}

func TestListDrainedInSmallSteps(t *testing.T) {
	b := newBench(t)
	b.first(3, "", people(0, 100)...)
	n := 100
	for ; n > 50; n -= 5 {
		b.want(fmt.Sprint("down to ", n-5), b.sign(3, "", people(0, n-5)...), "signed")
		b.at = b.at.Add(time.Hour)
		if n%20 == 0 {
			b.restart() // closing the app doesn't start the count again
		}
	}
	r := b.sign(3, "", people(0, 49)...)
	b.want("under half in small steps", r, "ask:list_shrank")
	if w := r.Ask.Why[0]; w.Was != 100 || w.Now != 49 {
		t.Errorf("the question says %+v", w)
	}
	b.yes(r)
	b.want("a yes makes it the copy", b.sign(3, "", people(0, 44)...), "signed")

	// The same with new entries put in for the old ones.
	b = newBench(t)
	b.first(3, "", people(0, 20)...)
	for i := 1; i <= 10; i++ {
		b.want(fmt.Sprint("swapped ", i), b.sign(3, "", people(i, 20+i)...), "signed")
	}
	b.want("more than half swapped", b.sign(3, "", people(16, 36)...), "ask:list_shrank")
}

// Tidying a list over a long time isn't a drain.
func TestOldRemovalsStopCounting(t *testing.T) {
	b := newBench(t)
	b.first(3, "", people(0, 20)...)
	b.want("ten out", b.sign(3, "", people(0, 10)...), "signed")
	b.at = b.at.Add(removedCounts - time.Second)
	b.want("just inside 30 days", b.sign(3, "", people(0, 9)...), "ask:list_shrank")
	b.at = b.at.Add(2 * time.Second)
	b.want("just past", b.sign(3, "", people(0, 9)...), "signed")
}

func TestPrivateEntriesCount(t *testing.T) {
	b := newBench(t)
	lock := func(scheme string, tags [][]string) string {
		var parts []string
		for _, t := range tags {
			parts = append(parts, `["`+t[0]+`","`+t[1]+`"]`)
		}
		r := b.do(map[string]any{"op": "encrypt", "pubkey": b.pubkey, "peer": b.pubkey, "scheme": scheme, "text": "[" + strings.Join(parts, ",") + "]"})
		if r.Text == nil {
			t.Fatal(r.Error)
		}
		return *r.Text
	}
	r := b.sign(10000, lock("nip44", people(0, 20)), people(20, 22)...)
	b.want("first", r, "ask:list_first")
	if r.Ask.Why[0].Now != 22 {
		t.Errorf("counted %d, want 22", r.Ask.Why[0].Now)
	}
	b.yes(r)
	b.want("moved to the public part", b.sign(10000, lock("nip44", people(0, 2)), people(2, 22)...), "signed")
	b.want("the older lock", b.sign(10000, lock("nip04", people(0, 22))), "signed")
	b.want("private part gone", b.sign(10000, "", people(20, 22)...), "ask:list_shrank")
	b.want("private part can't be read", b.sign(10000, "AAAA", people(20, 22)...), "ask:list_shrank")
	b.want("all of it gone", b.sign(10000, ""), "ask:list_emptied")

	// Who is on it isn't in the file.
	data, err := os.ReadFile(copiesPath(b.dir, b.pubkey))
	if err != nil || strings.Contains(string(data), people(0, 1)[0][1]) {
		t.Errorf("the copy names an entry (%v)", err)
	}
}

func TestDamagedCopyAsksAgain(t *testing.T) {
	b := newBench(t)
	b.first(3, "", people(0, 20)...)
	for _, bad := range []string{"", "{", "null", `{"lists":null}`, `{"lists":{"3":null}}`, `{"lists":{"3":{}}}`} {
		if err := os.WriteFile(copiesPath(b.dir, b.pubkey), []byte(bad), 0o600); err != nil {
			t.Fatal(err)
		}
		b.restart()
		b.want("damaged "+bad, b.sign(3, "", people(0, 1)...), "ask:list_first")
	}
}

func TestCopyThatCannotBeSaved(t *testing.T) {
	b := newBench(t)
	b.first(3, "", people(0, 20)...)
	b.s.account.copies.path = "/dev/null/nowhere"
	r := b.sign(3, "", people(0, 12)...)
	if r.Event == nil || !r.CopyNotSaved {
		t.Fatalf("got %s, copyNotSaved %v", outcome(r), r.CopyNotSaved)
	}
	b.want("still guarded", b.sign(3, "", people(0, 5)...), "ask:list_shrank")
}

func TestDeviceAddedToServerList(t *testing.T) {
	b := newBench(t)
	web := []string{"server", "https://media.example"}
	mine := []string{"server", "fipsmesh://" + npub(t, somePubkey(t)) + "/"}
	theirs := []string{"server", "fipsmesh://" + npub(t, somePubkey(t)) + "/"}
	b.want("a first list with a device", b.sign(10063, "", web, mine), "ask:list_first,device_added")
	b.first(10063, "", web)
	b.want("another web server", b.sign(10063, "", web, []string{"server", "https://two.example"}), "signed")
	r := b.sign(10063, "", web, mine)
	b.want("a device", r, "ask:device_added")
	if r.Ask.Why[0].Detail != shown(mine[1]) {
		t.Errorf("the question shows %q", r.Ask.Why[0].Detail)
	}
	b.yes(r)
	b.want("a known device", b.sign(10063, "", web, mine), "signed")
	b.want("a second one", b.sign(10063, "", web, mine, theirs), "ask:device_added")
	b.want("taken out", b.sign(10063, "", web), "signed")
	b.want("put back", b.sign(10063, "", web, mine), "ask:device_added")
	for _, v := range []string{"FIPSMESH://x/", " fipsmesh://x/", "ｆｉｐｓｍｅｓｈ://x/", "http://npub1x.fips", "http://x.FIPS./", "http://[fd00::1]/"} {
		b.want(v, b.sign(10063, "", web, []string{"server", v}), "ask:device_added")
	}
}

func TestLightningAddress(t *testing.T) {
	b := newBench(t)
	r := b.sign(0, `{"name":"A","about":"x","lud16":"me@pay.example"}`)
	b.want("the first profile shows its address", r, "ask:list_first,lightning_changed")
	b.yes(r)
	b.want("same address", b.sign(0, `{"name":"B","about":"y","lud16":"me@pay.example"}`), "signed")
	for what, c := range map[string]string{
		"changed":         `{"name":"B","about":"y","lud16":"you@pay.example"}`,
		"taken out":       `{"name":"B","about":"y"}`,
		"lud06 added":     `{"name":"B","about":"y","lud16":"me@pay.example","lud06":"lnurl1x"}`,
		"not even a text": `{"name":"B","about":"y","lud16":["you@pay.example"]}`,
	} {
		b.want(what, b.sign(0, c), "ask:lightning_changed")
	}
	b.want("named twice", b.sign(0, `{"name":"B","lud16":"you@pay.example","lud16":"me@pay.example"}`), "ask:profile_unclear")
	b.want("emptied", b.sign(0, `{}`), "ask:list_emptied,lightning_changed")
	b.want("not a profile", b.sign(0, `hello`), "ask:profile_unclear,list_emptied,lightning_changed")
	r = b.sign(0, `{"name":"B","lud16":"you@pay.example"}`)
	if d := r.Ask.Why[0].Detail; d != "lud16 you@pay.example" {
		t.Errorf("the question shows %q", d)
	}
	b.yes(r)
	b.want("the new one, again", b.sign(0, `{"name":"C","lud16":"you@pay.example"}`), "signed")
}

func TestDeletions(t *testing.T) {
	var notes [][]string
	fresh := func() *bench {
		b := newBench(t)
		notes, b.deleted = nil, nil
		for i := range 31 {
			ev := b.phoneEvent(1, fmt.Sprint(i))
			notes, b.deleted = append(notes, []string{"e", ev.ID}), append(b.deleted, ev)
		}
		return b
	}
	id := func(i int) []string { return notes[i] }
	b := fresh()
	for _, c := range []struct {
		tag  []string
		want string
	}{
		{[]string{"k", "1"}, "signed"}, {[]string{"k", "7"}, "signed"}, {[]string{"a", "30023:" + b.pubkey + ":x"}, "signed"},
		{[]string{"k", "0"}, "ask:delete_list"}, {[]string{"k", "3"}, "ask:delete_list"}, {[]string{"k", "10063"}, "ask:delete_list"},
		{[]string{"a", "3:" + b.pubkey + ":"}, "ask:delete_list"}, {[]string{"a", "30000:" + b.pubkey + ":x"}, "ask:delete_list"},
		{[]string{"a", "30078:" + b.pubkey + ":x"}, "ask:delete_list"},
		{[]string{"k", "03"}, "ask:delete_unclear"}, {[]string{"k", " 3"}, "ask:delete_unclear"}, {[]string{"a", ""}, "ask:delete_unclear"},
	} {
		b.want(strings.Join(c.tag, " "), b.sign(5, "", id(1), c.tag), c.want)
	}

	b = fresh()
	r := b.sign(3, "", people(0, 3)...)
	list := b.answer(r, true).Event.ID
	b.restart()
	b.want("a list by its id only", b.sign(5, "", []string{"e", list}), "ask:delete_list")
	b.want("in capitals", b.sign(5, "", []string{"e", strings.ToUpper(list)}), "ask:delete_list")
	for i := range maxDeletions {
		b.want(fmt.Sprint("deletion ", i+1), b.sign(5, "", id(i)), "signed")
	}
	r = b.sign(5, "", id(20))
	b.want("one too many", r, "ask:many_deletions")
	if r.Ask.Why[0].Now != maxDeletions+1 {
		t.Errorf("the question says %+v", r.Ask.Why[0])
	}
	b.want("in a group too", b.sign(9005, "", id(20)), "ask:many_deletions")
	b.at = b.at.Add(deletionWindow)
	b.want("ten minutes later", b.sign(5, "", id(20)), "signed")

	b = fresh()
	many := [][]string{}
	for i := range maxDeletions + 1 {
		many = append(many, id(i))
	}
	b.want("ten at once", b.sign(5, "", many[:maxDeletions]...), "signed")
	b.at = b.at.Add(deletionWindow)
	r = b.sign(5, "", many...)
	b.want("eleven at once", r, "ask:many_deletions")
	b.yes(r)
	b.want("after a yes", b.sign(5, "", id(30)), "signed")
}
