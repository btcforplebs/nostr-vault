package main

import (
	"cmp"
	"encoding/json"
	"log/slog"
	"maps"
	"path/filepath"
	"slices"
	"sync"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"
)

const (
	extraHeldMax      = 500
	extraHeldMaxBytes = 2 << 20
	extraHeldFor      = 90 * 24 * time.Hour
)

// extraHeldMessage is a refused kind 4 as the relay sent it, still encrypted.
type extraHeldMessage struct {
	Seen  int64        `json:"seen"` // when it was first refused
	Event *nostr.Event `json:"event"`
}

// extraHeld is the refused kind 4s from extra relays, in case their author is
// let in later. It has a file of its own: the marks are saved after each page.
type extraHeld struct {
	mu      sync.Mutex
	fs      afero.Fs
	path    string
	data    map[string]extraHeldMessage
	changed bool
}

func openExtraHeld(appfs afero.Fs, file string) *extraHeld {
	path, err := filepath.Abs(file)
	if err != nil {
		path = file
	}
	h := &extraHeld{fs: appfs, path: path}
	if raw, err := afero.ReadFile(appfs, path); err == nil {
		if err := json.Unmarshal(raw, &h.data); err != nil {
			slog.Warn("⚠️ unreadable held messages, starting fresh", "path", path, "error", err)
			h.data = nil
		}
	}
	if h.data == nil {
		h.data = map[string]extraHeldMessage{}
	}
	maps.DeleteFunc(h.data, func(_ string, m extraHeldMessage) bool { return m.Event == nil })
	return h
}

// hold keeps ev. It is on disk only after save.
func (h *extraHeld) hold(ev *nostr.Event) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if _, ok := h.data[ev.ID]; ok {
		return
	}
	h.data[ev.ID] = extraHeldMessage{Seen: time.Now().Unix(), Event: ev}
	h.changed = true
}

func (h *extraHeld) drop(id string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.data, id)
	h.changed = true
}

// all is what is held for accounts, oldest first. The rest, for accounts no
// longer here or held too long, is dropped.
func (h *extraHeld) all(accounts []string, now time.Time) []*nostr.Event {
	h.mu.Lock()
	defer h.mu.Unlock()
	var evs []*nostr.Event
	for id, m := range h.data {
		if !m.Event.Tags.ContainsAny("p", accounts) || now.Sub(time.Unix(m.Seen, 0)) > extraHeldFor {
			delete(h.data, id)
			h.changed = true
			continue
		}
		evs = append(evs, m.Event)
	}
	slices.SortFunc(evs, func(a, b *nostr.Event) int { return cmp.Compare(a.CreatedAt, b.CreatedAt) })
	return evs
}

// save writes what changed. Past the limits, what was refused first goes, the
// older message first.
func (h *extraHeld) save() error {
	h.mu.Lock()
	defer h.mu.Unlock()
	if !h.changed {
		return nil
	}
	byAge := slices.SortedFunc(maps.Values(h.data), func(a, b extraHeldMessage) int {
		return cmp.Or(cmp.Compare(b.Seen, a.Seen), cmp.Compare(b.Event.CreatedAt, a.Event.CreatedAt))
	})
	size := 0
	for i, m := range byAge {
		if i >= extraHeldMax || size+len(m.Event.Content) > extraHeldMaxBytes {
			delete(h.data, m.Event.ID)
			continue
		}
		size += len(m.Event.Content)
	}
	raw, err := json.Marshal(h.data)
	if err == nil {
		err = writeExtraFile(h.fs, h.path, raw)
	}
	if err != nil {
		slog.Error("🚫 could not save held messages", "path", h.path, "error", err)
		return err
	}
	h.changed = false
	return nil
}
