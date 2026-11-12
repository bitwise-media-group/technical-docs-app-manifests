# technical-docs-app-manifests

**tldr**, the private documentation host for the platform clusters. It serves every project's documentation site from a
bucket, behind a dex sign-in, at `https://<host>.<PLATFORM_DOMAIN>/<site>/` (`oss` by default), with GitHub Pages
semantics. It generates an index of every site at `/`, publishes are atomic, and old deploys are pruned.

This repo publishes two artifacts and the terraform that installs them:

- `oci://<registry>/images/tldr`: the server. It's a Go binary with three subcommands, `serve`, `publish` and `cleanup`.
- `oci://<registry>/manifests/tldr`: a cosign-signed application image. It holds the server Deployment, its route and
  dex client, the cleanup CronJob, and an image policy for this repo's own signature.
- `modules/{aws,google}`: these create the bucket and its grants. They seed the image through the cluster modules'
  generic `modules/application`, so the cluster module itself knows nothing about tldr.

| Repo                                                   | Role                                                              |
| ------------------------------------------------------ | ----------------------------------------------------------------- |
| **technical-docs-app-manifests** (this)                | the server, its application image and the terraform modules       |
| [flux-manifests]                                       | the platform: dex and dex-client-controller, the gateway, Kyverno |
| [terraform-google-gke-flux] / [terraform-aws-eks-flux] | the clusters and `modules/application`                            |
| [github-workflows]                                     | the release workflow and `patchy-publish`                         |

## How it serves

```text
sites/<site>/deploys/<deploy-id>/**   one upload of a site's tree (deploy-id = <UTC yyyymmddhhmmss>-<sha7>)
sites/<site>/site.json                which deploy is live, plus the index's title and description - written last
```

| Request                   | Response                                                                                   |
| ------------------------- | ------------------------------------------------------------------------------------------ |
| `/`                       | the index of every site with a `site.json`; `/_/sites.json` returns it as JSON             |
| `/<site>`                 | 301 to `/<site>/`                                                                          |
| `/<site>/a/b/`            | `a/b/index.html` in the live deploy                                                        |
| `/<site>/a/b`             | the object `a/b`, else 301 to `a/b/` if `a/b/index.html` exists, else `a/b.html`, else 404 |
| not found                 | the site's own `404.html` with status 404, else a built-in page                            |
| `/_/healthz`, `/_/readyz` | unauthenticated probes; readyz lists one object in the bucket                              |

Every other path needs a dex sign-in: the authorization code flow with PKCE, and a stateless AES-GCM sealed session
cookie keyed (through HKDF) from the dex client secret. `allowed_groups` narrows access to some dex groups. There is no
unauthenticated mode: the seed depends on `dex`, so on a cluster without dex nothing is applied.

## Publishing a site

```sh
zensical build                    # or any static site generator: --dir is the built tree
tldr publish --bucket gs://<cluster>-tldr --site my-repo --dir site
```

`--title`, `--description` and `--repo-url` default to `site_name`, `site_description` and `repo_url` in
`./zensical.toml`, and `--commit` defaults to `$GITHUB_SHA`. The command uploads the tree in parallel under a new deploy
ID, then writes `site.json`. Readers switch to the new deploy within the server's pointer TTL (30 seconds), and never
see a half-published site. CI runs it with its own cloud identity, one of the module's `publishers`.

## Installing

```hcl
module "tldr" {
  source = "git::https://github.com/bitwise-media-group/technical-docs-app-manifests.git//modules/google?ref=vX.Y.Z"

  cluster    = data.terraform_remote_state.cluster.outputs.application_target
  publishers = ["principalSet://iam.googleapis.com/.../attribute.repository_owner/bitwise-media-group"]
}
```

`modules/aws` takes the same inputs, with IAM role ARNs as `publishers`. The cluster must elect `dex` in
`PLATFORM_COMPONENTS`. The full walk-through is [Installing tldr][installing] on the documentation site.

## `tldr-vars`

| Key                     | Source (module input)                    |
| ----------------------- | ---------------------------------------- |
| `TLDR_HOST`             | `host`                                   |
| `TLDR_BUCKET_URL`       | `bucket` (`gs://…` or `s3://…?region=…`) |
| `TLDR_ALLOWED_GROUPS`   | `allowed_groups`, comma-joined, sorted   |
| `TLDR_CLEANUP_SCHEDULE` | `cleanup.schedule`                       |
| `TLDR_KEEP_DEPLOYS`     | `cleanup.keep`                           |
| `TLDR_IMAGE_SUBJECT`    | `signed_identity_subject`                |

The modules publish every key, always; the manifests read them bare. See [Variables & inputs][variables].

## Releases

Every push to main that cuts no release builds the server image and packages `manifests/`, each as an immutable
`<next version>-edge.<timestamp>.g<commit>` build. Merging the release PR cuts `vX.Y.Z` and adds that tag to the newest
edge build of both, without rebuilding them. Both steps run in `release.yaml`'s publish job (github-workflows'
`patchy-publish` action), and both artifacts are signed as this repository's release workflow on `main`. Clusters follow
**releases** of the manifests through the modules' `image.semver`, and the manifests follow the newest stable server
image through their `tldr-image` input provider.

## Developing

```sh
make test   # go test -race, render + substitute + kubeconform every tree, terraform test both modules
make lint   # license headers, golangci-lint + govulncheck, prose, shell, workflows, kubescape
make build  # patchy build --all --dry-run: the server image (amd64 + arm64) and the manifests artifact
make serve  # the documentation site on localhost:8008

# the server against a local directory, without sign-in (loopback only)
go run ./cmd/tldr publish --bucket "file://$PWD/.build/bucket?create_dir=true" --site demo --dir site
go run ./cmd/tldr serve --bucket "file://$PWD/.build/bucket" --insecure-no-auth --listen 127.0.0.1:8080
```

The documentation site is at <https://oss.bitwisemedia.uk/technical-docs-app-manifests/>.

[flux-manifests]: https://github.com/bitwise-media-group/flux-manifests
[github-workflows]: https://github.com/bitwise-media-group/github-workflows
[terraform-google-gke-flux]: https://github.com/bitwise-media-group/terraform-google-gke-flux
[terraform-aws-eks-flux]: https://github.com/bitwise-media-group/terraform-aws-eks-flux
[installing]: https://oss.bitwisemedia.uk/technical-docs-app-manifests/getting-started/installing/
[variables]: https://oss.bitwisemedia.uk/technical-docs-app-manifests/reference/variables/
