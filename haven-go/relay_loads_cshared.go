//go:build cshared

package main

import "C"

import (
	"context"
	"encoding/json"
	"log"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The load calls for the apps (relay_loads.go). Each answers JSON: a
// loadResult, or for RelayListsForC {pubkey: {write, read, dm}} (null = no
// event of that kind), or {"error": ...}. The caller frees the string as it
// does every other *C.char this library returns.

const loadCallTimeout = 20 * time.Second

func loadCallCtx() (context.Context, context.CancelFunc, bool) {
	c := relayLC.current.Load()
	if c == nil || c.server == nil { // server == nil means import cycle
		return nil, nil, false
	}
	ctx, cancel := context.WithTimeout(c.ctx, loadCallTimeout)
	return ctx, cancel, true
}

func loadJSONC(v any) *C.char {
	raw, err := json.Marshal(v)
	if err != nil {
		return dvmErrorC(err.Error())
	}
	return C.CString(string(raw))
}

// LoadOlderC loads the page older than until (unix seconds) of feed
// ("following") into /feed.
//
//export LoadOlderC
func LoadOlderC(feed *C.char, until C.longlong) *C.char {
	defer func() {
		if r := recover(); r != nil {
			log.Printf("LoadOlderC: recovered from panic: %v", r)
		}
	}()
	ctx, cancel, ok := loadCallCtx()
	if !ok {
		return dvmErrorC("relay not running")
	}
	defer cancel()
	return loadJSONC(loadOlder(ctx, C.GoString(feed), nostr.Timestamp(until)))
}

// LoadProfileC loads the page older than until of pubkey's notes into /feed.
//
//export LoadProfileC
func LoadProfileC(pubkey *C.char, until C.longlong) *C.char {
	defer func() {
		if r := recover(); r != nil {
			log.Printf("LoadProfileC: recovered from panic: %v", r)
		}
	}()
	ctx, cancel, ok := loadCallCtx()
	if !ok {
		return dvmErrorC("relay not running")
	}
	defer cancel()
	return loadJSONC(loadProfile(ctx, C.GoString(pubkey), nostr.Timestamp(until)))
}

// LoadThreadC loads note id's replies, reactions, reposts and zaps (and the
// note when it isn't here). author and hint may be empty. Feed-kind notes go
// to /feed; every event found is in the answer's "events".
//
//export LoadThreadC
func LoadThreadC(id, author, hint *C.char) *C.char {
	defer func() {
		if r := recover(); r != nil {
			log.Printf("LoadThreadC: recovered from panic: %v", r)
		}
	}()
	ctx, cancel, ok := loadCallCtx()
	if !ok {
		return dvmErrorC("relay not running")
	}
	defer cancel()
	return loadJSONC(loadThread(ctx, C.GoString(id), C.GoString(author), C.GoString(hint)))
}

// LoadPostsC loads the next page older than "until" of "authors"' notes of
// "kinds" (default: the feed kinds), continuing scroll "scroll" (default:
// one per author set and kinds). req is JSON:
//
//	{"authors": [hex...], "kinds": [1, 6], "until": unix, "scroll": "name"}
//
// The answer is LoadOlderC's; notes that don't go to /feed (strangers',
// other kinds) are in "events", and "oldest" is how far the page reached.
//
//export LoadPostsC
func LoadPostsC(req *C.char) *C.char {
	defer func() {
		if r := recover(); r != nil {
			log.Printf("LoadPostsC: recovered from panic: %v", r)
		}
	}()
	ctx, cancel, ok := loadCallCtx()
	if !ok {
		return dvmErrorC("relay not running")
	}
	defer cancel()
	var r loadPostsRequest
	if err := json.Unmarshal([]byte(C.GoString(req)), &r); err != nil {
		return dvmErrorC("bad request")
	}
	return loadJSONC(loadAuthors(ctx, r))
}

// RelayListsForC answers the relay lists of pubkeys (a JSON array of hex
// pubkeys), fetching the ones the directory doesn't hold.
//
//export RelayListsForC
func RelayListsForC(pubkeys *C.char) *C.char {
	defer func() {
		if r := recover(); r != nil {
			log.Printf("RelayListsForC: recovered from panic: %v", r)
		}
	}()
	ctx, cancel, ok := loadCallCtx()
	if !ok {
		return dvmErrorC("relay not running")
	}
	defer cancel()
	var pks []string
	if err := json.Unmarshal([]byte(C.GoString(pubkeys)), &pks); err != nil {
		return dvmErrorC("bad pubkey list")
	}
	return loadJSONC(relayListsFor(ctx, pks))
}
