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
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const (
	// copyNotedMark: that day, in copy_sync.json.
	copyNotedMark = "#removals-noted"
	// copyNotedAlways: this vault began on a version that notes removals.
	copyNotedAlways = 1
	// copyRemovalsLostMark: when a damaged list of removals was found. What it
	// held may be days old, so until then even a usual round's week is checked.
	copyRemovalsLostMark = "#removals-lost"
)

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
// restored backup.
func restartCopyNoted() { markCopySynced(copyNotedMark, copyNotedNow()) }

// copyNotedNow: now. A clock that is behind must not make the day earlier
// than the first version that noted removals.
func copyNotedNow() int64 {
	return max(time.Now().Unix(), time.Date(2026, 11, 28, 0, 0, 0, 0, time.UTC).Unix())
}

// copyNotedFrom: the day; now when it was never set, or lies ahead (a clock
// that was ahead).
func copyNotedFrom() int64 {
	now := copyNotedNow()
	if at := copySyncedAt(copyNotedMark); at != 0 && at <= now {
		return at
	}
	restartCopyNoted()
	return now
}

// noteRemovalsLost: file, a list of removals, is damaged. Counted once per
// write of it. The apps set theirs aside as
// <name>.corrupt-<unix time>, Android in ms.
func noteRemovalsLost(file string) {
	st, err := os.Stat(file)
	if err != nil {
		return
	}
	found := st.ModTime().Unix()
	if _, when, ok := strings.Cut(file, ".corrupt-"); ok {
		n, _ := strconv.ParseInt(when, 10, 64)
		if n > 1e11 {
			n /= 1000
		}
		found = max(found, n)
	}
	if copySyncedAt(copyRemovalsLostMark) >= min(found, copyNotedNow()) {
		return
	}
	slog.Error("copy: a list of removed files is damaged, older files are left alone", "file", file)
	restartCopyNoted()
	markCopySynced(copyRemovalsLostMark, copyNotedNow())
}

// copyRemovalsRead: an error while a list of removals is there but can't be
// read. Nobody can tell then what may come, so nothing does.
func copyRemovalsRead() error {
	copyDeletedAt() // notes a damaged one
	f, err := os.Open(copyDeletesFile)
	if err == nil {
		f.Close()
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	aside, _ := filepath.Glob(copyRemovedHereFile + ".corrupt-*")
	for _, file := range aside {
		noteRemovalsLost(file)
	}
	if _, err := os.ReadFile(copyRemovedHereFile); errors.Is(err, os.ErrNotExist) {
		return nil
	} else if err != nil {
		return err
	}
	if _, ok := readCopyRemovedHere(); !ok {
		noteRemovalsLost(copyRemovedHereFile)
	}
	return nil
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
	_ = copyRemovalsRead() // finds a damaged list first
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
