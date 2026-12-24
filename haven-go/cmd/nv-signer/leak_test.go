package main

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/nbd-wtf/go-nostr"
)

func TestSecretKeysRefused(t *testing.T) {
	b := newBench(t)
	mine, theirs := nsec(t, b.key), nsec(t, nostr.GeneratePrivateKey())
	for what, text := range map[string]string{
		"my nsec": mine, "in capitals": strings.ToUpper(mine), "as a link": "see nostr:" + mine + "!", "someone's nsec": theirs,
		"my key in hex": b.key, "in capital hex": "x" + strings.ToUpper(b.key) + "x",
	} {
		b.want(what+" in a note", b.sign(1, text), "no:secret_key")
		b.want(what+" in a tag", b.sign(1, "hi", []string{"subject", text}), "no:secret_key")
		b.want(what+" in a tag's name", b.sign(1, "hi", []string{text}), "no:secret_key")
		b.want(what+" in a profile", b.sign(0, `{"name":"`+text+`"}`), "no:secret_key")
		b.want(what+" in a kind that asks", b.sign(30315, text), "no:secret_key")
		b.want(what+" in a message", b.do(map[string]any{"op": "encrypt", "pubkey": b.pubkey, "peer": somePubkey(t), "scheme": "nip44", "text": text}), "no:secret_key")
		b.want(what+" kept for myself", b.do(map[string]any{"op": "encrypt", "pubkey": b.pubkey, "peer": b.pubkey, "scheme": "nip44", "text": text}), "ok")
	}
	for what, text := range map[string]string{
		"an event id": hash, "my pubkey": b.pubkey, "another key in hex": nostr.GeneratePrivateKey(), "the word": "nsec1",
		"half a key": mine[:40], "a mistyped key": mine[:62] + map[bool]string{true: "q", false: "p"}[mine[62] != 'q'],
		"mixed capitals": "NSEC1" + mine[5:], "my npub": npub(t, b.pubkey),
	} {
		b.want(what, b.sign(1, text), "signed")
	}
}

func TestRepostsLetThrough(t *testing.T) {
	b := newBench(t)
	theirNsec, key := nsec(t, nostr.GeneratePrivateKey()), nostr.GeneratePrivateKey()
	note := func(key, content string) string {
		ev := nostr.Event{Kind: 1, CreatedAt: 1_700_000_000, Content: content}
		if err := ev.Sign(key); err != nil {
			t.Fatal(err)
		}
		return ev.String()
	}
	theirs := note(key, "oops "+theirNsec)
	for _, kind := range []int{6, 16} {
		b.want("their note", b.sign(kind, theirs, []string{"e", hash}), "signed")
		b.want("their note, a key in my tags", b.sign(kind, theirs, []string{"x", theirNsec}), "no:secret_key")
		b.want("my own note", b.sign(kind, note(b.key, "oops "+theirNsec)), "no:secret_key")
		b.want("their note with my key", b.sign(kind, note(key, "found "+b.key)), "no:secret_key")
		b.want("changed after signing", b.sign(kind, strings.Replace(theirs, "oops", "ooops", 1)), "no:secret_key")
		b.want("no event at all", b.sign(kind, theirNsec), "no:secret_key")
		b.want("something after it", b.sign(kind, theirs+" "+theirNsec), "no:secret_key")
		b.want("a field added", b.sign(kind, `{"note":"`+theirNsec+`",`+theirs[1:]), "no:secret_key")
		b.want("a field twice", b.sign(kind, `{"content":"`+theirNsec+`",`+theirs[1:]), "no:secret_key")
	}
	b.want("the same in a note", b.sign(1, theirs), "no:secret_key")
}

// Nothing that comes back for a bad request repeats what was sent.
func TestErrorsRepeatNothing(t *testing.T) {
	b := newBench(t)
	secret := nsec(t, b.key)
	for _, line := range []string{
		`{"op":"` + secret + `"}`, `{"op":"import","nsec":"` + secret + `x","password":"p-` + b.key + `"}`,
		`{"op":"open","ncryptsec":"` + b.ncryptsec + `","password":"p-` + b.key + `"}`, `{"op":"sign","event":"` + secret + `"}`,
		`{"op":"sign","pubkey":"` + b.pubkey + `","event":{"kind":1,"created_at":1,"tags":[],"content":"` + secret + `"}}`,
		`{"op":"encrypt","pubkey":"` + b.pubkey + `","peer":"` + secret + `","text":"x","scheme":"nip44"}`, secret,
	} {
		r := b.s.handle([]byte(line))
		out, _ := json.Marshal(r)
		if r.Error == nil || strings.Contains(string(out), secret) || strings.Contains(string(out), b.key) || strings.Contains(string(out), b.ncryptsec) {
			t.Errorf("a bad %.12s… answered %s with what was sent", line, outcome(r))
		}
	}
}
