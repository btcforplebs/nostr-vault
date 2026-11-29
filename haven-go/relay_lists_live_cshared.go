//go:build cshared

package main

import "C"

import "log"

// ReloadRelayListsC: the running relay takes its blastr, DM and seed relay
// lists from their files again (relay_lists_live.go), without a restart.
// 1 reloaded, 0 the lists were unchanged, 2 a list file couldn't be read
// (nothing changed: restart instead), 3 no relay runs (its next start reads
// the files).
//
//export ReloadRelayListsC
func ReloadRelayListsC() C.int {
	c := relayLC.current.Load()
	if c == nil || c.server == nil {
		return runRelayNotReady
	}
	changed, err := reloadRelayLists()
	switch {
	case err != nil:
		log.Println("⚠️ relay list reload:", err)
		return 2
	case changed:
		return 1
	}
	return 0
}
