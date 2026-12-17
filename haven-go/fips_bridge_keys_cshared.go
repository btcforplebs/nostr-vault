//go:build cshared

package main

import "C"

// FIPS Node bridge v2 key operations for the apps (fips_bridge_keys.go).
// Hex in, hex out; NULL (or 0) on bad input. Never logs a key.

// FipsBridgeSignC signs only a tagged preimage: kind 1 = bridge `auth`,
// msgHex = ns(16) ‖ nc(16) ‖ node(32). Never an arbitrary digest.
//
//export FipsBridgeSignC
func FipsBridgeSignC(skHex *C.char, kind C.int, msgHex *C.char) (out *C.char) {
	defer recoverExport("FipsBridgeSignC")
	s, err := fipsBridgeSign(C.GoString(skHex), int(kind), C.GoString(msgHex))
	if err != nil {
		return nil
	}
	return C.CString(s)
}

//export FipsBridgeECDHC
func FipsBridgeECDHC(skHex, peerXHex *C.char) (out *C.char) {
	defer recoverExport("FipsBridgeECDHC")
	s, err := fipsBridgeECDH(C.GoString(skHex), C.GoString(peerXHex))
	if err != nil {
		return nil
	}
	return C.CString(s)
}

//export FipsBridgeVerifyC
func FipsBridgeVerifyC(xHex, digestHex, sigHex *C.char) (ok C.int) {
	defer recoverExport("FipsBridgeVerifyC")
	if fipsBridgeVerify(C.GoString(xHex), C.GoString(digestHex), C.GoString(sigHex)) {
		return 1
	}
	return 0
}
