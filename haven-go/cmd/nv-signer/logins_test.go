package main

import (
	"strconv"
	"strings"
	"testing"
)

// Every way to spell a mesh address, in all three logins.
func TestMeshLoginsRefused(t *testing.T) {
	b := newBench(t)
	boxHex := somePubkey(t)
	box := npub(t, boxHex)
	b.open(map[string]any{"boxNpub": box})
	for _, host := range []string{
		box + ".fips", box + ".FIPS", box + ".fips.", box + ".Fips:8080", "a.b.fips", "fips", "fips.",
		box + "%2efips", box + ".%66ips", box + ".fi%70s", box + ".ｆｉｐｓ", box + "．fips", box + "。fips", box + "｡fips",
		box + ".f\u00adips", box + ".fi\u200bps", box + "..fips",
		"relay.example@" + box + ".fips", "a:b@" + box + ".fips", box + ".fips@relay.example", "relay.example\\@" + box + ".fips",
		box, strings.ToUpper(box), box + ":8080", box + ".", npub(t, somePubkey(t)), box + ".example.com", "x." + box + ".example.com", boxHex, boxHex + ".example.com",
		"[fd00::1]", "[fd13:2f39:a98c:31b::1]:8080", "[FD00::1]", "[fc00::1]", "[fd00::1%25fips0]", "[fd00:0:0:0:0:0:0:1]", "[::ffff:fd00:1]x",
		"relay.example\t.fips", "relay.example .fips", "",
	} {
		for what, r := range map[string]response{
			"relay":     b.sign(22242, "", []string{"relay", "ws://" + host + "/"}, []string{"challenge", "x"}),
			"media url": b.sign(24242, "", []string{"t", "upload"}, []string{"server", "http://" + host + "/"}),
			"media":     b.sign(24242, "", []string{"t", "upload"}, []string{"server", host}),
			"web":       b.sign(27235, "", []string{"u", "http://" + host + "/x"}, []string{"method", "GET"}),
		} {
			if got := outcome(r); got != "no:mesh" && got != "no:unclear_login" {
				t.Errorf("%s login to %q: %s", what, host, got)
			}
		}
	}
	for _, raw := range []string{"fipsmesh://" + box + "/", "FIPSMESH://" + box, "fips://" + box, "relay.example", "//relay.example", "file:///etc", "ws:relay.example", "http:/relay.example"} {
		b.want(raw, b.sign(22242, "", []string{"relay", raw}, []string{"challenge", "x"}), "no:unclear_login")
		b.want(raw, b.sign(27235, "", []string{"u", raw}, []string{"method", "GET"}), "no:unclear_login")
	}
	// The plain spellings are known as the mesh, not only as unclear.
	for _, host := range []string{box + ".fips", box + ".FIPS.", box, box + ".example.com", "[fd00::1]"} {
		b.want(host, b.sign(22242, "", []string{"relay", "ws://" + host}, []string{"challenge", "x"}), "no:mesh")
	}
	b.want("pairing message", b.sign(21195, "x", []string{"p", boxHex}), "no:mesh")
	for _, op := range []string{"encrypt", "decrypt"} {
		b.want(op+" with the box's mesh key", b.do(map[string]any{"op": op, "pubkey": b.pubkey, "peer": boxHex, "scheme": "nip44", "text": "x"}), "no:mesh")
	}
}

func TestNormalLoginsSigned(t *testing.T) {
	b := newBench(t)
	b.open(map[string]any{"boxNpub": npub(t, somePubkey(t))})
	for _, u := range []string{
		"wss://relay.example", "wss://relay.example:444/path?x=1", "ws://localhost:8080", "ws://127.0.0.1:8080/inbox", "ws://192.168.1.5:8080/",
		"ws://[::1]:8080", "wss://[2001:db8::1]/", "wss://fips.example", "wss://notfips", "wss://RELAY.example.", "ws://box.local:8080",
		"wss://xn--bcher-kva.example", "wss://" + npub(t, somePubkey(t)) + ".media.example",
	} {
		b.want(u, b.sign(22242, "", []string{"relay", u}, []string{"challenge", "x"}), "signed")
	}
	two := [][]string{{"relay", "wss://a.example"}, {"relay", "wss://b.example"}}
	b.want("two relays", b.sign(22242, "", two...), "no:unclear_login")
	b.want("no relay", b.sign(22242, "", []string{"challenge", "x"}), "no:unclear_login")
	b.want("two addresses", b.sign(27235, "", []string{"u", "https://a.example"}, []string{"u", "http://127.0.0.1/api/box/move"}, []string{"method", "GET"}), "no:unclear_login")
	b.want("two methods", b.sign(27235, "", []string{"u", "https://a.example"}, []string{"method", "GET"}, []string{"method", "POST"}), "no:unclear_login")
}

func TestVaultAdminAsks(t *testing.T) {
	b := newBench(t)
	call := func(method, path string) response {
		return b.sign(27235, "", []string{"u", "http://127.0.0.1:8080" + path}, []string{"method", method}, []string{"payload", hash})
	}
	for _, c := range []string{
		"POST pair", "POST pair/confirm", "POST accounts/code", "POST accounts/join", "POST accounts/add", "POST accounts/remove",
		"POST devices/remove", "POST backups/restore", "POST move", "POST sync/first", "POST update", "POST restart", "POST blocklist",
		"POST something/new", "DELETE devices", "post pair/confirm", "PUT status",
	} {
		method, path, _ := strings.Cut(c, " ")
		b.want(c, call(method, "/api/box/"+path), "ask:vault_admin")
	}
	for _, c := range []string{
		"GET status", "GET pair", "GET accounts/me", "GET logs?limit=1000", "GET devices", "GET media/copy", "POST imports/run", "POST imports/cancel",
		"POST trust/refresh", "POST sync/now", "POST backups/now", "POST pair/cancel", "PUT media/auto-mirror", "POST media/auto-mirror/run",
		"POST media/copy/check", "POST media/copy",
	} {
		method, path, _ := strings.Cut(c, " ")
		b.want(c, call(method, "/api/box/"+path), "signed")
	}
	for _, path := range []string{
		"/api/box/%70air/confirm", "/api/box/pair%2fconfirm", "/api/box/sync/now/../../pair/confirm", "/api/box/./pair/confirm", "//api/box/pair/confirm",
		"/api//box/pair", "/API/box/pair", "/api/box/pair/", "/%61pi/box/pair", "/%2561pi/box/pair", "/api/box/%2e%2e/box/pair", "/x/../api/box/pair/confirm",
	} {
		b.want(path, call("POST", path), "ask:vault_admin")
		b.want(path, call("GET", path), "ask:vault_admin")
	}
	r := call("POST", "/api/box/pair/confirm")
	if d := r.Ask.Why[0].Detail; d != "127.0.0.1 POST pair/confirm" {
		t.Errorf("the question shows %q", d)
	}
}

func TestMediaLogins(t *testing.T) {
	b := newBench(t)
	server := []string{"server", "media.example"}
	soon := []string{"expiration", strconv.FormatInt(b.at.Unix()+300, 10)}
	b.want("no server", b.sign(24242, "", []string{"t", "list"}, soon), "no:no_server")
	b.want("empty server", b.sign(24242, "", []string{"t", "list"}, []string{"server", ""}, soon), "no:unclear_login")
	b.want("bare server tag", b.sign(24242, "", []string{"t", "list"}, []string{"server"}, soon), "no:unclear_login")
	b.want("one good, one mesh", b.sign(24242, "", []string{"t", "list"}, server, []string{"server", "x.fips"}, soon), "no:mesh")
	b.want("delete", b.sign(24242, "", []string{"t", "delete"}, []string{"x", hash}, server, soon), "ask:delete_media")
	b.want("another action", b.sign(24242, "", []string{"t", "Delete"}, server, soon), "ask:media_action")
	b.want("two actions", b.sign(24242, "", []string{"t", "list"}, []string{"t", "delete"}, server, soon), "no:unclear_login")
	b.want("no action", b.sign(24242, "", server, soon), "no:unclear_login")
	b.want("two servers", b.sign(24242, "", []string{"t", "upload"}, server, []string{"server", "https://two.example"}, soon), "signed")
}
