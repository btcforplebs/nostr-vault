//go:build !(js && wasm)

package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// blockDeletesSave makes every save of the delete list fail, as a full disk
// does; the list can still be read. The returned func ends it.
func blockDeletesSave(t *testing.T) func() {
	t.Helper()
	tmp := copyDeletesFile + ".tmp"
	if err := os.MkdirAll(filepath.Join(tmp, "x"), 0o700); err != nil {
		t.Fatal(err)
	}
	return func() { _ = os.RemoveAll(tmp) }
}

// savedDelete: the delete of sha is in the file on disk, so a restart keeps it.
func savedDelete(t *testing.T, sha, owner string) bool {
	t.Helper()
	raw, err := os.ReadFile(copyDeletesFile)
	if err != nil {
		return false
	}
	all := map[string]copyDelete{}
	if err := json.Unmarshal(raw, &all); err != nil {
		t.Fatal(err)
	}
	_, ok := all[copyDeleteKey(sha, owner)]
	return ok
}

// A's side: a delete it can't save is applied but never answered as kept, not
// even when it is sent again and is in memory already.
func TestUnsavedDeletesAreNotAnsweredAsKept(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	sha := addBlob(t, owner.pk, []byte("removed on the other device"))
	_, call := copySyncServerFor(t, owner)
	body, _ := json.Marshal(copyDeleteList{Deletes: deleteItems(blobDeleteAuth(t, owner, nostr.Now()+1, sha))})
	put := func() (int, bool) {
		rec := call(http.MethodPut, "/copy/v2/sync/deletes", body)
		var out struct{ Unsaved bool }
		_ = json.Unmarshal(rec.Body.Bytes(), &out)
		return rec.Code, out.Unsaved
	}
	free := blockDeletesSave(t)
	for i := range 2 {
		if code, unsaved := put(); code != http.StatusInternalServerError || !unsaved {
			t.Errorf("try %d on a full disk: %d, unsaved=%v", i+1, code, unsaved)
		}
	}
	if copyBlobFile(sha) != "" {
		t.Error("the removed photo is still here")
	}
	free()
	if code, unsaved := put(); code != http.StatusOK || unsaved {
		t.Errorf("sent again with room: %d, unsaved=%v", code, unsaved)
	}
	if !savedDelete(t, sha, owner.pk) {
		t.Error("answered as kept, but not saved")
	}
}

// B's side: the swap is marked only when A kept B's deletes. A round goes on
// when A says so itself, and stops on any other failure.
func TestASwapIsMarkedOnlyWhenTheDeletesWereSaved(t *testing.T) {
	for name, tc := range map[string]struct {
		code         int
		body         string
		marked, fail bool
	}{
		"kept":                {200, `{"gone":0}`, true, false},
		"unsaved":             {500, `{"gone":0,"unsaved":true}`, false, false},
		"unsaved with a 200":  {200, `{"gone":0,"unsaved":true}`, false, false},
		"an A from before":    {500, "delete list not read\n", false, true},
		"an answer cut short": {200, `{"gone":`, false, false},
	} {
		t.Run(name, func(t *testing.T) {
			owner := newTestKey(t)
			openDeletesVault(t, owner.pk)
			old := time.Now().AddDate(0, 0, -30) // learned long before the overlap
			if _, err := keepCopyDelete(blobDeleteAuth(t, owner, nostr.Timestamp(old.Unix()), hexid('a')), owner.pk, old); err != nil {
				t.Fatal(err)
			}
			_, real := copySyncPair(t, owner)
			files := &fakeFilesA{real: real, pageSize: 10}
			var got []int
			ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch {
				case r.URL.Path != "/copy/v2/sync/deletes":
					files.ServeHTTP(w, r)
				case r.Method == http.MethodGet:
					_, _ = w.Write([]byte(`{"deletes":[]}`))
				default:
					var in copyDeleteList
					_ = json.NewDecoder(r.Body).Decode(&in)
					got = append(got, len(in.Deletes))
					w.WriteHeader(tc.code)
					_, _ = w.Write([]byte(tc.body))
				}
			}))
			t.Cleanup(ts.Close)
			_, err := newCopyClient("npub1peer", ts.URL).sync(context.Background())
			if (err != nil) != tc.fail {
				t.Errorf("the round: %v", err)
			}
			if marked := copySyncedAt("npub1peer"+copySyncDeletesMark) != 0; marked != tc.marked {
				t.Errorf("swap marked: %v, want %v", marked, tc.marked)
			}
			_, _ = newCopyClient("npub1peer", ts.URL).sync(context.Background())
			if again := len(got) == 2 && got[1] == 1; again == tc.marked {
				t.Errorf("the old delete per round: %v", got)
			}
		})
	}
}

// B can't save A's deletes: the swap isn't marked, and once there is room the
// whole list is asked for again and saved.
func TestDeletesNotSavedHereAreAskedForAgain(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	sha := addBlob(t, owner.pk, []byte("removed on A"))
	_, real := copySyncPair(t, owner)
	a := &deletesA{fakeFilesA: &fakeFilesA{real: real, pageSize: 10}, deletes: deleteItems(blobDeleteAuth(t, owner, nostr.Now()+1, sha))}
	ts := httptest.NewServer(a)
	t.Cleanup(ts.Close)
	free := blockDeletesSave(t)
	if _, err := newCopyClient("npub1peer", ts.URL).sync(context.Background()); copyErrorCode(err) != "partial" {
		t.Errorf("the round on a full disk: %v", err)
	}
	if copyBlobFile(sha) != "" {
		t.Error("the removed photo is still here")
	}
	free()
	if _, err := newCopyClient("npub1peer", ts.URL).sync(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(a.asked) != 2 || a.asked[1] != "0" {
		t.Errorf("asked since %v, want the whole list twice", a.asked)
	}
	if !savedDelete(t, sha, owner.pk) {
		t.Error("the delete was not saved")
	}
}
