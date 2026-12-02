package main

import "log"

// Info-level markers the apps read from the relay log to re-read the Vault
// list from the store. Inbox events tagging you already log a "new ... in
// your inbox" line; notes by you or your whitelisted accounts that the
// catch-up stores (from another client, a Mac, or a negentropy sync) logged
// only at Debug, so nothing told the Vault tab they had landed.
//
// The strings are a contract with RelayLogParser.swift (Apple) and its
// Android twin: change them on every side together.
const (
	// One line per stored owner/whitelist event.
	ownerStoredMarker = "📤 owner note stored"
	// One line after each catch-up round has written everything it pulled.
	syncRoundDoneMarker = "🔄 sync round done"
)

// logOwnerStored logs that an event by you or a whitelisted account was
// written to the outbox store. via names the path ("import", "negentropy").
func logOwnerStored(kind int, id, via string) {
	log.Printf("%s kind=%d id=%s via=%s", ownerStoredMarker, kind, id, via)
}

// finishRound flushes the round's notification batch, then logs that the
// round is done, so a reader re-reading on the marker sees every write.
func finishRound(notifier *batchNotifier, announce bool) {
	notifier.flush(announce)
	log.Println(syncRoundDoneMarker)
}
