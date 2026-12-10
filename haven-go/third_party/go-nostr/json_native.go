//go:build !(js && wasm)

// HAVEN PATCH: json-iterator stays in the native builds only. In haven.wasm
// it was ~600 KB of code (plus reflect2), so json_wasm.go uses encoding/json,
// which the binary links anyway.

package nostr

import jsoniter "github.com/json-iterator/go"

var json = jsoniter.ConfigFastest
