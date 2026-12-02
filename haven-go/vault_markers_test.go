package main

import (
	"bytes"
	"log"
	"strings"
	"testing"
)

// The apps re-read the Vault list on these exact strings (RelayLogParser.swift
// and its Android twin); a rename here silently brings back the lag.
func TestVaultMarkerStrings(t *testing.T) {
	if ownerStoredMarker != "📤 owner note stored" {
		t.Fatalf("ownerStoredMarker = %q", ownerStoredMarker)
	}
	if syncRoundDoneMarker != "🔄 sync round done" {
		t.Fatalf("syncRoundDoneMarker = %q", syncRoundDoneMarker)
	}
}

func TestLogOwnerStoredIsInfo(t *testing.T) {
	var buf bytes.Buffer
	prev := log.Writer()
	log.SetOutput(&buf)
	defer log.SetOutput(prev)

	logOwnerStored(1, "abc", "negentropy")
	got := buf.String()
	if !strings.Contains(got, "📤 owner note stored kind=1 id=abc via=negentropy") {
		t.Fatalf("line = %q", got)
	}
}

// The round-done line comes after the batch's summary marker, so a reader
// that re-reads on it has seen everything the round wrote and announced.
func TestFinishRoundLogsDoneAfterFlush(t *testing.T) {
	var buf bytes.Buffer
	prev := log.Writer()
	log.SetOutput(&buf)
	defer log.SetOutput(prev)

	n := &batchNotifier{suppressed: 3}
	finishRound(n, true)
	out := buf.String()
	sum := strings.Index(out, "type=summary")
	done := strings.Index(out, syncRoundDoneMarker)
	if sum < 0 || done < 0 || done < sum {
		t.Fatalf("want summary then done, got %q", out)
	}
	if n.suppressed != 0 {
		t.Fatalf("flush did not reset the batch")
	}
}
