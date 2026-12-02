package main

import (
	"go/ast"
	"go/parser"
	"go/token"
	iofs "io/fs"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// A filter that names tags but no kinds ({"#p":[...]} alone) makes a relay
// walk its whole tag index: on relay.btcforplebs.com the engine's inbox poll
// was 84% of DB time at 15-17 s a query (2026-12-02). Every nostr.Filter the
// engine builds with Tags must also say Kinds (or IDs, which already pins it).
//
// Scans every non-test engine source (third_party and the cmd/ dev tools,
// which only probe our own relay, are left out). A filter whose Tags are set
// later (f.Tags = ...) passes only if the same function gives f Kinds too.
func TestTagFiltersNeedKinds(t *testing.T) {
	var bad []string
	err := filepath.WalkDir(".", func(path string, d iofs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			if path == "third_party" || path == "cmd" || strings.HasPrefix(d.Name(), ".") && path != "." {
				return filepath.SkipDir
			}
			return nil
		}
		if !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
			return nil
		}
		fset := token.NewFileSet()
		f, err := parser.ParseFile(fset, path, nil, 0)
		if err != nil {
			return err
		}
		bad = append(bad, tagOnlyFilters(fset, f)...)
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, b := range bad {
		t.Errorf("filter with Tags but no Kinds: %s (use inboxTaggedFilter or give it Kinds)", b)
	}
}

// The scan must be able to fail: the old inbox filters, in each shape the
// engine wrote them, are caught; the fixed ones are not.
func TestTagFiltersNeedKindsCatchesTheOldShapes(t *testing.T) {
	cases := map[string]bool{ // source -> want caught
		`f := nostr.Filter{Tags: nostr.TagMap{"p": pTags}, Since: &since}`:                    true,
		`fs := []nostr.Filter{{Tags: nostr.TagMap{"p": pTags}}, givenZapsFilter(pTags, nil)}`: true,
		`f := nostr.Filter{Since: &since}; f.Tags = nostr.TagMap{"p": []string{owner}}`:       true,
		`f := nostr.Filter{Kinds: []int{1}, Tags: nostr.TagMap{"p": pTags}}`:                  false,
		`f := nostr.Filter{IDs: ids, Tags: nostr.TagMap{"p": pTags}}`:                         false,
		`f := nostr.Filter{Kinds: []int{k}}; f.Tags = nostr.TagMap{"d": []string{d}}`:         false,
		`fs := []nostr.Filter{{Kinds: []int{1059}, Tags: nostr.TagMap{"p": pTags}}}`:          false,
		`f := inboxTaggedFilter(pTags, &since)`:                                               false,
	}
	for src, want := range cases {
		fset := token.NewFileSet()
		f, err := parser.ParseFile(fset, "x.go", "package x\nfunc x() {\n"+src+"\n}\n", 0)
		if err != nil {
			t.Fatalf("%s: %v", src, err)
		}
		if got := len(tagOnlyFilters(fset, f)) > 0; got != want {
			t.Errorf("%s: caught=%v, want %v", src, got, want)
		}
	}
}

// Every kind the engine's import log names (logInboxImport, the apps' red
// dot) and the Followers ledger's kind 3 are still pulled by the inbox.
func TestInboxTaggedFilterKeepsWhatTheAppsRead(t *testing.T) {
	f := inboxTaggedFilter([]string{"a", "b"}, nil)
	if len(f.Tags["p"]) != 2 {
		t.Fatalf("p tags = %v", f.Tags["p"])
	}
	for _, k := range []int{1, 3, 4, 6, 7, 16, 1059, 1068, 1111, 9735, 9802, 30023} {
		if !slices.Contains(f.Kinds, k) {
			t.Errorf("inbox filter dropped kind %d", k)
		}
	}
	f.Kinds[0] = -1 // a caller editing its copy must not change the next one
	if inboxTaggedFilter(nil, nil).Kinds[0] == -1 {
		t.Error("inboxTaggedFilter shares its kinds slice")
	}
}

func tagOnlyFilters(fset *token.FileSet, f *ast.File) []string {
	var bad []string
	report := func(n ast.Node) { bad = append(bad, fset.Position(n.Pos()).String()) }
	ast.Inspect(f, func(n ast.Node) bool {
		fn, ok := n.(*ast.FuncDecl)
		if !ok || fn.Body == nil {
			if lit, ok := n.(*ast.FuncLit); ok {
				checkFilterBody(lit.Body, report)
				return false
			}
			return true
		}
		checkFilterBody(fn.Body, report)
		return false
	})
	return bad
}

// checkFilterBody checks one function body (closures inside it included).
func checkFilterBody(body *ast.BlockStmt, report func(ast.Node)) {
	filters := map[string]bool{}   // variables this function sets to a nostr.Filter literal
	withKinds := map[string]bool{} // filter variables this function gives Kinds or IDs
	var tagAssigns []*ast.AssignStmt
	ast.Inspect(body, func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.CompositeLit:
			for _, lit := range filterLits(n) {
				if hasKey(lit, "Tags") && !hasKey(lit, "Kinds") && !hasKey(lit, "IDs") {
					report(lit)
				}
			}
		case *ast.AssignStmt:
			for i, lhs := range n.Lhs {
				if sel, ok := lhs.(*ast.SelectorExpr); ok {
					if id, ok := sel.X.(*ast.Ident); ok {
						switch sel.Sel.Name {
						case "Tags":
							tagAssigns = append(tagAssigns, n)
						case "Kinds", "IDs":
							withKinds[id.Name] = true
						}
					}
					continue
				}
				id, ok := lhs.(*ast.Ident)
				if !ok || i >= len(n.Rhs) {
					continue
				}
				if lit, ok := n.Rhs[i].(*ast.CompositeLit); ok && isFilterType(lit.Type) {
					filters[id.Name] = true
					if hasKey(lit, "Kinds") || hasKey(lit, "IDs") {
						withKinds[id.Name] = true
					}
				}
			}
		}
		return true
	})
	for _, a := range tagAssigns {
		for _, lhs := range a.Lhs {
			sel, ok := lhs.(*ast.SelectorExpr)
			if !ok || sel.Sel.Name != "Tags" {
				continue
			}
			// Only filters: event.Tags = ... is an event's own tags.
			if id := sel.X.(*ast.Ident); filters[id.Name] && !withKinds[id.Name] {
				report(a)
			}
		}
	}
}

// filterLits returns lit itself when it is a nostr.Filter, or its elements
// when it is a []nostr.Filter written with elided element types.
func filterLits(lit *ast.CompositeLit) []*ast.CompositeLit {
	if isFilterType(lit.Type) {
		return []*ast.CompositeLit{lit}
	}
	arr, ok := lit.Type.(*ast.ArrayType)
	if !ok || !isFilterType(arr.Elt) {
		return nil
	}
	var out []*ast.CompositeLit
	for _, e := range lit.Elts {
		if el, ok := e.(*ast.CompositeLit); ok && el.Type == nil {
			out = append(out, el)
		}
	}
	return out
}

func isFilterType(e ast.Expr) bool {
	sel, ok := e.(*ast.SelectorExpr)
	if !ok || sel.Sel.Name != "Filter" {
		return false
	}
	pkg, ok := sel.X.(*ast.Ident)
	return ok && pkg.Name == "nostr"
}

func hasKey(lit *ast.CompositeLit, key string) bool {
	for _, e := range lit.Elts {
		if kv, ok := e.(*ast.KeyValueExpr); ok {
			if k, ok := kv.Key.(*ast.Ident); ok && k.Name == key {
				return true
			}
		}
	}
	return false
}
