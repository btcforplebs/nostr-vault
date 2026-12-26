package main

import (
	"net/url"
	"path"
	"strconv"
	"strings"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// Logins: to a relay (22242), a media server (24242) and a website or this
// vault's own settings (27235). Each says where it goes, and that place is
// checked. So is its date: one signed now for later would work after the
// window has closed.

// quietVault are the vault requests that change nothing that matters: work it
// does anyway, started now. Reading (GET) is quiet too. All others are asked,
// also ones added to the vault later.
var quietVault = map[string]bool{
	"POST imports/run": true, "POST imports/cancel": true, "POST trust/refresh": true, "POST sync/now": true,
	"POST backups/now": true, "POST pair/cancel": true, "PUT media/auto-mirror": true,
	"POST media/auto-mirror/run": true, "POST media/copy/check": true, "POST media/copy": true,
}

func (a *account) decideLogin(ev *nostr.Event, now time.Time) (*failure, []reason) {
	if at := int64(ev.CreatedAt); at < now.Add(-dateSlack).Unix() || at > now.Add(dateSlack).Unix() {
		return fail("wrong_date", "This login isn't dated now."), nil
	}
	switch ev.Kind {
	case kindRelayLogin:
		relay, ok := onlyTag(ev, "relay")
		if !ok {
			return unclearLogin(), nil
		}
		_, _, no := a.loginAddress(relay, "ws", "wss")
		return no, nil
	case kindMediaLogin:
		return a.decideMediaLogin(ev, now)
	}
	raw, ok := onlyTag(ev, "u")
	method, okMethod := onlyTag(ev, "method")
	if !ok || !okMethod {
		return unclearLogin(), nil
	}
	u, host, no := a.loginAddress(raw, "http", "https")
	if no != nil {
		return no, nil
	}
	if route, vault := vaultRoute(u); vault {
		call := strings.ToUpper(method) + " " + route
		if !quietVault[call] && (route == "" || !strings.HasPrefix(call, "GET ")) {
			return nil, []reason{{Code: "vault_admin", Kind: ev.Kind, Detail: shown(host + " " + call)}}
		}
	}
	if site := a.otherSite(ev); site != "" && !a.copies.knowsSite(site) {
		return nil, []reason{{Code: "site_login", Kind: ev.Kind, Detail: shown(site)}}
	}
	return nil, nil
}

// otherSite is the website a login that can change something there is for:
// scheme, name and port. It is empty for reading (GET), for a vault's own
// settings and for any other event.
func (a *account) otherSite(ev *nostr.Event) string {
	raw, _ := onlyTag(ev, "u")
	method, _ := onlyTag(ev, "method")
	if ev.Kind != kindHTTPLogin || strings.EqualFold(method, "GET") {
		return ""
	}
	u, host, no := a.loginAddress(raw, "http", "https")
	if no != nil {
		return ""
	}
	if _, vault := vaultRoute(u); vault {
		return ""
	}
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	if port := u.Port(); port != "" && !(u.Scheme == "https" && port == "443") && !(u.Scheme == "http" && port == "80") {
		host += ":" + port
	}
	return u.Scheme + "://" + host
}

// decideMediaLogin needs a server tag, so a token taken by one server can't
// be used on another, and an end, so it can't be kept for later.
func (a *account) decideMediaLogin(ev *nostr.Event, now time.Time) (no *failure, why []reason) {
	servers := 0
	var actions []string
	for _, t := range ev.Tags {
		if len(t) == 0 {
			continue
		}
		switch t[0] {
		case "server":
			if len(t) < 2 {
				return unclearLogin(), nil
			}
			// A plain domain (BUD-11), or the server's address.
			address := t[1]
			if !strings.Contains(address, "://") {
				address = "https://" + address
			}
			if _, _, no := a.loginAddress(address, "http", "https"); no != nil {
				return no, nil
			}
			servers++
		case "t":
			actions = append(actions, strings.Join(t[1:], " "))
		}
	}
	if servers == 0 {
		return fail("no_server", "This media login doesn't say which server it is for."), nil
	}
	if len(actions) != 1 {
		return unclearLogin(), nil
	}
	if !endsSoon(ev, now) {
		return fail("wrong_date", "This media login doesn't end within the hour."), nil
	}
	switch actions[0] {
	case "upload", "list", "get":
		return nil, nil
	case "delete":
		return nil, []reason{{Code: "delete_media", Kind: ev.Kind}}
	}
	return nil, []reason{{Code: "media_action", Kind: ev.Kind, Detail: shown(actions[0])}}
}

// endsSoon: exactly one end, in plain digits, so every server reads the same.
func endsSoon(ev *nostr.Event, now time.Time) bool {
	value, ok := onlyTag(ev, "expiration")
	if !ok {
		return false
	}
	end, err := strconv.ParseInt(value, 10, 64)
	return err == nil && end >= 0 && strconv.FormatInt(end, 10) == value && end <= now.Add(maxMediaLogin+dateSlack).Unix()
}

func unclearLogin() *failure {
	return fail("unclear_login", "This login doesn't say clearly where it goes.")
}

func (a *account) loginAddress(raw string, schemes ...string) (*url.URL, string, *failure) {
	u, host, err := readAddress(raw, schemes...)
	if err != nil {
		return nil, "", unclearLogin()
	}
	if a.isMeshHost(host) {
		return nil, "", fail("mesh", "Your account key doesn't log in to mesh addresses.")
	}
	return u, host, nil
}

// onlyTag is the value of the one tag with this name. With two, the reader
// could go by either.
func onlyTag(ev *nostr.Event, name string) (value string, ok bool) {
	for _, t := range ev.Tags {
		if len(t) == 0 || t[0] != name {
			continue
		}
		if ok || len(t) < 2 {
			return "", false
		}
		value, ok = t[1], true
	}
	return value, ok
}

// vaultRoute is the part after /api/box/ of a vault address. A path written
// in an unusual way (escapes, dots, doubled slashes, capitals) comes back
// with an empty route, which is always asked about.
func vaultRoute(u *url.URL) (route string, vault bool) {
	const base = "/api/box/"
	plain := u.Path
	for range 3 {
		if again, err := url.PathUnescape(plain); err == nil {
			plain = again
		}
	}
	plain = strings.ToLower(path.Clean("/"+plain)) + "/"
	at := strings.Index(plain, base)
	if at < 0 {
		return "", false
	}
	if u.EscapedPath()+"/" != plain {
		return "", true
	}
	return strings.TrimSuffix(plain[at+len(base):], "/"), true
}
