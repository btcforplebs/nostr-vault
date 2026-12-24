package box

import (
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"os"
	"regexp"
)

// hashedFile is a build file named by its own contents (assets/<name>-<hash>.js, as web-vault/public/sw.js reads
// them): a new build gives it a new name, so a copy never goes stale.
var hashedFile = regexp.MustCompile(`^/assets/[\w.-]+-[\w-]{8}\.[a-z0-9]+$`)

// webCaching writes how long a browser may keep the web file at clean, as nostrvault.app's nginx.conf does: a hashed
// build file for good, anything else (index.html, sw.js, icons) only after asking. With no rule a browser guessed from
// the file's date, and after an update went on opening the old app. It returns the request to serve.
//
// The question is answered by the file's contents (ETag), never its date: a package can give every version's files the
// same date (a Flatpak does), which would answer "not changed" to someone holding the old app.
func webCaching(w http.ResponseWriter, r *http.Request, clean, file string) *http.Request {
	if hashedFile.MatchString(clean) {
		w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
		return r
	}
	w.Header().Set("Cache-Control", "no-cache")
	if b, err := os.ReadFile(file); err == nil {
		sum := sha256.Sum256(b)
		w.Header().Set("ETag", `"`+hex.EncodeToString(sum[:16])+`"`)
	}
	r = r.Clone(r.Context())
	r.Header.Del("If-Modified-Since")
	return r
}
