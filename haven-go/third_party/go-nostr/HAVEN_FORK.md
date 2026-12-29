# go-nostr v0.52.3, patched copy

This is `github.com/nbd-wtf/go-nostr` v0.52.3 (MIT, see LICENSE.md), wired in with a `replace`
in `haven-go/go.mod`. v0.52.3 is the final release of that module; upstream moved to
`fiatjaf.com/nostr`.

Left out of the copy: `*_test.go`, `example/`, `testdata/`, the upstream `.gitignore`, and the
libsecp256k1 bench, test and table-generator sources (none of them is built).

Why a copy: the `libsecp256k1` build tag makes signature checks 5.5x faster, but upstream's
`signature_libsecp256k1.go` decodes hex into fixed-size arrays without checking the length, so one
event with a long pubkey or sig panics. khatru checks signatures in a goroutine with no `recover`,
so in libhaven that panic kills the whole app. The fix has to live here because khatru calls
`Event.CheckSignature` itself.

Changes from upstream are listed below. Keep every other file byte-identical to v0.52.3.

- `signature_libsecp256k1.go`: `CheckSignature` rejects a pubkey that isn't 64 hex chars or a
  sig that isn't 128; `Sign` rejects a secret key that isn't 32 bytes.
- `pool.go`: `subMany` with no relay URLs closes its channel when the context ends. Before, it
  never closed, so a caller ranging over it outlived relay stops.
- `relay.go`: the writer goroutine no longer sets `Connection` to nil when the connection ends
  (that write raced the read loop and `close()`); `Subscribe` also checks
  `IsConnected()`.
- `relay.go` + `sigcache.go`: the read loop skips `CheckSignature` for an event that is an exact
  copy of one the local store holds (`SetStoredEventLookup`, `storedCopy`): same id, pubkey and
  sig, and both serializations hash to the id. Anything else is verified as before.
- `sigcache.go`: `SaveVerifiedSigs` / `LoadVerifiedSigs` keep the verified set on disk across
  launches (keys only, `sha256(hash || sig)` of events that verified).
- `relay.go`: when the connection context ends, subscriptions are closed with the context's cause
  only, no longer also `r.ConnectionError`. The read loop writes that field as it hits the read
  error, which raced the write loop's read when our own `Close` cancelled first (`go test -race`,
  haven-go `mesh_query_caps_test.go`, 2026-11-12). The read loop's error is the cause it closes with.
- `connection_options.go`: the per-connection `http.Transport` (used whenever a request header
  or TLS config is set, which Haven always does) bounds the TCP dial and TLS handshake at 10 s
  and drops idle conns after 1 s. net/http keeps dialling after the request's context ends, and
  the zero Dialer has no timeout, so each failed connect to an unreachable relay held a
  SYN_SENT socket for ~127 s (Android emulator, relays dropped: ~146 at once, 2026-11-28).
- `pool.go`: `WithDialSucceeded` reports each dial `EnsureRelay` completed, so the host's
  dial gate can clear its hold on that relay.
- `nip46/client.go`: `RPC` opens its own reply subscription on each relay (kind 24133, `#p` = us,
  `since` = now−10 s), waits for its EOSE (at most 3 s), then publishes; it closes when `RPC`
  returns. The long listener from `NewBunker` stays as a backup. Before, the first request after a
  dropped socket was answered while the listener sat in the pool's reconnect backoff, and kind
  24133 isn't stored, so the answer was lost and the request waited out its timeout. Replies are
  handled once per event id, the per-request waiter is buffered and never closed (a second answer
  is dropped, not blocked on), and the listener gets a copy of the relay list (`subMany`
  normalizes URLs in place, which raced `RPC` under `-race`). Test: `nip46/client_cut_test.go`.
- `nip46/client.go` + `nip46/reply_subs.go` (follow-up, Tron's two lows on #3260): `handleReply`
  checks the event id (`CheckID`) and signature before the dedup, so a relay can't send its own
  event under a real answer's id and get the real one dropped as a copy. The per-request reply
  subscription is now one per relay, shared by every `RPC` in flight and closed by the last one
  out, so a burst of bunker calls opens one REQ, not one each. Tests:
  `TestHostileRelayFakeIDDoesNotSwallowRealReply`, `TestConcurrentCallsShareOneReplySub`. The pool's
  `subMany` still dedups the long listener on the claimed id (`pool.go`); the request's own sub
  doesn't go through it.
- `pool.go` + `relay_live.go`: `WithResumeWindow` makes `subMany` ask a relay that dropped and came
  back for the last d again. Without it the REQ after a reconnect starts at the moment of the drop,
  which skips every gift wrap (dated up to two days back). Each relay now has its own copy of the
  filters: they were shared, so one relay's drop moved the `since` of relays yet to connect.
  `SubManyNotifyEOSE` is `SubscribeManyNotifyEOSE` for several filters. Test: `resume_window_test.go`.
- `reason.go`: `IsAuthRequired` / `HasReason` read a relay's refusal in one place, also with one
  word in front of the prefix (`ERROR: auth-required: ...`). `relay_autoauth.go` uses it. The
  pool's own `authHandler` checks in `pool.go` are as upstream; Haven sets no `authHandler`.
  Test: `reason_test.go`.
