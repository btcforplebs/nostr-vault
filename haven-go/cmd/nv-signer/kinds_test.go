package main

import (
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"

	"github.com/nbd-wtf/go-nostr"
)

const hash = "b1674191a88ec5cdd733e4240a81803105dc412d6c6708d53ab94fc248f4f553"

// Every kind the web app signs with the account, as its code builds it, and
// what the signer does with it. A list or a wallet is asked about the
// first time only.
func TestEveryKindTheWebAppSigns(t *testing.T) {
	b := newBench(t)
	other := somePubkey(t)
	soon := []string{"expiration", strconv.FormatInt(b.at.Unix()+3600, 10)}
	note, like := b.phoneEvent(1, "hello"), b.phoneEvent(7, "+")
	b.deleted = []nostr.Event{note, like}
	wallet := b.do(map[string]any{"op": "encrypt", "pubkey": b.pubkey, "peer": b.pubkey, "scheme": "nip44", "text": walletScheme + hash})
	for _, c := range []struct {
		where   string // web-vault/src
		kind    int
		content string
		tags    [][]string
		want    string
	}{
		{"net/profile-edit.js", 0, `{"name":"Test"}`, nil, "ask:list_first"},
		{"net/sync.js publishNote", 1, "hello", nil, "signed"},
		{"net/follows.js", 3, "", [][]string{{"p", other}}, "ask:list_first"},
		{"net/actions.js, once it sends the note", 5, "", [][]string{{"e", note.ID}}, "signed"},
		{"net/actions.js unlike, once it sends the like", 5, "", [][]string{{"e", like.ID}, {"k", "7"}}, "signed"},
		{"net/actions.js as it is", 5, "", [][]string{{"e", hash}}, "ask:delete_unclear"},
		{"net/actions.js", 6, "", [][]string{{"e", hash, ""}, {"p", other}}, "signed"},
		{"net/actions.js", 7, "+", [][]string{{"e", hash, ""}, {"p", other}, {"k", "1"}}, "signed"},
		{"net/groups.js", 9, "hi", [][]string{{"h", "room"}}, "signed"},
		{"net/dms.js seal", 13, "locked", nil, "signed"},
		{"net/actions.js", 16, "", [][]string{{"e", hash, ""}}, "signed"},
		{"readers/audio-comments.js", 17, "+", [][]string{{"i", "podcast:item:guid:x"}}, "signed"},
		{"net/audio-publish.js", 54, "", [][]string{{"title", "Episode"}}, "signed"},
		{"components/poll-votes.js", 1018, "", [][]string{{"e", hash}, {"response", "1"}}, "signed"},
		{"compose/PollCompose.jsx", 1068, "Which?", [][]string{{"option", "1", "One"}}, "signed"},
		{"readers/engagement.js", 1111, "nice", [][]string{{"k", "30023"}}, "signed"},
		{"readers/live-chat.js", 1311, "hi", [][]string{{"a", "30311:" + other + ":x"}}, "signed"},
		{"net/reports.js", 1984, "spam", [][]string{{"p", other, "spam"}}, "signed"},
		{"net/group-admin.js", 9001, "", [][]string{{"h", "room"}, {"p", other}}, "signed"},
		{"net/group-admin.js", 9002, "", [][]string{{"h", "room"}, {"name", "Room"}}, "signed"},
		{"net/group-admin.js", 9005, "", [][]string{{"h", "room"}, {"e", hash}}, "signed"},
		{"net/group-admin.js", 9007, "", [][]string{{"h", "room"}}, "signed"},
		{"net/group-admin.js", 9008, "", [][]string{{"h", "room"}}, "ask:kind_not_listed"}, // ends the group for everyone
		{"net/group-admin.js", 9009, "", [][]string{{"h", "room"}, {"code", "abc"}}, "signed"},
		{"net/groups.js", 9021, "", [][]string{{"h", "room"}}, "signed"},
		{"net/groups.js", 9022, "", [][]string{{"h", "room"}}, "signed"},
		{"net/zaps.js", 9734, "", [][]string{{"p", other}, {"amount", "21000"}}, "signed"},
		{"compose/HighlightCompose.jsx", 9802, "words", nil, "signed"},
		{"net/blocks.js", 10000, "", [][]string{{"p", other}}, "ask:list_first"},
		{"net/list-merge-save.js", 10001, "", [][]string{{"e", hash}}, "ask:list_first"},
		{"screens/RelaysPage.jsx", 10002, "", [][]string{{"r", "wss://relay.example"}}, "ask:list_first"},
		{"net/bookmarks.js", 10003, "", [][]string{{"e", hash}}, "ask:list_first"},
		{"net/list-merge-save.js", 10004, "", [][]string{{"a", "34550:" + other + ":x"}}, "ask:list_first"},
		{"screens/RelayUrlList.jsx", 10006, "", [][]string{{"relay", "wss://bad.example"}}, "ask:list_first"},
		{"screens/RelayUrlList.jsx", 10007, "", [][]string{{"relay", "wss://search.example"}}, "ask:list_first"},
		{"net/groups-list.js", 10009, "", [][]string{{"group", "room", "wss://gang.example"}}, "ask:list_first"},
		{"net/list-merge-save.js", 10015, "", [][]string{{"t", "nostr"}}, "ask:list_first"},
		{"net/emoji-sets.js", 10030, "", [][]string{{"a", "30030:" + other + ":x"}}, "ask:list_first"},
		{"screens/RelayUrlList.jsx", 10050, "", [][]string{{"relay", "wss://inbox.example"}}, "ask:list_first"},
		{"podcasts/podcast-subscription-store.js", 10054, "", [][]string{{"p", other}}, "ask:list_first"},
		{"screens/MediaServersPage.jsx", 10063, "", [][]string{{"server", "https://media.example"}}, "ask:list_first"},
		{"podcasts/podcast-publish.js", 10064, "", [][]string{{"p", other}}, "ask:list_first"},
		{"podcasts/podcast-publish.js", 10154, "", [][]string{{"title", "Show"}}, "signed"},
		{"podcasts/podcast-publish.js", 10164, "", [][]string{{"p", other}}, "ask:list_first"},
		{"net/relay-auth.js", 22242, "", [][]string{{"relay", "wss://relay.example/"}, {"challenge", "x"}}, "signed"},
		{"box/box-vault.js", 22242, "", [][]string{{"relay", "ws://127.0.0.1:8080/inbox"}, {"challenge", "x"}}, "signed"},
		{"net/blossom-gallery.js list", 24242, "List blobs", [][]string{{"t", "list"}, {"server", "media.example"}, soon}, "signed"},
		{"net/upload.js, once it names its server", 24242, "Upload blob", [][]string{{"t", "upload"}, {"x", hash}, soon, {"server", "media.example"}}, "signed"},
		{"net/upload.js as it is", 24242, "Upload blob", [][]string{{"t", "upload"}, {"x", hash}, soon}, "no:no_server"},
		{"net/groups-voice.js", 27235, "", [][]string{{"u", "https://gang.example/voice"}, {"method", "GET"}}, "signed"},
		{"box/api.js", 27235, "", [][]string{{"u", "http://127.0.0.1:8080/api/box/status"}, {"method", "GET"}}, "signed"},
		{"net/group-member-tree.js", 27235, "", [][]string{{"u", "https://gang.example/"}, {"method", "POST"}, {"payload", hash}}, "ask:site_login"},
		{"compose/ArticleCompose.jsx", 30023, "# Hi", [][]string{{"d", "x"}}, "signed"},
		{"net/nwc-backup.js", 30078, *wallet.Text, [][]string{{"d", "nwc-wallet-backup"}, {"client", "Nostr Vault"}}, "ask:wallet_changed"},
		{"compose/ListingCompose.jsx", 30402, "", [][]string{{"d", "x"}}, "signed"},
		{"compose/DivineCompose.jsx", 34236, "", [][]string{{"d", "x"}}, "signed"},
		{"net/audio-publish.js", 36787, "", [][]string{{"d", "x"}}, "signed"},
	} {
		r := b.sign(c.kind, c.content, c.tags...)
		b.want(c.where+" kind "+strconv.Itoa(c.kind), r, c.want)
		if (c.want == "ask:list_first" || c.want == "ask:wallet_changed") && r.Ask != nil {
			b.yes(r)
			b.want("the same again, kind "+strconv.Itoa(c.kind), b.sign(c.kind, c.content, c.tags...), "signed")
		}
	}
}

// Kinds the web app builds but this key never signs.
var notSigned = map[int]string{
	14:    "a private message, sealed and never signed",
	15:    "a private file, sealed and never signed",
	1059:  "a gift wrap, signed with a key used once",
	5312:  "a Vertex search, only with the old in-browser key",
	23194: "a wallet request, signed with the wallet's own key",
}

// A kind written in the web app that isn't known here is a new one: decide
// what the signer does with it, and add it to the table above.
func TestNoNewKindInTheWebApp(t *testing.T) {
	root := filepath.Join("..", "..", "..", "web-vault", "src")
	if _, err := os.Stat(root); err != nil {
		t.Skip("no web app beside this checkout")
	}
	known := map[int]bool{5: true, 9005: true, 9008: true, 22242: true, 24242: true, 27235: true, 30078: true}
	for _, m := range []map[int]bool{silentKinds, listKinds} {
		for k := range m {
			known[k] = true
		}
	}
	literal := regexp.MustCompile(`\bkind: ?(\d+)`)
	found := 0
	err := filepath.WalkDir(root, func(p string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() || !(strings.HasSuffix(p, ".js") || strings.HasSuffix(p, ".jsx")) {
			return err
		}
		text, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		for _, m := range literal.FindAllStringSubmatch(string(text), -1) {
			k, _ := strconv.Atoi(m[1])
			found++
			if !known[k] && notSigned[k] == "" {
				t.Errorf("%s builds kind %d, which nv-signer doesn't know", p, k)
			}
		}
		return nil
	})
	if err != nil || found < 30 {
		t.Fatalf("looked at %d kinds: %v", found, err)
	}
}

func TestUnknownKindsAsk(t *testing.T) {
	b := newBench(t)
	for _, kind := range []int{2, 4, 8, 14, 1059, 5312, 9000, 13194, 23194, 30000, 30003, 30030, 30315, 65535} {
		r := b.sign(kind, "x")
		b.want("kind "+strconv.Itoa(kind), r, "ask:kind_not_listed")
		b.yes(r)
		b.want("kind "+strconv.Itoa(kind)+" again", b.sign(kind, "x"), "ask:kind_not_listed")
	}
	b.want("erase the account", b.sign(62, "", []string{"relay", "ALL_RELAYS"}), "ask:erase_account")
	b.want("kind 65536", b.sign(65536, "x"), "no:bad_request")
	b.want("kind -1", b.sign(-1, "x"), "no:bad_request")
}

func TestAppData(t *testing.T) {
	b := newBench(t)
	d := []string{"d", walletBackup}
	b.want("another slot", b.sign(30078, "locked", []string{"d", "nv-show-key:x"}), "ask:app_data")
	b.want("two slots", b.sign(30078, "locked", d, []string{"d", "nv-show-key:x"}), "ask:app_data")
	b.want("no slot", b.sign(30078, "locked"), "ask:app_data")
	b.want("emptied", b.sign(30078, " ", d), "ask:delete_backup")
	b.want("marked deleted", b.sign(30078, "x", d, []string{"deleted", "true"}), "ask:delete_backup")
}
