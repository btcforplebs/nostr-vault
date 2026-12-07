package khatru

import (
	"context"
	"net/http"
	"sync"
	"sync/atomic"
	"time"

	"github.com/fasthttp/websocket"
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
