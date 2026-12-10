//go:build !(js && wasm)

// HAVEN PATCH: json-iterator stays in the native builds only. In haven.wasm
// it was ~600 KB of code (plus reflect2), so json_wasm.go uses encoding/json,
// which the binary links anyway.

package nip11

import (
	"io"

	jsoniter "github.com/json-iterator/go"
)

func decodeJSON(r io.Reader, v any) error { return jsoniter.NewDecoder(r).Decode(v) }
