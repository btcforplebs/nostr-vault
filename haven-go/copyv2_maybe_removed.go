//go:build !(js && wasm)

package main

// Files the owner removed here before removals were noted, or whose note was
// lost (docs/MESH_COPY_V2_CONTRACT.md §6.3).
//
// The delete list and "Delete from this device" keep another device from
// bringing a removed file back. Earlier versions kept neither, so a file they
// removed looks like one that never arrived. Each device therefore keeps a
// day: from then on it has surely noted every removal. An older file that is
// missing here is left alone.

import (
	"context"
	"errors"
	iofs "io/fs"
	"log/slog"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const (
	// copyNotedMark: that day, in copy_sync.json.
	copyNotedMark = "#deletes-noted"
	// copyNotedAlways: this vault began on a version that notes removals.
	copyNotedAlways = 1
	// copyRemovalsLostMark: when a damaged list of removals was found. What it
	// held may be days old, so until then even a usual round's week is checked.
	copyRemovalsLostMark = "#deletes-lost"
)

// copyNotedFirst: no version noted removals before this day. A clock that
// says earlier is wrong, and so is a day saved from it.
var copyNotedFirst = time.Date(2026, 11, 28, 0, 0, 0, 0, time.UTC).Unix()

var errCopyClock = errors.New("the clock is behind")

// setCopyNoted sets the day once, before the stores open. A vault that begins
// now has noted everything; any other counts from now, its first run of this
// version. (The oldest entry on the delete list proves nothing: lists are
// swapped, so it may be another device's.)
func setCopyNoted() {
	if _, err := os.Stat(copySyncFile); errors.Is(err, os.ErrNotExist) && copyVaultIsNew() {
		markCopySynced(copyNotedMark, copyNotedAlways)
		return
	}
	copyNotedFrom()
}

// restartCopyNoted: removals from before now may be unknown here, as after a
// restored backup. While the clock is behind no day is written: it is unset,
// and set to the first right one (copyNotedFrom).
func restartCopyNoted() {
	at := time.Now().Unix()
	if at < copyNotedFirst {
		at = 0
	}
	markCopySynced(copyNotedMark, at)
}

// copyNotedFrom: the day; now when none was set, or it can't be right (from
// before the first, or ahead: a clock that was wrong). While the clock is
// behind nothing is written, and with no day every missing file may be a
// removed one.
func copyNotedFrom() int64 {
	at, now := copySyncedAt(copyNotedMark), time.Now().Unix()
	if at == copyNotedAlways {
		return at
	}
	if now < copyNotedFirst {
		return math.MaxInt64
	}
	if at < copyNotedFirst || at > now {
		restartCopyNoted()
		return now
	}
	return at
}

// noteRemovalsLost: file, a list of removals, is damaged. Counted once per
// write of it; an error when it can't be now. The apps set theirs aside as
// <name>.corrupt-<unix time>, Android in ms.
func noteRemovalsLost(file string) error {
	now := time.Now().Unix()
	if now < copyNotedFirst {
		return errCopyClock // can't be dated: nothing comes until it can
	}
	st, err := os.Stat(file)
	if err != nil {
		return err
	}
	found := st.ModTime().Unix()
	if _, when, ok := strings.Cut(file, ".corrupt-"); ok {
		n, _ := strconv.ParseInt(when, 10, 64)
		if n > 1e11 {
			n /= 1000
		}
		found = max(found, n)
	}
	if copySyncedAt(copyRemovalsLostMark) >= min(found, now) {
		return nil
	}
	slog.Error("copy: a list of removed files is damaged, older files are left alone", "file", file)
	restartCopyNoted()
	markCopySynced(copyRemovalsLostMark, now)
	return nil
}

// copyRemovalsRead: the delete list (copyDeletedAt), or an error while a list
// of removals is there but can't be read. Nobody can tell then what may come,
// so nothing does.
func copyRemovalsRead() (map[string]int64, error) {
	deleted, err := copyDeletedAt()
	if err != nil {
		return nil, err
	}
	aside, _ := filepath.Glob(copyRemovedHereFile + ".corrupt-*")
	for _, file := range aside {
		if err := noteRemovalsLost(file); err != nil {
			return nil, err
		}
	}
	if _, err := os.ReadFile(copyRemovedHereFile); errors.Is(err, os.ErrNotExist) {
		return deleted, nil
	} else if err != nil {
		return nil, err
	}
	if _, ok := readCopyRemovedHere(); !ok {
		if err := noteRemovalsLost(copyRemovedHereFile); err != nil {
			return nil, err
		}
	}
	return deleted, nil
}

// copyVaultIsNew: no vault was ever here. The apps make empty folders and
// write their settings before the first start, so those don't count. When
// something can't be read, the answer is no.
func copyVaultIsNew() bool {
	for _, name := range []string{"copy_*", copyInDir, copyPartsDir, copyRemovedHereFile + "*", verifiedSigsFile, "import_jobs.json*", "haven_backup.zip"} {
		if found, err := filepath.Glob(name); err != nil || len(found) > 0 {
			return false
		}
	}
	for _, dir := range []string{"db", "data", config.BlossomPath} {
		err := filepath.WalkDir(dir, func(_ string, d iofs.DirEntry, err error) error {
			if err == nil && !d.IsDir() && d.Name() != "LOCK" {
				return errors.New("a file")
			}
			return err
		})
		if err != nil && !errors.Is(err, iofs.ErrNotExist) {
			return false
		}
	}
	return true
}

// copyMaybeRemovedBefore: files older than this are fetched only when they
// can't be removed ones. since: from when this round lists notes. A usual
// round's own week comes as ever; a first copy (since 0) brings everything,
// but not one that only looks first because the marks were lost.
func copyMaybeRemovedBefore(marks map[string]int64, peer string, since int64) int64 {
	_, _ = copyRemovalsRead() // finds a damaged list first
	if since == 0 {
		if marks[copyPeerKey(peer)+copyLostSuffix] == 0 {
			return 0
		}
		since = time.Now().Add(-copySyncOverlap).Unix()
	}
	return max(since, copySyncedAt(copyRemovalsLostMark))
}

// copyMaybeRemoved: the owner may have removed f, which is not here. Its
// record left without the file says so too, unless the file was set aside as
// damaged: then it is missed.
func copyMaybeRemoved(ctx context.Context, f copyFile, noted int64) bool {
	if copyFileRecorded(ctx, f) {
		damaged, _ := filepath.Glob(config.BlossomPath + f.SHA256 + "*.corrupt")
		return len(damaged) == 0
	}
	return f.CreatedAt < noted
}
