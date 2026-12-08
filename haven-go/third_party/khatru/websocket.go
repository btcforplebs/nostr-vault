package khatru

import (
	"context"
	"net/http"
	"sync"
	"sync/atomic"
	"time"

	"github.com/fasthttp/websocket"
	"github.com/nbd-wtf/go-nostr"
	"github.com/puzpuzpuz/xsync/v3"
)

type WebSocket struct {
	conn  *websocket.Conn
	mutex sync.Mutex

	// original request
	Request *http.Request

	// this Context will be canceled whenever the connection is closed from the client side or server-side.
	Context context.Context
	cancel  context.CancelFunc

	// nip42
	Challenge       string
	AuthedPublicKey string
	Authed          chan struct{}

	// nip77
	negentropySessions *xsync.MapOf[string, *NegentropySession]

	authLock sync.Mutex

	// haven fork: write deadline, and whether a ping is waiting for its pong
	writeWait   time.Duration
	pingPending atomic.Bool

	// haven fork: live events from notifyListeners go through this queue,
	// written by one goroutine, so a slow reader never holds up the publisher.
	queueOnce sync.Once
	queue     chan nostr.EventEnvelope
}

// broadcastQueueSize is how many live events may wait for one connection.
// A client this far behind is not reading; it is dropped. (haven fork)
const broadcastQueueSize = 1024

// queueEvent hands a live event to this connection's writer without waiting.
// When the queue is full the connection is closed: its read loop ends and the
// client is dropped, as a failed write would. Upstream wrote each listener in
// turn inside the publisher's OK path, so with WriteWait each stalled listener
// still cost the publisher up to 10 s (Tron, #3231). (haven fork)
func (ws *WebSocket) queueEvent(env nostr.EventEnvelope) {
	ws.queueOnce.Do(func() {
		ws.queue = make(chan nostr.EventEnvelope, broadcastQueueSize)
		go ws.drainQueue()
	})
	select {
	case ws.queue <- env:
	default:
		ws.conn.Close()
	}
}

func (ws *WebSocket) drainQueue() {
	var done <-chan struct{}
	if ws.Context != nil {
		done = ws.Context.Done()
	}
	for {
		select {
		case <-done:
			return
		case env := <-ws.queue:
			if ws.WriteJSON(env) != nil {
				return
			}
		}
	}
}

// writeWait bounds every write. A client that stops reading fills its TCP
// window; without a deadline the write blocks forever, holding ws.mutex and,
// through notifyListeners, the publisher's OK. On a failed write the
// connection is closed so the read loop ends and the client is dropped.
// (haven fork)
func (ws *WebSocket) writeDeadline() time.Time {
	wait := ws.writeWait
	if wait <= 0 {
		wait = 10 * time.Second
	}
	return time.Now().Add(wait)
}

func (ws *WebSocket) WriteJSON(any any) error {
	ws.mutex.Lock()
	ws.conn.SetWriteDeadline(ws.writeDeadline())
	err := ws.conn.WriteJSON(any)
	if err != nil {
		ws.conn.Close()
	}
	ws.mutex.Unlock()
	return err
}

func (ws *WebSocket) WriteMessage(t int, b []byte) error {
	ws.mutex.Lock()
	ws.conn.SetWriteDeadline(ws.writeDeadline())
	err := ws.conn.WriteMessage(t, b)
	if err != nil {
		ws.conn.Close()
	}
	ws.mutex.Unlock()
	return err
}
