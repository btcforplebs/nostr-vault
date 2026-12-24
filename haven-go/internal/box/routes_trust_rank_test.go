package box

import (
	"compress/gzip"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/barrydeen/haven/pkg/trustrank"
)

const rankPath = "/api/box/trust-rank"

func rankFile(account string, built int) string {
	return fmt.Sprintf(`{"account":%q,"builtAt":%d,"version":2,"params":{},"maxHop":4,"people":[[%q,100,1],[%q,20,3],[%q,70,3]],"viewBar":55,"globe":[[%q,70,3,%q]]}`,
		account, built, strings.Repeat("1", 64), strings.Repeat("2", 64), strings.Repeat("3", 64), strings.Repeat("3", 64), strings.Repeat("1", 64))
}

// The box's first account gets its own ranking, cut as a phone's is; an
// answer in words when there is none, nothing newer, or a damaged one.
func TestTrustRankForTheFirstAccount(t *testing.T) {
	srv, owner, _, api := signedInAPI(t)
	dir := api.Mover.Engine.VaultDir()
	n := 0
	ask := func(since int) map[string]any {
		t.Helper()
		n++ // another URL each time, or the same second's proof is a replay
		st, out := call(t, srv, &owner, "GET", fmt.Sprintf("%s?since=%d&n=%d", rankPath, since, n), nil)
		if st != 200 {
			t.Fatalf("%d %v", st, out)
		}
		return out
	}
	status := func(s string) { os.WriteFile(filepath.Join(dir, vaultStatusFile), []byte(s), 0o600) }
	for s, why := range map[string]string{
		"": "", "{": "", `{"state":"off","accounts":[]}`: "off", `{"state":"idle","accounts":[{"account":"` + owner.pk + `"}]}`: "",
		`{"state":"running","accounts":[{"account":"` + owner.pk + `","running":true}]}`:         "working",
		`{"state":"paused","accounts":[{"account":"` + owner.pk + `","cut":true}]}`:              "working",
		`{"state":"running","accounts":[{"account":"` + newTestKey(t).pk + `","running":true}]}`: "",
	} {
		status(s)
		if out := ask(0); out["state"] != "none" || out["why"] != why {
			t.Errorf("status %q: %v, want %q", s, out, why)
		}
	}
	path := trustrank.ResultPath(dir, owner.pk)
	os.WriteFile(path, []byte(rankFile(owner.pk, 500)), 0o600)
	out := ask(0)
	rank, _ := out["ranking"].(map[string]any)
	if out["state"] != "ready" || out["builtAt"].(float64) != 500 || rank["account"] != owner.pk || len(rank["people"].([]any)) != 2 || rank["floor"].(float64) != 45 {
		t.Fatalf("ready: %v", out)
	}
	if out = ask(499); out["state"] != "ready" {
		t.Fatalf("an older one here: %v", out)
	}
	for _, since := range []int{500, 501} {
		if out = ask(since); out["state"] != "same" || out["ranking"] != nil || out["builtAt"].(float64) != 500 {
			t.Fatalf("since %d: %v", since, out)
		}
	}
	good := rankFile(owner.pk, 500)
	for name, bad := range map[string]string{"cut short": good[:len(good)-90], "another account's": rankFile(newTestKey(t).pk, 500), "not JSON": "x"} {
		os.WriteFile(path, []byte(bad), 0o600)
		if out = ask(0); out["state"] != "damaged" || out["ranking"] != nil {
			t.Errorf("%s: %v", name, out)
		}
	}
}

// Nobody else gets it: not an added account, even for its own ranking, a
// stranger, or someone with no proof.
func TestTrustRankForNobodyElse(t *testing.T) {
	srv, owner, member, api := signedInAPI(t)
	dir := api.Mover.Engine.VaultDir()
	stranger := newTestKey(t)
	for _, k := range []string{owner.pk, member.pk, stranger.pk} {
		os.WriteFile(trustrank.ResultPath(dir, k), []byte(rankFile(k, 500)), 0o600)
	}
	for name, c := range map[string]struct {
		k    *testKey
		want int
	}{"added account": {&member, 403}, "stranger": {&stranger, 403}, "nobody": {nil, 401}} {
		st, out := call(t, srv, c.k, "GET", rankPath, nil)
		if st != c.want || out["ranking"] != nil || out["state"] != nil || out["builtAt"] != nil {
			t.Errorf("%s: %d %v", name, st, out)
		}
	}
}

func TestTrustRankIsZippedForABrowser(t *testing.T) {
	srv, owner, _, api := signedInAPI(t)
	os.WriteFile(trustrank.ResultPath(api.Mover.Engine.VaultDir(), owner.pk), []byte(rankFile(owner.pk, 500)), 0o600)
	req, _ := http.NewRequest("GET", srv.URL+rankPath, nil)
	req.Header.Set("Authorization", owner.authHeader(t, "GET", srv.URL+rankPath, nil, time.Now()))
	req.Header.Set("Accept-Encoding", "gzip, deflate") // set by hand, so the client leaves it zipped
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.Header.Get("Content-Encoding") != "gzip" || resp.Header.Get("Cache-Control") != "no-store" {
		t.Fatalf("headers: %v", resp.Header)
	}
	z, err := gzip.NewReader(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	var out struct {
		State   string
		Ranking trustrank.ResultFile
	}
	if err := json.NewDecoder(z).Decode(&out); err != nil || out.State != "ready" || out.Ranking.Account != owner.pk {
		t.Fatalf("%v %+v", err, out)
	}
}
