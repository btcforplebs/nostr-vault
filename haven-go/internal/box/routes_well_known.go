package box

// "Check well-known relays" on a box: what the apps do with WellKnownRelaysC
// and SetWellKnownRelaysC (haven-go extra_relays_switch.go). The engine keeps
// the setting and acts on it at once, so both go to it over its control socket.
//
//	GET  /api/box/well-known-relays               {on, ready, relays}         first account
//	POST /api/box/well-known-relays {"on":true}   {saved, on, ready, relays}  first account
//
// One setting for everyone on the box, so only its first account has it, as
// with the block list and Auto-Mirror. saved false: show what on says.

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"time"
)

type wellKnownRelays struct {
	Saved  *bool    `json:"saved,omitempty"` // the answer to a set only
	On     bool     `json:"on"`
	Ready  bool     `json:"ready"`
	Relays []string `json:"relays"`
}

func init() {
	handle("GET /api/box/well-known-relays", FirstAccount, func(a *API, w http.ResponseWriter, r *http.Request, _ Caller, _ []byte) {
		answerWellKnown(w)(a.EngineControl.wellKnown(r.Context(), nil))
	})
	handle("POST /api/box/well-known-relays", FirstAccount, func(a *API, w http.ResponseWriter, r *http.Request, _ Caller, body []byte) {
		var in struct {
			On *bool `json:"on"`
		}
		if json.Unmarshal(body, &in) != nil || in.On == nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "on must be true or false"})
			return
		}
		// It is kept in the vault folder, which a Move is copying.
		var out wellKnownRelays
		err := a.Mover.unlessMoving(func() (err error) {
			out, err = a.EngineControl.wellKnown(r.Context(), in.On)
			return err
		})
		answerWellKnown(w)(out, err)
	})
}

func answerWellKnown(w http.ResponseWriter) func(wellKnownRelays, error) {
	return func(out wellKnownRelays, err error) {
		switch {
		case errors.Is(err, ErrMoving):
			answerAskErr(w, err)
		case err != nil:
			log.Printf("box: well-known relays: %v", err)
			writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "the vault isn't running yet; try again in a moment"})
		default:
			writeJSON(w, http.StatusOK, out)
		}
	}
}

// wellKnown reads the engine's setting, or sets it when on isn't nil.
func (e EngineCopy) wellKnown(ctx context.Context, on *bool) (out wellKnownRelays, err error) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	method, body := http.MethodGet, []byte(nil)
	if on != nil {
		method = http.MethodPost
		body, _ = json.Marshal(map[string]bool{"on": *on})
	}
	req, err := http.NewRequestWithContext(ctx, method, "http://engine/well-known-relays", bytes.NewReader(body))
	if err != nil {
		return out, err
	}
	client := e.client()
	defer client.CloseIdleConnections()
	resp, err := client.Do(req)
	if err != nil {
		return out, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return out, fmt.Errorf("the vault engine: HTTP %d", resp.StatusCode)
	}
	err = json.NewDecoder(io.LimitReader(resp.Body, 64<<10)).Decode(&out)
	return out, err
}
