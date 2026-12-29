//go:build !(js && wasm)

package main

// What may still stop a file of the catch-up while it moves (copyv2_files.go):
// the switch going off, a full disk, and a delete that comes at the last
// moment.

import (
	"context"
	"errors"
	"log/slog"
	"os"
	"strconv"
	"sync"
)

// errCopyNoFit: this file does not fit now. Smaller ones may.
var errCopyNoFit = errors.New("no space for this file")

// ─── the switch ────────────────────────────────────────────────────────────

var (
	copyTakeMu  sync.Mutex
	copyTakeOff = make(chan struct{})
)

func setCopyFiles(take, give bool) {
	copyTakeMu.Lock()
	defer copyTakeMu.Unlock()
	if copyFilesTake.Swap(take) && !take {
		close(copyTakeOff)
		copyTakeOff = make(chan struct{})
	}
	copyFilesGive.Store(give)
}

// copyTakeOffSignal closes when the app next switches taking files off. An
// app that never called SetCopyFilesC cannot switch it off, so its pulls run
// as they always did.
func copyTakeOffSignal() <-chan struct{} {
	copyTakeMu.Lock()
	defer copyTakeMu.Unlock()
	return copyTakeOff
}

// untilOff: ctx, cancelled as well when off closes.
func untilOff(ctx context.Context, off <-chan struct{}) (context.Context, context.CancelFunc) {
	ctx, cancel := context.WithCancel(ctx)
	go func() {
		select {
		case <-off:
			cancel()
		case <-ctx.Done():
		}
	}()
	return ctx, cancel
}

// ─── the disk ──────────────────────────────────────────────────────────────

// partFits: whether rest more bytes leave copyHeadroom free where parts go.
func (c *copyClient) partFits(rest int64) bool {
	if os.MkdirAll(copyPartsDir, 0o700) != nil {
		return true // the write says what is wrong
	}
	look := c.free
	if look == nil {
		look = freeBytes
	}
	free, ok := look(copyPartsDir)
	return !ok || free >= uint64(max(rest, 0))+copyHeadroom
}

// copyFileSize: the size f was listed with, 0 when it names none.
func copyFileSize(f copyFile) int64 {
	n, _ := strconv.ParseInt(f.Size, 10, 64)
	return max(n, 0)
}

// partWriteFailed: err came from this device's disk, not from the line.
func partWriteFailed(err error) bool {
	var pe *os.PathError
	return errors.As(err, &pe)
}

// ─── the last-moment delete ────────────────────────────────────────────────

// settleCopyFile files the record of f, just moved into place, and then looks
// at the delete lists once more: hashing a big file takes a while, and a
// delete that came meanwhile found nothing to remove. One filed after this
// look finds the file and its record. False when f went again. wasHere: the
// file was on this device before, by another way.
func settleCopyFile(ctx context.Context, f copyFile, wasHere bool) (bool, error) {
	ctx = context.WithoutCancel(ctx) // a cut line must not leave half of this
	err := putCopyFileRecord(ctx, f)
	deleted, derr := copyRemovalsRead()
	if derr != nil {
		// It may have been deleted while it came: out again, asked for later.
		if !wasHere {
			applyCopyDelete(ctx, f.SHA256, f.Pubkey, f.CreatedAt)
		}
		return false, derr
	}
	if copyIsDeleted(deleted, f.SHA256, f.Pubkey, f.CreatedAt) {
		applyCopyDelete(ctx, f.SHA256, f.Pubkey, deleted[copyDeleteKey(f.SHA256, f.Pubkey)])
		return false, nil
	}
	if !wasHere && copyIsRemovedHere(f.SHA256) {
		applyCopyDelete(ctx, f.SHA256, f.Pubkey, f.CreatedAt)
		if copyBlobFile(f.SHA256) != "" { // another account's record kept it
			if derr := deleteBlobFiles(f.SHA256); derr != nil {
				slog.Warn("copy: file taken off this device not removed", "sha256", f.SHA256, "error", derr)
			}
		}
		return false, nil
	}
	return true, err
}
