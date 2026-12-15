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

The deployment of tldr, the private documentation host, onto the platform clusters: a cosign-signed manifests image that
installs tldr's own verified Helm chart with Flux, plus the per-cloud terraform modules that create its bucket and seed
it.
