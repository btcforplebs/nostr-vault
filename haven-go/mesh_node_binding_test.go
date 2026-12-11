//go:build !(js && wasm)

package main

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"
)

// FIPS Node bindings (mesh_node_binding.go). All keys are throwaway.

func bnpub(pk string) string { n, _ := nip19.EncodePublicKey(pk); return n }

// bindingEvent: mesh key k binds node, at the given time.
func bindingEvent(t *testing.T, k testKey, node string, at nostr.Timestamp) nostr.Event {
	t.Helper()
	return k.sign(t, nostr.Event{Kind: nodeBindingKind, CreatedAt: at, Tags: nostr.Tags{
		{"d", nodeBindingD}, {"node", bnpub(node)},
	}})
}

// setWithBindings: the app's set JSON, a binding (or none) per device.
func setWithBindings(t *testing.T, self testKey, devices []testKey, bindings map[string]nostr.Event) string {
	t.Helper()
	var list []map[string]any
	for _, d := range devices {
		e := map[string]any{"npub": bnpub(d.pk), "role": "phone"}
		if b, ok := bindings[d.pk]; ok {
			e["binding"] = b
		}
		list = append(list, e)
	}
	raw, _ := json.Marshal(map[string]any{"self": bnpub(self.pk), "devices": list})
	return string(raw)
}

func freshDeviceSet(t *testing.T) {
	t.Helper()
	prev := meshDevices
	meshDevices = &meshDeviceSet{devices: map[string]string{}, seen: map[string]int64{}, now: time.Now}
	t.Cleanup(func() { meshDevices = prev })
}

func TestNodeBindingSignVerify(t *testing.T) {
	mesh, node, other := newTestKey(t), newTestKey(t), newTestKey(t)
	now := nostr.Now()
	good := bindingEvent(t, mesh, node.pk, now)
	b, err := verifyNodeBinding(&good, mesh.pk, time.Now())
	if err != nil || b.node != node.pk || b.at != now {
		t.Fatalf("good binding: %v %+v", err, b)
	}
	raw, _ := json.Marshal(good)
	if got := NodeBindingNode(string(raw), bnpub(mesh.pk)); got != bnpub(node.pk) {
		t.Fatalf("NodeBindingNode = %q", got)
	}

	tampered := good
	tampered.Tags = nostr.Tags{{"d", nodeBindingD}, {"node", bnpub(other.pk)}}
	byOther := bindingEvent(t, other, node.pk, now) // someone else's key claims to speak for the node
	self := bindingEvent(t, mesh, mesh.pk, now)
	future := bindingEvent(t, mesh, node.pk, nostr.Timestamp(time.Now().Add(time.Hour).Unix()))
	wrongD := mesh.sign(t, nostr.Event{Kind: nodeBindingKind, CreatedAt: now, Tags: nostr.Tags{{"d", "other"}, {"node", bnpub(node.pk)}}})
	two := mesh.sign(t, nostr.Event{Kind: nodeBindingKind, CreatedAt: now, Tags: nostr.Tags{{"d", nodeBindingD}, {"node", bnpub(node.pk)}, {"node", bnpub(other.pk)}}})
	hexNode := mesh.sign(t, nostr.Event{Kind: nodeBindingKind, CreatedAt: now, Tags: nostr.Tags{{"d", nodeBindingD}, {"node", node.pk}}})
	wrongKind := mesh.sign(t, nostr.Event{Kind: 1, CreatedAt: now, Tags: nostr.Tags{{"d", nodeBindingD}, {"node", bnpub(node.pk)}}})
	for name, ev := range map[string]nostr.Event{
		"tampered": tampered, "signed by another key": byOther, "binds itself": self, "future": future,
		"wrong d": wrongD, "two nodes": two, "hex node": hexNode, "wrong kind": wrongKind,
	} {
		if _, err := verifyNodeBinding(&ev, mesh.pk, time.Now()); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
	if got := NodeBindingNode("{not json", bnpub(mesh.pk)); got != "" {
		t.Errorf("bad JSON gave %q", got)
	}
}

// The binding is signed by the mesh key, never the account key: a binding
// signed by the owner account for a device is refused, and a node that is
// the owner account counts for no device.
func TestNodeBindingNeverAccountKey(t *testing.T) {
	freshDeviceSet(t)
	self, dev, owner := newTestKey(t), newTestKey(t), newTestKey(t)
	prev := config.OwnerPubKey
	config.OwnerPubKey = owner.pk
	t.Cleanup(func() { config.OwnerPubKey = prev })

	byAccount := bindingEvent(t, owner, newTestKey(t).pk, nostr.Now())
	if err := meshDevices.set(setWithBindings(t, self, []testKey{dev}, map[string]nostr.Event{dev.pk: byAccount})); err != nil {
		t.Fatal(err)
	}
	if meshDevices.boundNode(dev.pk) != "" {
		t.Fatal("a binding signed by the account key was kept")
	}
	toAccount := bindingEvent(t, dev, owner.pk, nostr.Now())
	if err := meshDevices.set(setWithBindings(t, self, []testKey{dev}, map[string]nostr.Event{dev.pk: toAccount})); err != nil {
		t.Fatal(err)
	}
	if meshDevices.pairedOrBound(owner.pk) {
		t.Fatal("the owner account was admitted as a device's node")
	}
	raw, _ := json.Marshal(toAccount)
	if NodeBindingNode(string(raw), bnpub(dev.pk)) != "" {
		t.Fatal("NodeBindingNode passed a binding to the account key")
	}
}

// A mixed pair: phone A moved to FIPS Node (node key N), Mac B still runs
// the engine. B admits N as A, and A's mesh key is still A.
func TestNodeBindingMixedPairAdmitted(t *testing.T) {
	freshDeviceSet(t)
	mac, phone, phoneNode, stranger := newTestKey(t), newTestKey(t), newTestKey(t), newTestKey(t)
	b := bindingEvent(t, phone, phoneNode.pk, nostr.Now())
	if err := meshDevices.set(setWithBindings(t, mac, []testKey{phone}, map[string]nostr.Event{phone.pk: b})); err != nil {
		t.Fatal(err)
	}
	if got, ok := meshDevices.deviceForNode(bnpub(phoneNode.pk)); !ok || got != phone.pk {
		t.Fatalf("node not admitted as the phone: %q %v", got, ok)
	}
	if !meshDevices.pairedOrBound(phoneNode.pk) || !meshDevices.pairedOrBound(phone.pk) {
		t.Fatal("phone or its node not admitted")
	}
	if meshDevices.pairedOrBound(stranger.pk) {
		t.Fatal("stranger admitted")
	}
	// The node key is for network admission only: it is not a paired device,
	// so it cannot sign 24242 or 27235 for the phone.
	if meshDevices.paired(phoneNode.pk) {
		t.Fatal("node key counted as a paired mesh key")
	}
	// Unpairing the phone drops its node with it.
	if err := meshDevices.set(setWithBindings(t, mac, nil, nil)); err != nil {
		t.Fatal(err)
	}
	if meshDevices.pairedOrBound(phoneNode.pk) {
		t.Fatal("node of an unpaired device still admitted")
	}
}

// FIPS Node reset or reinstalled: a new npub, a newer binding. The new node
// counts and the old one stops at once; an older binding never undoes it.
func TestNodeBindingRebind(t *testing.T) {
	freshDeviceSet(t)
	mac, phone, oldNode, newNode := newTestKey(t), newTestKey(t), newTestKey(t), newTestKey(t)
	t0 := nostr.Now() - 100
	first := bindingEvent(t, phone, oldNode.pk, t0)
	second := bindingEvent(t, phone, newNode.pk, t0+50)
	push := func(ev *nostr.Event) {
		t.Helper()
		m := map[string]nostr.Event{}
		if ev != nil {
			m[phone.pk] = *ev
		}
		if err := meshDevices.set(setWithBindings(t, mac, []testKey{phone}, m)); err != nil {
			t.Fatal(err)
		}
	}
	push(&first)
	if meshDevices.boundNode(phone.pk) != oldNode.pk {
		t.Fatal("first binding not kept")
	}
	push(&second)
	if meshDevices.boundNode(phone.pk) != newNode.pk || meshDevices.pairedOrBound(oldNode.pk) {
		t.Fatal("re-binding did not replace the old node")
	}
	push(&first) // a stale copy from a slow relay
	if meshDevices.boundNode(phone.pk) != newNode.pk {
		t.Fatal("an older binding undid the newer")
	}
	push(nil) // a push without bindings keeps the one checked
	if meshDevices.boundNode(phone.pk) != newNode.pk {
		t.Fatal("a push without a binding dropped it")
	}
}

// A node key claimed by two devices, or that is a paired mesh key or this
// vault, counts for nobody. A bad binding never refuses the set.
func TestNodeBindingConflicts(t *testing.T) {
	freshDeviceSet(t)
	mac, a, b, shared := newTestKey(t), newTestKey(t), newTestKey(t), newTestKey(t)
	set := setWithBindings(t, mac, []testKey{a, b}, map[string]nostr.Event{
		a.pk: bindingEvent(t, a, shared.pk, nostr.Now()),
		b.pk: bindingEvent(t, b, shared.pk, nostr.Now()),
	})
	if err := meshDevices.set(set); err != nil {
		t.Fatal(err)
	}
	if meshDevices.pairedOrBound(shared.pk) {
		t.Fatal("a node claimed by two devices was admitted")
	}
	set = setWithBindings(t, mac, []testKey{a, b}, map[string]nostr.Event{
		a.pk: bindingEvent(t, a, b.pk, nostr.Now()+1),
		b.pk: bindingEvent(t, b, mac.pk, nostr.Now()+1),
	})
	if err := meshDevices.set(set); err != nil {
		t.Fatal(err)
	}
	if got, ok := meshDevices.deviceForNode(b.pk); ok {
		t.Fatalf("a paired mesh key was bound as a node of %s", got)
	}
	if _, ok := meshDevices.deviceForNode(mac.pk); ok {
		t.Fatal("this vault's own key was bound as a node")
	}
	bad := `{"self":"` + bnpub(mac.pk) + `","devices":[{"npub":"` + bnpub(a.pk) + `","role":"phone","binding":"{nope"}]}`
	if err := meshDevices.set(bad); err != nil || !meshDevices.paired(a.pk) {
		t.Fatalf("a bad binding refused the set: %v", err)
	}
}
