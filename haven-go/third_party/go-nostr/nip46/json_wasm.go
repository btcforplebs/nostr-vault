//go:build js && wasm

package nip46

import (
	"bytes"
	stdjson "encoding/json"
)

// HAVEN PATCH: encoding/json in place of json-iterator (json_native.go).
// HTML escaping is off, as in jsoniter.ConfigFastest, so strings marshal to
// the same bytes.
type stdJSON struct{}

var json stdJSON

func (stdJSON) Marshal(v any) ([]byte, error) {
	var b bytes.Buffer
	enc := stdjson.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return nil, err
	}
	return bytes.TrimSuffix(b.Bytes(), []byte("\n")), nil // Encode adds one newline
}

func (stdJSON) Unmarshal(data []byte, v any) error { return stdjson.Unmarshal(data, v) }
