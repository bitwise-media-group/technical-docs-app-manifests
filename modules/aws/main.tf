# Copyright 2026 BitWise Media Group Ltd
# SPDX-License-Identifier: MIT

# tldr, the private documentation host, on AWS, installed onto a
# terraform-aws-eks-flux cluster as a self-contained application: the cluster
# root never learns tldr exists. A root holding the cluster's
# application_target composes it:
#
#   module "tldr" {
#     source     = ".../technical-docs-app-manifests//modules/aws"
#     cluster    = data.terraform_remote_state.cluster.outputs.application_target
#     publishers = ["arn:aws:iam::111111111111:role/docs-publisher"]
#   }
#
# The same shape as modules/google, in the AWS dialect:
#
#   - the bucket the sites live in (or, with bucket.create = false, an
#     existing one): private, bucket-owner-enforced, SSE-S3, versioned with
#     noncurrent versions expiring, TLS-only - and, on a bucket it creates,
#     the bucket policy that lets the publishers (which must already exist)
#     write;
#   - everything that touches the cluster, through terraform-aws-eks-flux's
#     modules/application: the seed (application-tldr), the tldr-vars
#     ConfigMap, the pre-created tldr namespace, and two Pod Identity roles -
#     <cluster>-tldr (the server: list + get) and <cluster>-tldr-cleanup
#     (the CronJob: list + get + delete) - associated with the KSAs tldr's
#     chart renders. The grants are identity-side, so they hold on an
#     existing bucket too.
#
# The seed depends on dex, whose DexClient the chart renders for its sign-in:
# on a cluster without dex the Kustomization waits on a dependency that never
# becomes ready and applies nothing, so tldr fails closed rather than serving
# unauthenticated. application_target carries no component list, so that is
# a cluster-side check, not a plan-time one.

data "aws_partition" "current" {}

data "aws_region" "current" {}

locals {
  bucket_name   = coalesce(var.bucket.name, "${var.cluster.name}-tldr")
  bucket_region = var.bucket.create ? data.aws_region.current.region : coalesce(var.bucket.region, data.aws_region.current.region)
  bucket_arn    = "arn:${data.aws_partition.current.partition}:s3:::${local.bucket_name}"

  # The application's own ConfigMap (tldr-vars), substituted into the
  # manifests alongside cluster-vars. Every key always, so the manifests read
  # them bare: the empty string for no group restriction, the comma-joined
  # sorted list otherwise. The region rides in the bucket URL for the
  # default AWS credential chain.
  vars = {
    TLDR_HOST             = var.host
    TLDR_BUCKET_URL       = "s3://${local.bucket_name}?region=${local.bucket_region}"
    TLDR_ALLOWED_GROUPS   = join(",", sort(distinct(var.allowed_groups)))
    TLDR_CLEANUP_SCHEDULE = var.cleanup.schedule
    TLDR_KEEP_DEPLOYS     = tostring(var.cleanup.keep)
    TLDR_IMAGE_SUBJECT    = var.image_subject
    TLDR_CHART_SUBJECT    = var.chart_subject
  }

  # Pod Identity policies for the KSAs the chart renders for release tldr
  # (manifests/common/helmrelease.yaml). The server's readiness probe lists
  # one key, so ListBucket is part of reading.
  reader_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "List", Effect = "Allow", Action = ["s3:ListBucket"], Resource = [local.bucket_arn] },
      { Sid = "Read", Effect = "Allow", Action = ["s3:GetObject"], Resource = ["${local.bucket_arn}/*"] },
    ]
  })
  cleanup_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "List", Effect = "Allow", Action = ["s3:ListBucket"], Resource = [local.bucket_arn] },
      { Sid = "Prune", Effect = "Allow", Action = ["s3:GetObject", "s3:DeleteObject"], Resource = ["${local.bucket_arn}/*"] },
    ]
  })
}

resource "aws_s3_bucket" "main" {
  count = var.bucket.create ? 1 : 0

  bucket        = local.bucket_name
  force_destroy = var.bucket.force_destroy
  tags          = var.tags
}

resource "aws_s3_bucket_public_access_block" "main" {
  count = var.bucket.create ? 1 : 0

  bucket                  = aws_s3_bucket.main[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "main" {
  count = var.bucket.create ? 1 : 0

  bucket = aws_s3_bucket.main[0].id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "main" {
  count = var.bucket.create ? 1 : 0

  bucket = aws_s3_bucket.main[0].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Every overwrite of site.json and every pruned deploy leaves noncurrent
# versions: a week to undo a bad publish or prune, then they go.
resource "aws_s3_bucket_versioning" "main" {
  count = var.bucket.create ? 1 : 0

  bucket = aws_s3_bucket.main[0].id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "main" {
  count = var.bucket.create ? 1 : 0

  bucket = aws_s3_bucket.main[0].id

  rule {
    id     = "expire-noncurrent"
    status = "Enabled"

    filter {}

    expiration {
      expired_object_delete_marker = true
    }

    noncurrent_version_expiration {
      noncurrent_days = 7
    }

    # a publish that died mid-upload leaves parts nobody will complete
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  depends_on = [aws_s3_bucket_versioning.main]
}

# TLS only, for every principal; and the publishers' write access. The
# in-cluster roles need no statement here: their grants are identity-side.
resource "aws_s3_bucket_policy" "main" {
  count = var.bucket.create ? 1 : 0

  bucket = aws_s3_bucket.main[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [local.bucket_arn, "${local.bucket_arn}/*"]
        Condition = {
          Bool = { "aws:SecureTransport" = "false" }
        }
      }],
      length(var.publishers) == 0 ? [] : [
        {
          Sid       = "PublishersList"
          Effect    = "Allow"
          Principal = { AWS = sort(tolist(var.publishers)) }
          Action    = ["s3:ListBucket"]
          Resource  = [local.bucket_arn]
        },
        {
          Sid       = "PublishersWrite"
          Effect    = "Allow"
          Principal = { AWS = sort(tolist(var.publishers)) }
          Action    = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
          Resource  = ["${local.bucket_arn}/*"]
        },
      ],
    )
  })

  depends_on = [aws_s3_bucket_public_access_block.main]
}

# The cluster-facing half, through the cluster module's own standalone
# application module: every name it mints (release application-tldr,
# ConfigMap tldr-vars, roles <cluster>-tldr and <cluster>-tldr-cleanup) is the
# one the manifests expect.
module "application" {
  source  = "bitwise-media-group/eks-flux/aws//modules/application"
  version = "0.2.1"

  name    = "tldr"
  cluster = var.cluster

  image = {
    url     = "oci://${var.cluster.platform_registry}/manifests/tldr"
    semver  = var.image.semver
    channel = var.image.channel
    # the image's per-cloud tree sits at its root (./aws, ./google)
    path = "./${var.cluster.tree}"
    # the first install waits on the HelmRelease, which itself waits on
    # dex-client-controller minting the client Secret the server mounts
    timeout = "10m"
    # kyverno-policies before the image policy and its exception; dex for the
    # DexClient kind (and the fail-closed gate - see the header)
    depends_on = ["kyverno-policies", "dex"]
    # keyless clusters pin this repo's publish identity; KMS-keyed clusters
    # verify against the cosign-pub Secret instead (tldr's own chart and
    # image are verified keylessly in-cluster, against TLDR_CHART_SUBJECT and
    # TLDR_IMAGE_SUBJECT, whatever the mode)
    verify = {
      subject = var.cluster.keyed ? null : var.signed_identity_subject
      keyed   = var.cluster.keyed
    }
  }

  vars       = merge(var.extra_vars, local.vars)
  namespaces = ["tldr"]

  workload_grants = {
    tldr         = { namespace = "tldr", service_account = "tldr", policy = local.reader_policy }
    tldr-cleanup = { namespace = "tldr", service_account = "tldr-cleanup", policy = local.cleanup_policy }
  }

  tags = var.tags
}
