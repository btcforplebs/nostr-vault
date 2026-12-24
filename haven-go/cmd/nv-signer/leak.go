package main

import (
	"encoding/json"
	"io"
	"regexp"
	"strings"

	"github.com/nbd-wtf/go-nostr"
)

// No secret key goes out. The web app's rule (web-vault/src/net/
// secret-key-leak.js), and this account's own key in hex as well. Other hex
// is let through: event ids and pubkeys look the same as a key.

var nsecLike = regexp.MustCompile(`(?i)nsec1[02-9ac-hj-np-z]{58}`)

// holdsNsec: a checksum-valid nsec. The start of one, or a mistyped one,
// isn't.
func holdsNsec(text string) bool {
	for _, m := range nsecLike.FindAllString(text, -1) {
		if key, err := readNsec(m); err == nil {
			clear(key)
			return true
		}
	}
	return false
}

func (a *account) holdsOwnKey(text string) bool {
	if len(text) < 63 {
		return false
	}
	if strings.Contains(strings.ToLower(text), a.key) {
		return true
	}
	for _, m := range nsecLike.FindAllString(text, -1) {
		if key, err := readNsec(m); err == nil {
			pub, err := validKey(key)
			clear(key)
			if err == nil && pub == a.pubkey {
				return true
			}
		}
	}
	return false
}

func (a *account) leaksKey(ev *nostr.Event) bool {
	theirs := a.isRepostOfOthers(ev)
	if a.holdsOwnKey(ev.Content) || (!theirs && holdsNsec(ev.Content)) {
		return true
	}
	for _, t := range ev.Tags {
		for _, v := range t {
			if a.holdsOwnKey(v) || holdsNsec(v) {
				return true
			}
		}
	}
	return false
}

// isRepostOfOthers: a repost carries someone else's signed event as its
// content. Their words are public already, so a key in them is no reason to
// refuse. It must be exactly a signed event: with an extra field, that field
// would be this account's words.
func (a *account) isRepostOfOthers(ev *nostr.Event) bool {
	if ev.Kind != 6 && ev.Kind != 16 {
		return false
	}
	fields, clean := jsonFields(ev.Content)
	if !clean || len(fields) != 7 {
		return false
	}
	for _, k := range []string{"id", "pubkey", "created_at", "kind", "tags", "content", "sig"} {
		if fields[k] == nil {
			return false
		}
	}
	var inner nostr.Event
	if json.Unmarshal([]byte(ev.Content), &inner) != nil || strings.EqualFold(inner.PubKey, a.pubkey) || !inner.CheckID() {
		return false
	}
	ok, err := inner.CheckSignature()
	return err == nil && ok
}

// jsonFields is a JSON object's fields. clean is false when it isn't one
// object, or names a field twice: readers disagree on which one counts.
func jsonFields(text string) (fields map[string]json.RawMessage, clean bool) {
	d := json.NewDecoder(strings.NewReader(text))
	if t, err := d.Token(); err != nil || t != json.Delim('{') {
		return nil, false
	}
	fields, clean = map[string]json.RawMessage{}, true
	for d.More() {
		k, err := d.Token()
		if err != nil {
			return nil, false
		}
		var v json.RawMessage
		if d.Decode(&v) != nil {
			return nil, false
		}
		name := k.(string)
		if _, twice := fields[name]; twice {
			clean = false
		}
		fields[name] = v
	}
	if _, err := d.Token(); err != nil {
		return nil, false
	}
	if _, err := d.Token(); err != io.EOF {
		return nil, false
	}
	return fields, clean
}
