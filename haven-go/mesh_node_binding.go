package main

// FIPS Node binding (RESEARCH/NV_NEXT_VERSION_WITH_FIPS_NODE_2026_12_11.md §3,
// P2). A device that runs FIPS Node has two keys: its NV mesh key (pairing,
// 27235, 24242) and FIPS Node's key (the Noise identity on the wire, and the
// key its fd address comes from). The device signs one binding with its mesh
// key, "this FIPS Node npub speaks for me", so its paired devices can admit
// the node's key as that device. The mesh key signs it, never the account
// key, and no secret crosses between apps.
//
// The binding is a NIP-78 event (kind 30078, addressable, so a newer one
// replaces the older on relays), published by the device to its finder
// relays:
//
//	{"kind": 30078, "pubkey": "<mesh key hex>", "content": "",
//	 "tags": [["d", "nostrvault/fips-node-binding"], ["node", "<FIPS Node npub>"]]}
//
// The apps hand each paired device's newest binding to the engine in the
// paired set (SetMeshDevicesC, "binding"). The engine checks it here and
// keeps the node key per device; the newest created_at wins, so a reset or
// reinstalled FIPS Node (new npub) re-binds and the old node key stops
// counting at once.

import (
	"encoding/json"
	"errors"
	"strings"
	"time"

	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip19"
)

const (
	nodeBindingKind = 30078
	nodeBindingD    = "nostrvault/fips-node-binding"
)

// nodeBinding is one device's checked binding.
type nodeBinding struct {
	node string // FIPS Node key, hex
	at   nostr.Timestamp
}

// verifyNodeBinding checks ev is a binding signed by the mesh key meshHex and
// returns the node key it binds (hex). now bounds created_at (a binding from
// the future would pin itself over every later re-binding).
func verifyNodeBinding(ev *nostr.Event, meshHex string, now time.Time) (nodeBinding, error) {
	if ev == nil || ev.Kind != nodeBindingKind {
		return nodeBinding{}, errors.New("binding: not a kind 30078")
	}
	if meshHex == "" || !strings.EqualFold(ev.PubKey, meshHex) {
		return nodeBinding{}, errors.New("binding: not signed by this device's mesh key")
	}
	if !ev.CheckID() {
		return nodeBinding{}, errors.New("binding: bad id")
	}
	if ok, err := ev.CheckSignature(); err != nil || !ok {
		return nodeBinding{}, errors.New("binding: bad signature")
	}
	if d := tagValues(ev.Tags, "d"); len(d) != 1 || d[0] != nodeBindingD {
		return nodeBinding{}, errors.New("binding: wrong d tag")
	}
	nodes := tagValues(ev.Tags, "node")
	if len(nodes) != 1 || !strings.HasPrefix(nodes[0], "npub1") {
		return nodeBinding{}, errors.New("binding: needs exactly one node npub")
	}
	node := meshKeyHex(nodes[0])
	if node == "" {
		return nodeBinding{}, errors.New("binding: node is not an npub")
	}
	if node == strings.ToLower(meshHex) {
		return nodeBinding{}, errors.New("binding: a key cannot bind itself")
	}
	if ev.CreatedAt.Time().After(now.Add(maxFutureSkew)) {
		return nodeBinding{}, errors.New("binding: from the future")
	}
	return nodeBinding{node: node, at: ev.CreatedAt}, nil
}

// parseNodeBinding reads a binding as the set carries it: the event as a JSON
// object, or the same JSON in a string.
func parseNodeBinding(raw json.RawMessage) (*nostr.Event, error) {
	if len(raw) == 0 || string(raw) == "null" {
		return nil, nil
	}
	var s string
	if json.Unmarshal(raw, &s) == nil {
		if s == "" {
			return nil, nil
		}
		raw = json.RawMessage(s)
	}
	var ev nostr.Event
	if err := json.Unmarshal(raw, &ev); err != nil {
		return nil, errors.New("binding: not an event")
	}
	return &ev, nil
}

// NodeBindingNode is the apps' check (NodeBindingNodeC): the FIPS Node npub a
// binding binds to meshNpub, or "" when it is not a good binding. The apps
// keep only bindings that pass, and give the node npubs to the mesh engine
// as own_devices; the engine checks them again when the set is handed over.
func NodeBindingNode(eventJSON, meshNpub string) string {
	mesh := meshKeyHex(meshNpub)
	ev, err := parseNodeBinding(json.RawMessage(eventJSON))
	if err != nil || ev == nil || mesh == "" {
		return ""
	}
	b, err := verifyNodeBinding(ev, mesh, time.Now())
	if err != nil || b.node == strings.ToLower(config.OwnerPubKey) {
		return ""
	}
	npub, _ := nip19.EncodePublicKey(b.node)
	return npub
}

// pickBindings merges the bindings the app handed over (offered, per mesh
// hex) with the ones kept (per mesh hex), for the devices in next: the newest
// binding of each device wins. A node key claimed by two devices, or equal to
// a paired mesh key, this vault or the owner account, counts for neither.
func pickBindings(kept, offered map[string]nodeBinding, next map[string]string, self, owner string) map[string]nodeBinding {
	out := map[string]nodeBinding{}
	for mesh := range next {
		b, ok := kept[mesh]
		if o, has := offered[mesh]; has && (!ok || o.at > b.at) {
			b, ok = o, true
		}
		if ok {
			out[mesh] = b
		}
	}
	claims := map[string]int{}
	for _, b := range out {
		claims[b.node]++
	}
	for mesh, b := range out {
		_, isDevice := next[b.node]
		if claims[b.node] > 1 || isDevice || b.node == self || (owner != "" && b.node == owner) {
			delete(out, mesh)
		}
	}
	return out
}

// deviceForNode is the lookup for the fd gate (P3): the paired device (mesh
// hex) a FIPS Node key (hex) is bound to. ok false for any key that is not a
// paired device's current node.
func (m *meshDeviceSet) deviceForNode(node string) (mesh string, ok bool) {
	node = meshKeyHex(node)
	if node == "" {
		return "", false
	}
	m.mu.RLock()
	defer m.mu.RUnlock()
	if m.self == "" {
		return "", false
	}
	for d, b := range m.bindings {
		if b.node == node {
			return d, true
		}
	}
	return "", false
}

// pairedOrBound: pk (hex) is a paired device's mesh key or its current FIPS
// Node key. For network admission only; 27235 and 24242 stay mesh-key signed.
func (m *meshDeviceSet) pairedOrBound(pk string) bool {
	if m.paired(pk) {
		return true
	}
	_, ok := m.deviceForNode(pk)
	return ok
}

// boundNode: the FIPS Node key (hex) bound to a paired device, "" if none.
func (m *meshDeviceSet) boundNode(mesh string) string {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.bindings[mesh].node
}
