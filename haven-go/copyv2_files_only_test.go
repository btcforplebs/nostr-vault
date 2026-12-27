package main

import (
	"archive/zip"
	"bytes"
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// runCopyWithoutNotes builds a copy of a vault with these files and no notes
// (edit may change the zips), then runs B's first copy of it. Throwaway keys
// only.
func runCopyWithoutNotes(t *testing.T, files [][]byte, edit func(dir string, m *copyManifest)) (shas []string, aCache, logs string, err error) {
	t.Helper()
	owner := newTestKey(t)
	openCopyVault(t, owner.pk) // A
	for _, data := range files {
		shas = append(shas, addBlob(t, owner.pk, data))
	}
	dir := t.TempDir()
	built, err := buildCopy(context.Background(), dir, strings.Repeat("a", 32), func(copyProgress) {})
	if err != nil {
		t.Fatal(err)
	}
	if edit != nil {
		edit(dir, &built)
	}
	ts, aCache, _ := copyFromA(t, dir, built, nil)

	openCopyVault(t, owner.pk) // B
	copyPollEvery = 10 * time.Millisecond
	t.Cleanup(func() { copyPollEvery = 2 * time.Second })
	var out bytes.Buffer
	captureLog(t, &out)
	c := newCopyClient("npub1peer", ts.URL)
	c.free = func(string) (uint64, bool) { return 1 << 40, true }
	err = c.run(context.Background(), startProof(t, owner, nostr.Now(), "/copy/v2/start"))
	return shas, aCache, out.String(), err
}

// A phone with photos and no notes: its files are the whole copy, so the copy
// is done, not nothing_restored (which drops it for good).
func TestCopyFilesWithoutNotesArrive(t *testing.T) {
	shas, aCache, logs, err := runCopyWithoutNotes(t, [][]byte{[]byte("one photo"), []byte("another photo")}, nil)
	if err != nil {
		t.Fatalf("a copy with files and no notes: %v\n%s", err, logs)
	}
	for _, sha := range shas {
		if copyBlobFile(sha) == "" {
			t.Fatalf("file %s is not here", sha)
		}
		if n := countIn(t, blossomDB, nostr.Filter{Tags: nostr.TagMap{"x": {sha}}}); n != 1 {
			t.Fatalf("file %s has %d records, want 1", sha, n)
		}
	}
	if !strings.Contains(logs, "stage=done") {
		t.Fatalf("no done line for the app:\n%s", logs)
	}
	if copyCacheEntries(aCache) != 0 {
		t.Fatal("A was not told done")
	}
	if loadCopySync()[copyPeerKey("npub1peer")] == 0 {
		t.Fatal("the peer is not marked synced")
	}
}

// Nothing in it at all: still stops with nothing_restored.
func TestCopyWithNoNotesAndNoFilesIsNothingRestored(t *testing.T) {
	_, _, logs, err := runCopyWithoutNotes(t, nil, nil)
	if copyErrorCode(err) != "nothing_restored" {
		t.Fatalf("an empty copy: %v, want nothing_restored\n%s", err, logs)
	}
	if strings.Contains(logs, "stage=done") || loadCopySync()[copyPeerKey("npub1peer")] != 0 {
		t.Fatalf("an empty copy counted as done:\n%s", logs)
	}
}

// Notes that came broken stop the copy as before, files or not: they are not
// the same as no notes.
func TestCopyWithBrokenNotesStillStopsDespiteFiles(t *testing.T) {
	_, _, logs, err := runCopyWithoutNotes(t, [][]byte{[]byte("a photo")}, func(dir string, m *copyManifest) {
		path := filepath.Join(dir, "notes.zip")
		var buf bytes.Buffer
		w := zip.NewWriter(&buf)
		zr, err := zip.OpenReader(path)
		if err != nil {
			t.Fatal(err)
		}
		for _, f := range zr.File {
			if f.Name == "outbox.jsonl" {
				continue
			}
			if err := w.Copy(f); err != nil {
				t.Fatal(err)
			}
		}
		zr.Close()
		f, err := w.Create("outbox.jsonl")
		if err != nil {
			t.Fatal(err)
		}
		_, _ = f.Write([]byte("not an event\n"))
		if err := w.Close(); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, buf.Bytes(), 0o600); err != nil {
			t.Fatal(err)
		}
		part, err := hashCopyPart("notes", path)
		if err != nil {
			t.Fatal(err)
		}
		m.Parts[0] = part
		m.ZipKey = copyZipKey(m.Parts)
	})
	if copyErrorCode(err) != "nothing_restored" {
		t.Fatalf("broken notes: %v, want nothing_restored\n%s", err, logs)
	}
}
