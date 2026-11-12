// Copyright 2026 BitWise Media Group Ltd
// SPDX-License-Identifier: MIT

// Package auth puts tldr behind dex: the OIDC authorization code flow with
// PKCE, and a stateless session in an AES-GCM sealed cookie.
//
// The client is the DexClient the manifests ship; dex-client-controller
// writes its credentials to the tldr-dex-client Secret (issuer, clientID,
// clientSecret), which the Deployment mounts as files. The session cookie
// carries sub, email, the allowed groups the user holds and an expiry; past
// it the next request runs the flow again (silently, while the user's dex
// session lives). There is no server-side state, so any replica serves any
// request.
package auth

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"html/template"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/coreos/go-oidc/v3/oidc"
	"golang.org/x/oauth2"
)

const (
	// CallbackPath and LogoutPath are the server's auth endpoints; the
	// DexClient's redirect URI is <external URL>/_/auth/callback.
	CallbackPath = "/_/auth/callback"
	LogoutPath   = "/_/auth/logout"

	sessionCookie = "tldr_session"
	loginCookie   = "tldr_login"
	loginTTL      = 10 * time.Minute
)

// Config configures an Authenticator.
type Config struct {
	// Issuer, ClientID and ClientSecret identify the DexClient.
	Issuer       string
	ClientID     string
	ClientSecret string
	// ExternalURL is where users reach tldr (https://oss.<domain>); the
	// redirect URI is derived from it.
	ExternalURL string
	// AllowedGroups, when non-empty, admits only users holding at least one
	// of them. Empty admits every user dex authenticates (dex's connectors
	// already restrict sign-in to the org).
	AllowedGroups []string
	// SessionTTL bounds a session; the user signs in again after it.
	SessionTTL time.Duration
	// HTTPClient reaches the issuer (tests inject their fake's client).
	HTTPClient *http.Client
	Logger     *slog.Logger
	// Now is the clock (tests).
	Now func() time.Time
}

// ConfigFromDir reads issuer, clientID and clientSecret from the files of a
// mounted DexClient Secret.
func ConfigFromDir(dir string) (Config, error) {
	read := func(name string) (string, error) {
		b, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil {
			return "", err
		}
		v := strings.TrimSpace(string(b))
		if v == "" {
			return "", fmt.Errorf("%s is empty", filepath.Join(dir, name))
		}
		return v, nil
	}
	var c Config
	var err error
	if c.Issuer, err = read("issuer"); err != nil {
		return c, err
	}
	if c.ClientID, err = read("clientID"); err != nil {
		return c, err
	}
	if c.ClientSecret, err = read("clientSecret"); err != nil {
		return c, err
	}
	return c, nil
}

// Session is what the sealed session cookie carries.
type Session struct {
	Subject string    `json:"sub"`
	Email   string    `json:"email,omitempty"`
	Groups  []string  `json:"groups,omitempty"`
	Expires time.Time `json:"exp"`
}

type login struct {
	State    string    `json:"state"`
	Verifier string    `json:"verifier"`
	Nonce    string    `json:"nonce"`
	Return   string    `json:"return"`
	Expires  time.Time `json:"exp"`
}

// Authenticator guards handlers with a dex sign-in.
type Authenticator struct {
	cfg    Config
	seal   *sealer
	secure bool
	log    *slog.Logger

	// The provider is discovered lazily (and retried) so a replica that
	// starts before dex is reachable still serves health checks.
	mu       sync.Mutex
	oauth    *oauth2.Config
	verifier *oidc.IDTokenVerifier
}

// New validates cfg and builds an Authenticator. It does not contact the
// issuer.
func New(cfg Config) (*Authenticator, error) {
	if cfg.Issuer == "" || cfg.ClientID == "" {
		return nil, errors.New("auth: issuer and client ID are required")
	}
	u, err := url.Parse(cfg.ExternalURL)
	if err != nil || u.Host == "" || (u.Scheme != "https" && u.Scheme != "http") || (u.Path != "" && u.Path != "/") {
		return nil, fmt.Errorf("auth: external URL %q must be an http(s) origin", cfg.ExternalURL)
	}
	cfg.ExternalURL = strings.TrimSuffix(cfg.ExternalURL, "/")
	if cfg.SessionTTL <= 0 {
		cfg.SessionTTL = time.Hour
	}
	if cfg.HTTPClient == nil {
		cfg.HTTPClient = &http.Client{Timeout: 10 * time.Second}
	}
	if cfg.Logger == nil {
		cfg.Logger = slog.Default()
	}
	if cfg.Now == nil {
		cfg.Now = time.Now
	}
	s, err := newSealer(cfg.ClientSecret)
	if err != nil {
		return nil, fmt.Errorf("auth: %w", err)
	}
	return &Authenticator{cfg: cfg, seal: s, secure: u.Scheme == "https", log: cfg.Logger}, nil
}

func (a *Authenticator) provider(ctx context.Context) (*oauth2.Config, *oidc.IDTokenVerifier, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.oauth != nil {
		return a.oauth, a.verifier, nil
	}
	ctx = oidc.ClientContext(ctx, a.cfg.HTTPClient)
	p, err := oidc.NewProvider(ctx, a.cfg.Issuer)
	if err != nil {
		return nil, nil, fmt.Errorf("discover %s: %w", a.cfg.Issuer, err)
	}
	a.oauth = &oauth2.Config{
		ClientID:     a.cfg.ClientID,
		ClientSecret: a.cfg.ClientSecret,
		Endpoint:     p.Endpoint(),
		RedirectURL:  a.cfg.ExternalURL + CallbackPath,
		Scopes:       []string{oidc.ScopeOpenID, "email", "profile", "groups"},
	}
	a.verifier = p.Verifier(&oidc.Config{ClientID: a.cfg.ClientID, Now: a.cfg.Now})
	return a.oauth, a.verifier, nil
}

// Handles reports whether path is one of the Authenticator's own endpoints.
func Handles(path string) bool { return path == CallbackPath || path == LogoutPath }

// ServeHTTP serves the callback and logout endpoints.
func (a *Authenticator) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch r.URL.Path {
	case CallbackPath:
		a.callback(w, r)
	case LogoutPath:
		a.clear(w, sessionCookie, "/")
		page(w, http.StatusOK, "Signed out", "You have signed out of the documentation index.", "/", "Sign in again")
	default:
		http.NotFound(w, r)
	}
}

// Require admits requests with a valid session and starts a sign-in for the
// rest. Only navigations are redirected to dex: paths in api (JSON
// endpoints), and any request a browser marks as something other than a
// navigation (a fetch, an image, a script), get a bare 401 instead. A
// redirect is no use to them, and each would start a sign-in of its own,
// overwriting the login cookie of the navigation that is actually signing
// in.
func (a *Authenticator) Require(next http.Handler, api func(path string) bool) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if s, ok := a.session(r); ok {
			if !a.allowed(s.Groups) {
				page(w, http.StatusForbidden, "Access denied",
					"Your account is not in a group allowed to read this documentation.", LogoutPath, "Sign out")
				return
			}
			next.ServeHTTP(w, r)
			return
		}
		if (api != nil && api(r.URL.Path)) || !navigation(r) {
			w.Header().Set("Cache-Control", "no-store")
			http.Error(w, "authentication required", http.StatusUnauthorized)
			return
		}
		a.begin(w, r)
	})
}

// navigation reports whether r may be a top-level navigation. Browsers mark
// every request with Sec-Fetch-Mode; a client that sends none (curl, an old
// browser) is given the benefit of the doubt.
func navigation(r *http.Request) bool {
	mode := r.Header.Get("Sec-Fetch-Mode")
	return mode == "" || mode == "navigate"
}

func (a *Authenticator) session(r *http.Request) (*Session, bool) {
	c, err := r.Cookie(sessionCookie)
	if err != nil {
		return nil, false
	}
	var s Session
	if err := a.seal.open(sessionCookie, c.Value, &s); err != nil {
		return nil, false
	}
	if !a.cfg.Now().Before(s.Expires) || s.Subject == "" {
		return nil, false
	}
	return &s, true
}

// allowed reports whether groups admit the user. The session only ever
// carries allowed groups (see grant), but the allow-list is re-checked so a
// narrowed list takes effect on the next request, not the next sign-in.
func (a *Authenticator) allowed(groups []string) bool {
	if len(a.cfg.AllowedGroups) == 0 {
		return true
	}
	for _, g := range groups {
		if slices.Contains(a.cfg.AllowedGroups, g) {
			return true
		}
	}
	return false
}

// grant narrows a user's groups to the allowed ones: the cookie stays small
// however many groups the directory returns.
func (a *Authenticator) grant(groups []string) []string {
	var out []string
	for _, g := range groups {
		if slices.Contains(a.cfg.AllowedGroups, g) {
			out = append(out, g)
		}
	}
	return out
}

func (a *Authenticator) begin(w http.ResponseWriter, r *http.Request) {
	oc, _, err := a.provider(r.Context())
	if err != nil {
		a.log.Error("oidc discovery failed", "err", err)
		page(w, http.StatusServiceUnavailable, "Sign-in unavailable",
			"The identity provider could not be reached. Try again shortly.", "", "")
		return
	}
	l := login{
		State:    random(),
		Verifier: oauth2.GenerateVerifier(),
		Nonce:    random(),
		Return:   SafeReturn(r.URL.RequestURI()),
		Expires:  a.cfg.Now().Add(loginTTL),
	}
	if err := a.set(w, loginCookie, CallbackPath, l, loginTTL); err != nil {
		a.log.Error("seal login cookie", "err", err)
		http.Error(w, "internal error", http.StatusInternalServerError)
		return
	}
	target := oc.AuthCodeURL(l.State, oauth2.S256ChallengeOption(l.Verifier), oidc.Nonce(l.Nonce))
	http.Redirect(w, r, target, http.StatusFound)
}

func (a *Authenticator) callback(w http.ResponseWriter, r *http.Request) {
	fail := func(status int, msg string, err error) {
		a.log.Warn("sign-in failed", "reason", msg, "err", err)
		page(w, status, "Sign-in failed", msg, "/", "Try again")
	}
	c, err := r.Cookie(loginCookie)
	if err != nil {
		fail(http.StatusBadRequest, "The sign-in expired or was started in another browser.", err)
		return
	}
	a.clear(w, loginCookie, CallbackPath)
	var l login
	if err := a.seal.open(loginCookie, c.Value, &l); err != nil || !a.cfg.Now().Before(l.Expires) {
		fail(http.StatusBadRequest, "The sign-in expired or was started in another browser.", err)
		return
	}
	q := r.URL.Query()
	if e := q.Get("error"); e != "" {
		fail(http.StatusForbidden, "The identity provider refused the sign-in.", errors.New(e))
		return
	}
	if q.Get("state") == "" || q.Get("state") != l.State {
		fail(http.StatusBadRequest, "The sign-in response did not match the request.", nil)
		return
	}
	oc, verifier, err := a.provider(r.Context())
	if err != nil {
		fail(http.StatusServiceUnavailable, "The identity provider could not be reached.", err)
		return
	}
	ctx := oidc.ClientContext(r.Context(), a.cfg.HTTPClient)
	tok, err := oc.Exchange(ctx, q.Get("code"), oauth2.VerifierOption(l.Verifier))
	if err != nil {
		fail(http.StatusBadGateway, "The sign-in code could not be redeemed.", err)
		return
	}
	raw, ok := tok.Extra("id_token").(string)
	if !ok {
		fail(http.StatusBadGateway, "The identity provider returned no ID token.", nil)
		return
	}
	idt, err := verifier.Verify(ctx, raw)
	if err != nil {
		fail(http.StatusBadGateway, "The ID token did not verify.", err)
		return
	}
	if idt.Nonce != l.Nonce {
		fail(http.StatusBadRequest, "The ID token was not issued for this sign-in.", nil)
		return
	}
	var claims struct {
		Email  string   `json:"email"`
		Groups []string `json:"groups"`
	}
	if err := idt.Claims(&claims); err != nil {
		fail(http.StatusBadGateway, "The ID token's claims could not be read.", err)
		return
	}
	if !a.allowed(claims.Groups) {
		a.log.Info("sign-in denied by group", "sub", idt.Subject, "email", claims.Email)
		page(w, http.StatusForbidden, "Access denied",
			"Your account is not in a group allowed to read this documentation.", "", "")
		return
	}
	s := Session{
		Subject: idt.Subject,
		Email:   claims.Email,
		Groups:  a.grant(claims.Groups),
		Expires: a.cfg.Now().Add(a.cfg.SessionTTL),
	}
	if err := a.set(w, sessionCookie, "/", s, a.cfg.SessionTTL); err != nil {
		a.log.Error("seal session cookie", "err", err)
		http.Error(w, "internal error", http.StatusInternalServerError)
		return
	}
	a.log.Info("signed in", "sub", s.Subject, "email", s.Email)
	http.Redirect(w, r, SafeReturn(l.Return), http.StatusFound)
}

func (a *Authenticator) set(w http.ResponseWriter, name, path string, v any, ttl time.Duration) error {
	val, err := a.seal.seal(name, v)
	if err != nil {
		return err
	}
	http.SetCookie(w, &http.Cookie{
		Name:     name,
		Value:    val,
		Path:     path,
		MaxAge:   int(ttl.Seconds()),
		Secure:   a.secure,
		HttpOnly: true,
		SameSite: http.SameSiteLaxMode,
	})
	return nil
}

func (a *Authenticator) clear(w http.ResponseWriter, name, path string) {
	http.SetCookie(w, &http.Cookie{
		Name: name, Value: "", Path: path, MaxAge: -1,
		Secure: a.secure, HttpOnly: true, SameSite: http.SameSiteLaxMode,
	})
}

// SafeReturn returns s if it is a same-origin path (with an optional
// query), and "/" otherwise: no scheme, no host, no protocol-relative "//"
// or "/\" that a browser would read as another origin, no control bytes.
func SafeReturn(s string) string {
	if s == "" || s[0] != '/' || len(s) > 2048 {
		return "/"
	}
	if strings.HasPrefix(s, "//") || strings.HasPrefix(s, "/\\") {
		return "/"
	}
	for _, c := range s {
		if c < 0x20 || c == 0x7f || c == '\\' {
			return "/"
		}
	}
	u, err := url.Parse(s)
	if err != nil || u.Scheme != "" || u.Host != "" || u.User != nil || u.Opaque != "" {
		return "/"
	}
	if strings.HasPrefix(u.Path, CallbackPath) || strings.HasPrefix(u.Path, LogoutPath) {
		return "/"
	}
	return s
}

func random() string {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		panic(err) // crypto/rand never fails on supported platforms
	}
	return base64.RawURLEncoding.EncodeToString(b)
}

var pageTmpl = template.Must(template.New("page").Parse(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>{{.Title}}</title>
<style>
:root{--bg:#faf6f1;--fg:#1c1711;--muted:#6a5840;--accent:#a1471f}
@media (prefers-color-scheme:dark){:root{--bg:#1c1711;--fg:#faf6f1;--muted:#b0997e;--accent:#e49e72}}
body{margin:0;min-height:100vh;display:grid;place-items:center;background:var(--bg);color:var(--fg);
font:16px/1.5 "Hanken Grotesk",system-ui,sans-serif;padding:0 16px}
main{max-width:32rem}h1{font-size:1.5rem;margin:0 0 .5rem}p{color:var(--muted)}a{color:var(--accent)}
</style></head>
<body><main><h1>{{.Title}}</h1><p>{{.Message}}</p>
{{if .Link}}<p><a href="{{.Link}}">{{.LinkText}}</a></p>{{end}}</main></body></html>
`))

func page(w http.ResponseWriter, status int, title, msg, link, linkText string) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = pageTmpl.Execute(w, map[string]string{"Title": title, "Message": msg, "Link": link, "LinkText": linkText})
}
