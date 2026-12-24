package box

// The box's own trust ranking for its web app: the globe's Hops 3 to 5 and
// Follow Distance past 2. The engine works it out and keeps it as
// wot_rank_<account>.json in the vault folder (haven-go trust_rank_job.go);
// here it is cut as a phone's copy is (trustrank.HandoffFloor) and handed to
// the box's first account, for that account only. Nothing is ranked here.
//
//	GET /api/box/trust-rank?since=<builtAt>  first account
//	  -> {state: "ready", builtAt, ranking: {...}}  newer than since
//	     {state: "same", builtAt}                   nothing newer than since
//	     {state: "none", why}                       no ranking yet; why: "working", "off" or ""
//	     {state: "damaged"} | {state: "tooBig"}     there is one, and it can't be used

import (
	"bytes"
	"compress/gzip"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"

	"github.com/barrydeen/haven/pkg/trustrank"
)

// trustRankTurn: one copy is made at a time, so several tabs asking at once
// don't add up on a small Pi.
var trustRankTurn sync.Mutex

func init() { handle("GET /api/box/trust-rank", FirstAccount, serveTrustRank) }

func serveTrustRank(a *API, w http.ResponseWriter, r *http.Request, c Caller, _ []byte) {
	dir := a.Mover.Engine.VaultDir()
	// "Nothing newer" is read from the start of the file, not all of it.
	built, err := trustrank.ResultBuiltAt(dir, c.Pubkey)
	if errors.Is(err, os.ErrNotExist) {
		writeJSON(w, http.StatusOK, map[string]string{"state": "none", "why": whyNoRanking(dir, c.Pubkey)})
		return
	}
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]string{"state": "damaged"})
		return
	}
	if since, _ := strconv.ParseInt(r.URL.Query().Get("since"), 10, 64); since >= built {
		writeJSON(w, http.StatusOK, map[string]any{"state": "same", "builtAt": built})
		return
	}

	zipped := strings.Contains(r.Header.Get("Accept-Encoding"), "gzip")
	body, err := trustRankAnswer(dir, c.Pubkey, zipped)
	if err != nil {
		state := "damaged"
		if errors.Is(err, trustrank.ErrTooManyRows) {
			state = "tooBig"
		}
		writeJSON(w, http.StatusOK, map[string]string{"state": state})
		return
	}
	if zipped {
		w.Header().Set("Content-Encoding", "gzip")
	}
	w.Header().Set("Vary", "Accept-Encoding")
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(body)
}

// trustRankAnswer is the "ready" answer, made whole before any of it is
// sent, so a file that turns out damaged halfway is an answer in words and
// not a cut one.
func trustRankAnswer(dir, account string, zipped bool) ([]byte, error) {
	trustRankTurn.Lock()
	defer trustRankTurn.Unlock()
	var body bytes.Buffer
	var to io.Writer = &body
	var gz *gzip.Writer
	if zipped {
		gz, _ = gzip.NewWriterLevel(&body, gzip.BestSpeed) // a Pi's time is worth more than the last bytes
		to = gz
	}
	_, _ = io.WriteString(to, `{"state":"ready","ranking":`)
	built, err := trustrank.StreamHandoff(to, dir, account, trustrank.HandoffFloor)
	if err != nil {
		return nil, err
	}
	fmt.Fprintf(to, `,"builtAt":%d}`, built)
	if zipped {
		_ = gz.Close()
	}
	return body.Bytes(), nil
}

// whyNoRanking: from the engine's status file, "off" when this box never
// ranks (NV_TRUST_RANK=off), "working" when account is being ranked now or a
// pass waits to go on, "" when the engine hasn't said.
func whyNoRanking(dir, account string) string {
	raw, err := os.ReadFile(filepath.Join(dir, vaultStatusFile))
	if err != nil {
		return ""
	}
	var st struct {
		State    string `json:"state"`
		Accounts []struct {
			Account string `json:"account"`
			Running bool   `json:"running"`
			Cut     bool   `json:"cut"`
		} `json:"accounts"`
	}
	if json.Unmarshal(raw, &st) != nil {
		return ""
	}
	if st.State == "off" {
		return "off"
	}
	for _, a := range st.Accounts {
		if a.Account == account && (a.Running || a.Cut) {
			return "working"
		}
	}
	return ""
}
