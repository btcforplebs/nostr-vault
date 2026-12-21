package main

import (
	"encoding/hex"

	"github.com/btcsuite/btcd/btcec/v2/schnorr"
)

// verifyFipsNodeHello reports whether sig (64 bytes, hex) is a BIP-340
// signature by the x-only key pub (32 bytes, hex) over digest (32 bytes,
// hex). The apps use it to check FIPS Node's v2 bridge `hello`
// (fips-apple docs/BRIDGE_CONTRACT.md): the node key signs
// SHA-256("fipsnode-bridge/1/node" ‖ nc ‖ ns ‖ app), the app builds that
// digest itself, and only a reply this accepts names the node.
func verifyFipsNodeHello(pubHex, digestHex, sigHex string) bool {
	pub, err := hex.DecodeString(pubHex)
	if err != nil || len(pub) != 32 {
		return false
	}
	digest, err := hex.DecodeString(digestHex)
	if err != nil || len(digest) != 32 {
		return false
	}
	raw, err := hex.DecodeString(sigHex)
	if err != nil || len(raw) != 64 {
		return false
	}
	key, err := schnorr.ParsePubKey(pub)
	if err != nil {
		return false
	}
	sig, err := schnorr.ParseSignature(raw)
	if err != nil {
		return false
	}
	return sig.Verify(digest, key)
}
