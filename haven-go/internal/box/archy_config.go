package box

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

// Archy mode (NV_MODE=archy): the box as an app on an Archipelago node. That
// node's FIPS is the only one, so there is no nv-mesh, no web app and no box
// API here; every caller arrives from the node's app gate and is a stranger
// until a paired device signs (haven-go archy.go). Contract:
// haven-go/ARCHY_CONTRACT.md.

// MinArchyCode is the shortest NV_SETUP_CODE Archy mode takes. The setup page
// can't tell one visitor from another, so it never locks anyone out after
// wrong codes (a stranger could lock out the owner); the code must be beyond
// guessing instead.
const MinArchyCode = 32

// applyArchy turns c into an Archy box. The owner is only ever box/owner:
// NV_OWNER may repeat it, never set or change it.
func (c *Config) applyArchy(getenv func(string) string) error {
	c.Archy = true
	c.WebDir, c.RelayURL, c.MoveRoot = "", "", ""
	c.MeshNpubFile = filepath.Join(c.BoxDir(), "vault-id")
	c.MeshDevicesFile = filepath.Join(c.BoxDir(), "archy-devices.json")

	raw := strings.TrimSpace(getenv("NV_PUBLIC_PORT"))
	if raw == "" {
		return errors.New("NV_PUBLIC_PORT is not set: Archy mode needs the port the node gives this app")
	}
	var err error
	if c.PublicPort, err = port(raw, 0, "NV_PUBLIC_PORT"); err != nil {
		return err
	}
	if v := strings.TrimSpace(getenv("NV_ARCHY_NODE_NPUB")); v != "" {
		if _, c.ArchyNode, err = ParseOwner(v); err != nil {
			return errors.New("NV_ARCHY_NODE_NPUB is not an npub")
		}
	}
	c.SetupCode = strings.TrimSpace(getenv("NV_SETUP_CODE"))
	if len(c.SetupCode) < MinArchyCode {
		return fmt.Errorf("NV_SETUP_CODE must be at least %d characters in Archy mode", MinArchyCode)
	}

	saved, err := os.ReadFile(c.OwnerFile())
	switch {
	case err == nil:
		if c.OwnerHex, c.OwnerNpub, err = ParseOwner(string(saved)); err != nil {
			return fmt.Errorf("%s: %v", c.OwnerFile(), err)
		}
	case !errors.Is(err, fs.ErrNotExist):
		return fmt.Errorf("reading %s: %v", c.OwnerFile(), err)
	}
	if env := strings.TrimSpace(getenv("NV_OWNER")); env != "" {
		hexKey, _, err := ParseOwner(env)
		if err != nil {
			return err
		}
		if c.OwnerHex == "" {
			return errors.New("NV_OWNER is set, but in Archy mode the owner is chosen on the setup page: remove NV_OWNER")
		}
		if hexKey != c.OwnerHex {
			return errors.New("NV_OWNER is not this vault's owner, and the owner can't be changed: remove NV_OWNER")
		}
	}
	return nil
}

// archyEngineEnv is what differs in the engine's environment.
func archyEngineEnv(env map[string]string) {
	env["HAVEN_ARCHY"] = "1"
	// No mesh door, no name from the Host header, no client named by a proxy.
	delete(env, "HAVEN_MESH_PLAIN_PORT")
	delete(env, "HAVEN_SERVICE_URL_FROM_HOST")
	delete(env, "HAVEN_BEHIND_PROXY")
}
