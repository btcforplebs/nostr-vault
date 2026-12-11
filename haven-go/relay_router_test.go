package main

import (
	"encoding/json"
	"fmt"
	"os"
	"slices"
	"strings"
	"testing"
)

// R0 router and planner.replan vectors (docs/relay-loading/vectors.json),
// read from the repo, never copied.

type vecGenerate struct {
	Prefix string `json:"prefix"`
	Count  int    `json:"count"`
	Pad    int    `json:"pad"`
	Relay  string `json:"relay"`
}

func (g vecGenerate) item(i int) string { return fmt.Sprintf("%s%0*d", g.Prefix, g.Pad, i) }

func (g vecGenerate) relay(i int) string {
	return strings.ReplaceAll(g.Relay, "{n}", fmt.Sprintf("%0*d", g.Pad, i))
}

// vecStrings is a JSON list, or {"generate": {...}}.
type vecStrings []string

func (v *vecStrings) UnmarshalJSON(b []byte) error {
	var g struct {
		Generate *vecGenerate `json:"generate"`
	}
	if err := json.Unmarshal(b, &g); err == nil && g.Generate != nil {
		for i := range g.Generate.Count {
			*v = append(*v, g.Generate.item(i))
		}
		return nil
	}
	var xs []string
	if err := json.Unmarshal(b, &xs); err != nil {
		return err
	}
	*v = xs
	return nil
}

// vecWrite is author → write relays, or {"generate": {...}} (author pNN
// writes to relay rNN).
type vecWrite map[string][]string

func (v *vecWrite) UnmarshalJSON(b []byte) error {
	var g struct {
		Generate *vecGenerate `json:"generate"`
	}
	*v = vecWrite{}
	if err := json.Unmarshal(b, &g); err == nil && g.Generate != nil {
		for i := range g.Generate.Count {
			(*v)[g.Generate.item(i)] = []string{g.Generate.relay(i)}
		}
		return nil
	}
	m := map[string][]string{}
	if err := json.Unmarshal(b, &m); err != nil {
		return err
	}
	*v = m
	return nil
}

type vecList struct {
	Read  *[]string `json:"read"`
	Write *[]string `json:"write"`
	DM    *[]string `json:"dm"`
}

func vecLists(in map[string]vecList) map[string]RelayLists {
	out := map[string]RelayLists{}
	for pk, l := range in {
		rl := RelayLists{Pubkey: pk}
		if l.Read != nil {
			rl.Read = append([]string{}, *l.Read...)
		}
		if l.Write != nil {
			rl.Write = append([]string{}, *l.Write...)
		}
		if l.DM != nil {
			rl.DM = append([]string{}, *l.DM...)
		}
		out[pk] = rl
	}
	return out
}

func writeLists(w vecWrite) map[string]RelayLists {
	out := map[string]RelayLists{}
	for pk, ws := range w {
		out[pk] = RelayLists{Pubkey: pk, Write: append([]string{}, ws...)}
	}
	return out
}

func unavailableSet(keys []string) func(string) bool {
	set := map[string]bool{}
	for _, k := range keys {
		if n, ok := outboxRelayKey(k); ok {
			set[n] = true
		}
	}
	return func(k string) bool { return set[k] }
}

type routerVectors struct {
	Router struct {
		Posts []struct {
			Name           string   `json:"name"`
			OwnRead        []string `json:"own_read"`
			Unavailable    []string `json:"unavailable"`
			PublicFallback *struct {
				Enabled bool     `json:"enabled"`
				Relays  []string `json:"relays"`
			} `json:"public_fallback"`
			Write    vecWrite   `json:"write"`
			Authors  vecStrings `json:"authors"`
			MaxExtra int        `json:"max_extra"`
			Want     *struct {
				Extra    map[string][]string `json:"extra"`
				OwnOnly  []string            `json:"own_only"`
				NoList   []string            `json:"no_list"`
				Fallback map[string][]string `json:"fallback"`
			} `json:"want"`
			WantExtraCount int    `json:"want_extra_count"`
			WantExtraFirst string `json:"want_extra_first"`
			WantExtraLast  string `json:"want_extra_last"`
		} `json:"posts"`
		Replies []struct {
			Name    string             `json:"name"`
			OwnRead []string           `json:"own_read"`
			Note    vecNote            `json:"note"`
			Lists   map[string]vecList `json:"lists"`
			Want    []string           `json:"want"`
		} `json:"replies"`
		Note []struct {
			Name      string             `json:"name"`
			Note      vecNote            `json:"note"`
			Lists     map[string]vecList `json:"lists"`
			WantTiers [][]string         `json:"want_tiers"`
		} `json:"note"`
		Mentions []struct {
			Name     string   `json:"name"`
			OwnRead  []string `json:"own_read"`
			OwnWrite []string `json:"own_write"`
			Want     []string `json:"want"`
		} `json:"mentions"`
		DMSend []struct {
			Name      string             `json:"name"`
			Recipient string             `json:"recipient"`
			Lists     map[string]vecList `json:"lists"`
			Want      struct {
				Relays []string `json:"relays"`
				Error  *string  `json:"error"`
			} `json:"want"`
		} `json:"dm_send"`
		DMRead []struct {
			Name  string   `json:"name"`
			OwnDM []string `json:"own_dm"`
			Want  struct {
				Relays []string `json:"relays"`
				Auth   bool     `json:"auth"`
			} `json:"want"`
		} `json:"dm_read"`
		Publish []struct {
			Name     string             `json:"name"`
			OwnWrite []string           `json:"own_write"`
			Tagged   []string           `json:"tagged"`
			Lists    map[string]vecList `json:"lists"`
			Want     []string           `json:"want"`
		} `json:"publish"`
	} `json:"router"`
	Planner struct {
		Replan []struct {
			Name      string              `json:"name"`
			OwnRead   []string            `json:"own_read"`
			Write     vecWrite            `json:"write"`
			Authors   vecStrings          `json:"authors"`
			Coverage  int                 `json:"coverage"`
			FirstWant map[string][]string `json:"first_want"`
			Event     struct {
				Relay   string `json:"relay"`
				Kind    string `json:"kind"`
				Message string `json:"message"`
			} `json:"event"`
			ThenWant      map[string][]string `json:"then_want"`
			ThenUnreached []string            `json:"then_unreached"`
		} `json:"replan"`
	} `json:"planner"`
}

type vecNote struct {
	ID     string  `json:"id"`
	Author *string `json:"author"`
	Hint   *string `json:"hint"`
}

func (n vecNote) author() string {
	if n.Author == nil {
		return ""
	}
	return *n.Author
}

func (n vecNote) hint() string {
	if n.Hint == nil {
		return ""
	}
	return *n.Hint
}

func loadRouterVectors(t *testing.T) routerVectors {
	t.Helper()
	raw, err := os.ReadFile("../docs/relay-loading/vectors.json")
	if err != nil {
		t.Fatalf("vectors: %v", err)
	}
	var v routerVectors
	if err := json.Unmarshal(raw, &v); err != nil {
		t.Fatalf("vectors: %v", err)
	}
	return v
}

func eqMap(a, b map[string][]string) bool {
	if len(a) != len(b) {
		return false
	}
	for k, v := range a {
		if !slices.Equal(v, b[k]) {
			return false
		}
	}
	return true
}

func TestRouterVectorsPosts(t *testing.T) {
	v := loadRouterVectors(t)
	if len(v.Router.Posts) == 0 {
		t.Fatal("no posts vectors")
	}
	for _, c := range v.Router.Posts {
		t.Run(c.Name, func(t *testing.T) {
			env := routeEnv{OwnRead: c.OwnRead, Lists: writeLists(c.Write), Unavailable: unavailableSet(c.Unavailable)}
			opt := postsOptions{MaxExtra: c.MaxExtra}
			if c.PublicFallback != nil {
				opt.FallbackOn, opt.Fallback = c.PublicFallback.Enabled, c.PublicFallback.Relays
			}
			got := routePosts(env, c.Authors, opt)
			if c.Want == nil {
				keys := slices.Sorted(func(yield func(string) bool) {
					for k := range got.Extra {
						if !yield(k) {
							return
						}
					}
				})
				if len(keys) != c.WantExtraCount || keys[0] != c.WantExtraFirst || keys[len(keys)-1] != c.WantExtraLast {
					t.Fatalf("extra %d %v, want %d %s..%s", len(keys), keys, c.WantExtraCount, c.WantExtraFirst, c.WantExtraLast)
				}
				return
			}
			if !eqMap(got.Extra, c.Want.Extra) {
				t.Errorf("extra %v, want %v", got.Extra, c.Want.Extra)
			}
			if !slices.Equal(got.OwnOnly, c.Want.OwnOnly) {
				t.Errorf("own_only %v, want %v", got.OwnOnly, c.Want.OwnOnly)
			}
			if !slices.Equal(got.NoList, c.Want.NoList) {
				t.Errorf("no_list %v, want %v", got.NoList, c.Want.NoList)
			}
			if !eqMap(got.Fallback, c.Want.Fallback) {
				t.Errorf("fallback %v, want %v", got.Fallback, c.Want.Fallback)
			}
		})
	}
}

func TestRouterVectorsOneNote(t *testing.T) {
	v := loadRouterVectors(t)
	for _, c := range v.Router.Replies {
		env := routeEnv{OwnRead: c.OwnRead, Lists: vecLists(c.Lists)}
		if got := routeReplies(env, c.Note.author(), c.Note.hint()); !slices.Equal(got, c.Want) {
			t.Errorf("replies %s: %v, want %v", c.Name, got, c.Want)
		}
	}
	for _, c := range v.Router.Note {
		env := routeEnv{Lists: vecLists(c.Lists)}
		got := routeNote(env, c.Note.author(), c.Note.hint())
		if len(got) != len(c.WantTiers) {
			t.Errorf("note %s: %v, want %v", c.Name, got, c.WantTiers)
			continue
		}
		for i := range got {
			if !slices.Equal(got[i], c.WantTiers[i]) {
				t.Errorf("note %s tier %d: %v, want %v", c.Name, i, got[i], c.WantTiers[i])
			}
		}
	}
	if len(v.Router.Replies) == 0 || len(v.Router.Note) == 0 {
		t.Fatal("missing vectors")
	}
}

func TestRouterVectorsYou(t *testing.T) {
	v := loadRouterVectors(t)
	for _, c := range v.Router.Mentions {
		if got := routeMentions(routeEnv{OwnRead: c.OwnRead, OwnWrite: c.OwnWrite}); !slices.Equal(got, c.Want) {
			t.Errorf("mentions %s: %v, want %v", c.Name, got, c.Want)
		}
	}
	for _, c := range v.Router.DMSend {
		got, code := routeDMSend(routeEnv{Lists: vecLists(c.Lists)}, c.Recipient)
		want := ""
		if c.Want.Error != nil {
			want = *c.Want.Error
		}
		if !slices.Equal(got, c.Want.Relays) || code != want {
			t.Errorf("dm_send %s: %v %q, want %v %q", c.Name, got, code, c.Want.Relays, want)
		}
	}
	for _, c := range v.Router.DMRead {
		got, auth := routeDMRead(routeEnv{OwnDM: c.OwnDM})
		if !slices.Equal(got, c.Want.Relays) || auth != c.Want.Auth {
			t.Errorf("dm_read %s: %v %v", c.Name, got, auth)
		}
	}
	for _, c := range v.Router.Publish {
		if got := routePublish(routeEnv{OwnWrite: c.OwnWrite, Lists: vecLists(c.Lists)}, c.Tagged); !slices.Equal(got, c.Want) {
			t.Errorf("publish %s: %v, want %v", c.Name, got, c.Want)
		}
	}
	if len(v.Router.Mentions)*len(v.Router.DMSend)*len(v.Router.DMRead)*len(v.Router.Publish) == 0 {
		t.Fatal("missing vectors")
	}
}

func TestRouterVectorsReplan(t *testing.T) {
	v := loadRouterVectors(t)
	if len(v.Planner.Replan) == 0 {
		t.Fatal("no replan vectors")
	}
	for _, c := range v.Planner.Replan {
		env := routeEnv{OwnRead: c.OwnRead, Lists: writeLists(c.Write)}
		opt := postsOptions{Coverage: c.Coverage}
		first := routePosts(env, c.Authors, opt)
		if !eqMap(first.Extra, c.FirstWant) {
			t.Fatalf("%s: first %v, want %v", c.Name, first.Extra, c.FirstWant)
		}
		if c.Event.Kind != "closed" || !isRateLimitReason(c.Event.Message) {
			t.Fatalf("%s: unexpected event %+v", c.Name, c.Event)
		}
		key, _ := outboxRelayKey(c.Event.Relay)
		extra, unreached := routeReplan(env, first.Extra[key], c.Event.Relay, opt)
		if !eqMap(extra, c.ThenWant) {
			t.Errorf("%s: then %v, want %v", c.Name, extra, c.ThenWant)
		}
		if !slices.Equal(unreached, c.ThenUnreached) {
			t.Errorf("%s: unreached %v, want %v", c.Name, unreached, c.ThenUnreached)
		}
	}
}
