# Variables & inputs

The manifests substitute two ConfigMaps: the cluster's `cluster-vars` (the platform contract) and the application's own
`tldr-vars`, which the modules publish. The modules publish every `TLDR_*` key, always, and the manifests read them
bare. `make test` holds the two in step: the harness renders with `tests/tldr-vars.env` under strict substitution, and
each module's `vars_contract` test asserts it emits exactly those keys.

## `tldr-vars`

| Key                     | Module input              | Default                                                       | Read by                                                  |
| ----------------------- | ------------------------- | ------------------------------------------------------------- | -------------------------------------------------------- |
| `TLDR_HOST`             | `host`                    | `oss`                                                         | HTTPRoute hostname, DexClient redirect, `--external-url` |
| `TLDR_BUCKET_URL`       | `bucket`                  | `gs://<cluster>-tldr` / `s3://<cluster>-tldr?region=<region>` | `serve --bucket`, `cleanup --bucket`                     |
| `TLDR_ALLOWED_GROUPS`   | `allowed_groups`          | empty (every dex user)                                        | `serve --allowed-groups`                                 |
| `TLDR_CLEANUP_SCHEDULE` | `cleanup.schedule`        | `17 3 * * *`                                                  | CronJob schedule                                         |
| `TLDR_KEEP_DEPLOYS`     | `cleanup.keep`            | `3`                                                           | `cleanup --keep`                                         |
| `TLDR_IMAGE_SUBJECT`    | `signed_identity_subject` | this repository's `release.yaml` on `main`                    | `verify-tldr-signature` (keyless clusters)               |

`extra_vars` merges further keys beside these. It rejects any `TLDR_*` key, so it can't shadow one of the module's own.

## `cluster-vars` the image reads

| Key                                                | Used for                                                            |
| -------------------------------------------------- | ------------------------------------------------------------------- |
| `PLATFORM_DOMAIN`                                  | the host, `${TLDR_HOST}.${PLATFORM_DOMAIN}`                         |
| `PLATFORM_REGISTRY`                                | the server image and its tag provider                               |
| `ARTIFACT_TAG_PROVIDER`, `OCI_PROVIDER`            | the tag provider's registry dialect; the image policy's credentials |
| `SIGNED_IDENTITY_ISSUER`, `SIGNED_IDENTITY_IMAGES` | the image policy's keyless attestors                                |
| `SIGNED_IDENTITY_KMS_KEY`                          | the image policy's keyed attestors (set on KMS-keyed clusters)      |
| `KYVERNO_FAILURE_ACTION`                           | Audit (default) or Deny, as on the platform policy                  |

## Module inputs

Both modules take the same inputs, in each cloud's dialect. The module pages list every input with its type and default:
[aws](modules/aws.md) and [google](modules/google.md).

| Input             | google                                          | aws                                              |
| ----------------- | ----------------------------------------------- | ------------------------------------------------ |
| `cluster`         | terraform-google-gke-flux `application_target`  | terraform-aws-eks-flux `application_target`      |
| `bucket`          | `create`, `name`, `location`, `force_destroy`   | `create`, `name`, `region`, `force_destroy`      |
| `publishers`      | IAM members, granted `roles/storage.objectUser` | IAM principal ARNs, granted in the bucket policy |
| `labels` / `tags` | bucket labels                                   | bucket, role and association tags                |
