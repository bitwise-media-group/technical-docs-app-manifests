# Copyright 2026 BitWise Media Group Ltd
# SPDX-License-Identifier: MIT
#
# technical-docs-app-manifests - tldr, the private documentation host for the
# platform clusters: a Go server (images/tldr) that serves every project's
# docs site from a bucket behind dex, plus its manifests, packaged as a
# cosign-signed OCI artifact (oci://<registry>/manifests/tldr) whose builds the
# seed picks on every terraform apply and flux deploys. The out-of-cluster
# halves (the bucket, its IAM grants, the seed itself) are the
# modules/{aws,google} terraform modules, which install tldr onto a cluster
# through the cluster modules' modules/application.
#
# Everything lives in mise tasks: the shared toolchain submodule at .mise/
# provides the pinned tools, the common lint contract and the containers
# archetype's build and publish tasks (selected in the root mise.toml), and
# tasks.toml carries the Go gates and the validation surface. This Makefile is
# only the thin forwarding shim - `make <task>` == `mise run <task>`.
include .mise/archetypes/containers/include.mk
