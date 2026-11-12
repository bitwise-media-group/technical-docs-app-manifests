// Copyright 2026 BitWise Media Group Ltd
// SPDX-License-Identifier: MIT

// Package content maps object keys to the Content-Type and Cache-Control a
// static site needs. publish stamps the type on every upload and serve
// prefers the extension over whatever the object carries, so a site renders
// the same whichever wrote it - and the table does not depend on the host's
// mime.types (distroless ships none).
package content

import (
	"mime"
	"path"
	"regexp"
	"strings"
)

var types = map[string]string{
	".html":        "text/html; charset=utf-8",
	".htm":         "text/html; charset=utf-8",
	".css":         "text/css; charset=utf-8",
	".js":          "text/javascript; charset=utf-8",
	".mjs":         "text/javascript; charset=utf-8",
	".json":        "application/json",
	".map":         "application/json",
	".webmanifest": "application/manifest+json",
	".xml":         "application/xml",
	".txt":         "text/plain; charset=utf-8",
	".md":          "text/markdown; charset=utf-8",
	".svg":         "image/svg+xml",
	".png":         "image/png",
	".jpg":         "image/jpeg",
	".jpeg":        "image/jpeg",
	".gif":         "image/gif",
	".webp":        "image/webp",
	".avif":        "image/avif",
	".ico":         "image/x-icon",
	".woff":        "font/woff",
	".woff2":       "font/woff2",
	".ttf":         "font/ttf",
	".otf":         "font/otf",
	".pdf":         "application/pdf",
	".wasm":        "application/wasm",
	".gz":          "application/gzip",
	".zip":         "application/zip",
	".mp4":         "video/mp4",
	".webm":        "video/webm",
}

// TypeOf returns the Content-Type for key by extension, or "" when the
// extension is unknown.
func TypeOf(key string) string {
	ext := strings.ToLower(path.Ext(key))
	if t, ok := types[ext]; ok {
		return t
	}
	return mime.TypeByExtension(ext)
}

// IsHTML reports whether a Content-Type is HTML.
func IsHTML(contentType string) bool {
	return strings.HasPrefix(contentType, "text/html")
}

// hashed matches a fingerprinted asset name, the shape bundlers emit
// (bundle.f1e2d3c4.min.js, main.1a2b3c4d5e6f.css): a dot-delimited segment
// of at least 8 hex digits before the extension.
var hashed = regexp.MustCompile(`\.[0-9a-f]{8,}\.`)

// CacheControl is the Cache-Control for a served object. Everything is
// private (it sits behind a login). HTML revalidates on every load, so a
// publish shows up on the next navigation; a fingerprinted asset never
// changes under its name, so it is cached for a year; anything else for five
// minutes.
func CacheControl(key, contentType string) string {
	switch {
	case IsHTML(contentType):
		return "private, no-cache"
	case hashed.MatchString(path.Base(key)):
		return "private, max-age=31536000, immutable"
	default:
		return "private, max-age=300"
	}
}
