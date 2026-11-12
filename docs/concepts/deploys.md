# What the image deploys

The seed applies `./<PLATFORM_TREE>` from the image: the cloud-neutral core under `common/`, plus a small per-cloud
overlay. Everything is substituted from `cluster-vars` and `tldr-vars` first.

## The core (`common/`)

| Object                                       | What it's for                                                                          |
| -------------------------------------------- | -------------------------------------------------------------------------------------- |
| `Namespace/tldr`                             | Pod Security `restricted`, labelled `platform.bitwisemedia.uk/gateway-access`          |
| `ResourceSetInputProvider/tldr-image`        | the newest stable `images/tldr:vX.Y.Z` in the platform registry                        |
| `ResourceSet/tldr`                           | renders the objects below with that tag                                                |
| `ServiceAccount/tldr`, `tldr-cleanup`        | the identities the bucket grants name                                                  |
| `Deployment/tldr`                            | two replicas of `tldr serve`, read-only root, non-root, no capabilities                |
| `Service/tldr`, `PodDisruptionBudget/tldr`   | port 8080; at least one replica through a drain                                        |
| `HTTPRoute/tldr`                             | `${TLDR_HOST}.${PLATFORM_DOMAIN}` on `gateway/platform`                                |
| `DexClient/tldr`                             | client `tldr-tldr`, redirect `https://${TLDR_HOST}.${PLATFORM_DOMAIN}/_/auth/callback` |
| `CronJob/tldr-cleanup`                       | `tldr cleanup --keep ${TLDR_KEEP_DEPLOYS}` on `${TLDR_CLEANUP_SCHEDULE}`               |
| `PolicyException/tldr-images` (in `kyverno`) | exempts the tldr namespace from `verify-platform-signature`                            |
| `ResourceSet/tldr-policy`                    | renders `ImageValidatingPolicy/verify-tldr-signature` in the cluster's signing mode    |

The server is stateless: the session is a sealed cookie, and the pointers are cached per replica for 30 seconds. Any
number of replicas serve any request.

## The per-cloud overlays

- **google** adds a `HealthCheckPolicy` that points the GKE Gateway's load-balancer health check at `/_/readyz`. Its
  default is `GET /`, which on tldr is the sign-in redirect, so every endpoint would look unhealthy.
- **aws** adds a `CiliumNetworkPolicy` that admits only the Cilium Gateway (the reserved `ingress` identity) to
  port 8080. A Kubernetes `NetworkPolicy` can't name that identity.

Neither overlay names a cloud identity. On GKE the bucket grants bind the KSAs' direct Workload Identity principals; on
EKS, `modules/application` associates the two Pod Identity roles with them by namespace and name.

## Image verification

The server image is signed by this repository's release workflow, not by the platform's publish workflow, so
`verify-platform-signature` can never admit it. Following the platform's "own image signer" contract, the image ships:

- a `PolicyException` in the `kyverno` namespace that exempts the `tldr` namespace from the platform policy, and
- `verify-tldr-signature`, scoped to the same namespace, which verifies `${PLATFORM_REGISTRY}/images/tldr` against
  `TLDR_IMAGE_SUBJECT` and every other image against the platform identity.

Every image in the namespace is still verified by exactly one policy. On KMS-keyed clusters both attestors are the
signing key. `KYVERNO_FAILURE_ACTION` sets Audit or Deny, as on the platform policy.
