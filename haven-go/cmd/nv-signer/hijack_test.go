package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip04"
)

// What a page taken over for a minute could try: wipe lists by event id, save
// up logins for later, write to other sites, lose the wallet backup.

// phoneEvent is an event this account made on another device.
func (b *bench) phoneEvent(kind int, content string, tags ...nostr.Tag) nostr.Event {
	b.Helper()
	ev := nostr.Event{Kind: kind, CreatedAt: nostr.Timestamp(b.at.Unix() - 100), Tags: tags, Content: content}
	if ev.Tags == nil {
		ev.Tags = nostr.Tags{}
	}
	if err := ev.Sign(b.key); err != nil {
		b.Fatal(err)
	}
	return ev
}

// signDeletion sends a kind 5 with the events it deletes.
func (b *bench) signDeletion(deleted any, tags ...[]string) response {
	b.Helper()
	return b.do(map[string]any{"op": "sign", "pubkey": b.pubkey, "deleted": deleted,
		"event": map[string]any{"kind": 5, "created_at": b.at.Unix(), "content": "", "tags": tags}})
}

func (b *bench) signAt(kind int, at time.Time, content string, tags ...[]string) response {
	b.Helper()
	return b.do(map[string]any{"op": "sign", "pubkey": b.pubkey,
		"event": map[string]any{"kind": kind, "created_at": at.Unix(), "content": content, "tags": tags}})
}

func e(id string) []string { return []string{"e", id} }

func TestListsMadeElsewhereDeletedByID(t *testing.T) {
	b := newBench(t)
	var events []nostr.Event
	var tags [][]string
	for _, kind := range []int{0, 3, 10000, 10002, 10003, 10050, 10063} {
		ev := b.phoneEvent(kind, fmt.Sprint(kind))
		events, tags = append(events, ev), append(tags, e(ev.ID))
	}
	r := b.sign(5, "", tags...)
	b.want("by id only", r, "ask:"+strings.TrimSuffix(strings.Repeat("delete_unclear,", 7), ","))
	if r.Ask != nil && r.Ask.Why[0].Detail != events[0].ID {
		t.Errorf("the question shows %q", r.Ask.Why[0].Detail)
	}
	b.want("said to be notes", b.sign(5, "", e(events[1].ID), []string{"k", "1"}), "ask:delete_unclear")
	r = b.signDeletion(events, tags...)
	b.want("with the events", r, "ask:"+strings.TrimSuffix(strings.Repeat("delete_list,", 7), ","))
	if r.Ask != nil && len(r.Ask.Why) == 7 && r.Ask.Why[1].Kind != 3 {
		t.Errorf("the question says %+v", r.Ask.Why[1])
	}
	// Other lists an account can have, known here or not.
	for _, kind := range []int{10005, 10051, 19999, 30000, 30078} {
		ev := b.phoneEvent(kind, "")
		b.want("kind "+strconv.Itoa(kind), b.signDeletion([]nostr.Event{ev}, e(ev.ID)), "ask:delete_list")
	}
}

func TestDeletionChecksTheEvents(t *testing.T) {
	b := newBench(t)
	note := b.phoneEvent(1, "hello \"you\" \\ <b>&\u2028 é\n\t\x01", nostr.Tag{"t", "x"})
	like := b.phoneEvent(7, "+")
	follows := b.phoneEvent(3, "", nostr.Tag{"p", somePubkey(t)})
	b.want("a note", b.signDeletion([]nostr.Event{note}, e(note.ID)), "signed")
	b.want("in capitals", b.signDeletion([]nostr.Event{note}, e(strings.ToUpper(note.ID))), "signed")
	b.want("a note and a like", b.signDeletion([]nostr.Event{like, note}, e(note.ID), e(like.ID), []string{"k", "7"}), "signed")
	b.want("an article", func() response {
		ev := b.phoneEvent(30023, "# Hi", nostr.Tag{"d", "x"})
		return b.signDeletion([]nostr.Event{ev}, e(ev.ID), []string{"a", "30023:" + b.pubkey + ":x"})
	}(), "signed")
	b.want("only one of two sent", b.signDeletion([]nostr.Event{note}, e(note.ID), e(like.ID)), "ask:delete_unclear")
	b.want("a list among notes", b.signDeletion([]nostr.Event{note, follows}, e(note.ID), e(follows.ID)), "ask:delete_list")
	b.want("not an id", b.signDeletion([]nostr.Event{note}, e(note.ID), e("x")), "ask:delete_unclear")

	// A list passed off as a note.
	lie := follows
	lie.Kind = 1
	b.want("another kind", b.signDeletion([]nostr.Event{lie}, e(follows.ID)), "ask:delete_unclear")
	lie = note
	lie.ID = follows.ID
	b.want("a note with the list's id", b.signDeletion([]nostr.Event{lie}, e(follows.ID)), "ask:delete_unclear")
	b.want("the list, then the lie", b.signDeletion([]nostr.Event{follows, lie}, e(follows.ID)), "ask:delete_list")
	b.want("only a kind", b.signDeletion([]map[string]any{{"id": follows.ID, "kind": 1}}, e(follows.ID)), "ask:delete_unclear")
	b.want("nothing in it", b.signDeletion([]any{nil, map[string]any{}}, e(follows.ID)), "ask:delete_unclear")

	other := nostr.Event{Kind: 1, CreatedAt: 1, Tags: nostr.Tags{}, Content: "x"}
	other.Sign(nostr.GeneratePrivateKey())
	b.want("someone else's", b.signDeletion([]nostr.Event{other}, e(other.ID)), "ask:delete_unclear")

	// The page's notes carry more than the event. None of it is signed.
	var more map[string]any
	line, _ := json.Marshal(note)
	json.Unmarshal(line, &more)
	more["seenOn"] = []string{"wss://relay.example"}
	r := b.signDeletion([]any{more}, e(note.ID))
	b.want("with more fields", r, "signed")
	if r.Event != nil {
		b.checkSigned(r, 5, "", [][]string{e(note.ID)})
	}

	b = newBench(t)
	many := [][]string{}
	for i := range 500 {
		many = append(many, e(fmt.Sprintf("%064x", i)))
	}
	if r := b.sign(5, "", many...); r.Ask == nil || len(r.Ask.Why) != maxDeletions+1 || r.Ask.Why[maxDeletions].Now != 500 {
		t.Errorf("500 unknown ids: %s", outcome(r))
	}
}

func TestLoginDates(t *testing.T) {
	b := newBench(t)
	soon := []string{"expiration", strconv.FormatInt(b.at.Unix()+60, 10)}
	for what, sign := range map[string]func(time.Time) response{
		"relay": func(at time.Time) response { return b.signAt(22242, at, "", []string{"relay", "wss://relay.example"}) },
		"vault": func(at time.Time) response {
			return b.signAt(27235, at, "", []string{"u", "http://192.168.1.5:8080/api/box/logs"}, []string{"method", "GET"})
		},
		"site": func(at time.Time) response {
			return b.signAt(27235, at, "", []string{"u", "https://gang.example/voice"}, []string{"method", "GET"})
		},
		"media": func(at time.Time) response {
			return b.signAt(24242, at, "", []string{"t", "get"}, []string{"server", "media.example"}, soon)
		},
	} {
		for _, c := range []struct {
			at   time.Time
			want string
		}{
			{b.at.Add(dateSlack), "signed"}, {b.at.Add(-dateSlack), "signed"},
			{b.at.Add(dateSlack + time.Second), "no:wrong_date"}, {b.at.Add(-dateSlack - time.Second), "no:wrong_date"},
			{time.Unix(4102444800, 0), "no:wrong_date"}, {time.Unix(0, 0), "no:wrong_date"}, {time.Unix(math.MaxInt64, 0), "no:wrong_date"},
		} {
			b.want(fmt.Sprint(what, " login at ", c.at.Unix()-b.at.Unix(), " s"), sign(c.at), c.want)
		}
	}
	// One that asks is refused before it asks.
	b.want("vault admin", b.signAt(27235, b.at.Add(time.Hour), "", []string{"u", "http://127.0.0.1/api/box/move"}, []string{"method", "POST"}), "no:wrong_date")
}

func TestMediaLoginExpiry(t *testing.T) {
	b := newBench(t)
	at := func(d time.Duration) string { return strconv.FormatInt(b.at.Add(d).Unix(), 10) }
	for _, action := range []string{"upload", "get", "list"} {
		sign := func(more ...[]string) response {
			return b.sign(24242, "", append([][]string{{"t", action}, {"server", "media.example"}}, more...)...)
		}
		b.want("none", sign(), "no:wrong_date")
		b.want("an hour", sign([]string{"expiration", at(time.Hour)}), "signed")
		b.want("the most", sign([]string{"expiration", at(maxMediaLogin + dateSlack)}), "signed")
		b.want("a second more", sign([]string{"expiration", at(maxMediaLogin + dateSlack + time.Second)}), "no:wrong_date")
		b.want("two", sign([]string{"expiration", at(time.Hour)}, []string{"expiration", "4102444800"}), "no:wrong_date")
		for _, v := range []string{"4102444800", at(time.Hour) + "000", "", "never", "-1", "1e10", "0x1", "99999999999999999999", " " + at(0), "+" + at(0)} {
			b.want(fmt.Sprintf("%q", v), sign([]string{"expiration", v}), "no:wrong_date")
		}
		b.want("no value", sign([]string{"expiration"}), "no:wrong_date")
	}
	b.want("a delete", b.sign(24242, "", []string{"t", "delete"}, []string{"server", "media.example"}), "no:wrong_date")
}

func TestListsDatedAhead(t *testing.T) {
	b := newBench(t)
	far := time.Unix(4102444800, 0)
	b.first(3, "", people(0, 20)...)
	b.first(0, `{"name":"a"}`)
	b.want("the same follow list", b.signAt(3, far, "", people(0, 20)...), "no:wrong_date")
	b.want("half of it", b.signAt(3, far, "", people(0, 10)...), "no:wrong_date")
	b.want("the last date there is", b.signAt(3, time.Unix(math.MaxInt64, 0), "", people(0, 20)...), "no:wrong_date")
	b.want("the profile", b.signAt(0, far, `{"name":"b"}`), "no:wrong_date")
	for _, kind := range []int{10005, 10051, 10154, 30000, 30078} {
		b.want("kind "+strconv.Itoa(kind), b.signAt(kind, far, ""), "no:wrong_date")
	}
	b.want("ten minutes ahead", b.signAt(3, b.at.Add(dateSlack), "", people(0, 20)...), "signed")
	b.want("a second more", b.signAt(3, b.at.Add(dateSlack+time.Second), "", people(0, 20)...), "no:wrong_date")
	b.want("an old date", b.signAt(3, time.Unix(1, 0), "", people(0, 20)...), "signed")
	b.want("a note dated ahead", b.signAt(1, far, "later"), "signed")
}

func TestOtherSitesAskOnce(t *testing.T) {
	b := newBench(t)
	call := func(method, u string) response {
		return b.sign(27235, "", []string{"u", u}, []string{"method", method}, []string{"payload", hash})
	}
	r := call("POST", "https://Gang.example:443/admin?x=1")
	b.want("first POST", r, "ask:site_login")
	if r.Ask != nil && r.Ask.Why[0].Detail != "https://gang.example" {
		t.Errorf("the question shows %q", r.Ask.Why[0].Detail)
	}
	b.want("no", b.answer(r, false), "no:declined")
	b.want("after a no", call("POST", "https://gang.example/"), "ask:site_login")
	b.yes(call("POST", "https://gang.example/"))
	b.want("after a yes", call("POST", "https://gang.example/other"), "signed")
	b.want("written another way", call("post", "https://GANG.example.:443/"), "signed")
	b.restart()
	b.want("after a restart", call("POST", "https://gang.example/"), "signed")
	for _, u := range []string{"http://gang.example/", "https://gang.example:8443/", "https://x.gang.example/", "https://other.example/admin", "https://[2001:db8::1]/"} {
		b.want(u, call("POST", u), "ask:site_login")
	}
	for _, m := range []string{"PUT", "PATCH", "DELETE", "get\u200b", ""} {
		b.want("method "+m, call(m, "https://other.example/"), "ask:site_login")
	}
	b.want("reading", call("GET", "https://other.example/"), "signed")
	b.want("the vault still asks", call("POST", "https://gang.example/api/box/pair"), "ask:vault_admin")
	b.yes(call("POST", "https://home.example/api/box/pair"))
	b.want("a yes for the vault is not one for the site", call("POST", "https://home.example/"), "ask:site_login")
	// Saving a list keeps the sites, and the other way round.
	b.first(3, "", people(0, 3)...)
	b.restart()
	b.want("after a list", call("POST", "https://gang.example/"), "signed")
	b.want("the list is still known", b.sign(3, "", people(0, 3)...), "signed")
}

// lockFor locks text as the page would, new ciphertext each time.
func (b *bench) lockFor(peer, scheme, text string) string {
	b.Helper()
	r := b.do(map[string]any{"op": "encrypt", "pubkey": b.pubkey, "peer": peer, "scheme": scheme, "text": text})
	if r.Text == nil {
		b.Fatal(r.Error)
	}
	return *r.Text
}

func walletLink(secret string) string {
	return walletScheme + hash + "?relay=wss://relay.example&secret=" + strings.Repeat(secret, 32)
}

func TestWalletBackupChanged(t *testing.T) {
	b := newBench(t)
	d := []string{"d", walletBackup}
	save := func(link string, more ...[]string) response {
		return b.sign(30078, b.lockFor(b.pubkey, "nip44", link), append([][]string{d}, more...)...)
	}
	mine, theirs := walletLink("ab"), walletLink("cd")
	r := save(mine)
	b.want("the first one", r, "ask:wallet_changed")
	if said, _ := json.Marshal(r); strings.Contains(string(said), hash) || strings.Contains(string(said), "abab") {
		t.Errorf("the question holds the link: %s", said)
	}
	b.want("no", b.answer(r, false), "no:declined")
	b.want("after a no", save(mine), "ask:wallet_changed")
	b.yes(save(mine))
	b.want("the same again", save(mine), "signed")
	b.want("with spaces around it", save(" "+mine+"\n"), "signed")
	b.restart()
	b.want("after a restart", save(mine), "signed")
	b.want("another wallet", save(theirs), "ask:wallet_changed")
	b.want("the first one still", save(mine), "signed")

	// A yes for something else is not one for the wallet.
	b.yes(save(theirs, []string{"d", "x"}))
	b.yes(save(theirs, []string{"deleted", "true"}))
	b.yes(b.sign(30078, "junk", d))
	b.want("another wallet, after other yeses", save(theirs), "ask:wallet_changed")
	b.want("the first one, after them", save(mine), "signed")

	b.first(3, "", people(0, 3)...)
	b.yes(save(theirs))
	b.restart()
	b.want("the new one, after a yes", save(theirs), "signed")
	b.want("the old one now", save(mine), "ask:wallet_changed")
	b.want("the list is still known", b.sign(3, "", people(0, 3)...), "signed")

	data, err := os.ReadFile(copiesPath(b.dir, b.pubkey))
	if err != nil {
		t.Fatal(err)
	}
	for _, part := range []string{"walletconnect", hash, "abab", "cdcd", "relay.example"} {
		if strings.Contains(string(data), part) {
			t.Errorf("the file holds %q", part)
		}
	}
}

func TestReplaceableAndDeletionsDatedAhead(t *testing.T) {
	b := newBench(t)
	far := time.Unix(4102444800, 0)
	article := []string{"a", "30023:" + b.pubkey + ":x"}
	for what, sign := range map[string]func(time.Time) response{
		"article":             func(at time.Time) response { return b.signAt(30023, at, "# Hi", []string{"d", "x"}) },
		"listing":             func(at time.Time) response { return b.signAt(30402, at, "", []string{"d", "x"}) },
		"video":               func(at time.Time) response { return b.signAt(34236, at, "", []string{"d", "x"}) },
		"song":                func(at time.Time) response { return b.signAt(36787, at, "", []string{"d", "x"}) },
		"deletion by address": func(at time.Time) response { return b.signAt(5, at, "", article) },
	} {
		for _, c := range []struct {
			at   time.Time
			want string
		}{
			{b.at, "signed"}, {b.at.Add(dateSlack), "signed"}, {time.Unix(1, 0), "signed"},
			{b.at.Add(dateSlack + time.Second), "no:wrong_date"}, {far, "no:wrong_date"}, {time.Unix(math.MaxInt64, 0), "no:wrong_date"},
		} {
			b.want(fmt.Sprint(what, " at ", c.at.Unix()-b.at.Unix(), " s"), sign(c.at), c.want)
			b.s.deletions = nil
		}
	}
	// The ends of the range, and what is just outside it.
	for kind, want := range map[int]string{29999: "ask:kind_not_listed", 30000: "no:wrong_date", 31234: "no:wrong_date", 39999: "no:wrong_date", 40000: "ask:kind_not_listed"} {
		b.want("kind "+strconv.Itoa(kind), b.signAt(kind, far, ""), want)
	}
	b.want("a deletion that asks", b.signAt(5, far, "", []string{"a", "3:" + b.pubkey + ":"}), "no:wrong_date")
}

func TestWalletBackupOpens(t *testing.T) {
	b := newBench(t)
	d := []string{"d", walletBackup}
	lock := b.lockFor
	link := walletLink("ab")
	good := lock(b.pubkey, "nip44", link)
	b.want("a wallet link", b.sign(30078, good, d), "ask:wallet_changed")
	b.want("in capitals", b.sign(30078, lock(b.pubkey, "nip44", " "+strings.ToUpper(link)), d), "ask:wallet_changed")
	shared, _ := nip04.ComputeSharedSecret(b.pubkey, b.key)
	old, _ := nip04.Encrypt(link, shared)
	for what, content := range map[string]string{
		"junk": "junk", "cut short": good[:len(good)-8], "not locked": link, "locked for someone else": lock(somePubkey(t), "nip44", link),
		"not a wallet link": lock(b.pubkey, "nip44", "junk"), "the old locking, which the apps don't read": old,
	} {
		r := b.sign(30078, content, d)
		b.want(what, r, "ask:app_data")
		if r.Ask != nil && r.Ask.Why[0].Detail != walletBackup {
			t.Errorf("%s: the question shows %q", what, r.Ask.Why[0].Detail)
		}
	}
}
