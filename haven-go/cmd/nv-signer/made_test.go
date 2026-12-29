package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// newKey makes a key in b's signer and opens it, as the window does.
func (b *bench) newKey() {
	b.Helper()
	made := b.do(map[string]any{"op": "make", "password": testPassword})
	b.want("make", made, "ok")
	b.pubkey, b.ncryptsec = made.Pubkey, made.Ncryptsec
	b.want("the window's check", b.do(map[string]any{"op": "import", "ncryptsec": b.ncryptsec, "password": testPassword, "check": true}), "ok")
	b.open(nil)
}

// onDisk is what the window reads: when the key was made, 0 when it isn't in
// made.
func (b *bench) onDisk() int64 {
	b.Helper()
	data, err := os.ReadFile(copiesPath(b.dir, b.pubkey))
	if err != nil {
		b.Fatal(err)
	}
	var c copies
	if err := json.Unmarshal(data, &c); err != nil {
		b.Fatal(err)
	}
	if !c.inMade() {
		return 0
	}
	return c.MadeAt
}

func TestMadeEndsWithTheFirstList(t *testing.T) {
	for _, kind := range []int{0, 3, 10002} {
		b := newBench(t)
		b.newKey()
		if b.onDisk() != b.at.Unix() {
			t.Fatal("a key just made isn't in made")
		}
		b.want("a note", b.sign(1, "hi"), "signed")
		b.want("another list", b.sign(10003, "", []string{"e", hash}), "signed")
		if b.onDisk() == 0 {
			t.Error("a note or a bookmark took it out")
		}
		content, tags := "", [][]string{{"p", hash}}
		if kind == 0 {
			content, tags = `{"name":"x"}`, nil
		}
		b.want("the list", b.sign(kind, content, tags...), "signed")
		if b.onDisk() != 0 {
			t.Errorf("still in made after a kind %d", kind)
		}
	}
}

func TestNoSignatureWithoutTheRecord(t *testing.T) {
	b := newBench(t)
	b.newKey()
	c := b.s.account.copies
	good := c.path
	c.path = "/dev/null/nowhere"
	for range 2 { // the second must not take the first for saved
		b.want("disk full", b.sign(3, "", people(0, 30)...), "no:not_saved")
	}
	b.want("disk full, after a yes", b.answer(b.signLater(), true), "no:not_saved")
	b.want("a note needs no record", b.sign(1, "hi"), "signed")
	c.path = good
	if b.onDisk() == 0 {
		t.Error("taken out of made with nothing signed")
	}
	b.want("room again", b.sign(3, "", people(0, 30)...), "signed")
	if b.onDisk() != 0 {
		t.Error("signed, and still in made")
	}
	c.path = "/dev/null/nowhere"
	if r := b.sign(3, "", people(0, 31)...); r.Event == nil || !r.CopyNotSaved {
		t.Error("past made, a full disk stops a save it didn't stop before")
	}
}

// signLater is a list that asks: dated now, after the first hour.
func (b *bench) signLater() response {
	b.at = b.at.Add(2 * newFor)
	defer func() { b.at = b.at.Add(-2 * newFor) }()
	r := b.sign(3, "", people(0, 30)...)
	b.want("later", r, "ask:list_first")
	return r
}

func TestFirstListsDaysLater(t *testing.T) {
	b := newBench(t)
	b.newKey()
	at := b.at
	b.at = b.at.Add(3 * 24 * time.Hour)
	b.want("dated now", b.signAt(3, b.at, "", people(0, 30)...), "ask:list_first")
	b.want("dated when it was made", b.signAt(3, at, "", people(0, 30)...), "ask:list_first")
	old := at.Add(-24 * time.Hour)
	b.want("follows dated before it was made", b.signAt(3, old, "", people(0, 30)...), "signed")
	b.want("relays dated before it was made", b.signAt(10002, old, "", []string{"r", "wss://relay.example"}), "signed")
	b.want("emptied, dated before it was made", b.signAt(3, old, ""), "ask:list_emptied")
}

func TestBroughtInIsNotMadeHere(t *testing.T) {
	b := newBench(t)
	b.want("brought in, dated long ago", b.signAt(3, time.Unix(1, 0), "", people(0, 30)...), "ask:list_first")

	key := func(b *bench) string {
		r := b.do(map[string]any{"op": "export", "pubkey": b.pubkey, "as": "nsec", "password": testPassword})
		if r.Nsec == "" {
			t.Fatal("no key to bring in")
		}
		return r.Nsec
	}
	for name, how := range map[string]func(b *bench) map[string]any{
		"nsec":      func(b *bench) map[string]any { return map[string]any{"nsec": key(b)} },
		"ncryptsec": func(b *bench) map[string]any { return map[string]any{"ncryptsec": b.ncryptsec} },
	} {
		for _, open := range []bool{true, false} {
			b := newBench(t)
			b.newKey()
			req := how(b)
			req["op"], req["password"] = "import", testPassword
			if !open {
				b.do(map[string]any{"op": "close"})
			}
			b.want(name, b.do(req), "ok")
			if b.onDisk() != 0 {
				t.Errorf("%s, open %v: still made here", name, open)
			}
			if !open {
				b.open(nil)
			}
			b.want("its first list is asked about", b.sign(3, "", people(0, 30)...), "ask:list_first")
			b.want("a site", b.answer(b.sign(10003, "", []string{"e", hash}), true), "signed") // saves the file again
			if b.onDisk() != 0 {
				t.Errorf("%s, open %v: made here again after a save", name, open)
			}
		}
	}

	// The mark can't be taken off: the key isn't brought in, or it would be new.
	b = newBench(t)
	b.newKey()
	if err := os.Chmod(b.dir, 0o500); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(b.dir, 0o700)
	if os.WriteFile(filepath.Join(b.dir, "x"), nil, 0o600) == nil {
		t.Skip("root writes anywhere")
	}
	b.want("no room", b.do(map[string]any{"op": "import", "ncryptsec": b.ncryptsec, "password": testPassword}), "no:not_saved")
}

// A key made during setup is open before the box has its mesh key.
func TestBoxNamedLater(t *testing.T) {
	b := newBench(t)
	b.newKey()
	mesh := somePubkey(t)
	lock := func() response {
		return b.do(map[string]any{"op": "encrypt", "pubkey": b.pubkey, "peer": mesh, "scheme": "nip44", "text": "x"})
	}
	b.want("not known yet", lock(), "ok")
	b.want("not an npub", b.do(map[string]any{"op": "box", "pubkey": b.pubkey, "boxNpub": "x"}), "no:bad_request")
	b.want("box", b.do(map[string]any{"op": "box", "pubkey": b.pubkey, "boxNpub": npub(t, mesh)}), "ok")
	b.want("known", lock(), "no:mesh")
}
