package main

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip04"
	"github.com/nbd-wtf/go-nostr/nip46"
)

// Tron's #3876 review: a mesh session (mesh=1, NIP-04 replies refused) must
// still get the answer to a sign request it sent over NIP-04 because it was
// over NIP-44's 64 kB limit. Clave answers in the encryption it was asked in.
func TestMeshSessionSignsAnOversizedFollowListOverNIP04(t *testing.T) {
	old := signRecoveryInterval
	signRecoveryInterval = 200 * time.Millisecond
	t.Cleanup(func() { signRecoveryInterval = old })

	userSK := nostr.GeneratePrivateKey() // Clave signs as the user: signer key = user key
	userPK, _ := nostr.GetPublicKey(userSK)
	clientSK := nostr.GeneratePrivateKey()
	clientPK, _ := nostr.GetPublicKey(clientSK)

	// 24133 is ephemeral: the relay keeps the signer's replies in memory so
	// the client's reply fetch (fetchSignReply) can find them.
	rl := khatru.NewRelay()
	var mu sync.Mutex
	var replies []*nostr.Event
	rl.QueryEvents = append(rl.QueryEvents, func(ctx context.Context, f nostr.Filter) (chan *nostr.Event, error) {
		ch := make(chan *nostr.Event, 16)
		mu.Lock()
		for _, r := range replies {
			if f.Matches(r) {
				ch <- r
			}
		}
		mu.Unlock()
		close(ch)
		return ch, nil
	})
	answered := make(chan struct{}, 1)
	rl.OnEphemeralEvent = append(rl.OnEphemeralEvent, func(ctx context.Context, ev *nostr.Event) {
		if ev.Kind != nostr.KindNostrConnect || ev.PubKey != clientPK {
			return
		}
		secret, _ := nip04.ComputeSharedSecret(clientPK, userSK)
		plain, err := nip04.Decrypt(ev.Content, secret)
		if err != nil {
			return
		}
		var req nip46.Request
		if json.Unmarshal([]byte(plain), &req) != nil || req.Method != "sign_event" {
			return
		}
		var e nostr.Event
		json.Unmarshal([]byte(req.Params[0]), &e)
		e.Sign(userSK)
		out, _ := json.Marshal(e)
		body, _ := json.Marshal(nip46.Response{ID: req.ID, Result: string(out)})
		content, _ := nip04.Encrypt(string(body), secret)
		reply := nostr.Event{Kind: nostr.KindNostrConnect, CreatedAt: nostr.Now(), Content: content, Tags: nostr.Tags{{"p", clientPK}}}
		reply.Sign(userSK)
		mu.Lock()
		replies = append(replies, &reply)
		mu.Unlock()
		rl.BroadcastEvent(&reply)
		answered <- struct{}{}
	})
	srv := httptest.NewServer(rl)
	t.Cleanup(srv.Close)
	url := "ws" + strings.TrimPrefix(srv.URL, "http")

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	pool := nostr.NewSimplePool(ctx)
	client := nip46.NewBunker(ctx, clientSK, userPK, []string{url}, pool, func(string) {})
	client.DisableNIP04() // what nip46NewBunker does for a mesh=1 link
	sess := signerReplies{client: client, pool: pool, signer: userPK, relays: []string{url}, clientSK: clientSK}

	big := followList(993, userPK)
	if !signRequestTooBigForNIP44(big) {
		t.Fatal("control: a 993-follow list should go over NIP-04")
	}
	evt := big
	if err := signWithRecovery(ctx, sess, &evt); err != nil {
		t.Fatalf("a mesh session's oversized sign failed: %v", err)
	}
	if err := checkRemoteSigned(big, evt, userPK); err != nil {
		t.Fatalf("returned event is not the signed request: %v", err)
	}

	// The N4 rule still holds for NIP-44 requests: their recovery fetch on a
	// mesh session does not read the NIP-04 reply that is on the relay.
	<-answered
	since := nostr.Timestamp(time.Now().Add(-time.Minute).Unix())
	if got := fetchSignReply(ctx, sess, big, since, false); got != nil {
		t.Fatal("a mesh session's NIP-44 recovery read a NIP-04 reply")
	}
	if got := fetchSignReply(ctx, sess, big, since, true); got == nil {
		t.Fatal("control: the NIP-04 reply is on the relay")
	}
}
