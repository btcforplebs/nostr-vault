package main

import (
	"strconv"
	"strings"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip04"
	"github.com/nbd-wtf/go-nostr/nip44"
)

// What is signed without a question, what is asked, and what is refused. The
// lists here are exact: a kind that isn't on one is asked about every time.

// silentKinds are the web app's everyday events: posts, likes, messages and
// the like. policy_test.go checks them against the web app.
var silentKinds = map[int]bool{
	1: true, 6: true, 16: true, // notes, reposts
	7: true, 17: true, // reactions, to notes and to links
	9: true, 9001: true, 9002: true, 9005: true, 9007: true, 9009: true, 9021: true, 9022: true, // groups
	13: true,              // the seal of a private message (its text is checked in encrypt)
	54: true, 10154: true, // podcast episode, podcast
	1018: true, 1068: true, // poll vote, poll
	1111:  true, // comment
	1311:  true, // live chat
	1984:  true, // report
	9734:  true, // zap request
	9802:  true, // highlight
	30023: true, // article
	30402: true, // listing
	34236: true, // short video
	36787: true, // song
}

// listKinds are the lists the web app saves, plus the profile. Each is
// compared with the signer's own copy (copies.go).
var listKinds = map[int]bool{
	0: true, 3: true, 10000: true, 10001: true, 10002: true, 10003: true, 10004: true, 10006: true,
	10007: true, 10009: true, 10015: true, 10030: true, 10050: true, 10054: true, 10063: true,
	10064: true, 10164: true,
}

// keptKinds are the other lists and settings an account has. The web app
// doesn't sign them, so they are asked about as any unknown kind is; deleting
// one is asked about by name.
var keptKinds = map[int]bool{
	10005: true, 10012: true, 10019: true, 10020: true, 10154: true, 30000: true, 30002: true,
	30003: true, 30004: true, 30015: true, 30030: true, 30078: true,
}

// isList: an event a later one replaces. One deletion takes such a list away,
// and one dated far ahead beats every later save.
func isList(kind int) bool {
	return listKinds[kind] || keptKinds[kind] || (kind >= 10000 && kind < 20000)
}

// lastsByDate: dated far ahead, it beats what is saved later. For a deletion
// by address, that is every version up to its date.
func lastsByDate(kind int) bool {
	return isList(kind) || kind == kindDelete || (kind >= 30000 && kind < 40000)
}

const (
	kindDelete      = 5
	kindEraseAll    = 62
	kindGroupDelete = 9005
	kindServerList  = 10063
	kindPairHello   = 21195
	kindRelayLogin  = 22242
	kindMediaLogin  = 24242
	kindHTTPLogin   = 27235
	kindAppData     = 30078
)

// walletBackup is the one app data slot the web app writes: a wallet link,
// locked for the account itself.
const (
	walletBackup = "nwc-wallet-backup"
	walletScheme = "nostr+walletconnect://"
)

const (
	// More deletions than this within the window are asked about.
	maxDeletions   = 10
	deletionWindow = 10 * time.Minute
	// How far a login's date may be from now, and a list's ahead of it. Our
	// own relays refuse events further ahead than this.
	dateSlack = 10 * time.Minute
	// The longest a media login may last. The web app uses an hour.
	maxMediaLogin = time.Hour
)

// decide is the signer's whole judgement of an event: refused, or the
// reasons to ask (none: sign it). deleted are the events a deletion names, as
// the page sent them. list is set for a list: what to remember once it is
// signed.
func (s *signer) decide(ev *nostr.Event, deleted []template) (no *failure, why []reason, list *listChange) {
	a := s.account
	if a.leaksKey(ev) {
		return fail("secret_key", "This is a secret key. Publishing it lets anyone post as you."), nil, nil
	}
	if lastsByDate(ev.Kind) && int64(ev.CreatedAt) > s.now().Add(dateSlack).Unix() {
		return fail("wrong_date", "This is dated ahead, so later changes wouldn't count."), nil, nil
	}
	switch ev.Kind {
	case kindPairHello:
		return fail("mesh", "Your account key doesn't pair devices."), nil, nil
	case kindRelayLogin, kindMediaLogin, kindHTTPLogin:
		no, why = a.decideLogin(ev, s.now())
		return no, why, nil
	case kindDelete, kindGroupDelete:
		return nil, s.decideDelete(ev, deleted), nil
	case kindEraseAll:
		return nil, []reason{{Code: "erase_account", Kind: ev.Kind}}, nil
	case kindAppData:
		return nil, a.decideAppData(ev), nil
	}
	if listKinds[ev.Kind] {
		list = a.compare(ev, s.now())
		return nil, list.why, list
	}
	if silentKinds[ev.Kind] {
		return nil, nil, nil
	}
	return nil, []reason{{Code: "kind_not_listed", Kind: ev.Kind}}, nil
}

// decideDelete asks when a deletion names a list, a profile or something it
// can't read or match with an event, or when many go in a short time.
func (s *signer) decideDelete(ev *nostr.Event, deleted []template) (why []reason) {
	if ev.Kind == kindDelete {
		kinds := s.account.kindsOf(deleted)
		unclear := 0
		for _, t := range ev.Tags {
			if len(t) < 2 {
				continue
			}
			named := ""
			switch t[0] {
			case "k":
				named = t[1]
			case "a":
				named, _, _ = strings.Cut(t[1], ":")
			case "e":
				kind, ok := s.account.copies.kindOf(t[1])
				if !ok {
					kind, ok = kinds[strings.ToLower(t[1])]
				}
				if ok {
					named = strconv.Itoa(kind)
				}
			default:
				continue
			}
			kind, err := strconv.Atoi(named)
			switch {
			case err != nil || strconv.Itoa(kind) != named:
				// Past this many, the count in many_deletions says it.
				if unclear++; unclear <= maxDeletions {
					why = add(why, reason{Code: "delete_unclear", Kind: kindDelete, Detail: shown(t[1])})
				}
			case isList(kind):
				why = add(why, reason{Code: "delete_list", Kind: kind})
			}
		}
	}
	recent := s.recentDeletions()
	if n := recent + deletionCount(ev); n > maxDeletions {
		why = append(why, reason{Code: "many_deletions", Kind: ev.Kind, Now: n})
	}
	return why
}

// kindsOf is the kind of each of the account's events in sent, by event id.
// The id is worked out from the event itself and this account's pubkey, so a
// list can't be passed off as a note, and nobody else's event matches.
func (a *account) kindsOf(sent []template) map[string]int {
	kinds := map[string]int{}
	for _, t := range sent {
		if t.Kind == nil || t.CreatedAt == nil || t.Content == nil {
			continue
		}
		ev := nostr.Event{PubKey: a.pubkey, CreatedAt: nostr.Timestamp(*t.CreatedAt), Kind: *t.Kind, Content: *t.Content}
		for _, tag := range t.Tags {
			ev.Tags = append(ev.Tags, tag)
		}
		kinds[ev.GetID()] = ev.Kind
	}
	return kinds
}

func deletionCount(ev *nostr.Event) (n int) {
	for _, t := range ev.Tags {
		if len(t) >= 2 && (t[0] == "e" || t[0] == "a") {
			n++
		}
	}
	return n
}

func (s *signer) recentDeletions() int {
	from := s.now().Add(-deletionWindow)
	kept := s.deletions[:0]
	for _, at := range s.deletions {
		if at.After(from) {
			kept = append(kept, at)
		}
	}
	s.deletions = kept
	return len(kept)
}

// noteDeletions counts a signed deletion. One the user said yes to starts the
// count again.
func (s *signer) noteDeletions(ev *nostr.Event, asked bool) {
	if ev.Kind != kindDelete && ev.Kind != kindGroupDelete {
		return
	}
	if asked {
		s.deletions = nil
		return
	}
	for range deletionCount(ev) {
		s.deletions = append(s.deletions, s.now())
	}
}

// decideAppData: only a backup of the wallet last agreed to is written
// silently. Another slot may hold a podcast's only key, and an emptied backup,
// or one the apps can't read, loses the wallet.
func (a *account) decideAppData(ev *nostr.Event) []reason {
	link, why := a.readBackup(ev)
	if why == nil && !a.copies.knowsWallet(link) {
		why = []reason{{Code: "wallet_changed", Kind: ev.Kind}} // the link spends money, so it isn't shown
	}
	return why
}

// readBackup is the wallet link in a backup, or why ev isn't a good one.
func (a *account) readBackup(ev *nostr.Event) (link string, why []reason) {
	var slots []string
	cleared := strings.TrimSpace(ev.Content) == ""
	for _, t := range ev.Tags {
		if len(t) >= 1 && t[0] == "d" {
			slots = append(slots, strings.Join(t[1:], " "))
		}
		cleared = cleared || (len(t) >= 1 && t[0] == "deleted")
	}
	if len(slots) != 1 || slots[0] != walletBackup {
		return "", []reason{{Code: "app_data", Kind: ev.Kind, Detail: shown(strings.Join(slots, ", "))}}
	}
	if cleared {
		return "", []reason{{Code: "delete_backup", Kind: ev.Kind}}
	}
	link, err := a.seal("nip44", a.pubkey, ev.Content, nip44.Decrypt, nip04.Decrypt)
	link = strings.TrimSpace(link)
	if err != nil || !strings.HasPrefix(strings.ToLower(link), walletScheme) {
		return "", []reason{{Code: "app_data", Kind: ev.Kind, Detail: walletBackup}}
	}
	return link, nil
}

func add(why []reason, r reason) []reason {
	for _, w := range why {
		if w == r {
			return why
		}
	}
	return append(why, r)
}
