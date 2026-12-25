package main

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"strings"

	"github.com/barrydeen/haven/internal/nip49"
	"github.com/btcsuite/btcd/btcutil/bech32"
	"github.com/decred/dcrd/dcrec/secp256k1/v4"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"
)

// Keys: make, bring in, open, back up, delete. The key files and the keyring
// are the window's; this gets the locked key and the password over the pipe
// and gives a locked key back.

// maxLogN is the highest password cost opened here: 1 GiB of memory for a
// moment. The shared code allows more than a small home box has.
const maxLogN = 20

type account struct {
	key       string // hex
	pubkey    string
	payload   []byte // the locked key it was opened from, to check a typed password
	ncryptsec string
	boxNpub   string
	boxHex    string
	copies    *copies
}

var (
	errNotKey   = errors.New("not a key")
	errPassword = errors.New("wrong password")
	errCost     = errors.New("cost")
)

func keyFailure(err error) *failure {
	switch {
	case errors.Is(err, errPassword):
		return fail("wrong_password", "That password doesn't open this key.")
	case errors.Is(err, errCost):
		return fail("key_cost", "This key asks for more memory than the app will use.")
	}
	return fail("bad_key", "That isn't a key this app can open.")
}

// validKey is a 32-byte secret key's pubkey. 0 and anything past the curve's
// order are no key.
func validKey(key []byte) (string, error) {
	var k secp256k1.ModNScalar
	if len(key) != 32 || k.SetByteSlice(key) || k.IsZero() {
		return "", errNotKey
	}
	pub, err := nostr.GetPublicKey(hex.EncodeToString(key))
	if err != nil {
		return "", errNotKey
	}
	return pub, nil
}

// readNcryptsec is a locked key's payload, with its length, version and
// password cost checked before any work is done for it.
func readNcryptsec(s string) ([]byte, error) {
	s = strings.TrimSpace(s)
	if len(s) > 200 {
		return nil, errNotKey
	}
	hrp, data, err := bech32.DecodeNoLimit(s)
	if err != nil || hrp != "ncryptsec" {
		return nil, errNotKey
	}
	payload, err := bech32.ConvertBits(data, 5, 8, false)
	if err != nil || (len(payload) != nip49.StandardLen && len(payload) != nip49.LegacyLen) || payload[0] != 2 {
		return nil, errNotKey
	}
	if payload[1] < 1 || payload[1] > maxLogN {
		return nil, errCost
	}
	return payload, nil
}

func unlock(payload []byte, password string) (key []byte, pubkey string, err error) {
	if password == "" {
		return nil, "", errPassword
	}
	if key, err = nip49.Decrypt(payload, []byte(password)); err != nil {
		return nil, "", errPassword
	}
	pubkey, err = validKey(key)
	return key, pubkey, err
}

// lock is key locked with password, as a standard ncryptsec. It is opened
// again before it is handed out: this may be the only copy.
func lock(key []byte, password string) (string, error) {
	payload, err := nip49.Encrypt(key, []byte(password))
	if err != nil {
		return "", err
	}
	data, err := bech32.ConvertBits(payload, 8, 5, true)
	if err != nil {
		return "", err
	}
	s, err := bech32.Encode("ncryptsec", data)
	if err != nil {
		return "", err
	}
	back, err := readNcryptsec(s)
	if err != nil {
		return "", err
	}
	got, _, err := unlock(back, password)
	if err != nil || string(got) != string(key) {
		return "", errNotKey
	}
	return s, nil
}

// makeKey makes a new key and locks it. The key is not opened: the window
// saves the locked key first, then opens what it saved.
func (s *signer) makeKey(req request) response {
	if req.Password == "" {
		return response{Error: fail("no_password", "Choose a password first.")}
	}
	key := make([]byte, 32)
	defer clear(key)
	var pubkey string
	for {
		rand.Read(key)
		var err error
		if pubkey, err = validKey(key); err == nil {
			break
		}
	}
	res := lockedResponse(key, pubkey, req.Password)
	if res.Error != nil {
		return res
	}
	// Remembered so its first lists aren't questioned (copies.go). If that
	// can't be written, they are: no reason to fail.
	c := newCopies(s.dir, pubkey)
	c.MadeAt = s.now().Unix()
	_ = c.save()
	nsec, err := nip19.EncodePrivateKey(hex.EncodeToString(key))
	if err != nil {
		return response{Error: fail("internal", "The key couldn't be made.")}
	}
	res.Nsec = nsec // shown once, for "I saved my secret key"
	return res
}

func lockedResponse(key []byte, pubkey, password string) response {
	ncryptsec, err := lock(key, password)
	if err != nil {
		return response{Error: fail("internal", "The key couldn't be locked.")}
	}
	return response{Pubkey: pubkey, Ncryptsec: ncryptsec}
}

// importKey takes an nsec and a new password, or an ncryptsec and its own.
// It doesn't open the account either. Check is the window opening what it
// just saved: the same key, not one brought in.
func (s *signer) importKey(req request) response {
	if req.Password == "" {
		return response{Error: fail("no_password", "Type a password first.")}
	}
	if (req.Nsec == "") == (req.Ncryptsec == "") {
		return response{Error: fail("bad_request", "Give one key.")}
	}
	if req.Nsec != "" {
		key, err := readNsec(req.Nsec)
		if err != nil {
			return response{Error: keyFailure(err)}
		}
		defer clear(key)
		pubkey, err := validKey(key)
		if err != nil {
			return response{Error: keyFailure(err)}
		}
		if no := s.notMadeHere(req, pubkey, key); no != nil {
			return response{Error: no}
		}
		return lockedResponse(key, pubkey, req.Password)
	}
	payload, err := readNcryptsec(req.Ncryptsec)
	if err != nil {
		return response{Error: keyFailure(err)}
	}
	key, pubkey, err := unlock(payload, req.Password)
	if err != nil {
		return response{Error: keyFailure(err)}
	}
	defer clear(key)
	if no := s.notMadeHere(req, pubkey, key); no != nil {
		return response{Error: no}
	}
	if len(payload) == nip49.LegacyLen {
		return lockedResponse(key, pubkey, req.Password) // now in the standard form
	}
	return response{Pubkey: pubkey, Ncryptsec: strings.TrimSpace(req.Ncryptsec)}
}

func (s *signer) notMadeHere(req request, pubkey string, key []byte) *failure {
	if !req.Check && s.broughtIn(pubkey, key) != nil {
		return fail("not_saved", "The key couldn't be saved. Is the disk full?")
	}
	return nil
}

func readNsec(s string) ([]byte, error) {
	hrp, data, err := bech32.Decode(strings.TrimSpace(s))
	if err != nil || hrp != "nsec" {
		return nil, errNotKey
	}
	key, err := bech32.ConvertBits(data, 5, 8, false)
	if err != nil {
		return nil, errNotKey
	}
	return key, nil
}

// open opens a locked key. The account open now stays open unless this works.
func (s *signer) open(req request) response {
	payload, err := readNcryptsec(req.Ncryptsec)
	if err != nil {
		return response{Error: keyFailure(err)}
	}
	a := &account{payload: payload, ncryptsec: strings.TrimSpace(req.Ncryptsec)}
	if req.BoxNpub != "" {
		if no := a.setBox(req.BoxNpub); no != nil {
			return response{Error: no}
		}
	}
	key, pubkey, err := unlock(payload, req.Password)
	if err != nil {
		return response{Error: keyFailure(err)}
	}
	defer clear(key)
	if req.Pubkey != "" && !strings.EqualFold(req.Pubkey, pubkey) {
		return response{Error: fail("wrong_account", "That key is for another account.")}
	}
	s.close()
	a.key, a.pubkey = hex.EncodeToString(key), pubkey
	a.copies = loadCopies(s.dir, pubkey, key)
	s.account = a
	return response{Pubkey: pubkey}
}

func (a *account) setBox(npub string) *failure {
	prefix, v, err := nip19.Decode(npub)
	if err != nil || prefix != "npub" {
		return fail("bad_request", "The box's npub isn't valid.")
	}
	a.boxNpub, a.boxHex = strings.ToLower(npub), v.(string)
	return nil
}

// box names this box's mesh key for the account open now: a key made during
// setup is open before the box has one.
func (s *signer) box(req request) response {
	if no := s.account.setBox(req.BoxNpub); no != nil {
		return response{Error: no}
	}
	return response{OK: true}
}

// close forgets the open key and every open question.
func (s *signer) close() {
	s.account = nil
	clear(s.pending)
}

// export is Back Up. The password is typed each time, even when the keyring
// has it.
func (s *signer) export(req request) response {
	key, _, err := unlock(s.account.payload, req.Password)
	if err != nil {
		return response{Error: keyFailure(err)}
	}
	defer clear(key)
	switch req.As {
	case "ncryptsec":
		return response{Pubkey: s.account.pubkey, Ncryptsec: s.account.ncryptsec}
	case "nsec":
		nsec, err := nip19.EncodePrivateKey(hex.EncodeToString(key))
		if err != nil {
			return response{Error: fail("internal", "The key couldn't be shown.")}
		}
		return response{Pubkey: s.account.pubkey, Nsec: nsec}
	}
	return response{Error: fail("bad_request", "Say which form of the key.")}
}

// delete asks, then forgets the account and the signer's own copies of its
// lists. The window deletes the key file and the keyring entry once this
// says ok. It works for an account that isn't open: a forgotten password
// must not make a key impossible to remove.
func (s *signer) delete(req request) response {
	pubkey := strings.ToLower(req.Pubkey)
	if !nostr.IsValidPublicKey(pubkey) {
		return response{Error: fail("bad_request", "Say which account.")}
	}
	return s.ask([]reason{{Code: "delete_account"}}, func() response {
		if err := removeCopies(s.dir, pubkey); err != nil {
			return response{Error: fail("not_deleted", "The account's files couldn't be deleted.")}
		}
		if s.account != nil && s.account.pubkey == pubkey {
			s.close()
		}
		return response{OK: true, Pubkey: pubkey}
	})
}
