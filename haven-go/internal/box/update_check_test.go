package box

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// fakeGitHub is a releases page on 127.0.0.1. Its release key is made per test.
type fakeGitHub struct {
	key      testKey
	releases string            // the API's answer
	files    map[string][]byte // "tag/name" -> what is served
	asked    map[string]int
}

func sum(b []byte) string { h := sha256.Sum256(b); return hex.EncodeToString(h[:]) }

func newFakeGitHub(t *testing.T) *fakeGitHub {
	t.Helper()
	g := &fakeGitHub{key: newTestKey(t), files: map[string][]byte{}, asked: map[string]int{}}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api" {
			if g.releases == "" {
				w.WriteHeader(http.StatusForbidden) // GitHub's hourly limit
				return
			}
			fmt.Fprint(w, g.releases)
			return
		}
		name := strings.TrimPrefix(r.URL.Path, "/files/")
		g.asked[name]++
		b, ok := g.files[name]
		if !ok {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		w.Write(b)
	}))
	t.Cleanup(srv.Close)
	keys, api, files := releaseKeys, releasesAPI, releaseFiles
	t.Cleanup(func() { releaseKeys, releasesAPI, releaseFiles = keys, api, files })
	releaseKeys, releasesAPI, releaseFiles = g.key.pk, srv.URL+"/api", srv.URL+"/files/"
	return g
}

const testDeb = "nostr-vault_3.5.4+10050_arm64.deb"

func (g *fakeGitHub) list() releaseList {
	return releaseList{Tag: "v3.5.4-linux", Version: "3.5.4+10050", Notes: "Two fixes",
		Files: map[string]releaseFile{testDeb: {SHA256: sum([]byte("the package")), Size: int64(len("the package"))}}}
}

func releaseEvent(l releaseList) nostr.Event {
	b, _ := json.Marshal(l)
	return nostr.Event{Kind: releaseListKind, CreatedAt: 1700000000, Tags: nostr.Tags{{"d", releaseListD}}, Content: string(b)}
}

// publish puts up v3.5.4-linux, signed by k.
func (g *fakeGitHub) publish(t *testing.T, k testKey, ev nostr.Event) {
	t.Helper()
	g.releases = `[{"tag_name":"v3.6.0-b170"},{"tag_name":"v3.5.4-linux"},{"tag_name":"v3.5.3-linux"}]`
	raw, _ := json.Marshal(k.sign(t, ev))
	g.files["v3.5.4-linux/"+SignedListName] = raw
	g.files["v3.5.4-linux/"+testDeb] = []byte("the package")
}

func debChecker() *updateChecker {
	return &updateChecker{system: func() updateSystem { return updateSystem{Kind: "deb", Arch: "arm64"} }}
}

func TestUpdateCheckShowsASignedRelease(t *testing.T) {
	g := newFakeGitHub(t)
	g.publish(t, g.key, releaseEvent(g.list()))
	c := debChecker()
	res, err := c.check(t.Context(), "3.5.3+9993 (1e7a2025c)")
	if err != nil || res.State != UpdateAvailable || res.Version != "3.5.4+10050" || res.Notes != "Two fixes" || res.Published != 1700000000 || res.Unknown {
		t.Fatalf("%+v %v", res, err)
	}
	want := "curl -fL -o " + testDeb + " " + releaseFiles + "v3.5.4-linux/nostr-vault_3.5.4%2B10050_arm64.deb && echo '" +
		sum([]byte("the package")) + "  " + testDeb + "' | sha256sum -c - && sudo apt install ./" + testDeb
	if res.Command != want {
		t.Fatalf("command:\n%s\nwant\n%s", res.Command, want)
	}
	// Asked again: the same package isn't downloaded a second time.
	if res, _ = c.check(t.Context(), "3.5.3+9993"); res.State != UpdateAvailable || g.asked["v3.5.4-linux/"+testDeb] != 1 {
		t.Fatalf("second check: %s, asked %v", res.State, g.asked)
	}
	// Up to date: nothing past the releases list is asked for.
	g.asked = map[string]int{}
	if res, err = c.check(t.Context(), "3.5.4+10050 (abc)"); err != nil || res.State != UpdateCurrent || len(g.asked) != 0 {
		t.Fatalf("current: %+v %v %v", res, err, g.asked)
	}
	// The container's version is a commit: shown, and said to be unknown.
	if res, _ = c.check(t.Context(), "1e7a2025cabc"); res.State != UpdateAvailable || !res.Unknown {
		t.Fatalf("unknown version: %+v", res)
	}
}

// Anything wrong with the proof: its own state, no command, and none of the
// unproven words.
func TestUpdateCheckRefusesWhatIsNotOurs(t *testing.T) {
	other := newTestKey(t)
	for name, c := range map[string]struct {
		state  string
		break_ func(t *testing.T, g *fakeGitHub)
	}{
		"no signed list":  {UpdateUnsigned, func(t *testing.T, g *fakeGitHub) { delete(g.files, "v3.5.4-linux/"+SignedListName) }},
		"no key built in": {UpdateUnsigned, func(t *testing.T, g *fakeGitHub) { releaseKeys = "" }},
		"another key":     {UpdateBadSign, func(t *testing.T, g *fakeGitHub) { g.publish(t, other, releaseEvent(g.list())) }},
		"another key, our pubkey on it": {UpdateBadSign, func(t *testing.T, g *fakeGitHub) {
			ev := other.sign(t, releaseEvent(g.list()))
			ev.PubKey = g.key.pk
			g.files["v3.5.4-linux/"+SignedListName], _ = json.Marshal(ev)
		}},
		"changed after signing": {UpdateBadSign, func(t *testing.T, g *fakeGitHub) {
			ev := g.key.sign(t, releaseEvent(g.list()))
			ev.Content = strings.Replace(ev.Content, "Two fixes", "Run this", 1)
			g.files["v3.5.4-linux/"+SignedListName], _ = json.Marshal(ev)
		}},
		"our key, not a release": {UpdateBadSign, func(t *testing.T, g *fakeGitHub) {
			ev := releaseEvent(g.list())
			ev.Kind = 1
			g.publish(t, g.key, ev)
		}},
		"our key, another d": {UpdateBadSign, func(t *testing.T, g *fakeGitHub) {
			ev := releaseEvent(g.list())
			ev.Tags = nostr.Tags{{"d", "something-else"}}
			g.publish(t, g.key, ev)
		}},
		"an older release's list": {UpdateBadSign, func(t *testing.T, g *fakeGitHub) {
			l := g.list()
			l.Tag, l.Version = "v3.5.3-linux", "3.5.3+9993"
			g.publish(t, g.key, releaseEvent(l))
		}},
		"an older version under this tag": {UpdateBadSign, func(t *testing.T, g *fakeGitHub) {
			l := g.list()
			l.Version = "3.5.3+9993"
			g.publish(t, g.key, releaseEvent(l))
		}},
		"a sha256 that isn't one": {UpdateBadSign, func(t *testing.T, g *fakeGitHub) {
			l := g.list()
			l.Files[testDeb] = releaseFile{SHA256: "$(reboot)", Size: 5}
			g.publish(t, g.key, releaseEvent(l))
		}},
		"not JSON":         {UpdateBadSign, func(t *testing.T, g *fakeGitHub) { g.files["v3.5.4-linux/"+SignedListName] = []byte("<html>") }},
		"another package":  {UpdateBadFile, func(t *testing.T, g *fakeGitHub) { g.files["v3.5.4-linux/"+testDeb] = []byte("the pAckage") }},
		"a longer package": {UpdateBadFile, func(t *testing.T, g *fakeGitHub) { g.files["v3.5.4-linux/"+testDeb] = []byte("the package and more") }},
		"a cut package":    {UpdateBadFile, func(t *testing.T, g *fakeGitHub) { g.files["v3.5.4-linux/"+testDeb] = []byte("the pack") }},
		"no package there": {UpdateUnreachable, func(t *testing.T, g *fakeGitHub) { delete(g.files, "v3.5.4-linux/"+testDeb) }},
		"GitHub's limit":   {UpdateUnreachable, func(t *testing.T, g *fakeGitHub) { g.releases = "" }},
		"only Android and betas": {UpdateUnreachable, func(t *testing.T, g *fakeGitHub) {
			g.releases = `[{"tag_name":"v3.6.0-b170"},{"tag_name":"v3.6.0-linux-beta.1"},{"tag_name":"v3.6.0"},{"tag_name":"v3.7.0-linux","draft":true},{"tag_name":"v3.8.0-linux","prerelease":true}]`
		}},
		"no package for this system": {UpdateNoPackage, func(t *testing.T, g *fakeGitHub) {
			l := g.list()
			l.Files = map[string]releaseFile{}
			g.publish(t, g.key, releaseEvent(l))
		}},
	} {
		t.Run(name, func(t *testing.T) {
			g := newFakeGitHub(t)
			g.publish(t, g.key, releaseEvent(g.list()))
			c.break_(t, g)
			res, _ := debChecker().check(t.Context(), "3.5.3+9993")
			if res.State != c.state || res.Command != "" {
				t.Fatalf("%+v, want %s and no command", res, c.state)
			}
			if (c.state == UpdateBadSign || c.state == UpdateUnsigned) && (res.Notes != "" || res.Version != "") {
				t.Fatalf("shows words nobody signed: %+v", res)
			}
		})
	}
}

func TestNewestLinuxTag(t *testing.T) {
	g := newFakeGitHub(t)
	g.releases = `[{"tag_name":"v3.5.9-linux"},{"tag_name":"v3.10.0-linux"},{"tag_name":"v4.0.0-b900"},{"tag_name":"v3.5.10-linux"},{"tag_name":"v9.9.9-linux; reboot"}]`
	if tag, err := debChecker().newestTag(t.Context()); err != nil || tag != "v3.10.0-linux" {
		t.Fatalf("%q %v", tag, err)
	}
}

func TestNewerThan(t *testing.T) {
	for running, want := range map[string][2]bool{
		"3.5.3+9993 (abc)": {true, true}, "3.5.4+10050 (abc)": {false, true}, "3.5.4": {false, true}, "3.5.10+1": {false, true}, "4.0.0+1": {false, true},
		"3.5.3_p9993 (abc)": {true, true}, "3.5.4_p10050": {false, true}, "3.5.4+10040~debug (abc)": {true, true}, "3.6.0+1~debug": {false, true},
		"dev": {true, false}, "1e7a2025cabc": {true, false}, "": {true, false},
	} {
		newer, known := newerThan("v3.5.4-linux", running)
		if newer != want[0] || known != want[1] {
			t.Errorf("%q: newer %v known %v, want %v", running, newer, known, want)
		}
	}
}

func TestUpdateSystems(t *testing.T) {
	const native, image, flat = "/usr/lib/nostr-vault/havend", "/app/bin/havend", "/app/lib/nostr-vault/havend"
	files := map[string]releaseFile{}
	for _, n := range []string{"nostr-vault_3.5.4+7_amd64.deb", "nostr-vault-3.5.4+7-1.x86_64.rpm", "nostr-vault-3.5.4+7-1-x86_64.pkg.tar.zst",
		"nostr-vault-3.5.4_p7-r0.x86_64.apk", "nostr-vault-3.5.4+7-x86_64.flatpak"} {
		files[n] = releaseFile{SHA256: strings.Repeat("a", 64), Size: 1}
	}
	list := releaseList{Tag: "v3.5.4-linux", Version: "3.5.4+7", Files: files}
	for name, c := range map[string]struct {
		exe   string
		files map[string]string
		kind  string
		ends  string // of the command; "" for none
	}{
		"Debian":          {native, map[string]string{"etc/os-release": "ID=debian\n"}, "deb", "&& sudo apt install ./nostr-vault_3.5.4+7_amd64.deb"},
		"Linux Mint":      {native, map[string]string{"etc/os-release": "ID=linuxmint\nID_LIKE=\"ubuntu debian\"\n"}, "deb", ".deb"},
		"Fedora":          {native, map[string]string{"etc/os-release": "ID=fedora\n"}, "rpm", "&& sudo dnf install ./nostr-vault-3.5.4+7-1.x86_64.rpm"},
		"Rocky":           {native, map[string]string{"etc/os-release": "ID=\"rocky\"\nID_LIKE=\"rhel centos fedora\"\n"}, "rpm", ".rpm"},
		"Silverblue":      {native, map[string]string{"etc/os-release": "ID=fedora\n", "run/ostree-booted": ""}, "", ""},
		"Arch":            {native, map[string]string{"etc/os-release": "ID=arch\n"}, "arch", "&& sudo pacman -U ./nostr-vault-3.5.4+7-1-x86_64.pkg.tar.zst"},
		"Arch ARM":        {native, map[string]string{"etc/os-release": "ID=archarm\nID_LIKE=arch\n"}, "arch", ".pkg.tar.zst"},
		"Alpine":          {native, map[string]string{"etc/os-release": "ID=alpine\n"}, "alpine", "&& apk add --allow-untrusted ./nostr-vault-3.5.4_p7-r0.x86_64.apk"},
		"openSUSE":        {native, map[string]string{"etc/os-release": "ID=opensuse\nID_LIKE=\"suse opensuse\"\n"}, "", ""},
		"no os-release":   {native, nil, "", ""},
		"Flatpak, user":   {flat, map[string]string{".flatpak-info": "[Instance]\napp-path=/home/a/.local/share/flatpak/app/x/files\n"}, "flatpak", "&& flatpak install --user ./nostr-vault-3.5.4+7-x86_64.flatpak"},
		"Flatpak, system": {flat, map[string]string{".flatpak-info": "app-path=/var/lib/flatpak/app/x/files\n"}, "flatpak", "&& flatpak install --system ./nostr-vault-3.5.4+7-x86_64.flatpak"},
		"Docker":          {image, map[string]string{"etc/os-release": "ID=debian\n"}, "docker", ""},
		"built by hand":   {"/home/a/havend", map[string]string{"etc/os-release": "ID=debian\n"}, "", ""},
	} {
		root := t.TempDir()
		for p, b := range c.files {
			os.MkdirAll(filepath.Dir(filepath.Join(root, p)), 0o755)
			os.WriteFile(filepath.Join(root, p), []byte(b), 0o644)
		}
		s := systemAt(root, c.exe, "amd64")
		pkg, ok := s.pick(list)
		if s.Kind != c.kind || ok != (c.ends != "") || !strings.HasSuffix(pkg.Command, c.ends) {
			t.Errorf("%s: %+v %q, want %s …%s", name, s, pkg.Command, c.kind, c.ends)
		}
	}
}

// GitHub hides everything after a genuine signed 3.5.4. A 3.5.9 container's
// version is a commit, so 3.5.4 would look newer: it is offered nothing.
func TestDockerIsNotOfferedAnOlderRelease(t *testing.T) {
	g := newFakeGitHub(t)
	l := g.list()
	l.Image = "ghcr.io/btcforplebs/nostr-vault-linux@sha256:" + strings.Repeat("b", 64)
	g.publish(t, g.key, releaseEvent(l))
	u := &Updater{Hook: "/hook"}
	u.checker.system = func() updateSystem { return updateSystem{Kind: "docker", Arch: "arm64"} }
	for _, running := range []string{"1e7a2025cabc", "3.5.9+10100 (1e7a2025c)"} {
		for _, start := range []bool{false, true, false} {
			if res := u.Check(running, start); res != (UpdateCheck{State: UpdateDocker, Running: running, System: "docker", Hook: true}) {
				t.Errorf("%s, start %v: %+v", running, start, res)
			}
		}
		// The check itself has no command for it either.
		if res, _ := u.checker.check(t.Context(), running); res.State == UpdateAvailable || res.Command != "" {
			t.Errorf("%s: %+v", running, res)
		}
	}
}

// An npub (or a space) in the list would make every release read as not ours.
func TestReleaseKeysAreHex(t *testing.T) {
	if err := badReleaseKeys(releaseKeys); err != nil {
		t.Error(err)
	}
	pk := newTestKey(t).pk
	for keys, good := range map[string]bool{"": true, pk: true, pk + "," + newTestKey(t).pk: true,
		"npub1xtscya34g58tk0z605fvr788k263gsu6cy9x0mhnm87echrgufzsevkk5s": false, pk + ", " + pk: false, pk + ",": false,
		strings.ToUpper("ab" + pk[2:]): false, pk[1:]: false} {
		if err := badReleaseKeys(keys); (err == nil) != good {
			t.Errorf("%q: %v", keys, err)
		}
	}
}

func badReleaseKeys(keys string) error {
	if keys == "" {
		return nil // no release key yet
	}
	for _, k := range strings.Split(keys, ",") {
		if !sha256Hex.MatchString(k) || !nostr.IsValidPublicKey(k) {
			return fmt.Errorf("releaseKeys: %q is not a public key as 64 lower-case hex digits", k)
		}
	}
	return nil
}

// Over the API: the first account only, checking at once, then the answer.
func TestUpdateCheckRoutes(t *testing.T) {
	g := newFakeGitHub(t)
	g.publish(t, g.key, releaseEvent(g.list()))
	srv, owner, member, api := signedInAPI(t)
	api.Version = "3.5.3+9993 (abc)"
	api.Updater = &Updater{}
	api.Updater.checker.system = debChecker().system
	n := 0
	get := func(k testKey) (int, map[string]any) {
		n++
		return call(t, srv, &k, "GET", fmt.Sprintf("/api/box/update?t=%d", n), nil)
	}
	if code, _ := get(member); code != 403 {
		t.Fatalf("an added account read it: %d", code)
	}
	if code, _ := call(t, srv, &member, "GET", "/api/box/update/check?t=1", nil); code != 403 {
		t.Fatalf("an added account started one: %d", code)
	}
	if code, out := get(owner); code != 200 || out["state"] != UpdateIdle || len(g.asked) != 0 {
		t.Fatalf("before a check: %d %v, asked %v", code, out, g.asked)
	}
	if code, out := call(t, srv, &owner, "GET", "/api/box/update/check?t=1", nil); code != 202 || out["state"] != UpdateChecking {
		t.Fatalf("start: %d %v", code, out)
	}
	var out map[string]any
	for i := 0; i < 200; i++ {
		if _, out = get(owner); out["state"] != UpdateChecking {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if out["state"] != UpdateAvailable || out["system"] != "deb" || out["checkedAt"].(float64) == 0 || !strings.HasSuffix(out["command"].(string), testDeb) {
		t.Fatalf("after: %v", out)
	}
	// A store's box is never checked.
	api.Updater = &Updater{Store: "umbrel"}
	if _, out := call(t, srv, &owner, "GET", "/api/box/update/check?t=2", nil); out["state"] != UpdateManaged || out["via"] != "umbrel" {
		t.Fatalf("store: %v", out)
	}
}
