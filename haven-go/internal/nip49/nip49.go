// Package nip49 locks and opens a Nostr secret key with a password (NIP-49).
// The apps' EncryptNIP49C and DecryptNIP49C (cshared.go) and the Linux app's
// nv-signer share it. It works on the payload: callers do the bech32.
package nip49

import (
	"crypto/rand"
	"errors"

	"golang.org/x/crypto/chacha20poly1305"
	"golang.org/x/crypto/scrypt"
	"golang.org/x/text/unicode/norm"
)

// WriteLogN is the scrypt cost this app writes (NIP-49 suggests 16).
const WriteLogN = 16

// keySecurityUnknown is the key-security byte we write: 0x02, "client
// does not track this data". It is also the AEAD associated data.
const keySecurityUnknown = 0x02

// Payload sizes: the standard 91 bytes, and the 90 bytes app builds before
// Dec 2026 wrote (no key-security byte, sealed with no associated data).
// Those are still stored in users' configs and backups, so they must keep
// decrypting.
const (
	StandardLen = 1 + 1 + 16 + 24 + 1 + 48
	LegacyLen   = 1 + 1 + 16 + 24 + 48
)

// MaxLogN caps the scrypt cost read from an ncryptsec. scrypt needs
// 128*r*2^logN bytes, so logN 40 asks for ~1 TB and aborts the process instead
// of failing. NIP-49 writes 16; nothing above 22 (4 GiB) is usable on a phone.
const MaxLogN = 22

var (
	ErrShort   = errors.New("nip49: payload too short")
	ErrVersion = errors.New("nip49: unsupported version")
	ErrLogN    = errors.New("nip49: logN out of range")
	ErrKeySize = errors.New("nip49: decrypted key is not 32 bytes")
	ErrLength  = errors.New("nip49: payload is neither 91 nor 90 bytes")
)

// normalPassword normalizes the password to NFKC, as NIP-49 requires, so the
// same typed password unlocks the key in every app.
func normalPassword(password []byte) []byte {
	return norm.NFKC.Bytes(password)
}

// Encrypt seals a 32-byte key into a standard 91-byte NIP-49
// payload: version(1) + logN(1) + salt(16) + nonce(24) + key_security(1) +
// ciphertext(48 = 32+16), with key_security as the associated data.
func Encrypt(key, password []byte) ([]byte, error) {
	if len(key) != 32 {
		return nil, ErrKeySize
	}
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return nil, err
	}
	nonce := make([]byte, chacha20poly1305.NonceSizeX)
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	return seal(key, password, WriteLogN, salt, nonce)
}

func seal(key, password []byte, logN byte, salt, nonce []byte) ([]byte, error) {
	derivedKey, err := scrypt.Key(normalPassword(password), salt, 1<<int(logN), 8, 1, 32)
	if err != nil {
		return nil, err
	}
	aead, err := chacha20poly1305.NewX(derivedKey)
	if err != nil {
		return nil, err
	}
	ad := []byte{keySecurityUnknown}
	payload := make([]byte, 0, StandardLen)
	payload = append(payload, 0x02, logN)
	payload = append(payload, salt...)
	payload = append(payload, nonce...)
	payload = append(payload, ad...)
	return aead.Seal(payload, nonce, key, ad), nil
}

// Decrypt decrypts a version-2 NIP-49 payload: the standard 91
// bytes (key_security byte as associated data, NFKC password), or the 90-byte
// legacy layout this app used to write (no key_security byte, no associated
// data, password as typed).
func Decrypt(payload, password []byte) ([]byte, error) {
	if len(payload) < LegacyLen {
		return nil, ErrShort
	}
	if payload[0] != 0x02 {
		return nil, ErrVersion
	}
	var ad, ciphertext, pw []byte
	switch len(payload) {
	case StandardLen:
		ad, ciphertext, pw = payload[42:43], payload[43:], normalPassword(password)
	case LegacyLen:
		ciphertext, pw = payload[42:], password
	default:
		return nil, ErrLength
	}

	logN := payload[1]
	if logN < 1 || logN > MaxLogN {
		return nil, ErrLogN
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
		return nil, ErrKeySize
	}
	return plaintext, nil
}
