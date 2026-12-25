package linuxrelease_test

import (
	"strings"
	"testing"
	"time"

	. "github.com/barrydeen/haven/internal/linuxrelease"
	"github.com/barrydeen/haven/internal/linuxrelease/releasetest"
)

func TestMakeListsWhatIsPublished(t *testing.T) {
	r := releasetest.NewRelease(t)
	l, err := source(r).Make(t.Context(), releasetest.Tag, " Two fixes\r\n<b> & more\n", r.Sums, nil)
	if err != nil {
		t.Fatal(err)
	}
	if f := l.Files[releasetest.Deb]; len(l.Files) != 10 || f.SHA256 != r.Sums[releasetest.Deb] || f.Size != int64(len(r.Assets[releasetest.Deb])) {
		t.Fatalf("%+v", l)
	}
	if l.Version != releasetest.Version || l.Notes != "Two fixes\n<b> & more" || l.Image != "ghcr.io/btcforplebs/nostr-vault-linux@sha256:"+releasetest.Sum(r.Index) {
		t.Fatalf("%+v", l)
	}
	// Left out on purpose.
	r.Set("nostr-vault-"+releasetest.Version+"-x86_64.flatpak", nil)
	r.Notes = ""
	if l, err = source(r).Make(t.Context(), releasetest.Tag, "x", r.Sums, []string{"flatpak", "image"}); err != nil || len(l.Files) != 8 || l.Image != "" {
		t.Fatalf("%+v %v", l, err)
	}
}

func TestMakeStops(t *testing.T) {
	for name, c := range map[string]struct {
		break_ func(*releasetest.Release)
		notes  string
		says   string
	}{
		"a swapped package":     {func(r *releasetest.Release) { r.Set(releasetest.Deb, []byte("the pAckage")) }, "x", "STOP"},
		"a missing package":     {func(r *releasetest.Release) { r.Set(releasetest.Deb, nil) }, "x", "has no " + releasetest.Deb},
		"not in the build":      {func(r *releasetest.Release) { delete(r.Sums, releasetest.Deb) }, "x", "SHA256SUMS has no"},
		"two versions":          {func(r *releasetest.Release) { r.Set("nostr-vault_3.5.4+9_arm64.deb", []byte("x")) }, "x", "two versions"},
		"signed already":        {func(r *releasetest.Release) { r.Set(SignedName, []byte("x")) }, "x", "already has"},
		"a draft":               {func(r *releasetest.Release) { r.Draft = true }, "x", "publish it first"},
		"a pre-release":         {func(r *releasetest.Release) { r.Pre = true }, "x", "publish it first"},
		"a swapped image":       {func(r *releasetest.Release) { r.Index = append(r.Index, ' ') }, "x", "STOP"},
		"no image yet":          {func(r *releasetest.Release) { r.Notes = "Fixes" }, "x", "no Docker image yet"},
		"an image for one arch": {func(r *releasetest.Release) { r.Index = []byte(`{"manifests":[]}`) }, "x", "not for both"},
		"no notes":              {func(*releasetest.Release) {}, " \n", "empty"},
		"long notes":            {func(*releasetest.Release) {}, strings.Repeat("a", 4001), "most is"},
		"hidden text":           {func(*releasetest.Release) {}, "fix\u202eed", "U+202E"},
	} {
		t.Run(name, func(t *testing.T) {
			r := releasetest.NewRelease(t)
			c.break_(r)
			if l, err := source(r).Make(t.Context(), releasetest.Tag, c.notes, r.Sums, nil); err == nil || !strings.Contains(err.Error(), c.says) {
				t.Fatalf("%+v, %v; want an error with %q", l, err, c.says)
			}
		})
	}
	r := releasetest.NewRelease(t)
	for _, tag := range []string{"", "v3.5.4", "v3.5.4-linux-beta.1", "v3.5.4-b170", "v3.5.5-linux", "v3.5.4-linux/../x"} {
		if _, err := source(r).Make(t.Context(), tag, "x", r.Sums, nil); err == nil {
			t.Errorf("took %q", tag)
		}
	}
}

// The biggest list there can be still fits in one message to the signer.
func TestLongestNotesFit(t *testing.T) {
	r, b := releasetest.NewRelease(t), releasetest.NewBunker(t)
	notes := strings.Repeat("\"\\\n<é>", 500) + "end" // what grows most when escaped
	l, err := source(r).Make(t.Context(), releasetest.Tag, notes, r.Sums, nil)
	if err != nil {
		t.Fatal(err)
	}
	if raw, err := asker(60*time.Second).Sign(t.Context(), linkOf(t, b), b.Key, l); err != nil {
		t.Fatal(err)
	} else if got, _ := Verify(raw, b.Key, l.Tag); got.Notes != notes {
		t.Fatal("the notes changed on the way")
	}
}

func TestMatches(t *testing.T) {
	r := releasetest.NewRelease(t)
	l, err := source(r).Make(t.Context(), releasetest.Tag, "x", r.Sums, nil)
	if err != nil {
		t.Fatal(err)
	}
	if online, err := source(r).Matches(t.Context(), l); err != nil || online {
		t.Fatalf("%v %v", online, err)
	}
	r.Set(SignedName, []byte("x"))
	if online, err := source(r).Matches(t.Context(), l); err != nil || !online {
		t.Fatalf("%v %v", online, err)
	}
	r.Set(releasetest.Deb, []byte(strings.Repeat("z", len(r.Assets[releasetest.Deb])))) // same size
	if _, err := source(r).Matches(t.Context(), l); err == nil {
		t.Fatal("missed a file changed after signing")
	}
}
