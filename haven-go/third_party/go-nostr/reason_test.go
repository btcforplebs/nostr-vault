package nostr

import "testing"

func TestIsAuthRequired(t *testing.T) {
	for reason, want := range map[string]bool{
		"auth-required: sign in":             true,
		"auth-required:":                     true,
		"ERROR: auth-required: sign in":      true, // relay.nostr.net
		"error:auth-required: sign in":       true,
		"msg: auth-required: sign in":        true, // Publish's error
		"msg: ERROR: auth-required: sign in": true,
		"":                                   false,
		"auth-required":                      false,
		"error: this relay says auth-required: to strangers": false,
		"we send auth-required: when you must sign in":       false,
		"please note: auth-required: is what we send":        false,
		"error: relay: auth-required: sign in":               false, // one word, not two
		"blocked: auth-required: was ignored":                false,
		"msg: restricted: auth-required: not a member":       false,
		"Rate-Limited: auth-required: slow down":             false,
		"error: no-auth-required: come in":                   false,
		"failed to connect: auth-required: x":                false,
		"error:\nauth-required: x":                           false,
		"wss://relay.example: auth-required: x":              false,
		": auth-required: x":                                 false,
	} {
		if got := IsAuthRequired(reason); got != want {
			t.Errorf("%q: %v, want %v", reason, got, want)
		}
	}
	if !HasReason("ERROR: restricted: members only", "restricted") || HasReason("auth-required: x", "restricted") {
		t.Error("restricted is misread")
	}
}
