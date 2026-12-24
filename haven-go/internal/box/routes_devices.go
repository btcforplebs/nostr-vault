package box

import (
	"encoding/json"
	"errors"
	"net/http"
)

func init() {
	handle("GET /api/box/devices", FirstAccount, func(a *API, w http.ResponseWriter, r *http.Request, _ Caller, _ []byte) {
		writeJSON(w, http.StatusOK, a.Devices.Report(r.Context()))
	})
	// Remove (Tron N6): the device leaves the box's paired set now, and the
	// set is written out at once for nv-mesh and the engine, so its copy
	// tokens are revoked within seconds (devices_paired.go). Only once the
	// paired set decides (Report().Paired); before that the owner removes a
	// device from their 10063 on the phone, as today.
	handle("POST /api/box/devices/remove", FirstAccount, func(a *API, w http.ResponseWriter, r *http.Request, _ Caller, body []byte) {
		var in struct {
			Npub string `json:"npub"`
		}
		if err := json.Unmarshal(body, &in); err != nil || in.Npub == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "remove needs {\"npub\":\"npub1…\"}"})
			return
		}
		rep, err := a.removePaired(in.Npub)
		switch {
		case errors.Is(err, ErrNotSeeded):
			writeJSON(w, http.StatusConflict, map[string]string{"error": err.Error()})
			return
		case errors.Is(err, ErrDeviceNotPaired):
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		case err != nil:
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"removed": in.Npub, "devices": rep})
	})
}
