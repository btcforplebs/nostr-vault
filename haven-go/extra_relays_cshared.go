//go:build cshared

package main

import "C"

import "log"

// WellKnownRelaysC is what Settings needs for "check well-known relays", as
// JSON: {"on":false,"ready":true,"relays":["wss://…"]}. ready is false until
// the app has handed over DATABASE_PATH (SetHavenEnvC, before the first
// StartRelayC): "on" means nothing before that. The relay needn't run. The
// caller frees the string.
//
//export WellKnownRelaysC
func WellKnownRelaysC() (out *C.char) {
	defer recoverExport("WellKnownRelaysC")
	return C.CString(extraWellKnownSwitch.json())
}

// SetWellKnownRelaysC turns the check on (1) or off (0), for the whole device.
// Off stops the asks under way; on checks at once if the app is on screen,
// else when it next is. No restart. 0 saved, 1 not saved: show what
// WellKnownRelaysC says.
//
//export SetWellKnownRelaysC
func SetWellKnownRelaysC(on C.int) (out C.int) {
	out = 1
	defer recoverExport("SetWellKnownRelaysC")
	if err := extraWellKnownSwitch.set(on != 0); err != nil {
		log.Println("⚠️ well-known relay setting not saved:", err)
		return 1
	}
	return 0
}
