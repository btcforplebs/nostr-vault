//go:build !(js && wasm)

package main

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/btcsuite/btcd/btcutil"
	"github.com/btcsuite/btcd/chaincfg"
	"github.com/btcsuite/btcd/wire"
	"github.com/nbd-wtf/go-nostr"
)

// fakeMempool stands in for mempool.space: a fixed UTXO reply and a push
// endpoint whose reply the test picks (nil: the real txid of what was sent).
type fakeMempool struct {
	utxoJSON string
	pushBody func(rawHex string) string
	pushes   atomic.Int32
	fetches  atomic.Int32
}

func (f *fakeMempool) serve(t *testing.T) {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasSuffix(r.URL.Path, "/utxo"):
			f.fetches.Add(1)
			io.WriteString(w, f.utxoJSON)
		case strings.HasPrefix(r.URL.Path, "/api/tx"):
			f.pushes.Add(1)
			b, _ := io.ReadAll(r.Body)
			if f.pushBody != nil {
				io.WriteString(w, f.pushBody(string(b)))
				return
			}
			io.WriteString(w, txidOfHex(t, string(b)))
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	oldB, oldF := mempoolBase, mempoolFallback
	t.Cleanup(func() { mempoolBase, mempoolFallback = oldB, oldF })
	mempoolBase, mempoolFallback = srv.URL, srv.URL
}

func txidOfHex(t *testing.T, rawHex string) string {
	raw, err := hex.DecodeString(rawHex)
	if err != nil {
		return "bad"
	}
	var tx wire.MsgTx
	if err := tx.Deserialize(bytes.NewReader(raw)); err != nil {
		return "bad"
	}
	return tx.TxHash().String()
}

func utxoJSON(values ...int64) string {
	var parts []string
	for i, v := range values {
		parts = append(parts, fmt.Sprintf(`{"txid":"%064x","vout":%d,"value":%d,"status":{"confirmed":true}}`, i+1, i, v))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// A mainnet taproot address made from a throwaway key.
func mainnetDest(t *testing.T) string {
	pk, _ := nostr.GetPublicKey(nostr.GeneratePrivateKey())
	addr, err := deriveP2TRAddress(pk)
	if err != nil {
		t.Fatal(err)
	}
	return addr
}

func TestSweepRefusesTestnetDestination(t *testing.T) {
	f := &fakeMempool{utxoJSON: utxoJSON(50_000)}
	f.serve(t)
	prog := make([]byte, 32)
	prog[0] = 1
	tb, err := btcutil.NewAddressTaproot(prog, &chaincfg.TestNet3Params)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := buildAndBroadcastSweep(nostr.GeneratePrivateKey(), tb.EncodeAddress(), 2); err == nil {
		t.Fatal("swept to a testnet address")
	}
	if f.pushes.Load() != 0 {
		t.Fatal("broadcast a sweep to a testnet address")
	}
}

func TestSweepBroadcastNeedsOurTxid(t *testing.T) {
	cases := map[string]func(string) string{
		"not hex":      func(string) string { return "<html>ok</html>" },
		"another txid": func(string) string { return strings.Repeat("ab", 32) },
		"short hex":    func(string) string { return "abcd" },
	}
	for name, body := range cases {
		t.Run(name, func(t *testing.T) {
			f := &fakeMempool{utxoJSON: utxoJSON(50_000), pushBody: body}
			f.serve(t)
			if res, err := buildAndBroadcastSweep(nostr.GeneratePrivateKey(), mainnetDest(t), 2); err == nil {
				t.Fatalf("reported sent with txid %q", res.Txid)
			}
		})
	}
	f := &fakeMempool{utxoJSON: utxoJSON(50_000)}
	f.serve(t)
	res, err := buildAndBroadcastSweep(nostr.GeneratePrivateKey(), mainnetDest(t), 2)
	if err != nil || !isTxid(res.Txid) {
		t.Fatalf("honest broadcast: %+v, %v", res, err)
	}
}

func TestSweepRefusesBadUTXOLists(t *testing.T) {
	cases := map[string]string{
		"negative value": utxoJSON(-5, 50_000),
		"overflowing":    utxoJSON(math.MaxInt64/2+1, math.MaxInt64/2+1),
		"oversized body": "[" + strings.Repeat(" ", 2<<20) + utxoJSON(50_000)[1:],
	}
	for name, body := range cases {
		t.Run(name, func(t *testing.T) {
			f := &fakeMempool{utxoJSON: body}
			f.serve(t)
			if _, err := buildAndBroadcastSweep(nostr.GeneratePrivateKey(), mainnetDest(t), 2); err == nil {
				t.Fatal("swept on a bad UTXO list")
			}
			if f.pushes.Load() != 0 {
				t.Fatal("broadcast on a bad UTXO list")
			}
		})
	}
}

func TestMempoolClientHasTimeout(t *testing.T) {
	if mempoolClient.Timeout <= 0 {
		t.Fatal("mempool calls have no timeout")
	}
}

func TestSweepSpendsOnlyTheConfirmedSnapshot(t *testing.T) {
	f := &fakeMempool{utxoJSON: utxoJSON(50_000, 20_000)} // one arrived after the user confirmed
	f.serve(t)
	_, err := buildAndBroadcastSweepSnapshot(nostr.GeneratePrivateKey(), mainnetDest(t), 2, &sweepSnapshot{TotalSats: 50_000, UTXOCount: 1})
	if err == nil || f.pushes.Load() != 0 {
		t.Fatalf("swept a balance other than the one confirmed (err %v, pushes %d)", err, f.pushes.Load())
	}
	res, err := buildAndBroadcastSweepSnapshot(nostr.GeneratePrivateKey(), mainnetDest(t), 2, &sweepSnapshot{TotalSats: 70_000, UTXOCount: 2})
	if err != nil {
		t.Fatalf("matching snapshot: %v", err)
	}
	if want := int64(70_000) - estimateSweepVsize(2)*2; res.Amount != want {
		t.Fatalf("amount %d, want %d", res.Amount, want)
	}
}

// A 0-sat output at the address must not block the sweep: it counts toward
// the confirmed snapshot (the apps count it) but is left unspent.
func TestSweepSkipsZeroValueOutput(t *testing.T) {
	var sent wire.MsgTx
	f := &fakeMempool{utxoJSON: utxoJSON(0, 50_000), pushBody: func(rawHex string) string {
		raw, _ := hex.DecodeString(rawHex)
		_ = sent.Deserialize(bytes.NewReader(raw))
		return sent.TxHash().String()
	}}
	f.serve(t)
	res, err := buildAndBroadcastSweepSnapshot(nostr.GeneratePrivateKey(), mainnetDest(t), 2, &sweepSnapshot{TotalSats: 50_000, UTXOCount: 2})
	if err != nil {
		t.Fatalf("0-sat output blocked the sweep: %v", err)
	}
	if len(sent.TxIn) != 1 {
		t.Fatalf("spent %d inputs, want 1 (the 0-sat output stays)", len(sent.TxIn))
	}
	if want := int64(50_000) - estimateSweepVsize(1)*2; res.Amount != want {
		t.Fatalf("amount %d, want %d", res.Amount, want)
	}

	f2 := &fakeMempool{utxoJSON: utxoJSON(0)}
	f2.serve(t)
	if _, err := buildAndBroadcastSweep(nostr.GeneratePrivateKey(), mainnetDest(t), 2); err == nil || f2.pushes.Load() != 0 {
		t.Fatalf("swept an address holding only a 0-sat output (err %v)", err)
	}
}
