package main

import (
	"encoding/hex"
	"encoding/json"
	"os"
	"testing"
)

// fips-apple's L0 vectors (docs/PAIRING.md), copied into the MediaLogic fixtures.
func fipsBridgeVectors(t *testing.T) map[string]any {
	t.Helper()
	b, err := os.ReadFile("../HavenApp/MediaLogicTests/Tests/MediaLogicTests/Fixtures/FipsBridge/BridgeV2Vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	var v map[string]any
	if err := json.Unmarshal(b, &v); err != nil {
		t.Fatal(err)
	}
	return v
}

func fv(v map[string]any, path ...string) string {
	var cur any = v
	for _, p := range path {
		cur = cur.(map[string]any)[p]
	}
	return cur.(string)
}

func TestFipsBridgeKeysAgainstVectors(t *testing.T) {
	v := fipsBridgeVectors(t)
	appSK, nodeSK := fv(v, "keys", "app", "sk"), fv(v, "keys", "node", "sk")
	appX, nodeX := fv(v, "keys", "app", "x"), fv(v, "keys", "node", "x")

	// ECDH both ways = the vector's ecdh_x.
	for _, c := range [][2]string{{appSK, nodeX}, {nodeSK, appX}} {
		got, err := fipsBridgeECDH(c[0], c[1])
		if err != nil || got != fv(v, "session", "ecdh_x") {
			t.Fatalf("ecdh: %v %s", err, got)
		}
	}
	// The vectors' signatures verify; our own auth signature (random aux) too.
	if !fipsBridgeVerify(nodeX, fv(v, "hello", "digest"), fv(v, "hello", "sig")) {
		t.Fatal("hello sig")
	}
	if !fipsBridgeVerify(nodeX, fv(v, "pair", "digest"), fv(v, "pair", "sig")) {
		t.Fatal("pair sig")
	}
	if !fipsBridgeVerify(appX, fv(v, "auth", "digest"), fv(v, "auth", "sig")) {
		t.Fatal("auth sig")
	}
	// The auth preimage built from its fields = the vector's; the signature verifies.
	msg := fv(v, "hello", "ns") + fv(v, "hello", "nc") + nodeX
	pre, _ := fipsBridgePreimage(fipsBridgeKindAuth, mustHex(t, msg))
	if hexOf(pre) != fv(v, "auth", "preimage") {
		t.Fatal("auth preimage")
	}
	sig, err := fipsBridgeSign(appSK, fipsBridgeKindAuth, msg)
	if err != nil || !fipsBridgeVerify(appX, fv(v, "auth", "digest"), sig) {
		t.Fatalf("sign: %v", err)
	}
	// Only the tagged kind, only the right length: never a bare digest.
	for _, c := range []struct {
		kind int
		msg  string
	}{{0, msg}, {2, msg}, {fipsBridgeKindAuth, fv(v, "auth", "digest")}, {fipsBridgeKindAuth, msg + "00"}} {
		if _, err := fipsBridgeSign(appSK, c.kind, c.msg); err == nil {
			t.Fatalf("signed kind %d len %d", c.kind, len(c.msg))
		}
	}
	// Wrong key, wrong digest, junk.
	if fipsBridgeVerify(appX, fv(v, "hello", "digest"), fv(v, "hello", "sig")) {
		t.Fatal("hello sig under the app key")
	}
	if fipsBridgeVerify(nodeX, fv(v, "auth", "digest"), fv(v, "hello", "sig")) {
		t.Fatal("wrong digest")
	}
	if _, err := fipsBridgeSign("00", fipsBridgeKindAuth, msg); err == nil {
		t.Fatal("short key")
	}
	if _, err := fipsBridgeECDH(appSK, "zz"); err == nil {
		t.Fatal("bad x")
	}
	// The copycat's return signature is valid under its own key only.
	sq := v["hello_reject"].([]any)[0].(map[string]any)["sig"].(string)
	if !fipsBridgeVerify(fv(v, "keys", "copycat", "x"), fv(v, "hello", "digest"), sq) || fipsBridgeVerify(nodeX, fv(v, "hello", "digest"), sq) {
		t.Fatal("squatter sig")
	}
}

func mustHex(t *testing.T, s string) []byte {
	t.Helper()
	b, err := hex.DecodeString(s)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func hexOf(b []byte) string { return hex.EncodeToString(b) }
