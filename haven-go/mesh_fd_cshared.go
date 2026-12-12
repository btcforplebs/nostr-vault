//go:build cshared

package main

import "C"

//export SetMeshFdListenC
func SetMeshFdListenC(addr *C.char, port C.int) C.int {
	// FIPS Node's status gave this device's fd address: listen there for
	// paired devices, and for strangers at the mesh door while the door is
	// open (SetMeshFdStrangersC, mesh_fd_listener.go). An empty address closes it.
	// Returns 0, or -1 when addr/port is not an fd address and port.
	if err := setMeshFdListen(C.GoString(addr), int(port)); err != nil {
		return -1
	}
	return 0
}

//export SetMeshFdStrangersC
func SetMeshFdStrangersC(maxBytes C.longlong) {
	// The phone shares (kiosk or share while open): strangers on the fd
	// port get the capped mesh door, at most maxBytes this session
	// (mesh_fd_strangers.go). 0 or less shuts the door and cuts them.
	setMeshFdStrangers(int64(maxBytes))
}

//export MeshFdStrangersMovedC
func MeshFdStrangersMovedC() C.longlong {
	// Bytes strangers moved on the fd port this sharing session.
	return C.longlong(meshFdStrangersMoved())
}
