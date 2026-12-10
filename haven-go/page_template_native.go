//go:build !(js && wasm)

package main

import (
	"fmt"
	"html/template"
	"net/http"
)

// pageTemplate is a relay home page read from templates/ on disk. The browser
// build has no such files and leaves html/template out (page_template_wasm.go).
type pageTemplate = template.Template

func loadPageTemplate(path string) (*pageTemplate, error) { return template.ParseFiles(path) }

var fallbackTemplate = template.Must(template.New("fallback").Parse(fallbackPageHTML))

func renderFallbackPage(w http.ResponseWriter, relayName, relayDescription, relayURL string) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	data := struct {
		RelayName        string
		RelayDescription string
		RelayURL         string
	}{
		RelayName:        relayName,
		RelayDescription: relayDescription,
		RelayURL:         relayURL,
	}
	if err := fallbackTemplate.Execute(w, data); err != nil {
		// Last resort: plain text
		w.Header().Set("Content-Type", "text/plain")
		fmt.Fprintf(w, "%s — %s\n%s\n", relayName, relayDescription, relayURL)
	}
}
