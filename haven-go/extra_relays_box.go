//go:build !cshared && !(js && wasm)

package main

import (
	"encoding/json"
	"io"
	"log"
	"net/http"
)

// boxWellKnownSaved is the answer to a set: what SetWellKnownRelaysC says, and
// how things stand now.
type boxWellKnownSaved struct {
	Saved bool `json:"saved"`
	extraSwitchView
}

// handleBoxWellKnownRelays is WellKnownRelaysC and SetWellKnownRelaysC for a
// box, on its control socket. Only havend reaches that; who may ask havend is
// its own to check (internal/box/routes_well_known.go).
func handleBoxWellKnownRelays(mux *http.ServeMux, s *extraSwitch) {
	mux.HandleFunc("GET /well-known-relays", func(w http.ResponseWriter, _ *http.Request) {
		copyJSON(w, http.StatusOK, s.view())
	})
	mux.HandleFunc("POST /well-known-relays", func(w http.ResponseWriter, r *http.Request) {
		var in struct {
			On *bool `json:"on"`
		}
		if err := json.NewDecoder(io.LimitReader(r.Body, 1<<10)).Decode(&in); err != nil || in.On == nil {
			copyJSON(w, http.StatusBadRequest, map[string]string{"error": "needs on: true or false"})
			return
		}
		err := s.set(*in.On)
		if err != nil {
			log.Println("⚠️ well-known relay setting not saved:", err)
		}
		copyJSON(w, http.StatusOK, boxWellKnownSaved{err == nil, s.view()})
	})
}
