package box

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

// A box that can't write mesh-devices.json (a full disk, a read-only folder)
// lets in who the file still names. Remove and Add must say so, and stop
// saying it once a later try works (DevicesReport.Unsaved).

// lockedMeshFile moves the box's mesh-devices.json to a folder of its own and
// returns what makes that folder read-only and writable again.
func lockedMeshFile(t *testing.T, api *API) (lock, unlock func()) {
	t.Helper()
	if os.Geteuid() == 0 {
		t.Skip("root writes to a read-only folder")
	}
	dir := t.TempDir()
	file := filepath.Join(dir, "mesh-devices.json")
	api.Devices.DevicesFile, api.Devices.Paired.MeshFile = file, file
	mode := func(m os.FileMode) func() {
		return func() {
			t.Helper()
			if err := os.Chmod(dir, m); err != nil {
				t.Fatal(err)
			}
		}
	}
	t.Cleanup(func() { os.Chmod(dir, 0o700) })
	return mode(0o500), mode(0o700)
}

func reportOf(t *testing.T, v any) DevicesReport {
	t.Helper()
	b, _ := json.Marshal(v)
	var r DevicesReport
	if err := json.Unmarshal(b, &r); err != nil {
		t.Fatal(err)
	}
	return r
}

func TestRemoveThatCouldNotBeSavedSaysSo(t *testing.T) {
	srv, owner, api, _, _, _ := pairingAPI(t)
	lock, unlock := lockedMeshFile(t, api)
	d := api.Devices
	engine := &EngineDevices{Mesh: api.Mesh, From: d.DevicesFile, To: filepath.Join(t.TempDir(), "engine.json")}
	d.Changed = func() { engine.Sync() }
	b := startLocalBox(t, api)
	one, two := npubOf(t, newTestKey(t)), npubOf(t, newTestKey(t))
	if _, err := d.Paired.Seed([]string{one, two}, 1); err != nil {
		t.Fatal(err)
	}
	if r, ok := d.changed(); !ok || r.Unsaved {
		t.Fatalf("a saved list: %v %+v", ok, r)
	}

	lock()
	// From the web app.
	st, out := call(t, srv, &owner, "POST", "/api/box/devices/remove", jsonBody(map[string]string{"npub": one}))
	if r := reportOf(t, out["devices"]); st != 200 || !r.Unsaved || len(r.Devices) != 1 {
		t.Fatalf("web remove: %d %v", st, out)
	}
	// Nothing is cut off yet: the mesh and the engine both still let it in.
	if eng, _ := engine.Paired(); !slices.Contains(eng, one) || !slices.Contains(readDevicesFile(t, d.DevicesFile), one) {
		t.Fatalf("the words are wrong: engine %v", eng)
	}
	// From the terminal, twice: asking again must not answer "not paired".
	for range 2 {
		if a, _ := b.dial(t, LocalAsk{Op: "unpair", Npub: two}).next(); a.Error != "" || a.Removed != two || a.Devices == nil || !a.Devices.Unsaved {
			t.Fatalf("terminal remove: %+v", a)
		}
	}
	// The set breaks too: the file is still the old one.
	good, _ := os.ReadFile(d.Paired.Path)
	os.WriteFile(d.Paired.Path, []byte("{trunc"), 0o600)
	if r := d.Refresh(context.Background()); !r.Unsaved {
		t.Fatal("an unreadable set hid that the list isn't saved")
	}
	os.WriteFile(d.Paired.Path, good, 0o600)

	if r := d.Report(context.Background()); !r.Unsaved {
		t.Fatal("the devices screen says it is saved")
	}
	unlock()
	d.poll(context.Background()) // Run's next try
	if r := d.Report(context.Background()); r.Unsaved || len(r.Devices) != 0 {
		t.Fatalf("saved, and the devices screen doesn't show it: %+v", r)
	}
	if got := readDevicesFile(t, d.DevicesFile); len(got) != 0 {
		t.Fatalf("mesh-devices.json = %v", got)
	}
	if a, _ := b.dial(t, LocalAsk{Op: "unpair", Npub: two}).next(); a.Error != ErrDeviceNotPaired.Error() {
		t.Fatalf("a remove after it was saved: %+v", a)
	}
}

func TestAddThatCouldNotBeSavedSaysSo(t *testing.T) {
	_, owner, api, _, relays, now := pairingAPI(t)
	lock, unlock := lockedMeshFile(t, api)
	b := startLocalBox(t, api)
	phone := newTestKey(t)
	term := b.dial(t, LocalAsk{Op: "pair"})
	st := term.state("waiting")
	<-relays.listening
	relays.in <- helloEvent(t, phone, pairSecret(t, st), "Phone", "phone", npubOf(t, owner), now.Load())
	st = term.state("hello")
	lock()
	if a := term.yes(st); a.Error != "" || a.Pairing.State != "linked" || !a.Pairing.Unsaved {
		t.Fatalf("yes: %+v", a.Pairing)
	}
	if r := api.Devices.Report(context.Background()); !r.Unsaved || len(r.Devices) != 1 {
		t.Fatalf("report: %+v", r)
	}
	unlock()
	api.Devices.poll(context.Background())
	if r := api.Devices.Report(context.Background()); r.Unsaved || !slices.Equal(readDevicesFile(t, api.Devices.DevicesFile), []string{npubOf(t, phone)}) {
		t.Fatalf("after the retry: %+v", r)
	}
}
