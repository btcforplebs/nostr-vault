package main

import (
	"net/url"
	"time"
)

// How long a login waits for the signer's answer to its connect.
//
// A relay signer is awake or it isn't: 60 s. A signer reached over the FIPS
// mesh (Clave FIPS) can be a locked phone whose node has to wake first; its
// first answer took ~40 s in the locked-phone test, too close to 60, so a
// mesh link gets 120 s. The apps mark the link they hand Go with mesh=1
// (BunkerURI.withMeshRelay / FipsSignerLink.kt); nothing else sets it.
const (
	nip46ConnectWaitRelay = 60 * time.Second
	nip46ConnectWaitMesh  = 120 * time.Second
)

func nip46ConnectWait(q url.Values) time.Duration {
	if q.Get("mesh") == "1" {
		return nip46ConnectWaitMesh
	}
	return nip46ConnectWaitRelay
}
