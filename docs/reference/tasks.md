# Tasks & validation

Every verb is a [mise](https://mise.jdx.dev) task. The shared [toolchain](https://oss.bitwisemedia.uk/toolchain/),
mounted at `.mise/`, provides the pinned tools, the common lint contract and the docs-site tasks, the containers
archetype adds the manifests build, and the repository's `tasks.toml` carries the validation surface. The `Makefile`
only forwards: `make <task>` is `mise run <task>`. This repository pins no tool of its own.

| Task                  | What it does                                                                       |
| --------------------- | ---------------------------------------------------------------------------------- |
| `make test`           | `test-manifests`, then `test-modules`                                              |
| `make test-manifests` | the render + schema harness, `scripts/validate.sh`                                 |
| `make test-modules`   | `terraform init` + `validate` + `test` (mocked providers) in each module           |
| `make lint`           | license headers, prose, shell, actionlint + zizmor and kubescape                   |
| `make fmt`            | prose format, `terraform fmt`, license headers                                     |
| `make build`          | `patchy build --all --dry-run`: packages the manifests artifact, publishes nothing |
| `make docs-build`     | `zensical build` of this site into `site/`                                         |
| `make serve`          | this site on <http://localhost:8008>, with live reload                             |
| `make ci`             | `lint`, `test`, `build` and `docs-build`: what the reusable CI workflow runs       |
| `make pr`             | `fmt`, `lint`, `test`, `build` and `docs-build`, then `./commit.sh` if present     |
| `make help`           | every task                                                                         |

tldr's server tests, its chart and its own lint live in
[bitwise-media-group/tldr](https://github.com/bitwise-media-group/tldr).

## The render harness

`scripts/validate.sh` renders and validates everything a cluster would apply from this image, once per cloud tree and
signing mode (`{aws,google}` × `{keyless,keyed}`):

1. **kustomize-build** the cloud's tree (common + the cloud's HelmRelease patch).
2. **Substitute** `cluster-vars` and `tldr-vars` from the fixtures in `tests/` the way the seeded Kustomization does
   (`postBuild.substituteFrom`), faithfully to the controller's roundtrip. Substitution is strict, so a variable neither
   ConfigMap publishes fails; and a null guard fails any `${VAR}`-bearing scalar that would become null on a cluster.
3. **Render every ResourceSet** (the image policy) with `flux-operator build resourceset` and the sample inputs under
   `tests/inputs/`.
4. **Extract the HelmRelease's values** the way helm-controller merges them (`ConfigMap/tldr-values`, then
   `spec.values`) and hold them to **the release guard**: the release is `tldr` in `tldr` from `OCIRepository/tldr` on
   ghcr, verified against `TLDR_CHART_SUBJECT`, and every `tldr-vars` value reaches its chart value with its type
   intact. **The policy guard** checks the rendered policy holds the tldr image to `TLDR_IMAGE_SUBJECT`.
5. **Render the chart** with those values (`helm template tldr <chart> -n tldr -f <values>`) and hold it to **the chart
   guards**: exactly the ServiceAccounts `tldr` and `tldr-cleanup`; every pod image is
   `ghcr.io/bitwise-media-group/tldr:vX.Y.Z`; the HTTPRoute hostname is `${TLDR_HOST}.${PLATFORM_DOMAIN}` and the
   DexClient's redirect URI and the server's `--external-url` name that same origin; the bucket, groups, schedule and
   retention reach the workloads' arguments; and each cloud renders only its own extra.
6. **kubeconform** the substituted trees, the rendered ResourceSets and the rendered chart against the Kubernetes, Flux
   and vendored CRD schemas in `tests/schemas/`.

The chart is `TLDR_CHART` when set - a local chart directory or `.tgz`, such as a checkout of tldr's `helm/tldr` -
otherwise the newest release in the `OCIRepository`'s range, pulled from ghcr. When neither is available the chart steps
are skipped with a warning and the rest still runs; `TLDR_CHART_REQUIRED=true` makes that a failure.

```sh
TLDR_CHART=../tldr/helm/tldr make test-manifests
```

The application's vars come from `tests/tldr-vars.env` (plus `tldr-vars.aws.env` on aws), at the modules' defaults. The
keyed passes also source `tests/tldr-vars.keyed.env`, which renders a non-default host, a group allow-list and a
schedule starting with `*`.

The null guard runs a self-test first, so a guard that has rotted aborts the run rather than passing silently.

## The module tests

`make test-modules` runs `terraform test` in `modules/aws` and `modules/google`, against mocked providers. Both call the
cluster modules' `modules/application` from the Terraform registry, so `init` needs network access; nothing else is
reached.

## The task file

```toml
--8<-- "tasks.toml"
```
