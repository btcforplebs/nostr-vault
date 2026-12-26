package trustrank

import (
	"bytes"
	"context"
	"fmt"
	"math/rand"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// webNet: 600 people in a circle who follow 15 to 35 others and mute up to 3
// within 50 places of them, so there are rings out to 5 and neighbours'
// webs overlap without being the same.
func webNet() *fakeNet {
	r := rand.New(rand.NewSource(7))
	n := &fakeNet{batch: 4, lists: map[string]List{}}
	for i := 0; i < 600; i++ {
		if i > 30 && r.Intn(5) == 0 {
			continue // no list
		}
		n.lists[pk(i)] = webList(r, i, 1)
	}
	return n
}

func webList(r *rand.Rand, who int, at int64) List {
	near := func() string { return pk((who + 600 + r.Intn(101) - 50) % 600) }
	l := List{FollowsAt: at, MutesAt: at}
	for j := 15 + r.Intn(21); j > 0; j-- {
		l.Follows = append(l.Follows, near())
	}
	for j := r.Intn(4); j > 0; j-- {
		l.Mutes = append(l.Mutes, near())
	}
	return l
}

var webDay = time.Unix(1_800_000_000, 0)

// webCrawler is owner's crawler on s. The bars leave some people unread, so
// a score another account moved would change who is read too.
func webCrawler(s *Store, dir, owner string, n *fakeNet) *Crawler {
	return &Crawler{Store: s, Dir: dir, Owner: owner, Fetch: n, Params: DefaultParams(), ParamsVersion: 1,
		Bar: 1, OuterBar: 30, Now: func() time.Time { return webDay },
		Wait: func(context.Context) bool { return true }}
}

func openWeb(t *testing.T, dir string) *Store {
	t.Helper()
	s, err := OpenStore(filepath.Join(dir, "wot_deep"), 0)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

func pass(t *testing.T, c *Crawler, refresh bool) {
	t.Helper()
	if _, err := c.RunPass(context.Background(), refresh); err != nil {
		t.Fatal(err)
	}
}

func fileBytes(t *testing.T, dir, owner string) []byte {
	t.Helper()
	b, err := os.ReadFile(ResultPath(dir, owner))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// changeSome gives up to 150 people a new list.
func changeSome(n *fakeNet, at int64) {
	r := rand.New(rand.NewSource(at))
	for i := 0; i < 150; i++ {
		who := r.Intn(600)
		n.lists[pk(who)] = webList(r, who, at)
	}
}

// One account's whole result file (feed scores, globe and haze) is the same
// byte for byte with nobody else in the store, with 1 other account and with
// 20, whoever is ranked first, after a full pass and after a refresh.
func TestOtherAccountsNeverMoveAScore(t *testing.T) {
	me := pk(0)
	run := func(t *testing.T, others int, meLast bool) (full, refreshed []byte) {
		n, dir := webNet(), t.TempDir()
		s := openWeb(t, dir)
		all := func(refresh bool) {
			if !meLast {
				pass(t, webCrawler(s, dir, me, n), refresh)
			}
			for i := 1; i <= others; i++ {
				pass(t, webCrawler(s, dir, pk(i), n), refresh)
			}
			// Once more with everyone's lists in the store.
			pass(t, webCrawler(s, dir, me, n), refresh)
		}
		all(false)
		full = fileBytes(t, dir, me)
		// Three rounds of changes: people drop out of this account's walk
		// while others still read them, and come back later.
		for i := int64(1); i <= 3; i++ {
			changeSome(n, 50*i)
			all(true)
			refreshed = append(refreshed, fileBytes(t, dir, me)...)
		}
		return full, refreshed
	}
	for _, meLast := range []bool{false, true} {
		full, refreshed := run(t, 0, meLast)
		if bytes.HasPrefix(refreshed, full) {
			t.Fatal("setup: the changed lists must change the rank")
		}
		others := 1
		if meLast {
			others = 20
		}
		t.Run(fmt.Sprintf("%d others, me last %v", others, meLast), func(t *testing.T) {
			t.Parallel()
			f, r := run(t, others, meLast)
			if !bytes.Equal(f, full) {
				t.Error("the full pass's result moved")
			}
			if !bytes.Equal(r, refreshed) {
				t.Error("the refresh's result moved")
			}
		})
	}
	// The control: ranking from every stored list does move it.
	n, dir := webNet(), t.TempDir()
	s := openWeb(t, dir)
	c := webCrawler(s, dir, me, n)
	pass(t, c, false)
	pass(t, webCrawler(s, dir, pk(1), n), false)
	g, err := s.Graph()
	if err != nil {
		t.Fatal(err)
	}
	mixed, err := Rank(g, me, nil, c.Params)
	if err != nil {
		t.Fatal(err)
	}
	own, err := c.rankTo(CeilingHop)
	if err != nil {
		t.Fatal(err)
	}
	moved := 0
	for _, p := range own.People() {
		if was, _, _ := mixed.Score(p.Pubkey); ShownRounded(was) != ShownRounded(p.Score) {
			moved++
		}
	}
	if moved == 0 {
		t.Fatal("the other account's lists move nothing, so this test proves nothing")
	}
}

// oldVault turns dir into what the build before own lists left: no record
// of who asked for what or when, and globe marks from a mixed walk.
func oldVault(t *testing.T, s *Store, dir string, accounts ...string) *Store {
	t.Helper()
	s.Close()
	if err := os.Remove(filepath.Join(dir, "wot_deep", checksFile)); err != nil {
		t.Fatal(err)
	}
	for _, a := range accounts {
		if err := os.Remove(filepath.Join(dir, "wot_deep", ownListsFile(a))); err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
		var marks []byte
		for i := 100; i < 130; i++ {
			k, _ := pubkeyBytes(pk(i))
			marks = append(marks, k[:]...)
		}
		if err := os.WriteFile(filepath.Join(dir, "wot_deep", globeMarksFile(a)), marks, 0o600); err != nil {
			t.Fatal(err)
		}
		st := LoadState(dir, a)
		st.OwnLists = false
		if err := SaveState(dir, st); err != nil {
			t.Fatal(err)
		}
	}
	return openWeb(t, dir)
}

// A Vault whose accounts already moved each other corrects itself on its
// next daily refresh, and reads no stored list again.
func TestMixedVaultCorrectsItselfWithoutDownloads(t *testing.T) {
	me, other := pk(0), pk(1)
	nextDay := func(c *Crawler) *Crawler {
		c.Now = func() time.Time { return webDay.Add(25 * time.Hour) }
		return c
	}
	alone := webNet()
	aloneDir := t.TempDir()
	as := openWeb(t, aloneDir)
	pass(t, webCrawler(as, aloneDir, me, alone), false)
	pass(t, nextDay(webCrawler(as, aloneDir, me, alone)), true)
	want := fileBytes(t, aloneDir, me)

	n, dir := webNet(), t.TempDir()
	s := openWeb(t, dir)
	pass(t, webCrawler(s, dir, me, n), false)
	pass(t, webCrawler(s, dir, other, n), false)
	s = oldVault(t, s, dir, me, other)
	n.since, n.calls = nil, nil
	pass(t, nextDay(webCrawler(s, dir, me, n)), true)
	if !bytes.Equal(fileBytes(t, dir, me), want) {
		t.Fatal("the next refresh must give the scores of an account alone")
	}
	full := 0
	for who, since := range n.since {
		if _, stored := s.CreatedAt(who); stored && since == 0 {
			full++
		}
	}
	if len(n.calls) == 0 || full != 0 {
		t.Fatalf("%d of %d stored lists were read again in full", full, len(n.since))
	}
	if !LoadState(dir, me).OwnLists || LoadState(dir, other).OwnLists {
		t.Fatal("the account just ranked is done, the other one waits for its own pass")
	}
}

// An update in the middle of an account's first pass keeps its place, and
// the result is still what it would be alone.
func TestMixedVaultMidFirstPassKeepsItsPlace(t *testing.T) {
	me := pk(0)
	alone, aloneDir := webNet(), t.TempDir()
	pass(t, webCrawler(openWeb(t, aloneDir), aloneDir, me, alone), false)
	want, inGlobe := fileBytes(t, aloneDir, me), 0
	for stop := 1; stop < len(alone.batches); stop += 1 + len(alone.batches)/9 {
		half := func(c *Crawler) bool {
			allowed := stop
			c.Wait = func(context.Context) bool { allowed--; return allowed >= 0 }
			_, err := c.RunPass(context.Background(), false)
			return err == ErrStopped
		}
		n, dir := webNet(), t.TempDir()
		s := openWeb(t, dir)
		if !half(webCrawler(s, dir, me, n)) {
			t.Fatalf("setup: stop %d: the pass had finished", stop)
		}
		at := LoadState(dir, me)
		if at.Globe > 0 {
			inGlobe++
		}
		pass(t, webCrawler(s, dir, pk(1), n), false)
		s = oldVault(t, s, dir, me)
		n.calls = nil
		pass(t, webCrawler(s, dir, me, n), false)
		if n.called(me) {
			t.Fatalf("stop %d: started over", stop)
		}
		if !bytes.Equal(fileBytes(t, dir, me), want) {
			t.Fatalf("stop %d (hop %d, globe %d): not the result of an account alone", stop, at.Hop, at.Globe)
		}
	}
	if inGlobe == 0 || inGlobe > 8 {
		t.Fatalf("setup: %d stops were in the globe step; want some in it and some before it", inGlobe)
	}
}

// Which lists an account asked for is on disk with its checkpoint, and goes
// when it signs out.
func TestOwnListsSurviveReopenAndGoAtSignOut(t *testing.T) {
	n, dir := webNet(), t.TempDir()
	s := openWeb(t, dir)
	me, other := pk(0), pk(1)
	pass(t, webCrawler(s, dir, me, n), false)
	pass(t, webCrawler(s, dir, other, n), false)
	s.Close()
	s = openWeb(t, dir)
	if feed, _ := s.Asked(me, me); !feed {
		t.Fatal("own lists lost on reopen")
	}
	b, err := os.ReadFile(filepath.Join(dir, "wot_deep", ownListsFile(me)))
	if err != nil || len(b) < 32*20 || len(b)%32 != 0 {
		t.Fatalf("own lists file: %d bytes, %v", len(b), err)
	}
	PruneAccounts(dir, []string{other})
	if _, err := os.Stat(filepath.Join(dir, "wot_deep", ownListsFile(me))); !os.IsNotExist(err) {
		t.Fatalf("a signed-out account's own lists must go: %v", err)
	}
	if _, err := os.Stat(filepath.Join(dir, "wot_deep", ownListsFile(other))); err != nil {
		t.Fatalf("the other account's stay: %v", err)
	}
}

// What was checked, and when, survives a reopen, a half-written record and
// the rewrite of a file that is mostly old records.
func TestChecksSurviveReopenAndRewrite(t *testing.T) {
	dir := t.TempDir()
	s := openWeb(t, dir)
	for at := int64(1); at <= 10; at++ {
		for i := 0; i < 200; i++ {
			s.SetChecked(pk(i), at, at == 3)
		}
		if err := s.Checkpoint(dir, State{Account: pk(0)}); err != nil {
			t.Fatal(err)
		}
	}
	s.Close()
	path := filepath.Join(dir, "wot_deep", checksFile)
	b, err := os.ReadFile(path)
	if err != nil || len(b)%checkRec != 0 || len(b) >= 10*200*checkRec {
		t.Fatalf("checks file: %d bytes, %v; want it rewritten along the way", len(b), err)
	}
	if err := os.WriteFile(path, append(b, 1, 2, 3), 0o600); err != nil {
		t.Fatal(err)
	}
	s = openWeb(t, dir)
	if at, full := s.Checked(pk(7)); at != 10 || full != 3 {
		t.Fatalf("checked %d, full %d after a reopen", at, full)
	}
	s.SetChecked(pk(7), 11, true)
	if err := s.Checkpoint(dir, State{Account: pk(0)}); err != nil {
		t.Fatal(err)
	}
	s.Close()
	s = openWeb(t, dir)
	if at, full := s.Checked(pk(7)); at != 11 || full != 11 {
		t.Fatalf("checked %d, full %d: the half-written record must be replaced", at, full)
	}
	if at, _ := s.Checked(pk(500)); at != 0 {
		t.Fatal("nobody asked about 500")
	}
}

// A refresh reads a list in full when nobody checked it since this account's
// last pass: another account's old copy may have been replaced before the
// refresh's floor.
func TestRefreshReadsAnotherAccountsOldCopyInFull(t *testing.T) {
	n := &fakeNet{batch: 4, lists: map[string]List{pk(0): list(pk(1)), pk(1): list(pk(2)), pk(5): list(pk(9)), pk(9): list(pk(3))}}
	dir := t.TempDir()
	s := openWeb(t, dir)
	now := webDay
	crawl := func(owner string, refresh bool) {
		c := webCrawler(s, dir, owner, n)
		c.Bar, c.Now = 0, func() time.Time { return now }
		pass(t, c, refresh)
	}
	crawl(pk(5), false) // the other account reads 9
	now = now.Add(5 * 24 * time.Hour)
	n.lists[pk(9)] = List{FollowsAt: webDay.Unix() + 60, Follows: []string{pk(4)}} // 9 changes on day 0
	crawl(pk(0), false)                                                            // me: 9 is not in reach
	now = now.Add(24 * time.Hour)
	n.lists[pk(0)] = List{FollowsAt: now.Unix(), Follows: []string{pk(1), pk(9)}}
	n.since = nil
	crawl(pk(0), true)
	if n.since[pk(9)] != 0 || n.since[pk(1)] == 0 {
		t.Fatalf("9 must be read in full and 1 only if newer: %v", n.since)
	}
}
