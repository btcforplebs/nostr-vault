package main

import (
	"crypto/rand"
	"errors"

	"golang.org/x/crypto/chacha20poly1305"
	"golang.org/x/crypto/scrypt"
	"golang.org/x/text/unicode/norm"
)

// NIP-49 encryption and decryption, kept out of cshared.go so they build (and
// are tested) without cgo. EncryptNIP49C/DecryptNIP49C do the bech32 and call
// these.

// nip49WriteLogN is the scrypt cost this app writes (NIP-49 suggests 16).
const nip49WriteLogN = 16

// nip49KeySecurityUnknown is the key-security byte we write: 0x02, "client
// does not track this data". It is also the AEAD associated data.
const nip49KeySecurityUnknown = 0x02

// Payload sizes: the standard 91 bytes, and the 90 bytes app builds before
// Dec 2026 wrote (no key-security byte, sealed with no associated data).
// Those are still stored in users' configs and backups, so they must keep
// decrypting.
const (
	nip49StandardLen = 1 + 1 + 16 + 24 + 1 + 48
	nip49LegacyLen   = 1 + 1 + 16 + 24 + 48
)

// nip49MaxLogN caps the scrypt cost read from an ncryptsec. scrypt needs
// 128*r*2^logN bytes, so logN 40 asks for ~1 TB and aborts the process instead
// of failing. NIP-49 writes 16; nothing above 22 (4 GiB) is usable on a phone.
const nip49MaxLogN = 22

var (
	errNIP49Short   = errors.New("nip49: payload too short")
	errNIP49Version = errors.New("nip49: unsupported version")
	errNIP49LogN    = errors.New("nip49: logN out of range")
	errNIP49KeySize = errors.New("nip49: decrypted key is not 32 bytes")
	errNIP49Length  = errors.New("nip49: payload is neither 91 nor 90 bytes")
)

// nip49Password normalizes the password to NFKC, as NIP-49 requires, so the
// same typed password unlocks the key in every app.
func nip49Password(password []byte) []byte {
	return norm.NFKC.Bytes(password)
}

// encryptNIP49Payload seals a 32-byte key into a standard 91-byte NIP-49
// payload: version(1) + logN(1) + salt(16) + nonce(24) + key_security(1) +
// ciphertext(48 = 32+16), with key_security as the associated data.
func encryptNIP49Payload(key, password []byte) ([]byte, error) {
	if len(key) != 32 {
		return nil, errNIP49KeySize
	}
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return nil, err
	}
	nonce := make([]byte, chacha20poly1305.NonceSizeX)
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	return sealNIP49(key, password, nip49WriteLogN, salt, nonce)
}

func sealNIP49(key, password []byte, logN byte, salt, nonce []byte) ([]byte, error) {
	derivedKey, err := scrypt.Key(nip49Password(password), salt, 1<<int(logN), 8, 1, 32)
	if err != nil {
		return nil, err
	}
	aead, err := chacha20poly1305.NewX(derivedKey)
	if err != nil {
		return nil, err
	}
	ad := []byte{nip49KeySecurityUnknown}
	payload := make([]byte, 0, nip49StandardLen)
	payload = append(payload, 0x02, logN)
	payload = append(payload, salt...)
	payload = append(payload, nonce...)
	payload = append(payload, ad...)
	return aead.Seal(payload, nonce, key, ad), nil
}

// decryptNIP49Payload decrypts a version-2 NIP-49 payload: the standard 91
// bytes (key_security byte as associated data, NFKC password), or the 90-byte
// legacy layout this app used to write (no key_security byte, no associated
// data, password as typed).
func decryptNIP49Payload(payload, password []byte) ([]byte, error) {
	if len(payload) < nip49LegacyLen {
		return nil, errNIP49Short
	}
	if payload[0] != 0x02 {
		return nil, errNIP49Version
	}
	var ad, ciphertext, pw []byte
	switch len(payload) {
	case nip49StandardLen:
		ad, ciphertext, pw = payload[42:43], payload[43:], nip49Password(password)
	case nip49LegacyLen:
		ciphertext, pw = payload[42:], password
	default:
		return nil, errNIP49Length
	}

	logN := payload[1]
	if logN < 1 || logN > nip49MaxLogN {
		return nil, errNIP49LogN
	}
	salt := payload[2:18]
	nonce := payload[18:42]

	derivedKey, err := scrypt.Key(pw, salt, 1<<int(logN), 8, 1, 32)
	if err != nil {
		return nil, err
	}
	aead, err := chacha20poly1305.NewX(derivedKey)
	if err != nil {
		return nil, err
	}
	plaintext, err := aead.Open(nil, nonce, ciphertext, ad)
	if err != nil {
		return nil, err
	}
	if len(plaintext) != 32 {
		return nil, errNIP49KeySize
	}
	return plaintext, nil
}
