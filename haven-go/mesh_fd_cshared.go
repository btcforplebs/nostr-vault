//go:build cshared

package main

import "C"

//export SetMeshFdListenC
func SetMeshFdListenC(addr *C.char, port C.int) C.int {
	// FIPS Node's status gave this device's fd address: listen there for
	// paired devices only (mesh_fd_listener.go). An empty address closes it.
	// Returns 0, or -1 when addr/port is not an fd address and port.
	if err := setMeshFdListen(C.GoString(addr), int(port)); err != nil {
		return -1
	}
	return 0
}
