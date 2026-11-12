// Copyright 2026 BitWise Media Group Ltd
// SPDX-License-Identifier: MIT

package server

import (
	"bytes"
	"embed"
	"html/template"
	"net/http"
	"strconv"
	"strings"
)

//go:embed assets
var assets embed.FS

var (
	css   = template.CSS(mustRead("assets/style.css"))
	pages = template.Must(template.New("").Funcs(template.FuncMap{"lower": strings.ToLower}).
		ParseFS(assets, "assets/index.html.tmpl", "assets/404.html.tmpl"))
)

func mustRead(name string) string {
	b, err := assets.ReadFile(name)
	if err != nil {
		panic(err)
	}
	return string(b)
}

type pageData struct {
	CSS   template.CSS
	Sites []Listing
	Auth  bool
}

// authed reports whether the request carries a session, for the sign-out
// link; the page itself is already behind the Authenticator.
func authed(r *http.Request) bool {
	_, err := r.Cookie("tldr_session")
	return err == nil
}

func render(w http.ResponseWriter, r *http.Request, name string, status int, data pageData) {
	var buf bytes.Buffer
	if err := pages.ExecuteTemplate(&buf, name, data); err != nil {
		http.Error(w, "template error", http.StatusInternalServerError)
		return
	}
	h := w.Header()
	h.Set("Content-Type", "text/html; charset=utf-8")
	h.Set("Cache-Control", "private, no-cache")
	h.Set("Content-Length", strconv.Itoa(buf.Len()))
	w.WriteHeader(status)
	if r.Method != http.MethodHead {
		_, _ = w.Write(buf.Bytes())
	}
}

func renderIndex(w http.ResponseWriter, r *http.Request, sites []Listing) {
	render(w, r, "index.html.tmpl", http.StatusOK, pageData{CSS: css, Sites: sites, Auth: authed(r)})
}

func renderNotFound(w http.ResponseWriter, r *http.Request) {
	render(w, r, "404.html.tmpl", http.StatusNotFound, pageData{CSS: css, Auth: authed(r)})
}
