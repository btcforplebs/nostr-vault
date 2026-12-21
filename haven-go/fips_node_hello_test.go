package main

import (
	"crypto/sha256"
	"encoding/hex"
	"testing"

	"github.com/btcsuite/btcd/btcec/v2"
	"github.com/btcsuite/btcd/btcec/v2/schnorr"
)

func TestVerifyFipsNodeHello(t *testing.T) {
	sk, _ := btcec.NewPrivateKey()
	pub := hex.EncodeToString(schnorr.SerializePubKey(sk.PubKey()))
	d := sha256.Sum256([]byte("fipsnode-bridge/1/node" + "nc-ns-app"))
	sig, err := schnorr.Sign(sk, d[:])
	if err != nil {
		t.Fatal(err)
	}
	s := hex.EncodeToString(sig.Serialize())
	digest := hex.EncodeToString(d[:])
	if !verifyFipsNodeHello(pub, digest, s) {
		t.Fatal("a good signature was refused")
	}
	other, _ := btcec.NewPrivateKey()
	if verifyFipsNodeHello(hex.EncodeToString(schnorr.SerializePubKey(other.PubKey())), digest, s) {
		t.Fatal("another key's signature was accepted")
	}
	d2 := sha256.Sum256([]byte("another digest"))
	if verifyFipsNodeHello(pub, hex.EncodeToString(d2[:]), s) {
		t.Fatal("a signature over another digest was accepted")
	}
	for _, bad := range [][3]string{{"", digest, s}, {pub, "zz", s}, {pub, digest, s[:126]}, {pub[:62], digest, s}} {
		if verifyFipsNodeHello(bad[0], bad[1], bad[2]) {
			t.Fatalf("malformed input accepted: %v", bad)
		}
	}

	// fips-apple BridgeV2Vectors.json "hello": the node's real reply.
	node := "1b1ef371d33a6f51691f852bdeda124b93c0a57d925d8b772c72454c4e8597cb"
	vDigest := "933b8519ca55815ba9b4f39a0e2fefbe08fb20cc8b7d146634c24d10d76a827c"
	vSig := "37938547e2292e6c325ba506e7ce19c5e1557a428b364871610cdf8f118f0e00332dbb275a4cfbd09e9413c6704c396f69e070243a1200f0151204e327e3f2c2"
	if !verifyFipsNodeHello(node, vDigest, vSig) {
		t.Fatal("the bridge vector's hello was refused")
	}
}
