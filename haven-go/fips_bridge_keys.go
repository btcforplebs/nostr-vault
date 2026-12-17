package main

// The app key's part in FIPS Node bridge v2 (fips-apple docs/PAIRING.md,
// docs/BRIDGE_CONTRACT.md "Bridge v2"): a BIP-340 signature over the 32-byte
// `auth` digest, ECDH with the node key for the session MAC keys, and
// BIP-340 verify of the node's `hello` and pair-return signatures. The app
// key is its own key, used for nothing else (never an account key).

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"

	"github.com/btcsuite/btcd/btcec/v2"
	"github.com/btcsuite/btcd/btcec/v2/schnorr"
)

var errFipsBridgeInput = errors.New("fips bridge: bad input")

func fipsBridgeHex(s string, n int) ([]byte, error) {
	b, err := hex.DecodeString(s)
	if err != nil || len(b) != n {
		return nil, errFipsBridgeInput
	}
	return b, nil
}

// What the app key may sign. Like fips-apple's FipsNodeKeySign, the preimage
// is built here from a fixed tag and fixed-length fields, so no caller can
// get the key to sign an arbitrary digest.
const (
	// `auth`: "fipsnode-bridge/1/app" ‖ ns(16) ‖ nc(16) ‖ node(32). The
	// app's only signature (hello and the pair return are the node key's).
	fipsBridgeKindAuth = 1
)

var fipsBridgeTagApp = []byte("fipsnode-bridge/1/app")

// fipsBridgePreimage is the tagged preimage for kind, or an error for any
// other kind or a message of the wrong length.
func fipsBridgePreimage(kind int, msg []byte) ([]byte, error) {
	switch kind {
	case fipsBridgeKindAuth:
		if len(msg) != 64 {
			return nil, errFipsBridgeInput
		}
		return append(append([]byte{}, fipsBridgeTagApp...), msg...), nil
	default:
		return nil, errFipsBridgeInput
	}
}

// fipsBridgeSign signs kind's preimage (msgHex = its fields) with the app
// key: BIP-340 over SHA-256(preimage), random aux.
func fipsBridgeSign(skHex string, kind int, msgHex string) (string, error) {
	if !validSecretKeyHex(skHex) {
		return "", errFipsBridgeInput
	}
	sk, _ := fipsBridgeHex(skHex, 32)
	msg, err := hex.DecodeString(msgHex)
	if err != nil {
		return "", errFipsBridgeInput
	}
	pre, err := fipsBridgePreimage(kind, msg)
	if err != nil {
		return "", err
	}
	d := sha256.Sum256(pre)
	priv, _ := btcec.PrivKeyFromBytes(sk)
	sig, err := schnorr.Sign(priv, d[:])
	if err != nil {
		return "", err
	}
	return hex.EncodeToString(sig.Serialize()), nil
}

// fipsBridgeECDH is the x-coordinate of (sk · peer), the peer's x-only key
// lifted to even y, not hashed (the same value NIP-44 uses).
func fipsBridgeECDH(skHex, peerXHex string) (string, error) {
	if !validSecretKeyHex(skHex) {
		return "", errFipsBridgeInput
	}
	sk, _ := fipsBridgeHex(skHex, 32)
	x, err := fipsBridgeHex(peerXHex, 32)
	if err != nil {
		return "", err
	}
	pub, err := schnorr.ParsePubKey(x)
	if err != nil {
		return "", errFipsBridgeInput
	}
	priv, _ := btcec.PrivKeyFromBytes(sk)
	var p, r btcec.JacobianPoint
	pub.AsJacobian(&p)
	btcec.ScalarMultNonConst(&priv.Key, &p, &r)
	r.ToAffine()
	out := r.X.Bytes()
	return hex.EncodeToString(out[:]), nil
}

// fipsBridgeVerify checks a BIP-340 signature over a 32-byte digest.
func fipsBridgeVerify(xHex, digestHex, sigHex string) bool {
	x, err1 := fipsBridgeHex(xHex, 32)
	d, err2 := fipsBridgeHex(digestHex, 32)
	s, err3 := fipsBridgeHex(sigHex, 64)
	if err1 != nil || err2 != nil || err3 != nil {
		return false
	}
	pub, err := schnorr.ParsePubKey(x)
	if err != nil {
		return false
	}
	sig, err := schnorr.ParseSignature(s)
	if err != nil {
		return false
	}
	return sig.Verify(d, pub)
}
