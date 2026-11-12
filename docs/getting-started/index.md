# Overview

technical-docs-app-manifests is **tldr**, the private documentation host for the platform clusters. It replaces GitHub
Pages for `oss.bitwisemedia.uk`: the same path-based layout, `/<site>/` per project, but served from a bucket on our own
clusters, behind a dex sign-in, with an index generated at `/`.

It ships as three things:

- **The server image**, `oci://<registry>/images/tldr`: one Go binary with three subcommands. `serve` answers requests,
  `publish` uploads a built site, and `cleanup` prunes old deploys.
- **The application image**, `oci://<registry>/manifests/tldr`: a cosign-signed OCI artifact holding the server
  Deployment, its route and dex client, the cleanup CronJob and the image policy for this repository's own signature.
- **The terraform modules**, `modules/{aws,google}`: these create the bucket and its grants, and seed the application
  image through the cluster modules' generic `modules/application`. The cluster module itself has no knowledge of tldr.

## What a reader gets

- **One index.** `https://oss.<PLATFORM_DOMAIN>/` lists every published site, with its title, description and when it
  was last published. The page is generated from the bucket, so it is never hand-edited.
- **GitHub Pages URLs.** `/<site>/a/b/` serves `a/b/index.html`; `/<site>/a/b` serves the object, redirects to `a/b/`,
  or serves `a/b.html`; a missing page serves the site's own `404.html`. Sites built for `/<repo>/` on GitHub Pages
  serve unchanged.
- **One sign-in.** dex, through the organisation's connectors. A session lasts an hour, and dex's own session makes the
  next sign-in silent.

## What a publisher gets

```sh
tldr publish --bucket gs://<cluster>-tldr --site my-repo --dir site
```

The publish is atomic. Every file uploads under a new deploy ID before the site's pointer moves, so readers see the old
site or the new one, never a mix. A failed publish leaves the old site live. See
[Publishing & cleanup](../concepts/publishing.md).

## What the platform provides

The image builds on three platform contracts, none of which knows tldr exists:

- the **dex** component, with **dex-client-controller**: the `DexClient` the image ships becomes a registered client and
  a Secret with its credentials;
- the **gateway**: the `platform` Gateway's wildcard listener and certificate admit the HTTPRoute, and external-dns
  publishes its record;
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
  srv["tldr serve<br/>×2"]
  dex["dex"]
  user(("reader"))
  tf -- "bucket + grants" --> bucket
  tf -- "seed + tldr-vars" --> app
  app -- "every apply" --> flux --> ks --> srv
  ci -- "deploy, then site.json" --> bucket
  srv -- "reads" --> bucket
  user -- "oss.&lt;domain&gt;" --> srv
  srv -. "sign-in" .-> dex
```

Next: [Installing tldr](installing.md).
