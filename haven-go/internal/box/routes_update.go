package box

import (
	"errors"
	"log"
	"net/http"
)

func init() {
	handle("GET /api/box/update", FirstAccount, func(a *API, w http.ResponseWriter, _ *http.Request, _ Caller, _ []byte) {
		writeJSON(w, http.StatusOK, a.Updater.Check(a.Version, false))
	})
	handle("POST /api/box/update/check", FirstAccount, func(a *API, w http.ResponseWriter, _ *http.Request, _ Caller, _ []byte) {
		writeJSON(w, http.StatusAccepted, a.Updater.Check(a.Version, true))
	})
	handle("POST /api/box/update", FirstAccount, func(a *API, w http.ResponseWriter, _ *http.Request, _ Caller, _ []byte) {
		res, err := a.Updater.Request()
		if errors.Is(err, ErrUpdateBusy) {
			writeJSON(w, http.StatusConflict, map[string]string{"error": err.Error()})
			return
		}
		if err != nil {
			log.Printf("box: update request failed: %v", err)
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "could not queue the update"})
			return
		}
		res.From = a.Version
		log.Printf("box: update requested via %s", res.Via)
		if !res.Started {
			writeJSON(w, http.StatusOK, res)
			return
		}
		writeJSON(w, http.StatusAccepted, res)
	})
}
