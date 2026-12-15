# Copyright 2026 BitWise Media Group Ltd
# SPDX-License-Identifier: MIT

# tldr, the private documentation host, on Google Cloud, installed onto a
# terraform-google-gke-flux cluster as a self-contained application: the
# cluster root never learns tldr exists. A root holding the cluster's
# application_target composes it:
#
#   module "tldr" {
#     source     = ".../technical-docs-app-manifests//modules/google"
#     cluster    = data.terraform_remote_state.cluster.outputs.application_target
#     publishers = ["principalSet://iam.googleapis.com/.../attribute.repository_owner/bitwise-media-group"]
#   }
#
# Three things live here:
#
#   - the bucket the sites live in (or, with bucket.create = false, only its
#     grants on an existing one): private, versioned, with noncurrent
#     versions expiring - the cleanup job prunes whole deploys, the lifecycle
#     only the versions they leave behind;
#   - the bucket grants, resource-side, to the KSAs' direct Workload Identity
#     principals (the server reads, the cleanup job lists and deletes) and to
#     the publishers, which must already exist;
#   - everything that touches the cluster, through the cluster module's
#     modules/application: the seed (application-tldr), the tldr-vars
#     ConfigMap and the pre-created tldr namespace.
#
# The seed depends on dex, whose DexClient the chart renders for its sign-in:
# on a cluster without dex the Kustomization waits on a dependency that never
# becomes ready and applies nothing, so tldr fails closed rather than serving
# unauthenticated. application_target carries no component list, so that is
# a cluster-side check, not a plan-time one.

locals {
  bucket_name = coalesce(var.bucket.name, "${var.cluster.name}-tldr")
  # a zonal cluster's location is a zone; the bucket goes in its region
  bucket_location = coalesce(var.bucket.location, try(replace(var.cluster.location, "/-[a-z]$/", ""), null), "-")

  # The application's own ConfigMap (tldr-vars), substituted into the
  # manifests alongside cluster-vars. Every key always, so the manifests read
  # them bare: the empty string for no group restriction, the comma-joined
  # sorted list otherwise.
  vars = {
    TLDR_HOST             = var.host
    TLDR_BUCKET_URL       = "gs://${local.bucket_name}"
    TLDR_ALLOWED_GROUPS   = join(",", sort(distinct(var.allowed_groups)))
    TLDR_CLEANUP_SCHEDULE = var.cleanup.schedule
    TLDR_KEEP_DEPLOYS     = tostring(var.cleanup.keep)
    TLDR_IMAGE_SUBJECT    = var.image_subject
    TLDR_CHART_SUBJECT    = var.chart_subject
  }

  wi_prefix = "principal://iam.googleapis.com/projects/${var.cluster.project_number}/locations/global/workloadIdentityPools/${var.cluster.workload_pool}/subject"

  # The KSAs the chart renders for release tldr (manifests/common/helmrelease.yaml).
  reader_member  = "${local.wi_prefix}/ns/tldr/sa/tldr"
  cleanup_member = "${local.wi_prefix}/ns/tldr/sa/tldr-cleanup"

  # member -> role, one binding each. objectViewer is get + list; objectUser
  # adds create, overwrite and delete, which the cleanup job and the
  # publishers need.
  grants = merge(
    {
      (local.reader_member)  = "roles/storage.objectViewer"
      (local.cleanup_member) = "roles/storage.objectUser"
    },
    { for member in var.publishers : member => "roles/storage.objectUser" },
  )
}

resource "google_storage_bucket" "main" {
  count = var.bucket.create ? 1 : 0

  project  = var.cluster.project
  name     = local.bucket_name
  location = local.bucket_location
  labels   = var.labels

  force_destroy               = var.bucket.force_destroy
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  # every overwrite of site.json and every pruned deploy leaves noncurrent
  # versions: a week to undo a bad publish or prune, then they go
  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      days_since_noncurrent_time = 7
    }
    action {
      type = "Delete"
    }
  }

  lifecycle_rule {
    condition {
      age = 1
    }
    action {
      type = "AbortIncompleteMultipartUpload"
    }
  }

  lifecycle {
    precondition {
      condition     = local.bucket_location != "-"
      error_message = "bucket.location is required when cluster.location is unset."
    }
  }
}

resource "google_storage_bucket_iam_member" "main" {
  for_each = local.grants

  bucket = var.bucket.create ? google_storage_bucket.main[0].name : local.bucket_name
  role   = each.value
  member = each.key
}

# The cluster-facing half, through the cluster module's own standalone
# application module: every name it mints (release application-tldr,
# ConfigMap tldr-vars) is the one the manifests expect.
module "application" {
  source  = "bitwise-media-group/gke-flux/google//modules/application"
  version = "0.1.1"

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
}
