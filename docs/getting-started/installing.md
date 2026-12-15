# Installing tldr

tldr installs from a terraform root of its own, against an existing cluster's `application_target`. One module call
creates the bucket, its grants and the seed. The cluster must elect **dex** (`PLATFORM_COMPONENTS`): the seed depends on
it, and without it nothing applies.

## 1. Apply the module

=== "google"

    ```hcl
    data "terraform_remote_state" "cluster" {
      backend = "gcs"
      config  = { bucket = "<state-bucket>", prefix = "<cluster-root>" }
    }

    provider "google" {
      project = data.terraform_remote_state.cluster.outputs.application_target.project
    }

    provider "helm" {
      # pointed at the cluster, as in any application root
    }

    module "tldr" {
      source = "git::https://github.com/bitwise-media-group/technical-docs-app-manifests.git//modules/google?ref=vX.Y.Z"

      cluster = data.terraform_remote_state.cluster.outputs.application_target

      # who may publish: existing IAM members, e.g. every repository in the org through GitHub OIDC
      publishers = [
        "principalSet://iam.googleapis.com/projects/<n>/locations/global/workloadIdentityPools/<pool>/attribute.repository_owner/bitwise-media-group",
      ]
    }
    ```

=== "aws"

    ```hcl
    module "tldr" {
      source = "git::https://github.com/bitwise-media-group/technical-docs-app-manifests.git//modules/aws?ref=vX.Y.Z"

      cluster = data.terraform_remote_state.cluster.outputs.application_target

      # who may publish: existing IAM roles, e.g. the one CI assumes through GitHub OIDC
      publishers = ["arn:aws:iam::<account>:role/docs-publisher"]
    }
    ```

Optional inputs: `host` (the label under `PLATFORM_DOMAIN`, `oss` by default), `allowed_groups` (dex groups allowed to
read; empty allows every dex user), `bucket` (`create = false` with a `name` to use an existing bucket), `cleanup`
(`schedule`, `keep`). See [Variables & inputs](../reference/variables.md) and the module pages.

The apply creates the bucket, the grants, the `tldr` namespace, the `tldr-vars` ConfigMap and the seed. Flux then
applies the image - the chart's `OCIRepository`, the `HelmRelease` and the image policy - and helm-controller installs
tldr's chart: the server, its route, its `DexClient` and the cleanup CronJob.

## 2. Check it came up

```sh
flux get kustomizations tldr
flux -n tldr get sources oci tldr            # the chart release picked, and its signature verified
flux -n tldr get helmreleases tldr
kubectl -n tldr get dexclient,deploy,httproute
kubectl -n tldr get secret tldr-dex-client   # minted by dex-client-controller
```

The server pods wait in `ContainerCreating` until dex-client-controller has written `tldr-dex-client`. Then
`https://oss.<PLATFORM_DOMAIN>/` asks you to sign in, and lists nothing yet. An `OCIRepository` that reports no matching
version means no tldr chart release exists in its range yet; one that fails verification names the subject it expected
(`TLDR_CHART_SUBJECT`).

## 3. Publish a site

With the [tldr CLI](https://github.com/bitwise-media-group/tldr), from a checkout with a built site, as one of the
`publishers`:

```sh
tldr publish --bucket gs://<cluster>-tldr --site my-repo --dir site       # google
tldr publish --bucket "s3://<cluster>-tldr?region=<region>" --site my-repo --dir site   # aws
```

The module's `bucket.url` output is the exact `--bucket` value. The site appears on the index within the server's
pointer TTL (30 seconds). Publishing, the bucket layout and cleanup are documented in
[bitwise-media-group/tldr](https://github.com/bitwise-media-group/tldr).

!!! note "From CI"

    The github-workflows release workflow's docs job will call `tldr publish` with the workflow's own cloud identity.
    Until then, any CI job holding a publisher identity can run `tldr publish` from tldr's image or release binaries.

## Removing it

Destroying the module removes the seed, which prunes the HelmRelease (uninstalling the server and the CronJob) and the
namespace's contents. The bucket is destroyed with it only when empty or `bucket.force_destroy = true`; otherwise remove
the sites first or keep the bucket with `bucket.create = false` in another root.

## Upgrading from the ResourceSet layout

Releases of this repository cut before tldr moved to [bitwise-media-group/tldr] rendered the server from a `ResourceSet`
(`tldr`) over a `ResourceSetInputProvider` (`tldr-image`) on the platform registry's `images/tldr`. The first reconcile
of a HelmRelease build prunes both, and helm-controller installs the chart into the same names (`Deployment/tldr`,
`ServiceAccount/tldr` and `tldr-cleanup`, `DexClient/tldr`), so the bucket grants and the dex client carry over. Until
the ResourceSet's objects are gone, the install can fail on ownership; the HelmRelease's install remediation retries it.
If it exhausts its retries, `flux -n tldr reconcile helmrelease tldr --force` starts it again.

On the module side, `signed_identity_subject` now only verifies the manifests image: set `image_subject` if you overrode
it for the server image.

[bitwise-media-group/tldr]: https://github.com/bitwise-media-group/tldr
