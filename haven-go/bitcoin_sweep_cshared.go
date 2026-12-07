//go:build cshared

package main

import "C"

import "encoding/json"

// SweepSnapshotToAddressC is SweepToAddressC for a sweep the user confirmed
// at a given balance: it signs only if the address still holds exactly
// totalSats in utxoCount outputs, so an output that arrived or left after the
// confirm step cannot change the amount or fee. Same JSON reply.
//
//export SweepSnapshotToAddressC
func SweepSnapshotToAddressC(nsecHex *C.char, destAddr *C.char, feeRateSatsPerVB C.int, totalSats C.longlong, utxoCount C.int) *C.char {
	result, err := buildAndBroadcastSweepSnapshot(
		C.GoString(nsecHex),
		C.GoString(destAddr),
		int64(feeRateSatsPerVB),
		&sweepSnapshot{TotalSats: int64(totalSats), UTXOCount: int(utxoCount)},
	)
	if err != nil {
		out, _ := json.Marshal(map[string]string{"error": err.Error()})
		return C.CString(string(out))
	}
	out, _ := json.Marshal(result)
	return C.CString(string(out))
}
