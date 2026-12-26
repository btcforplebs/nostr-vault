package trustrank

import (
	"bufio"
	"encoding/json"
	"errors"
	"io"
	"os"
)

// ErrTooManyRows: more people over the floor than a device takes
// (maxHandoffRows).
var ErrTooManyRows = errors.New("trustrank: too many people for one device")

// StreamHandoff writes account's result file in dir to w, cut as Handoff
// cuts it, and says when it was built. It reads one row at a time: Handoff
// holds every row in memory (about 75 MB for a 78,855-row map), too much for
// a small Pi each time a browser asks. A missing file is os.ErrNotExist, a
// damaged one or another account's is ErrBadResult. w may have got part of
// the copy when an error comes back, so the caller keeps it until nil.
func StreamHandoff(w io.Writer, dir, account string, floor float64) (int64, error) {
	if !validAccount(account) {
		return 0, ErrBadResult
	}
	fh, err := os.Open(ResultPath(dir, account))
	if err != nil {
		return 0, err
	}
	defer fh.Close()
	dec := json.NewDecoder(bufio.NewReaderSize(fh, 64<<10))
	if t, err := dec.Token(); err != nil || t != json.Delim('{') {
		return 0, ErrBadResult
	}
	out := bufio.NewWriterSize(w, 32<<10)
	out.WriteByte('{')
	var built int64
	seen := map[string]bool{}
	for dec.More() {
		t, err := dec.Token()
		key, isKey := t.(string)
		if err != nil || !isKey || seen[key] {
			return 0, ErrBadResult
		}
		seen[key] = true
		if key == "people" {
			out.WriteString(`"people":`)
			if err := streamPeople(out, dec, floor); err != nil {
				return 0, err
			}
			out.WriteByte(',')
			continue
		}
		var raw json.RawMessage
		if dec.Decode(&raw) != nil {
			return 0, ErrBadResult
		}
		switch key {
		case "account":
			var a string
			if json.Unmarshal(raw, &a) != nil || a != account {
				return 0, ErrBadResult
			}
		case "version":
			var v int
			if json.Unmarshal(raw, &v) != nil || v != 2 {
				return 0, ErrBadResult
			}
		case "builtAt":
			if json.Unmarshal(raw, &built) != nil || built <= 0 {
				return 0, ErrBadResult
			}
		case "floor":
			// A copy this Haven got from another one may be cut higher up.
			var was float64
			if json.Unmarshal(raw, &was) != nil {
				return 0, ErrBadResult
			}
			floor = max(floor, was)
			continue // written last
		}
		name, _ := json.Marshal(key)
		out.Write(name)
		out.WriteByte(':')
		out.Write(raw)
		out.WriteByte(',')
	}
	if t, err := dec.Token(); err != nil || t != json.Delim('}') {
		return 0, ErrBadResult
	}
	for _, need := range []string{"account", "version", "builtAt", "people"} {
		if !seen[need] {
			return 0, ErrBadResult
		}
	}
	f, _ := json.Marshal(floor)
	out.WriteString(`"floor":`)
	out.Write(f)
	out.WriteByte('}')
	return built, out.Flush()
}

// streamPeople copies the people a device gets, one row at a time.
func streamPeople(out *bufio.Writer, dec *json.Decoder, floor float64) error {
	t, err := dec.Token()
	if err != nil {
		return ErrBadResult
	}
	if t == nil { // a ranking with nobody in it is written as null
		out.WriteString("[]")
		return nil
	}
	if t != json.Delim('[') {
		return ErrBadResult
	}
	out.WriteByte('[')
	for n := 0; dec.More(); {
		var r []any
		if dec.Decode(&r) != nil || len(r) != 3 {
			return ErrBadResult
		}
		_, shown, hop, ok := row([3]any(r))
		if !ok {
			return ErrBadResult
		}
		if hop != 1 && shown < floor {
			continue
		}
		if n++; n > maxHandoffRows {
			return ErrTooManyRows
		}
		if n > 1 {
			out.WriteByte(',')
		}
		b, _ := json.Marshal(r)
		out.Write(b)
	}
	if t, err := dec.Token(); err != nil || t != json.Delim(']') {
		return ErrBadResult
	}
	out.WriteByte(']')
	return nil
}
