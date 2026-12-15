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
#   3. render every ResourceSet (the image policy) with sample inputs
#      (flux-operator CLI)
#   4. extract the HelmRelease's values the way helm-controller merges them
#      (the tldr-values ConfigMap first, spec.values last) and hold them,
#      the OCIRepository and the rendered policy to the guards below
#   5. render tldr's chart with those values (helm template, release tldr in
#      namespace tldr) and hold the rendered workloads to the chart guards
#   6. kubeconform everything - the substituted trees, the rendered
#      ResourceSets and the rendered chart - against the Kubernetes, Flux and
#      vendored CRD schemas (the toolchain's kubeconform.sh)
#
# The chart (step 5) is TLDR_CHART when set - a local chart directory or
# packaged .tgz, e.g. a checkout of bitwise-media-group/tldr's helm/tldr -
# else the newest release the OCIRepository's range admits, pulled from
# ghcr. When neither is available the chart passes are skipped with a
# warning (the manifests passes still run); TLDR_CHART_REQUIRED=true turns
# that into a failure.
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
command -v helm >/dev/null || { echo "helm not found" >&2; exit 1; }

substitute() { # substitute <in-file> <out-file>
  "$HELPERS/flux-substitute.sh" "$1" "$2"
}

fail() { # fail <guard> <message>
  echo "$1 guard: $2" >&2
  exit 1
}

# yq over one file, with the document separators and the blank lines of a
# multi-document result dropped (a select that misses a document can still
# print an empty line for it).
query() { # query <expression> <file>
  yq "$1" "$2" | grep -v -e '^---$' -e '^$' || true
}

# The chart every pass renders, resolved once into $BUILD/chart.
resolve_chart() {
  local url semver
  CHART=""
  if [[ -n "${TLDR_CHART:-}" ]]; then
    [[ -e "$TLDR_CHART" ]] || { echo "TLDR_CHART=$TLDR_CHART does not exist" >&2; exit 1; }
    CHART="$(cd "$(dirname "$TLDR_CHART")" && pwd)/$(basename "$TLDR_CHART")"
    echo ">> chart: $CHART (TLDR_CHART)"
    return
  fi
  url="$(yq '.spec.url' "$ROOT/manifests/common/ocirepository.yaml")"
  semver="$(yq '.spec.ref.semver' "$ROOT/manifests/common/ocirepository.yaml")"
  mkdir -p "$BUILD/chart"
  if helm pull "$url" --version "$semver" --destination "$BUILD/chart" > "$BUILD/chart/pull.log" 2>&1; then
    CHART="$(ls "$BUILD"/chart/*.tgz)"
    echo ">> chart: $CHART (pulled from $url, range '$semver')"
    return
  fi
  {
    echo ">> WARNING: chart render SKIPPED - TLDR_CHART is unset and no chart in '$semver' could be pulled from $url:"
    sed 's/^/     /' "$BUILD/chart/pull.log"
    echo "   set TLDR_CHART to a local chart (e.g. a checkout of bitwise-media-group/tldr's helm/tldr) to render it"
  } >&2
  if [[ "${TLDR_CHART_REQUIRED:-false}" == "true" ]]; then
    echo "TLDR_CHART_REQUIRED=true: failing" >&2
    exit 1
  fi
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

# The HelmRelease's effective values, merged the way helm-controller does:
# each valuesFrom entry in order (here, the tldr-values ConfigMap's
# values.yaml), then spec.values on top, maps deep-merged.
extract_values() { # extract_values <out-dir>
  local out="$1" deploy="$1/deploy.yaml" cm
  query 'select(.kind == "HelmRelease" and .metadata.name == "tldr") | .spec.values' "$deploy" > "$out/values-helmrelease.yaml"
  [[ -s "$out/values-helmrelease.yaml" ]] || fail "release" "no HelmRelease tldr in $deploy"
  cm="$(query 'select(.kind == "HelmRelease" and .metadata.name == "tldr") | .spec.valuesFrom[] | select(.kind == "ConfigMap") | .name' "$deploy")"
  [[ "$cm" == "tldr-values" ]] || fail "release" "HelmRelease tldr reads values from ConfigMap(s) '$cm', want exactly tldr-values"
  query 'select(.kind == "ConfigMap" and .metadata.name == "tldr-values") | .data["values.yaml"]' "$deploy" > "$out/values-configmap.yaml"
  [[ -s "$out/values-configmap.yaml" ]] || fail "release" "ConfigMap tldr-values carries no values.yaml"
  # shellcheck disable=SC2016 # yq expression
  yq ea '. as $item ireduce ({}; . * $item)' "$out/values-configmap.yaml" "$out/values-helmrelease.yaml" > "$out/values.yaml"
}

# The release guard. The ServiceAccounts the chart renders are named after
# the release (<fullname> = tldr, tldr-cleanup), and modules/{aws,google}
# grant the bucket to exactly ns/tldr/sa/tldr and ns/tldr/sa/tldr-cleanup;
# the chart must be tldr's own, followed from ghcr and verified against
# TLDR_CHART_SUBJECT; and every tldr-vars value must reach its chart value
# with its type intact (the reason for the tldr-values ConfigMap).
check_release() { # check_release <out-dir>
  local out="$1" deploy="$1/deploy.yaml" v want
  v="$(query 'select(.kind == "HelmRelease" and .metadata.name == "tldr") | [.metadata.namespace, .spec.releaseName, .spec.chartRef.kind, .spec.chartRef.name] | join("/")' "$deploy")"
  [[ "$v" == "tldr/tldr/OCIRepository/tldr" ]] || fail "release" "HelmRelease tldr is '$v' (namespace/releaseName/chartRef), want tldr/tldr/OCIRepository/tldr"
  v="$(query 'select(.kind == "OCIRepository" and .metadata.name == "tldr") | .spec.url' "$deploy")"
  [[ "$v" == "oci://ghcr.io/bitwise-media-group/tldr/charts/tldr" ]] || fail "release" "OCIRepository tldr follows '$v'"
  v="$(query 'select(.kind == "OCIRepository" and .metadata.name == "tldr") | .spec.verify.matchOIDCIdentity[] | .subject' "$deploy")"
  [[ "$v" == "$TLDR_CHART_SUBJECT" ]] || fail "release" "OCIRepository tldr verifies subject '$v', want TLDR_CHART_SUBJECT '$TLDR_CHART_SUBJECT'"

  want="https://${TLDR_HOST}.${PLATFORM_DOMAIN}"
  [[ "$(yq '.server.externalURL' "$out/values.yaml")" == "$want" ]] || fail "values" "server.externalURL is not $want"
  [[ "$(yq '.bucket' "$out/values.yaml")" == "$TLDR_BUCKET_URL" ]] || fail "values" "bucket is not TLDR_BUCKET_URL"
  [[ "$(yq '.server.allowedGroups | tag' "$out/values.yaml")" == "!!str" ]] || fail "values" "server.allowedGroups is not a string"
  [[ "$(yq '.server.allowedGroups' "$out/values.yaml")" == "$TLDR_ALLOWED_GROUPS" ]] || fail "values" "server.allowedGroups is not TLDR_ALLOWED_GROUPS"
  [[ "$(yq '.cleanup.schedule | tag' "$out/values.yaml")" == "!!str" ]] || fail "values" "cleanup.schedule is not a string"
  [[ "$(yq '.cleanup.schedule' "$out/values.yaml")" == "$TLDR_CLEANUP_SCHEDULE" ]] || fail "values" "cleanup.schedule is not TLDR_CLEANUP_SCHEDULE"
  [[ "$(yq '.cleanup.keep | tag' "$out/values.yaml")" == "!!int" ]] || fail "values" "cleanup.keep is not an integer"
  [[ "$(yq '.cleanup.keep' "$out/values.yaml")" == "$TLDR_KEEP_DEPLOYS" ]] || fail "values" "cleanup.keep is not TLDR_KEEP_DEPLOYS"
}

# The signature guard: the rendered policy holds the tldr image to
# TLDR_IMAGE_SUBJECT keylessly in every signing mode.
check_policy() { # check_policy <out-dir>
  local rendered="$1/rendered-common-policy.yaml" v
  v="$(query 'select(.kind == "ImageValidatingPolicy") | .spec.attestors[] | select(.name == "tldr") | .cosign.keyless.identities[] | .subjectRegExp' "$rendered")"
  [[ "$v" == "$TLDR_IMAGE_SUBJECT" ]] || fail "policy" "the tldr attestor verifies subject '$v', want TLDR_IMAGE_SUBJECT '$TLDR_IMAGE_SUBJECT'"
}

# The chart guards, over the rendered chart:
#   - identities: exactly the ServiceAccounts tldr and tldr-cleanup, run by
#     the server Deployment and the cleanup CronJob respectively;
#   - images: every pod runs tldr's ghcr image under a stable vX.Y.Z tag (or
#     a digest) - verify-tldr-signature verifies exactly that repository
#     against tldr's identity, so any other image would fall to the platform
#     identity and fail;
#   - route: the server is reachable only at <TLDR_HOST>.<PLATFORM_DOMAIN>
#     (the gateway's wildcard listener and certificate cover nothing else),
#     and the sign-in only works when dex's registered redirect URI, the
#     server's --external-url and the route's hostname all name the same
#     origin;
#   - the tldr-vars settings reach the workloads' arguments verbatim;
#   - the cloud extras: the aws tree renders the CiliumNetworkPolicy and no
#     HealthCheckPolicy, the google tree the reverse.
check_chart() { # check_chart <tree> <out-dir>
  local tree="$1" chart="$2/chart.yaml" v want images bad server cleanup
  v="$(query 'select(.kind == "ServiceAccount") | .metadata.name' "$chart" | sort | tr '\n' ' ')"
  [[ "$v" == "tldr tldr-cleanup " ]] || fail "chart" "ServiceAccounts are '$v', want 'tldr tldr-cleanup'"
  server='select(.kind == "Deployment") | .spec.template.spec'
  cleanup='select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec'
  [[ "$(query "$server | .serviceAccountName" "$chart")" == "tldr" ]] || fail "chart" "the server does not run as ServiceAccount tldr"
  [[ "$(query "$cleanup | .serviceAccountName" "$chart")" == "tldr-cleanup" ]] || fail "chart" "the cleanup job does not run as ServiceAccount tldr-cleanup"

  images="$( (query "$server | ((.initContainers // [])[], .containers[]) | .image" "$chart"
    query "$cleanup | ((.initContainers // [])[], .containers[]) | .image" "$chart") | grep -v '^$' | sort -u)"
  [[ -n "$images" ]] || fail "image" "no pod images rendered in $chart"
  bad="$(printf '%s\n' "$images" | grep -Ev '^ghcr\.io/bitwise-media-group/tldr(:v[0-9]+\.[0-9]+\.[0-9]+|@sha256:[0-9a-f]{64})$' || true)"
  [[ -z "$bad" ]] || fail "image" "images other than ghcr.io/bitwise-media-group/tldr:vX.Y.Z: $bad"

  want="${TLDR_HOST}.${PLATFORM_DOMAIN}"
  v="$(query 'select(.kind == "HTTPRoute") | .spec.hostnames | join(",")' "$chart")"
  [[ "$v" == "$want" ]] || fail "route" "HTTPRoute hostnames '$v', want '$want'"
  v="$(query 'select(.kind == "HTTPRoute") | .spec.parentRefs[] | .namespace + "/" + .name' "$chart")"
  [[ "$v" == "gateway/platform" ]] || fail "route" "HTTPRoute parents '$v', want gateway/platform"
  v="$(query 'select(.kind == "DexClient") | .spec.redirectURIs | join(",")' "$chart")"
  [[ "$v" == "https://$want/_/auth/callback" ]] || fail "route" "DexClient redirect '$v' does not match https://$want/_/auth/callback"

  v="$(query "$server | .containers[0].args[]" "$chart")"
  grep -qxF -- "--external-url=https://$want" <<< "$v" || fail "route" "the server's --external-url is not https://$want"
  grep -qxF -- "--bucket=$TLDR_BUCKET_URL" <<< "$v" || fail "chart" "the server's --bucket is not TLDR_BUCKET_URL"
  grep -qxF -- "--allowed-groups=$TLDR_ALLOWED_GROUPS" <<< "$v" || fail "chart" "the server's --allowed-groups is not TLDR_ALLOWED_GROUPS"
  v="$(query "$cleanup | .containers[0].args[]" "$chart")"
  grep -qxF -- "--bucket=$TLDR_BUCKET_URL" <<< "$v" || fail "chart" "the cleanup job's --bucket is not TLDR_BUCKET_URL"
  grep -qxF -- "--keep=$TLDR_KEEP_DEPLOYS" <<< "$v" || fail "chart" "the cleanup job's --keep is not TLDR_KEEP_DEPLOYS"
  [[ "$(query 'select(.kind == "CronJob") | .spec.schedule' "$chart")" == "$TLDR_CLEANUP_SCHEDULE" ]] || fail "chart" "the CronJob schedule is not TLDR_CLEANUP_SCHEDULE"

  local cnp hcp
  cnp="$(query 'select(.kind == "CiliumNetworkPolicy") | .metadata.name' "$chart")"
  hcp="$(query 'select(.kind == "HealthCheckPolicy") | .metadata.name' "$chart")"
  case "$tree" in
    aws) [[ -n "$cnp" && -z "$hcp" ]] || fail "cloud" "the aws tree must render the CiliumNetworkPolicy and no HealthCheckPolicy" ;;
    google) [[ -z "$cnp" && -n "$hcp" ]] || fail "cloud" "the google tree must render the HealthCheckPolicy and no CiliumNetworkPolicy" ;;
  esac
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
  extract_values "$out"
  check_release "$out"
  check_policy "$out"
  if [[ -n "$CHART" ]]; then
    echo ">> [$tree/$mode] rendering the chart with the HelmRelease's values"
    helm template tldr "$CHART" --namespace tldr -f "$out/values.yaml" > "$out/chart.yaml"
    check_chart "$tree" "$out"
  fi
}

# The null guard is the regression fence for a bug class local rendering
# used to hide; prove it still fires before trusting a green run.
echo ">> null-guard self-test"
"$HELPERS/flux-substitute.sh" --self-test

resolve_chart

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
# or take <group>/<kind>_<version>.json from github.com/datreeio/CRDs-catalog.
# Nothing is skipped (KUBECONFORM_SKIP empty): this image ships no CRDs.
shopt -s nullglob
KUBECONFORM_SCHEMAS="$ROOT/tests/schemas" KUBECONFORM_SKIP="" "$HELPERS/kubeconform.sh" \
  "$BUILD"/*/deploy.yaml "$BUILD"/*/rendered-*.yaml "$BUILD"/*/chart.yaml

if [[ -n "$CHART" ]]; then
  echo ">> validation clean"
else
  echo ">> validation clean (chart render SKIPPED - see the warning above)"
fi
