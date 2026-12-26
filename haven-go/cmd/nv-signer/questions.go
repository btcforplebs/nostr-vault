package main

import (
	"crypto/rand"
	"encoding/hex"
	"strings"
	"time"
	"unicode"
)

// Questions. The signer decides what needs a yes. It answers with a
// question instead of a result, the window draws it, and the window sends the
// user's answer with the token. The page never sees a token, and a token does
// one thing: the exact event it was made for.

const (
	questionLife = 5 * time.Minute
	maxPending   = 8
)

type question struct {
	Token string   `json:"token"`
	Why   []reason `json:"why"`
}

// reason is one thing the user should know before saying yes. The words are
// the window's. Detail comes from the event, so the window shows it as plain
// text and as something the page said.
type reason struct {
	Code   string `json:"code"`
	Kind   int    `json:"kind"`
	Was    int    `json:"was"`
	Now    int    `json:"now"`
	Detail string `json:"detail,omitempty"`
}

type pending struct {
	do      func() response
	expires time.Time
}

func (s *signer) ask(why []reason, do func() response) response {
	now := s.now()
	for t, p := range s.pending {
		if !now.Before(p.expires) {
			delete(s.pending, t)
		}
	}
	if len(s.pending) >= maxPending {
		return response{Error: fail("too_many_questions", "Answer the open questions first.")}
	}
	b := make([]byte, 16)
	rand.Read(b)
	token := hex.EncodeToString(b)
	s.pending[token] = pending{do, now.Add(questionLife)}
	return response{Ask: &question{Token: token, Why: why}}
}

func (s *signer) answer(req request) response {
	p, ok := s.pending[req.Token]
	delete(s.pending, req.Token)
	switch {
	case !ok || !s.now().Before(p.expires):
		return response{Error: fail("no_question", "That question is no longer open.")}
	case !req.Yes:
		return response{Error: fail("declined", "You said no, so nothing was done.")}
	}
	return p.do()
}

// shown makes text from an event fit to draw in a question: one short line,
// with no invisible or direction-changing characters.
func shown(text string) string {
	out := strings.Map(func(r rune) rune {
		if unicode.IsGraphic(r) {
			return r
		}
		return -1
	}, text)
	if r := []rune(out); len(r) > 120 {
		return string(r[:120]) + "…"
	}
	return out
}
