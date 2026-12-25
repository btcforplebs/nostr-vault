package linuxrelease

// Getting one signature from a NIP-46 bunker. The release key never comes
// here: only the bunker's answer does, and it counts only if it is exactly the
// event that was asked for, signed by the key the caller expects.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"slices"
	"strings"
	"time"
	"unicode"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"
	"github.com/nbd-wtf/go-nostr/nip46"
)

// Link is a bunker:// link. It has no String, and no error here quotes it:
// its secret lets anyone who reads it first connect to the signer.
type Link struct {
	signer string
	relays []string
	secret string
}

// ParseLink reads a bunker link. Its errors never hold what was typed.
func ParseLink(s string) (Link, error) {
	s = strings.TrimSpace(s)
	low := strings.ToLower(s)
	if strings.HasPrefix(low, "nsec1") || strings.HasPrefix(low, "ncryptsec1") || nostr.IsValid32ByteHex(low) {
		return Link{}, errors.New("that looks like a key, not a bunker link. This tool never takes a key; clear it from your clipboard")
	}
	u, err := url.Parse(s)
	if err != nil || u.Scheme != "bunker" || !nostr.IsValidPublicKey(u.Host) {
		return Link{}, errors.New("that is not a bunker:// link")
	}
	q, err := url.ParseQuery(u.RawQuery)
	if err != nil {
		return Link{}, errors.New("that bunker link is damaged")
	}
	l := Link{signer: u.Host, secret: q.Get("secret")}
	for _, r := range q["relay"] {
		if ru, err := url.Parse(r); err != nil || ru.Scheme != "wss" && ru.Scheme != "ws" || ru.Host == "" {
			return Link{}, errors.New("that bunker link has a relay that isn't ws:// or wss://")
		}
		if r = nostr.NormalizeURL(r); !slices.Contains(l.relays, r) {
			l.relays = append(l.relays, r)
		}
	}
	if len(l.relays) == 0 {
		return Link{}, errors.New("that bunker link names no relay")
	}
	return l, nil
}

// Asker asks a bunker for signatures.
type Asker struct {
	Wait   time.Duration    // for each answer
	Say    func(string)     // progress, for the person at the screen
	OnAuth func(url string) // the signer wants a page opened
}

// Sign asks for one signature by key over l and returns the file to publish.
// Any other outcome is an error and no file.
func (a Asker) Sign(ctx context.Context, link Link, key string, l List) ([]byte, error) {
	if err := l.check(l.Tag); err != nil {
		return nil, err
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	// A key for this run only: nothing to store, and nothing left to steal.
	bunker := nip46.NewBunker(ctx, nostr.GeneratePrivateKey(), link.signer, link.relays, nil, a.OnAuth)

	a.Say("Connecting to the signer. If it asks, allow the connection.")
	if _, err := a.rpc(ctx, bunker, link, "connect", link.signer, link.secret); err != nil {
		return nil, fmt.Errorf("connecting: %w", err)
	}
	// Asked first, so a signer with another key open never gets the request.
	got, err := a.rpc(ctx, bunker, link, "get_public_key")
	if err != nil {
		return nil, fmt.Errorf("asking which key it signs with: %w", err)
	}
	if got != key {
		return nil, fmt.Errorf("wrong key: this signer signs as %s, not as the release key. Nothing was signed", npub(got))
	}

	ev, err := l.event(key, nostr.Now())
	if err != nil {
		return nil, err
	}
	ask, err := json.Marshal(struct {
		PubKey    string          `json:"pubkey"`
		CreatedAt nostr.Timestamp `json:"created_at"`
		Kind      int             `json:"kind"`
		Tags      nostr.Tags      `json:"tags"`
		Content   string          `json:"content"`
	}{ev.PubKey, ev.CreatedAt, ev.Kind, ev.Tags, ev.Content})
	if err != nil {
		return nil, err
	}
	a.Say(fmt.Sprintf("Asking for one signature: kind %d, %s, event id %s. Approve it on your signer.", Kind, l.Tag, ev.GetID()))
	answer, err := a.rpc(ctx, bunker, link, "sign_event", string(ask))
	if err != nil {
		return nil, fmt.Errorf("the signature: %w", err)
	}
	signed, err := takeAnswer(ev, answer)
	if err != nil {
		return nil, fmt.Errorf("the signer's answer was refused: %w", err)
	}
	raw, err := json.Marshal(signed)
	if err != nil {
		return nil, err
	}
	// The bytes themselves, read back as a vault will.
	if _, err := Verify(raw, key, l.Tag); err != nil {
		return nil, err
	}
	return append(raw, '\n'), nil
}

// takeAnswer returns asked with the answer's signature. Only the signature is
// taken from the answer; everything else in it has to be what was asked.
func takeAnswer(asked nostr.Event, answer string) (nostr.Event, error) {
	var got nostr.Event
	if err := json.Unmarshal([]byte(answer), &got); err != nil {
		return got, errors.New("it is not an event")
	}
	switch {
	case got.PubKey != asked.PubKey:
		return got, errors.New("it is signed by another key")
	case got.Kind != asked.Kind, got.CreatedAt != asked.CreatedAt, got.Content != asked.Content,
		!slices.EqualFunc(got.Tags, asked.Tags, func(a, b nostr.Tag) bool { return slices.Equal(a, b) }):
		return got, errors.New("it is not the event that was asked for")
	}
	asked.ID, asked.Sig = asked.GetID(), got.Sig
	if got.ID != asked.ID {
		return got, errors.New("its id is not the event's")
	}
	if ok, err := asked.CheckSignature(); !sigForm.MatchString(asked.Sig) || err != nil || !ok {
		return got, errors.New("its signature does not match")
	}
	return asked, nil
}

// rpc asks once and waits a.Wait for the answer.
func (a Asker) rpc(ctx context.Context, b *nip46.BunkerClient, link Link, method string, params ...string) (string, error) {
	wait, cancel := context.WithTimeout(ctx, a.Wait)
	defer cancel()
	res, err := b.RPC(wait, method, append([]string{}, params...))
	switch {
	case err == nil:
		return res, nil
	case ctx.Err() != nil:
		return "", errors.New("stopped")
	case wait.Err() != nil:
		return "", fmt.Errorf("no answer in %s", a.Wait)
	}
	return "", fmt.Errorf("the signer said no: %s", printable(strings.TrimPrefix(err.Error(), "response error: "), link.secret))
}

// printable makes a stranger's words safe for a terminal, without the secret.
func printable(s, secret string) string {
	if secret != "" {
		s = strings.ReplaceAll(s, secret, "…")
	}
	s = strings.Map(func(r rune) rune {
		if !unicode.IsPrint(r) {
			return -1
		}
		return r
	}, s)
	if r := []rune(s); len(r) > 200 {
		s = string(r[:200]) + "…"
	}
	return s
}

func npub(key string) string {
	if !nostr.IsValidPublicKey(key) {
		return "something that is no public key"
	}
	n, _ := nip19.EncodePublicKey(key)
	return n
}
