package main

import (
	"encoding/json"
	"sync"
	"time"
)

// The engine's sign-in status per relay (relay_signin.go), for the Relays
// page: the apps read it with RelaySignInStatusC.

const (
	relaySignInAsked   = "asked"         // asked, signing (or no answer yet)
	relaySignInOK      = "signed-in"     // the relay said OK
	relaySignInRefused = "refused"       // the relay refused the AUTH: not asked again this run
	relaySignInNeeded  = "needs-sign-in" // asked, but no owner key here (bunker, read-only, box)
)

type relaySignInEntry struct {
	State  string `json:"state"`
	Reason string `json:"reason,omitempty"`
	At     int64  `json:"at"`
}

type relaySignInBook struct {
	mu      sync.Mutex
	entries map[string]relaySignInEntry
}

var relaySignIns = &relaySignInBook{entries: map[string]relaySignInEntry{}}

func (b *relaySignInBook) mark(key, state, reason string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.entries[key] = relaySignInEntry{State: state, Reason: reason, At: time.Now().Unix()}
}

// refused: key refused a sign-in this run (until the next key hand-over).
func (b *relaySignInBook) refused(key string) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.entries[key].State == relaySignInRefused
}

// forgetRefusals lets refused relays be asked again (a new key).
func (b *relaySignInBook) forgetRefusals() {
	b.mu.Lock()
	defer b.mu.Unlock()
	for k, e := range b.entries {
		if e.State == relaySignInRefused {
			delete(b.entries, k)
		}
	}
}

func (b *relaySignInBook) state(key string) relaySignInEntry {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.entries[key]
}

// json: {"wss://relay.example": {"state": "signed-in", "at": 1796000000}, …}
func (b *relaySignInBook) json() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	out, _ := json.Marshal(b.entries)
	return string(out)
}

func (b *relaySignInBook) reset() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.entries = map[string]relaySignInEntry{}
}
