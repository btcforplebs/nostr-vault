package main

import (
	"strings"
	"testing"

	"github.com/barrydeen/haven/internal/box"
)

// The terminal's words when the vault can't save its device list: never
// "Removed", never "lets in", never a plain "Linked".

func TestUnpairSaysWhenItWasNotSaved(t *testing.T) {
	var out strings.Builder
	a := box.LocalAnswer{Removed: "npub1phone", Devices: &box.DevicesReport{Paired: true}}
	if err := sayUnpaired(&out, a); err != nil || !strings.HasPrefix(out.String(), "Removed npub1phone.") {
		t.Fatalf("saved: %v %q", err, out.String())
	}
	out.Reset()
	a.Devices.Unsaved = true
	err := sayUnpaired(&out, a)
	if err == nil || out.Len() != 0 || !strings.Contains(err.Error(), "npub1phone") || !strings.Contains(err.Error(), "can still reach your vault") {
		t.Fatalf("not saved: %v %q", err, out.String())
	}
}

func TestDevicesSaysWhenTheListIsNotSaved(t *testing.T) {
	r := box.DevicesReport{Paired: true, Devices: []box.MeshEntry{{Npub: "npub1phone", Name: "Phone"}}}
	var out strings.Builder
	writeDevices(&out, r)
	if strings.Contains(out.String(), unsavedLine) || !strings.Contains(out.String(), "lets in") {
		t.Fatalf("saved:\n%s", out.String())
	}
	out.Reset()
	r.Unsaved = true
	writeDevices(&out, r)
	if !strings.Contains(out.String(), unsavedLine) || strings.Contains(out.String(), "lets in") {
		t.Fatalf("not saved:\n%s", out.String())
	}
}

func TestPairScreenSaysWhenTheDeviceWasNotSaved(t *testing.T) {
	tt := startTerm(t, 80)
	st := hello("Phone").Pairing
	st.State, st.Unsaved = "linked", true
	tt.tell(box.LocalAnswer{Pairing: st})
	if err := tt.end(); err != nil {
		t.Fatal(err)
	}
	if s := tt.screen.String(); !strings.Contains(s, "can't reach your vault yet") {
		t.Fatalf("screen:\n%s", s)
	}
}
