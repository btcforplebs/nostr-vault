//go:build !(js && wasm)

package main

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"testing/synctest"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

func daysBack(n int) int64 { return time.Now().AddDate(0, 0, -n).Unix() }

func photoFrom(owner, data string, days int) copyFile {
	f := ownFile(owner, []byte(data), "image/jpeg")
	f.CreatedAt = daysBack(days)
	return f
}

func savePhoto(t *testing.T, f copyFile, data string) {
	t.Helper()
	if err := os.WriteFile(config.BlossomPath+f.SHA256, []byte(data), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := putCopyFileRecord(context.Background(), f); err != nil {
		t.Fatal(err)
	}
}

func notedJustNow(t *testing.T) {
	t.Helper()
	if at := copyNotedFrom(); at < time.Now().Unix()-60 {
		t.Fatalf("noted from %v, want now", time.Unix(at, 0))
	}
}

// The daily full list, fetching.
func TestDailyListBringsNoRemovedPhotoBack(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	gone, missing := photoFrom(owner.pk, "gone", 90), photoFrom(owner.pk, "missing", 15)
	onlyRecord, damaged := photoFrom(owner.pk, "only its record", 16), photoFrom(owner.pk, "damaged", 80)
	bytesOf := map[string]string{gone.SHA256: "gone", missing.SHA256: "missing", onlyRecord.SHA256: "only its record", damaged.SHA256: "damaged"}
	for _, f := range []copyFile{onlyRecord, damaged} {
		savePhoto(t, f, bytesOf[f.SHA256])
	}
	if err := os.Remove(config.BlossomPath + onlyRecord.SHA256); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(config.BlossomPath+damaged.SHA256, config.BlossomPath+damaged.SHA256+".corrupt"); err != nil {
		t.Fatal(err)
	}
	url := pullFrom(t, owner, []copyFile{missing, onlyRecord, damaged, gone}, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(bytesOf[filepath.Base(r.URL.Path)]))
	})
	here := func(f copyFile) bool { return copyBlobFile(f.SHA256) != "" }
	markCopySynced(copyNotedMark, daysBack(20))
	for range 2 {
		markCopySynced("npub1peer", time.Now().Unix())
		markCopySynced("npub1peer"+copySyncAllFilesMark, 0)
		if _, err := newCopyClient("npub1peer", url).sync(context.Background()); err != nil {
			t.Fatal(err)
		}
		if here(gone) || here(onlyRecord) {
			t.Fatal("a removed photo came back")
		}
		if !here(missing) || !here(damaged) {
			t.Fatalf("missing here=%v, damaged here=%v", here(missing), here(damaged))
		}
		if copySyncedAt("npub1peer"+copySyncAllFilesMark) == 0 {
			t.Fatal("what was left out held the full round open")
		}
	}
	clearCopySynced("npub1peer") // a first copy brings everything
	if _, err := newCopyClient("npub1peer", url).sync(context.Background()); err != nil || !here(gone) {
		t.Fatalf("first copy: here=%v err=%v", here(gone), err)
	}
}

// Offered by another device, and sent without asking.
func TestReceiverTakesNoRemovedPhotoBack(t *testing.T) {
	v := newTwoVaults(t)
	filesOn(t, true, true)
	gone, missing := photoFrom(v.owner.pk, "gone", 90), photoFrom(v.owner.pk, "missing", 15)
	savePhoto(t, gone, "gone")
	savePhoto(t, missing, "missing")
	markCopySynced(copyNotedMark, daysBack(20)) // the two vaults share it here
	for range 2 {
		markCopySynced("npub1peer"+copySyncAllSentMark, 0)
		if _, err := v.sync(); err != nil {
			t.Fatal(err)
		}
		if there, _ := v.onAHas(gone.SHA256); there {
			t.Fatal("a removed photo came back")
		}
		if there, records := v.onAHas(missing.SHA256); !there || records != 1 {
			t.Fatal("the missing photo did not arrive")
		}
	}
	_, do := copySyncServerFor(t, v.owner)
	v.onA(func() {
		if rec := do(http.MethodPut, putPath(gone, 0), []byte("gone")); rec.Code != http.StatusForbidden {
			t.Fatalf("put: %d", rec.Code)
		}
	})
	markCopySynced(copyNotedMark, copyNotedAlways) // a new vault takes it
	markCopySynced("npub1peer"+copySyncAllSentMark, 0)
	if _, err := v.sync(); err != nil {
		t.Fatal(err)
	}
	if there, _ := v.onAHas(gone.SHA256); !there {
		t.Fatal("a new vault did not take the older photo")
	}
}

func TestOnlyANewVaultHasNotedEverything(t *testing.T) {
	start := func(t *testing.T, file string) {
		t.Helper()
		t.Chdir(t.TempDir())
		prev := config.BlossomPath
		config.BlossomPath = "blossom/"
		t.Cleanup(func() { config.BlossomPath = prev })
		for _, dir := range []string{"db/outbox", "blossom"} {
			if err := os.MkdirAll(dir, 0o755); err != nil {
				t.Fatal(err)
			}
		}
		for _, name := range []string{"relays_import.json", ".env", file} { // the apps' settings, then file
			if name == "" {
				continue
			}
			if err := os.MkdirAll(filepath.Dir(name), 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(name, []byte("{}"), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		setCopyNoted()
	}
	t.Run("new, used, then a backup restored", func(t *testing.T) {
		start(t, "")
		if err := os.WriteFile("db/outbox/data.mdb", []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
		setCopyNoted()
		if at := copyNotedFrom(); at != copyNotedAlways {
			t.Fatalf("a new vault notes from %v", time.Unix(at, 0))
		}
		restartCopyNoted()
		setCopyNoted()
		notedJustNow(t)
	})
	for _, left := range []string{"db/outbox/data.mdb", "data/outbox/000001.sst", "blossom/" + hexid('a'), copyDeletesFile, copyTokensFile, copySyncFile, copyRemovedHereFile, verifiedSigsFile} {
		t.Run("older vault with "+left, func(t *testing.T) {
			start(t, left)
			notedJustNow(t)
		})
	}
}

// An older delete that another device handed over is no proof for this one.
func TestSwappedDeleteDoesNotDateThisDevice(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	if kept, _ := keepCopyDelete(blobDeleteAuth(t, owner, nostr.Timestamp(daysBack(25)), hexid('a')), owner.pk, time.Unix(daysBack(25), 0)); len(kept) != 1 {
		t.Fatal("not kept")
	}
	setCopyNoted()
	notedJustNow(t)
}

// The day is never later than now: a clock that was ahead at the first start.
func TestClockAheadDoesNotKeepNewPhotosOut(t *testing.T) {
	v := newTwoVaults(t)
	filesOn(t, true, true)
	markCopySynced(copyNotedMark, time.Now().AddDate(1, 0, 0).Unix())
	notedJustNow(t)
	time.Sleep(1100 * time.Millisecond)
	f := photoFrom(v.owner.pk, "taken after", 0)
	savePhoto(t, f, "taken after")
	if _, err := v.sync(); err != nil {
		t.Fatal(err)
	}
	if there, _ := v.onAHas(f.SHA256); !there {
		t.Fatal("a new photo was refused")
	}
}

// The clock is far behind at one start (synctest's begins in 2000), right after.
func TestClockBehindKeepsTheDay(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	at := func(mark int64, wrong func()) int64 {
		markCopySynced(copyNotedMark, mark)
		synctest.Test(t, func(t *testing.T) { wrong() })
		return copyNotedFrom()
	}
	day := daysBack(10)
	if got := at(day, setCopyNoted); got != day {
		t.Errorf("the day went from %v to %v", time.Unix(day, 0), time.Unix(got, 0))
	}
	if got := at(copyNotedAlways, setCopyNoted); got != copyNotedAlways {
		t.Errorf("a new vault now notes from %v", time.Unix(got, 0))
	}
	// Meanwhile nothing older is taken, whatever its date.
	synctest.Test(t, func(t *testing.T) {
		markCopySynced(copyNotedMark, 0)
		if !copyMaybeRemoved(context.Background(), photoFrom(owner.pk, "x", 0), copyNotedFrom()) {
			t.Error("took a file with no day set")
		}
	})
	// A backup restored then: the day is unknown, and set once the clock is right.
	at(day, restartCopyNoted)
	notedJustNow(t)
}

// A day an earlier build saved from a wrong clock counts as none.
func TestDayFromAWrongClockIsRepaired(t *testing.T) {
	openDeletesVault(t, newTestKey(t).pk)
	for _, saved := range []int64{2, time.Date(2000, 1, 1, 0, 0, 0, 0, time.UTC).Unix(), copyNotedFirst - 1} {
		markCopySynced(copyNotedMark, saved)
		setCopyNoted()
		notedJustNow(t)
		if copySyncedAt(copyNotedMark) < copyNotedFirst {
			t.Fatal("not written")
		}
	}
	markCopySynced(copyNotedMark, copyNotedAlways)
	setCopyNoted()
	if copyNotedFrom() != copyNotedAlways {
		t.Fatal("a new vault's marker went")
	}
}

// A delete that arrives while the list can't be read isn't saved over it.
func TestUnreadableDeleteListIsNotOverwritten(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root reads anything")
	}
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	_, do := copySyncServerFor(t, owner)
	if _, err := keepCopyDelete(blobDeleteAuth(t, owner, nostr.Now(), hexid('a')), owner.pk, time.Now()); err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(copyDeletesFile)
	if err != nil {
		t.Fatal(err)
	}
	copyDeletesCache = nil // a restart
	if err := os.Chmod(copyDeletesFile, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(copyDeletesFile, 0o600) })
	next := blobDeleteAuth(t, owner, nostr.Now(), hexid('b'))
	body, _ := json.Marshal(copyDeleteList{Deletes: deleteItems(next)})
	put := func() int { return do(http.MethodPut, "/copy/v2/sync/deletes", body).Code }
	if code := put(); code != http.StatusInternalServerError {
		t.Errorf("another device's delete: %d", code)
	}
	if rec := do(http.MethodGet, "/copy/v2/sync/deletes?since=0", nil); rec.Code != http.StatusInternalServerError {
		t.Errorf("the list was handed out: %d", rec.Code)
	}
	if reject, _, code := noteCopyDeleteAuth(context.Background(), next, hexid('b'), ""); !reject || code != http.StatusServiceUnavailable {
		t.Errorf("the owner's delete: reject=%v %d", reject, code)
	}
	if err := os.Chmod(copyDeletesFile, 0o600); err != nil {
		t.Fatal(err)
	}
	if after, _ := os.ReadFile(copyDeletesFile); string(after) != string(before) {
		t.Fatal("the list was saved over")
	}
	if code := put(); code != http.StatusOK || len(deletesKept(t)) != 2 {
		t.Errorf("sent again: %d, %d kept", code, len(deletesKept(t)))
	}
}

// A list of removals that is damaged (here, or set aside by the app) or can't
// be read, after a restart. pull fetches week's photo; offer has it offered.
func TestLostRemovalsKeepPhotosOut(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root reads anything")
	}
	write := func(name, body string, mode os.FileMode) func(*testing.T) {
		return func(t *testing.T) {
			if err := os.WriteFile(name, []byte(body), 0o600); err != nil {
				t.Fatal(err)
			}
			if err := os.Chmod(name, mode); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = os.Chmod(name, 0o600) })
		}
	}
	for name, tc := range map[string]struct {
		lose func(*testing.T)
		read string // the file that only has to be readable again
	}{
		"delete list damaged":      {lose: write(copyDeletesFile, `{"cut`, 0o600)},
		"removed here damaged":     {lose: write(copyRemovedHereFile, `{"byAcc`, 0o600)},
		"removed here set aside":   {lose: write(copyRemovedHereFile+".corrupt-1", `{"byAcc`, 0o600)},
		"delete list not readable": {lose: write(copyDeletesFile, `{}`, 0), read: copyDeletesFile},
		"removed here unreadable":  {lose: write(copyRemovedHereFile, `{"byAccount":{}}`, 0), read: copyRemovedHereFile},
	} {
		t.Run(name, func(t *testing.T) {
			owner := newTestKey(t)
			openDeletesVault(t, owner.pk)
			_, do := copySyncServerFor(t, owner)
			filesOn(t, true, true)
			copyRemovedHere.set, copyDeletesCache = nil, nil
			t.Cleanup(func() { copyRemovedHere.set, copyDeletesCache = nil, nil })
			f := photoFrom(owner.pk, "maybe removed", 3) // within the usual week
			url := pullFrom(t, owner, []copyFile{f}, func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("maybe removed")) })
			tc.lose(t)
			last := time.Now().Unix() - 60
			round := func() bool {
				markCopySynced("npub1peer", last)
				_, err := newCopyClient("npub1peer", url).sync(context.Background())
				if _, unread := copyDeletedAt(); (err != nil) != (unread != nil) { // the lists are swapped first
					t.Errorf("the round: %v, delete list: %v", err, unread)
				}
				return copyBlobFile(f.SHA256) != ""
			}
			if got := askWant(t, do, f); len(got.Want) != 0 || got.Take == (tc.read != "") {
				t.Errorf("offered: %+v", got)
			}
			if rec := do(http.MethodPut, putPath(f, 0), []byte("maybe removed")); rec.Code != http.StatusForbidden {
				t.Errorf("put: %d", rec.Code)
			}
			if round() {
				t.Error("the round fetched it")
			}
			if tc.read == "" {
				notedJustNow(t)
				at := copySyncedAt(copyNotedMark)
				time.Sleep(1100 * time.Millisecond)
				if _, _ = copyRemovalsRead(); copySyncedAt(copyNotedMark) != at {
					t.Error("the same damaged list was counted twice")
				}
				return
			}
			if copySyncedAt("npub1peer") != last {
				t.Error("the round was marked done")
			}
			if copySyncedAt(copyNotedMark) != copyNotedAlways {
				t.Error("the day moved")
			}
			if err := os.Chmod(tc.read, 0o600); err != nil {
				t.Fatal(err)
			}
			if !round() {
				t.Error("readable again, and still left out")
			}
		})
	}
}

// Without its marks a paired device looks like one that never copied.
func TestLostMarksAreNoFirstCopy(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root reads anything")
	}
	for _, how := range []string{"damaged", "gone", "unreadable"} {
		t.Run(how, func(t *testing.T) {
			owner := newTestKey(t)
			openDeletesVault(t, owner.pk)
			gone, recent := photoFrom(owner.pk, "gone", 60), photoFrom(owner.pk, "recent", 2)
			url := pullFrom(t, owner, []copyFile{recent, gone}, func(w http.ResponseWriter, r *http.Request) {
				if filepath.Base(r.URL.Path) == gone.SHA256 {
					_, _ = w.Write([]byte("gone"))
				} else {
					_, _ = w.Write([]byte("recent"))
				}
			})
			markCopySynced(copyNotedMark, daysBack(20))
			markCopySynced("npub1peer", time.Now().Unix())
			switch how {
			case "damaged":
				_ = os.WriteFile(copySyncFile, []byte(`{"npub`), 0o600)
			case "gone":
				_ = os.Remove(copySyncFile)
			case "unreadable":
				_ = os.Chmod(copySyncFile, 0)
			}
			_, err := newCopyClient("npub1peer", url).sync(context.Background())
			if copyBlobFile(gone.SHA256) != "" {
				t.Error("a removed photo came back")
			}
			if how == "unreadable" {
				_ = os.Chmod(copySyncFile, 0o600)
				if err == nil || copySyncedAt(copyNotedMark) != daysBack(20) && copySyncedAt(copyNotedMark) > daysBack(19) {
					t.Errorf("went on: %v, or the marks were written over", err)
				}
				return
			}
			if err != nil || copyBlobFile(recent.SHA256) == "" {
				t.Errorf("this week's photo did not come: %v", err)
			}
			for range 2 { // and it stays so
				markCopySynced("npub1peer"+copySyncAllFilesMark, 0)
				if _, err := newCopyClient("npub1peer", url).sync(context.Background()); err != nil || copyBlobFile(gone.SHA256) != "" {
					t.Errorf("a later round: %v", err)
				}
			}
			clearCopySynced("npub1peer") // linked again: a real first copy
			if _, err := newCopyClient("npub1peer", url).sync(context.Background()); err != nil || copyBlobFile(gone.SHA256) == "" {
				t.Errorf("a new first copy left it out: %v", err)
			}
		})
	}
}
