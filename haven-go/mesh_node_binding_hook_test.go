//go:build !(js && wasm)

package main

import (
	"errors"
	"io"
	"net"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// The fd gate's hook filled from the binding store (mesh_node_binding_hook.go).

// A phone on FIPS Node reaches the vault's fd port from its node's address:
// admitted as the phone through the real hook. After a re-bind the old node
// is a stranger, and after unpairing the new one is too.
func TestMeshFdAdmitsBoundNodeFromBindingStore(t *testing.T) {
	freshDeviceSet(t)
	vault, phone, oldNode, newNode := newTestKey(t), newTestKey(t), newTestKey(t), newTestKey(t)
	t0 := nostr.Now() - 100
	push := func(devices []testKey, b map[string]nostr.Event) {
		t.Helper()
		if err := meshDevices.set(setWithBindings(t, vault, devices, b)); err != nil {
			t.Fatal(err)
		}
	}
	push([]testKey{phone}, map[string]nostr.Event{phone.pk: bindingEvent(t, phone, oldNode.pk, t0)})
	if got := meshFdAdmit(fdOf(t, oldNode.pk)); got != phone.pk {
		t.Fatalf("bound node admitted as %q, want the phone", got)
	}
	push([]testKey{phone}, map[string]nostr.Event{phone.pk: bindingEvent(t, phone, newNode.pk, t0+50)})
	if got := meshFdAdmit(fdOf(t, oldNode.pk)); got != "" {
		t.Fatalf("re-bound phone's old node still admitted as %q", got)
	}
	if got := meshFdAdmit(fdOf(t, newNode.pk)); got != phone.pk {
		t.Fatalf("new node admitted as %q, want the phone", got)
	}
	push(nil, nil)
	if got := meshFdAdmit(fdOf(t, newNode.pk)); got != "" {
		t.Fatalf("unpaired phone's node still admitted as %q", got)
	}
}

// A re-bind cuts the old node's open fd connection at once (the set sweeps
// when a binding changes), and leaves the paired tablet's alone.
func TestMeshFdRebindCutsOldNodeConnection(t *testing.T) {
	freshDeviceSet(t)
	vault, phone, tablet, oldNode, newNode := newTestKey(t), newTestKey(t), newTestKey(t), newTestKey(t), newTestKey(t)
	t0 := nostr.Now() - 100
	devices := []testKey{phone, tablet}
	if err := meshDevices.set(setWithBindings(t, vault, devices, map[string]nostr.Event{phone.pk: bindingEvent(t, phone, oldNode.pk, t0)})); err != nil {
		t.Fatal(err)
	}
	pl := newPipeListener()
	gate := meshFdListener{pl}
	accept := func(k testKey) net.Conn {
		t.Helper()
		var client net.Conn
		done := make(chan struct{})
		go func() { client = pl.dial(fdOf(t, k.pk)); close(done) }()
		if _, err := gate.Accept(); err != nil {
			t.Fatal(err)
		}
		<-done
		_ = client.SetReadDeadline(time.Now().Add(2 * time.Second))
		return client
	}
	closed := func(c net.Conn) bool {
		_, err := c.Read(make([]byte, 1))
		return errors.Is(err, io.EOF) || errors.Is(err, io.ErrClosedPipe)
	}
	nodeC, tabletC := accept(oldNode), accept(tablet)
	t.Cleanup(func() { nodeC.Close(); tabletC.Close() })

	if err := meshDevices.set(setWithBindings(t, vault, devices, map[string]nostr.Event{phone.pk: bindingEvent(t, phone, newNode.pk, t0+50)})); err != nil {
		t.Fatal(err)
	}
	if !closed(nodeC) {
		t.Fatal("the old node's open connection was not cut on re-bind")
	}
	_ = tabletC.SetReadDeadline(time.Now().Add(50 * time.Millisecond))
	if closed(tabletC) {
		t.Fatal("the tablet's connection was cut")
	}
}

func TestSameNodes(t *testing.T) {
	a := map[string]nodeBinding{"m": {node: "n1", at: 1}}
	if !sameNodes(a, map[string]nodeBinding{"m": {node: "n1", at: 2}}) {
		t.Fatal("a newer binding to the same node counts as a change")
	}
	if sameNodes(a, map[string]nodeBinding{"m": {node: "n2"}}) || sameNodes(a, nil) || sameNodes(nil, a) {
		t.Fatal("a changed or dropped node was not seen")
	}
}
