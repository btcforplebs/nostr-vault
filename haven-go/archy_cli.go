//go:build !cshared && !(js && wasm)

package main

import (
	"context"
	"errors"
	"strings"
	"sync"
)

// serveArchy is the command-line engine's port in Archy mode. It follows
// havend's paired set (HAVEN_MESH_DEVICES_FILE) and will not start without
// one.
func serveArchy(ctx context.Context) error {
	path := strings.TrimSpace(hostGetenv("HAVEN_MESH_DEVICES_FILE"))
	if path == "" {
		return errors.New("Archy mode needs HAVEN_MESH_DEVICES_FILE")
	}
	s := newArchyServer(archyFollowDevices(path))
	s.closeOnUnpair()
	s.refresh()
	return listenArchy(ctx, s, config.RelayPort)
}

// archyFollowDevices reads path into the paired set when it changed. Requests
// and the ticker both call it. With no vault ID in it, no copy token counts
// (mesh_devices_self_required.go).
func archyFollowDevices(path string) func() {
	meshSelfRequired.Store(true)
	f := &meshDevicesFile{path: path}
	var mu sync.Mutex
	return func() {
		mu.Lock()
		defer mu.Unlock()
		f.load()
	}
}
