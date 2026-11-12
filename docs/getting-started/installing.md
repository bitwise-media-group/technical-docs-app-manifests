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
applies the image: the server, its route, its `DexClient` and the cleanup CronJob.

## 2. Check it came up

```sh
flux get kustomizations tldr
kubectl -n tldr get dexclient,deploy,httproute
kubectl -n tldr get secret tldr-dex-client   # minted by dex-client-controller
```

The server pods wait in `ContainerCreating` until dex-client-controller has written `tldr-dex-client`. Then
`https://oss.<PLATFORM_DOMAIN>/` asks you to sign in, and lists nothing yet.

## 3. Publish a site

From a checkout with a built site, as one of the `publishers`:

```sh
tldr publish --bucket gs://<cluster>-tldr --site my-repo --dir site       # google
tldr publish --bucket "s3://<cluster>-tldr?region=<region>" --site my-repo --dir site   # aws
```

The module's `bucket.url` output is the exact `--bucket` value. The site appears on the index within the server's
pointer TTL (30 seconds).

!!! note "From CI"

    The github-workflows release workflow's docs job will call `tldr publish` with the workflow's own cloud identity.
    Until then, any CI job holding a publisher identity can run the server image's `tldr publish`.

## Removing it

Destroying the module removes the seed, which prunes the server, the CronJob and the namespace's contents. The bucket is
destroyed with it only when empty or `bucket.force_destroy = true`; otherwise remove the sites first or keep the bucket
with `bucket.create = false` in another root.
