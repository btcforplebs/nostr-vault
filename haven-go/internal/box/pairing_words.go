package box

import "github.com/tyler-smith/go-bip39/wordlists"

// PairWords are the check words for PairStatus.Words, from the BIP-39
// English list the phones use (docs/MESH_PAIRING_CONTRACT.md §5). Nil when
// they are not 4 places in the list: with no words there is nothing to
// check, so no confirm.
func PairWords(indexes []int) []string {
	if len(indexes) != 4 {
		return nil
	}
	out := make([]string, 0, 4)
	for _, i := range indexes {
		if i < 0 || i >= len(wordlists.English) {
			return nil
		}
		out = append(out, wordlists.English[i])
	}
	return out
}
