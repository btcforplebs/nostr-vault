//go:build js && wasm

package main

import (
	"errors"
	"html"
	"io"
	"net/http"
	"strings"
)

// The browser has no templates/ directory, so loadPageTemplate always failed
// here and every page fell back to renderFallbackPage. This keeps that
// behaviour without linking html/template: text/template looks methods up by
// name through reflect, which stops the linker from dropping any exported
// method of any type in the binary.

var errNoPageTemplates = errors.New("no page templates in the browser build")

type pageTemplate struct{}

func loadPageTemplate(string) (*pageTemplate, error) { return nil, errNoPageTemplates }

func (*pageTemplate) Execute(io.Writer, any) error { return errNoPageTemplates }

// renderFallbackPage fills the same page as the native build. Every field
// sits in HTML text, where html.EscapeString escapes what html/template does.
func renderFallbackPage(w http.ResponseWriter, relayName, relayDescription, relayURL string) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	page := strings.NewReplacer(
		"{{.RelayName}}", html.EscapeString(relayName),
		"{{.RelayDescription}}", html.EscapeString(relayDescription),
		"{{.RelayURL}}", html.EscapeString(relayURL),
	).Replace(fallbackPageHTML)
	io.WriteString(w, page)
}
