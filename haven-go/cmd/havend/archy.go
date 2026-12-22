package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"github.com/barrydeen/haven/internal/box"
)

// runArchy is havend with NV_MODE=archy, on ln: the setup page from the first
// start, and the vault engine once there is an owner. No nv-mesh, no web app,
// no box API, no engine control socket (haven-go/ARCHY_CONTRACT.md).
func runArchy(ctx context.Context, cfg box.Config, ln net.Listener) error {
	defer ln.Close()
	if err := box.CheckWritable(cfg.BoxDir()); err != nil {
		return fmt.Errorf("the data folder can't be written: %w", err)
	}
	vaultNpub, vaultHex, err := box.LoadVaultID(cfg.MeshNpubFile)
	if err != nil {
		return fmt.Errorf("vault ID: %w", err)
	}
	devices := &box.ArchyDevices{
		VaultNpub: vaultNpub, VaultHex: vaultHex,
		Paired: &box.PairedSet{Path: filepath.Join(cfg.BoxDir(), "paired-devices.json")},
		Engine: &box.EngineDevices{
			Mesh: box.MeshID{NpubFile: cfg.MeshNpubFile},
			From: cfg.MeshDevicesFile,
			To:   filepath.Join(cfg.BoxDir(), "engine-mesh-devices.json"),
		},
		Now: time.Now,
	}
	// Before the engine starts: it must not run on an older set.
	if err := devices.Publish(); err != nil {
		return fmt.Errorf("paired devices: %w", err)
	}

	engine := &box.Engine{
		Bin: cfg.EngineBin,
		Env: func(dir string) []string {
			return append(box.EngineEnvList(cfg, dir, os.Getenv), "HAVEN_MESH_DEVICES_FILE="+devices.Engine.To)
		},
		Prepare: func(dir string) error { return box.WriteEngineFiles(cfg, dir) },
	}
	defer engine.Stop()
	health := &box.EngineHealth{Port: cfg.EnginePort, Now: time.Now}
	errc := make(chan error, 2)
	start := func() {
		if err := engine.Start(ctx, box.LoadVaultDir(cfg.BoxDir(), cfg.DefaultVaultDir())); err != nil {
			errc <- fmt.Errorf("starting the vault engine: %w", err)
			return
		}
		go health.Run(ctx)
	}
	setup := &box.ArchySetup{
		Code: cfg.SetupCode, OwnerFile: cfg.OwnerFile(), NodeFile: filepath.Join(cfg.BoxDir(), "archy-node"),
		NodeGuess: cfg.ArchyNode, Port: cfg.PublicPort, Devices: devices, Now: time.Now,
		// The one claim. The engine has not started, so nothing reads cfg yet.
		Claimed: func(hexKey, npub string) {
			cfg.OwnerHex, cfg.OwnerNpub = hexKey, npub
			start()
		},
	}
	if cfg.OwnerHex != "" {
		setup.SetOwner(cfg.OwnerHex, cfg.OwnerNpub)
		start()
	}
	go devices.Run(ctx, 5*time.Second)

	front := &box.ArchyFront{Setup: setup, Devices: devices, Engine: box.EngineProxy(cfg.EnginePort), Health: health}
	srv := front.Server()
	owner := cfg.OwnerNpub
	if owner == "" {
		owner = "(none yet: open the setup page)"
	}
	log.Printf("havend %s: Archy mode, owner %s, vault ID %s, listening on %s", cfg.Version, owner, vaultNpub, ln.Addr())
	go func() { errc <- srv.Serve(ln) }()
	select {
	case err := <-errc:
		srv.Close()
		return err
	case <-ctx.Done():
	}
	log.Println("havend: stopping")
	shutCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutCtx); err != nil && !errors.Is(err, context.DeadlineExceeded) && !errors.Is(err, http.ErrServerClosed) {
		log.Printf("havend: shutdown: %v", err)
	}
	return nil
}
