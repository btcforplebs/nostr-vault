package main

import (
	"encoding/json"
	"slices"
	"strings"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip04"
	"github.com/nbd-wtf/go-nostr/nip44"
)

// A list replaces the one before it, so one bad save loses it. Every list is
// compared with the signer's own copy: what it signed before, never what the
// page says was there.

const (
	// A list this long, or longer, is asked about when over half of it goes.
	shrinkMin = 10
	// An entry taken out still counts for this long, so a list can't be
	// drained a few entries at a time.
	removedCounts = 30 * 24 * time.Hour
)

// Tags that describe a list and aren't entries in it (haven-go
// listMetadataTags).
var listMeta = map[string]bool{
	"d": true, "title": true, "name": true, "description": true, "image": true, "alt": true, "client": true,
}

var lightningFields = []string{"lud16", "lud06"}

// listChange is what a new version does to a list.
type listChange struct {
	why       []reason
	entries   []string // hidden (copies.hideAll), in order
	lightning map[string]string
	early     bool // listCopy.Early
}

func (a *account) compare(ev *nostr.Event, now time.Time) *listChange {
	entries, lightning, clear := a.entries(ev)
	c := &listChange{entries: a.copies.hideAll(entries), lightning: map[string]string{}}
	for k, v := range lightning {
		c.lightning[k] = a.copies.hide(v)
	}
	ask := func(r reason) {
		r.Kind = ev.Kind
		c.why = append(c.why, r)
	}
	if !clear {
		ask(reason{Code: "profile_unclear"})
	}
	old := a.copies.Lists[ev.Kind]
	first := old == nil
	if first {
		old = &listCopy{Entries: map[string]int64{}}
	}
	if first || old.Early {
		// Dated before the key was made, it can't replace a list saved since.
		// Not when that is still to come: the clock was ahead then.
		older := a.copies.MadeAt != 0 && a.copies.MadeAt <= now.Unix() && int64(ev.CreatedAt) < a.copies.MadeAt
		c.early = older && !a.copies.isNew(now)
		if !a.copies.isNew(now) && !older {
			ask(reason{Code: "list_first", Now: len(c.entries)})
		}
	}
	was, kept := 0, 0
	for e, removed := range old.Entries {
		if removed != 0 && now.Unix()-removed >= int64(removedCounts/time.Second) {
			continue
		}
		was++
		if _, there := slices.BinarySearch(c.entries, e); there {
			kept++
		}
	}
	switch {
	case was > 0 && len(c.entries) == 0:
		ask(reason{Code: "list_emptied", Was: was})
	case was >= shrinkMin && kept*2 < was:
		ask(reason{Code: "list_shrank", Was: was, Now: kept})
	}
	if ev.Kind == 0 {
		for _, f := range lightningFields {
			if c.lightning[f] != old.Lightning[f] {
				ask(reason{Code: "lightning_changed", Detail: shown(f + " " + lightning[f])})
			}
		}
	}
	if ev.Kind == kindServerList {
		for _, t := range ev.Tags {
			for _, v := range t[min(1, len(t)):] {
				if !a.isMeshEntry(v) {
					continue
				}
				if removed, there := old.Entries[a.copies.hide(entry(t))]; !there || removed != 0 {
					ask(reason{Code: "device_added", Detail: shown(v)})
				}
			}
		}
	}
	return c
}

// entries are a list's own entries, the private ones too: the signer can open
// them, so moving an entry between the two parts loses nothing. For a profile
// they are its filled-in fields. clear is false for a profile that isn't one
// JSON object or names a field twice.
func (a *account) entries(ev *nostr.Event) (out []string, lightning map[string]string, clear bool) {
	if ev.Kind == 0 {
		fields, clean := jsonFields(ev.Content)
		lightning = map[string]string{}
		for name, v := range fields {
			var text string
			if json.Unmarshal(v, &text) != nil {
				text = string(v)
			}
			if text == "" || text == "null" {
				continue
			}
			out = append(out, name+"\x00") // the field, not its text: editing isn't losing
			if slices.Contains(lightningFields, name) {
				lightning[name] = text
			}
		}
		return out, lightning, clean
	}
	tags := [][]string{}
	for _, t := range ev.Tags {
		tags = append(tags, t)
	}
	if ev.Kind != 3 && ev.Content != "" { // a follow list's content is an old relay list
		var private [][]string
		if text, err := a.openOwn(ev.Content); err == nil && json.Unmarshal([]byte(text), &private) == nil {
			tags = append(tags, private...)
		}
	}
	for _, t := range tags {
		if len(t) > 0 && !listMeta[t[0]] {
			out = append(out, entry(t))
		}
	}
	return out, nil, true
}

func entry(t []string) string {
	if len(t) < 2 {
		return strings.Join(t, "") + "\x00"
	}
	return t[0] + "\x00" + t[1]
}

// openOwn opens what the account locked for itself.
func (a *account) openOwn(content string) (string, error) {
	scheme := "nip44"
	if strings.Contains(content, "?iv=") {
		scheme = "nip04"
	}
	return a.seal(scheme, a.pubkey, content, nip44.Decrypt, nip04.Decrypt)
}
