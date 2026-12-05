package main

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"testing"

	"github.com/btcsuite/btcd/btcutil/bech32"
	gonip49 "github.com/nbd-wtf/go-nostr/nip49"
	"golang.org/x/crypto/chacha20poly1305"
	"golang.org/x/crypto/scrypt"
)

// nip49TestPayload builds a legacy 90-byte version-2 payload (the layout
// EncryptNIP49C wrote before Dec 2026),
// with the cost byte set to logN but the key derived at deriveLogN, so a
// test can name an expensive cost without paying for it.
func nip49TestPayload(t *testing.T, key, password []byte, logN, deriveLogN byte) []byte {
	t.Helper()
	salt := make([]byte, 16)
	nonce := make([]byte, chacha20poly1305.NonceSizeX)
	rand.Read(salt)
	rand.Read(nonce)
	dk, err := scrypt.Key(password, salt, 1<<int(deriveLogN), 8, 1, 32)
	if err != nil {
		t.Fatal(err)
	}
	aead, err := chacha20poly1305.NewX(dk)
	if err != nil {
		t.Fatal(err)
	}
	payload := []byte{0x02, logN}
	payload = append(payload, salt...)
	payload = append(payload, nonce...)
	return append(payload, aead.Seal(nil, nonce, key, nil)...)
}

func TestDecryptNIP49PayloadRoundTrip(t *testing.T) {
	key := bytes.Repeat([]byte{0x35}, 32)
	pw := []byte("correct horse")
	got, err := decryptNIP49Payload(nip49TestPayload(t, key, pw, 10, 10), pw)
	if err != nil {
		t.Fatalf("decrypt: %v", err)
	}
	if !bytes.Equal(got, key) {
		t.Fatalf("got %x, want %x", got, key)
	}
}

// A pasted ncryptsec chooses its own scrypt cost. Out-of-range values must be
// refused before scrypt runs: logN 40 asks for ~1 TB and kills the app.
// logN 0 comes first and failures are fatal, so a build without the guard
// fails on the cheap case before it can try to allocate for 23 (8 GiB).
func TestDecryptNIP49PayloadRejectsLogNOutOfRange(t *testing.T) {
	key := bytes.Repeat([]byte{0x35}, 32)
	pw := []byte("correct horse")
	for _, logN := range []byte{0, 23, 40, 63, 255} {
		_, err := decryptNIP49Payload(nip49TestPayload(t, key, pw, logN, 10), pw)
		if !errors.Is(err, errNIP49LogN) {
			t.Fatalf("logN %d: got %v, want errNIP49LogN", logN, err)
		}
	}
}

// The NIP-49 spec's test vector: password "nostr", logN 16.
const (
	nip49SpecVector = "ncryptsec1qgg9947rlpvqu76pj5ecreduf9jxhselq2nae2kghhvd5g7dgjtcxfqtd67p9m0w57lspw8gsq6yphnm8623nsl8xn9j4jdzz84zm3frztj3z7s35vpzmqf6ksu8r89qk5z2zxfmu5gv8th8wclt0h4p"
	nip49SpecKeyHex = "3501454135014541350145413501453fefb02227e449e57cf4d3a3ce05378683"
)

func nip49Decode(t *testing.T, s string) []byte {
	t.Helper()
	hrp, data5, err := bech32.DecodeNoLimit(s)
	if err != nil || hrp != "ncryptsec" {
		t.Fatalf("bech32 decode: %v (hrp %q)", err, hrp)
	}
	payload, err := bech32.ConvertBits(data5, 5, 8, false)
	if err != nil {
		t.Fatal(err)
	}
	return payload
}

func nip49Encode(t *testing.T, payload []byte) string {
	t.Helper()
	data5, err := bech32.ConvertBits(payload, 8, 5, true)
	if err != nil {
		t.Fatal(err)
	}
	s, err := bech32.Encode("ncryptsec", data5)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func TestDecryptNIP49SpecVector(t *testing.T) {
	payload := nip49Decode(t, nip49SpecVector)
	if len(payload) != nip49StandardLen {
		t.Fatalf("spec vector is %d bytes, want %d", len(payload), nip49StandardLen)
	}
	got, err := decryptNIP49Payload(payload, []byte("nostr"))
	if err != nil {
		t.Fatalf("decrypt spec vector: %v", err)
	}
	if hex.EncodeToString(got) != nip49SpecKeyHex {
		t.Fatalf("got %x, want %s", got, nip49SpecKeyHex)
	}
}

// What we write must be the standard 91 bytes that another implementation
// (go-nostr's nip49) opens, and what it writes we must open, including a
// password that only matches after NFKC normalization.
func TestEncryptNIP49InteropsWithGoNostr(t *testing.T) {
	key, _ := hex.DecodeString(nip49SpecKeyHex)
	for _, pw := range []string{"nostr", "ÅΩẛ̣"} {
		payload, err := encryptNIP49Payload(key, []byte(pw))
		if err != nil {
			t.Fatal(err)
		}
		if len(payload) != nip49StandardLen || payload[0] != 0x02 || payload[1] != nip49WriteLogN ||
			payload[42] != nip49KeySecurityUnknown {
			t.Fatalf("payload len %d header %x ksb %x", len(payload), payload[:2], payload[42])
		}
		theirs, err := gonip49.DecryptToBytes(nip49Encode(t, payload), pw)
		if err != nil || !bytes.Equal(theirs, key) {
			t.Fatalf("go-nostr could not open ours (pw %q): %v", pw, err)
		}
		mine, err := decryptNIP49Payload(payload, []byte(pw))
		if err != nil || !bytes.Equal(mine, key) {
			t.Fatalf("round trip (pw %q): %v", pw, err)
		}

		other, err := gonip49.EncryptBytes(key, pw, 10, gonip49.ClientDoesNotTrackThisData)
		if err != nil {
			t.Fatal(err)
		}
		got, err := decryptNIP49Payload(nip49Decode(t, other), []byte(pw))
		if err != nil || !bytes.Equal(got, key) {
			t.Fatalf("could not open go-nostr's (pw %q): %v", pw, err)
		}
	}
	// NFKC: the composed and decomposed forms are one password.
	payload, _ := encryptNIP49Payload(key, []byte("Å"))
	if got, err := decryptNIP49Payload(payload, []byte("Å")); err != nil || !bytes.Equal(got, key) {
		t.Fatalf("decomposed password did not open: %v", err)
	}
}

// The key_security byte is sealed as associated data: flipping it must fail.
func TestDecryptNIP49RejectsTamperedKeySecurityByte(t *testing.T) {
	payload := nip49Decode(t, nip49SpecVector)
	payload[42] ^= 0x01
	if _, err := decryptNIP49Payload(payload, []byte("nostr")); err == nil {
		t.Fatal("tampered key_security byte decrypted")
	}
}

// Keys exported before this fix are 90 bytes (no key_security byte, no
// associated data) and live in users' configs and backups: still readable.
func TestDecryptNIP49LegacyNinetyBytes(t *testing.T) {
	key := bytes.Repeat([]byte{0x42}, 32)
	pw := []byte("old export")
	legacy := nip49TestPayload(t, key, pw, 10, 10)
	if len(legacy) != nip49LegacyLen {
		t.Fatalf("legacy helper made %d bytes", len(legacy))
	}
	got, err := decryptNIP49Payload(legacy, pw)
	if err != nil || !bytes.Equal(got, key) {
		t.Fatalf("legacy decrypt: %v", err)
	}
	if _, err := decryptNIP49Payload(append(legacy, 0, 0), pw); !errors.Is(err, errNIP49Length) {
		t.Fatalf("92 bytes: got %v, want errNIP49Length", err)
	}
}
