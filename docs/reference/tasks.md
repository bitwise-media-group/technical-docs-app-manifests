# Tasks & validation

Every verb is a [mise](https://mise.jdx.dev) task. The shared [toolchain](https://oss.bitwisemedia.uk/toolchain/),
mounted at `.mise/`, provides the pinned tools, the common lint contract and the docs-site tasks, the containers
archetype adds the image build, and the repository's `tasks.toml` carries the Go gates and the validation surface. The
`Makefile` only forwards: `make <task>` is `mise run <task>`.

| Task                  | What it does                                                                                                          |
| --------------------- | --------------------------------------------------------------------------------------------------------------------- |
| `make test`           | `go-test`, `test-manifests`, then `test-modules`                                                                      |
| `make test-manifests` | the render + schema harness, `scripts/validate.sh`                                                                    |
| `make test-modules`   | `terraform init` + `validate` + `test` (mocked providers) in each module                                              |
| `make lint`           | license headers, golangci-lint + govulncheck, prose, shell, actionlint + zizmor, hadolint and kubescape               |
| `make fmt`            | `go fmt` + `golangci-lint --fix`, prose format, `terraform fmt`, license headers                                      |
| `make tidy`           | `go mod tidy`                                                                                                         |
| `make build`          | `patchy build --all --dry-run`: builds the server image (amd64 + arm64) and packages the manifests, publishes nothing |
| `make docs-build`     | `zensical build` of this site into `site/`                                                                            |
| `make serve`          | this site on <http://localhost:8008>, with live reload                                                                |
| `make ci`             | `lint`, `test`, `build` and `docs-build`: what the reusable CI workflow runs                                          |
| `make pr`             | `tidy`, `fmt`, `lint`, `test`, `build` and `docs-build`, then `./commit.sh` if present                                |
| `make help`           | every task                                                                                                            |

The containers archetype has no Go gates, and archetypes don't stack, so `go-lint` and `go-test` are repo-local tasks
over the go archetype's own scripts. The server's Go and govulncheck are pinned in the root `mise.toml`.

## The server tests

`go test -race ./...` (through gotestsum, with coverage under `coverage/`) covers:

- **the resolver**, table-driven on an in-memory bucket: directories, trailing slashes, `.html` fallbacks, the site's
  `404.html`, unknown and orphaned sites;
- **traversal and reserved paths**: `..`, `.`, backslashes and NUL (raw and percent-encoded) get a 400, and reserved
  names never reach the bucket;
- **headers**: types, cache classes, security headers, ETag and `If-None-Match` / `If-Modified-Since`;
- **the index**, its HTML escaping and `/_/sites.json`;
- **atomicity**: a site published twice through `publish`, read mid-publish and after;
- **auth**, against an in-process fake OIDC issuer: the full PKCE flow, cookie tampering and forgery, expiry, group
  denial, state and nonce mismatches, and open redirects;
- **cleanup retention** on a file-backed bucket with controlled object ages: keep counts, the live deploy, in-flight
  uploads, abandoned sites and dry runs.

## The render harness

`scripts/validate.sh` renders and validates everything a cluster would apply from this image, once per cloud tree and
signing mode (`{aws,google}` × `{keyless,keyed}`):

1. **kustomize-build** the cloud's tree (common + the cloud overlay).
2. **Substitute** `cluster-vars` and `tldr-vars` from the fixtures in `tests/` the way the seeded Kustomization does
   (`postBuild.substituteFrom`), faithfully to the controller's roundtrip. Substitution is strict, so a variable neither
   ConfigMap publishes fails; and a null guard fails any `${VAR}`-bearing scalar that would become null on a cluster.
3. **Render every ResourceSet** with `flux-operator build resourceset` and the sample inputs under `tests/inputs/`.
4. **The image guard**: every pod image rendered (the Deployment and the CronJob) is
   `${PLATFORM_REGISTRY}/images/tldr:vX.Y.Z`, the one image `verify-tldr-signature` holds to this repository's identity.
5. **The route guard**: the HTTPRoute hostname is `${TLDR_HOST}.${PLATFORM_DOMAIN}`, and the DexClient's redirect URI
   and the server's `--external-url` name that same origin.
6. **kubeconform** the results against the Flux, flux-operator and vendored CRD schemas in `tests/schemas/`.

The application's vars come from `tests/tldr-vars.env` (plus `tldr-vars.aws.env` on aws), at the modules' defaults. The
keyed passes also source `tests/tldr-vars.keyed.env`, which renders a non-default host and a group allow-list.

The null guard runs a self-test first, so a guard that has rotted aborts the run rather than passing silently.

## The module tests

`make test-modules` runs `terraform test` in `modules/aws` and `modules/google`, against mocked providers. Both call the
cluster modules' `modules/application` from git, so `init` needs network access; nothing else is reached.

## The task file

```toml
--8<-- "tasks.toml"
```
