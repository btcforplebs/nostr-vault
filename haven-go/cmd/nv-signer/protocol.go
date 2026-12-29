package main

import (
	"encoding/json"
	"strings"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// request is one line from the window. Which fields count depends on Op.
type request struct {
	ID     json.RawMessage `json:"id"`
	Op     string          `json:"op"`
	Pubkey string          `json:"pubkey"` // the account it is for, hex

	Password  string `json:"password"`
	Nsec      string `json:"nsec"`
	Ncryptsec string `json:"ncryptsec"`
	As        string `json:"as"`      // export: "nsec" or "ncryptsec"
	BoxNpub   string `json:"boxNpub"` // open, box: this box's mesh npub, if it has one
	Check     bool   `json:"check"`   // import: the window opening what it saved, not a key brought in

	Event   *template  `json:"event"`
	Deleted []template `json:"deleted"` // sign, for a kind 5: the events it deletes

	Scheme string `json:"scheme"` // "nip44" or "nip04"
	Peer   string `json:"peer"`
	Text   string `json:"text"`

	Token string `json:"token"`
	Yes   bool   `json:"yes"`
}

// template is an event to sign.
type template struct {
	Pubkey    string     `json:"pubkey"`
	CreatedAt *int64     `json:"created_at"`
	Kind      *int       `json:"kind"`
	Tags      [][]string `json:"tags"`
	Content   *string    `json:"content"`
}

// response is one line back. Exactly one of Error, Ask or a result is set.
type response struct {
	ID    json.RawMessage `json:"id"`
	Error *failure        `json:"error,omitempty"`
	Ask   *question       `json:"ask,omitempty"`

	Pubkey    string       `json:"pubkey,omitempty"`
	Ncryptsec string       `json:"ncryptsec,omitempty"`
	Nsec      string       `json:"nsec,omitempty"`
	Event     *signedEvent `json:"event,omitempty"`
	Text      *string      `json:"text,omitempty"`
	OK        bool         `json:"ok,omitempty"`
	// CopyNotSaved: signed, but the signer's own copy of this list couldn't
	// be written (a full disk). It still guards until the app closes.
	CopyNotSaved bool `json:"copyNotSaved,omitempty"`
}

// failure says why nothing was done. Message never holds what was sent.
type failure struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func fail(code, message string) *failure { return &failure{code, message} }

type signedEvent struct {
	ID        string     `json:"id"`
	Pubkey    string     `json:"pubkey"`
	CreatedAt int64      `json:"created_at"`
	Kind      int        `json:"kind"`
	Tags      nostr.Tags `json:"tags"`
	Content   string     `json:"content"`
	Sig       string     `json:"sig"`
}

// signer is the program's whole state: at most one open account, and the
// questions the window hasn't answered yet.
type signer struct {
	dir       string
	now       func() time.Time
	account   *account
	pending   map[string]pending
	deletions []time.Time
}

func newSigner(dir string, now func() time.Time) *signer {
	return &signer{dir: dir, now: now, pending: map[string]pending{}}
}

// handle answers one request. A panic is answered as an error, without its
// text, which could hold what was sent.
func (s *signer) handle(line []byte) (res response) {
	var req request
	defer func() {
		if recover() != nil {
			res = response{Error: fail("internal", "Something went wrong, so nothing was done.")}
		}
		res.ID = req.ID
		if len(res.ID) == 0 {
			res.ID = json.RawMessage("null")
		}
	}()
	if json.Unmarshal(line, &req) != nil {
		return response{Error: fail("bad_request", "The request isn't valid JSON of the expected shape.")}
	}
	switch req.Op {
	case "status":
		if s.account != nil {
			return response{OK: true, Pubkey: s.account.pubkey}
		}
		return response{OK: true}
	case "make":
		return s.makeKey(req)
	case "import":
		return s.importKey(req)
	case "open":
		return s.open(req)
	case "close":
		s.close()
		return response{OK: true}
	case "delete":
		return s.delete(req)
	case "answer":
		return s.answer(req)
	}
	// Everything else uses the open key, and names whose key it means.
	if s.account == nil {
		return response{Error: fail("not_open", "No account is open.")}
	}
	if !strings.EqualFold(req.Pubkey, s.account.pubkey) {
		return response{Error: fail("wrong_account", "Another account is open.")}
	}
	switch req.Op {
	case "sign":
		return s.sign(req)
	case "encrypt":
		return s.encrypt(req)
	case "decrypt":
		return s.decrypt(req)
	case "export":
		return s.export(req)
	case "box":
		return s.box(req)
	}
	return response{Error: fail("bad_request", "Unknown request.")}
}
