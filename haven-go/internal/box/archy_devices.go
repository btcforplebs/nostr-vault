package box

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"
)

// Adding a device in Archy mode (haven-go/ARCHY_CONTRACT.md §1 to §3). The setup
// page makes a one-time code, shown as a QR. The device proves it saw the
// code with an HMAC over its own mesh key, so the code never travels and a
// copied request can't add another key. The answer is proved the same way.

const (
	ArchyDevicesPath = "/archy/v1/devices"
	archyCodeTTL     = 10 * time.Minute
	archyCodesOpen   = 5 // a sixth replaces the oldest
	archyClockSkew   = 5 * time.Minute
	archyBodyMax     = 4096
	archyBodyWait    = 10 * time.Second
)

// LoadVaultID reads the vault ID, making it on the first start. It is a name
// only, so the secret of the key it comes from is dropped. A file that is
// there but wrong is an error: a new ID would cut off every paired device.
func LoadVaultID(path string) (npub, pubkey string, err error) {
	if _, err := os.Lstat(path); err == nil {
		npub, pubkey, ok := MeshID{NpubFile: path}.Read()
		if !ok {
			return "", "", errors.New(path + " doesn't hold a vault ID")
		}
		return npub, pubkey, nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return "", "", err
	}
	pubkey, err = nostr.GetPublicKey(nostr.GeneratePrivateKey())
	if err != nil {
		return "", "", err
	}
	if npub, err = nip19.EncodePublicKey(pubkey); err != nil {
		return "", "", err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return "", "", err
	}
	return npub, pubkey, writeFileAtomic(path, []byte(npub+"\n"), 0o600)
}

// CheckWritable fails when the box can't save to dir: better to not start
// than to lose a claim or a removed device.
func CheckWritable(dir string) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".write-check-*")
	if err != nil {
		return err
	}
	f.Close()
	return os.Remove(f.Name())
}

type archyCode struct {
	code    string
	expires time.Time
	usedBy  string // the device (hex) that took it; it may ask again
}

// ArchyDevices is the paired set and the open codes.
type ArchyDevices struct {
	VaultNpub, VaultHex string
	Paired              *PairedSet
	Engine              *EngineDevices
	Now                 func() time.Time

	mu    sync.Mutex
	codes []archyCode
}

// NewCode opens a one-time code.
func (d *ArchyDevices) NewCode() (code string, expires time.Time) {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	code, expires = hex.EncodeToString(b), d.Now().Add(archyCodeTTL)
	d.mu.Lock()
	defer d.mu.Unlock()
	if len(d.codes) >= archyCodesOpen {
		d.codes = d.codes[1:]
	}
	d.codes = append(d.codes, archyCode{code: code, expires: expires})
	return code, expires
}

func archyProof(code, label, vault, device, last string) string {
	m := hmac.New(sha256.New, []byte(code))
	io.WriteString(m, label+"\n"+vault+"\n"+device+"\n"+last)
	return hex.EncodeToString(m.Sum(nil))
}

// Publish hands the engine the paired set. The engine looks at the file on
// every request.
func (d *ArchyDevices) Publish() error {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.publish()
}

func (d *ArchyDevices) publish() error {
	npubs, err := d.Paired.Npubs()
	if err != nil {
		return err
	}
	if _, err := writeMeshDevices(d.Engine.From, npubs); err != nil {
		return err
	}
	_, err = d.Engine.Sync()
	return err
}

// Run publishes again every d, so a write that failed (a full disk) is made
// good. It writes only what changed.
func (d *ArchyDevices) Run(ctx context.Context, every time.Duration) {
	t := time.NewTicker(every)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			if err := d.Publish(); err != nil {
				log.Printf("box: paired devices: %v", err)
			}
		}
	}
}

// Remove unpairs a device, and closes a code it used so it can't come back
// with it.
func (d *ArchyDevices) Remove(npub string) error {
	hexKey, _, err := ParseOwner(npub)
	if err != nil {
		return err
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	kept := d.codes[:0]
	for _, c := range d.codes {
		if c.usedBy != hexKey {
			kept = append(kept, c)
		}
	}
	d.codes = kept
	if _, err := d.Paired.Remove(npub); err != nil {
		return err
	}
	return d.publish()
}

// Has reports whether hexKey is paired.
func (d *ArchyDevices) Has(hexKey string) bool {
	npubs, _ := d.Paired.Npubs()
	npub, err := nip19.EncodePublicKey(hexKey)
	if err != nil {
		return false
	}
	for _, n := range npubs {
		if n == npub {
			return true
		}
	}
	return false
}

type archyAdd struct {
	V    int    `json:"v"`
	Name string `json:"name"`
	Role string `json:"role"`
}

func archyJSON(w http.ResponseWriter, status int, v map[string]any) {
	v["v"], v["ok"] = 1, status == http.StatusOK
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func archyFail(w http.ResponseWriter, status int, code string) {
	archyJSON(w, status, map[string]any{"error": code})
}

// readArchyBody reads a small body, giving a slow sender archyBodyWait.
func readArchyBody(w http.ResponseWriter, r *http.Request) ([]byte, error) {
	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Now().Add(archyBodyWait))
	defer rc.SetReadDeadline(time.Time{})
	return io.ReadAll(http.MaxBytesReader(w, r.Body, archyBodyMax))
}

// Add is POST /archy/v1/devices. owner is the vault's owner.
func (d *ArchyDevices) Add(w http.ResponseWriter, r *http.Request, ownerHex, ownerNpub string) {
	body, err := readArchyBody(w, r)
	var in archyAdd
	if err != nil || json.Unmarshal(body, &in) != nil || in.V != 1 || (in.Role != "phone" && in.Role != "mac") {
		archyFail(w, http.StatusBadRequest, "bad_request")
		return
	}
	in.Name = cleanPairName(in.Name)
	if utf8.RuneCountInString(in.Name) > PairNameMax {
		archyFail(w, http.StatusBadRequest, "bad_request")
		return
	}
	ev, ok := d.readProof(r, body)
	if !ok {
		archyFail(w, http.StatusUnauthorized, "bad_auth")
		return
	}
	device := ev.PubKey

	d.mu.Lock()
	defer d.mu.Unlock()
	code := d.match(ev)
	if code == nil {
		archyFail(w, http.StatusForbidden, "wrong_code")
		return
	}
	// The signature last: a stranger without a code never costs one.
	if ok, _ := ev.CheckSignature(); !ok || !ev.CheckID() {
		archyFail(w, http.StatusUnauthorized, "bad_auth")
		return
	}
	if device == ownerHex {
		archyFail(w, http.StatusConflict, "account_key")
		return
	}
	npub, err := nip19.EncodePublicKey(device)
	if err != nil || device == d.VaultHex {
		archyFail(w, http.StatusUnauthorized, "bad_auth")
		return
	}
	entry := PairedDevice{Npub: npub, Name: in.Name, Role: in.Role, PairedAt: d.Now().Unix(), By: ownerNpub}
	err = d.Paired.Add(entry)
	if errors.Is(err, ErrPairedOtherRole) {
		// The owner's code allows it under its new role.
		if _, err = d.Paired.Remove(npub); err == nil {
			err = d.Paired.Add(entry)
		}
	}
	if err == nil {
		// Used from here, even if publish fails: the device is in the set.
		if code.usedBy == "" {
			log.Printf("box: added device %s", npub)
		}
		code.usedBy = device
		err = d.publish()
	}
	if err != nil {
		log.Printf("box: adding a device: %v", err)
		archyFail(w, http.StatusServiceUnavailable, "not_set_up")
		return
	}
	archyJSON(w, http.StatusOK, map[string]any{
		"vault": d.VaultNpub, "owner": ownerNpub,
		"proof": archyProof(code.code, "nv-archy-ok-v1", d.VaultHex, device, ev.ID),
	})
}

// readProof reads the request's kind 27235 and checks everything but the
// code and the signature.
func (d *ArchyDevices) readProof(r *http.Request, body []byte) (*nostr.Event, bool) {
	token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Nostr ")
	if !ok {
		return nil, false
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(token))
	var ev nostr.Event
	if err != nil || json.Unmarshal(raw, &ev) != nil || ev.Kind != httpAuthKind || !isHex64(ev.PubKey) {
		return nil, false
	}
	if gap := d.Now().Sub(ev.CreatedAt.Time()); gap > archyClockSkew || gap < -archyClockSkew {
		return nil, false
	}
	u, err := url.Parse(tagValue(ev.Tags, "u"))
	if err != nil || !u.IsAbs() || u.Path != ArchyDevicesPath || tagValue(ev.Tags, "method") != http.MethodPost {
		return nil, false
	}
	vault, _, err := ParseOwner(tagValue(ev.Tags, "p"))
	sum := sha256.Sum256(body)
	if err != nil || vault != d.VaultHex || tagValue(ev.Tags, "payload") != hex.EncodeToString(sum[:]) {
		return nil, false
	}
	return &ev, true
}

// match is the open code ev's proof was made with, if ev's device may use it.
// Caller holds d.mu.
func (d *ArchyDevices) match(ev *nostr.Event) *archyCode {
	now := d.Now()
	proof := []byte(tagValue(ev.Tags, "proof"))
	at := strconv.FormatInt(int64(ev.CreatedAt), 10)
	for i := range d.codes {
		c := &d.codes[i]
		if !now.Before(c.expires) || (c.usedBy != "" && c.usedBy != ev.PubKey) {
			continue
		}
		if hmac.Equal(proof, []byte(archyProof(c.code, "nv-archy-add-v1", d.VaultHex, ev.PubKey, at))) {
			return c
		}
	}
	return nil
}
