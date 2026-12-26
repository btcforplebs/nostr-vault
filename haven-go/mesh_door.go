package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/fiatjaf/khatru"
	"github.com/fiatjaf/khatru/blossom"
	"github.com/nbd-wtf/go-nostr"
)

// meshMaxUploadBytes caps one blob pushed over the mesh: the same cap as
// every other port (blob_spool.go), checked before the body is touched.
const meshMaxUploadBytes = maxBlobBytes

// Mesh server limits. A peer that sends headers and then goes quiet must not
// hold a goroutine or a connection open indefinitely. Vars so tests can shrink them.
var (
	meshReadHeaderTimeout = 10 * time.Second
	meshIdleTimeout       = 60 * time.Second
	// One blob in or out may take this long; set per request, since a
	// server-wide write timeout would also cut long-lived websockets.
	meshTransferTimeout = 30 * time.Minute
	// An upload must make progress at least this often, and after the
	// grace period average at least meshMinRate bytes a second.
	meshIdleRead  = 30 * time.Second
	meshRateGrace = 30 * time.Second
	meshMinRate   = 64.0 * 1024
	// At most this many mesh connections at once, each at most this long.
	meshMaxConns        = 32
	meshConnMaxLifetime = 30 * time.Minute
)

// meshUploadSlots: one owner upload at a time over the mesh. The blob
// streams to disk (blob_spool.go); the slot bounds the kiosk's disk and IO.
var meshUploadSlots = make(chan struct{}, 1)

// newMeshServer is the mesh port's HTTP server.
func newMeshServer(addr string) *http.Server {
	return &http.Server{
		Addr:              addr,
		Handler:           http.HandlerFunc(meshHandler),
		ReadHeaderTimeout: meshReadHeaderTimeout,
		IdleTimeout:       meshIdleTimeout,
		MaxHeaderBytes:    64 << 10,
	}
}

type meshPeerKey struct{}

// isMeshRequest reports whether r came in through the mesh port. Mesh traffic
// arrives from 127.0.0.1 like the owner's own app, so loopback alone must
// never earn a free pass.
func isMeshRequest(r *http.Request) bool {
	return r != nil && r.Context().Value(meshPeerKey{}) != nil
}

// isMeshConn reports whether a relay callback runs on a mesh websocket.
func isMeshConn(ctx context.Context) bool {
	conn := khatru.GetConnection(ctx)
	return conn != nil && isMeshRequest(conn.Request)
}

// meshHandler is the whole mesh door. A mesh peer is an unknown remote
// client (NIP-F1); the owner's other phone gets in only with its own paired
// mesh key's signature (mesh_devices.go), or, until the apps switch, the
// owner's:
//   - GET/HEAD /<sha256>[.ext]: read one blob (meshBlobHandler).
//   - PUT/HEAD /upload: Blossom upload, owner-signed kind 24242 or 403
//     (checked here, before the body is read), at most meshMaxUploadBytes,
//     one at a time, streamed to disk.
//   - websocket on /: outbox relay, EVENTs signed by the owner only
//     (meshOwnerEventsOnly); REQs with the https rules and the mesh caps
//     (mesh_query_caps.go). Opened with a paired device's "publish" token,
//     the vault also blasts that device's fresh notes (mesh_publish.go).
//   - websocket on /inbox: incoming gift wraps only, with the https rules,
//     NIP-42 AUTH pinned to this vault's mesh address and the mesh caps; no
//     reads (mesh_door_relays.go). /chat and /private are not served here.
//
// Everything else is 404.
func meshHandler(w http.ResponseWriter, r *http.Request) {
	// khatru takes the client IP from X-Forwarded-For, which would let one
	// peer pick a fresh rate bucket per connection.
	r.Header.Del("X-Forwarded-For")
	r.Header.Del("X-Real-Ip")
	r.Header.Del("X-Forwarded-Host")
	r.Header.Del("X-Forwarded-Proto")

	// A paired device's own mesh key (mesh_devices.go): checked and spent
	// here, before anything below reads the request.
	// A 401/403 on a vault with its set says so (mesh_devices_signal.go).
	w = withMeshDevicesSignal(w, r)
	r, code, why := withMeshDeviceAuth(r)
	if code != 0 {
		http.Error(w, why, code)
		return
	}

	switch {
	case r.URL.Path == "/upload" && (r.Method == http.MethodPut || r.Method == http.MethodHead):
		// Check whose key signed the upload before khatru sees it, so a
		// throwaway key is refused at the door (khatru checks again before
		// it reads the body).
		auth, code, msg := meshUploadAuthorized(r)
		if code != 0 {
			http.Error(w, msg, code)
			return
		}
		if r.Method == http.MethodPut {
			if r.ContentLength <= 0 {
				http.Error(w, "Content-Length required", http.StatusLengthRequired)
				return
			}
			if r.ContentLength > meshMaxUploadBytes {
				reason := blossom.TooLargeReason(meshMaxUploadBytes)
				w.Header().Set("X-Reason", reason)
				http.Error(w, reason, http.StatusRequestEntityTooLarge)
				return
			}
			select {
			case meshUploadSlots <- struct{}{}:
				defer func() { <-meshUploadSlots }()
			default:
				w.Header().Set("Retry-After", "30")
				http.Error(w, "another upload is in progress", http.StatusServiceUnavailable)
				return
			}
			// Spend the auth on admission: an attempt that stalls or fails
			// cannot be repeated with the same token (senders sign per try).
			if !isMeshDeviceAuth(r.Context(), auth) && !meshAuthUse(auth) {
				// 409, not 403: senders treat 403 as final, and a spent
				// token only means "sign a new one and try again".
				http.Error(w, "authorization already used", http.StatusConflict)
				return
			}
			// khatru streams the body to disk through sha256; this paces it,
			// and blobCovered refuses a token signed for another blob
			// before anything is kept (blob_spool.go).
			r.Body = newMeshPacedBody(w, r.Body)
			r.Header.Set("Content-Length", strconv.FormatInt(r.ContentLength, 10))
		}
		// Keep the request on the Blossom mux: khatru routes websocket,
		// NIP-11 and NIP-86 by header before the path.
		r.Header.Del("Upgrade")
		r.Header.Del("Accept")
		if r.Header.Get("Content-Type") == "application/nostr+json+rpc" {
			r.Header.Del("Content-Type")
		}
		dynamicRelayHandler(w, markMesh(r))
	case (r.URL.Path == "/" || meshDoorRelayPaths[r.URL.Path]) && r.Method == http.MethodGet && r.Header.Get("Upgrade") == "websocket":
		// The outbox, and (sync rework M2) /inbox for incoming gift wraps
		// (mesh_door_relays.go).
		r.Header.Del("Accept")
		r.Header.Del("Content-Type")
		dynamicRelayHandler(w, markMesh(r))
	default:
		setTransferDeadline(w)
		// Marked so Blossom's RejectGet knows a stranger is asking; the
		// writer drops a reader that stops taking bytes (mesh_safety.go).
		meshBlobHandler(newMeshSendFloorWriter(w), markMesh(r))
	}
}

func setTransferDeadline(w http.ResponseWriter) {
	rc := http.NewResponseController(w)
	deadline := time.Now().Add(meshTransferTimeout)
	_ = rc.SetReadDeadline(deadline)
	_ = rc.SetWriteDeadline(deadline)
}

// meshUploadAuthorized: the upload's kind 24242 must be a paired device's
// mesh-key token, already checked by withMeshDeviceAuth (unexpired, for
// "upload", this blob). Returns the event, or an HTTP status and reason.
func meshUploadAuthorized(r *http.Request) (*nostr.Event, int, string) {
	token := r.Header.Get("Authorization")
	if !strings.HasPrefix(token, "Nostr ") {
		return nil, http.StatusUnauthorized, "missing \"Authorization\" header"
	}
	raw, err := decodeNostrAuthToken(token[6:])
	if err != nil {
		return nil, http.StatusBadRequest, "invalid base64 token"
	}
	var ev nostr.Event
	if err := json.Unmarshal(raw, &ev); err != nil {
		return nil, http.StatusBadRequest, "broken event"
	}
	if ev.Kind != 24242 {
		return nil, http.StatusForbidden, "invalid event"
	}
	if isMeshDeviceAuth(r.Context(), &ev) {
		// A paired device's token: fully checked by withMeshDeviceAuth.
		return meshDeviceAuthIn(r.Context()), 0, ""
	}
	// Only a paired device's mesh key uploads over the mesh (Logen,
	// 2026-11-19: fail closed); the account key is refused before this in
	// withMeshDeviceAuth, and a stranger's key here.
	return nil, http.StatusForbidden, "only a paired device's mesh key may upload over the mesh"
}

func authExpiration(ev *nostr.Event) int64 {
	tag := ev.Tags.Find("expiration")
	if tag == nil {
		return 0
	}
	exp, _ := strconv.ParseInt(tag[1], 10, 64)
	return exp
}

// Blossom auth is one per upload: an auth event that already put a blob
// here is refused, until it would have expired anyway.
var (
	meshAuthMu   sync.Mutex
	meshAuthSeen = map[string]int64{} // event id -> expiration
)

// meshAuthUse records ev as used; false if it already was.
func meshAuthUse(ev *nostr.Event) bool {
	meshAuthMu.Lock()
	defer meshAuthMu.Unlock()
	now := time.Now().Unix()
	for id, exp := range meshAuthSeen {
		if exp <= now {
			delete(meshAuthSeen, id)
		}
	}
	if _, used := meshAuthSeen[ev.ID]; used {
		return false
	}
	meshAuthSeen[ev.ID] = authExpiration(ev)
	return true
}

// meshPacedBody passes a PUT body through as it arrives. Each read must
// make progress within meshIdleRead, the average must stay above meshMinRate
// after meshRateGrace, all inside the overall transfer deadline.
type meshPacedBody struct {
	io.ReadCloser
	rc    *http.ResponseController
	start time.Time
	end   time.Time
	got   int64
}

func newMeshPacedBody(w http.ResponseWriter, body io.ReadCloser) *meshPacedBody {
	rc := http.NewResponseController(w)
	start := time.Now()
	end := start.Add(meshTransferTimeout)
	_ = rc.SetWriteDeadline(end)
	return &meshPacedBody{ReadCloser: body, rc: rc, start: start, end: end}
}

func (b *meshPacedBody) Read(p []byte) (int, error) {
	next := time.Now().Add(meshIdleRead)
	if next.After(b.end) {
		next = b.end
	}
	_ = b.rc.SetReadDeadline(next)
	n, err := b.ReadCloser.Read(p)
	b.got += int64(n)
	if err != nil {
		return n, err
	}
	if elapsed := time.Since(b.start); elapsed > meshRateGrace &&
		float64(b.got) < meshMinRate*(elapsed-meshRateGrace).Seconds() {
		return n, errors.New("upload too slow")
	}
	return n, nil
}

// meshListener caps the mesh port at meshMaxConns connections at once (every
// peer is 127.0.0.1, so only a global cap means anything) and closes any
// connection, websockets included, after meshConnMaxLifetime.
type meshListener struct {
	net.Listener
	slots chan struct{}
}

func newMeshListener(ln net.Listener) net.Listener {
	return &meshListener{Listener: ln, slots: make(chan struct{}, meshMaxConns)}
}

func (l *meshListener) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		select {
		case l.slots <- struct{}{}:
			mc := &meshConn{Conn: c, release: func() { <-l.slots }}
			// Set under mc.mu before the timer can run Close, which reads
			// it under the same lock (Mac-R2: assigned after AfterFunc, a
			// timer that fired first raced the write).
			mc.mu.Lock()
			mc.timer = time.AfterFunc(meshConnMaxLifetime, func() { mc.Close() })
			mc.mu.Unlock()
			return mc, nil
		default:
			c.Close() // full: refuse now rather than queue
		}
	}
}

type meshConn struct {
	net.Conn
	release func()
	mu      sync.Mutex // guards timer
	timer   *time.Timer
	once    sync.Once
}

func (c *meshConn) Close() error {
	c.once.Do(func() {
		c.mu.Lock()
		t := c.timer
		c.mu.Unlock()
		if t != nil {
			t.Stop()
		}
		c.release()
	})
	return c.Conn.Close()
}

func markMesh(r *http.Request) *http.Request {
	return r.WithContext(context.WithValue(r.Context(), meshPeerKey{}, true))
}

// meshOwnerEventsOnly: over the mesh, the outbox stores only events the
// owner (or a whitelisted account) signed. An AUTHed session does not widen
// it to other people's events the way MustBeWhitelistedToPost does.
func meshOwnerEventsOnly(ctx context.Context, event *nostr.Event) (bool, string) {
	if !isMeshConn(ctx) {
		return false, ""
	}
	if _, ok := whitelist()[event.PubKey]; ok {
		return false, ""
	}
	return true, "restricted: the mesh accepts only the owner's own events"
}

// meshNoQueries: refuses a query on a mesh websocket where it is wired, the
// /lists relay and COUNT. The outbox and /inbox take mesh REQs with the mesh
// caps instead (mesh_query_caps.go).
func meshNoQueries(ctx context.Context, _ nostr.Filter) (bool, string) {
	if isMeshConn(ctx) {
		return true, "restricted: no queries over the mesh"
	}
	return false, ""
}

// meshAwareConnectionLimiter is bypassLocalhostConnectionLimiter except for
// mesh connections, which always face the limiter.
func meshAwareConnectionLimiter(inner func(r *http.Request) bool) func(r *http.Request) bool {
	local := bypassLocalhostConnectionLimiter(inner)
	return func(r *http.Request) bool {
		if isMeshRequest(r) {
			return inner(r)
		}
		return local(r)
	}
}
