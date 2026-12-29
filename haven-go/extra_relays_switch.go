package main

import (
	"encoding/json"
	"errors"
	"log/slog"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"

	"github.com/spf13/afero"
)

const extraSwitchFile = "well_known_relays.json"

// extraSwitch is the "check well-known relays" setting (Logen 2026-12-27: an
// option, not on by default). One file for the device, beside the databases;
// only a file that says on is on. Without it none of extraRelaysWellKnown is
// asked for being on that list.
type extraSwitch struct {
	mu   sync.Mutex
	path func() string // "" while the data folder isn't known
	gate *foregroundGate
}

var extraWellKnownSwitch = &extraSwitch{path: extraSwitchPath, gate: newForegroundGate(false)}

func extraSwitchPath() string {
	if db := hostGetenv("DATABASE_PATH"); db != "" {
		return filepath.Join(filepath.Dir(strings.TrimRight(db, "/")), extraSwitchFile)
	}
	if isCShared() {
		return "" // the app hasn't handed over its settings yet
	}
	path, _ := filepath.Abs(extraSwitchFile)
	return path
}

type extraSwitchData struct {
	On bool `json:"on"`
}

// load reads the setting. known is false while there is no telling yet.
func (s *extraSwitch) load() (on, known bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	path := s.path()
	if path != "" {
		var d extraSwitchData
		raw, err := os.ReadFile(path)
		if err == nil {
			err = json.Unmarshal(raw, &d)
		}
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			slog.Warn("⚠️ unreadable well-known relay setting, it counts as off", "error", err)
		}
		on = err == nil && d.On
	}
	s.gate.set(on)
	return on, path != ""
}

// set saves the setting. Off stops what is being asked at once, saved or not;
// it removes the file, which a full disk can't prevent.
func (s *extraSwitch) set(on bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !on {
		s.gate.set(false)
	}
	path := s.path()
	if path == "" {
		return errors.New("the data folder isn't known yet")
	}
	if !on {
		if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return nil
	}
	raw, _ := json.Marshal(extraSwitchData{On: true})
	if err := writeExtraFile(afero.NewOsFs(), path, raw); err != nil {
		return err
	}
	s.gate.set(true)
	return nil
}

// extraSwitchView is what Settings shows: the setting, and the relays it is
// about. WellKnownRelaysC and the box's route (extra_relays_box.go) give it.
type extraSwitchView struct {
	On     bool     `json:"on"`
	Ready  bool     `json:"ready"`
	Relays []string `json:"relays"`
}

func (s *extraSwitch) view() extraSwitchView {
	on, known := s.load()
	return extraSwitchView{on, known, slices.Clone(extraRelaysWellKnown)}
}

func (s *extraSwitch) json() string {
	raw, _ := json.Marshal(s.view())
	return string(raw)
}
