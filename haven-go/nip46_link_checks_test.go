//go:build cshared

package main

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip44"
	"github.com/nbd-wtf/go-nostr/nip46"
)

// Tron's Clave FIPS audit (2026-12-17), NV items N2, N3, N5, N6, end to end
// through nip46Login against a local relay and a scripted signer.

type scriptedSigner struct {
	relayURL string
	signerSK string
	signerPK string
	seen     atomic.Int32 // requests the relay received
}

// newScriptedSigner runs a relay and a signer on it that answers connect
// with connectResult and get_public_key with pubkeyResult ("" = its own key).
func newScriptedSigner(t *testing.T, connectResult, pubkeyResult string) *scriptedSigner {
	t.Helper()
	s := &scriptedSigner{signerSK: nostr.GeneratePrivateKey()}
	s.signerPK, _ = nostr.GetPublicKey(s.signerSK)
	if pubkeyResult == "" {
		pubkeyResult = s.signerPK
	}
	rl := khatru.NewRelay()
	rl.RejectEvent = append(rl.RejectEvent, func(ctx context.Context, ev *nostr.Event) (bool, string) {
		if ev.Kind != nostr.KindNostrConnect || ev.PubKey == s.signerPK {
			return false, ""
		}
		s.seen.Add(1)
		key, err := nip44.GenerateConversationKey(ev.PubKey, s.signerSK)
		if err != nil {
			return false, ""
		}
		plain, err := nip44.Decrypt(ev.Content, key)
		if err != nil {
			return false, ""
		}
		var req nip46.Request
		if json.Unmarshal([]byte(plain), &req) != nil {
			return false, ""
		}
		result := "ack"
		switch req.Method {
		case "connect":
			result = connectResult
		case "get_public_key":
			result = pubkeyResult
		}
		body, _ := json.Marshal(nip46.Response{ID: req.ID, Result: result})
		content, _ := nip44.Encrypt(string(body), key)
		reply := nostr.Event{Kind: nostr.KindNostrConnect, CreatedAt: nostr.Now(), Content: content, Tags: nostr.Tags{{"p", ev.PubKey}}}
		reply.Sign(s.signerSK)
		go func() {
			time.Sleep(50 * time.Millisecond)
			rl.BroadcastEvent(&reply)
		}()
		return false, ""
	})
	srv := httptest.NewServer(rl)
	t.Cleanup(srv.Close)
	s.relayURL = "ws" + strings.TrimPrefix(srv.URL, "http")
	return s
}

func (s *scriptedSigner) link(extra string) string {
	return "bunker://" + s.signerPK + "?relay=" + url.QueryEscape(s.relayURL) + "&secret=s3cret" + extra
}

func resetNIP46ForTest(t *testing.T) {
	nip46Mu.Lock()
	for _, s := range nip46Sessions {
		s.cancel()
	}
	nip46Sessions = map[string]*nip46Session{}
	nip46Active = ""
	nip46Mu.Unlock()
	t.Cleanup(func() {
		nip46Mu.Lock()
		for _, s := range nip46Sessions {
			s.cancel()
		}
		nip46Sessions = map[string]*nip46Session{}
		nip46Active = ""
		nip46Mu.Unlock()
	})
}

func lastNIP46Error() string {
	s, _ := nip46LastError.Load().(string)
	return s
}

func TestNIP46LoginAcceptsAnHonestSigner(t *testing.T) {
	resetNIP46ForTest(t)
	s := newScriptedSigner(t, "s3cret", "")
	if nip46Login(nostr.GeneratePrivateKey(), s.link(""), false) == nil {
		t.Fatalf("honest signer refused: %q", lastNIP46Error())
	}
	nip46Mu.RLock()
	got := nip46Sessions[s.signerPK]
	nip46Mu.RUnlock()
	if got == nil || got.userPubkey != s.signerPK {
		t.Fatalf("session not stored for the signer: %+v", got)
	}
}

// N3: with a secret sent, an answer that is neither "ack" nor the secret fails the login.
func TestNIP46LoginRefusesAWrongConnectAnswer(t *testing.T) {
	resetNIP46ForTest(t)
	s := newScriptedSigner(t, "something-else", "")
	if nip46Login(nostr.GeneratePrivateKey(), s.link(""), false) != nil {
		t.Fatal("a connect answer that is neither ack nor the secret was accepted")
	}
	if e := lastNIP46Error(); !strings.Contains(e, "did not match") {
		t.Fatalf("error = %q", e)
	}
	if len(nip46Sessions) != 0 {
		t.Fatal("a session was stored")
	}
}

// N5: a get_public_key answer that is not a pubkey is refused, no panic.
func TestNIP46LoginRefusesABadPublicKeyAnswer(t *testing.T) {
	for _, answer := range []string{"zz", "abc", strings.Repeat("g", 64)} {
		t.Run(answer, func(t *testing.T) {
			resetNIP46ForTest(t)
			s := newScriptedSigner(t, "ack", answer)
			if nip46Login(nostr.GeneratePrivateKey(), s.link(""), false) != nil {
				t.Fatalf("pubkey answer %q was accepted", answer)
			}
			if e := lastNIP46Error(); !strings.Contains(e, "not a public key") {
				t.Fatalf("error = %q", e)
			}
			if len(nip46Sessions) != 0 {
				t.Fatal("a session was stored")
			}
		})
	}
}

// N6: a link that still has a FIPS part is not dialed at its relay.
func TestNIP46LoginRefusesALeftoverFipsLink(t *testing.T) {
	for _, extra := range []string{"&fips=npub1x", "&fips_addr=1.2.3.4:2121", "&fips_port=x", "&%66ips=npub1x", "&FIPS=npub1x"} {
		t.Run(extra, func(t *testing.T) {
			resetNIP46ForTest(t)
			s := newScriptedSigner(t, "ack", "")
			if nip46Login(nostr.GeneratePrivateKey(), s.link(extra), false) != nil {
				t.Fatal("a FIPS link logged in over its relay")
			}
			if e := lastNIP46Error(); !strings.Contains(e, "broken FIPS") {
				t.Fatalf("error = %q", e)
			}
			time.Sleep(100 * time.Millisecond)
			if n := s.seen.Load(); n != 0 {
				t.Fatalf("the relay was sent %d request(s)", n)
			}
		})
	}
}

// N2: the connect log line names no relay, so no loopback token.
func TestNIP46ConnectLogLineHasNoRelay(t *testing.T) {
	relay := "ws://127.0.0.1:5123/tok-abcdef0123456789"
	line := nip46ConnectLogLine(strings.Repeat("a", 64), []string{relay}, "s3cret", false, 120*time.Second)
	if strings.Contains(line, "tok-") || strings.Contains(line, "127.0.0.1") || strings.Contains(line, "s3cret") {
		t.Fatalf("log line leaks: %q", line)
	}
	if !strings.Contains(line, "1 relay(s)") || !strings.Contains(line, "aaaaaaaa") {
		t.Fatalf("log line lost its facts: %q", line)
	}
}

// N4: mesh=1 (the apps' FIPS path) is the only mark; nip46NewBunker reads it.
func TestNIP46IsMeshLink(t *testing.T) {
	for raw, want := range map[string]bool{"mesh=1": true, "mesh=0": false, "": false, "mesh=true": false} {
		q, _ := url.ParseQuery(raw)
		if got := nip46IsMeshLink(q); got != want {
			t.Errorf("%q: got %v want %v", raw, got, want)
		}
	}
}
