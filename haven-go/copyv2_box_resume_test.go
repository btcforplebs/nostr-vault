//go:build !cshared && !(js && wasm)

package main

import (
	"bytes"
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// cutBoxCopy: a box whose first copy from A was cut after one of its pieces.
// gone: A no longer has the copy.
type cutBoxCopy struct {
	t      *testing.T
	peer   string
	note   string
	url    string
	dir    string
	pieces *atomic.Int64 // that A gave
	all    int64         // in the whole copy
	gone   atomic.Bool
	line   atomic.Bool // whole again
}

func newCutBoxCopy(t *testing.T) *cutBoxCopy {
	owner, other := newTestKey(t), newTestKey(t)
	big := bytes.Repeat([]byte("photo!"), 2<<20) // 12 MB: a few pieces
	srcDir, built, note := buildOnA(t, owner, other, big)
	real, _, pieces := copyFromA(t, srcDir, built, nil)
	openCopyVault(t, owner.pk) // B
	old, oldPoll := boxCopy, copyPollEvery
	boxCopy, copyPollEvery = &boxCopies{path: boxCopyStateFile, now: time.Now}, 10*time.Millisecond
	t.Cleanup(func() { boxCopy, copyPollEvery = old, oldPoll })
	v := &cutBoxCopy{t: t, peer: "npub1peer", note: note, pieces: pieces}
	for _, p := range built.Parts {
		v.all += int64(len(p.Chunks))
	}
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		piece := r.Header.Get("Range") != ""
		if piece && !v.line.Load() && pieces.Load() >= 2 {
			panic(http.ErrAbortHandler)
		}
		if v.gone.Load() && r.Method == http.MethodGet && len(strings.TrimPrefix(r.URL.Path, "/copy/v2/")) == 32 {
			http.NotFound(w, r)
			return
		}
		real.Config.Handler.ServeHTTP(w, r)
	}))
	t.Cleanup(ts.Close)
	v.url = ts.URL
	c := newCopyClient(v.peer, ts.URL)
	v.dir = c.dir
	if err := c.run(context.Background(), startProof(t, owner, nostr.Now(), "/copy/v2/start")); copyErrorCode(err) != "unreachable" {
		t.Fatalf("the cut copy: %v", err)
	}
	if v.left() == 0 || v.hasNote() {
		t.Fatalf("not cut midway: %d left, note %v", v.left(), v.hasNote())
	}
	return v
}

func (v *cutBoxCopy) left() int { entries, _ := os.ReadDir(v.dir); return len(entries) }
func (v *cutBoxCopy) hasNote() bool {
	return countIn(v.t, outboxDB, nostr.Filter{IDs: []string{v.note}}) == 1
}

func (v *cutBoxCopy) round() boxCopyRun {
	if rc := boxCatchUp(context.Background(), func(_ string, fn func()) { fn() }, v.peer, v.url); rc != 0 {
		v.t.Fatalf("catch-up %d", rc)
	}
	return *boxCopy.state([]string{v.peer}).Devices[0].Last
}

func TestBoxCatchUpCarriesOnACutFirstCopy(t *testing.T) {
	v := newCutBoxCopy(t)
	// Still cut: the download waits, and the box says the first copy stopped.
	if run := v.round(); run.Kind != "first" || run.Error != "unreachable" || v.left() == 0 {
		t.Fatalf("still cut: %+v, %d left", run, v.left())
	}
	v.line.Store(true)
	if run := v.round(); run.Kind != "sync" || run.Error != "" {
		t.Fatalf("after: %+v", run)
	}
	if !v.hasNote() {
		t.Fatal("the note did not come")
	}
	if n := v.pieces.Load(); n != v.all {
		t.Fatalf("%d pieces asked for, want each of the %d once", n, v.all)
	}
	if _, err := os.Stat(v.dir); !os.IsNotExist(err) {
		t.Fatalf("the download stayed: %d", v.left())
	}
}

// A keeps its copy for a day: after that the catch-up brings everything, and
// the half download goes.
func TestBoxCatchUpAfterTheCopyExpired(t *testing.T) {
	v := newCutBoxCopy(t)
	v.gone.Store(true)
	v.line.Store(true)
	before := v.pieces.Load()
	if run := v.round(); run.Kind != "sync" || run.Error != "" {
		t.Fatalf("%+v", run)
	}
	if v.pieces.Load() != before {
		t.Fatal("asked for more of a copy that is gone")
	}
	if _, err := os.Stat(v.dir); !os.IsNotExist(err) {
		t.Fatalf("the download stayed: %d", v.left())
	}
}

// A box from before this caught up whole and left the download: it is not
// restored now, a photo removed since would come back.
func TestBoxOldDownloadIsNotRestoredLater(t *testing.T) {
	v := newCutBoxCopy(t)
	markCopySynced(v.peer, time.Now().Unix()+1)
	v.line.Store(true)
	before := v.pieces.Load()
	if err := newCopyClient(v.peer, v.url).finishFirstCopy(context.Background()); err != nil {
		t.Fatal(err)
	}
	if v.pieces.Load() != before || v.hasNote() {
		t.Fatal("the old download was carried on")
	}
	if _, err := os.Stat(v.dir); !os.IsNotExist(err) {
		t.Fatalf("the download stayed: %d", v.left())
	}
}

func TestBoxSweepsOnlyOldDownloads(t *testing.T) {
	t.Chdir(t.TempDir())
	now := time.Now()
	write := func(path string, age time.Duration) {
		os.MkdirAll(filepath.Dir(path), 0o700)
		os.WriteFile(path, []byte("x"), 0o600)
		os.Chtimes(path, now.Add(-age), now.Add(-age))
	}
	oldPart, oldState := filepath.Join(copyInDir, "aa", "media.zip.partial"), filepath.Join(copyInDir, "aa", "copy-1.state.json")
	newState, blob := filepath.Join(copyInDir, "bb", "copy-2.state.json"), filepath.Join("blossom", strings.Repeat("a", 64))
	write(oldPart, 9*24*time.Hour)
	write(oldState, 8*24*time.Hour)
	write(filepath.Join(copyInDir, "bb", "media.zip"), 9*24*time.Hour) // one part is long done, the other still comes
	write(newState, time.Hour)
	write(blob, 90*24*time.Hour)
	there := func(p string) bool { _, err := os.Stat(p); return err == nil }

	copyRuns.mu.Lock()
	copyRuns.running = true
	copyRuns.mu.Unlock()
	sweepBoxCopyIn(now)
	copyRuns.mu.Lock()
	copyRuns.running = false
	copyRuns.mu.Unlock()
	if !there(oldPart) {
		t.Fatal("swept while a copy runs")
	}
	sweepBoxCopyIn(now)
	if there(oldPart) || there(oldState) || !there(filepath.Join(copyInDir, "aa")) {
		t.Fatal("the old download stayed, or its folder went")
	}
	if !there(newState) || !there(filepath.Join(copyInDir, "bb", "media.zip")) || !there(blob) {
		t.Fatal("something still in use went")
	}
}
