// Copyright 2026 BitWise Media Group Ltd
// SPDX-License-Identifier: MIT

// Package version carries the build metadata the Dockerfile stamps in with
// -ldflags -X.
package version

// Version and Commit are overwritten at link time; the defaults mark a build
// from a plain `go build` or `go run`.
var (
	Version = "dev"
	Commit  = "unknown"
)
