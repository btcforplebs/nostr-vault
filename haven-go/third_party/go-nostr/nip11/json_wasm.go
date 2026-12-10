//go:build js && wasm

package nip11

import (
	"encoding/json"
	"io"
)

// HAVEN PATCH: encoding/json in place of json-iterator (json_native.go).
func decodeJSON(r io.Reader, v any) error { return json.NewDecoder(r).Decode(v) }
