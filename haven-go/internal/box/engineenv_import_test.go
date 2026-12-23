package box

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

// A new vault asks primal and btcforplebs for old notes, never damus or
// nostr-pub.wellorder.net (Logen 2026-12-22). A list already saved is the
// owner's: a later start leaves it byte for byte.
func TestImportSeedRelaysNewVaultAndSavedList(t *testing.T) {
	ownerHex, owner := testNpub(t)
	c := Config{DataDir: t.TempDir(), OwnerHex: ownerHex, OwnerNpub: owner}
	vault := c.DefaultVaultDir()
	path := filepath.Join(vault, "relays_import.json")

	if err := WriteEngineFiles(c, vault); err != nil {
		t.Fatal(err)
	}
	if got, want := readList(t, path), []string{"wss://relay.primal.net", "wss://relay.btcforplebs.com"}; !slices.Equal(got, want) {
		t.Fatalf("new vault's relays_import.json = %v, want %v", got, want)
	}

	// What boxes installed before this change have on disk.
	saved := `["wss://relay.primal.net","wss://relay.damus.io","wss://relay.btcforplebs.com","wss://nostr-pub.wellorder.net"]`
	if err := os.WriteFile(path, []byte(saved), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := WriteEngineFiles(c, vault); err != nil {
		t.Fatal(err)
	}
	if b, err := os.ReadFile(path); err != nil || string(b) != saved {
		t.Fatalf("saved relays_import.json changed to %s (%v)", b, err)
	}
}
