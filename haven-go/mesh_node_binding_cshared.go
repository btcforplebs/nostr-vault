//go:build cshared

package main

import "C"

// NodeBindingNodeC checks a FIPS Node binding (mesh_node_binding.go) for the
// paired device meshNpub: the node npub it binds, or "" when it is not a good
// binding. The caller frees the string.
//
//export NodeBindingNodeC
func NodeBindingNodeC(eventJSON *C.char, meshNpub *C.char) *C.char {
	return C.CString(NodeBindingNode(C.GoString(eventJSON), C.GoString(meshNpub)))
}
