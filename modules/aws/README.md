# modules/aws

tldr, the private documentation host, on AWS, installed onto a [terraform-aws-eks-flux] cluster as a self-contained
application. The cluster root never learns tldr exists: this module takes the cluster root's `application_target`
output and installs everything through that repo's [`modules/application`][application] - the seed
(`application-tldr`), the `tldr-vars` ConfigMap, the pre-created `tldr` namespace and two Pod Identity roles,
`<cluster>-tldr` (the server: `s3:ListBucket` + `s3:GetObject`) and `<cluster>-tldr-cleanup` (the CronJob: the same
plus `s3:DeleteObject`). Beside it, it creates the sites bucket (`<cluster>-tldr` by default: public access blocked,
bucket-owner-enforced, SSE-S3, versioned with noncurrent versions expiring after 7 days) and its bucket policy, which
denies insecure transport and lets each of the `publishers` - IAM principals that must already exist - list the bucket
and write its objects. With `bucket.create = false` it reads an existing bucket instead (the roles' grants are
identity-side; its bucket policy, and so the publishers' grants, stay its owner's).

```hcl
module "tldr" {
  source = "git::https://github.com/bitwise-media-group/technical-docs-app-manifests.git//modules/aws?ref=vX.Y.Z"

  cluster = data.terraform_remote_state.cluster.outputs.application_target

  # optional: served at https://oss.<PLATFORM_DOMAIN> by default, readable by every dex user
  host           = "oss"
  allowed_groups = ["engineering"]
  publishers     = ["arn:aws:iam::111111111111:role/docs-publisher"]
}
```

The root needs an `aws` provider in the cluster's account and region and a `helm` provider pointed at the cluster. The
cluster must elect the platform's `dex` component: the seed depends on it, so on a cluster without dex nothing is
applied and tldr never serves unauthenticated. See the repository README for the `tldr-vars` contract.

tldr itself - the server image and its Helm chart - is built, signed and published to ghcr by
[bitwise-media-group/tldr][tldr]; the manifests this module seeds deploy that chart as HelmRelease `tldr`, and
`image_subject` and `chart_subject` are the signing identities the cluster holds the image and chart to. Upgrading from
a release that installed tldr from a ResourceSet (the pre-split technical-docs-app-manifests): `signed_identity_subject`
no longer sets `TLDR_IMAGE_SUBJECT` - set `image_subject` instead if you overrode it for the server image.

[tldr]: https://github.com/bitwise-media-group/tldr

[terraform-aws-eks-flux]: https://github.com/bitwise-media-group/terraform-aws-eks-flux
[application]: https://github.com/bitwise-media-group/terraform-aws-eks-flux/tree/main/modules/application

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.11, < 2 |
| aws | >= 6.0, < 7 |
| helm | >= 3.0, < 4 |

## Providers

| Name | Version |
| ---- | ------- |
| aws | >= 6.0, < 7 |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| application | bitwise-media-group/eks-flux/aws//modules/application | 0.2.1 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_s3_bucket.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket_lifecycle_configuration.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_lifecycle_configuration) | resource |
| [aws_s3_bucket_ownership_controls.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_ownership_controls) | resource |
| [aws_s3_bucket_policy.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_public_access_block.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_bucket_versioning.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_versioning) | resource |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| cluster | The cluster to install tldr onto: pass terraform-aws-eks-flux's application\_target output verbatim (through<br/>terraform\_remote\_state or any other channel). It is handed to that repo's modules/application unchanged, and<br/>supplies the cluster name (the bucket's default name and the Pod Identity role names, <cluster>-tldr and<br/><cluster>-tldr-cleanup), the platform registry the manifests artifact is published beneath<br/>(oci://<platform\_registry>/manifests/tldr), and the signing mode (keyless clusters verify the artifact against<br/>signed\_identity\_subject, KMS-keyed clusters against the cosign-pub Secret). The node and secret facts it also<br/>carries are unused. | <pre>object({<br/>    name              = string<br/>    namespace         = string<br/>    platform_registry = string<br/>    tree              = string<br/>    issuer            = optional(string)<br/>    keyed             = bool<br/>    oidc_provider_arn = string<br/>    oidc_issuer       = string<br/>    secret_prefix     = string<br/><br/>    node_role_arn             = optional(string)<br/>    node_subnet_ids           = optional(set(string), [])<br/>    cluster_security_group_id = optional(string)<br/><br/>    version               = optional(string)<br/>    endpoint              = optional(string)<br/>    certificate_authority = optional(string)<br/>    service_cidr          = optional(string)<br/>  })</pre> | n/a | yes |
| allowed\_groups | The dex groups allowed to read the documentation, published comma-joined and sorted as TLDR\_ALLOWED\_GROUPS. Empty<br/>admits every user dex authenticates - dex's connectors already restrict sign-in to the organisation. There is no<br/>unauthenticated mode. | `list(string)` | `[]` | no |
| bucket | The bucket the sites live in (sites/<site>/deploys/<id>/... and sites/<site>/site.json), published as<br/>TLDR\_BUCKET\_URL (s3://<name>?region=<region>).<br/>  - create: create the bucket (private: public access blocked, bucket-owner-enforced, SSE-S3, versioned,<br/>    noncurrent versions expired after 7 days, TLS-only). false uses an existing bucket of that name instead: the<br/>    in-cluster roles' grants are identity-side and still apply, but its bucket policy stays its owner's, so<br/>    publishers must be empty (grant them there).<br/>  - name: the bucket name; null is <cluster.name>-tldr. Required when create is false.<br/>  - region: the region of an existing bucket; null is the aws provider's region (where a created bucket goes).<br/>  - force\_destroy: let terraform destroy a bucket that still holds sites. | <pre>object({<br/>    create        = optional(bool, true)<br/>    name          = optional(string)<br/>    region        = optional(string)<br/>    force_destroy = optional(bool, false)<br/>  })</pre> | `{}` | no |
| chart\_subject | Fulcio certificate-subject regexp (keyless cosign) tldr's Helm chart<br/>(oci://ghcr.io/bitwise-media-group/tldr/charts/tldr) must be signed by, published as TLDR\_CHART\_SUBJECT: the<br/>manifests' OCIRepository verifies every chart it pulls against it, with the GitHub Actions issuer, on every cluster<br/>whatever its signing mode. tldr's helm.yaml on main by default. | `string` | `"^https://github.com/bitwise-media-group/tldr/.github/workflows/helm.yaml@refs/heads/main$"` | no |
| cleanup | The tldr-cleanup CronJob, published as TLDR\_CLEANUP\_SCHEDULE and TLDR\_KEEP\_DEPLOYS.<br/>  - schedule: a five-field cron schedule (the controller's time zone, UTC on EKS).<br/>  - keep: deploys kept per site beside the live one (rollback targets). | <pre>object({<br/>    schedule = optional(string, "17 3 * * *")<br/>    keep     = optional(number, 3)<br/>  })</pre> | `{}` | no |
| extra\_vars | Further tldr-vars keys merged beside the ones this module owns. Keys must be SCREAMING\_SNAKE\_CASE and must not be<br/>one of this module's own keys (TLDR\_*): set those through their own inputs. | `map(string)` | `{}` | no |
| host | The label tldr is served under, published as TLDR\_HOST: the site is https://<host>.<PLATFORM\_DOMAIN>, on the<br/>platform gateway's wildcard listener and certificate, and the dex client's redirect URI follows it. An RFC-1035<br/>label. | `string` | `"oss"` | no |
| image | Which builds of the manifests artifact (oci://<cluster.platform\_registry>/manifests/tldr) the seed follows, passed<br/>straight through to the cluster module's modules/application image (semver and channel only). The default follows<br/>releases below 1.0.0.<br/>  - semver: the tag range; a range matching no tag prunes the application.<br/>  - channel: edge or stable. edge follows the newest <version>-edge.<yyyymmddhhmmss>.g<commit> build, every<br/>    build unless semver bounds it, which then needs a pre-release bound (^0.2.0-0); stable follows the newest<br/>    vX.Y.Z and takes no semver. | <pre>object({<br/>    semver  = optional(string)<br/>    channel = optional(string)<br/>  })</pre> | <pre>{<br/>  "semver": "<1.0.0 >=0.1.0"<br/>}</pre> | no |
| image\_subject | Fulcio certificate-subject regexp (keyless cosign) the tldr server image (ghcr.io/bitwise-media-group/tldr) must be<br/>signed by, published as TLDR\_IMAGE\_SUBJECT: the manifests' verify-tldr-signature policy holds the image to it, on<br/>every cluster whatever its signing mode, together with the GitHub Actions issuer and the githubWorkflowRepository<br/>extension bitwise-media-group/tldr. The image is signed by goreleaser inside the org's reusable release workflow, so<br/>the subject is that workflow's job\_workflow\_ref (github-workflows' release.yaml) by default. | `string` | `"^https://github.com/bitwise-media-group/github-workflows/.github/workflows/release.yaml@.+$"` | no |
| publishers | IAM principal ARNs that publish sites (`tldr publish`): the bucket policy lets each list the bucket and get, put and<br/>delete objects. They must already exist - typically a CI role a GitHub repository assumes through OIDC. Needs<br/>bucket.create (this module owns the bucket policy only on a bucket it creates). | `set(string)` | `[]` | no |
| signed\_identity\_subject | Fulcio certificate-subject regexp (keyless cosign) of the workflow that signs this repo's manifests artifact: the<br/>seed's verify subject for oci://<cluster.platform\_registry>/manifests/tldr. This repo's release.yaml on main by<br/>default. Ignored on KMS-keyed clusters (cluster.keyed), which verify the artifact against the signing key instead.<br/>It no longer reaches TLDR\_IMAGE\_SUBJECT: the server image is tldr's own (image\_subject). | `string` | `"^https://github.com/bitwise-media-group/technical-docs-app-manifests/.github/workflows/release.yaml@refs/heads/main$"` | no |
| tags | Tags applied to the bucket and to the Pod Identity roles and associations. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| bucket | The sites bucket: its name, ARN, region, its s3:// URL (what `tldr publish --bucket` takes) and whether this module<br/>created it. |
| host | The host label: tldr is served at https://<host>.<PLATFORM\_DOMAIN>. The domain is a cluster var terraform does not<br/>see here, so the full URL is the caller's to compose. |
| release | The seed release (application-tldr) in the cluster's flux namespace, reconciled by every apply. |
| vars | The tldr-vars ConfigMap contents: every application-owned key the manifests substitute - the host label, the bucket<br/>URL, the allowed groups, the cleanup schedule and retention and the image and chart signing subjects - plus<br/>extra\_vars. |
| workload\_roles | The Pod Identity role ARNs, keyed as the grants: tldr (the server) and tldr-cleanup (the CronJob). |
<!-- END_TF_DOCS -->
