package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"sort"
	"sync"
	"syscall"
	"time"

	"github.com/barrydeen/haven/pkg/runsafe"
	"github.com/nbd-wtf/go-nostr"
	"github.com/nbd-wtf/go-nostr/nip11"
)

// ─── NIP-11 cache ───────────────────────────────────────────────────────────
//
// A relay's NIP-11 document (limits, auth/payment required, supported NIPs)
// changes rarely, so it is fetched once and kept nip11TTL
// (RESEARCH/NV_RELAY_LOADING_HOLISTIC_PLAN_2026_12_11.md §2, Pool). Callers
// asking for the same relay at once share one request. A failed fetch is
// kept only nip11FailTTL, so a relay that was down is asked again soon. A
// caller giving up (its ctx ends) never cancels the shared fetch and never
// leaves a failure behind. Relays the status book holds are not fetched.
//
// The body is read through a cap (nip11MaxBody), and the HTTP client bounds
// the dial and TLS handshake: net/http keeps dialling after a request's ctx
// ends, and the zero Dialer has no timeout (go-nostr fork, 2026-11-28).

const (
	nip11TTL        = 24 * time.Hour
	nip11FailTTL    = 10 * time.Minute
	nip11Timeout    = 7 * time.Second
	nip11MaxBody    = 64 << 10
	nip11MaxEntries = 2048
)

type nip11Entry struct {
	done chan struct{} // closed when the fetch ends
	info nip11.RelayInformationDocument
	err  error
	at   time.Time
}

type nip11Cache struct {
	mu      sync.Mutex
	entries map[string]*nip11Entry
	now     func() time.Time
	fetch   func(ctx context.Context, url string) (nip11.RelayInformationDocument, error)
	blocked func(url string) error
}

func newNIP11Cache() *nip11Cache {
	return &nip11Cache{
		entries: map[string]*nip11Entry{},
		now:     time.Now,
		fetch:   fetchNIP11,
		blocked: relayStatuses.blocked,
	}
}

// relayInfos is the engine's NIP-11 cache.
var relayInfos = newNIP11Cache()

// get returns url's NIP-11 document, from the cache or fetched now.
func (c *nip11Cache) get(ctx context.Context, rawURL string) (nip11.RelayInformationDocument, error) {
	key := nostr.NormalizeURL(rawURL)
	c.mu.Lock()
	e, ok := c.entries[key]
	if ok && c.fresh(e) {
		c.mu.Unlock()
		select {
		case <-e.done:
			return e.info, e.err
		case <-ctx.Done():
			return nip11.RelayInformationDocument{URL: key}, context.Cause(ctx)
		}
	}
	if err := c.blocked(key); err != nil {
		c.mu.Unlock()
		return nip11.RelayInformationDocument{URL: key}, err
	}
	e = &nip11Entry{done: make(chan struct{})}
	c.entries[key] = e
	c.trimLocked()
	c.mu.Unlock()

	runsafe.Go("nip11Cache.fetch", func() {
		defer close(e.done)
		fctx, cancel := context.WithTimeout(context.Background(), nip11Timeout)
		defer cancel()
		info, err := c.fetch(fctx, key)
		c.mu.Lock()
		e.info, e.err, e.at = info, err, c.now()
		c.mu.Unlock()
	})
	select {
	case <-e.done:
		return e.info, e.err
	case <-ctx.Done():
		return nip11.RelayInformationDocument{URL: key}, context.Cause(ctx)
	}
}

// peek returns url's cached document without fetching; false when there is
// none (or it failed, or it is still being fetched).
func (c *nip11Cache) peek(rawURL string) (nip11.RelayInformationDocument, bool) {
	key := nostr.NormalizeURL(rawURL)
	c.mu.Lock()
	defer c.mu.Unlock()
	e, ok := c.entries[key]
	if !ok || !c.fresh(e) {
		return nip11.RelayInformationDocument{}, false
	}
	select {
	case <-e.done:
		return e.info, e.err == nil
	default:
		return nip11.RelayInformationDocument{}, false
	}
}

// fresh: still pending, or done within its TTL. Caller holds mu.
func (c *nip11Cache) fresh(e *nip11Entry) bool {
	select {
	case <-e.done:
	default:
		return true // in flight: share it
	}
	ttl := nip11TTL
	if e.err != nil {
		ttl = nip11FailTTL
	}
	return c.now().Sub(e.at) < ttl
}

// trimLocked keeps the cache under nip11MaxEntries, oldest finished first.
func (c *nip11Cache) trimLocked() {
	if len(c.entries) <= nip11MaxEntries {
		return
	}
	type aged struct {
		key string
		at  time.Time
	}
	var done []aged
	for k, e := range c.entries {
		select {
		case <-e.done:
			done = append(done, aged{k, e.at})
		default:
		}
	}
	sort.Slice(done, func(i, j int) bool { return done[i].at.Before(done[j].at) })
	for i := 0; i < len(done) && len(c.entries) > nip11MaxEntries; i++ {
		delete(c.entries, done[i].key)
	}
}

var nip11Client = &http.Client{
	Timeout: nip11Timeout,
	Transport: &http.Transport{
		Proxy: nil, // a proxy would dial for us and hide the IP nip11DialCheck checks
		DialContext: (&net.Dialer{
			Timeout: 5 * time.Second,
			Control: func(_, address string, _ syscall.RawConn) error { return nip11DialCheck(address) },
		}).DialContext,
		TLSHandshakeTimeout:   5 * time.Second,
		ResponseHeaderTimeout: 5 * time.Second,
		IdleConnTimeout:       time.Second,
		MaxIdleConnsPerHost:   1,
	},
	// A redirect is never followed: the relay's own URL answers for it, or
	// nothing does. The 3xx comes back as an HTTP error below.
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

// nip11DialCheck runs on every connection the NIP-11 client opens, after
// DNS has resolved the host, so a public name that resolves to this device
// or its network is refused too: loopback, private, link-local, CGNAT, ULA
// (forwardIPIsPrivate, blossom_forward.go). Swapped in tests.
var nip11DialCheck = func(address string) error {
	host, _, err := net.SplitHostPort(address)
	if err != nil {
		return err
	}
	if ip := net.ParseIP(host); ip == nil || forwardIPIsPrivate(ip) {
		return fmt.Errorf("NIP-11: refused non-public address %s", host)
	}
	return nil
}

// fetchNIP11 asks url (normalized, ws/wss) for its NIP-11 document.
func fetchNIP11(ctx context.Context, url string) (nip11.RelayInformationDocument, error) {
	info := nip11.RelayInformationDocument{URL: url}
	if len(url) < 8 {
		return info, fmt.Errorf("invalid url %q", url)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "http"+url[2:], nil)
	if err != nil {
		return info, err
	}
	req.Header.Set("Accept", "application/nostr+json")
	req.Header.Set("User-Agent", config.UserAgent)
	resp, err := nip11Client.Do(req)
	if err != nil {
		return info, fmt.Errorf("request failed: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return info, fmt.Errorf("NIP-11: HTTP %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, nip11MaxBody+1))
	if err != nil {
		return info, fmt.Errorf("NIP-11 read: %w", err)
	}
	if len(body) > nip11MaxBody {
		return info, fmt.Errorf("NIP-11 document over %d bytes", nip11MaxBody)
	}
	if err := json.Unmarshal(body, &info); err != nil {
		return nip11.RelayInformationDocument{URL: url}, fmt.Errorf("NIP-11 json: %w", err)
	}
	info.URL = url
	return info, nil
}
