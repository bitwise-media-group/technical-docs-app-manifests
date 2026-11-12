# Releases & channels

Every tag is immutable. By default clusters follow **releases** through the seed's semver range (the modules'
`image.semver`, `<1.0.0 >=0.1.0`). A development cluster can follow the **edge** channel instead
(`image.channel = "edge"`), every edge build or, with a pre-release bound such as `image.semver = "^0.2.0-0"`, every
edge build up to the next breaking change.

| The release workflow's push… | The publish job                                                                                                 |
| ---------------------------- | --------------------------------------------------------------------------------------------------------------- |
| cuts no release              | builds `images/tldr` and `manifests/`, pushing each as `<next version>-edge.<yyyymmddhhmmss>.g<commit>`, signed |
| cuts `vX.Y.Z`                | adds `vX.Y.Z` to the newest `X.Y.Z-edge.*` build of both, without rebuilding                                    |

```mermaid
flowchart LR
  main["merge to main"] --> edge["X.Y.Z-edge.&lt;ts&gt;.g&lt;commit&gt;<br/>built + signed"]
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
`patchy.yaml` holds only the `scan:` and `build:` blocks; `make build` builds the server image and packages the
manifests without publishing either.

## The server image

The manifests follow the newest **stable** server image through their own `tldr-image` input provider
(`<1.0.0 >=0.1.0`), whichever manifests channel a cluster follows. A release promotes both together, so a release of the
manifests and the server it runs are cut from the same commit; an edge cluster runs edge manifests with the newest
released server.

## Signing

Signing is keyless. The Fulcio certificate subject is this repository's release workflow on `main`, which is what the
seed's `OCIRepository` verify block (the modules' `signed_identity_subject`) matches on every cluster, and what the
image's own `verify-tldr-signature` policy holds the server image to (`TLDR_IMAGE_SUBJECT`):

```text
https://github.com/bitwise-media-group/technical-docs-app-manifests/.github/workflows/release.yaml@refs/heads/main
```

Edge builds and releases carry the same signature, because a release is a promoted edge build. cosign v3 stores the
signature as a sigstore bundle through the OCI referrers API. Setting the `SIGNING_KMS_KEY` org variable switches
signing to a KMS key, which both the seed and the image policy then verify against on keyed clusters.

## Registries

The registries come from org variables and are never committed; the publish job masks their URLs in its logs.

- **GAR**: `GOOGLE_PLATFORM_REGISTRY`, `GOOGLE_WORKLOAD_IDENTITY_PROVIDER` and `GOOGLE_MANIFEST_PUBLISHER_SA`. The
  service account is this repository's own publisher, set as a repository variable that shadows the org one.
  Authentication is Workload Identity Federation.
- **ECR**: `AWS_PLATFORM_REGISTRY`, `AWS_MANIFEST_PUBLISHER_ROLE` and `AWS_REGION`. The role is the artifact-store
  module's `manifest_publishers["technical-docs-app-manifests"]`, which must be path-scoped to both `manifests/tldr` and
  `images/tldr` so this repository can push its server image and can never overwrite the platform. ECR is skipped while
  `AWS_PLATFORM_REGISTRY` is unset.

## This site

The release workflow also publishes this documentation site to GitHub Pages, built at the release tag. CI builds it on
every pull request. See [Working on the docs](../reference/docs.md).
