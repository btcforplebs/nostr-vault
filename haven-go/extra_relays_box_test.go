//go:build !cshared && !(js && wasm)

package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"slices"
	"strings"
	"testing"
)

func TestBoxReadsAndSetsTheWellKnownRelaySwitch(t *testing.T) {
	s := testSwitch(t, false)
	ask := func(method, body string) (int, map[string]any) {
		t.Helper()
		mux := http.NewServeMux()
		handleBoxWellKnownRelays(mux, s)
		w := httptest.NewRecorder()
		mux.ServeHTTP(w, httptest.NewRequest(method, "/well-known-relays", strings.NewReader(body)))
		var out map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	same := func(when string, got map[string]any) {
		t.Helper()
		var app map[string]any
		_ = json.Unmarshal([]byte(s.json()), &app)
		if got["on"] != app["on"] || got["ready"] != app["ready"] || len(got["relays"].([]any)) != len(extraRelaysWellKnown) {
			t.Errorf("%s: %v, an app gets %v", when, got, app)
		}
	}
	code, got := ask("GET", "")
	same("at first", got)
	if code != 200 || got["on"] != false {
		t.Fatalf("at first: %d %v", code, got)
	}
	code, got = ask("POST", `{"on":true}`)
	same("set", got)
	if code != 200 || got["saved"] != true || got["on"] != true {
		t.Fatalf("set: %d %v", code, got)
	}
	// The engine starts again: the same file, nothing in memory.
	path := s.path()
	s = &extraSwitch{path: func() string { return path }, gate: newForegroundGate(false)}
	if _, got = ask("GET", ""); got["on"] != true {
		t.Fatalf("after a restart: %v", got)
	}
	for _, body := range []string{"", "{}", `{"on":"false"}`, `{"on":0}`, `{"on":null}`, "off"} {
		if code, _ := ask("POST", body); code != 400 {
			t.Errorf("%q: %d, want 400", body, code)
		}
	}
	if _, got = ask("GET", ""); got["on"] != true {
		t.Fatal("a bad request changed the setting")
	}
	if _, got = ask("POST", `{"on":false}`); got["saved"] != true || got["on"] != false {
		t.Fatalf("switched off: %v", got)
	}
	// It can't be saved: it says so.
	if err := os.WriteFile(path, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	s.path = func() string { return path + "/x" }
	if _, got = ask("POST", `{"on":true}`); got["saved"] != false || got["on"] != false {
		t.Errorf("not saved: %v", got)
	}
}

func TestBoxControlHasTheWellKnownRelaySwitch(t *testing.T) {
	t.Setenv("DATABASE_PATH", t.TempDir()+"/data/")
	w := httptest.NewRecorder()
	boxControl(t.Context(), nil).ServeHTTP(w, httptest.NewRequest("GET", "/well-known-relays", nil))
	var got extraSwitchView
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil || w.Code != 200 || got.On || !got.Ready || !slices.Equal(got.Relays, extraRelaysWellKnown) {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
}
