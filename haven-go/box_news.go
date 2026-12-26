package main

import (
	"encoding/json"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The Linux app's tray says "something new" while its window is closed
// (linux/native/desktop/nv_alerts.py). It holds no account key, so it can ask
// the vault nothing. Instead the engine keeps one small file on this machine,
// HAVEN_NEWS_FILE, with when the owner last got something of each kind:
//
//	{"v":1,"mentions":1766534400,"replies":0,"dms":1766534520}
//
// Times only: no names, ids, text or counts. No relay, HTTP route or mesh door
// serves it. Unset (the apps, Docker): nothing is written.

// newsArrivedNow: something written this recently is news as of its arrival,
// so a slow relay or a sender's slow clock doesn't make it look old. Anything
// older keeps its own time, which the tray compares with when the window was
// last open: that is what keeps a sync's old notes quiet.
const newsArrivedNow = 10 * time.Minute

type boxNewsFile struct {
	mu    sync.Mutex
	path  string
	owner string // hex: the vault's first account, the only one the tray alerts
	at    map[string]int64
	now   func() time.Time
}

var boxNews = &boxNewsFile{now: time.Now}

// startBoxNewsFromEnv turns the file on. What an engine before this one wrote
// is kept, so its restart can't lose news the tray hasn't read yet.
func startBoxNewsFromEnv() {
	boxNews.open(strings.TrimSpace(hostGetenv("HAVEN_NEWS_FILE")))
}

func (n *boxNewsFile) open(path string) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.path, n.at = path, map[string]int64{"mentions": 0, "replies": 0, "dms": 0}
	if path == "" {
		return
	}
	n.owner = nPubToPubkey("OWNER_NPUB", config.OwnerNpub)
	var old map[string]int64
	if b, err := os.ReadFile(path); err == nil && json.Unmarshal(b, &old) == nil {
		for k := range n.at {
			n.at[k] = min(max(old[k], 0), n.now().Unix())
		}
	}
	n.save()
}

// newsKind is the alert switch an event answers to, by the web app's names
// (web-vault notify-prefs.js TYPES). "" for kinds the tray never alerts on.
func newsKind(ev *nostr.Event) string {
	switch ev.Kind {
	case nostr.KindTextNote:
		if isReplyNote(ev) {
			return "replies"
		}
		return "mentions" // a quote too, as in the app
	case nostr.KindComment:
		return "replies"
	case nostr.KindEncryptedDirectMessage, nostr.KindGiftWrap:
		return "dms"
	}
	return ""
}

// note records an event the inbox rules let in and just stored (blocked and
// muted people never get this far). live: a gift wrap seen as it was sent.
// Its created_at is random, up to two days back, so without live nothing says
// whether it is new, and only that backdated time counts.
func (n *boxNewsFile) note(ev *nostr.Event, live bool, recipients []string) {
	kind := newsKind(ev)
	if kind == "" || isOwnKey(inboxTrustKey(ev)) {
		return
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.path == "" || !slices.Contains(recipients, n.owner) {
		return
	}
	now := n.now()
	at := ev.CreatedAt.Time().Unix()
	if at > now.Unix() || now.Sub(ev.CreatedAt.Time()) <= newsArrivedNow || (live && ev.Kind == nostr.KindGiftWrap) {
		at = now.Unix()
	}
	if at <= n.at[kind] {
		return
	}
	n.at[kind] = at
	n.save()
}

// save swaps the file in whole. The caller holds mu. 0644: the vault runs as
// its own user, and the tray as whoever is logged in.
func (n *boxNewsFile) save() {
	b, _ := json.Marshal(map[string]int64{"v": 1, "mentions": n.at["mentions"], "replies": n.at["replies"], "dms": n.at["dms"]})
	tmp := filepath.Join(filepath.Dir(n.path), ".news.tmp")
	_ = os.Remove(tmp)
	err := os.WriteFile(tmp, b, 0o644)
	if err == nil {
		err = os.Chmod(tmp, 0o644)
	}
	if err == nil {
		err = os.Rename(tmp, n.path)
	}
	if err != nil {
		log.Printf("🚫 couldn't write the tray's news file: %v", err)
	}
}
