package box

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
)

// HeadersFile is what the web app's build writes next to index.html: the security
// headers every response carries, and a file's own on top (the napplet loader's
// CSP). Its one source is web-vault/src/security/headers.js, which nostrvault.app's
// nginx.conf matches too, so the box and NV for Linux send what the site sends.
const HeadersFile = "nv-headers.json"

type webHeaders struct {
	Headers map[string]string            `json:"headers"`
	Files   map[string]map[string]string `json:"files"`
}

// loadWebHeaders reads dir's HeadersFile. A web app without one, or one with no
// Content-Security-Policy, is refused: served bare it would run with no CSP.
func loadWebHeaders(dir string) (*webHeaders, error) {
	b, err := os.ReadFile(filepath.Join(dir, HeadersFile))
	if err != nil {
		return nil, fmt.Errorf("web app %s has no %s (build it with web-vault's npm run build): %w", dir, HeadersFile, err)
	}
	var h webHeaders
	if err := json.Unmarshal(b, &h); err != nil {
		return nil, fmt.Errorf("web app %s: %s: %w", dir, HeadersFile, err)
	}
	if h.Headers["Content-Security-Policy"] == "" {
		return nil, errors.New("web app " + dir + ": " + HeadersFile + " has no Content-Security-Policy")
	}
	for name, fh := range h.Files {
		if fh["Content-Security-Policy"] == "" {
			return nil, fmt.Errorf("web app %s: %s: %s has no Content-Security-Policy", dir, HeadersFile, name)
		}
	}
	return &h, nil
}

// set writes the headers for the file at clean (a cleaned "/…" path) before the
// response starts. Set on 404s and the app shell too.
func (h *webHeaders) set(w http.ResponseWriter, clean string) {
	for k, v := range h.Headers {
		w.Header().Set(k, v)
	}
	if len(clean) > 1 {
		for k, v := range h.Files[clean[1:]] {
			w.Header().Set(k, v)
		}
	}
}
