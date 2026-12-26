//go:build !cshared && !(js && wasm)

package main

import (
	"context"
	"flag"
	"fmt"
	"io"
	"log"
	"log/slog"
	"net"
	"net/http"
	"os"
	"strconv"
	"time"

	"github.com/nbd-wtf/go-nostr"

	"github.com/barrydeen/haven/pkg/runsafe"
	"github.com/barrydeen/haven/pkg/wot"
)

func main() {
	if isCShared() {
		return
	}
	config = loadConfig()
	behindProxy = hostGetenv("HAVEN_BEHIND_PROXY") == "1"
	archyMode = hostGetenv("HAVEN_ARCHY") == "1"
	nostr.InfoLogger = log.New(io.Discard, "", 0)
	slog.SetLogLoggerLevel(getLogLevelFromConfig())
	green := "\033[32m"
	reset := "\033[0m"
	fmt.Println(green + art + reset)

	mainCtx, cancel := context.WithCancel(context.Background())
	defer cancel()

	fs = newRootFs()
	if err := fs.MkdirAll(config.BlossomPath, 0755); err != nil {
		log.Fatal("🚫 error creating blossom path:", err)
	}

	pool = nostr.NewSimplePool(mainCtx,
		nostr.WithPenaltyBox(),
		poolDialGate(),
		poolDialSucceeded(),
		enginePoolRelayOptions(),
	)

	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "backup":
			runBackup(mainCtx)
			return
		case "restore":
			runRestore(mainCtx)
			return
		case "import":
			if !ensureImportRelays() {
				log.Fatal("🚫 Import aborted: could not connect to any seed relays")
			}
			runImport(mainCtx)
			return
		case "help":
			printHelp()
			return
		}

		if os.Args[1] == "-h" || os.Args[1] == "--help" {
			printHelp()
			return
		}
	}

	flag.Parse()

	log.Println("🚀 HAVEN", config.RelayVersion, "is booting up")
	defer log.Println("🔌 HAVEN is shutting down")
	defer CloseDBs()
	log.Println("👥 Number of whitelisted pubkeys:", len(whitelist()))
	log.Println("🚷 Number of blacklisted pubkeys:", len(config.BlacklistedPubKeys))

	if !ensureImportRelays() {
		log.Println("⚠️ No seed relays reachable — starting relay without inbox subscription")
	}
	wotModel := newWotModel(
		pool,
		whitelist(),
		importSeedRelays(),
		config.WotDepth,
		config.WotMinimumFollowers,
		config.WotFetchTimeoutSeconds,
		config.WotCachePath,
		config.WotCacheTTLMinutes,
	)
	wotModel.LocalFollowLists = ownerFollowLists

	if err := initRelays(mainCtx); err != nil {
		log.Fatal("🚫 error initializing databases/relays:", err)
	}
	startBoxNewsFromEnv() // when something new came, for the box's tray (box_news.go)
	runsafe.Go("background-setup", func() {
		// Try to load from cache first - instant startup
		// Only run full network rebuild if cache is missing or expired
		cacheLoaded, cacheAgeMinutes := wotModel.LoadFromCache()
		gate := wot.NewCycle()
		if cacheLoaded {
			wot.MarkReady(gate, wotModel)
			log.Println("  ✓ Web of Trust loaded from cache, skipping rebuild")

			// See the identical check in cshared.go for why this is needed in
			// addition to the wot.PeriodicRefresh ticker spawned below.
			if time.Duration(cacheAgeMinutes)*time.Minute >= config.WotRefreshInterval || wotModel.MissingFiles() {
				log.Println("  🔄 WoT cache is due for a refresh, updating in the background")
				runsafe.Go("wot.Refresh.stale", func() { wotModel.Refresh(mainCtx) })
			}
		} else {
			runsafe.Go("wot.Initialize", func() { wot.Initialize(mainCtx, wotModel, gate) })
			log.Println("  ✓ Web of Trust initializing from network")
		}

		runsafe.Go("subscribeInboxAndChat", func() { subscribeInboxAndChat(mainCtx) })
		runsafe.Go("followerLedger", func() { runFollowerLedger(mainCtx) })
		runsafe.Go("syncFeed", func() { syncFeed(mainCtx) })
		runsafe.Go("ingestPopularEngagement", func() { ingestPopularEngagement(mainCtx) })
		runsafe.Go("periodicCloudBackups", func() { startPeriodicCloudBackups(mainCtx) })
		runsafe.Go("wot.PeriodicRefresh", func() { wot.PeriodicRefresh(mainCtx, config.WotRefreshInterval) })
		runsafe.Go("trustRank", func() { runTrustRank(mainCtx, pool, false) })
		runsafe.Go("distantPosts", func() { runDistantPosts(mainCtx, pool, false) })
		// havend as B: a first copy (or its resume) asked for at start.
		startCopyFromEnv(mainCtx, hostGetenv, runsafe.Go)
		// havend: Auto-Mirror and Copy to servers (auto_mirror.go, media_copy_job.go).
		startMediaJobs(mainCtx, runsafe.Go)
		runsafe.Go("wot.RefreshWhileEmpty", func() { wot.RefreshWhileEmpty(mainCtx, wot.EmptyGraphRefreshInterval, ownerFollowListStamp) })
		runsafe.Go("wot.RefreshOnFollowListChange", func() { wot.RefreshOnFollowListChange(mainCtx, wot.FollowListCheckInterval, ownerFollowListAt) })
	})

	if archyMode {
		// Archy mode replaces every handler and door below (archy.go).
		log.Fatal("🚫 error starting server:", serveArchy(mainCtx))
	}

	http.Handle("/static/", http.StripPrefix("/static/", http.FileServer(http.Dir("templates/static"))))
	// The mesh vault copy (copyv2_server.go): on the handler the own devices
	// reach, never on the door.
	http.Handle("/copy/v2/", copyV2)

	// All Blossom endpoints (PUT /upload, GET /<sha256>, DELETE /<sha256>, etc.)
	// are handled by the khatru/blossom server mounted on outboxRelay in init.go.
	// We just need to route everything through dynamicRelayHandler and add CORS headers.
	http.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Methods", "GET, HEAD, PUT, DELETE, OPTIONS")
		w.Header().Set("Access-Control-Allow-Headers", "*")

		if r.Method == "OPTIONS" {
			w.WriteHeader(http.StatusOK)
			return
		}

		proxyAware(dynamicRelayHandler)(w, r)
	})

	// The Linux box: nv-mesh sends strangers to this loopback door. Without
	// it they get nothing (closed), so the vault itself still starts.
	if _, err := startMeshDoorFromEnv(); err != nil {
		log.Printf("🚫 mesh door not open: %v", err)
	}
	// And the box's paired devices, which the apps pass in with
	// SetMeshDevicesC (mesh_devices_file.go).
	startMeshDevicesFile(mainCtx)
	// havend's control socket: first copies and catch-ups from the box's
	// side (copyv2_box.go).
	if err := startBoxControlFromEnv(mainCtx, runsafe.Go); err != nil {
		log.Printf("🚫 box control not open: %v", err)
	}
	// And the jobs the box asks for: imports, trust, block list (box_jobs.go).
	startBoxJobs(mainCtx, runsafe.Go)

	addr := net.JoinHostPort(config.RelayBindAddress, strconv.Itoa(config.RelayPort))

	log.Printf("🔗 listening at %s", addr)
	if err := http.ListenAndServe(addr, nil); err != nil {
		log.Fatal("🚫 error starting server:", err)
	}
}

func printHelp() {
	fmt.Println("haven is a personal nostr relay.")
	fmt.Println()
	fmt.Println("usage: haven [command]")
	fmt.Println()
	fmt.Println("commands:")
	fmt.Println("  backup  - backup the database")
	fmt.Println("  restore - restore the database")
	fmt.Println("  import  - import notes from seed relays")
	fmt.Println("  help    - show this help message")
	fmt.Println()
	fmt.Println("if no command is provided, the relay starts by default.")
	fmt.Println()
	fmt.Println("run 'haven [command] --help' for more information on a command.")
}
