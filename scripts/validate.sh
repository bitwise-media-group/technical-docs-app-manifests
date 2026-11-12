#!/usr/bin/env bash
# Copyright 2026 BitWise Media Group Ltd
# SPDX-License-Identifier: MIT

# Render and validate everything a cluster would apply from this image, once
# per cloud tree and signing mode ({aws,google} x {keyless,keyed}):
#   1. kustomize-build the cloud's tree (common + the cloud overlay)
#   2. substitute cluster-vars AND tldr-vars the way the seeded Kustomization
#      does (postBuild.substituteFrom), faithfully to the controller's
#      roundtrip - so an empty var that would become null on a cluster
#      becomes null (and fails) here, and a var neither ConfigMap publishes
#      fails strict substitution (the toolchain's flux-substitute.sh)
#   3. render every ResourceSet with sample inputs (flux-operator CLI)
#   4. hold the rendered objects to the image and route guards below
#   5. kubeconform the results against Flux + flux-operator + CRD schemas
#      (the toolchain's kubeconform.sh)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/.build"
# The containers archetype's Flux helpers: postBuild substitution with the
# strict check and null guard, and kubeconform with the house schema catalog.
HELPERS="$ROOT/.mise/archetypes/containers/scripts"
rm -rf "$BUILD" && mkdir -p "$BUILD"

command -v kustomize >/dev/null || { echo "kustomize not found" >&2; exit 1; }
command -v kubeconform >/dev/null || { echo "kubeconform not found" >&2; exit 1; }
command -v flux-operator >/dev/null || { echo "flux-operator CLI not found" >&2; exit 1; }
command -v yq >/dev/null || { echo "yq not found" >&2; exit 1; }

substitute() { # substitute <in-file> <out-file>
  "$HELPERS/flux-substitute.sh" "$1" "$2"
}

# Every ResourceSet-bearing source file needs a fixture at
# tests/inputs/<common|tree>/<file>[.<variant>].yaml; each variant renders
# the same ResourceSet with a different input set. Two fixture shapes: a
# plain list of input sets (--inputs-from), or Static
# ResourceSetInputProvider manifests (--inputs-from-provider), which shape
# the inputs exactly as the real provider does.
render_resourcesets() { # render_resourcesets <tree> <out-dir>
  local tree="$1" out="$2" src scope file inputs variant vbase inputs_flag
  for src in "$ROOT/manifests/common"/*.yaml "$ROOT/manifests/$tree"/*.yaml; do
    grep -q '^kind: ResourceSet$' "$src" || continue
    scope="$(basename "$(dirname "$src")")"
    file="$(basename "$src" .yaml)"
    substitute "$src" "$out/src-$scope-$file.yaml"
    yq 'select(.kind == "ResourceSet")' "$out/src-$scope-$file.yaml" > "$out/rs-$scope-$file.yaml"
    [[ -f "$ROOT/tests/inputs/$scope/$file.yaml" ]] || { echo "missing test inputs tests/inputs/$scope/$file.yaml for $src" >&2; exit 1; }
    for inputs in "$ROOT/tests/inputs/$scope/$file"*.yaml; do
      vbase="$(basename "$inputs" .yaml)"
      [[ "$vbase" =~ ^${file}(\.[A-Za-z0-9-]+)?$ ]] || continue
      variant="$vbase"
      inputs_flag="--inputs-from"
      grep -q '^kind: ResourceSetInputProvider$' "$inputs" && inputs_flag="--inputs-from-provider"
      if ! flux-operator build resourceset -f "$out/rs-$scope-$file.yaml" "$inputs_flag" "$inputs" \
        > "$out/rendered-$scope-$variant.yaml" 2> "$out/rendered-$scope-$variant.err"; then
        grep -q "no objects were generated" "$out/rendered-$scope-$variant.err" \
          || { cat "$out/rendered-$scope-$variant.err" >&2; exit 1; }
        : > "$out/rendered-$scope-$variant.yaml"
      fi
      rm -f "$out/rendered-$scope-$variant.err"
    done
  done
}

# The image guard. Every pod the image renders - the server Deployment and
# the cleanup CronJob - must run this repo's own server image from the
# platform registry under a stable vX.Y.Z tag (the tldr-image provider's
# pick): verify-tldr-signature verifies exactly that repository against this
# repo's identity, so any other image would fall to the platform identity
# and fail, and a moving tag could never be re-published at a new digest.
check_images() { # check_images <out-dir>
  local rendered="$1/rendered-common-resourceset.yaml" images bad
  images="$(yq '
    select(.kind == "Deployment") | .spec.template.spec | ((.initContainers // [])[], .containers[]) | .image
  ' "$rendered" | grep -v '^---$' || true)"
  images+=$'\n'"$(yq '
    select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec | ((.initContainers // [])[], .containers[]) | .image
  ' "$rendered" | grep -v '^---$' || true)"
  images="$(printf '%s\n' "$images" | grep -v '^$' | sort -u)"
  [[ -n "$images" ]] || { echo "image guard: no pod images rendered in $rendered" >&2; exit 1; }
  bad="$(printf '%s\n' "$images" | grep -Ev "^${PLATFORM_REGISTRY//./\\.}/images/tldr:v[0-9]+\.[0-9]+\.[0-9]+$" || true)"
  [[ -z "$bad" ]] || { echo "image guard: images other than ${PLATFORM_REGISTRY}/images/tldr:vX.Y.Z: $bad" >&2; exit 1; }
}

# The route guard. The server is reachable only at <TLDR_HOST>.<PLATFORM_DOMAIN>
# (the gateway's wildcard listener and certificate cover nothing else), and
# the sign-in only works when dex's registered redirect URI, the server's
# --external-url and the route's hostname all name the same origin.
check_route() { # check_route <out-dir>
  local rendered="$1/rendered-common-resourceset.yaml" want host redirect external
  want="${TLDR_HOST}.${PLATFORM_DOMAIN}"
  host="$(yq 'select(.kind == "HTTPRoute") | .spec.hostnames | join(",")' "$rendered" | grep -v '^---$')"
  [[ "$host" == "$want" ]] || { echo "route guard: HTTPRoute hostnames '$host', want '$want'" >&2; exit 1; }
  [[ "$host" == *".${PLATFORM_DOMAIN}" ]] || { echo "route guard: '$host' is not under PLATFORM_DOMAIN" >&2; exit 1; }
  redirect="$(yq 'select(.kind == "DexClient") | .spec.redirectURIs | join(",")' "$rendered" | grep -v '^---$')"
  [[ "$redirect" == "https://$want/_/auth/callback" ]] || { echo "route guard: DexClient redirect '$redirect' does not match https://$want/_/auth/callback" >&2; exit 1; }
  external="$(yq 'select(.kind == "Deployment") | .spec.template.spec.containers[0].args[] | select(test("^--external-url="))' "$rendered" | grep -v '^---$')"
  [[ "$external" == "--external-url=https://$want" ]] || { echo "route guard: server $external does not match https://$want" >&2; exit 1; }
}

run_pass() { # run_pass <tree> <mode>
  local tree="$1" mode="$2" out
  out="$BUILD/$tree-$mode"
  mkdir -p "$out"
  echo ">> [$tree/$mode] building manifests/$tree"
  kustomize build "$ROOT/manifests/$tree" > "$out/raw.yaml"
  substitute "$out/raw.yaml" "$out/deploy.yaml"
  echo ">> [$tree/$mode] rendering resourcesets with sample inputs"
  render_resourcesets "$tree" "$out"
  check_images "$out"
  check_route "$out"
}

# The null guard is the regression fence for a bug class local rendering
# used to hide; prove it still fires before trusting a green run.
echo ">> null-guard self-test"
"$HELPERS/flux-substitute.sh" --self-test

for tree in aws google; do
  for mode in keyless keyed; do
    # Each pass runs in a subshell so one cloud's env can never leak into
    # the other's render - absence of the other cloud's vars is part of
    # what is being tested.
    (
      set -a
      # shellcheck disable=SC1090
      source "$ROOT/tests/$tree.env"
      # shellcheck disable=SC1091
      source "$ROOT/tests/tldr-vars.env"
      if [[ -f "$ROOT/tests/tldr-vars.$tree.env" ]]; then
        # shellcheck disable=SC1090
        source "$ROOT/tests/tldr-vars.$tree.env"
      fi
      if [[ "$mode" == "keyed" ]]; then
        # shellcheck disable=SC1090
        source "$ROOT/tests/$tree.keyed.env"
        # the keyed passes double as the other side of the application's
        # settings - see the fixture's header
        # shellcheck disable=SC1091
        source "$ROOT/tests/tldr-vars.keyed.env"
      fi
      set +a
      run_pass "$tree" "$mode"
    )
  done
done

echo ">> kubeconform"
# CRD schemas are vendored under tests/schemas (converted from upstream CRDs);
# refresh with: curl <crd-yaml> | yq -o=json '.spec.versions[0].schema.openAPIV3Schema'
# Nothing is skipped (KUBECONFORM_SKIP empty): this image ships no CRDs.
KUBECONFORM_SCHEMAS="$ROOT/tests/schemas" KUBECONFORM_SKIP="" "$HELPERS/kubeconform.sh" \
  "$BUILD"/*/deploy.yaml "$BUILD"/*/rendered-*.yaml

echo ">> validation clean"
