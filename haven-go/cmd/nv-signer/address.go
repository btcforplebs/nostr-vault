package main

import (
	"errors"
	"net/netip"
	"net/url"
	"regexp"
	"strings"

	"golang.org/x/text/unicode/norm"
)

// Mesh addresses. The account key never signs a mesh step: the box's own
// mesh key does those. So a login for a mesh address is refused, however it
// is spelled.

var errAddress = errors.New("unclear address")

var plainHost = regexp.MustCompile(`^[a-z0-9_-]+(\.[a-z0-9_-]+)*\.?$`)

// Unique local addresses. A mesh address is one (fd…), made from its npub.
var meshIPv6 = netip.MustParsePrefix("fc00::/7")

// readAddress reads a URL strictly. Whatever a browser and Go could read two
// ways is refused: a user name, a backslash, spaces, percent signs or letters
// outside a-z in the host.
func readAddress(raw string, schemes ...string) (*url.URL, string, error) {
	for _, r := range raw {
		if r <= ' ' || r == 0x7f || r == '\\' {
			return nil, "", errAddress
		}
	}
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" || u.User != nil || u.Opaque != "" || strings.Contains(u.Host, "@") {
		return nil, "", errAddress
	}
	known := false
	for _, s := range schemes {
		known = known || u.Scheme == s
	}
	host, err := readHost(u.Hostname())
	if !known || err != nil {
		return nil, "", errAddress
	}
	return u, host, nil
}

func readHost(h string) (string, error) {
	if ip, err := netip.ParseAddr(h); err == nil && ip.Zone() == "" {
		return ip.Unmap().String(), nil
	}
	h = strings.ToLower(h)
	if !plainHost.MatchString(h) {
		return "", errAddress
	}
	return strings.TrimSuffix(h, "."), nil
}

// isMeshHost: a .fips name, an npub as the whole name, this box's own npub
// anywhere in it, or a mesh IPv6. Another npub in front of a normal domain is
// fine: public media servers give each person such a name.
func (a *account) isMeshHost(host string) bool {
	if ip, err := netip.ParseAddr(host); err == nil {
		return meshIPv6.Contains(ip)
	}
	labels := strings.Split(host, ".")
	last := labels[len(labels)-1]
	if last == "fips" || strings.HasPrefix(last, "npub1") {
		return true
	}
	for _, l := range labels {
		if a.boxNpub != "" && (l == a.boxNpub || l == a.boxHex) {
			return true
		}
	}
	return false
}

// isMeshEntry is the same question for a line in the media server list,
// where fipsmesh:// lets a device in. This one reads loosely: it only decides
// whether to ask.
func (a *account) isMeshEntry(value string) bool {
	v := strings.ToLower(strings.TrimSpace(norm.NFKC.String(value)))
	if strings.Contains(v, "fipsmesh") {
		return true
	}
	_, host, err := readAddress(v, "http", "https", "ws", "wss")
	if err != nil {
		return strings.Contains(v, "fips") || strings.Contains(v, "npub1")
	}
	return a.isMeshHost(host)
}
