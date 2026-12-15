# The seed contract

The cluster modules' `modules/application` creates two objects in `flux-system` through the `application-tldr` helm
release, and keeps them under terraform on every apply. This image ships no copy of them: the seed decides **which**
build a cluster runs, and the image decides **what** that build deploys. Their names are a fixed contract between the
three repositories:

| Object                     | Name             | Namespace     | Owner                              |
| -------------------------- | ---------------- | ------------- | ---------------------------------- |
| `ResourceSetInputProvider` | `tldr-manifests` | `flux-system` | terraform (`modules/{aws,google}`) |
| `ResourceSet`              | `tldr-manifests` | `flux-system` | terraform (`modules/{aws,google}`) |
| `OCIRepository`            | `tldr-manifests` | `flux-system` | `ResourceSet/tldr-manifests`       |
| `Kustomization`            | `tldr`           | `flux-system` | `ResourceSet/tldr-manifests`       |
| `ConfigMap` (substitution) | `cluster-vars`   | `flux-system` | terraform (the cluster root)       |
| `ConfigMap` (substitution) | `tldr-vars`      | `flux-system` | terraform (`modules/{aws,google}`) |

```mermaid
flowchart TD
  seed["terraform<br/>application-tldr release"]
  rsip["ResourceSetInputProvider<br/>tldr-manifests"]
  rs["ResourceSet<br/>tldr-manifests"]
  oci["OCIRepository<br/>tldr-manifests"]
  ks["Kustomization<br/>tldr"]
  vars[("cluster-vars<br/>tldr-vars")]
  seed -- "every apply" --> rsip & rs
  rsip -- "newest tag in<br/>image.semver / image.channel" --> rs
  rs --> oci & ks
  ks -- "applies ./&lt;PLATFORM_TREE&gt;" --> app["tldr"]
  vars -. "postBuild.substituteFrom" .-> ks
```

## How it works

- **Terraform picks the build.** The modules' `image` (`semver`, `channel`) passes straight through to the seed: by
  default the newest release in `<1.0.0 >=0.1.0`, or a channel's newest immutable build. The ResourceSet turns the
  newest match into a digest-pinned, signature-verified `OCIRepository`, and the `Kustomization` that applies
  `./<PLATFORM_TREE>` (`./aws` or `./google`) from it, substituting from `cluster-vars` and `tldr-vars`.
- **It waits on the platform.** The Kustomization depends on `kyverno-policies` (the image policy and its exception
  build on the platform's) and `dex` (the `DexClient` kind the chart renders) on both clouds; the modules pass that set
  to the seed. It waits for what it applies, so it is ready only once the HelmRelease is, and the seed's timeout (10
  minutes) covers the chart's first install.
- **It fails closed.** On a cluster without dex the `dex` Kustomization never exists, so the dependency never becomes
  ready and nothing is applied: tldr cannot come up unauthenticated. `application_target` carries no component list, so
  this is the cluster's check, not a terraform plan-time one.
- **The range moves with the infrastructure.** A release that needs new infrastructure (a bucket, roles, grants) is a
  breaking release. The module version that adds that infrastructure also moves the range, so both land in the same
  apply. Within a range, a release must never need new infrastructure.
- **The image ships no seed objects.** An image that carried its own copy would have its Kustomization re-apply it on
  every reconcile and fight terraform.
- **Destroying the module uninstalls tldr.** The ResourceSet finalizer garbage-collects the Kustomization, whose
  finalizer prunes the HelmRelease, which uninstalls the server and the CronJob. The bucket is terraform's: it is
  destroyed with the module only if empty or `bucket.force_destroy` is set.

!!! danger "Keep the range honest"

    A range matching **no** tag empties the ResourceSet, which prunes the application. The `edge` channel follows
    every edge build unless `semver` bounds it (`^0.2.0-0`), so an edge cluster can run a breaking build before its
    infrastructure is applied.

## Two pickers, two signatures

The seed picks the **manifests** build; the manifests then pick tldr's **chart** on their own, through their
`OCIRepository` (`<1.0.0 >=0.1.0`, stable releases only). Each is verified against its own publisher:

| Artifact                                             | Picked by                                    | Verified against                                            |
| ---------------------------------------------------- | -------------------------------------------- | ----------------------------------------------------------- |
| `oci://<registry>/manifests/tldr`                    | the seed (`image.semver` / `image.channel`)  | `signed_identity_subject` (keyless) or the KMS key          |
| `oci://ghcr.io/bitwise-media-group/tldr/charts/tldr` | `OCIRepository/tldr` in the manifests        | `TLDR_CHART_SUBJECT`, keyless on every cluster              |
| `ghcr.io/bitwise-media-group/tldr:v<appVersion>`     | the chart (its image follows its appVersion) | `TLDR_IMAGE_SUBJECT` at admission, keyless on every cluster |

A tldr release therefore reaches every cluster on the next chart poll (hourly), with no release of this repository; a
release here changes how tldr is deployed, not which version runs.
