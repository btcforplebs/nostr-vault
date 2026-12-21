//go:build cshared

package main

import "C"

// VerifyFipsNodeHelloC is verifyFipsNodeHello for the apps: 1 when sig is a
// BIP-340 signature by pub over digest (all lowercase hex), else 0.
//
//export VerifyFipsNodeHelloC
func VerifyFipsNodeHelloC(pubHex, digestHex, sigHex *C.char) (out C.int) {
	defer recoverExport("VerifyFipsNodeHelloC")
	if verifyFipsNodeHello(C.GoString(pubHex), C.GoString(digestHex), C.GoString(sigHex)) {
		return 1
	}
	return 0
}
