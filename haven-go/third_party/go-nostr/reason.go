package nostr

import "strings"

// HAVEN PATCH: one reading of a relay's refusal, for every place that acts on it.

// reasonPrefixes are NIP-01's and NIP-42's machine-readable prefixes, without
// "error", which says nothing more about why.
var reasonPrefixes = []string{
	"auth-required", "blocked", "duplicate", "invalid", "mute", "pow", "rate-limited", "restricted",
}

// IsAuthRequired reports whether a CLOSED or OK false reason, or a Publish
// error made from one, asks for a NIP-42 sign-in.
func IsAuthRequired(reason string) bool { return HasReason(reason, "auth-required") }

// HasReason reports whether reason starts with prefix and a colon. Some relays
// put one word of their own in front (relay.nostr.net: "ERROR: auth-required:
// ..."), so one is allowed: a single word with a colon, and not another of the
// known prefixes. Words further into the text don't count.
func HasReason(reason, prefix string) bool {
	reason = strings.TrimPrefix(reason, "msg: ") // Publish's own
	if strings.HasPrefix(reason, prefix+":") {
		return true
	}
	word, rest, ok := strings.Cut(reason, ":")
	if !ok || word == "" || strings.ContainsFunc(word, notReasonWord) {
		return false
	}
	for _, p := range reasonPrefixes {
		if strings.EqualFold(word, p) {
			return false
		}
	}
	return strings.HasPrefix(strings.TrimLeft(rest, " "), prefix+":")
}

func notReasonWord(r rune) bool {
	return !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '-' || r == '_')
}
