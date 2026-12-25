// Package releasetest is a release, its image and a bunker on 127.0.0.1, with
// a key made for the test. Only tests use it.
package releasetest

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"testing"

	"github.com/fiatjaf/khatru"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip44"
	"github.com/nbd-wtf/go-nostr/nip46"
)

const (
	Tag     = "v3.5.4-linux"
	Version = "3.5.4+10050"
	Deb     = "nostr-vault_3.5.4+10050_arm64.deb"
)

func Sum(b []byte) string { h := sha256.Sum256(b); return hex.EncodeToString(h[:]) }

// Release is GitHub and the image registry. API, Files and Registry are where
// a linuxrelease.Source or the vault's own check finds them.
type Release struct {
	API, Files, Registry string

	mu         sync.Mutex
	Assets     map[string][]byte // what is served, by name
	Sums       map[string]string // as the build made them
	Index      []byte
	Notes      string
	Draft, Pre bool
}

func NewRelease(t testing.TB) *Release {
	t.Helper()
	r := &Release{Assets: map[string][]byte{}, Sums: map[string]string{}}
	for _, n := range []string{"nostr-vault_" + Version + "_amd64.deb", Deb,
		"nostr-vault-" + Version + "-1.x86_64.rpm", "nostr-vault-" + Version + "-1.aarch64.rpm",
		"nostr-vault-" + Version + "-1-x86_64.pkg.tar.zst", "nostr-vault-" + Version + "-1-aarch64.pkg.tar.zst",
		"nostr-vault-3.5.4_p10050-r0.x86_64.apk", "nostr-vault-3.5.4_p10050-r0.aarch64.apk",
		"nostr-vault-" + Version + "-x86_64.flatpak", "nostr-vault-" + Version + "-aarch64.flatpak"} {
		r.Assets[n] = []byte("the package " + n)
		r.Sums[n] = Sum(r.Assets[n])
	}
	r.Assets["SHA256SUMS"], r.Assets["nostr-vault-linux.json"] = []byte("sums"), []byte("{}")
	r.Index = []byte(`{"manifests":[{"platform":{"os":"linux","architecture":"amd64"}},{"platform":{"os":"linux","architecture":"arm64"}}]}`)
	r.Notes = "Fixes\n```\nghcr.io/btcforplebs/nostr-vault-linux:3.5.4-linux@sha256:" + Sum(r.Index) + "\n```\n"
	srv := httptest.NewServer(http.HandlerFunc(r.serve))
	t.Cleanup(srv.Close)
	r.API, r.Files, r.Registry = srv.URL+"/api", srv.URL+"/files/", srv.URL
	return r
}

func (r *Release) serve(w http.ResponseWriter, q *http.Request) {
	r.mu.Lock()
	defer r.mu.Unlock()
	type asset struct {
		Name   string `json:"name"`
		Size   int    `json:"size"`
		Digest string `json:"digest"`
	}
	rel := map[string]any{"tag_name": Tag, "draft": r.Draft, "prerelease": r.Pre, "body": r.Notes}
	var assets []asset
	for n, b := range r.Assets {
		assets = append(assets, asset{n, len(b), "sha256:" + Sum(b)})
	}
	rel["assets"] = assets
	name, isFile := strings.CutPrefix(q.URL.Path, "/files/"+Tag+"/")
	switch b, ok := r.Assets[name]; {
	case isFile && ok:
		w.Write(b)
	case q.URL.Path == "/api":
		json.NewEncoder(w).Encode([]any{rel})
	case q.URL.Path == "/api/tags/"+Tag:
		json.NewEncoder(w).Encode(rel)
	case q.URL.Path == "/token":
		fmt.Fprint(w, `{"token":"t"}`)
	case q.URL.Path == "/v2/btcforplebs/nostr-vault-linux/manifests/3.5.4-linux":
		w.Write(r.Index)
	default:
		w.WriteHeader(http.StatusNotFound)
	}
}

// Set puts up a file, or takes it down when b is nil.
func (r *Release) Set(name string, b []byte) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if b == nil {
		delete(r.Assets, name)
		return
	}
	r.Assets[name] = b
}

// ErrSilent makes the bunker not answer at all.
var ErrSilent = errors.New("silent")

// Bunker signs with a key made for the test. The key it talks with is
// another one, as many signers have it.
type Bunker struct {
	Key, Link, Secret string
	secretKey         string
	// Before, if set, may answer a request instead of the bunker (ok = true).
	Before func(req nip46.Request) (res string, err error, ok bool)

	mu      sync.Mutex
	asked   []string
	clients map[string]bool
}

// Asked is every method the bunker was asked for, in order.
func (b *Bunker) Asked() []string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return append([]string(nil), b.asked...)
}

// Clients counts the client keys that spoke to it.
func (b *Bunker) Clients() int {
	b.mu.Lock()
	defer b.mu.Unlock()
	return len(b.clients)
}

func NewBunker(t testing.TB) *Bunker {
	t.Helper()
	srv := httptest.NewServer(khatru.NewRelay())
	relay := strings.Replace(srv.URL, "http", "ws", 1)
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(func() { cancel(); srv.CloseClientConnections(); srv.Close() })

	talk := nostr.GeneratePrivateKey()
	talkPub, _ := nostr.GetPublicKey(talk)
	b := &Bunker{secretKey: nostr.GeneratePrivateKey(), Secret: nostr.GeneratePrivateKey()[:16], clients: map[string]bool{}}
	b.Key, _ = nostr.GetPublicKey(b.secretKey)
	b.Link = "bunker://" + talkPub + "?relay=" + url.QueryEscape(relay) + "&secret=" + b.Secret
	conn, err := nostr.RelayConnect(ctx, relay)
	if err != nil {
		t.Fatal(err)
	}
	sub, err := conn.Subscribe(ctx, nostr.Filters{{Kinds: []int{nostr.KindNostrConnect}, Tags: nostr.TagMap{"p": {talkPub}}}})
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		for ev := range sub.Events {
			ck, err := nip44.GenerateConversationKey(ev.PubKey, talk)
			if err != nil {
				continue
			}
			s := nip46.Session{PublicKey: talkPub, ConversationKey: ck}
			req, err := s.ParseRequest(ev)
			if err != nil {
				continue
			}
			b.mu.Lock()
			b.asked = append(b.asked, req.Method)
			b.clients[ev.PubKey] = true
			b.mu.Unlock()
			res, err := b.answer(req)
			if errors.Is(err, ErrSilent) {
				continue
			}
			_, out, err := s.MakeResponse(req.ID, ev.PubKey, res, err)
			if err == nil && out.Sign(talk) == nil {
				conn.Publish(ctx, out)
			}
		}
	}()
	return b
}

func (b *Bunker) answer(req nip46.Request) (string, error) {
	if b.Before != nil {
		if res, err, ok := b.Before(req); ok {
			return res, err
		}
	}
	switch req.Method {
	case "connect":
		if len(req.Params) < 2 || req.Params[1] != b.Secret {
			return "", errors.New("wrong secret")
		}
		return "ack", nil
	case "get_public_key":
		return b.Key, nil
	case "sign_event":
		return b.Sign(req.Params[0], nil), nil
	}
	return "", errors.New("unknown method")
}

// Sign signs the event in ask, after change if there is one.
func (b *Bunker) Sign(ask string, change func(*nostr.Event)) string {
	var ev nostr.Event
	if err := json.Unmarshal([]byte(ask), &ev); err != nil {
		return ""
	}
	if change != nil {
		change(&ev)
	}
	ev.Sign(b.secretKey)
	out, _ := json.Marshal(ev)
	return string(out)
}
