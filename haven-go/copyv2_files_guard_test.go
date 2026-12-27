package main

import (
	"bytes"
	"context"
	"encoding/json"
	"math/rand"
	"net/http"
	"net/http/httptest"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// pullFrom: a device that lists files and serves their bytes with serve.
func pullFrom(t *testing.T, owner testKey, files []copyFile, serve http.HandlerFunc) string {
	t.Helper()
	_, s := copySyncPair(t, owner)
	list, _ := json.Marshal(map[string]any{"files": files, "more": false})
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/copy/v2/sync/files":
			_, _ = w.Write(list)
		case r.Method == http.MethodGet && strings.HasPrefix(r.URL.Path, "/copy/v2/sync/file/"):
			serve(w, r)
		default:
			s.ServeHTTP(w, r)
		}
	}))
	t.Cleanup(ts.Close)
	return ts.URL
}

func partsHeld() int {
	entries, _ := os.ReadDir(copyPartsDir)
	return len(entries)
}

// A file that does not fit is never asked for, its part gives its space
// back, a smaller one still comes, and the round is not marked.
func TestPullLeavesAFileThatDoesNotFit(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	big, small := bytes.Repeat([]byte("b"), 3<<20), []byte("a small photo")
	fBig, fSmall := ownFile(owner.pk, big, "video/mp4"), ownFile(owner.pk, small, "image/jpeg")
	asked := 0
	url := pullFrom(t, owner, []copyFile{fBig, fSmall}, func(w http.ResponseWriter, r *http.Request) {
		data := small
		if strings.HasSuffix(r.URL.Path, fBig.SHA256) {
			asked++
			data = big
		}
		http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(data))
	})
	if _, err := addToCopyPart(copyPartPath(fBig.SHA256, "npub1peer"), bytes.NewReader(big[:1000])); err != nil {
		t.Fatal(err)
	}
	c := newCopyClient("npub1peer", url)
	c.free = func(string) (uint64, bool) { return copyHeadroom + 2<<20, true }
	if res, err := c.sync(context.Background()); err != nil || res.Files != 1 {
		t.Fatalf("files %d, err %v", res.Files, err)
	}
	if asked != 0 || partsHeld() != 0 || copyBlobFile(fSmall.SHA256) == "" || copyBlobFile(fBig.SHA256) != "" {
		t.Fatalf("asked %d, parts %d", asked, partsHeld())
	}
	if copySyncedAt("npub1peer") != 0 {
		t.Fatal("marked as done with a file left out")
	}
	c.free = freeBytes
	if res, err := c.sync(context.Background()); err != nil || res.Files != 1 || copyBlobFile(fBig.SHA256) == "" {
		t.Fatalf("with space again: %d, err %v", res.Files, err)
	}
}

// The list may name no size or a wrong one: what is really sent counts.
func TestPullChecksTheRealSize(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	big := bytes.Repeat([]byte("b"), 3<<20)
	f := ownFile(owner.pk, big, "video/mp4")
	f.Size = ""
	url := pullFrom(t, owner, nil, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", strconv.Itoa(len(big)))
		_, _ = w.Write(big)
	})
	c := newCopyClient("npub1peer", url)
	c.free = func(string) (uint64, bool) { return copyHeadroom + 2<<20, true }
	if got, err := c.syncFile(context.Background(), f, nil); got || err != errCopyNoFit || partsHeld() != 0 {
		t.Fatalf("got=%v err=%v parts=%d", got, err, partsHeld())
	}
}

// Switched off in the middle: the pull stops, keeps its part, and carries on
// once it is on again. An app that never set the switch is not stopped.
func TestPullStopsWhenSwitchedOff(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	raw := make([]byte, 4<<20)
	rand.New(rand.NewSource(5)).Read(raw)
	f := ownFile(owner.pk, raw, "video/mp4")
	var midway func()
	url := pullFrom(t, owner, []copyFile{f}, func(w http.ResponseWriter, r *http.Request) {
		if midway == nil {
			http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(raw))
			return
		}
		w.Header().Set("Content-Length", strconv.Itoa(len(raw)))
		_, _ = w.Write(raw[:1<<20])
		w.(http.Flusher).Flush()
		time.Sleep(100 * time.Millisecond)
		midway()
		time.Sleep(200 * time.Millisecond)
		_, _ = w.Write(raw[1<<20:])
	})
	c := newCopyClient("npub1peer", url)
	filesOn(t, true, true)
	midway = func() { setCopyFiles(false, false) }
	if res, err := c.sync(context.Background()); err != nil || res.Files != 0 || copyBlobFile(f.SHA256) != "" {
		t.Fatalf("switched off: files %d, err %v", res.Files, err)
	}
	if partsHeld() != 1 || copySyncedAt("npub1peer") != 0 {
		t.Fatalf("parts %d, mark %d", partsHeld(), copySyncedAt("npub1peer"))
	}
	setCopyFiles(true, true)
	midway = nil
	if res, err := c.sync(context.Background()); err != nil || res.Files != 1 {
		t.Fatalf("on again: files %d, err %v", res.Files, err)
	}

	_ = os.Remove(config.BlossomPath + f.SHA256)
	setCopyFiles(false, false)
	clearCopySynced("npub1peer")
	midway = func() { setCopyFiles(false, false) } // off all along, as in an app from before
	if res, err := c.sync(context.Background()); err != nil || res.Files != 1 {
		t.Fatalf("never switched: files %d, err %v", res.Files, err)
	}
}

// A delete that comes after the last look at the list, while the file is
// hashed and moved, still removes the file and its record. A newer upload of
// the same file by another account stays.
func TestDeleteDuringTheMoveWins(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	ctx := context.Background()
	place := func(data string) copyFile {
		f := ownFile(owner.pk, []byte(data), "image/jpeg")
		if err := os.WriteFile(config.BlossomPath+f.SHA256, []byte(data), 0o600); err != nil {
			t.Fatal(err)
		}
		return f
	}
	f := place("deleted meanwhile")
	keepCopyDelete(blobDeleteAuth(t, owner, nostr.Now(), f.SHA256), owner.pk, time.Now())
	if kept, err := settleCopyFile(ctx, f, false); kept || err != nil || copyBlobFile(f.SHA256) != "" || blobRecords(t, f.SHA256) != 0 {
		t.Fatalf("deleted: kept=%v err=%v records=%d", kept, err, blobRecords(t, f.SHA256))
	}
	f = place("taken off this phone meanwhile")
	_ = os.WriteFile(copyRemovedHereFile, []byte(`{"byAccount":{"`+owner.pk+`":["`+f.SHA256+`"]}}`), 0o600)
	if kept, err := settleCopyFile(ctx, f, false); kept || err != nil || copyBlobFile(f.SHA256) != "" || blobRecords(t, f.SHA256) != 0 {
		t.Fatalf("taken off: kept=%v err=%v records=%d", kept, err, blobRecords(t, f.SHA256))
	}
	f = place("two accounts have this one")
	addBlob(t, newTestKey(t).pk, []byte("two accounts have this one"))
	keepCopyDelete(blobDeleteAuth(t, owner, nostr.Now(), f.SHA256), owner.pk, time.Now())
	if kept, _ := settleCopyFile(ctx, f, true); kept || copyBlobFile(f.SHA256) == "" || blobRecords(t, f.SHA256) != 1 {
		t.Fatalf("another account's file went too (kept=%v, records=%d)", kept, blobRecords(t, f.SHA256))
	}
}

// A damaged file on the sender blocks no other, and is not sent in full
// again by every round.
func TestDamagedFileBlocksNoOther(t *testing.T) {
	v := newTwoVaults(t)
	filesOn(t, true, true)
	older := addBlob(t, v.owner.pk, []byte("older photo"))
	time.Sleep(1100 * time.Millisecond)
	bad := addBlob(t, v.owner.pk, bytes.Repeat([]byte("v"), 2<<20))
	_ = os.WriteFile(config.BlossomPath+bad, bytes.Repeat([]byte("w"), 2<<20), 0o644)
	if res, err := v.sync(); err != nil || res.FilesSent != 1 {
		t.Fatalf("sent %d, err %v", res.FilesSent, err)
	}
	if there, _ := v.onAHas(older); !there {
		t.Fatal("the older photo did not go")
	}
	if copySyncedAt("npub1peer"+copySyncSentMark) == 0 {
		t.Fatal("a file damaged here held the mark back")
	}
	v.puts.Store(0)
	if _, err := v.sync(); err != nil || v.puts.Load() != 0 {
		t.Fatalf("the damaged file was sent again: %d pieces, err %v", v.puts.Load(), err)
	}
	_ = os.WriteFile(config.BlossomPath+bad, bytes.Repeat([]byte("v"), 2<<20), 0o644)
	_ = os.Chtimes(config.BlossomPath+bad, time.Now(), time.Now().Add(time.Second))
	if res, err := v.sync(); err != nil || res.FilesSent != 1 {
		t.Fatalf("repaired: sent %d, err %v", res.FilesSent, err)
	}
}

// A file too large for the other device blocks no smaller one, costs one
// piece a round at most, and is offered again.
func TestTooLargeFileBlocksNoSmaller(t *testing.T) {
	v := newTwoVaults(t)
	filesOn(t, true, true)
	small := addBlob(t, v.owner.pk, []byte("small photo"))
	time.Sleep(1100 * time.Millisecond)
	for i := byte(0); i < 3; i++ {
		addBlob(t, v.owner.pk, bytes.Repeat([]byte{i}, 2<<20))
	}
	tries := 0
	full := true
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if full && r.Method == http.MethodPut && r.URL.Query().Get("size") == strconv.Itoa(2<<20) {
			tries++
			http.Error(w, "no_space", http.StatusInsufficientStorage)
			return
		}
		v.onA(func() { v.srv.ServeHTTP(w, r) })
	}))
	defer ts.Close()
	c := newCopyClient("npub1peer", ts.URL)
	if res, err := c.sync(context.Background()); err != nil || res.FilesSent != 1 || tries != 1 {
		t.Fatalf("sent %d, tries %d, err %v", res.FilesSent, tries, err)
	}
	if there, _ := v.onAHas(small); !there {
		t.Fatal("the small photo did not go")
	}
	full = false
	if res, err := c.sync(context.Background()); err != nil || res.FilesSent != 3 {
		t.Fatalf("with space again: sent %d, err %v", res.FilesSent, err)
	}
}
