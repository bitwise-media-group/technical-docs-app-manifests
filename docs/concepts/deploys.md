# What the image deploys

The seed applies `./<PLATFORM_TREE>` from the image: the cloud-neutral core under `common/`, plus a per-cloud patch.
Everything is substituted from `cluster-vars` and `tldr-vars` first. The workloads themselves are not in the image: they
are tldr's own Helm chart, from [bitwise-media-group/tldr](https://github.com/bitwise-media-group/tldr), which the image
installs with Flux.

## The core (`common/`)

| Object                                       | What it's for                                                                       |
| -------------------------------------------- | ----------------------------------------------------------------------------------- |
| `Namespace/tldr`                             | Pod Security `restricted`, labelled `platform.bitwisemedia.uk/gateway-access`       |
| `OCIRepository/tldr`                         | tldr's chart from ghcr: the newest stable `<1.0.0 >=0.1.0`, verified with cosign    |
| `HelmRelease/tldr`                           | installs the chart as release `tldr`, with the values below                         |
| `ConfigMap/tldr-values`                      | the free-form string values, merged under the HelmRelease's own                     |
| `PolicyException/tldr-images` (in `kyverno`) | exempts the tldr namespace from `verify-platform-signature`                         |
| `ResourceSet/tldr-policy`                    | renders `ImageValidatingPolicy/verify-tldr-signature` in the cluster's signing mode |

### The chart's values

| Value                   | Set to                                       | Where                   |
| ----------------------- | -------------------------------------------- | ----------------------- |
| `bucket`                | `${TLDR_BUCKET_URL}`                         | `HelmRelease` values    |
| `server.externalURL`    | `https://${TLDR_HOST}.${PLATFORM_DOMAIN}`    | `HelmRelease` values    |
| `server.allowedGroups`  | `"${TLDR_ALLOWED_GROUPS}"` (comma-separated) | `ConfigMap/tldr-values` |
| `cleanup.schedule`      | `"${TLDR_CLEANUP_SCHEDULE}"`                 | `ConfigMap/tldr-values` |
| `cleanup.keep`          | `${TLDR_KEEP_DEPLOYS}`                       | `HelmRelease` values    |
| `dexClient.enabled`     | `true`                                       | `HelmRelease` values    |
| `httpRoute.enabled`     | `true`, parent `gateway/platform`            | `HelmRelease` values    |
| `gke.healthCheckPolicy` | enabled on google                            | the google tree's patch |
| `cilium.networkPolicy`  | enabled on aws                               | the aws tree's patch    |

Post-build substitution is textual over the re-serialized YAML, where a plain value has already lost its quotes. An
empty `TLDR_ALLOWED_GROUPS` (the default) would therefore become null, and a schedule that starts with `*` or `@` would
parse as a YAML alias or indicator. Both values ride inside the ConfigMap's `values.yaml` block string instead, where
the quotes are part of the text. helm-controller merges `valuesFrom` first and `values` last, and watches the ConfigMap
(`reconcile.fluxcd.io/watch: Enabled`), so a `tldr-vars` change upgrades the release on the next reconcile.

### What the chart renders

| Object                                     | What it's for                                                                                |
| ------------------------------------------ | -------------------------------------------------------------------------------------------- |
| `ServiceAccount/tldr`, `tldr-cleanup`      | the identities the bucket grants name                                                        |
| `Deployment/tldr`                          | two replicas of `tldr serve`, read-only root, non-root, no capabilities                      |
| `Service/tldr`, `PodDisruptionBudget/tldr` | port 8080; at least one replica through a drain                                              |
| `HTTPRoute/tldr`                           | `${TLDR_HOST}.${PLATFORM_DOMAIN}` on `gateway/platform`                                      |
| `DexClient/tldr`                           | redirect `https://${TLDR_HOST}.${PLATFORM_DOMAIN}/_/auth/callback`, Secret `tldr-dex-client` |
| `CronJob/tldr-cleanup`                     | `tldr cleanup --keep ${TLDR_KEEP_DEPLOYS}` on `${TLDR_CLEANUP_SCHEDULE}`                     |

The chart names its objects after the release, so the release name `tldr` is a contract: it makes the ServiceAccounts
`tldr` and `tldr-cleanup`, which are exactly the principals `modules/{aws,google}` grant on the bucket
(`ns/tldr/sa/tldr`, `ns/tldr/sa/tldr-cleanup`). Rename the release and the grants silently stop matching.

## The per-cloud trees

- **google** patches the HelmRelease to enable the chart's `HealthCheckPolicy`, which points the GKE Gateway's
  load-balancer health check at `/_/readyz`. Its default is `GET /`, which on tldr is the sign-in redirect, so every
  endpoint would look unhealthy.
- **aws** patches it to enable the chart's `CiliumNetworkPolicy`, which admits only the Cilium Gateway (the reserved
  `ingress` identity) to port 8080. A Kubernetes `NetworkPolicy` can't name that identity.

Neither tree names a cloud identity. On GKE the bucket grants bind the KSAs' direct Workload Identity principals; on
EKS, `modules/application` associates the two Pod Identity roles with them by namespace and name.

## Signature verification

tldr's chart and image are signed keylessly by tldr's own workflows, not by the platform's publish workflow, and on a
KMS-keyed cluster the platform key never signed them. Both are therefore verified keylessly on **every** cluster, with
the GitHub Actions issuer:

- **The chart**, on every pull: `OCIRepository/tldr` verifies a cosign signature from `TLDR_CHART_SUBJECT` (tldr's
  `helm.yaml` on `main`), and serves nothing it can't verify.
- **The image**, at admission. `verify-platform-signature` can never admit it, so following the platform's "own image
  signer" contract the image ships a `PolicyException` in the `kyverno` namespace that exempts the `tldr` namespace from
  the platform policy, and `verify-tldr-signature`, scoped to the same namespace, which verifies
  `ghcr.io/bitwise-media-group/tldr` against `TLDR_IMAGE_SUBJECT` (the org's reusable release workflow, pinned to builds
  of `bitwise-media-group/tldr` by the `githubWorkflowRepository` certificate extension) and every other image against
  the platform identity.

Every image in the namespace is still verified by exactly one policy. The platform attestor keeps the cluster's signing
mode: the KMS key on keyed clusters, `SIGNED_IDENTITY_IMAGES` on keyless ones. `KYVERNO_FAILURE_ACTION` sets Audit or
Deny, as on the platform policy.
