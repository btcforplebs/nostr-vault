package box

import (
	"context"
	"encoding/json"
	"log"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// ArchyFront is everything on NV_PORT in Archy mode: the health check, the
// setup page, adding a device, and the vault engine for the rest. It gives no
// request any trust for where it came from.
type ArchyFront struct {
	Setup   *ArchySetup
	Devices *ArchyDevices
	Engine  http.Handler // EngineProxy
	Health  *EngineHealth
	guard   *connGuard
}

// Server is the front's http.Server, with its limits on strangers.
func (f *ArchyFront) Server() *http.Server {
	f.guard = newConnGuard(ArchyConnMax)
	srv := &http.Server{Handler: f, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: time.Minute, MaxHeaderBytes: 64 << 10}
	f.guard.protect(srv)
	return srv
}

func (f *ArchyFront) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	ownerHex, ownerNpub := f.Setup.Owner()
	read := r.Method == http.MethodGet || r.Method == http.MethodHead
	switch {
	case r.URL.Path == "/health" && read:
		f.health(w, ownerHex != "")
		return
	case r.URL.Path == "/setup":
		f.Setup.ServeHTTP(w, r)
		return
	case r.URL.Path == "/" && read && r.Header.Get("Upgrade") == "" && r.Header.Get("Authorization") == "":
		if archyProto(r) != "https" {
			f.Setup.ServeHTTP(w, r) // sends the visit to /setup over HTTPS
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		http.Redirect(w, r, "/setup", http.StatusSeeOther)
		return
	}
	ready := ownerHex != "" && f.Health.State() == "ready"
	if r.URL.Path == ArchyDevicesPath {
		switch {
		case r.Method != http.MethodPost:
			w.Header().Set("Allow", http.MethodPost)
			archyFail(w, http.StatusMethodNotAllowed, "bad_request")
		case !ready:
			archyFail(w, http.StatusServiceUnavailable, "not_set_up")
		default:
			f.Devices.Add(w, r, ownerHex, ownerNpub)
		}
		return
	}
	if !ready {
		w.Header().Set("Cache-Control", "no-store")
		http.Error(w, "the vault isn't set up yet, or is starting", http.StatusServiceUnavailable)
		return
	}
	if f.guard != nil && signedBy(r, f.Devices.Has, f.Devices.Now()) {
		f.guard.admit(r)
	}
	f.Engine.ServeHTTP(&admitOnOK{ResponseWriter: w, f: f, r: r}, r)
}

// admitOnOK keeps the connection of a request the engine accepted: a copy
// token (bearer) is known to the engine alone.
type admitOnOK struct {
	http.ResponseWriter
	f *ArchyFront
	r *http.Request
}

func (a *admitOnOK) Unwrap() http.ResponseWriter { return a.ResponseWriter }

func (a *admitOnOK) WriteHeader(status int) {
	if status >= 200 && status < 300 && a.f.guard != nil {
		a.f.guard.admit(a.r)
	}
	a.ResponseWriter.WriteHeader(status)
}

func (f *ArchyFront) health(w http.ResponseWriter, claimed bool) {
	state, status := "setup", http.StatusOK
	if claimed {
		if state = f.Health.State(); state == "down" {
			status = http.StatusServiceUnavailable
		}
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]any{"app": "nostr-vault", "api": 1, "state": state})
}

// engineDownAfter is how long the engine may not answer before the health
// check fails.
const engineDownAfter = 2 * time.Minute

// EngineHealth asks the engine's port whether it answers.
type EngineHealth struct {
	Port int
	Now  func() time.Time

	mu    sync.Mutex
	up    bool
	since time.Time // of the last answer, or of the start
}

// State is "starting", "ready" or "down".
func (h *EngineHealth) State() string {
	h.mu.Lock()
	defer h.mu.Unlock()
	switch {
	case h.up:
		return "ready"
	case !h.since.IsZero() && h.Now().Sub(h.since) > engineDownAfter:
		return "down"
	}
	return "starting"
}

func (h *EngineHealth) note(up bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if up || h.since.IsZero() {
		h.since = h.Now()
	}
	if up != h.up {
		log.Printf("box: vault engine answering: %v", up)
	}
	h.up = up
}

// Run asks every second until ctx ends. Any answer counts: an unsigned
// request gets a 401.
func (h *EngineHealth) Run(ctx context.Context) {
	client := &http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{}}
	url := "http://" + net.JoinHostPort("127.0.0.1", strconv.Itoa(h.Port)) + "/"
	h.note(false)
	fails := 0
	t := time.NewTicker(time.Second)
	defer t.Stop()
	for {
		req, _ := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
		resp, err := client.Do(req)
		if err == nil {
			resp.Body.Close()
			fails = 0
			h.note(true)
		} else if fails++; fails >= 3 || strings.Contains(err.Error(), "refused") {
			h.note(false)
		}
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}
