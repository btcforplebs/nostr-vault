package main

import (
	"encoding/hex"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"
	gonip49 "github.com/nbd-wtf/go-nostr/nip49"
)

const testPassword = "throwaway password"

// bench is a signer with one throwaway account open and a clock to move.
type bench struct {
	*testing.T
	s         *signer
	at        time.Time
	dir       string
	key       string
	pubkey    string
	ncryptsec string
	// keepAll leaves unanswered questions open, up to the signer's limit.
	keepAll bool
	// deleted are the events sign sends along with a kind 5.
	deleted []nostr.Event
}

func newBench(t *testing.T) *bench {
	t.Helper()
	b := &bench{T: t, at: time.Unix(1_800_000_000, 0), dir: t.TempDir(), key: nostr.GeneratePrivateKey()}
	b.pubkey, _ = nostr.GetPublicKey(b.key)
	b.ncryptsec = cheapLock(t, b.key, testPassword, 1)
	b.restart()
	return b
}

// cheapLock locks with a cost low enough for a test.
func cheapLock(t *testing.T, key, password string, logN uint8) string {
	t.Helper()
	raw, _ := hex.DecodeString(key)
	s, err := gonip49.EncryptBytes(raw, password, logN, gonip49.ClientDoesNotTrackThisData)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

// restart is the app closed and opened again.
func (b *bench) restart() {
	b.Helper()
	b.s = newSigner(b.dir, func() time.Time { return b.at })
	b.open(nil)
}

func (b *bench) open(more map[string]any) {
	b.Helper()
	req := map[string]any{"op": "open", "ncryptsec": b.ncryptsec, "password": testPassword}
	for k, v := range more {
		req[k] = v
	}
	if r := b.do(req); r.Error != nil || r.Pubkey != b.pubkey {
		b.Fatalf("open: %+v", r.Error)
	}
}

func (b *bench) do(req map[string]any) response {
	b.Helper()
	if req["op"] != "answer" && len(b.s.pending) == maxPending && !b.keepAll {
		clear(b.s.pending)
	}
	line, err := json.Marshal(req)
	if err != nil {
		b.Fatal(err)
	}
	return b.s.handle(line)
}

func (b *bench) sign(kind int, content string, tags ...[]string) response {
	b.Helper()
	if tags == nil {
		tags = [][]string{}
	}
	r := b.do(map[string]any{"op": "sign", "pubkey": b.pubkey, "deleted": b.deleted,
		"event": map[string]any{"kind": kind, "created_at": b.at.Unix(), "content": content, "tags": tags}})
	if r.Event != nil {
		b.checkSigned(r, kind, content, tags)
	}
	return r
}

func (b *bench) checkSigned(r response, kind int, content string, tags [][]string) {
	b.Helper()
	line, _ := json.Marshal(r.Event)
	var ev nostr.Event
	if err := json.Unmarshal(line, &ev); err != nil {
		b.Fatal(err)
	}
	if ok, err := ev.CheckSignature(); !ok || err != nil || !ev.CheckID() || ev.PubKey != b.pubkey {
		b.Fatalf("kind %d: bad signature", kind)
	}
	same, _ := json.Marshal(tags)
	got, _ := json.Marshal(ev.Tags)
	if ev.Kind != kind || ev.Content != content || string(same) != string(got) {
		b.Fatalf("kind %d: the event was changed", kind)
	}
}

func (b *bench) answer(r response, yes bool) response {
	b.Helper()
	if r.Ask == nil {
		b.Fatalf("no question to answer: %+v", r.Error)
	}
	return b.do(map[string]any{"op": "answer", "token": r.Ask.Token, "yes": yes})
}

// yes answers a question and expects the event.
func (b *bench) yes(r response) {
	b.Helper()
	if got := b.answer(r, true); got.Event == nil {
		b.Fatalf("not signed after a yes: %+v", got.Error)
	}
}

// outcome is a response in one word: "signed", "ask:<codes>" or
// "no:<code>".
func outcome(r response) string {
	switch {
	case r.Error != nil:
		return "no:" + r.Error.Code
	case r.Ask != nil:
		codes := []string{}
		for _, w := range r.Ask.Why {
			codes = append(codes, w.Code)
		}
		return "ask:" + strings.Join(codes, ",")
	case r.Event != nil:
		return "signed"
	}
	return "ok"
}

func (b *bench) want(what string, r response, want string) {
	b.Helper()
	if got := outcome(r); got != want {
		b.Errorf("%s: got %s, want %s", what, got, want)
	}
}

func somePubkey(t *testing.T) string {
	t.Helper()
	pub, err := nostr.GetPublicKey(nostr.GeneratePrivateKey())
	if err != nil {
		t.Fatal(err)
	}
	return pub
}

func npub(t *testing.T, pub string) string {
	t.Helper()
	s, err := nip19.EncodePublicKey(pub)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func nsec(t *testing.T, key string) string {
	t.Helper()
	s, err := nip19.EncodePrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	return s
}
