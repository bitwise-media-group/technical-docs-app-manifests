# Variables & inputs

The manifests substitute two ConfigMaps: the cluster's `cluster-vars` (the platform contract) and the application's own
`tldr-vars`, which the modules publish. The modules publish every `TLDR_*` key, always, and the manifests read them
bare. `make test` holds the two in step: the harness renders with `tests/tldr-vars.env` under strict substitution, and
each module's `vars_contract` test asserts it emits exactly those keys.

## `tldr-vars`

| Key                     | Module input       | Default                                                       | Read by                                                      |
| ----------------------- | ------------------ | ------------------------------------------------------------- | ------------------------------------------------------------ |
| `TLDR_HOST`             | `host`             | `oss`                                                         | `server.externalURL` (and so the HTTPRoute and dex redirect) |
| `TLDR_BUCKET_URL`       | `bucket`           | `gs://<cluster>-tldr` / `s3://<cluster>-tldr?region=<region>` | `bucket`                                                     |
| `TLDR_ALLOWED_GROUPS`   | `allowed_groups`   | empty (every dex user)                                        | `server.allowedGroups` (`ConfigMap/tldr-values`)             |
| `TLDR_CLEANUP_SCHEDULE` | `cleanup.schedule` | `17 3 * * *`                                                  | `cleanup.schedule` (`ConfigMap/tldr-values`)                 |
| `TLDR_KEEP_DEPLOYS`     | `cleanup.keep`     | `3`                                                           | `cleanup.keep`                                               |
| `TLDR_IMAGE_SUBJECT`    | `image_subject`    | github-workflows' reusable `release.yaml`, any ref            | `verify-tldr-signature`'s tldr attestor (every cluster)      |
| `TLDR_CHART_SUBJECT`    | `chart_subject`    | tldr's `helm.yaml` on `main`                                  | `OCIRepository/tldr`'s cosign verification (every cluster)   |

`extra_vars` merges further keys beside these. It rejects any `TLDR_*` key, so it can't shadow one of the module's own.

!!! warning "Changed in the split from tldr"

    `TLDR_IMAGE_SUBJECT` used to be `signed_identity_subject` (this repository's own release workflow, which built the
    server image). The image is now tldr's, signed inside github-workflows' release workflow, so it has its own input,
    `image_subject`; `signed_identity_subject` only verifies the manifests image. `TLDR_CHART_SUBJECT` is new.

## `cluster-vars` the image reads

| Key                                                | Used for                                                        |
| -------------------------------------------------- | --------------------------------------------------------------- |
| `PLATFORM_DOMAIN`                                  | the host, `${TLDR_HOST}.${PLATFORM_DOMAIN}`                     |
| `OCI_PROVIDER`                                     | the image policy's registry credentials for platform images     |
| `SIGNED_IDENTITY_ISSUER`, `SIGNED_IDENTITY_IMAGES` | the image policy's keyless platform attestor                    |
| `SIGNED_IDENTITY_KMS_KEY`                          | the image policy's keyed platform attestor (KMS-keyed clusters) |
| `KYVERNO_FAILURE_ACTION`                           | Audit (default) or Deny, as on the platform policy              |

tldr's own chart and image are verified against the GitHub Actions issuer on every cluster, so the image reads no
`PLATFORM_REGISTRY` and no `ARTIFACT_TAG_PROVIDER` any more: it pulls nothing from the platform registry.

## Module inputs

Both modules take the same inputs, in each cloud's dialect. The module pages list every input with its type and default:
[aws](modules/aws.md) and [google](modules/google.md).

| Input                     | google                                          | aws                                              |
| ------------------------- | ----------------------------------------------- | ------------------------------------------------ |
| `cluster`                 | terraform-google-gke-flux `application_target`  | terraform-aws-eks-flux `application_target`      |
| `bucket`                  | `create`, `name`, `location`, `force_destroy`   | `create`, `name`, `region`, `force_destroy`      |
| `publishers`              | IAM members, granted `roles/storage.objectUser` | IAM principal ARNs, granted in the bucket policy |
| `labels` / `tags`         | bucket labels                                   | bucket, role and association tags                |
| `image`                   | the manifests image's `semver` / `channel`      | the same                                         |
| `signed_identity_subject` | the manifests image's signing subject           | the same                                         |
| `image_subject`           | `TLDR_IMAGE_SUBJECT`                            | the same                                         |
| `chart_subject`           | `TLDR_CHART_SUBJECT`                            | the same                                         |
