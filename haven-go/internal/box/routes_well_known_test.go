package box

import (
	"encoding/json"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// fakeWellKnownEngine answers the engine's control socket as
// extra_relays_box.go does, and counts what reaches it.
type fakeWellKnownEngine struct {
	asked    atomic.Int32
	on, full atomic.Bool
}

func startWellKnownEngine(t *testing.T, api *API) *fakeWellKnownEngine {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "nvw") // unix socket paths are short
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	api.EngineControl = EngineCopy{Socket: filepath.Join(dir, "e.sock")}
	l, err := net.Listen("unix", api.EngineControl.Socket)
	if err != nil {
		t.Fatal(err)
	}
	f := &fakeWellKnownEngine{}
	mux := http.NewServeMux()
	mux.HandleFunc("/well-known-relays", func(w http.ResponseWriter, r *http.Request) {
		f.asked.Add(1)
		out := map[string]any{"ready": true, "relays": []string{"wss://one.example", "wss://two.example"}}
		if r.Method == http.MethodPost {
			var in struct{ On bool }
			_ = json.NewDecoder(r.Body).Decode(&in)
			out["saved"] = !f.full.Load()
			if !f.full.Load() {
				f.on.Store(in.On)
			}
		}
		out["on"] = f.on.Load()
		_ = json.NewEncoder(w).Encode(out)
	})
	srv := &http.Server{Handler: mux}
	go srv.Serve(l)
	t.Cleanup(func() { srv.Close() })
	return f
}

// Two equal requests in one second carry the same proof, and the second is
// refused as a replay: the bodies below differ by a space.
const wellKnownPath = "/api/box/well-known-relays"

func TestWellKnownRelaysFirstAccountReadsAndSets(t *testing.T) {
	srv, owner, _, api := signedInAPI(t)
	engine := startWellKnownEngine(t, api)
	st, out := call(t, srv, &owner, "GET", wellKnownPath, nil)
	if _, set := out["saved"]; st != 200 || out["on"] != false || out["ready"] != true || len(out["relays"].([]any)) != 2 || set {
		t.Fatalf("read: %d %v", st, out)
	}
	for _, on := range []bool{true, false} {
		if st, out = call(t, srv, &owner, "POST", wellKnownPath, jsonBody(map[string]bool{"on": on})); st != 200 || out["saved"] != true || out["on"] != on {
			t.Fatalf("set %v: %d %v", on, st, out)
		}
	}
	engine.full.Store(true)
	if st, out = call(t, srv, &owner, "POST", wellKnownPath, []byte(`{"on": true}`)); st != 200 || out["saved"] != false || out["on"] != false {
		t.Fatalf("not saved: %d %v", st, out)
	}
	asked := engine.asked.Load()
	for _, body := range []string{"", "{}", `{"on":1}`, `{"on":"true"}`, "on"} {
		if st, _ := call(t, srv, &owner, "POST", wellKnownPath, []byte(body)); st != 400 {
			t.Errorf("%q: %d, want 400", body, st)
		}
	}
	if engine.asked.Load() != asked {
		t.Error("a bad request reached the engine")
	}
}

func TestWellKnownRelaysRefusedToEveryoneElse(t *testing.T) {
	srv, owner, member, api := signedInAPI(t)
	engine := startWellKnownEngine(t, api)
	stranger := newTestKey(t)
	on := []byte(`{"on":true}`)
	for _, method := range []string{"GET", "POST"} {
		for name, c := range map[string]struct {
			who  *testKey
			want int
		}{"nobody signed in": {nil, 401}, "a signed-in account that isn't the first": {&member, 403}, "a stranger": {&stranger, 403}} {
			if st, out := call(t, srv, c.who, method, wellKnownPath, on); st != c.want || out["relays"] != nil || out["on"] != nil {
				t.Errorf("%s, %s: %d %v, want %d", method, name, st, out, c.want)
			}
		}

		// Another website: it can't sign as the owner. The browser sends no
		// proof for it, one made for that website's own address is no good
		// here, nor is one made for reading when it sets, and the browser is
		// never told that the website may ask.
		body := on
		if method == "GET" {
			body = nil
		}
		other := map[string]string{"GET": "POST", "POST": "GET"}[method]
		for name, proof := range map[string]string{
			"no proof":                  "",
			"a proof for the website":   owner.authHeader(t, method, "https://evil.example"+wellKnownPath, body, time.Now()),
			"a proof for another route": owner.authHeader(t, method, srv.URL+"/api/box/status", body, time.Now()),
			"a proof for " + other:      owner.authHeader(t, other, srv.URL+wellKnownPath, body, time.Now()),
		} {
			req, _ := http.NewRequest(method, srv.URL+wellKnownPath, strings.NewReader(string(body)))
			req.Header.Set("Origin", "https://evil.example")
			req.Header.Set("Content-Type", "text/plain") // needs no preflight
			if proof != "" {
				req.Header.Set("Authorization", proof)
			}
			if resp := do(t, req); resp.StatusCode != 401 || resp.Header.Get("Access-Control-Allow-Origin") != "" {
				t.Errorf("%s from another website with %s: %d %v", method, name, resp.StatusCode, resp.Header)
			}
		}
		pre, _ := http.NewRequest("OPTIONS", srv.URL+wellKnownPath, nil)
		pre.Header.Set("Origin", "https://evil.example")
		pre.Header.Set("Access-Control-Request-Method", method)
		pre.Header.Set("Access-Control-Request-Headers", "authorization")
		if resp := do(t, pre); resp.StatusCode < 400 || resp.Header.Get("Access-Control-Allow-Origin") != "" || resp.Header.Get("Access-Control-Allow-Headers") != "" {
			t.Errorf("another website was told it may send a proof: %d %v", resp.StatusCode, resp.Header)
		}
	}
	if n := engine.asked.Load(); n != 0 || engine.on.Load() {
		t.Errorf("%d refused requests reached the engine", n)
	}
}

func do(t *testing.T, req *http.Request) *http.Response {
	t.Helper()
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	return resp
}

func TestWellKnownRelaysWhileTheVaultMovesOrIsDown(t *testing.T) {
	srv, owner, _, api := signedInAPI(t)
	if st, _ := call(t, srv, &owner, "GET", wellKnownPath, nil); st != 503 {
		t.Errorf("read with no engine: %d, want 503", st)
	}
	if st, out := call(t, srv, &owner, "POST", wellKnownPath, []byte(`{"on":true}`)); st != 503 || strings.Contains(httpError(out), "sock") {
		t.Errorf("set with no engine: %d %v, want 503", st, out)
	}
	engine := startWellKnownEngine(t, api)
	api.Mover.mu.Lock()
	api.Mover.busy, api.Mover.state = true, &MoveState{Phase: "copying"}
	api.Mover.mu.Unlock()
	if st, _ := call(t, srv, &owner, "POST", wellKnownPath, []byte(`{"on": true}`)); st != 409 || engine.asked.Load() != 0 {
		t.Errorf("set during a move: %d, want 409", st)
	}
}

func httpError(out map[string]any) string { s, _ := out["error"].(string); return s }
