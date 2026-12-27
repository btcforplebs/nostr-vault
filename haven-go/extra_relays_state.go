package main

import (
	"encoding/json"
	"log/slog"
	"maps"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/spf13/afero"
)

// extraRelayRead is how far one relay was read for one account. Unix seconds.
type extraRelayRead struct {
	Through int64 `json:"through,omitempty"` // read to the end up to here
	At      int64 `json:"at,omitempty"`      // when that was; 0: not finished
	// A read cut short: it covered Until to Top, and goes on below Until.
	Top   int64 `json:"top,omitempty"`
	Until int64 `json:"until,omitempty"`
}

// extraRefusal is a stranger's kind 4 that was refused (never its text).
type extraRefusal struct {
	Relay   string `json:"relay"`
	Account string `json:"account"`
	Pubkey  string `json:"pk"`
	At      int64  `json:"ts"`
}

// extraRelayState is what the extra relay checks remember between starts.
type extraRelayState struct {
	mu   sync.Mutex
	fs   afero.Fs
	path string
	data struct {
		Reads   map[string]extraRelayRead `json:"reads"`             // relay|account
		Skip    map[string]int64          `json:"skip,omitempty"`    // relay: left out until
		Refused map[string]extraRefusal   `json:"refused,omitempty"` // event id
	}
}

// openExtraRelayState reads file (missing or unreadable: start empty). Its path
// is made absolute now, as openSyncState's is.
func openExtraRelayState(appfs afero.Fs, file string) *extraRelayState {
	path, err := filepath.Abs(file)
	if err != nil {
		path = file
	}
	s := &extraRelayState{fs: appfs, path: path}
	if raw, err := afero.ReadFile(appfs, path); err == nil {
		if err := json.Unmarshal(raw, &s.data); err != nil {
			slog.Warn("⚠️ unreadable extra relay state, starting fresh", "path", path, "error", err)
			s.data.Reads, s.data.Skip, s.data.Refused = nil, nil, nil
		}
	}
	if s.data.Reads == nil {
		s.data.Reads = map[string]extraRelayRead{}
	}
	if s.data.Skip == nil {
		s.data.Skip = map[string]int64{}
	}
	if s.data.Refused == nil {
		s.data.Refused = map[string]extraRefusal{}
	}
	return s
}

func (s *extraRelayState) read(relay, account string) extraRelayRead {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.data.Reads[relay+"|"+account]
}

// setRead saves at once: a phone may freeze the app without a word.
func (s *extraRelayState) setRead(relay, account string, r extraRelayRead) {
	s.mu.Lock()
	s.data.Reads[relay+"|"+account] = r
	s.mu.Unlock()
	s.save()
}

func (s *extraRelayState) skip(relay string, until time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.data.Skip[relay] = until.Unix()
}

func (s *extraRelayState) skipped(relay string, now time.Time) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.data.Skip[relay] > now.Unix()
}

// refuse remembers a refusal; past extraRefusedMax the oldest goes.
func (s *extraRelayState) refuse(id string, e extraRefusal) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.data.Refused[id] = e
	if len(s.data.Refused) <= extraRefusedMax {
		return
	}
	oldest := id
	for k, r := range s.data.Refused {
		if r.At < s.data.Refused[oldest].At {
			oldest = k
		}
	}
	delete(s.data.Refused, oldest)
}

// refusals is the ids refused from relay for account that want accepts.
func (s *extraRelayState) refusals(relay, account string, want func(extraRefusal) bool) []string {
	s.mu.Lock()
	refused := maps.Clone(s.data.Refused)
	s.mu.Unlock()
	var ids []string
	for id, e := range refused {
		if e.Relay == relay && e.Account == account && want(e) {
			ids = append(ids, id)
		}
	}
	return ids
}

func (s *extraRelayState) forgetRefusals(ids []string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, id := range ids {
		delete(s.data.Refused, id)
	}
}

// prune drops what belongs to an account no longer here, skips that are over
// and refusals too old to matter.
func (s *extraRelayState) prune(accounts []string, now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	maps.DeleteFunc(s.data.Reads, func(k string, _ extraRelayRead) bool {
		return !slices.Contains(accounts, k[strings.LastIndex(k, "|")+1:])
	})
	maps.DeleteFunc(s.data.Skip, func(_ string, until int64) bool { return until <= now.Unix() })
	maps.DeleteFunc(s.data.Refused, func(_ string, e extraRefusal) bool {
		return !slices.Contains(accounts, e.Account) || now.Sub(time.Unix(e.At, 0)) > extraRefusedDrop
	})
}

func (s *extraRelayState) save() {
	s.mu.Lock()
	defer s.mu.Unlock()
	raw, err := json.Marshal(s.data)
	if err != nil {
		return
	}
	_ = s.fs.MkdirAll(filepath.Dir(s.path), 0o755)
	tmp := s.path + ".tmp"
	if err := afero.WriteFile(s.fs, tmp, raw, 0o600); err != nil {
		slog.Error("🚫 could not save extra relay state", "path", s.path, "error", err)
		return
	}
	if err := s.fs.Rename(tmp, s.path); err != nil {
		_ = s.fs.Remove(tmp)
		slog.Error("🚫 could not save extra relay state", "path", s.path, "error", err)
	}
}
