package main

import (
	"context"
	"fmt"
	"log/slog"
	"net/http"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/fiatjaf/khatru"
	"github.com/fiatjaf/khatru/blossom"
	"github.com/fiatjaf/khatru/policies"
	"github.com/nbd-wtf/go-nostr"
	"github.com/spf13/afero"

	"github.com/barrydeen/haven/pkg/runsafe"
)

// Global variables used by both desktop (main.go) and iOS (cshared.go)
var (
	pool   *nostr.SimplePool
	config Config
	fs     afero.Fs
)

// Relay instances — re-created on each initRelays() call so HTTP muxes are fresh.
var (
	privateRelay *khatru.Relay
	privateDB    DBBackend
)

// isOnionHost reports whether the relay URL's host is a Tor .onion address.
// It matches the host's last label only, so a clearnet domain that merely
// contains "onion" (onion.example.com) keeps https/wss.
func isOnionHost(url string) bool {
	host := url
	if i := strings.Index(host, "://"); i >= 0 {
		host = host[i+3:]
	}
	if i := strings.IndexAny(host, "/?#"); i >= 0 {
		host = host[:i]
	}
	if i := strings.LastIndex(host, ":"); i >= 0 {
		host = host[:i]
	}
	return strings.HasSuffix(strings.ToLower(strings.TrimSuffix(host, ".")), ".onion")
}

// getHTTPScheme returns the appropriate HTTP scheme based on the URL.
// Returns "http://" for .onion domains (Tor), "https://" for regular domains.
func getHTTPScheme(url string) string {
	if isOnionHost(url) {
		return "http://"
	}
	return "https://"
}

// getWSScheme returns the appropriate WebSocket scheme based on the URL.
// Returns "ws://" for .onion domains (Tor), "wss://" for regular domains.
func getWSScheme(url string) string {
	if isOnionHost(url) {
		return "ws://"
	}
	return "wss://"
}

var (
	chatRelay *khatru.Relay
	chatDB    DBBackend
)

var (
	outboxRelay *khatru.Relay
	outboxDB    DBBackend
)

var (
	inboxRelay *khatru.Relay
	inboxDB    DBBackend
)

// Feed cache: follows' recent notes, kept in sync with the feed relays so
// clients read the feed locally first (see feedsync.go).
var (
	feedRelay *khatru.Relay
	feedDB    DBBackend
)

var (
	blossomDB     DBBackend
	blossomServer *blossom.BlossomServer
	dbs           map[string]DBBackend
)

type DBBackend interface {
	Init() error
	Close()
	CountEvents(ctx context.Context, filter nostr.Filter) (int64, error)
	DeleteEvent(ctx context.Context, evt *nostr.Event) error
	QueryEvents(ctx context.Context, filter nostr.Filter) (chan *nostr.Event, error)
	SaveEvent(ctx context.Context, evt *nostr.Event) error
	ReplaceEvent(ctx context.Context, evt *nostr.Event) error
	Serial() []byte
}

// lmdbFactory is set by init_lmdb.go on platforms that support LMDB.
// On Android (cshared builds), it remains nil and we fall back to Badger.
var lmdbFactory func(path string) DBBackend

func newDBBackend(path string) DBBackend {
	switch config.DBEngine {
	case "lmdb":
		if lmdbFactory != nil {
			return lmdbFactory(path)
		}
		slog.Warn("LMDB not available in this build, using " + fallbackBackendName)
		return fallbackBackend(path)
	case "badger":
		return fallbackBackend(path)
	default:
		if lmdbFactory != nil {
			return lmdbFactory(path)
		}
		return fallbackBackend(path)
	}
}

func initDBs() error {
	return GranularInitDBs([]string{"private", "chat", "outbox", "inbox", "blossom", "feed", "lists", "listsimport", "files"})
}

// dbMu guards the dbs map and per-DB global assignment against
// concurrent init/close (e.g. a backup racing a relay stop in C-shared
// mode). Lock order: lifecycle mutex first, then dbMu — never reverse.
var dbMu sync.Mutex

func GranularInitDBs(names []string) error {
	dbMu.Lock()
	defer dbMu.Unlock()
	if dbs == nil {
		dbs = make(map[string]DBBackend)
	}

	for _, name := range names {
		// A store from the last cycle that a straggler still held when it
		// stopped closes only when released. Opening the same path before
		// then would run two stores on one directory.
		if old := retiringDBs[name]; old != nil {
			select {
			case <-old.Done():
			case <-time.After(retiringDBWait):
				return fmt.Errorf("%sDB init failed: the last relay cycle is still using it", name)
			}
			delete(retiringDBs, name)
		}
	}

	// Stores read rarely open on first use (lazy_db.go).
	names = registerLazyDBs(names)

	// The Vault's own stores open first, the rest after them, each wave
	// side by side: one by one, nine opens cost ~1 s on a phone (LogePhone
	// 2026-11-14), and the Vault tab waited behind all of them.
	for _, wave := range dbOpenWaves(names) {
		opened, errs := openDBsTogether(wave)
		var firstErr error
		for i, name := range wave {
			if errs[i] != nil {
				if firstErr == nil {
					firstErr = fmt.Errorf("%sDB init failed: %w", name, errs[i])
				}
				continue
			}
			registerDB(name, opened[i])
		}
		if firstErr != nil {
			// The ones that did open stay in dbs, so CloseDBs closes them.
			return firstErr
		}
		if containsAll(wave, vaultFirstDBs) {
			startupMark("vault stores open")
		}
	}
	startupMark("all stores open")

	return nil
}

// vaultFirstDBs are what the Vault tab reads: they open before the rest.
var vaultFirstDBs = []string{"inbox", "outbox"}

// dbOpenWaves splits names into the Vault's stores, then everything else,
// keeping the given order inside each wave and dropping empty waves.
func dbOpenWaves(names []string) [][]string {
	var first, rest []string
	for _, name := range names {
		if containsAll(vaultFirstDBs, []string{name}) {
			first = append(first, name)
		} else {
			rest = append(rest, name)
		}
	}
	var waves [][]string
	for _, w := range [][]string{first, rest} {
		if len(w) > 0 {
			waves = append(waves, w)
		}
	}
	return waves
}

func containsAll(set, want []string) bool {
	for _, w := range want {
		found := false
		for _, s := range set {
			if s == w {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}

// openDBsTogether opens each named store on its own goroutine (separate
// directories, separate engines) and waits for all of them. A panic in
// one open comes back as that store's error rather than ending the app.
func openDBsTogether(names []string) ([]DBBackend, []error) {
	opened := make([]DBBackend, len(names))
	errs := make([]error, len(names))
	var wg sync.WaitGroup
	for i, name := range names {
		wg.Add(1)
		go func() {
			defer wg.Done()
			inner, err := openDB(name) // recovers a panic in the open
			if err != nil {
				errs[i] = err
				return
			}
			opened[i] = inner
			startupMark("store " + name + " open")
		}()
	}
	wg.Wait()
	return opened, errs
}

// registerDB wraps one opened store and assigns its global. Caller holds dbMu.
func registerDB(name string, inner DBBackend) {
	store := inner
	if name == "outbox" {
		// Every owner list version is also kept in `lists`. Read through
		// the global when used, so lists may open after outbox.
		store = newListHistoryDB(inner, func() DBBackend { return listsDB })
	}
	db := DBBackend(newGatedDB(store))
	dbs[name] = db
	slog.Info(fmt.Sprintf("✓ %s database ready", name))

	// Assign to global variables for backward compatibility
	switch name {
	case "private":
		privateDB = db
	case "chat":
		chatDB = db
	case "outbox":
		outboxDB = db
	case "inbox":
		inboxDB = db
	case "blossom":
		blossomDB = db
	case "feed":
		feedDB = db
	case "lists":
		listsDB = db
	case "listsimport":
		listsImportDB = db
	case "files":
		filesDB = db
	}
}

// retiringDBs holds stores closed while a straggler was still inside
// them; GranularInitDBs waits for them before reopening the same path.
// Guarded by dbMu.
var retiringDBs = map[string]*gatedDB{}

// retiringDBWait bounds how long a reopen waits for the last cycle's store.
var retiringDBWait = 10 * time.Second

// CloseDBs closes every open database. New calls are refused at once; calls
// in flight are waited for up to closeDBsWait, after which a store still in
// use closes as soon as its last caller leaves. Returns a channel closed
// once every store has really closed.
func CloseDBs() <-chan struct{} {
	ch, _ := closeDBs(closeDBsWait)
	return ch
}

var closeDBsWait = 2 * time.Second

func closeDBs(d time.Duration) (<-chan struct{}, bool) {
	dbMu.Lock()
	var gates []*gatedDB
	for name, db := range dbs {
		if db == nil {
			continue
		}
		slog.Info("Closing database", "name", name)
		if g, ok := db.(*gatedDB); ok {
			gates = append(gates, g)
			retiringDBs[name] = g
		} else {
			db.Close()
		}
		dbs[name] = nil
	}
	dbMu.Unlock()
	allClosed, inTime := closeGatedDBs(gates, d)
	if !inTime {
		slog.Warn("a database is still in use; it closes when its last reader finishes")
	}
	return allClosed, inTime
}

// relayServiceURL builds the canonical URL a client actually connects to for
// the given khatru mount path — used as the relay's ServiceURL, which khatru
// validates NIP-42 AUTH "relay" tags against (getBaseURL prefers ServiceURL
// over the request's real Host header). Getting either half wrong makes every
// AUTH attempt fail with a scheme/host mismatch, even though the challenge and
// signature are otherwise correct:
//   - Host: config.RelayURL is only set when the user configured a public
//     domain (e.g. the Mac relay feature); otherwise it's "" and this instance
//     is local-only, reachable at 127.0.0.1:<port>.
//   - Scheme: a configured public domain is always fronted by TLS (Cloudflare/
//     reverse proxy terminate it) regardless of this device's own setting, but
//     a bare local address reflects this device's actual HAVEN_ENABLE_TLS —
//     "1" on iOS (App Transport Security requires HTTPS even for localhost),
//     "0" on macOS/Android (plain HTTP locally, TLS only for a public domain).
func relayServiceURL(path string) string {
	host := config.RelayURL
	scheme := strings.TrimSuffix(getHTTPScheme(host), "://")
	if host == "" {
		host = fmt.Sprintf("127.0.0.1:%d", config.RelayPort)
		if hostGetenv("HAVEN_ENABLE_TLS") != "1" {
			scheme = "http"
		}
	}
	return scheme + "://" + host + path
}

// serviceURLFromHost (HAVEN_SERVICE_URL_FROM_HOST=1, set by the Linux box's
// havend when it has no fixed NV_RELAY_URL): the relay's NIP-42 URL is the
// name the client connected with (the box's front door keeps the Host), plus
// the mount path. One box is reached as its LAN IP, its hostname and its
// mesh address; a pinned 127.0.0.1 URL failed every owner AUTH through it.
func serviceURLFromHost(rl *khatru.Relay, path string) {
	if hostGetenv("HAVEN_SERVICE_URL_FROM_HOST") != "1" || config.RelayURL != "" {
		return
	}
	rl.ServiceURLFor = func(r *http.Request) string {
		scheme := "http"
		if r.TLS != nil {
			scheme = "https"
		}
		return scheme + "://" + r.Host + path
	}
}

// feedReadPolicy is /feed's read policy where no localhost bind protects it.
var feedReadPolicy []func(ctx context.Context, filter nostr.Filter) (bool, string)

func initRelays(ctx context.Context) error {
	// Re-create relay instances on each call so their internal HTTP muxes are fresh.
	// This prevents "pattern already registered" panics when the relay is restarted
	// in C-shared mode (e.g. after import completes).
	privateRelay = khatru.NewRelay()
	chatRelay = khatru.NewRelay()
	outboxRelay = khatru.NewRelay()
	inboxRelay = khatru.NewRelay()
	feedRelay = khatru.NewRelay()
	listsRelay = initListsRelay()
	// The owner's media file notes, mesh and this machine only (files_relay.go).
	filesRelay = initFilesRelay()

	// Serve NIP-77 negentropy so clients and other Haven instances can
	// set-reconcile against these relays instead of replaying whole windows.
	if config.NegentropyServeEnabled {
		privateRelay.Negentropy = true
		chatRelay.Negentropy = true
		outboxRelay.Negentropy = true
		inboxRelay.Negentropy = true
		feedRelay.Negentropy = true
	}

	if err := initDBs(); err != nil {
		return err
	}
	seedListHistory(ctx, outboxDB, listsDB)
	// Once: a media note for every blob already here (files_backfill.go).
	runsafe.Go("files-backfill", func() { backfillFileNotes(ctx) })

	initRelayLimits()

	privateRelay.Info.Name = config.PrivateRelayName
	privateRelay.Info.PubKey = nPubToPubkey("PRIVATE_RELAY_NPUB", config.PrivateRelayNpub)
	privateRelay.Info.Description = config.PrivateRelayDescription
	privateRelay.Info.Icon = config.PrivateRelayIcon
	privateRelay.Info.Version = config.RelayVersion
	privateRelay.Info.Software = config.RelaySoftware
	privateRelay.ServiceURL = relayServiceURL("/private")
	serviceURLFromHost(privateRelay, "/private")

	if !privateRelayLimits.AllowEmptyFilters {
		privateRelay.RejectFilter = append(privateRelay.RejectFilter, policies.NoEmptyFilters)
	}
	if !privateRelayLimits.AllowComplexFilters {
		privateRelay.RejectFilter = append(privateRelay.RejectFilter, policies.NoComplexFilters)
	}
	privateRelay.RejectFilter = append(privateRelay.RejectFilter, policies.MustAuth, MustBeWhitelistedToQuery)
	// COUNT has its own policy list in khatru; without this a stranger could
	// count private events. Only the read gate, not the filter-shape rules:
	// the apps count the whole store with an empty filter.
	privateRelay.RejectCountFilter = append(privateRelay.RejectCountFilter, policies.MustAuth, MustBeWhitelistedToQuery)

	privateRelay.RejectEvent = append(privateRelay.RejectEvent,
		policies.PreventTimestampsInTheFuture(maxFutureSkew),
		policies.RejectEventsWithBase64Media,
		privateReaderBypassEventRateLimiter(
			privateRelayLimits.EventIPLimiterTokensPerInterval,
			time.Minute*time.Duration(privateRelayLimits.EventIPLimiterInterval),
			privateRelayLimits.EventIPLimiterMaxTokens,
		),
		MustBePrivateReaderToPost,
		MustNotBeDeleted(privateDB),
	)

	privateRelay.RejectConnection = append(privateRelay.RejectConnection,
		bypassLocalhostConnectionLimiter(policies.ConnectionRateLimiter(
			privateRelayLimits.ConnectionRateLimiterTokensPerInterval,
			time.Minute*time.Duration(privateRelayLimits.ConnectionRateLimiterInterval),
			privateRelayLimits.ConnectionRateLimiterMaxTokens,
		)),
	)

	privateRelay.OnConnect = append(privateRelay.OnConnect, khatru.RequestAuth)

	privateRelay.StoreEvent = append(privateRelay.StoreEvent, privateDB.SaveEvent, func(ctx context.Context, event *nostr.Event) error {
		slog.Info("event stored")
		return nil
	})
	// Queries (plain and NIP-50 search) and counts; see search.go.
	enableSearch(privateRelay, privateDB)
	privateRelay.DeleteEvent = append(privateRelay.DeleteEvent, privateDB.DeleteEvent)
	privateRelay.OverwriteDeletionOutcome = append(privateRelay.OverwriteDeletionOutcome, OwnerCanDeleteAnyEvent)
	privateRelay.ReplaceEvent = append(privateRelay.ReplaceEvent, privateDB.ReplaceEvent)

	mux := privateRelay.Router()

	mux.HandleFunc("GET /private", func(w http.ResponseWriter, r *http.Request) {
		tmpl, err := loadPageTemplate("templates/index.html")
		if err != nil {
			renderFallbackPage(w, config.PrivateRelayName, config.PrivateRelayDescription, getWSScheme(config.RelayURL)+config.RelayURL+"/private")
			return
		}
		data := struct {
			RelayName        string
			RelayPubkey      string
			RelayDescription string
			RelayURL         string
		}{
			RelayName:        config.PrivateRelayName,
			RelayPubkey:      nPubToPubkey("PRIVATE_RELAY_NPUB", config.PrivateRelayNpub),
			RelayDescription: config.PrivateRelayDescription,
			RelayURL:         getWSScheme(config.RelayURL) + config.RelayURL + "/private",
		}
		if err := tmpl.Execute(w, data); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
		}
	})

	chatRelay.Info.Name = config.ChatRelayName
	chatRelay.Info.PubKey = nPubToPubkey("CHAT_RELAY_NPUB", config.ChatRelayNpub)
	chatRelay.Info.Description = config.ChatRelayDescription
	chatRelay.Info.Icon = config.ChatRelayIcon
	chatRelay.Info.Version = config.RelayVersion
	chatRelay.Info.Software = config.RelaySoftware
	chatRelay.ServiceURL = relayServiceURL("/chat")
	serviceURLFromHost(chatRelay, "/chat")

	if !chatRelayLimits.AllowEmptyFilters {
		chatRelay.RejectFilter = append(chatRelay.RejectFilter, policies.NoEmptyFilters)
	}
	if !chatRelayLimits.AllowComplexFilters {
		chatRelay.RejectFilter = append(chatRelay.RejectFilter, policies.NoComplexFilters)
	}
	chatRelay.RejectFilter = append(chatRelay.RejectFilter, policies.MustAuth, MustBeInWotToQuery, MustReadOnlyOwnChat)
	chatRelay.RejectCountFilter = append(chatRelay.RejectCountFilter, policies.MustAuth, MustBeInWotToQuery, MustReadOnlyOwnChat)

	chatRelay.RejectEvent = append(chatRelay.RejectEvent,
		policies.PreventTimestampsInTheFuture(maxFutureSkew),
		policies.RejectEventsWithBase64Media,
		whitelistBypassEventRateLimiter(
			chatRelayLimits.EventIPLimiterTokensPerInterval,
			time.Minute*time.Duration(chatRelayLimits.EventIPLimiterInterval),
			chatRelayLimits.EventIPLimiterMaxTokens,
		),
		MustNotBeBlacklistedToPost,
		MustBeInWotToPost,
		EventMustBeChatRelated,
		MustNotBeDeleted(chatDB),
	)

	chatRelay.RejectConnection = append(chatRelay.RejectConnection,
		bypassLocalhostConnectionLimiter(policies.ConnectionRateLimiter(
			chatRelayLimits.ConnectionRateLimiterTokensPerInterval,
			time.Minute*time.Duration(chatRelayLimits.ConnectionRateLimiterInterval),
			chatRelayLimits.ConnectionRateLimiterMaxTokens,
		)),
	)

	chatRelay.OnConnect = append(chatRelay.OnConnect, khatru.RequestAuth)

	chatRelay.StoreEvent = append(chatRelay.StoreEvent, chatDB.SaveEvent, func(ctx context.Context, event *nostr.Event) error {
		slog.Info("event stored")
		// Same gap as inboxRelay.StoreEvent above, for gift-wrapped DMs a client
		// publishes straight into /chat — see the comment there.
		// logInboxImport gated on c.notify, same reasoning as inboxRelay above.
		// Also gated on isNotifyableAge: this path has no age check at all
		// otherwise, and a client's bulk injection is exactly where a large
		// stuck backlog (e.g. one that only just started succeeding after an
		// unrelated bug fix) would light up the dot for every old item.
		if c := classifyInboxEvent(ctx, event); c.accept && c.notify && isNotifyableAge(event) {
			logInboxImport(event)
			boxNews.note(event, !isOwnKey(khatru.GetAuthed(ctx)), c.recipients)
			emitInboxNotify(event, c.recipients...)
		}
		return nil
	})
	// Queries (plain and NIP-50 search) and counts; see search.go.
	enableSearch(chatRelay, chatDB)
	chatRelay.DeleteEvent = append(chatRelay.DeleteEvent, chatDB.DeleteEvent)
	chatRelay.OverwriteDeletionOutcome = append(chatRelay.OverwriteDeletionOutcome, OwnerCanDeleteAnyEvent)
	chatRelay.ReplaceEvent = append(chatRelay.ReplaceEvent, chatDB.ReplaceEvent)

	mux = chatRelay.Router()

	mux.HandleFunc("GET /chat", func(w http.ResponseWriter, r *http.Request) {
		tmpl, err := loadPageTemplate("templates/index.html")
		if err != nil {
			renderFallbackPage(w, config.ChatRelayName, config.ChatRelayDescription, getWSScheme(config.RelayURL)+config.RelayURL+"/chat")
			return
		}
		data := struct {
			RelayName        string
			RelayPubkey      string
			RelayDescription string
			RelayURL         string
		}{
			RelayName:        config.ChatRelayName,
			RelayPubkey:      nPubToPubkey("CHAT_RELAY_NPUB", config.ChatRelayNpub),
			RelayDescription: config.ChatRelayDescription,
			RelayURL:         getWSScheme(config.RelayURL) + config.RelayURL + "/chat",
		}
		err = tmpl.Execute(w, data)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
		}
	})

	outboxRelay.Info.Name = config.OutboxRelayName
	outboxRelay.Info.PubKey = nPubToPubkey("OUTBOX_RELAY_NPUB", config.OutboxRelayNpub)
	outboxRelay.Info.Description = config.OutboxRelayDescription
	outboxRelay.Info.Icon = config.OutboxRelayIcon
	outboxRelay.Info.Version = config.RelayVersion
	outboxRelay.Info.Software = config.RelaySoftware
	outboxRelay.ServiceURL = relayServiceURL("")
	serviceURLFromHost(outboxRelay, "")
	pinMeshAuthURL(outboxRelay, "")

	outboxRelay.RejectEvent = append(outboxRelay.RejectEvent,
		policies.PreventTimestampsInTheFuture(maxFutureSkew),
		meshOwnerEventsOnly,
		policies.RejectEventsWithBase64Media,
		whitelistBypassEventRateLimiter(
			outboxRelayLimits.EventIPLimiterTokensPerInterval,
			time.Minute*time.Duration(outboxRelayLimits.EventIPLimiterInterval),
			outboxRelayLimits.EventIPLimiterMaxTokens,
		),
		MustBeWhitelistedToPost,
		MustNotBeDeleted(outboxDB),
	)

	outboxRelay.RejectConnection = append(outboxRelay.RejectConnection,
		meshAwareConnectionLimiter(policies.ConnectionRateLimiter(
			outboxRelayLimits.ConnectionRateLimiterTokensPerInterval,
			time.Minute*time.Duration(outboxRelayLimits.ConnectionRateLimiterInterval),
			outboxRelayLimits.ConnectionRateLimiterMaxTokens,
		)),
	)

	relayCtx := ctx
	neverConnect.open(ctx, fs, neverConnectFile)
	outboxRelay.OnEventSaved = append(outboxRelay.OnEventSaved, neverConnect.noteSaved)
	neverConnect.start() // before anything asks for a sign-in
	blastQ := openBlastQueue(blastPendingFile)
	blastQ.local = outboxDB
	runsafe.Go("blast-retry", func() { retryPendingBlasts(relayCtx, blastQ) })
	// Only what the store now holds, and nothing a stranger sent over the
	// mesh door (mesh_safety.go). The relay's context, not the connection's:
	// a sender that hangs up right after OK must not cut the blast.
	meshBlobs.reset()
	sendBlast, _ := newBlastSender(relayCtx, blastQ)
	publishForMeKeep = blastQ.keepForPublish
	wireOutboxWrites(outboxRelay, outboxDB, sendBlast)
	wireOutboxReads(outboxRelay, outboxDB, outboxRelayLimits)
	outboxRelay.DeleteEvent = append(outboxRelay.DeleteEvent, outboxDB.DeleteEvent)
	outboxRelay.OverwriteDeletionOutcome = append(outboxRelay.OverwriteDeletionOutcome, OwnerCanDeleteAnyEvent)

	mux = outboxRelay.Router()

	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")

		tmpl, err := loadPageTemplate("templates/feed.html")
		if err != nil {
			renderFallbackPage(w, config.OutboxRelayName, config.OutboxRelayDescription, getWSScheme(config.RelayURL)+config.RelayURL)
			return
		}

		notes := fetchRecentNotes(r.Context(), 20)

		data := FeedPageData{
			RelayName:        config.OutboxRelayName,
			RelayPubkey:      nPubToPubkey("OUTBOX_RELAY_NPUB", config.OutboxRelayNpub),
			RelayDescription: config.OutboxRelayDescription,
			RelayURL:         getWSScheme(config.RelayURL) + config.RelayURL,
			Notes:            notes,
		}

		if err := tmpl.Execute(w, data); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
		}
	})

	// A write cut off by a kill leaves `<sha>.tmp` behind; it is never served
	// (load_blob.go), and an old one is cleared here.
	sweepStaleBlobTemps(time.Now())
	// Built copies past their 24 h: now, and hourly while the engine runs (copyv2_sweeper.go).
	startCopySweeper(relayCtx)
	blossomServer = blossom.New(outboxRelay, getHTTPScheme(config.RelayURL)+config.RelayURL)
	// A paired device's upload or delete is filed under the owner (mesh_devices.go).
	blossomServer.Store = meshOwnerIndex{blossom.EventStoreBlobIndexWrapper{Store: blossomDB, ServiceURL: blossomServer.ServiceURL}}
	// Uploads and mirrors stream to a temp file and are renamed into place
	// (blob_spool.go): an interrupted write never leaves a truncated blob at
	// the hash-named path, and a blob is never held whole in memory.
	wireBlobReceive(blossomServer)
	blossomServer.LoadBlob = append(blossomServer.LoadBlob, loadBlob)
	// Over the mesh, only blobs a public note names (mesh_safety.go).
	guardMeshBlobs(blossomServer)
	// On the relay port, /list and HEAD of unposted blobs only to the owner's app or signed auth (relay_blob_gate.go).
	guardRelayBlobs(blossomServer)
	guardDeleteServer(blossomServer)
	// Last: notes the signed delete for the delete list (copyv2_deletes.go).
	blossomServer.RejectDelete = append(blossomServer.RejectDelete, noteCopyDeleteAuth)
	blossomServer.DeleteBlob = append(blossomServer.DeleteBlob, func(ctx context.Context, sha256 string, ext string) error {
		slog.Debug("deleting blob", "sha256", sha256, "ext", ext)
		if err := deleteBlobFiles(sha256); err != nil {
			return err
		}
		// Every open Media tab drops the tile (files_relay.go).
		filesBlobGone(ctx, sha256)
		// The owner's other devices drop it too, at their next catch-up.
		keepOwnCopyDelete(sha256)
		return nil
	})
	blossomServer.RejectUpload = append(blossomServer.RejectUpload, func(ctx context.Context, event *nostr.Event, size int, ext string) (bool, string, int) {
		if _, ok := whitelist()[event.PubKey]; ok {
			return false, ext, size
		}
		if isMeshDeviceAuth(ctx, event) {
			return false, ext, size
		}

		return true, "only media signed by whitelisted pubkeys are allowed", 403
	})
	migrateBlossomMetadata(ctx, blossomServer)

	inboxRelay.Info.Name = config.InboxRelayName
	inboxRelay.Info.PubKey = nPubToPubkey("INBOX_RELAY_NPUB", config.InboxRelayNpub)
	inboxRelay.Info.Description = config.InboxRelayDescription
	inboxRelay.Info.Icon = config.InboxRelayIcon
	inboxRelay.Info.Version = config.RelayVersion
	inboxRelay.Info.Software = config.RelaySoftware
	inboxRelay.ServiceURL = relayServiceURL("/inbox")
	serviceURLFromHost(inboxRelay, "/inbox")
	pinMeshAuthURL(inboxRelay, "/inbox")
	// Over the mesh: never read (incoming DMs only, mesh_door_relays.go).
	inboxRelay.RejectFilter = append(inboxRelay.RejectFilter, meshInboxNoReads)

	if !inboxRelayLimits.AllowEmptyFilters {
		inboxRelay.RejectFilter = append(inboxRelay.RejectFilter, policies.NoEmptyFilters)
	}
	if !inboxRelayLimits.AllowComplexFilters {
		inboxRelay.RejectFilter = append(inboxRelay.RejectFilter, policies.NoComplexFilters)
	}

	inboxRelay.RejectEvent = append(inboxRelay.RejectEvent,
		policies.PreventTimestampsInTheFuture(maxFutureSkew),
		policies.RejectEventsWithBase64Media,
		whitelistBypassEventRateLimiter(
			inboxRelayLimits.EventIPLimiterTokensPerInterval,
			time.Minute*time.Duration(inboxRelayLimits.EventIPLimiterInterval),
			inboxRelayLimits.EventIPLimiterMaxTokens,
		),
		OnlyGiftWrappedDMs,
		meshInboxGiftWrapOnly,
		MustNotBeBlacklistedToPost,
		MustBeInWotToPost,
		MustTagWhitelistedPubKey,
		MustNotBeDeleted(inboxDB),
	)

	inboxRelay.RejectConnection = append(inboxRelay.RejectConnection,
		bypassLocalhostConnectionLimiter(policies.ConnectionRateLimiter(
			inboxRelayLimits.ConnectionRateLimiterTokensPerInterval,
			time.Minute*time.Duration(inboxRelayLimits.ConnectionRateLimiterInterval),
			inboxRelayLimits.ConnectionRateLimiterMaxTokens,
		)),
	)

	inboxRelay.StoreEvent = append(inboxRelay.StoreEvent, inboxDB.SaveEvent, func(ctx context.Context, event *nostr.Event) error {
		slog.Info("event stored")
		// Only reached for a genuinely new event — inboxDB.SaveEvent (registered
		// above) returns eventstore.ErrDupEvent for anything already stored, which
		// khatru treats as a short-circuit and never calls this handler. So this is
		// safe to notify from without re-checking for duplicates.
		//
		// This is the only path a direct client publish to /inbox takes — e.g. an
		// app injecting events it fetched elsewhere, which bypasses
		// the live-subscription/negentropy paths (processInboxEvent, inboxNegStore)
		// entirely. Without this, events that only ever reach the phone this way
		// were stored silently: no 🔔NOTIFY marker, no "in your inbox" line for the
		// relay-activity red dot.
		//
		// logInboxImport is gated on c.notify (not just c.accept) so self-tagged
		// events (e.g. replying to your own note) don't light up the red dot —
		// they're still imported, just not "activity from someone else". Also
		// gated on isNotifyableAge: this path had no age check at all otherwise,
		// and a client's bulk injection is exactly where a large stuck
		// backlog (e.g. one that only just started succeeding after an
		// unrelated bug fix, such as the NIP-42 AUTH fix for /private and /chat)
		// would light up the dot and play a sound for every old item, reading
		// as constant noise for events that aren't actually news.
		if c := classifyInboxEvent(ctx, event); c.accept && c.notify && isNotifyableAge(event) {
			logInboxImport(event)
			boxNews.note(event, !isOwnKey(khatru.GetAuthed(ctx)), c.recipients)
			emitInboxNotify(event, c.recipients...)
		}
		return nil
	})
	// Queries (plain and NIP-50 search) and counts; see search.go.
	wireInboxReads(inboxRelay, inboxDB)
	// The mesh door serves /inbox too (mesh_door_relays.go): gift wraps in, no reads, mesh caps.
	wireMeshReadCaps(inboxRelay)
	inboxRelay.DeleteEvent = append(inboxRelay.DeleteEvent, inboxDB.DeleteEvent)
	inboxRelay.OverwriteDeletionOutcome = append(inboxRelay.OverwriteDeletionOutcome, OwnerCanDeleteAnyEvent)
	inboxRelay.ReplaceEvent = append(inboxRelay.ReplaceEvent, inboxDB.ReplaceEvent)

	mux = inboxRelay.Router()

	mux.HandleFunc("GET /inbox", func(w http.ResponseWriter, r *http.Request) {
		tmpl, err := loadPageTemplate("templates/index.html")
		if err != nil {
			renderFallbackPage(w, config.InboxRelayName, config.InboxRelayDescription, getWSScheme(config.RelayURL)+config.RelayURL+"/inbox")
			return
		}
		data := struct {
			RelayName        string
			RelayPubkey      string
			RelayDescription string
			RelayURL         string
		}{
			RelayName:        config.InboxRelayName,
			RelayPubkey:      nPubToPubkey("INBOX_RELAY_NPUB", config.InboxRelayNpub),
			RelayDescription: config.InboxRelayDescription,
			RelayURL:         getWSScheme(config.RelayURL) + config.RelayURL + "/inbox",
		}
		if err := tmpl.Execute(w, data); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
		}
	})

	// ── Feed cache relay (/feed) ─────────────────────────────────────────
	// Local-first store of follows' recent notes, filled by feedsync.go.
	// Read-open on localhost; writes restricted to feed note kinds so client
	// apps may inject live feed events they receive over their own sockets.
	feedRelay.Info.Name = config.OutboxRelayName + " feed cache"
	feedRelay.Info.Description = "local cache of your follows' recent notes"
	feedRelay.Info.Version = config.RelayVersion
	feedRelay.Info.Software = config.RelaySoftware
	feedRelay.ServiceURL = relayServiceURL("/feed")
	serviceURLFromHost(feedRelay, "/feed")

	// Reuse the outbox limiter numbers: the feed route is localhost-facing,
	// and localhost connections bypass the connection limiter anyway.
	feedRelay.RejectEvent = append(feedRelay.RejectEvent, feedWriteRules(feedDB)...)

	feedRelay.RejectConnection = append(feedRelay.RejectConnection,
		bypassLocalhostConnectionLimiter(policies.ConnectionRateLimiter(
			outboxRelayLimits.ConnectionRateLimiterTokensPerInterval,
			time.Minute*time.Duration(outboxRelayLimits.ConnectionRateLimiterInterval),
			outboxRelayLimits.ConnectionRateLimiterMaxTokens,
		)),
	)

	// LAN peers sign in; builds add theirs (browser: wasm_entry.go).
	wireFeedReadPolicy(feedRelay) // REQ and COUNT (relay_read_gates.go)

	feedRelay.StoreEvent = append(feedRelay.StoreEvent, feedDB.SaveEvent)
	// Queries (plain and NIP-50 search) and counts; see search.go.
	enableSearch(feedRelay, feedDB)
	feedRelay.DeleteEvent = append(feedRelay.DeleteEvent, feedDB.DeleteEvent)
	feedRelay.ReplaceEvent = append(feedRelay.ReplaceEvent, feedDB.ReplaceEvent)

	feedRelay.Router().HandleFunc("GET /feed", func(w http.ResponseWriter, r *http.Request) {
		renderFallbackPage(w, feedRelay.Info.Name, feedRelay.Info.Description, getWSScheme(config.RelayURL)+config.RelayURL+"/feed")
	})

	// Everyone's relay lists (10002/10050) on /feed (routes_lists.go).
	wireRelayDirectory(feedRelay, outboxRelay)

	return nil
}

// Shared helper functions used by both main.go and cshared.go

var blossomBlobPathRe = regexp.MustCompile(`^/([a-fA-F0-9]{64})(?:\.([a-zA-Z0-9]+))?$`)

// Go's mime package only knows these from OS mime.types files, which don't
// exist inside the iOS/Android app sandboxes — so map media extensions explicitly.
var blossomExtTypes = map[string]string{
	"mov":  "video/quicktime",
	"mp4":  "video/mp4",
	"m4v":  "video/mp4",
	"webm": "video/webm",
	"mp3":  "audio/mpeg",
	"m4a":  "audio/mp4",
	"wav":  "audio/wav",
	"gif":  "image/gif",
	"jpg":  "image/jpeg",
	"jpeg": "image/jpeg",
	"png":  "image/png",
	"webp": "image/webp",
	"avif": "image/avif",
}

// meshBlobHandler is all a FIPS mesh peer gets: GET or HEAD of one blob.
// Mesh connections arrive from 127.0.0.1, so the full mux would treat every
// peer as the owner's own app (no auth on /feed, no connection limit, the
// owner's rate bucket). NIP-F1: a mesh peer is an unknown remote client.
func meshBlobHandler(w http.ResponseWriter, r *http.Request) {
	if (r.Method != http.MethodGet && r.Method != http.MethodHead) ||
		!blossomBlobPathRe.MatchString(r.URL.Path) {
		http.NotFound(w, r)
		return
	}
	// HEAD answers from the index alone, so it gets GET's mesh rules here, and
	// the same 404 as a blob that is not here: no yes/no oracle (mesh_head.go).
	if r.Method == http.MethodHead && isMeshRequest(r) {
		sha := strings.ToLower(blossomBlobPathRe.FindStringSubmatch(r.URL.Path)[1])
		if !meshHeadAllowed(r, sha) {
			w.Header().Add("X-Reason", "file not found")
			w.WriteHeader(http.StatusNotFound)
			return
		}
	}
	// khatru picks websocket, NIP-11 and NIP-86 by header before looking at
	// the path, so a blob path alone does not keep a peer off the relay.
	r.Header.Del("Upgrade")
	r.Header.Del("Accept")
	r.Header.Del("Content-Type")
	dynamicRelayHandler(w, r)
}

func dynamicRelayHandler(w http.ResponseWriter, r *http.Request) {
	// A Blossom request signed by a paired device's mesh key (mesh_devices.go).
	// A 401/403 on a vault with its set says so (mesh_devices_signal.go).
	w = withMeshDevicesSignal(w, r)
	r, code, why := withMeshDeviceAuth(r)
	if code != 0 {
		http.Error(w, why, code)
		return
	}
	r, ok := relayBlobGate(w, r)
	if !ok {
		return
	}
	var relay *khatru.Relay
	relayType := r.URL.Path

	switch relayType {
	case "/private":
		relay = privateRelay
	case "/chat":
		relay = chatRelay
	case "/inbox":
		relay = inboxRelay
	case "/feed":
		relay = feedRelay
	case "/lists":
		relay = listsRelay
	case filesPath:
		relay = filesRelay
	case "":
		relay = outboxRelay
	default:
		relay = outboxRelay
	}

	// Blob requests: pre-set the Content-Type so http.ServeContent doesn't
	// fall back to sniffing (which reports MOV/MP4 as application/octet-stream).
	if r.Method == http.MethodGet || r.Method == http.MethodHead {
		if m := blossomBlobPathRe.FindStringSubmatch(r.URL.Path); m != nil {
			if ct := blossomContentType(m[1], m[2]); ct != "" {
				w.Header().Set("Content-Type", ct)
			}
			// Browsers must not second-guess it into a page either.
			w.Header().Set("X-Content-Type-Options", "nosniff")
		}
	}

	normalizeNostrAuthHeader(r)
	serveWithForward(w, r, relay)
}

func getLogLevelFromConfig() slog.Level {
	switch config.LogLevel {
	case "DEBUG":
		return slog.LevelDebug
	case "INFO":
		return slog.LevelInfo
	case "WARN":
		return slog.LevelWarn
	case "ERROR":
		return slog.LevelError
	default:
		return slog.LevelInfo // Default level
	}
}
