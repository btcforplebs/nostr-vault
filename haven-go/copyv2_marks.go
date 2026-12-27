//go:build !(js && wasm)

package main

// copy_sync.json on disk: when each kind of catch-up last went well, by peer.
// Without it a paired device would look like one that never copied, and its
// next catch-up would bring everything, photos the owner removed included.

import (
	"encoding/json"
	"errors"
	"log/slog"
	"os"
	"path/filepath"
	"time"
)

// copyLostSuffix, after a peer's key: its marks were lost, so its next
// catch-up is not a first copy.
const copyLostSuffix = "#lost"

// readCopySync: the marks (copySyncMu held). When the file is damaged or
// gone, every peer this device finished a copy from is marked as lost. An
// error means it is there but can't be read now; nothing may be written then.
func readCopySync() (map[string]int64, error) {
	out := map[string]int64{}
	raw, err := os.ReadFile(copySyncFile)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return out, err
	}
	if err == nil {
		if json.Unmarshal(raw, &out) == nil && out != nil {
			return out, nil
		}
		slog.Error("copy: the catch-up marks are damaged, starting them again")
		out = map[string]int64{copyPeerKey(copyNotedMark): time.Now().Unix()}
	}
	copyPeersMu.Lock()
	peers := loadCopyPeers()
	copyPeersMu.Unlock()
	for key := range peers {
		// A copy still under way keeps its folder: that one is a first copy.
		if _, err := os.Stat(filepath.Join(copyInDir, key)); errors.Is(err, os.ErrNotExist) {
			out[key+copyLostSuffix] = 1
		}
	}
	return out, nil
}

// saveCopySync writes the marks (copySyncMu held), on the disk before the old
// file goes: a power cut leaves one of the two whole.
func saveCopySync(all map[string]int64) {
	raw, _ := json.Marshal(all)
	tmp := copySyncFile + ".tmp"
	f, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err == nil {
		_, err = f.Write(raw)
		err = errors.Join(err, f.Sync(), f.Close())
	}
	if err == nil {
		err = os.Rename(tmp, copySyncFile)
	}
	if err != nil {
		slog.Error("copy: catch-up marks not saved", "error", err)
	}
}
