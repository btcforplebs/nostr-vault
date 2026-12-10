package box

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// HeadersFile is what the web app's build writes next to index.html: the security
// headers every response carries, and a file's own on top (the napplet loader's
// CSP). Its one source is web-vault/src/security/headers.js, which nostrvault.app's
// nginx.conf matches too, so the box and NV for Linux send what the site sends.
const HeadersFile = "nv-headers.json"

type webHeaders struct {
	Headers map[string]string            `json:"headers"`
	Files   map[string]map[string]string `json:"files"`
	// Napplet: a request on a napplet's own origin (Host n-<id>.localhost:PORT, web-vault src/napplet/origin.js)
	// gets only these files under Base, with only their headers, {{self}} and {{vault}} filled in per request.
	Napplet struct {
		Base  string                       `json:"base"`
		Files map[string]map[string]string `json:"files"`
	} `json:"napplet"`
}

// nappletHost is web-vault's NAPPLET_LABEL on a loopback parent: the only napplet origins the app ever makes for a
// page that isn't on a configured napplet host (origin.js nappletOrigin), so the only ones havend answers.
var nappletHost = regexp.MustCompile(`^n-[0-9a-f]{32}\.((localhost)(:[0-9]+)?)$`)

// nappletParent is the vault host a napplet-origin Host belongs to ("localhost:8080"), or "" when Host isn't one.
func nappletParent(host string) string {
	m := nappletHost.FindStringSubmatch(strings.ToLower(host))
	if m == nil {
		return ""
	}
	return m[1]
}

// nappletFile writes a napplet origin's headers for clean and reports whether it serves that file; everything
// else there is a 404 (never the app, and never the app's headers: its X-Frame-Options would stop the frame).
func (h *webHeaders) nappletFile(w http.ResponseWriter, host, parent, clean string) (string, bool) {
	name, ok := strings.CutPrefix(clean, h.Napplet.Base)
	fh := h.Napplet.Files[name]
	if !ok || fh == nil {
		return "", false
	}
	vault := "http://" + parent
	if strings.HasPrefix(parent, "localhost") {
		vault += " http://127.0.0.1" + strings.TrimPrefix(parent, "localhost")
	}
	fill := strings.NewReplacer("{{self}}", "http://"+strings.ToLower(host), "{{vault}}", vault)
	for k, v := range fh {
		w.Header().Set(k, fill.Replace(v))
	}
	return name, true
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
	// The napplet loader must come with its own policy; a build from before napplet origins has no napplet part,
	// and then a napplet origin serves nothing.
	if h.Napplet.Base == "" && len(h.Napplet.Files) > 0 || h.Napplet.Base != "" && !strings.HasPrefix(h.Napplet.Base, "/") {
		return nil, fmt.Errorf("web app %s: %s: bad napplet base %q", dir, HeadersFile, h.Napplet.Base)
	}
	for name, fh := range h.Napplet.Files {
		if strings.HasSuffix(name, ".html") && !strings.Contains(fh["Content-Security-Policy"], "frame-ancestors {{vault}}") {
			return nil, fmt.Errorf("web app %s: %s: napplet %s has no frame-ancestors {{vault}} policy", dir, HeadersFile, name)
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
