package main

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func writeRelayList(t *testing.T, dir, name, json string) string {
	t.Helper()
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, []byte(json), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestReloadRelayListsSwapsListsAndWakes(t *testing.T) {
	dir := t.TempDir()
	saved := config
	t.Cleanup(func() { config = saved; resetLiveRelayLists() })
	config.BlastrRelays = []string{"wss://a.example"}
	config.DmRelays = []string{"wss://dm.example"}
	config.ImportSeedRelays = []string{"wss://a.example"}
	config.DesktopVaultURLs = []string{"wss://vault.example"}
	resetLiveRelayLists()

	setHostEnv("BLASTR_RELAYS_FILE", writeRelayList(t, dir, "b.json", `["wss://a.example","b.example"]`))
	setHostEnv("DM_RELAYS_FILE", writeRelayList(t, dir, "d.json", `["wss://dm.example"]`))
	setHostEnv("IMPORT_SEED_RELAYS_FILE", writeRelayList(t, dir, "s.json", `["wss://a.example"]`))
	t.Cleanup(func() {
		for _, k := range []string{"BLASTR_RELAYS_FILE", "DM_RELAYS_FILE", "IMPORT_SEED_RELAYS_FILE"} {
			hostEnv.Lock()
			delete(hostEnv.m, k)
			hostEnv.Unlock()
		}
	})

	stale := []string{"wss://a.example"}
	reachableImportRelays.Store(&stale)
	t.Cleanup(func() { reachableImportRelays.Store(nil) })
	woke := relayListsChanged()
	changed, err := reloadRelayLists()
	if err != nil || !changed {
		t.Fatalf("reload: changed=%v err=%v", changed, err)
	}
	select {
	case <-woke:
	default:
		t.Fatal("relayListsChanged not closed")
	}
	if got := blastrRelays(); len(got) != 2 || got[1] != "wss://b.example" {
		t.Fatalf("blastr %v", got)
	}
	// The desktop Vault stays a seed relay, as at a start.
	if got := importSeedRelays(); len(got) != 2 || got[1] != "wss://vault.example" {
		t.Fatalf("seeds %v", got)
	}
	// The old reachability check no longer applies to the new seeds.
	if reachableImportRelays.Load() != nil {
		t.Fatal("reachableImportRelays kept the old seeds")
	}
	// Same files again: nothing changes, nothing wakes.
	woke = relayListsChanged()
	if changed, _ := reloadRelayLists(); changed {
		t.Fatal("unchanged lists reported as changed")
	}
	select {
	case <-woke:
		t.Fatal("woke without a change")
	default:
	}
	// A start goes back to config's lists.
	resetLiveRelayLists()
	if got := blastrRelays(); len(got) != 1 {
		t.Fatalf("after reset %v", got)
	}
}

func TestReloadRelayListsKeepsListsWhenAFileIsUnreadable(t *testing.T) {
	saved := config
	t.Cleanup(func() { config = saved; resetLiveRelayLists() })
	config.BlastrRelays = []string{"wss://a.example"}
	resetLiveRelayLists()
	setHostEnv("BLASTR_RELAYS_FILE", filepath.Join(t.TempDir(), "missing.json"))
	t.Cleanup(func() { hostEnv.Lock(); delete(hostEnv.m, "BLASTR_RELAYS_FILE"); hostEnv.Unlock() })
	if _, err := reloadRelayLists(); err == nil {
		t.Fatal("want an error")
	}
	if got := blastrRelays(); len(got) != 1 || got[0] != "wss://a.example" {
		t.Fatalf("blastr %v", got)
	}
}

func TestInboxSessionEndsWhenRelaysChange(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	l := &liveInboxRelays{relays: []string{"wss://a", "wss://b"}, changed: make(chan struct{})}
	relays, sub, end := l.session(ctx)
	if len(relays) != 2 {
		t.Fatal(relays)
	}
	// The same set in another order is no change.
	l.set([]string{"wss://b", "wss://a"})
	select {
	case <-sub.Done():
		t.Fatal("ended on the same set")
	case <-time.After(20 * time.Millisecond):
	}
	l.set([]string{"wss://a", "wss://c"})
	select {
	case <-sub.Done():
	case <-time.After(time.Second):
		t.Fatal("session didn't end on a change")
	}
	if !end() {
		t.Fatal("end should report the move")
	}
	if got := l.get(); got[1] != "wss://c" {
		t.Fatal(got)
	}
	// A session that ends on its own is not a move.
	_, _, end2 := l.session(ctx)
	if end2() {
		t.Fatal("no change, no move")
	}
}
