package main

import (
	"errors"
	"strings"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip04"
	"github.com/nbd-wtf/go-nostr/nip44"
)

func (s *signer) sign(req request) response {
	t := req.Event
	if t == nil || t.Kind == nil || t.CreatedAt == nil || t.Content == nil || *t.Kind < 0 || *t.Kind > 65535 || *t.CreatedAt < 0 {
		return response{Error: fail("bad_request", "The event isn't complete.")}
	}
	if t.Pubkey != "" && !strings.EqualFold(t.Pubkey, s.account.pubkey) {
		return response{Error: fail("wrong_account", "The event is for another account.")}
	}
	ev := &nostr.Event{Kind: *t.Kind, CreatedAt: nostr.Timestamp(*t.CreatedAt), Content: *t.Content, Tags: make(nostr.Tags, 0, len(t.Tags))}
	for _, tag := range t.Tags {
		if len(tag) == 0 {
			return response{Error: fail("bad_request", "The event has an empty tag.")}
		}
		ev.Tags = append(ev.Tags, tag)
	}
	no, why, list := s.decide(ev, req.Deleted)
	if no != nil {
		return response{Error: no}
	}
	if len(why) > 0 {
		return s.ask(why, func() response { return s.finish(ev, list, true) })
	}
	return s.finish(ev, list, false)
}

// finish signs ev. Closing the account drops its questions, so the account
// open now is the one that was asked about.
func (s *signer) finish(ev *nostr.Event, list *listChange, asked bool) response {
	a := s.account
	if err := ev.Sign(a.key); err != nil || ev.PubKey != a.pubkey {
		return response{Error: fail("internal", "The event couldn't be signed.")}
	}
	notSaved := false
	if list != nil && a.copies.inMade() {
		// The page is told this key is new until its first lists are signed,
		// so that is written down before the signature is given out.
		if a.copies.keepFirst(ev, list, asked, s.now()) != nil {
			return response{Error: fail("not_saved", "The app's record of your lists couldn't be saved, so nothing was signed. Is the disk full?")}
		}
	} else if list != nil {
		notSaved = a.copies.keep(ev, list, asked, s.now()) != nil
	}
	s.noteDeletions(ev, asked)
	if site := a.otherSite(ev); asked && site != "" {
		_ = a.copies.keepSite(site) // not written: it is asked again after a restart
	}
	if asked && ev.Kind == kindAppData {
		if link, why := a.readBackup(ev); why == nil {
			_ = a.copies.keepWallet(link) // the same
		}
	}
	return response{CopyNotSaved: notSaved, Event: &signedEvent{
		ID: ev.ID, Pubkey: ev.PubKey, CreatedAt: int64(ev.CreatedAt), Kind: ev.Kind, Tags: ev.Tags, Content: ev.Content, Sig: ev.Sig,
	}}
}

// peer is who a message is with. The box's mesh key isn't a person: the
// account key takes no part in the mesh.
func (a *account) peer(hex string) (string, *failure) {
	p := strings.ToLower(hex)
	if !nostr.IsValidPublicKey(p) {
		return "", fail("bad_request", "That isn't a person's key.")
	}
	if a.boxHex != "" && p == a.boxHex {
		return "", fail("mesh", "Your account key doesn't talk to the box's mesh key.")
	}
	return p, nil
}

// encrypt locks text for peer. A secret key isn't sent to anyone. What the
// account locks for itself isn't checked: the web app keeps received messages
// that way, and one of them may hold a key.
func (s *signer) encrypt(req request) response {
	peer, no := s.account.peer(req.Peer)
	if no != nil {
		return response{Error: no}
	}
	if peer != s.account.pubkey && (s.account.holdsOwnKey(req.Text) || holdsNsec(req.Text)) {
		return response{Error: fail("secret_key", "This is a secret key. Anyone who has it can post as you.")}
	}
	out, err := s.account.seal(req.Scheme, peer, req.Text, nip44Encrypt, nip04.Encrypt)
	if err != nil {
		return response{Error: fail("not_locked", "The message couldn't be locked.")}
	}
	return response{Text: &out}
}

func (s *signer) decrypt(req request) response {
	peer, no := s.account.peer(req.Peer)
	if no != nil {
		return response{Error: no}
	}
	out, err := s.account.seal(req.Scheme, peer, req.Text, nip44.Decrypt, nip04.Decrypt)
	if err != nil {
		return response{Error: fail("not_opened", "The message couldn't be opened.")}
	}
	return response{Text: &out}
}

func nip44Encrypt(text string, shared [32]byte) (string, error) { return nip44.Encrypt(text, shared) }

// seal runs one of the two schemes' calls with the key shared with peer.
func (a *account) seal(scheme, peer, text string, by44 func(string, [32]byte) (string, error), by04 func(string, []byte) (string, error)) (string, error) {
	switch scheme {
	case "nip44":
		shared, err := nip44.GenerateConversationKey(peer, a.key)
		if err != nil {
			return "", err
		}
		return by44(text, shared)
	case "nip04":
		shared, err := nip04.ComputeSharedSecret(peer, a.key)
		if err != nil {
			return "", err
		}
		return by04(text, shared)
	}
	return "", errors.New("unknown scheme")
}
