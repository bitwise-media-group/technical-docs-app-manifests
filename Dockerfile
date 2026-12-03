# Copyright 2026 BitWise Media Group Ltd
# SPDX-License-Identifier: MIT

# The tldr server image, built by `patchy build` (patchy.yaml) for linux/amd64
# and linux/arm64. The builder runs on the build host's own platform and
# cross-compiles (pure Go, CGO off), so an arm64 image never builds under
# emulation. VERSION and COMMIT arrive as build args from patchy.yaml and are
# stamped into internal/version.
#
# distroless static is the whole runtime: nothing is exec'd, the server needs
# only CA roots (bundled) to reach dex and the bucket. Runs as uid 65532
# ("nonroot") and works under readOnlyRootFilesystem. The Deployment supplies
# the subcommand: args: ["serve", ...]; the CronJob ["cleanup", ...].

FROM --platform=$BUILDPLATFORM golang:1.27.4-trixie@sha256:0265811751813d84b20ece57dc7af6c2f9832595c5e8dc3d138f05aca9f9bf28 AS build

ARG TARGETOS
ARG TARGETARCH
ARG VERSION=dev
ARG COMMIT=unknown

WORKDIR /src
COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download

COPY cmd/ cmd/
COPY internal/ internal/
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath \
      -ldflags "-s -w \
        -X github.com/bitwise-media-group/technical-docs-app-manifests/internal/version.Version=${VERSION} \
        -X github.com/bitwise-media-group/technical-docs-app-manifests/internal/version.Commit=${COMMIT}" \
      -o /out/tldr ./cmd/tldr

FROM gcr.io/distroless/static-debian13:nonroot@sha256:25ac8f0c3b2334a9eb05452266bd4697864a8c8ef0ef71e5e6480d7f92868329

COPY --from=build /out/tldr /usr/local/bin/tldr

USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/tldr"]
