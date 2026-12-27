//go:build cshared

package main

import "C"

// SetCopyFilesC says which files a catch-up may move (copyv2_files.go).
// take: another own device may send its files here ("Keep everything on this
// phone", and Wi-Fi when only on Wi-Fi). give: this device sends its own to
// the device it catches up with. Call it at start and on every change of the
// switches or the network. Until then neither happens, as before. Works
// before the relay runs, and stays set when it restarts.
//
//export SetCopyFilesC
func SetCopyFilesC(take C.int, give C.int) {
	setCopyFiles(take != 0, give != 0)
}
