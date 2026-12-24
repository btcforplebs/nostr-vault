package box

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

const forGood = "public, max-age=31536000, immutable"

func getWeb(h http.Handler, path string, header map[string]string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(http.MethodGet, path, nil)
	for k, v := range header {
		r.Header.Set(k, v)
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, r)
	return rec
}

func TestWebAppCaching(t *testing.T) {
	web := t.TempDir()
	os.Mkdir(filepath.Join(web, "assets"), 0o755)
	files := map[string]string{"index.html": "app 1", "sw.js": "worker", "haven.js": "x",
		"assets/index-DLc4Z53H.js": "js", "assets/haven-B_x-9aZ1.wasm": "wasm", "assets/plain.js": "no hash"}
	for name, body := range files {
		os.WriteFile(filepath.Join(web, name), []byte(body), 0o644)
	}
	writeWebHeaders(t, web)
	h, err := WebApp(web)
	if err != nil {
		t.Fatal(err)
	}
	for path, want := range map[string]string{
		"/": "no-cache", "/settings/relays": "no-cache", "/sw.js": "no-cache", "/haven.js": "no-cache", "/assets/plain.js": "no-cache",
		"/assets/index-DLc4Z53H.js": forGood, "/assets/haven-B_x-9aZ1.wasm": forGood,
	} {
		rec := getWeb(h, path, nil)
		if rec.Code != 200 || rec.Header().Get("Cache-Control") != want {
			t.Errorf("%s: %d, Cache-Control %q, want %q", path, rec.Code, rec.Header().Get("Cache-Control"), want)
		}
	}
	// A build file this version doesn't have must not be remembered as missing for good.
	if rec := getWeb(h, "/assets/index-AAAAAAAA.js", nil); rec.Code != 404 || rec.Header().Get("Cache-Control") == forGood {
		t.Errorf("a missing build file: %d, Cache-Control %q", rec.Code, rec.Header().Get("Cache-Control"))
	}
}

// An update whose files carry the old ones' date (a Flatpak's all do) still reaches a browser holding the old app.
func TestWebAppUpdateWithTheSameDate(t *testing.T) {
	web := t.TempDir()
	index := filepath.Join(web, "index.html")
	date := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	put := func(body string) {
		os.WriteFile(index, []byte(body), 0o644)
		os.Chtimes(index, date, date)
	}
	put("app 1")
	writeWebHeaders(t, web)
	h, err := WebApp(web)
	if err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{"/", "/settings"} {
		put("app 1")
		first := getWeb(h, path, nil)
		tag := first.Header().Get("ETag")
		if tag == "" {
			t.Fatalf("%s: no ETag", path)
		}
		if rec := getWeb(h, path, map[string]string{"If-None-Match": tag}); rec.Code != 304 {
			t.Errorf("%s unchanged: %d, want 304", path, rec.Code)
		}
		put("app 2")
		for name, header := range map[string]map[string]string{
			"by ETag": {"If-None-Match": tag, "If-Modified-Since": date.Format(http.TimeFormat)},
			"by date": {"If-Modified-Since": date.Format(http.TimeFormat)}, // a copy kept from before there was an ETag
		} {
			if rec := getWeb(h, path, header); rec.Code != 200 || rec.Body.String() != "app 2" {
				t.Errorf("%s updated, asked %s: %d %q, want the new app", path, name, rec.Code, rec.Body.String())
			}
		}
	}
}
