package trustrank

import (
	"bytes"
	"regexp"
	"testing"
	"time"
)

// shared is webCrawler with downloads shared, at now.
func shared(s *Store, dir, owner string, n *fakeNet, now time.Time) *Crawler {
	c := webCrawler(s, dir, owner, n)
	c.FreshCheck, c.FreshWhole = 12*time.Hour, 84*time.Hour
	c.Now = func() time.Time { return now }
	return c
}

// asked counts asks per person, whole ones apart, and starts over.
func (f *fakeNet) asked() (all, whole map[string]int) {
	all, whole = map[string]int{}, map[string]int{}
	for i, who := range f.calls {
		all[who]++
		if f.sinces[i] == 0 {
			whole[who]++
		}
	}
	f.calls, f.sinces = nil, nil
	return all, whole
}

var builtAt = regexp.MustCompile(`"builtAt":\d+`)

func noTime(b []byte) []byte { return builtAt.ReplaceAll(b, nil) }

// Six accounts share one store for nine days of full passes and daily
// refreshes, with lists changing every day. Nobody is asked about twice in a
// day, a full pass reads whole what nobody has for half a week, and every account's result file is
// byte for byte what it is when that account is alone and asks for
// everything itself.
func TestEachListIsDownloadedOnceAndScoresAreTheSame(t *testing.T) {
	const people, days = 4, 9
	alone := make([][][]byte, people)
	for i := range alone {
		n, dir := webNet(), t.TempDir()
		s := openWeb(t, dir)
		for d := 0; d < days; d++ {
			now := webDay.Add(time.Duration(d) * 24 * time.Hour)
			if d > 0 {
				changeSome(n, now.Unix()-3600)
			}
			c := webCrawler(s, dir, pk(i*5), n)
			c.Now = func() time.Time { return now }
			pass(t, c, d%7 != 0)
			alone[i] = append(alone[i], fileBytes(t, dir, pk(i*5)))
		}
	}

	n, dir := webNet(), t.TempDir()
	s := openWeb(t, dir)
	shares, wholeOn := 0, map[string]int{}
	for d := 0; d < days; d++ {
		day := webDay.Add(time.Duration(d) * 24 * time.Hour)
		if d > 0 {
			changeSome(n, day.Unix()-3600)
		}
		for i := 0; i < people; i++ {
			// The accounts run one after the other, 20 minutes apart.
			now := day.Add(time.Duration(i) * 20 * time.Minute)
			c := shared(s, dir, pk(i*5), n, now)
			pass(t, c, d%7 != 0)
			if !bytes.Equal(noTime(fileBytes(t, dir, pk(i*5))), noTime(alone[i][d])) {
				t.Fatalf("day %d, account %d: not the result of an account alone", d, i)
			}
			shares += len(s.ownLocked(c.Owner).set)
		}
		all, whole := n.asked()
		for who, times := range all {
			if times > 1 {
				t.Fatalf("day %d: %s asked for %d times", d, who, times)
			}
		}
		stored := 0
		for who := range whole {
			wholeOn[who] = d
			if _, ok := n.lists[who]; ok {
				stored++
			}
		}
		if d%7 != 0 && stored > len(all)/4 {
			t.Fatalf("day %d: a refresh read %d of %d lists whole", d, stored, len(all))
		}
		for who := range all {
			if at, ever := wholeOn[who]; d%7 == 0 && (!ever || d-at > 3) {
				t.Fatalf("day %d: the full pass did not read %s whole, last on day %d", d, who, at)
			}
		}
		shares -= len(all)
	}
	if shares < 100 {
		t.Fatalf("setup: only %d downloads were shared", shares)
	}
}

// A Vault from before checks were kept shares from its first refresh on and
// reads no stored list whole; a pass paused halfway does not read again what
// it read.
func TestSharingAfterAnUpdate(t *testing.T) {
	n, dir := webNet(), t.TempDir()
	s := openWeb(t, dir)
	pass(t, webCrawler(s, dir, pk(0), n), false)
	pass(t, webCrawler(s, dir, pk(1), n), false)
	s = oldVault(t, s, dir, pk(0), pk(1))
	n.asked()
	now := webDay.Add(25 * time.Hour)
	pass(t, shared(s, dir, pk(0), n, now), true)
	pass(t, shared(s, dir, pk(1), n, now.Add(time.Hour)), true)
	all, whole := n.asked()
	for who, times := range all {
		if times > 1 {
			t.Fatalf("%s asked for %d times", who, times)
		}
	}
	for who := range whole {
		if _, stored := s.CreatedAt(who); stored {
			t.Fatalf("stored list of %s read whole", who)
		}
	}
	if len(all) == 0 {
		t.Fatal("setup: the refresh asks for something")
	}
}
