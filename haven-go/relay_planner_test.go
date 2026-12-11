package main

import (
	"context"
	"encoding/json"
	"os"
	"slices"
	"sort"
	"sync"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

type plannerVectors struct {
	Planner struct {
		Merge []struct {
			Name string `json:"name"`
			Asks []struct {
				TMs    int64           `json:"t_ms"`
				Relay  string          `json:"relay"`
				Filter json.RawMessage `json:"filter"`
			} `json:"asks"`
			Want []struct {
				AtMs    int64             `json:"at_ms"`
				Relay   string            `json:"relay"`
				Filters []json.RawMessage `json:"filters"`
			} `json:"want"`
		} `json:"merge"`
		Cursor []struct {
			Name  string           `json:"name"`
			Limit int              `json:"limit"`
			Until *int64           `json:"until"`
			Page  *vecPage         `json:"page"`
			Book  map[string]int64 `json:"book"`
			Apply *struct {
				Key  string  `json:"key"`
				Page vecPage `json:"page"`
			} `json:"apply"`
			Want *struct {
				Done  bool   `json:"done"`
				Until *int64 `json:"until"`
			} `json:"want"`
			WantBook map[string]int64 `json:"want_book"`
		} `json:"cursor"`
	} `json:"planner"`
}

type vecPage struct {
	Count         int    `json:"count"`
	Oldest        *int64 `json:"oldest"`
	AllSameSecond bool   `json:"all_same_second"`
}

func (p vecPage) page() cursorPage {
	c := cursorPage{Count: p.Count, AllSameSecond: p.AllSameSecond}
	if p.Oldest != nil {
		c.Oldest = nostr.Timestamp(*p.Oldest)
	}
	return c
}

func loadPlannerVectors(t *testing.T) plannerVectors {
	t.Helper()
	raw, err := os.ReadFile("../docs/relay-loading/vectors.json")
	if err != nil {
		t.Fatalf("vectors: %v", err)
	}
	var v plannerVectors
	if err := json.Unmarshal(raw, &v); err != nil {
		t.Fatalf("vectors: %v", err)
	}
	return v
}

// vecFilter reads a vector filter; "authors" may be a generate block.
func vecFilter(t *testing.T, raw json.RawMessage) nostr.Filter {
	t.Helper()
	var m map[string]json.RawMessage
	if err := json.Unmarshal(raw, &m); err != nil {
		t.Fatal(err)
	}
	var authors vecStrings
	if a, ok := m["authors"]; ok {
		if err := json.Unmarshal(a, &authors); err != nil {
			t.Fatal(err)
		}
		delete(m, "authors")
	}
	rest, _ := json.Marshal(m)
	var f nostr.Filter
	if err := json.Unmarshal(rest, &f); err != nil {
		t.Fatal(err)
	}
	f.Authors = authors
	return f
}

func TestPlannerVectorsMerge(t *testing.T) {
	v := loadPlannerVectors(t)
	if len(v.Planner.Merge) == 0 {
		t.Fatal("no merge vectors")
	}
	for _, c := range v.Planner.Merge {
		t.Run(c.Name, func(t *testing.T) {
			p := newRelayPlanner()
			var (
				mu     sync.Mutex
				clock  int64
				timers []struct {
					due int64
					f   func()
				}
				sent []struct {
					at    int64
					relay string
					fs    nostr.Filters
				}
			)
			p.after = func(d time.Duration, f func()) {
				mu.Lock()
				timers = append(timers, struct {
					due int64
					f   func()
				}{clock + d.Milliseconds(), f})
				mu.Unlock()
			}
			p.spawn = func(f func()) { f() }
			p.exec = func(_ context.Context, relay string, fs nostr.Filters) relayAnswer {
				mu.Lock()
				sent = append(sent, struct {
					at    int64
					relay string
					fs    nostr.Filters
				}{clock, relay, fs})
				mu.Unlock()
				return relayAnswer{EOSE: true}
			}
			fire := func(until int64) {
				for {
					mu.Lock()
					sort.Slice(timers, func(i, j int) bool { return timers[i].due < timers[j].due })
					if len(timers) == 0 || timers[0].due > until {
						mu.Unlock()
						return
					}
					tm := timers[0]
					timers = timers[1:]
					clock = tm.due
					mu.Unlock()
					tm.f() // exec reads clock under mu: release first
				}
			}
			var answers []<-chan relayAnswer
			for _, a := range c.Asks {
				fire(a.TMs)
				mu.Lock()
				clock = a.TMs
				mu.Unlock()
				answers = append(answers, p.Ask(a.Relay, vecFilter(t, a.Filter)))
			}
			fire(1 << 40)
			for range answers {
				// one answer per ask
			}
			for _, ch := range answers {
				select {
				case <-ch:
				case <-time.After(5 * time.Second):
					t.Fatal("an ask got no answer")
				}
			}
			mu.Lock()
			defer mu.Unlock()
			// REQs of one window go out side by side: order by (at, first
			// appearance of the relay in the vector).
			order := func(relay string, at int64) int {
				for i, w := range c.Want {
					if w.Relay == relay && w.AtMs == at {
						return i
					}
				}
				return 1 << 30
			}
			sort.SliceStable(sent, func(i, j int) bool { return order(sent[i].relay, sent[i].at) < order(sent[j].relay, sent[j].at) })
			if len(sent) != len(c.Want) {
				t.Fatalf("sent %d REQs, want %d", len(sent), len(c.Want))
			}
			for i, w := range c.Want {
				g := sent[i]
				if g.at != w.AtMs || g.relay != w.Relay || len(g.fs) != len(w.Filters) {
					t.Fatalf("REQ %d: at %d %s %d filters, want at %d %s %d", i, g.at, g.relay, len(g.fs), w.AtMs, w.Relay, len(w.Filters))
				}
				for j, raw := range w.Filters {
					var wf map[string]json.RawMessage
					_ = json.Unmarshal(raw, &wf)
					f := g.fs[j]
					if n, ok := wf["authors_count"]; ok {
						var cnt int
						var first, last string
						_ = json.Unmarshal(n, &cnt)
						_ = json.Unmarshal(wf["authors_first"], &first)
						_ = json.Unmarshal(wf["authors_last"], &last)
						if len(f.Authors) != cnt || f.Authors[0] != first || f.Authors[len(f.Authors)-1] != last {
							t.Errorf("REQ %d filter %d: %d authors %s..%s, want %d %s..%s", i, j, len(f.Authors), f.Authors[0], f.Authors[len(f.Authors)-1], cnt, first, last)
						}
					}
					var kinds []int
					_ = json.Unmarshal(wf["kinds"], &kinds)
					var limit int
					_ = json.Unmarshal(wf["limit"], &limit)
					if !slices.Equal(f.Kinds, kinds) || f.Limit != limit {
						t.Errorf("REQ %d filter %d: kinds %v limit %d, want %v %d", i, j, f.Kinds, f.Limit, kinds, limit)
					}
					if e, ok := wf["#e"]; ok {
						var es []string
						_ = json.Unmarshal(e, &es)
						if !slices.Equal(f.Tags["e"], es) {
							t.Errorf("REQ %d filter %d: #e %v, want %v", i, j, f.Tags["e"], es)
						}
					}
				}
			}
		})
	}
}

func TestPlannerAnswersCarryOnlyTheirOwnEvents(t *testing.T) {
	p := newRelayPlanner()
	p.after = func(_ time.Duration, f func()) { go f() }
	ka, kb := newTestKey(t), newTestKey(t)
	ea := ka.sign(t, nostr.Event{Kind: 1, CreatedAt: 1000})
	eb := kb.sign(t, nostr.Event{Kind: 1, CreatedAt: 1000})
	a, b := &ea, &eb
	calls := 0
	var mu sync.Mutex
	p.exec = func(_ context.Context, _ string, fs nostr.Filters) relayAnswer {
		mu.Lock()
		calls++
		mu.Unlock()
		return relayAnswer{Events: []*nostr.Event{a, b}, EOSE: true}
	}
	// Both asks in one window (the window only fires when the goroutine runs,
	// so ask under the planner's lock order: first ask opens it).
	p.after = func(_ time.Duration, f func()) { time.AfterFunc(20*time.Millisecond, f) }
	got := p.AskAll(context.Background(), []planAsk{
		{Relay: "wss://x.example", Filter: nostr.Filter{Kinds: []int{1}, Authors: []string{ka.pk}}},
		{Relay: "wss://x.example", Filter: nostr.Filter{Kinds: []int{1}, Authors: []string{kb.pk}}},
	})
	if calls != 1 {
		t.Fatalf("%d REQs, want 1 merged", calls)
	}
	if len(got[0].Events) != 1 || got[0].Events[0] != a || len(got[1].Events) != 1 || got[1].Events[0] != b {
		t.Fatalf("answers %+v", got)
	}
}

func TestCursorVectors(t *testing.T) {
	v := loadPlannerVectors(t)
	if len(v.Planner.Cursor) == 0 {
		t.Fatal("no cursor vectors")
	}
	ts := func(x *int64) *nostr.Timestamp {
		if x == nil {
			return nil
		}
		u := nostr.Timestamp(*x)
		return &u
	}
	for _, c := range v.Planner.Cursor {
		if c.Want != nil {
			done, until := nextCursor(c.Limit, ts(c.Until), c.Page.page())
			if done != c.Want.Done || (until == nil) != (c.Want.Until == nil) || (until != nil && int64(*until) != *c.Want.Until) {
				t.Errorf("%s: done %v until %v, want %v %v", c.Name, done, until, c.Want.Done, c.Want.Until)
			}
			// The book applies the same rule.
			b := newCursorBook()
			b.set("k", ts(c.Until))
			bd, bu := b.apply("k", c.Limit, c.Page.page())
			if bd != done || (bu == nil) != (until == nil) || (bu != nil && *bu != *until) {
				t.Errorf("%s: book disagrees", c.Name)
			}
			continue
		}
		b := newCursorBook()
		for k, u := range c.Book {
			uu := u
			b.set(k, ts(&uu))
		}
		b.apply(c.Apply.Key, c.Limit, c.Apply.Page.page())
		for k, w := range c.WantBook {
			if u, _ := b.get(k); u == nil || int64(*u) != w {
				t.Errorf("%s: %s = %v, want %d", c.Name, k, u, w)
			}
		}
	}
}

func TestPageOf(t *testing.T) {
	p := pageOf([]*nostr.Event{{CreatedAt: 5}, {CreatedAt: 3}, {CreatedAt: 9}})
	if p.Count != 3 || p.Oldest != 3 || p.AllSameSecond {
		t.Fatalf("%+v", p)
	}
	if p := pageOf([]*nostr.Event{{CreatedAt: 4}, {CreatedAt: 4}}); !p.AllSameSecond {
		t.Fatal("same second not seen")
	}
	if filterChunkID(nostr.Filter{Authors: []string{"b", "a"}, Kinds: []int{1}}) != filterChunkID(nostr.Filter{Authors: []string{"a", "b"}, Kinds: []int{1}, Limit: 5}) {
		t.Fatal("chunk id depends on author order or limit")
	}
}
