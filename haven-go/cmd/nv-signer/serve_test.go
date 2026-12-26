package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestServeLines(t *testing.T) {
	b := newBench(t)
	in := `{"id":1,"op":"status"}` + "\n" + `{"id":"a","op":"nothing"}` + "\nnot json\n" +
		`{"id":2,"op":"` + strings.Repeat("x", maxLine) + `"}` + "\n" + `{"id":3,"op":"status"}` + "\n" + `{"id":4,"op":"sta`
	var out bytes.Buffer
	ended := make(chan bool, 1)
	if err := serve(strings.NewReader(in), &out, b.s, func() { ended <- true }); err != nil {
		t.Fatal(err)
	}
	<-ended
	want := fmt.Sprintf(`{"id":1,"pubkey":"%s","ok":true}
{"id":"a","error":{"code":"not_open|wrong"
{"id":null,"error":{"code":"bad_request"
{"id":null,"error":{"code":"too_long"
{"id":3,`, b.pubkey)
	want = strings.Replace(want, "not_open|wrong", "wrong_account", 1)
	got := strings.Split(strings.TrimSpace(out.String()), "\n")
	for i, w := range strings.Split(want, "\n") {
		if i >= len(got) || !strings.HasPrefix(got[i], w) {
			t.Fatalf("line %d of %d doesn't start with %s", i+1, len(got), w)
		}
	}
	if len(got) != 5 {
		t.Errorf("%d answers, want 5: a request cut off by the end isn't answered", len(got))
	}
	if b.s.account != nil {
		t.Error("the key is still held after the end")
	}
}

// The built program, over real pipes.
func TestProgram(t *testing.T) {
	bin := filepath.Join(t.TempDir(), "nv-signer")
	if out, err := exec.Command("go", "build", "-o", bin, ".").CombinedOutput(); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	state := filepath.Join(t.TempDir(), "keys")
	for _, args := range [][]string{{}, {"--state", state, "extra"}, {"--password", "x"}} {
		if err := exec.Command(bin, args...).Run(); err == nil {
			t.Errorf("ran with %v", args)
		}
	}
	cmd := exec.Command(bin, "--state", state)
	stdin, _ := cmd.StdinPipe()
	stdout, _ := cmd.StdoutPipe()
	var logged bytes.Buffer
	cmd.Stderr = &logged
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	lines := bufio.NewReader(stdout)
	call := func(req map[string]any) (r response) {
		t.Helper()
		line, _ := json.Marshal(req)
		if _, err := stdin.Write(append(line, '\n')); err != nil {
			t.Fatal(err)
		}
		back, err := lines.ReadBytes('\n')
		if err != nil || json.Unmarshal(back, &r) != nil {
			t.Fatalf("no answer: %v", err)
		}
		return r
	}
	made := call(map[string]any{"id": 1, "op": "make", "password": testPassword})
	if made.Error != nil || made.Nsec == "" {
		t.Fatal(made.Error)
	}
	if r := call(map[string]any{"op": "open", "ncryptsec": made.Ncryptsec, "password": testPassword}); r.Pubkey != made.Pubkey {
		t.Fatal(r.Error)
	}
	note := map[string]any{"kind": 1, "created_at": 1, "content": "<b>&\u2028\u0001\"\\", "tags": [][]string{}}
	if r := call(map[string]any{"op": "sign", "pubkey": made.Pubkey, "event": note}); r.Event == nil || r.Event.Content != note["content"] {
		t.Fatal("not signed as sent")
	}
	call(map[string]any{"op": "sign", "pubkey": made.Pubkey, "event": map[string]any{"kind": 3, "created_at": 1, "content": "", "tags": people(0, 12)}})
	for path, mode := range map[string]os.FileMode{state: 0o700, copiesPath(state, made.Pubkey): 0o600} {
		if info, err := os.Stat(path); err != nil || info.Mode().Perm() != mode {
			t.Errorf("%s isn't %o (%v)", filepath.Base(path), mode, err)
		}
	}
	stdin.Close()
	done := make(chan error, 1)
	go func() { io.Copy(io.Discard, lines); done <- cmd.Wait() }()
	select {
	case err := <-done:
		if err != nil {
			t.Error(err)
		}
	case <-time.After(5 * time.Second):
		cmd.Process.Kill()
		t.Error("still running after its stdin closed")
	}
	if logged.Len() > 0 {
		t.Errorf("wrote %d bytes to stderr", logged.Len())
	}
}
