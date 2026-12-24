package main

import (
	"bytes"
	"encoding/hex"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/barrydeen/haven/internal/nip49"
	"github.com/btcsuite/btcd/btcutil/bech32"
	"github.com/nbd-wtf/go-nostr"
	"golang.org/x/crypto/chacha20poly1305"
	"golang.org/x/crypto/scrypt"
)

func encodeLocked(t *testing.T, payload []byte) string {
	t.Helper()
	data, err := bech32.ConvertBits(payload, 8, 5, true)
	if err != nil {
		t.Fatal(err)
	}
	s, err := bech32.Encode("ncryptsec", data)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func decodeLocked(t *testing.T, s string) []byte {
	t.Helper()
	_, data, err := bech32.DecodeNoLimit(s)
	if err != nil {
		t.Fatal(err)
	}
	payload, err := bech32.ConvertBits(data, 5, 8, false)
	if err != nil {
		t.Fatal(err)
	}
	return payload
}

// oldLock is the 90-byte form our apps wrote before December 2026.
func oldLock(t *testing.T, key, password string) []byte {
	t.Helper()
	raw, _ := hex.DecodeString(key)
	head := append([]byte{2, 1}, bytes.Repeat([]byte{7}, 16+24)...)
	dk, err := scrypt.Key([]byte(password), head[2:18], 2, 8, 1, 32)
	if err != nil {
		t.Fatal(err)
	}
	aead, err := chacha20poly1305.NewX(dk)
	if err != nil {
		t.Fatal(err)
	}
	return aead.Seal(head, head[18:42], raw, nil)
}

func TestLockedKeyLengths(t *testing.T) {
	b := newBench(t)
	good, old := decodeLocked(t, b.ncryptsec), oldLock(t, b.key, testPassword)
	for _, c := range []struct {
		payload []byte
		want    string
	}{
		{old[:89], "no:bad_key"}, {old, "ok"}, {good, "ok"}, {append(bytes.Clone(good), 0), "no:bad_key"}, {good[:90], "no:wrong_password"}, {nil, "no:bad_key"},
	} {
		s := encodeLocked(t, c.payload)
		for _, op := range []string{"open", "import"} {
			r := b.do(map[string]any{"op": op, "ncryptsec": s, "password": testPassword})
			if got := outcome(r); got != c.want || (r.Error == nil && r.Pubkey != b.pubkey) {
				t.Errorf("%s with %d bytes: %s, want %s", op, len(c.payload), got, c.want)
			}
			if op == "import" && r.Error == nil && len(decodeLocked(t, r.Ncryptsec)) != nip49.StandardLen {
				t.Errorf("import of %d bytes didn't come back in the standard form", len(c.payload))
			}
		}
	}
	wrong := bytes.Clone(good)
	wrong[0] = 1
	b.want("another version", b.do(map[string]any{"op": "open", "ncryptsec": encodeLocked(t, wrong), "password": testPassword}), "no:bad_key")
	b.want("not a locked key", b.do(map[string]any{"op": "open", "ncryptsec": npub(t, b.pubkey), "password": testPassword}), "no:bad_key")
}

func TestLockedKeyCost(t *testing.T) {
	b := newBench(t)
	for _, logN := range []byte{0, 21, 22, 40, 255} {
		p := decodeLocked(t, b.ncryptsec)
		p[1] = logN
		start := time.Now()
		b.want("cost "+hex.EncodeToString([]byte{logN}), b.do(map[string]any{"op": "open", "ncryptsec": encodeLocked(t, p), "password": testPassword}), "no:key_cost")
		if took := time.Since(start); took > time.Second {
			t.Errorf("cost %d was worked on for %s", logN, took)
		}
	}
	b.want("cost 1", b.do(map[string]any{"op": "open", "ncryptsec": b.ncryptsec, "password": testPassword}), "ok")
	if testing.Short() {
		t.Skip("cost 20 needs 1 GiB")
	}
	b.want("cost 20", b.do(map[string]any{"op": "open", "ncryptsec": cheapLock(t, b.key, testPassword, 20), "password": testPassword}), "ok")
}

func TestPasswords(t *testing.T) {
	b := newBench(t)
	for _, pw := range []string{"", "wrong", testPassword + " ", strings.ToUpper(testPassword)} {
		b.want("password "+pw, b.do(map[string]any{"op": "open", "ncryptsec": b.ncryptsec, "password": pw}), "no:wrong_password")
	}
	b.want("the open account stays open", b.sign(1, "hi"), "signed")

	// é and Å as one letter, and as a letter and its accent.
	one, two := "caf\u00e9 \u00c5", "cafe\u0301 A\u030a"
	for lockWith, openWith := range map[string]string{one: two, two: one} {
		r := b.do(map[string]any{"op": "import", "nsec": nsec(t, b.key), "password": lockWith})
		b.want("import", r, "ok")
		b.want("the other way to type it", b.do(map[string]any{"op": "open", "ncryptsec": r.Ncryptsec, "password": openWith}), "ok")
		b.want("without the accent", b.do(map[string]any{"op": "open", "ncryptsec": r.Ncryptsec, "password": "cafe A"}), "no:wrong_password")
	}
}

func TestMakeOpenUseExportDelete(t *testing.T) {
	b := newBench(t)
	b.want("no password", b.do(map[string]any{"op": "make"}), "no:no_password")
	made := b.do(map[string]any{"op": "make", "password": testPassword})
	b.want("make", made, "ok")
	if st := b.do(map[string]any{"op": "status"}); st.Pubkey != b.pubkey {
		t.Error("make changed the open account")
	}
	b.want("another account's key", b.do(map[string]any{"op": "open", "ncryptsec": made.Ncryptsec, "password": testPassword, "pubkey": b.pubkey}), "no:wrong_account")
	b.want("open", b.do(map[string]any{"op": "open", "ncryptsec": made.Ncryptsec, "password": testPassword, "pubkey": made.Pubkey}), "ok")
	b.want("the account before", b.sign(1, "hi"), "no:wrong_account")
	b.pubkey = made.Pubkey

	// A new account's first lists, as net/new-account.js makes them.
	b.want("relays", b.sign(10002, "", []string{"r", "wss://relay.example"}), "signed")
	b.want("follows", b.sign(3, "", people(0, 30)...), "signed")
	b.want("follows emptied", b.sign(3, ""), "ask:list_emptied")
	b.at = b.at.Add(newFor)
	b.want("a first list later", b.sign(10003, "", []string{"e", hash}), "ask:list_first")

	b.want("wrong password", b.do(map[string]any{"op": "export", "pubkey": b.pubkey, "as": "nsec", "password": "x"}), "no:wrong_password")
	b.want("no password", b.do(map[string]any{"op": "export", "pubkey": b.pubkey, "as": "nsec"}), "no:wrong_password")
	if r := b.do(map[string]any{"op": "export", "pubkey": b.pubkey, "as": "nsec", "password": testPassword}); r.Nsec == "" || r.Nsec != made.Nsec {
		t.Error("export gave another key")
	}
	if r := b.do(map[string]any{"op": "export", "pubkey": b.pubkey, "as": "ncryptsec", "password": testPassword}); r.Ncryptsec != made.Ncryptsec {
		t.Error("export gave another locked key")
	}

	ask := b.do(map[string]any{"op": "delete", "pubkey": b.pubkey})
	b.want("delete", ask, "ask:delete_account")
	b.want("no", b.answer(ask, false), "no:declined")
	b.want("still here", b.sign(1, "hi"), "signed")
	b.want("yes", b.answer(b.do(map[string]any{"op": "delete", "pubkey": b.pubkey}), true), "ok")
	b.want("gone", b.sign(1, "hi"), "no:not_open")
	if left, _ := os.ReadDir(b.dir); len(left) != 0 {
		t.Errorf("left behind: %v", left)
	}
	b.want("delete one that isn't open", b.answer(b.do(map[string]any{"op": "delete", "pubkey": somePubkey(t)}), true), "ok")
}

func TestKeysThatAreNoKeys(t *testing.T) {
	b := newBench(t)
	for _, k := range []string{strings.Repeat("0", 64), "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141", strings.Repeat("f", 64)} {
		b.want(k, b.do(map[string]any{"op": "import", "nsec": nsec(t, k), "password": "x"}), "no:bad_key")
		b.want(k, b.do(map[string]any{"op": "open", "ncryptsec": cheapLock(t, k, "x", 1), "password": "x"}), "no:bad_key")
	}
	b.want("hex", b.do(map[string]any{"op": "import", "nsec": b.key, "password": "x"}), "no:bad_key")
	b.want("both", b.do(map[string]any{"op": "import", "nsec": nsec(t, b.key), "ncryptsec": b.ncryptsec, "password": "x"}), "no:bad_request")
	b.want("neither", b.do(map[string]any{"op": "import", "password": "x"}), "no:bad_request")
}

func TestQuestions(t *testing.T) {
	b := newBench(t)
	r := b.sign(62, "", []string{"relay", "ALL_RELAYS"})
	b.yes(r)
	b.want("a token twice", b.answer(r, true), "no:no_question")
	b.want("a made-up token", b.do(map[string]any{"op": "answer", "token": "x", "yes": true}), "no:no_question")
	b.want("an empty token", b.do(map[string]any{"op": "answer", "yes": true}), "no:no_question")
	r = b.sign(62, "")
	b.at = b.at.Add(questionLife)
	b.want("too late", b.answer(r, true), "no:no_question")
	r = b.sign(62, "")
	b.open(nil)
	b.want("account opened again", b.answer(r, true), "no:no_question")
	b.keepAll = true
	for range maxPending {
		b.want("question", b.sign(62, ""), "ask:erase_account")
	}
	b.want("too many", b.sign(62, ""), "no:too_many_questions")
	b.want("everyday things go on", b.sign(1, "hi"), "signed")
	if s := shown("a\u202eb\n\u200bc" + strings.Repeat("x", 200)); s != "abc"+strings.Repeat("x", 117)+"…" {
		t.Errorf("shown: %q", s)
	}
}

func TestMessages(t *testing.T) {
	b := newBench(t)
	friendKey := nostr.GeneratePrivateKey()
	friend, _ := nostr.GetPublicKey(friendKey)
	other := &bench{T: t, at: b.at, dir: b.dir, key: friendKey, pubkey: friend, ncryptsec: cheapLock(t, friendKey, testPassword, 1)}
	other.restart()
	for _, scheme := range []string{"nip44", "nip04"} {
		sent := b.do(map[string]any{"op": "encrypt", "pubkey": b.pubkey, "peer": friend, "scheme": scheme, "text": "hello é 😀"})
		b.want(scheme, sent, "ok")
		got := other.do(map[string]any{"op": "decrypt", "pubkey": friend, "peer": b.pubkey, "scheme": scheme, "text": *sent.Text})
		if got.Text == nil || *got.Text != "hello é 😀" {
			t.Errorf("%s: %+v", scheme, got.Error)
		}
		for _, bad := range []string{"", "x", "AAAA?iv=AAAA", "?iv=", strings.Repeat("A", 200), (*sent.Text)[:len(*sent.Text)-4]} {
			b.want(scheme+" damaged", other.do(map[string]any{"op": "decrypt", "pubkey": friend, "peer": b.pubkey, "scheme": scheme, "text": bad}), "no:not_opened")
		}
	}
	b.want("no such scheme", b.do(map[string]any{"op": "encrypt", "pubkey": b.pubkey, "peer": friend, "scheme": "x", "text": "x"}), "no:not_locked")
	b.want("no such person", b.do(map[string]any{"op": "encrypt", "pubkey": b.pubkey, "peer": "xyz", "scheme": "nip44", "text": "x"}), "no:bad_request")
}
