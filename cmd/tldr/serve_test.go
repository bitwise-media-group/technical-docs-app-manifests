// Copyright 2026 BitWise Media Group Ltd
// SPDX-License-Identifier: MIT

package main

import "testing"

func TestLoopbackOnly(t *testing.T) {
	for _, ok := range []string{"127.0.0.1:8080", "localhost:8080", "[::1]:8080", "127.0.0.2:1"} {
		if err := loopbackOnly(ok); err != nil {
			t.Errorf("%s refused: %v", ok, err)
		}
	}
	for _, bad := range []string{":8080", "0.0.0.0:8080", "10.0.0.1:8080", "[::]:8080", "example.com:80", "nonsense"} {
		if loopbackOnly(bad) == nil {
			t.Errorf("%s allowed", bad)
		}
	}
}

func TestSplitList(t *testing.T) {
	if got := splitList(""); len(got) != 0 {
		t.Errorf("empty = %v", got)
	}
	if got := splitList("a@x, b@x,,"); len(got) != 2 || got[1] != "b@x" {
		t.Errorf("list = %v", got)
	}
}
