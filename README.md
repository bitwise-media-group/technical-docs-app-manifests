# technical-docs-app-manifests

The deployment of **[tldr]**, the private documentation host, onto the platform clusters. tldr serves every project's
documentation site from a bucket, behind a dex sign-in, at `https://<host>.<PLATFORM_DOMAIN>/<site>/` (`oss` by
default), with GitHub Pages semantics, a generated index, atomic publishes and pruned deploys.

tldr itself - the server and CLI, its image `ghcr.io/bitwise-media-group/tldr` and its Helm chart
`oci://ghcr.io/bitwise-media-group/tldr/charts/tldr` - lives in [bitwise-media-group/tldr][tldr]. This repo publishes
one artifact and the terraform that installs it:

- `oci://<registry>/manifests/tldr`: a cosign-signed manifests image. It holds an `OCIRepository` that follows tldr's
  stable chart releases from ghcr (verified with cosign), the `HelmRelease` that installs them, and an image policy for
  tldr's own signature.
- `modules/{aws,google}`: these create the bucket and its grants. They seed the image through the cluster modules'
  generic `modules/application`, so the cluster module itself knows nothing about tldr.

| Repo                                                   | Role                                                              |
| ------------------------------------------------------ | ----------------------------------------------------------------- |
| **technical-docs-app-manifests** (this)                | the deployment: the manifests image and the terraform modules     |
| [tldr]                                                 | the server and CLI, its image and its Helm chart                  |
| [flux-manifests]                                       | the platform: dex and dex-client-controller, the gateway, Kyverno |
| [terraform-google-gke-flux] / [terraform-aws-eks-flux] | the clusters and `modules/application`                            |
| [github-workflows]                                     | the release workflow and `patchy-publish`                         |

## What a cluster gets

```text
manifests/common   Namespace, OCIRepository (tldr's chart), HelmRelease tldr + ConfigMap tldr-values, image policy
manifests/aws      common + the chart's CiliumNetworkPolicy (admits only the Cilium Gateway)
manifests/google   common + the chart's HealthCheckPolicy (the GKE Gateway probes /_/readyz)
```

The chart renders the server Deployment, its Service, route and `DexClient`, the cleanup CronJob and the ServiceAccounts
`tldr` and `tldr-cleanup` - the names the modules grant on the bucket, which is why the release is named `tldr`. There
is no unauthenticated mode: the seed depends on `dex`, so on a cluster without dex nothing is applied.

## Installing

```hcl
module "tldr" {
  source = "git::https://github.com/bitwise-media-group/technical-docs-app-manifests.git//modules/google?ref=vX.Y.Z"

  cluster    = data.terraform_remote_state.cluster.outputs.application_target
  publishers = ["principalSet://iam.googleapis.com/.../attribute.repository_owner/bitwise-media-group"]
}
```

`modules/aws` takes the same inputs, with IAM role ARNs as `publishers`. The cluster must elect `dex` in
`PLATFORM_COMPONENTS`. The full walk-through is [Installing tldr][installing] on the documentation site; publishing a
site is `tldr publish`, documented in [tldr].

## `tldr-vars`

| Key                     | Source (module input)                    |
| ----------------------- | ---------------------------------------- |
| `TLDR_HOST`             | `host`                                   |
| `TLDR_BUCKET_URL`       | `bucket` (`gs://…` or `s3://…?region=…`) |
| `TLDR_ALLOWED_GROUPS`   | `allowed_groups`, comma-joined, sorted   |
| `TLDR_CLEANUP_SCHEDULE` | `cleanup.schedule`                       |
| `TLDR_KEEP_DEPLOYS`     | `cleanup.keep`                           |
| `TLDR_IMAGE_SUBJECT`    | `image_subject`                          |
| `TLDR_CHART_SUBJECT`    | `chart_subject`                          |

The modules publish every key, always; the manifests read them bare. See [Variables & inputs][variables].

**Breaking change from the pre-split modules:** `TLDR_IMAGE_SUBJECT` used to be `signed_identity_subject`. The server
image is now tldr's, signed by goreleaser inside github-workflows' reusable release workflow, so it has its own input,
`image_subject`, and `signed_identity_subject` only verifies this repo's manifests image. `TLDR_CHART_SUBJECT`
(`chart_subject`) is new. The in-cluster objects move from a `ResourceSet` to a `HelmRelease` under the same names; see
[Upgrading from the ResourceSet layout][upgrading].

## Releases

Every push to main that cuts no release packages `manifests/` as an immutable
`<next version>-edge.<timestamp>.g<commit>` build. Merging the release PR cuts `vX.Y.Z` and adds that tag to the newest
edge build, without rebuilding it. Both steps run in `release.yaml`'s publish job (github-workflows' `patchy-publish`
action), and the artifact is signed as this repository's release workflow on `main`. Clusters follow **releases** of the
manifests through the modules' `image.semver`. The manifests, in turn, follow tldr's newest **stable** chart release
below 1.0.0, verified against `TLDR_CHART_SUBJECT`; a tldr release reaches clusters without a release here.

## Developing

```sh
make test   # render + substitute + helm template + kubeconform every tree, terraform test both modules
make lint   # license headers, prose, shell, workflows, kubescape
make build  # patchy build --all --dry-run: the manifests artifact
make serve  # the documentation site on localhost:8008

# render against a local checkout of tldr's chart instead of the newest release on ghcr
TLDR_CHART=../tldr/helm/tldr make test-manifests
```

The documentation site is at <https://oss.bitwisemedia.uk/technical-docs-app-manifests/>.

[tldr]: https://github.com/bitwise-media-group/tldr
[flux-manifests]: https://github.com/bitwise-media-group/flux-manifests
[github-workflows]: https://github.com/bitwise-media-group/github-workflows
[terraform-google-gke-flux]: https://github.com/bitwise-media-group/terraform-google-gke-flux
[terraform-aws-eks-flux]: https://github.com/bitwise-media-group/terraform-aws-eks-flux
[installing]: https://oss.bitwisemedia.uk/technical-docs-app-manifests/getting-started/installing/
[variables]: https://oss.bitwisemedia.uk/technical-docs-app-manifests/reference/variables/
[upgrading]:
  https://oss.bitwisemedia.uk/technical-docs-app-manifests/getting-started/installing/#upgrading-from-the-resourceset-layout
