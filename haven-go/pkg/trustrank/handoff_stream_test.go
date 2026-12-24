package trustrank

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"reflect"
	"strings"
	"testing"
)

// The streamed copy is the one a phone gets: the same rows and fields as
// Handoff, and one CheckHandoff takes.
func TestStreamHandoffIsHandoff(t *testing.T) {
	dir := t.TempDir()
	f := ResultFile{Account: pk(0), BuiltAt: 1234, Version: 2, Params: DefaultParams(), MaxHop: 5, ViewBar: 55,
		People: [][3]any{{pk(1), 0.0, 1}, {pk(2), 44.9, 2}, {pk(3), 45.0, 3}, {pk(4), 88.7, 2}, {pk(5), 1.0, 4}},
		Globe:  [][4]any{{pk(4), 88.7, 2, pk(1)}, {pk(3), 12.0, 3, pk(4)}},
		Haze:   map[string][][2]any{"3": {{pk(6), 9.5}}}}
	for name, floor := range map[string]float64{"a box's own file": 0, "a copy already cut": HandoffFloor, "cut higher up": 60} {
		f.Floor = floor
		if err := WriteHandoff(dir, f); err != nil {
			t.Fatal(err)
		}
		var b bytes.Buffer
		built, err := StreamHandoff(&b, dir, pk(0), HandoffFloor)
		if err != nil || built != 1234 {
			t.Fatalf("%s: %d %v", name, built, err)
		}
		got, err := CheckHandoff(b.Bytes(), pk(0))
		if err != nil {
			t.Fatalf("%s: a device refuses it: %v\n%s", name, err, b.String())
		}
		whole, err := ReadResult(dir, pk(0))
		if err != nil {
			t.Fatal(err)
		}
		if want := whole.Handoff(max(floor, HandoffFloor)); !reflect.DeepEqual(got.Globe, want.Globe) || !reflect.DeepEqual(got.Haze, want.Haze) ||
			got.Floor != want.Floor || got.ViewBar != 55 || got.Params != want.Params {
			t.Errorf("%s:\n got %+v\nwant %+v", name, got, want)
		}
		if floor <= HandoffFloor && len(got.People) != 3 {
			t.Errorf("%s: people %v", name, got.People)
		}
	}
	// A ranking with nobody in it: people is null in the file.
	f.People, f.Globe, f.Haze = nil, nil, nil
	if err := WriteHandoff(dir, f); err != nil {
		t.Fatal(err)
	}
	var b bytes.Buffer
	if _, err := StreamHandoff(&b, dir, pk(0), HandoffFloor); err != nil || !strings.Contains(b.String(), `"people":[]`) {
		t.Fatalf("nobody: %v %s", err, b.String())
	}
}

func TestStreamHandoffRefuses(t *testing.T) {
	dir := t.TempDir()
	head := `"account":"` + pk(0) + `","builtAt":5,"version":2`
	row := `["` + pk(1) + `",50,2]`
	for name, body := range map[string]string{
		"another account": `{"account":"` + pk(1) + `","builtAt":5,"version":2,"people":[]}`,
		"no account":      `{"builtAt":5,"version":2,"people":[]}`,
		"no people":       `{` + head + `}`,
		"another version": `{"account":"` + pk(0) + `","builtAt":5,"version":3,"people":[]}`,
		"no date":         `{"account":"` + pk(0) + `","builtAt":0,"version":2,"people":[]}`,
		"cut in the rows": `{` + head + `,"people":[` + row + `,["`,
		"cut at the end":  `{` + head + `,"people":[` + row + `]`,
		"a short row":     `{` + head + `,"people":[["` + pk(1) + `",50]]}`,
		"a bad key":       `{` + head + `,"people":[["me",50,2]]}`,
		"people twice":    `{` + head + `,"people":[],"people":[]}`,
		"people a string": `{` + head + `,"people":"x"}`,
		"not JSON":        `nope`, "a list": `[]`, "empty": ``,
	} {
		if err := os.WriteFile(ResultPath(dir, pk(0)), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := StreamHandoff(&bytes.Buffer{}, dir, pk(0), HandoffFloor); !errors.Is(err, ErrBadResult) {
			t.Errorf("%s: %v", name, err)
		}
	}
	if _, err := StreamHandoff(&bytes.Buffer{}, dir, pk(7), HandoffFloor); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("missing: %v", err)
	}
	if _, err := StreamHandoff(&bytes.Buffer{}, dir, "../x", HandoffFloor); !errors.Is(err, ErrBadResult) {
		t.Errorf("bad account: %v", err)
	}
	// More people than a device takes.
	var b strings.Builder
	b.WriteString(`{` + head + `,"people":[` + row)
	for range maxHandoffRows {
		b.WriteString("," + row)
	}
	b.WriteString(`]}`)
	if err := os.WriteFile(ResultPath(dir, pk(0)), []byte(b.String()), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := StreamHandoff(&bytes.Buffer{}, dir, pk(0), HandoffFloor); !errors.Is(err, ErrTooManyRows) {
		t.Errorf("too many: %v", err)
	}
}

// Memory stays small whatever the map's size: a small Pi serves this.
func BenchmarkStreamHandoff(b *testing.B) {
	dir := b.TempDir()
	f := ResultFile{Account: pk(0), BuiltAt: 5, Version: 2, MaxHop: 5}
	for i := range 80_000 {
		f.People = append(f.People, [3]any{pk(i%200 + 1), float64(i%100) + 0.5, 2})
	}
	raw, _ := json.Marshal(f)
	if err := os.WriteFile(ResultPath(dir, pk(0)), raw, 0o600); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	for b.Loop() {
		if _, err := StreamHandoff(&bytes.Buffer{}, dir, pk(0), HandoffFloor); err != nil {
			b.Fatal(err)
		}
	}
}
