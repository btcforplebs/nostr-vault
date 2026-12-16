package main

import (
	"net/url"
	"testing"
)

func TestNIP46ConnectWait(t *testing.T) {
	cases := map[string]bool{
		"bunker://abc?relay=wss://r.example":                         false,
		"bunker://abc?relay=ws://127.0.0.1:5000/tok&mesh=1":          true,
		"bunker://abc?relay=ws://127.0.0.1:5000/tok&mesh=0":          false,
		"bunker://abc?relay=ws://127.0.0.1:5000/tok&secret=s&mesh=1": true,
	}
	for link, mesh := range cases {
		u, err := url.Parse(link)
		if err != nil {
			t.Fatal(err)
		}
		want := nip46ConnectWaitRelay
		if mesh {
			want = nip46ConnectWaitMesh
		}
		if got := nip46ConnectWait(u.Query()); got != want {
			t.Errorf("%s: got %v, want %v", link, got, want)
		}
	}
}
