package box

import (
	"net/http"
	"net/url"
)

// The setup code lasts as long as the app and can add devices, so it must
// never cross the LAN in the clear. Archy's gate serves HTTP and HTTPS on the
// same port and says which in X-Forwarded-Proto, always its own value: a
// caller's is replaced. Forwarded, X-Forwarded-Host and X-Real-IP are passed
// on as sent, so they are never read.

// archyProto is how the visitor reached the gate: "http", "https", or "" when
// the gate didn't say, exactly once.
func archyProto(r *http.Request) string {
	if v := r.Header.Values("X-Forwarded-Proto"); len(v) == 1 && (v[0] == "http" || v[0] == "https") {
		return v[0]
	}
	return ""
}

// needHTTPS answers a setup page request that didn't come over HTTPS: a visit
// goes to the same host and port over HTTPS, a form is refused unread. No
// HSTS: it would cover every other app on the node's address.
func (s *ArchySetup) needHTTPS(w http.ResponseWriter, r *http.Request) {
	visit := r.Method == http.MethodGet || r.Method == http.MethodHead
	if visit && archyProto(r) == "http" && r.Host != "" {
		to := url.URL{Scheme: "https", Host: r.Host, Path: "/setup"}
		http.Redirect(w, r, to.String(), http.StatusFound)
		return
	}
	s.render(w, http.StatusForbidden, archyPage{View: "https"})
}
