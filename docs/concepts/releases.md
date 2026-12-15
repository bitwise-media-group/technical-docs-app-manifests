# Releases & channels

This repository releases one artifact, the **manifests image** `oci://<registry>/manifests/tldr`. tldr itself - the
server image `ghcr.io/bitwise-media-group/tldr:vX.Y.Z` and its Helm chart
`oci://ghcr.io/bitwise-media-group/tldr/charts/tldr` - is released by
[bitwise-media-group/tldr](https://github.com/bitwise-media-group/tldr), on its own cadence, and reaches clusters
through the manifests' `OCIRepository` without a release here.

## The manifests image

Every tag is immutable. By default clusters follow **releases** through the seed's semver range (the modules'
`image.semver`, `<1.0.0 >=0.1.0`). A development cluster can follow the **edge** channel instead
(`image.channel = "edge"`), every edge build or, with a pre-release bound such as `image.semver = "^0.2.0-0"`, every
edge build up to the next breaking change.

| The release workflow's push… | The publish job                                                                                 |
| ---------------------------- | ----------------------------------------------------------------------------------------------- |
| cuts no release              | packages `manifests/` and pushes it as `<next version>-edge.<yyyymmddhhmmss>.g<commit>`, signed |
| cuts `vX.Y.Z`                | adds `vX.Y.Z` to the newest `X.Y.Z-edge.*` build, without rebuilding                            |

```mermaid
flowchart LR
  main["merge to main"] --> edge["X.Y.Z-edge.&lt;ts&gt;.g&lt;commit&gt;<br/>packaged + signed"]
  main --> rp["release-please PR"] --> tag["vX.Y.Z cut"]
  edge -- "promoted, not rebuilt" --> stable["vX.Y.Z"]
  tag --> stable
  stable -. "semver range admits it" .-> clusters["clusters"]
```

An edge build is based on the **next** version, the open release PR's, so the order is consistent: `0.1.0` <
`0.2.0-edge.*` < `0.2.0`. Edge builds are pre-releases, so a plain range such as the default `<1.0.0 >=0.1.0` never
admits one. Before promoting, the release workflow checks that the newest edge build was built from a commit with the
release commit's `manifests/` tree, so a release is exactly what edge clusters ran.

Publishing is the release workflow's `publish` job, which runs github-workflows'
[`patchy-publish`](https://oss.bitwisemedia.uk/github-workflows/actions/patchy-publish/) action after release-please.
`patchy.yaml` holds only the `scan:` and `build:` blocks, with one `manifests` entry; `make build` packages the
manifests without publishing them. There is no `.goreleaser.yaml`: the reusable release workflow's goreleaser job is
always skipped here.

## tldr's chart and image

The manifests follow tldr's newest **stable** chart release in `<1.0.0 >=0.1.0` (`OCIRepository/tldr`), whichever
manifests channel a cluster follows. tldr's chart edge builds (`X.Y.Z-edge.<yyyymmddhhmmss>.g<sha7>`) are pre-releases,
which the range never admits. The chart and the server image release together - the image tag defaults to
`v<appVersion>` - so the chart pick is the image pick. A major release of tldr moves only by widening the range in
`manifests/common/ocirepository.yaml`, in a release of this repository.

## Signing

Every signature is keyless (Fulcio, GitHub Actions issuer) unless a cluster is KMS-keyed, and each artifact has its own
identity:

| Artifact               | Signed by                                                    | Verified through                              |
| ---------------------- | ------------------------------------------------------------ | --------------------------------------------- |
| `manifests/tldr`       | this repository's `release.yaml` on `main` (patchy-publish)  | the seed, `signed_identity_subject`           |
| tldr's chart           | tldr's `helm.yaml` on `main` (release and edge builds alike) | `OCIRepository/tldr`, `TLDR_CHART_SUBJECT`    |
| tldr's image (release) | goreleaser inside github-workflows' reusable `release.yaml`  | `verify-tldr-signature`, `TLDR_IMAGE_SUBJECT` |

```text
manifests  https://github.com/bitwise-media-group/technical-docs-app-manifests/.github/workflows/release.yaml@refs/heads/main
chart      https://github.com/bitwise-media-group/tldr/.github/workflows/helm.yaml@refs/heads/main
image      https://github.com/bitwise-media-group/github-workflows/.github/workflows/release.yaml@<ref>
```

The image's subject is the shared reusable workflow every org repository releases through, so the policy also pins the
`githubWorkflowRepository` certificate extension to `bitwise-media-group/tldr`. tldr's edge images are signed by tldr's
own `release.yaml` on `main`; this repository never runs them, since it follows stable charts only.

Manifests edge builds and releases carry the same signature, because a release is a promoted edge build. cosign v3
stores the signature as a sigstore bundle through the OCI referrers API. Setting the `SIGNING_KMS_KEY` org variable
switches the manifests' signing to a KMS key, which the seed then verifies against on keyed clusters; tldr's chart and
image are verified keylessly there too, since the platform key never signed them.

## Registries

The registries come from org variables and are never committed; the publish job masks their URLs in its logs.

- **GAR**: `GOOGLE_PLATFORM_REGISTRY`, `GOOGLE_WORKLOAD_IDENTITY_PROVIDER` and `GOOGLE_MANIFEST_PUBLISHER_SA`. The
  service account is this repository's own publisher, set as a repository variable that shadows the org one.
  Authentication is Workload Identity Federation.
- **ECR**: `AWS_PLATFORM_REGISTRY`, `AWS_MANIFEST_PUBLISHER_ROLE` and `AWS_REGION`. The role is the artifact-store
  module's `manifest_publishers["technical-docs-app-manifests"]`, path-scoped to `manifests/tldr` so this repository can
  never overwrite the platform. ECR is skipped while `AWS_PLATFORM_REGISTRY` is unset.

tldr's chart and image live on ghcr as public packages: the cluster pulls them anonymously, with no registry credential.

## This site

The release workflow also publishes this documentation site to GitHub Pages, built at the release tag. CI builds it on
every pull request. See [Working on the docs](../reference/docs.md).
