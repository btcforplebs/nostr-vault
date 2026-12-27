//go:build !cshared && !(js && wasm)

package main

// A box's first copy that was cut off. On a phone the app starts it again
// with what it holds; a box has nobody to do that, so its next catch-up with
// that device does. And a download no copy will use any more goes, so it
// doesn't fill the disk. Only copyInDir is ever cleared: what a copy put in
// the vault stays.

import (
	"context"
	"errors"
	"log"
	"os"
	"path/filepath"
	"time"
)

// copyInKeep: a download nothing was added to for this long goes. The other
// device keeps its side of a copy for one day only (copyKeepFor).
const copyInKeep = copyPartsKeep

// boxSweepEvery: how often a running box looks for those.
const boxSweepEvery = 24 * time.Hour

// finishFirstCopy carries on a first copy from c's peer that was cut off.
// Nil: nothing (more) to carry on, the catch-up can start. Any error: the
// download waits for the next round.
func (c *copyClient) finishFirstCopy(ctx context.Context) error {
	if _, err := os.Stat(c.dir); err != nil || copyPeerRemoved(c.peer) {
		return nil
	}
	st := c.loadState()
	if st == nil {
		c.emptyDir()
		return nil
	}
	// A whole catch-up since (a box from before this file ran one instead of
	// carrying on): everything is here, and a photo removed since must not
	// come back out of the old download.
	if fi, err := os.Stat(c.statePath(st.ID)); err == nil && copySyncedAt(c.peer) >= fi.ModTime().Unix() {
		return os.RemoveAll(c.dir)
	}
	boxCopy.begin(c.peer, "first")
	err := c.run(ctx, "")
	if err == nil {
		return nil
	}
	switch code := copyErrorCode(err); code {
	case "unreachable", "cancelled", "partial":
		return err
	default:
		// It can't be finished: the other device let go of it, or it doesn't
		// fit. The catch-up brings the notes and files one by one instead.
		log.Printf("📦 box: first copy from %s can't carry on (%s), catching up instead", copyPeerKey(c.peer), code)
		c.emptyDir()
		return nil
	}
}

// emptyDir clears the download but leaves its folder: a copy token with no
// folder means a finished copy (copyHolds, readCopySync).
func (c *copyClient) emptyDir() { emptyCopyDir(c.dir) }

func emptyCopyDir(dir string) {
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		_ = os.RemoveAll(filepath.Join(dir, e.Name()))
	}
}

// dropFirstCopyDir: after a whole catch-up that began at started, nothing of
// an unfinished first copy is needed.
func (c *copyClient) dropFirstCopyDir(started int64) {
	if copySyncedAt(c.peer) >= started {
		_ = os.RemoveAll(c.dir)
	}
}

// sweepBoxCopyIn clears downloads nothing was added to for copyInKeep: the
// device was removed, or never came back. Not while a copy runs.
func sweepBoxCopyIn(now time.Time) {
	copyRuns.mu.Lock()
	defer copyRuns.mu.Unlock()
	if copyRuns.running {
		return
	}
	dirs, _ := os.ReadDir(copyInDir)
	for _, d := range dirs {
		dir := filepath.Join(copyInDir, d.Name())
		entries, err := os.ReadDir(dir)
		if err != nil || len(entries) == 0 {
			continue
		}
		old := true
		for _, e := range entries {
			fi, err := e.Info()
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			if err != nil || now.Sub(fi.ModTime()) <= copyInKeep {
				old = false
			}
		}
		if old {
			log.Printf("📦 box: cleared an unfinished download from %s", d.Name())
			emptyCopyDir(dir)
		}
	}
}

// startBoxCopySweeper sweeps now and every boxSweepEvery until ctx ends.
func startBoxCopySweeper(ctx context.Context) {
	sweepBoxCopyIn(time.Now())
	go func() {
		t := time.NewTicker(boxSweepEvery)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				sweepBoxCopyIn(time.Now())
			}
		}
	}()
}
