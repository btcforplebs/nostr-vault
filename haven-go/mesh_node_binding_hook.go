package main

// Fills the fd gate's hook (mesh_fd_listener.go, P3) from the binding store
// (mesh_node_binding.go, P2): each paired device's current FIPS Node key, as
// node key hex -> mesh key hex. The set's own rules already left out a node
// claimed twice, a paired mesh key, this vault and the owner account, and a
// device's binding goes when the device is unpaired.

func init() {
	// Read meshDevices at call time, not at init: tests swap the set.
	meshBoundNodes = func() map[string]string { return meshDevices.boundNodes() }
}

// boundNodes: a snapshot of the current bindings, node hex -> mesh hex.
func (m *meshDeviceSet) boundNodes() map[string]string {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := make(map[string]string, len(m.bindings))
	for mesh, b := range m.bindings {
		out[b.node] = mesh
	}
	return out
}

// sameNodes: a and b bind the same node keys to the same devices.
func sameNodes(a, b map[string]nodeBinding) bool {
	if len(a) != len(b) {
		return false
	}
	for mesh, x := range a {
		if y, ok := b[mesh]; !ok || y.node != x.node {
			return false
		}
	}
	return true
}
