# Changelog

## 0.1.0 (2027-01-02)


### ⚠ BREAKING CHANGES

* signed_identity_subject no longer sets TLDR_IMAGE_SUBJECT; it only verifies the manifests image. Set image_subject if you overrode it for the server image. tldr-vars gains TLDR_CHART_SUBJECT, and the image reads PLATFORM_REGISTRY and ARTIFACT_TAG_PROVIDER no more. In-cluster, the ResourceSet tldr and ResourceSetInputProvider tldr-image are replaced by OCIRepository and HelmRelease tldr, which install the same object names.

### Features

* split the tldr cluster manifests out of bitwise-media-group/tldr ([744a581](https://github.com/bitwise-media-group/technical-docs-app-manifests/commit/744a5817a43c1bc22d50c0214ae5d0591779c928))


### Bug Fixes

* **deps:** update bitwise-media-group/github-workflows action to v8.5.1 ([#3](https://github.com/bitwise-media-group/technical-docs-app-manifests/issues/3)) ([ed97c80](https://github.com/bitwise-media-group/technical-docs-app-manifests/commit/ed97c8013cdfd7cafd2ccede83bea1d2b99da5c9))
* **deps:** update bitwise-media-group/github-workflows action to v9 ([#10](https://github.com/bitwise-media-group/technical-docs-app-manifests/issues/10)) ([1c3dd36](https://github.com/bitwise-media-group/technical-docs-app-manifests/commit/1c3dd36c1ece835260e0e3bfa32dfc32ac407b19))
* **deps:** update bitwise-media-group/github-workflows action to v9.0.1 ([#17](https://github.com/bitwise-media-group/technical-docs-app-manifests/issues/17)) ([062a43d](https://github.com/bitwise-media-group/technical-docs-app-manifests/commit/062a43dedd06ef7e0036a82d819813806ec620d1))
