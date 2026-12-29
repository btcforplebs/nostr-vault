//go:build !(js && wasm)

package main

// A built copy outlives A's app. Only the job in memory knew who may read a
// copy, so closing A in the middle of one threw it away and B started from
// zero. Its manifest, its token's hash and its time are now kept beside the
// parts. The token itself is not: B still has to show it, and bearer still
// checks that B is a paired device.

import (
	"encoding/json"
	"os"
	"path/filepath"
	"time"
)

const copyJobFile = "job.json"

type copyJobDisk struct {
	Manifest copyManifest `json:"manifest"`
	Token    string       `json:"token"` // sha256 of the bearer
	Built    int64        `json:"built"`
}

func saveCopyJob(dir string, m copyManifest, token string, built time.Time) error {
	raw, err := json.Marshal(copyJobDisk{Manifest: m, Token: token, Built: built.Unix()})
	if err != nil {
		return err
	}
	tmp := filepath.Join(dir, copyJobFile+".tmp")
	if err := os.WriteFile(tmp, raw, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, filepath.Join(dir, copyJobFile))
}

// loadJob reads back the finished copy an earlier run left in id's folder
// (s.mu held): nil when there is none, it is past copyKeepFor, or no device
// holds its token any more.
func (s *copyServer) loadJob(id string) *copyJob {
	dir := filepath.Join(s.cache(), id)
	raw, err := os.ReadFile(filepath.Join(dir, copyJobFile))
	if err != nil {
		return nil
	}
	var d copyJobDisk
	if json.Unmarshal(raw, &d) != nil || d.Manifest.ID != id || d.Manifest.State != "ready" || d.Manifest.Owner != config.OwnerPubKey {
		return nil
	}
	built := time.Unix(d.Built, 0)
	if s.now().Sub(built) > copyKeepFor {
		return nil
	}
	s.loadTokens()
	for _, t := range s.tokens {
		if t.Hash == d.Token {
			return &copyJob{manifest: d.Manifest, dir: dir, token: d.Token, built: built}
		}
	}
	return nil
}
