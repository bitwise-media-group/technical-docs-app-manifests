# Overview

technical-docs-app-manifests deploys **[tldr]**, the private documentation host, onto the platform clusters. tldr
replaces GitHub Pages for `oss.bitwisemedia.uk`: the same path-based layout, `/<site>/` per project, but served from a
bucket on our own clusters, behind a dex sign-in, with an index generated at `/`.

tldr itself - the Go server and CLI (`serve`, `publish`, `cleanup`), its distroless image
`ghcr.io/bitwise-media-group/tldr` and its Helm chart `oci://ghcr.io/bitwise-media-group/tldr/charts/tldr` - is built,
signed and released by [bitwise-media-group/tldr][tldr]. How it serves, signs readers in and publishes is documented
there. This repository is only the deployment, and ships two things:

- **The manifests image**, `oci://<registry>/manifests/tldr`: a cosign-signed OCI artifact holding an `OCIRepository`
  that follows tldr's chart releases, the `HelmRelease` that installs them, and the image policy for tldr's own
  signature.
- **The terraform modules**, `modules/{aws,google}`: these create the bucket and its grants, and seed the manifests
  image through the cluster modules' generic `modules/application`. The cluster module itself has no knowledge of tldr.

## What the platform provides

The image builds on three platform contracts, none of which knows tldr exists:

- the **dex** component, with **dex-client-controller**: the `DexClient` the chart renders becomes a registered client
  and a Secret with its credentials;
- the **gateway**: the `platform` Gateway's wildcard listener and certificate admit the chart's HTTPRoute, and
  external-dns publishes its record;
- **kyverno-policies**: the platform's `verify-platform-signature`, which the image's own policy takes over from for the
  tldr namespace.

## Where it sits

```mermaid
flowchart LR
  ci["CI<br/>tldr publish"]
  bucket[("bucket<br/>sites/&lt;site&gt;/…")]
  tf["modules/aws · modules/google<br/>one module call"]
  app["modules/application<br/>(cluster module)"]
  flux["flux-system<br/>RSIP + ResourceSet<br/>tldr-manifests"]
  ks["Kustomization/tldr<br/>./&lt;PLATFORM_TREE&gt;"]
  hr["HelmRelease/tldr<br/>chart from ghcr"]
  srv["tldr serve<br/>×2"]
  dex["dex"]
  user(("reader"))
  tf -- "bucket + grants" --> bucket
  tf -- "seed + tldr-vars" --> app
  app -- "every apply" --> flux --> ks --> hr --> srv
  ci -- "deploy, then site.json" --> bucket
  srv -- "reads" --> bucket
  user -- "oss.&lt;domain&gt;" --> srv
  srv -. "sign-in" .-> dex
```

Next: [Installing tldr](installing.md).

[tldr]: https://github.com/bitwise-media-group/tldr
