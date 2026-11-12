// Copyright 2026 BitWise Media Group Ltd
// SPDX-License-Identifier: MIT

package site

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"gocloud.dev/blob/memblob"
)

func TestValidName(t *testing.T) {
	for _, ok := range []string{"a", "docs", "github-arc-app-manifests", "a.b_c-d", "0", strings.Repeat("a", 100)} {
		if err := ValidName(ok); err != nil {
			t.Errorf("ValidName(%q) = %v", ok, err)
		}
	}
	for _, bad := range []string{
		"", "_", "_x", ".", "..", ".git", "-x", "Docs", "a/b", "a b", "a\\b", strings.Repeat("a", 101), "é",
	} {
		if ValidName(bad) == nil {
			t.Errorf("ValidName(%q) accepted", bad)
		}
	}
}

func TestDeployID(t *testing.T) {
	at := time.Date(2026, 11, 12, 13, 14, 15, 0, time.FixedZone("x", 3600))
	got, err := NewDeployID(at, "ABCDEF0123456789")
	if err != nil || got != "20261112121415-abcdef0" {
		t.Errorf("NewDeployID = %q, %v", got, err)
	}
	if got, _ := NewDeployID(at, ""); got != "20261112121415-local" {
		t.Errorf("empty commit = %q", got)
	}
	if _, err := NewDeployID(at, "../x"); err == nil {
		t.Error("unsafe commit accepted")
	}
	ts, err := DeployTime(got)
	if err != nil || !ts.Equal(at) {
		t.Errorf("DeployTime = %v, %v", ts, err)
	}
	for _, bad := range []string{"", "x", "2026-abc", "20261112121415", "20261112121415-", "20261112121415-ABC"} {
		if ValidDeployID(bad) {
			t.Errorf("ValidDeployID(%q)", bad)
		}
	}
}

func TestMetaRoundTrip(t *testing.T) {
	ctx := context.Background()
	b := memblob.OpenBucket(nil)
	if _, err := ReadMeta(ctx, b, "docs"); !errors.Is(err, ErrNoSite) {
		t.Errorf("missing pointer: %v", err)
	}
	m := &Meta{Deploy: "20260101000000-abc1234", Description: "d", Updated: time.Unix(0, 0).UTC()}
	if err := WriteMeta(ctx, b, "docs", m); err != nil {
		t.Fatal(err)
	}
	got, err := ReadMeta(ctx, b, "docs")
	if err != nil || got.Deploy != m.Deploy || got.Title != "docs" {
		t.Errorf("ReadMeta = %+v, %v (the title defaults to the name)", got, err)
	}
	_ = b.WriteAll(ctx, MetaKey("bad"), []byte(`{"deploy":"../../x"}`), nil)
	if _, err := ReadMeta(ctx, b, "bad"); err == nil {
		t.Error("a pointer to a non-deploy-id accepted")
	}
}

func TestList(t *testing.T) {
	ctx := context.Background()
	b := memblob.OpenBucket(nil)
	for _, k := range []string{
		"sites/b/site.json", "sites/a/deploys/20260101000000-abc/index.html",
		"sites/a/deploys/20260102000000-abc/index.html", "sites/a/deploys/junk/x",
		"sites/_hidden/site.json", "sites/UPPER/site.json", "other/x",
	} {
		_ = b.WriteAll(ctx, k, []byte("x"), nil)
	}
	sites, _ := ListSites(ctx, b)
	if strings.Join(sites, ",") != "a,b" {
		t.Errorf("ListSites = %v", sites)
	}
	ids, _ := ListDeploys(ctx, b, "a")
	if strings.Join(ids, ",") != "20260101000000-abc,20260102000000-abc" {
		t.Errorf("ListDeploys = %v", ids)
	}
}
