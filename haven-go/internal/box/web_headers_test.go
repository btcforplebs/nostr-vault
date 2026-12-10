package box

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

// The shape web-vault's build writes (src/security/headers.js hostHeaders), cut down.
const testHeaders = `{
  "headers": {
    "Content-Security-Policy": "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; frame-ancestors 'self'",
    "X-Frame-Options": "SAMEORIGIN",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer"
  },
  "files": { "napplet-frame.html": { "Content-Security-Policy": "default-src 'none'; frame-ancestors 'self'; sandbox allow-scripts" } }
}`

func writeWebHeaders(t *testing.T, dir string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, HeadersFile), []byte(testHeaders), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestWebAppSendsSecurityHeaders(t *testing.T) {
	web := t.TempDir()
	os.WriteFile(filepath.Join(web, "index.html"), []byte("app"), 0o644)
	os.WriteFile(filepath.Join(web, "app.js"), []byte("js"), 0o644)
	os.WriteFile(filepath.Join(web, "napplet-frame.html"), []byte("loader"), 0o644)
	writeWebHeaders(t, web)
	h, err := WebApp(web)
	if err != nil {
		t.Fatal(err)
	}
	const appCSP = "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; frame-ancestors 'self'"
	const loaderCSP = "default-src 'none'; frame-ancestors 'self'; sandbox allow-scripts"
	for _, c := range []struct {
		path, csp string
		code      int
	}{
		{"/", appCSP, 200},
		{"/index.html", appCSP, 301}, // FileServer sends /index.html on to /
		{"/app.js", appCSP, 200},
		{"/settings/relays", appCSP, 200}, // the app shell for one of its routes
		{"/missing.js", appCSP, 404},
		{"/napplet-frame.html", loaderCSP, 200},
		{"/sub/../napplet-frame.html", loaderCSP, 200},
	} {
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, c.path, nil))
		if rec.Code != c.code {
			t.Errorf("%s: code %d, want %d", c.path, rec.Code, c.code)
		}
		got := rec.Header()
		if got.Get("Content-Security-Policy") != c.csp {
			t.Errorf("%s: CSP %q, want %q", c.path, got.Get("Content-Security-Policy"), c.csp)
		}
		for k, v := range map[string]string{"X-Frame-Options": "SAMEORIGIN", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer"} {
			if got.Get(k) != v {
				t.Errorf("%s: %s %q, want %q", c.path, k, got.Get(k), v)
			}
		}
	}
}

func TestWebAppRefusesNoCSP(t *testing.T) {
	web := t.TempDir()
	os.WriteFile(filepath.Join(web, "index.html"), []byte("app"), 0o644)
	if _, err := WebApp(web); err == nil {
		t.Fatal("a web app with no nv-headers.json was served")
	}
	for _, bad := range []string{`{`, `{"headers":{"X-Frame-Options":"DENY"}}`, `{"headers":{"Content-Security-Policy":"default-src 'self'"},"files":{"napplet-frame.html":{}}}`} {
		os.WriteFile(filepath.Join(web, HeadersFile), []byte(bad), 0o644)
		if _, err := WebApp(web); err == nil {
			t.Errorf("served with %s", bad)
		}
	}
}
