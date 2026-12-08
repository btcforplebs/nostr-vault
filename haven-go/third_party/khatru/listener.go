package khatru

import (
	"context"
	"errors"
	"fmt"
	"slices"

	"github.com/nbd-wtf/go-nostr"
)

var ErrSubscriptionClosedByClient = errors.New("subscription closed by client")

type listenerSpec struct {
	id       string // kept here so we can easily match against it removeListenerId
	cancel   context.CancelCauseFunc
	index    int
	subrelay *Relay // this is important when we're dealing with routing, otherwise it will be always the same
}

type listener struct {
	id     string // duplicated here so we can easily send it on notifyListeners
	filter nostr.Filter
	ws     *WebSocket
}

func (rl *Relay) GetListeningFilters() []nostr.Filter {
	respfilters := make([]nostr.Filter, len(rl.listeners))
	for i, l := range rl.listeners {
		respfilters[i] = l.filter
	}
	return respfilters
}

// addListener may be called multiple times for each id and ws -- in which case each filter will
// be added as an independent listener
func (rl *Relay) addListener(
	ws *WebSocket,
	id string,
	subrelay *Relay,
	filter nostr.Filter,
	cancel context.CancelCauseFunc,
) {
	rl.clientsMutex.Lock()
	defer rl.clientsMutex.Unlock()

	if specs, ok := rl.clients[ws]; ok /* this will always be true unless client has disconnected very rapidly */ {
		idx := len(subrelay.listeners)
		rl.clients[ws] = append(specs, listenerSpec{
			id:       id,
			cancel:   cancel,
			subrelay: subrelay,
			index:    idx,
		})
		subrelay.listeners = append(subrelay.listeners, listener{
			ws:     ws,
			id:     id,
			filter: filter,
		})
	}
}

// HAVEN PATCH: reserveListeners checks a REQ of n filters against ReqCaps
// and, if it fits, reserves n listeners for ws until releaseReserved. The
// count is the open listeners (a REQ on an id already open adds to them; it
// does not replace) plus what other REQs in flight reserved, so a burst of
// REQs on one connection cannot pass the cap between check and addListener.
// It returns the CLOSED reason, or "" when the REQ may run.
func (rl *Relay) reserveListeners(ws *WebSocket, n, maxFilters, maxListeners int) string {
	if maxFilters > 0 && n > maxFilters {
		return fmt.Sprintf("rate-limited: at most %d filters in one REQ", maxFilters)
	}
	if maxListeners <= 0 {
		return ""
	}
	rl.clientsMutex.Lock()
	defer rl.clientsMutex.Unlock()
	if rl.reserved == nil {
		rl.reserved = map[*WebSocket]int{}
	}
	if len(rl.clients[ws])+rl.reserved[ws]+n > maxListeners {
		return fmt.Sprintf("rate-limited: at most %d open subscriptions, close one first", maxListeners)
	}
	rl.reserved[ws] += n
	return ""
}

// HAVEN PATCH: releaseReserved gives back what reserveListeners took; by then
// the REQ's listeners are in rl.clients (or it was refused).
func (rl *Relay) releaseReserved(ws *WebSocket, n int) {
	rl.clientsMutex.Lock()
	defer rl.clientsMutex.Unlock()
	if rl.reserved[ws] -= n; rl.reserved[ws] <= 0 {
		delete(rl.reserved, ws)
	}
}

// HAVEN PATCH: ListenerCount is how many listeners ws holds open (tests).
func (rl *Relay) ListenerCount(ws *WebSocket) int {
	rl.clientsMutex.Lock()
	defer rl.clientsMutex.Unlock()
	return len(rl.clients[ws])
}

// remove a specific subscription id from listeners for a given ws client
// and cancel its specific context
func (rl *Relay) removeListenerId(ws *WebSocket, id string) {
	rl.clientsMutex.Lock()
	defer rl.clientsMutex.Unlock()

	if specs, ok := rl.clients[ws]; ok {
		// swap delete specs that match this id
		for s := len(specs) - 1; s >= 0; s-- {
			spec := specs[s]
			if spec.id == id {
				spec.cancel(ErrSubscriptionClosedByClient)
				specs[s] = specs[len(specs)-1]
				specs = specs[0 : len(specs)-1]
				rl.clients[ws] = specs

				// swap delete listeners one at a time, as they may be each in a different subrelay
				srl := spec.subrelay // == rl in normal cases, but different when this came from a route

				if spec.index != len(srl.listeners)-1 {
					movedFromIndex := len(srl.listeners) - 1
					moved := srl.listeners[movedFromIndex] // this wasn't removed, but will be moved
					srl.listeners[spec.index] = moved

					// now we must update the the listener we just moved
					// so its .index reflects its new position on srl.listeners
					movedSpecs := rl.clients[moved.ws]
					idx := slices.IndexFunc(movedSpecs, func(ls listenerSpec) bool {
						return ls.index == movedFromIndex && ls.subrelay == srl
					})
					movedSpecs[idx].index = spec.index
					rl.clients[moved.ws] = movedSpecs
				}
				srl.listeners = srl.listeners[0 : len(srl.listeners)-1] // finally reduce the slice length
			}
		}
	}
}

func (rl *Relay) removeClientAndListeners(ws *WebSocket) {
	rl.clientsMutex.Lock()
	defer rl.clientsMutex.Unlock()
	if specs, ok := rl.clients[ws]; ok {
		// swap delete listeners and delete client (all specs will be deleted)
		for s, spec := range specs {
			// no need to cancel contexts since they inherit from the main connection context
			// just delete the listeners (swap-delete)
			srl := spec.subrelay

			if spec.index != len(srl.listeners)-1 {
				movedFromIndex := len(srl.listeners) - 1
				moved := srl.listeners[movedFromIndex] // this wasn't removed, but will be moved
				srl.listeners[spec.index] = moved

				// temporarily update the spec of the listener being removed to have index == -1
				// (since it was removed) so it doesn't match in the search below
				rl.clients[ws][s].index = -1

				// now we must update the the listener we just moved
				// so its .index reflects its new position on srl.listeners
				movedSpecs := rl.clients[moved.ws]
				idx := slices.IndexFunc(movedSpecs, func(ls listenerSpec) bool {
					return ls.index == movedFromIndex && ls.subrelay == srl
				})
				movedSpecs[idx].index = spec.index
				rl.clients[moved.ws] = movedSpecs
			}
			srl.listeners = srl.listeners[0 : len(srl.listeners)-1] // finally reduce the slice length
		}
	}
	delete(rl.clients, ws)
}

// returns how many listeners were notified
//
// HAVEN PATCH: upstream ranged over rl.listeners with no lock while
// addListener/removeListenerId/removeClientAndListeners append to it and
// swap-delete entries under clientsMutex. A torn read of a listener (its
// filter's slices and maps) is heap corruption, which the Go GC reports as
// "found pointer to free object". Snapshot the matches under the lock and
// write outside it, so a slow client cannot stall subscribe/unsubscribe.
// The lock is this relay's own: the listeners of a routed subrelay are
// guarded by its parent's mutex instead, and Haven does not use routes.
func (rl *Relay) notifyListeners(event *nostr.Event) int {
	type target struct {
		ws *WebSocket
		id string
	}
	var targets []target
	rl.clientsMutex.Lock()
listenersloop:
	for _, listener := range rl.listeners {
		if listener.filter.Matches(event) {
			for _, pb := range rl.PreventBroadcast {
				if pb(listener.ws, event) {
					continue listenersloop
				}
			}
			targets = append(targets, target{listener.ws, listener.id})
		}
	}
	rl.clientsMutex.Unlock()
	for _, t := range targets {
		id := t.id
		t.ws.queueEvent(nostr.EventEnvelope{SubscriptionID: &id, Event: *event})
	}
	return len(targets)
}
