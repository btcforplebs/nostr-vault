package box

import (
	"hash/crc32"
	"os"
	"slices"
	"strings"
	"testing"

	"github.com/tyler-smith/go-bip39/wordlists"
)

// The terminal's words are the ones the phones show: the shared fixture's
// list (its CRC32 is in docs/MESH_PAIRING_CONTRACT.md).
func TestPairWordsAreThePhonesWords(t *testing.T) {
	b, err := os.ReadFile("../../../HavenApp/MediaLogicTests/Tests/MediaLogicTests/Fixtures/MeshPairing/words.txt")
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(strings.Fields(string(b)), wordlists.English) {
		t.Fatal("the lists differ")
	}
	if sum := crc32.ChecksumIEEE([]byte(strings.Join(wordlists.English, "\n") + "\n")); sum != 0xc1dbd296 {
		t.Fatalf("crc32 %08x", sum)
	}
	if got := PairWords([]int{0, 1, 2046, 2047}); !slices.Equal(got, []string{"abandon", "ability", "zone", "zoo"}) {
		t.Fatal(got)
	}
	for _, bad := range [][]int{nil, {1, 2, 3}, {1, 2, 3, 2048}, {-1, 2, 3, 4}, {1, 2, 3, 4, 5}} {
		if PairWords(bad) != nil {
			t.Errorf("words for %v", bad)
		}
	}
}
