---
title: technical-docs-app-manifests
template: home.html
hide:
  - navigation
  - toc
---

<!--
  The home page is rendered entirely by overrides/home.html (the landing).
  This body only provides the page title and meta description for the <head>.
-->

tldr, the private documentation host for the platform clusters: every project's documentation site served from a bucket
behind a dex sign-in, with GitHub Pages semantics, an index generated at `/`, atomic publishes and pruned deploys.
Shipped as a server image and a cosign-signed application image, plus the per-cloud terraform modules that install it.
