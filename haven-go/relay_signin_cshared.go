//go:build cshared

package main

import "C"

import "log"

// SetRelaySignInKeyC hands the engine the owner's secret key (hex) for the
// NIP-42 sign-in to the owner's own relays (relay_signin.go). Call it when
// the owner's key is in the app, and with "" for a bunker or read-only owner
// (their relays are marked needs-sign-in). Kept in memory only. 0 kept or
// cleared, 1 not a valid key (cleared).
//
//export SetRelaySignInKeyC
func SetRelaySignInKeyC(sk *C.char) (out C.int) {
	defer recoverExport("SetRelaySignInKeyC")
	if err := setRelaySignInKey(C.GoString(sk)); err != nil {
		log.Println("⚠️ relay sign-in key:", err) // never the key itself
		return 1
	}
	return 0
}

// RelaySignInStatusC is the engine's sign-in status per relay, as JSON:
// {"wss://relay.example": {"state": "signed-in"|"asked"|"refused"|"needs-sign-in", "reason": "…", "at": unix}}.
// The caller frees the string.
//
//export RelaySignInStatusC
func RelaySignInStatusC() (out *C.char) {
	defer recoverExport("RelaySignInStatusC")
	return C.CString(relaySignIns.json())
}
