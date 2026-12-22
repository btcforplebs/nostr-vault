package box

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"html/template"
	"io/fs"
	"log"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/barrydeen/haven/internal/qr"
)

// ArchySetup is /setup in Archy mode (haven-go/ARCHY_CONTRACT.md §6): the first
// visit claims the vault, later ones manage its devices. Every visit starts
// with the setup code. After it, a random session token in the page's own
// forms carries on for a while: there are no cookies, so another site can't
// act for the owner.

const (
	archySessionTTL  = 15 * time.Minute
	archySessionsMax = 16
	archyLogEvery    = time.Minute
)

type ArchySetup struct {
	Code      string // NV_SETUP_CODE
	OwnerFile string // box/owner
	NodeFile  string // box/archy-node: the node's FIPS npub
	NodeGuess string // NV_ARCHY_NODE_NPUB
	Port      int    // NV_PUBLIC_PORT
	Devices   *ArchyDevices
	Claimed   func(ownerHex, ownerNpub string) // called once, by the claim
	Now       func() time.Time

	mu                  sync.Mutex
	ownerHex, ownerNpub string
	sessions            map[string]time.Time
	logged              time.Time
	wrong               int
}

// SetOwner tells the page about an owner claimed on an earlier start.
func (s *ArchySetup) SetOwner(hexKey, npub string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.ownerHex, s.ownerNpub = hexKey, npub
}

// Owner is the vault's owner, "" before the claim.
func (s *ArchySetup) Owner() (hexKey, npub string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.ownerHex, s.ownerNpub
}

// node is the Archy node's npub, "" when nobody has given it.
func (s *ArchySetup) node() string {
	if b, err := os.ReadFile(s.NodeFile); err == nil {
		if _, npub, err := ParseOwner(string(b)); err == nil {
			return npub
		}
	}
	return s.NodeGuess
}

func (s *ArchySetup) open() string {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	id, now := hex.EncodeToString(b), s.Now()
	s.mu.Lock()
	defer s.mu.Unlock()
	oldest := ""
	for k, until := range s.sessions {
		if now.After(until) {
			delete(s.sessions, k)
		} else if oldest == "" || until.Before(s.sessions[oldest]) {
			oldest = k
		}
	}
	if len(s.sessions) >= archySessionsMax {
		delete(s.sessions, oldest)
	}
	if s.sessions == nil {
		s.sessions = map[string]time.Time{}
	}
	s.sessions[id] = now.Add(archySessionTTL)
	return id
}

func (s *ArchySetup) valid(id string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	until, ok := s.sessions[id]
	if !ok || s.Now().After(until) {
		delete(s.sessions, id)
		return false
	}
	s.sessions[id] = s.Now().Add(archySessionTTL)
	return true
}

// noteWrong logs wrong codes at most once a minute: a flood must not fill
// the disk.
func (s *ArchySetup) noteWrong() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.wrong++
	if now := s.Now(); now.Sub(s.logged) >= archyLogEvery {
		log.Printf("box: setup page: %d wrong setup codes", s.wrong)
		s.logged, s.wrong = now, 0
	}
}

type archyPage struct {
	View    string // claim, code, devices, add, remove
	Error   string
	Note    string
	Npub    string
	Node    string
	Session string
	Devices []PairedDevice
	Device  PairedDevice
	QR      template.HTML
	Link    template.URL
	Until   string
}

func (s *ArchySetup) render(w http.ResponseWriter, status int, p archyPage) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(status)
	_ = archyTmpl.Execute(w, p)
}

func (s *ArchySetup) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	h := w.Header()
	h.Set("Cache-Control", "no-store")
	h.Set("X-Frame-Options", "DENY")
	h.Set("Referrer-Policy", "no-referrer")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'")
	_, owner := s.Owner()
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		if owner == "" {
			s.render(w, http.StatusOK, archyPage{View: "claim", Node: s.node()})
		} else {
			s.render(w, http.StatusOK, archyPage{View: "code"})
		}
		return
	case http.MethodPost:
	default:
		h.Set("Allow", "GET, HEAD, POST")
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	body, err := readArchyBody(w, r)
	form, perr := url.ParseQuery(string(body))
	if err != nil || perr != nil {
		http.Error(w, "The form didn't come through. Try again.", http.StatusBadRequest)
		return
	}
	val := func(k string) string { return strings.TrimSpace(form.Get(k)) }
	if val("do") == "claim" || (val("do") == "" && owner == "") {
		s.claim(w, r, val("npub"), val("node"), val("code"))
		return
	}
	if owner == "" {
		s.render(w, http.StatusConflict, archyPage{View: "claim", Node: s.node(), Error: "Set up the vault first."})
		return
	}
	if val("do") == "open" {
		if !sameCode(val("code"), s.Code) {
			s.noteWrong()
			s.render(w, http.StatusForbidden, archyPage{View: "code", Error: "That setup code isn't right. Copy it again from this app's page on your node."})
			return
		}
		s.devices(w, http.StatusOK, archyPage{Session: s.open()})
		return
	}
	id := val("s")
	if !s.valid(id) {
		s.render(w, http.StatusForbidden, archyPage{View: "code", Error: "This page timed out. Enter the setup code again."})
		return
	}
	switch val("do") {
	case "add":
		s.add(w, r, id)
	case "remove":
		s.remove(w, id, val("npub"), val("sure") == "yes")
	case "node":
		if msg := s.saveNode(val("node"), owner); msg != "" {
			s.devices(w, http.StatusBadRequest, archyPage{Session: id, Error: msg})
			return
		}
		s.devices(w, http.StatusOK, archyPage{Session: id, Note: "Saved. Add your devices again so they use the new address."})
	default:
		s.devices(w, http.StatusOK, archyPage{Session: id})
	}
}

// claim gives the vault its one owner. WriteOwnerFile never overwrites, so
// a second claim can't change it.
func (s *ArchySetup) claim(w http.ResponseWriter, r *http.Request, npubIn, nodeIn, code string) {
	if !sameCode(code, s.Code) {
		s.noteWrong()
		s.render(w, http.StatusForbidden, archyPage{View: "claim", Npub: npubIn, Node: nodeIn, Error: "That setup code isn't right. Copy it again from this app's page on your node."})
		return
	}
	if _, owner := s.Owner(); owner != "" {
		s.render(w, http.StatusConflict, archyPage{View: "code", Error: "This vault already has an owner."})
		return
	}
	hexKey, npub, err := ParseOwner(npubIn)
	if err != nil {
		msg := "That isn't an npub. Paste your public key (npub1…)."
		if strings.HasPrefix(npubIn, "nsec") {
			msg = "That is a secret key (nsec). Never paste it anywhere: paste your npub instead."
		}
		s.render(w, http.StatusBadRequest, archyPage{View: "claim", Node: nodeIn, Error: msg})
		return
	}
	if msg := s.saveNode(nodeIn, npub); msg != "" {
		s.render(w, http.StatusBadRequest, archyPage{View: "claim", Npub: npub, Error: msg})
		return
	}
	if err := WriteOwnerFile(s.OwnerFile, npub); err != nil {
		if errors.Is(err, fs.ErrExist) {
			s.render(w, http.StatusConflict, archyPage{View: "code", Error: "This vault already has an owner."})
			return
		}
		log.Printf("box: claim: saving the owner: %v", err)
		s.render(w, http.StatusInternalServerError, archyPage{View: "claim", Npub: npub, Node: nodeIn, Error: "The vault couldn't save its owner. Check its logs."})
		return
	}
	s.SetOwner(hexKey, npub)
	log.Printf("box: claimed by %s", npub)
	if s.Claimed != nil {
		s.Claimed(hexKey, npub)
	}
	s.devices(w, http.StatusOK, archyPage{Session: s.open(), Note: "This vault is yours. Now add your phone or Mac."})
}

// saveNode keeps the node's npub. It returns what to tell the owner, or "".
func (s *ArchySetup) saveNode(in, owner string) string {
	_, npub, err := ParseOwner(in)
	switch {
	case strings.HasPrefix(in, "nsec"):
		return "That is a secret key (nsec). Never paste it anywhere: paste your node's npub instead."
	case err != nil:
		return "That isn't your node's npub. Copy it from your node's FIPS page (npub1…)."
	case npub == owner:
		return "That is your own npub. Paste your node's npub, from its FIPS page."
	case npub == s.Devices.VaultNpub:
		return "That is this vault's ID. Paste your node's npub, from its FIPS page."
	}
	if err := writeFileAtomic(s.NodeFile, []byte(npub+"\n"), 0o600); err != nil {
		log.Printf("box: saving the node's npub: %v", err)
		return "The vault couldn't save your node's npub. Check its logs."
	}
	return ""
}

func (s *ArchySetup) devices(w http.ResponseWriter, status int, p archyPage) {
	list, err := s.Devices.Paired.List()
	if err != nil {
		log.Printf("box: %v", err)
		p.Error = "The vault couldn't read its devices. Check its logs."
	}
	_, p.Npub = s.Owner()
	p.View, p.Node, p.Devices = "devices", s.node(), list
	s.render(w, status, p)
}

func (s *ArchySetup) add(w http.ResponseWriter, r *http.Request, id string) {
	node := s.node()
	if node == "" {
		s.devices(w, http.StatusBadRequest, archyPage{Session: id, Error: "Enter your node's npub first."})
		return
	}
	_, owner := s.Owner()
	code, until := s.Devices.NewCode()
	link := ArchyLink(node, s.Port, s.Devices.VaultNpub, owner, code, until, archyHostHint(r.Host))
	svg, err := qr.SVG(link)
	if err != nil {
		log.Printf("box: drawing the QR code: %v", err)
	}
	s.render(w, http.StatusOK, archyPage{View: "add", Session: id, QR: template.HTML(svg), Link: template.URL(link), Until: until.UTC().Format("15:04")})
}

func (s *ArchySetup) remove(w http.ResponseWriter, id, npub string, sure bool) {
	list, _ := s.Devices.Paired.List()
	for _, d := range list {
		if d.Npub != npub {
			continue
		}
		if !sure {
			s.render(w, http.StatusOK, archyPage{View: "remove", Session: id, Device: d})
			return
		}
		if err := s.Devices.Remove(npub); err != nil {
			log.Printf("box: removing a device: %v", err)
			s.devices(w, http.StatusInternalServerError, archyPage{Session: id, Error: "The vault couldn't remove that device. Check its logs, then try again."})
			return
		}
		s.devices(w, http.StatusOK, archyPage{Session: id, Note: "Removed."})
		return
	}
	s.devices(w, http.StatusOK, archyPage{Session: id})
}

// ArchyLink is the setup link the QR holds (haven-go/ARCHY_CONTRACT.md §2).
func ArchyLink(node string, port int, vault, owner, code string, until time.Time, host string) string {
	q := "v=1&node=" + node + "&port=" + strconv.Itoa(port) + "&vault=" + vault + "&owner=" + owner +
		"&code=" + code + "&exp=" + strconv.FormatInt(until.Unix(), 10)
	if host != "" {
		q += "&host=" + url.QueryEscape(host)
	}
	return "nostrvault://archy?" + q
}

// archyHostHint is the address the owner opened this page at, when it is one
// their node has on the home network. "" for anything else.
func archyHostHint(host string) string {
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	host = strings.ToLower(strings.Trim(host, "[]"))
	if ip, err := netip.ParseAddr(host); err == nil {
		if ip.Is4() && ip.IsPrivate() {
			return ip.String()
		}
		return ""
	}
	name, ok := strings.CutSuffix(host, ".local")
	if !ok || name == "" || len(name) > 63 {
		return ""
	}
	for _, c := range name {
		if (c < 'a' || c > 'z') && (c < '0' || c > '9') && c != '-' {
			return ""
		}
	}
	return host
}
