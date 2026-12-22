package nip46

import (
	"testing"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip04"
	"github.com/nbd-wtf/go-nostr/nip44"
	"github.com/puzpuzpuz/xsync/v3"
)

// Tron's Clave FIPS audit, N4: replies are taken only from the signer, ids
// are 128-bit, and a mesh client takes no NIP-04 answers.

type auditPair struct {
	clientSK, signerSK, signerPK string
	ck                           [32]byte
	shared                       []byte
}

func newAuditPair(t *testing.T) auditPair {
	t.Helper()
	p := auditPair{clientSK: nostr.GeneratePrivateKey(), signerSK: nostr.GeneratePrivateKey()}
	p.signerPK, _ = nostr.GetPublicKey(p.signerSK)
	p.ck, _ = nip44.GenerateConversationKey(p.signerPK, p.clientSK)
	p.shared, _ = nip04.ComputeSharedSecret(p.signerPK, p.clientSK)
	return p
}

func (p auditPair) client() (*BunkerClient, chan Response) {
	b := &BunkerClient{
		target:        p.signerPK,
		listeners:     xsync.NewMapOf[string, chan Response](),
		expectingAuth: xsync.NewMapOf[string, struct{}](),
		seenReplies:   xsync.NewMapOf[string, struct{}](),
		onAuth:        func(string) {},
	}
	ch := make(chan Response, 1)
	b.listeners.Store("x", ch)
	return b, ch
}

func signed(t *testing.T, sk, content string) *nostr.Event {
	t.Helper()
	e := &nostr.Event{Kind: nostr.KindNostrConnect, CreatedAt: nostr.Now(), Content: content}
	if err := e.Sign(sk); err != nil {
		t.Fatal(err)
	}
	return e
}

func got(ch chan Response) (Response, bool) {
	select {
	case r := <-ch:
		return r, true
	default:
		return Response{}, false
	}
}

func TestReplyFromAnotherKeyIsDropped(t *testing.T) {
	p := newAuditPair(t)
	b, ch := p.client()
	// A captured answer, its ciphertext re-signed by someone else's key: it
	// decrypts with the real conversation key, but it is not the signer's.
	content, _ := nip44.Encrypt(`{"id":"x","result":"forged"}`, p.ck)
	b.handleReply(signed(t, nostr.GeneratePrivateKey(), content), p.shared, p.ck)
	if r, ok := got(ch); ok {
		t.Fatalf("a reply not signed by the signer was taken: %+v", r)
	}
	b.handleReply(signed(t, p.signerSK, content), p.shared, p.ck)
	if r, ok := got(ch); !ok || r.Result != "forged" {
		t.Fatalf("the signer's own reply was not taken: %+v %v", r, ok)
	}
}

func TestNoNIP04DropsNIP04Reply(t *testing.T) {
	p := newAuditPair(t)
	content, _ := nip04.Encrypt(`{"id":"x","result":"ok"}`, p.shared)

	b, ch := p.client()
	b.handleReply(signed(t, p.signerSK, content), p.shared, p.ck)
	if _, ok := got(ch); !ok {
		t.Fatal("a relay client still takes the signer's NIP-04 reply")
	}

	b, ch = p.client()
	b.DisableNIP04()
	b.handleReply(signed(t, p.signerSK, content), p.shared, p.ck)
	if r, ok := got(ch); ok {
		t.Fatalf("a mesh client took a NIP-04 reply: %+v", r)
	}
	nip44Content, _ := nip44.Encrypt(`{"id":"x","result":"ok"}`, p.ck)
	b.handleReply(signed(t, p.signerSK, nip44Content), p.shared, p.ck)
	if _, ok := got(ch); !ok {
		t.Fatal("a mesh client dropped a NIP-44 reply")
	}
}

func TestIDPrefixIs128Bits(t *testing.T) {
	seen := map[string]bool{}
	for i := 0; i < 64; i++ {
		p := newIDPrefix()
		if len(p) != len("gn-")+32 {
			t.Fatalf("prefix %q is not gn- + 32 hex chars", p)
		}
		if seen[p] {
			t.Fatalf("prefix %q repeated", p)
		}
		seen[p] = true
	}
}
