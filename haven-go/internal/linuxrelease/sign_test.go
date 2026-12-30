package linuxrelease_test

import (
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	. "github.com/barrydeen/haven/internal/linuxrelease"
	"github.com/barrydeen/haven/internal/linuxrelease/releasetest"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip46"
)

func source(r *releasetest.Release) Source {
	return Source{API: r.API, Files: r.Files, Registry: r.Registry, Say: func(string, ...any) {}}
}

func asker(wait time.Duration) Asker {
	return Asker{Wait: wait, Say: func(string) {}, OnAuth: func(string) {}}
}

func made(t *testing.T) List {
	t.Helper()
	r := releasetest.NewRelease(t)
	l, err := source(r).Make(t.Context(), releasetest.Tag, "Two fixes", r.Sums, nil)
	if err != nil {
		t.Fatal(err)
	}
	return l
}

func linkOf(t *testing.T, b *releasetest.Bunker) Link {
	t.Helper()
	l, err := ParseLink(b.Link + "\n")
	if err != nil {
		t.Fatal(err)
	}
	return l
}

func TestOneSignature(t *testing.T) {
	list, b := made(t), releasetest.NewBunker(t)
	raw, err := asker(60*time.Second).Sign(t.Context(), linkOf(t, b), b.Key, list)
	if err != nil {
		t.Fatal(err)
	}
	if got, err := Verify(raw, b.Key, releasetest.Tag); err != nil || got.Notes != "Two fixes" || len(got.Files) != 10 || got.Image == "" {
		t.Fatalf("%+v %v", got, err)
	}
	if asked := b.Asked(); !slices.Equal(asked, []string{"connect", "get_public_key", "sign_event"}) {
		t.Fatalf("asked %v", asked)
	}
	// A second run talks with a new key: none was kept.
	if _, err := asker(60*time.Second).Sign(t.Context(), linkOf(t, b), b.Key, list); err != nil || b.Clients() != 2 {
		t.Fatalf("%v, %d client keys", err, b.Clients())
	}
	other, _ := nostr.GetPublicKey(nostr.GeneratePrivateKey())
	if _, err := Verify(raw, other, releasetest.Tag); err == nil {
		t.Fatal("took another key's signature")
	}
	if _, err := Verify(raw, b.Key, "v3.5.5-linux"); err == nil {
		t.Fatal("took it for another release")
	}
	if _, err := Verify([]byte(strings.Replace(string(raw), "Two fixes", "Six fixes", 1)), b.Key, releasetest.Tag); err == nil {
		t.Fatal("took changed notes")
	}
}

// Every answer but the right one is an error, and no file.
func TestRefusedAnswers(t *testing.T) {
	list, other := made(t), releasetest.NewBunker(t)
	sign := func(res func(b *releasetest.Bunker, ask string) (string, error)) func(*releasetest.Bunker) {
		return func(b *releasetest.Bunker) {
			b.Before = func(req nip46.Request) (string, error, bool) {
				if req.Method != "sign_event" {
					return "", nil, false
				}
				s, err := res(b, req.Params[0])
				return s, err, true
			}
		}
	}
	changed := func(f func(*nostr.Event)) func(*releasetest.Bunker) {
		return sign(func(b *releasetest.Bunker, ask string) (string, error) { return b.Sign(ask, f), nil })
	}
	field := func(name string, v any) func(*releasetest.Bunker) {
		return sign(func(b *releasetest.Bunker, ask string) (string, error) {
			var m map[string]any
			json.Unmarshal([]byte(b.Sign(ask, nil)), &m)
			m[name] = v
			out, _ := json.Marshal(m)
			return string(out), nil
		})
	}
	for name, c := range map[string]struct {
		break_ func(*releasetest.Bunker)
		says   string
		signed bool // the request for a signature went out
	}{
		"another key is open": {func(b *releasetest.Bunker) { b.Key = other.Key }, "wrong key", false},
		"says our key, signs with another": {sign(func(_ *releasetest.Bunker, ask string) (string, error) {
			return other.Sign(ask, nil), nil
		}), "another key", true},
		"another key's signature under our pubkey": {sign(func(b *releasetest.Bunker, ask string) (string, error) {
			var ev nostr.Event
			json.Unmarshal([]byte(other.Sign(ask, nil)), &ev)
			ev.PubKey = b.Key
			ev.ID = ev.GetID()
			out, _ := json.Marshal(ev)
			return string(out), nil
		}), "signature", true},
		"other content":   {changed(func(e *nostr.Event) { e.Content = strings.Replace(e.Content, "Two", "Six", 1) }), "not the event", true},
		"another kind":    {changed(func(e *nostr.Event) { e.Kind = 1 }), "not the event", true},
		"another time":    {changed(func(e *nostr.Event) { e.CreatedAt++ }), "not the event", true},
		"a tag more":      {changed(func(e *nostr.Event) { e.Tags = append(e.Tags, nostr.Tag{"client", "x"}) }), "not the event", true},
		"another id":      {field("id", strings.Repeat("a", 64)), "id", true},
		"no signature":    {field("sig", ""), "signature", true},
		"a made-up one":   {field("sig", strings.Repeat("a", 128)), "signature", true},
		"not an event":    {sign(func(*releasetest.Bunker, string) (string, error) { return "ok", nil }), "not an event", true},
		"an empty answer": {sign(func(*releasetest.Bunker, string) (string, error) { return "", nil }), "no answer in", true},
		"refused":         {sign(func(*releasetest.Bunker, string) (string, error) { return "", errors.New("user rejected") }), "said no: user rejected", true},
		"never answered":  {sign(func(*releasetest.Bunker, string) (string, error) { return "", releasetest.ErrSilent }), "no answer in", true},
		"connect refused": {func(b *releasetest.Bunker) { b.Secret = "used up" }, "said no", false},
		"echoes our words": {func(b *releasetest.Bunker) {
			b.Before = func(req nip46.Request) (string, error, bool) {
				return "", errors.New("\x1b[2Jbad secret " + req.Params[1]), true
			}
		}, "said no: [2Jbad secret …", false},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			b := releasetest.NewBunker(t)
			link, key, secret := linkOf(t, b), b.Key, b.Secret
			c.break_(b)
			wait := 60 * time.Second // a busy machine is not a silent signer
			if c.says == "no answer in" {
				wait = 3 * time.Second
			}
			raw, err := asker(wait).Sign(t.Context(), link, key, list)
			if err == nil || raw != nil || !strings.Contains(err.Error(), c.says) {
				t.Fatalf("%q, %v; want an error with %q", raw, err, c.says)
			}
			if strings.Contains(err.Error(), secret) || strings.Contains(err.Error(), "bunker://") {
				t.Fatalf("the error holds the link: %v", err)
			}
			n := 0
			for _, m := range b.Asked() {
				if m == "sign_event" {
					n++
				}
			}
			if n > 1 || (n == 1) != c.signed {
				t.Fatalf("asked for %d signatures", n)
			}
		})
	}
}

func TestParseLink(t *testing.T) {
	pk := strings.Repeat("a", 63)
	for _, s := range []string{"", "nsec1secretwords", "ncryptsec1secretwords", nostr.GeneratePrivateKey(), "https://secretwords", "bunker://secretwords?relay=wss://r",
		"bunker://" + pk + "%zz?secret=secretwords", "nostrconnect://secretwords"} {
		if _, err := ParseLink(s); err == nil || s != "" && strings.Contains(err.Error(), s) || strings.Contains(err.Error(), "secretwords") {
			t.Errorf("%q: %v", s, err)
		}
	}
	key, _ := nostr.GetPublicKey(nostr.GeneratePrivateKey())
	for _, q := range []string{"", "?secret=secretwords", "?relay=https://r&secret=secretwords", "?relay=wss://&secret=secretwords", "?relay=wss://r&secret=%zzsecretwords"} {
		if _, err := ParseLink("bunker://" + key + q); err == nil || strings.Contains(err.Error(), "secretwords") {
			t.Errorf("%q: %v", q, err)
		}
	}
}
