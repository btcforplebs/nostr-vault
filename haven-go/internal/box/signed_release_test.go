package box

import (
	"strings"
	"testing"
	"time"

	"github.com/barrydeen/haven/internal/linuxrelease"
	"github.com/barrydeen/haven/internal/linuxrelease/releasetest"
)

// What linux-release-sign makes is what this vault takes: a release and a
// bunker on 127.0.0.1, the tool's list and signature, then the vault's check.
func TestVaultTakesTheSigningToolsFile(t *testing.T) {
	r, b := releasetest.NewRelease(t), releasetest.NewBunker(t)
	keys, api, files := releaseKeys, releasesAPI, releaseFiles
	t.Cleanup(func() { releaseKeys, releasesAPI, releaseFiles = keys, api, files })
	releaseKeys, releasesAPI, releaseFiles = b.Key, r.API, r.Files

	src := linuxrelease.Source{API: r.API, Files: r.Files, Registry: r.Registry, Say: t.Logf}
	list, err := src.Make(t.Context(), releasetest.Tag, "Two fixes", r.Sums, nil)
	if err != nil {
		t.Fatal(err)
	}
	link, err := linuxrelease.ParseLink(b.Link)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := linuxrelease.Asker{Wait: 60 * time.Second, Say: func(string) {}, OnAuth: func(string) {}}.Sign(t.Context(), link, b.Key, list)
	if err != nil {
		t.Fatal(err)
	}

	if linuxrelease.SignedName != SignedListName {
		t.Fatalf("the tool writes %s, vaults ask for %s", linuxrelease.SignedName, SignedListName)
	}
	look := func(kind, arch string) UpdateCheck {
		c := &updateChecker{system: func() updateSystem { return updateSystem{Kind: kind, Arch: arch} }}
		res, _ := c.check(t.Context(), "3.5.3+9993 (abc)")
		return res
	}
	if res := look("deb", "arm64"); res.State != UpdateUnsigned || res.Command != "" {
		t.Fatalf("before the upload: %+v", res)
	}
	r.Set(SignedListName, raw)
	for _, kind := range []string{"deb", "rpm", "arch", "alpine", "flatpak", "docker"} {
		for _, arch := range []string{"amd64", "arm64"} {
			if res := look(kind, arch); res.State != UpdateAvailable || res.Command == "" || res.Notes != "Two fixes" || res.Version != releasetest.Version {
				t.Errorf("%s %s: %+v", kind, arch, res)
			}
		}
	}

	// A package swapped after the signature.
	r.Set(releasetest.Deb, []byte("another package"))
	if res := look("deb", "arm64"); res.State != UpdateBadFile || res.Command != "" {
		t.Errorf("swapped package: %+v", res)
	}
	// A word changed in the signed file.
	r.Set(SignedListName, []byte(strings.Replace(string(raw), "Two fixes", "Six fixes", 1)))
	if res := look("deb", "arm64"); res.State != UpdateBadSign || res.Command != "" {
		t.Errorf("changed list: %+v", res)
	}
	// A vault that knows another key.
	r.Set(SignedListName, raw)
	releaseKeys = newTestKey(t).pk
	if res := look("deb", "arm64"); res.State != UpdateBadSign || res.Command != "" {
		t.Errorf("another key: %+v", res)
	}
}
