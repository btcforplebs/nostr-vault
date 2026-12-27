package main

import (
	"encoding/json"
	"fmt"
	"log/slog"
	"maps"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/spf13/afero"
)

// extraRelayRead is how far one relay was read for one account and kind. Unix seconds.
type extraRelayRead struct {
	Through int64 `json:"through,omitempty"` // read to the end up to here
	At      int64 `json:"at,omitempty"`      // when that was; 0: not finished
	// A read cut short: it covered Until to Top, and goes on below Until.
	Top   int64 `json:"top,omitempty"`
	Until int64 `json:"until,omitempty"`
}

// extraRelayState is what the extra relay checks remember between starts.
type extraRelayState struct {
	mu   sync.Mutex
	fs   afero.Fs
	path string
	data struct {
		Reads  map[string]extraRelayRead `json:"reads"`             // extraReadKey
		Skip   map[string]int64          `json:"skip,omitempty"`    // relay: left out until
		NoList map[string]int64          `json:"no_list,omitempty"` // account: when it had no Never Connect list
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
			s.data.Reads, s.data.Skip, s.data.NoList = nil, nil, nil
		}
	}
	if s.data.Reads == nil {
		s.data.Reads = map[string]extraRelayRead{}
	}
	if s.data.Skip == nil {
		s.data.Skip = map[string]int64{}
	}
	if s.data.NoList == nil {
		s.data.NoList = map[string]int64{}
	}
	return s
}

// extraReadKey: the account comes last. "relay|account", both kinds under one
// place, was a way of reading that skipped messages; it counts for nothing.
func extraReadKey(relay, account string, kind int) string {
	return fmt.Sprintf("%s|%d|%s", relay, kind, account)
}

func (s *extraRelayState) read(relay, account string, kind int) extraRelayRead {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.data.Reads[extraReadKey(relay, account, kind)]
}

// due: not read to the end within extraRelayEvery.
func (s *extraRelayState) due(relay, account string, kind int, now time.Time) bool {
	age := now.Sub(time.Unix(s.read(relay, account, kind).At, 0))
	return age < 0 || age >= extraRelayEvery
}

// setRead saves at once: a phone may freeze the app without a word.
func (s *extraRelayState) setRead(relay, account string, kind int, r extraRelayRead) {
	s.mu.Lock()
	s.data.Reads[extraReadKey(relay, account, kind)] = r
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

func (s *extraRelayState) setNoList(account string, now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.data.NoList[account] = now.Unix()
}

func (s *extraRelayState) hasNoList(account string, now time.Time) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	age := now.Sub(time.Unix(s.data.NoList[account], 0))
	return age >= 0 && age < extraNoListFor
}

// prune drops what belongs to an account no longer here, and skips that are
// over, or further off than any skip is (set while the clock was ahead).
func (s *extraRelayState) prune(accounts []string, now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	maps.DeleteFunc(s.data.Reads, func(k string, _ extraRelayRead) bool {
		return !slices.ContainsFunc(accounts, func(account string) bool {
			return slices.ContainsFunc(dmKinds, func(kind int) bool { return strings.HasSuffix(k, extraReadKey("", account, kind)) })
		})
	})
	maps.DeleteFunc(s.data.Skip, func(_ string, until int64) bool {
		return until <= now.Unix() || until > now.Add(extraSkipSignIn).Unix()
	})
	maps.DeleteFunc(s.data.NoList, func(account string, _ int64) bool { return !slices.Contains(accounts, account) })
}

func (s *extraRelayState) save() {
	s.mu.Lock()
	defer s.mu.Unlock()
	raw, err := json.Marshal(s.data)
	if err != nil {
		return
	}
	if err := writeExtraFile(s.fs, s.path, raw); err != nil {
		slog.Error("🚫 could not save extra relay state", "path", s.path, "error", err)
	}
}

func writeExtraFile(appfs afero.Fs, path string, raw []byte) error {
	_ = appfs.MkdirAll(filepath.Dir(path), 0o755)
	tmp := path + ".tmp"
	err := afero.WriteFile(appfs, tmp, raw, 0o600)
	if err == nil {
		err = appfs.Rename(tmp, path)
	}
	if err != nil {
		_ = appfs.Remove(tmp)
	}
	return err
}
