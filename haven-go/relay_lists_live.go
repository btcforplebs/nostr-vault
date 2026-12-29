package main

import (
	"context"
	"log"
	"slices"
	"sync"
	"sync/atomic"
)

// The relay lists Settings > Relays edits can change while the relay runs:
// Write is the blastr list, DMs the DM relays, and Read and Import make the
// seed relays. ReloadRelayListsC takes them from their files again and the
// inbox subscriptions reconnect on the new set, so a Save no longer stops and
// starts the relay, closing every database and local socket (perf review
// 2026-11-28 #5). Until a reload, config's lists are the live ones; every
// start (loadConfig) goes back to them. Code reads the lists through
// blastrRelays, dmRelays and importSeedRelays, never config directly.

type relayListSet struct{ blastr, dm, importSeed []string }

var (
	liveRelayLists atomic.Pointer[relayListSet]

	relayListsMu   sync.Mutex
	relayListsBump = make(chan struct{})
)

// blastrRelays is where posts go. One on the Never Connect list is left out, so
// a post for it neither waits nor counts as failed; the others still get it.
func blastrRelays() []string { return neverConnect.without(wantedBlastrRelays()) }

func wantedBlastrRelays() []string {
	// A box sends to the owner's own outboxes (blastr_owner_list.go); the
	// file's list stands in until a kind 10002 of theirs is stored here.
	if owned := ownerBlastrRelays(context.Background()); len(owned) > 0 {
		return owned
	}
	return fileBlastrRelays()
}

// fileBlastrRelays is the Write list from its file (or config at start).
func fileBlastrRelays() []string {
	if l := liveRelayLists.Load(); l != nil {
		return l.blastr
	}
	return config.BlastrRelays
}

func dmRelays() []string {
	if l := liveRelayLists.Load(); l != nil {
		return l.dm
	}
	return config.DmRelays
}

func importSeedRelays() []string {
	if l := liveRelayLists.Load(); l != nil {
		return l.importSeed
	}
	return config.ImportSeedRelays
}

// relayListsChanged is closed by the next reload that changes a list.
func relayListsChanged() <-chan struct{} {
	relayListsMu.Lock()
	defer relayListsMu.Unlock()
	return relayListsBump
}

// resetLiveRelayLists makes config's lists the live ones again (a start).
func resetLiveRelayLists() { liveRelayLists.Store(nil) }

// withVaultSeeds is seeds with every desktop Vault's outbox added: a seed
// relay for everything that reads them (import, WoT seeding, tally,
// catch-up), as the app's relay file used to make it.
func withVaultSeeds(seeds, vaults []string) []string {
	for _, base := range vaults {
		if !slices.Contains(seeds, base) {
			seeds = append(seeds, base)
		}
	}
	return seeds
}

// reloadRelayLists reads the three list files again, as loadConfig does, and
// wakes whatever waits on relayListsChanged. False when nothing changed. A
// file that can't be read changes nothing: an empty Write list would stop
// every note going out.
func reloadRelayLists() (bool, error) {
	blastr, err := relayListFile(getEnv("BLASTR_RELAYS_FILE"))
	if err != nil {
		return false, err
	}
	dm, err := relayListFile(getEnvString("DM_RELAYS_FILE", ""))
	if err != nil {
		return false, err
	}
	seeds, err := relayListFile(getEnv("IMPORT_SEED_RELAYS_FILE"))
	if err != nil {
		return false, err
	}
	next := &relayListSet{blastr: blastr, dm: dm, importSeed: withVaultSeeds(seeds, config.DesktopVaultURLs)}
	if slices.Equal(next.blastr, fileBlastrRelays()) && slices.Equal(next.dm, dmRelays()) &&
		slices.Equal(next.importSeed, importSeedRelays()) {
		return false, nil
	}
	if !slices.Equal(next.importSeed, importSeedRelays()) {
		// The last reachability check was of the old seeds; importRelays
		// falls back to the new list until ensureImportRelays runs again.
		reachableImportRelays.Store(nil)
	}
	liveRelayLists.Store(next)
	relayListsMu.Lock()
	close(relayListsBump)
	relayListsBump = make(chan struct{})
	relayListsMu.Unlock()
	log.Println("📡 relay lists reloaded:", len(next.blastr), "blastr,", len(next.dm), "DM,", len(next.importSeed), "seed relays")
	return true, nil
}
