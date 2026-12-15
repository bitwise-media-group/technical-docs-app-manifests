# Copyright 2026 BitWise Media Group Ltd
# SPDX-License-Identifier: MIT

variable "cluster" {
  description = <<-EOT
    The cluster to install tldr onto: pass terraform-google-gke-flux's application_target output verbatim (through
    terraform_remote_state or any other channel). It is handed to that repo's modules/application unchanged, and
    supplies the project the bucket lives in, the platform registry the manifests artifact is published beneath
    (oci://<platform_registry>/manifests/tldr), the project number and Workload Identity pool the server's and the
    cleanup job's federated principals are composed from, the location the bucket defaults to (its region), and the
    signing mode (keyless clusters verify the artifact against signed_identity_subject, KMS-keyed clusters against the
    cosign-pub Secret).
  EOT
  type = object({
    name              = string
    namespace         = string
    platform_registry = string
    tree              = string
    issuer            = optional(string)
    keyed             = bool
    project           = string
    project_number    = string
    workload_pool     = string
    secret_prefix     = string

    location             = optional(string)
    node_locations       = optional(set(string), [])
    node_service_account = optional(string)
  })
  nullable = false

  validation {
    condition     = can(regex("^[a-z0-9-]+-docker\\.pkg\\.dev/[^/]+/[^/]+$", var.cluster.platform_registry))
    error_message = "cluster.platform_registry must be an Artifact Registry docker repository prefix: <location>-docker.pkg.dev/<project>/<repository> (is this a terraform-google-gke-flux application_target?)."
  }
}

variable "host" {
  description = <<-EOT
    The label tldr is served under, published as TLDR_HOST: the site is https://<host>.<PLATFORM_DOMAIN>, on the
    platform gateway's wildcard listener and certificate, and the dex client's redirect URI follows it. An RFC-1035
    label.
  EOT
  type        = string
  nullable    = false
  default     = "oss"

  validation {
    condition     = can(regex("^[a-z]([a-z0-9-]{0,61}[a-z0-9])?$", var.host))
    error_message = "host must be an RFC-1035 label: lowercase letters, digits and hyphens, starting with a letter, at most 63 characters."
  }
}

variable "allowed_groups" {
  description = <<-EOT
    The dex groups allowed to read the documentation, published comma-joined and sorted as TLDR_ALLOWED_GROUPS. Empty
    admits every user dex authenticates - dex's connectors already restrict sign-in to the organisation. There is no
    unauthenticated mode.
  EOT
  type        = list(string)
  nullable    = false
  default     = []

  validation {
    condition     = alltrue([for g in var.allowed_groups : length(g) > 0 && !strcontains(g, ",")])
    error_message = "allowed_groups entries must be non-empty and contain no comma (the list is published comma-joined)."
  }
}

variable "bucket" {
  description = <<-EOT
    The bucket the sites live in (sites/<site>/deploys/<id>/... and sites/<site>/site.json), published as
    TLDR_BUCKET_URL (gs://<name>).
      - create: create the bucket (private: uniform access, public access prevention enforced, versioned, noncurrent
        versions deleted after 7 days). false grants on an existing bucket of that name instead.
      - name: the bucket name; null is <cluster.name>-tldr. Required when create is false.
      - location: the bucket location; null is the cluster's region (cluster.location, a zone trimmed to its region).
      - force_destroy: let terraform destroy a bucket that still holds sites.
  EOT
  type = object({
    create        = optional(bool, true)
    name          = optional(string)
    location      = optional(string)
    force_destroy = optional(bool, false)
  })
  nullable = false
  default  = {}

  validation {
    condition     = var.bucket.create || var.bucket.name != null
    error_message = "bucket.name is required when bucket.create is false (there is no bucket to name it after)."
  }

  validation {
    condition     = var.bucket.name == null || can(regex("^[a-z0-9][a-z0-9_.-]{1,61}[a-z0-9]$", coalesce(var.bucket.name, "x")))
    error_message = "bucket.name must be a valid Cloud Storage bucket name (3-63 characters of [a-z0-9_.-])."
  }
}

variable "publishers" {
  description = <<-EOT
    IAM members that publish sites (`tldr publish`): each gets roles/storage.objectUser on the bucket. They must already
    exist - typically a CI service account (serviceAccount:<email>) or a Workload Identity Federation principal set for
    a GitHub repository (principalSet://iam.googleapis.com/.../attribute.repository/<org>/<repo>).
  EOT
  type        = set(string)
  nullable    = false
  default     = []

  validation {
    condition     = alltrue([for m in var.publishers : can(regex("^(user|serviceAccount|group|domain|principal|principalSet):.+", m))])
    error_message = "publishers must be IAM members: user:, serviceAccount:, group:, domain:, principal:// or principalSet://."
  }
}

variable "cleanup" {
  description = <<-EOT
    The tldr-cleanup CronJob, published as TLDR_CLEANUP_SCHEDULE and TLDR_KEEP_DEPLOYS.
      - schedule: a five-field cron schedule (the controller's time zone, UTC on GKE).
      - keep: deploys kept per site beside the live one (rollback targets).
  EOT
  type = object({
    schedule = optional(string, "17 3 * * *")
    keep     = optional(number, 3)
  })
  nullable = false
  default  = {}

  validation {
    condition     = length(split(" ", trimspace(var.cleanup.schedule))) == 5
    error_message = "cleanup.schedule must be a five-field cron schedule (e.g. \"17 3 * * *\")."
  }

  validation {
    condition     = var.cleanup.keep >= 0 && floor(var.cleanup.keep) == var.cleanup.keep
    error_message = "cleanup.keep must be a whole number, at least 0."
  }
}

variable "image" {
  description = <<-EOT
    Which builds of the manifests artifact (oci://<cluster.platform_registry>/manifests/tldr) the seed follows, passed
    straight through to the cluster module's modules/application image (semver and channel only). The default follows
    releases below 1.0.0.
      - semver: the tag range; a range matching no tag prunes the application.
      - channel: edge or stable. edge follows the newest <version>-edge.<yyyymmddhhmmss>.g<commit> build, every
        build unless semver bounds it, which then needs a pre-release bound (^0.2.0-0); stable follows the newest
        vX.Y.Z and takes no semver.
  EOT
  type = object({
    semver  = optional(string)
    channel = optional(string)
  })
  nullable = false
  default  = { semver = "<1.0.0 >=0.1.0" }
}

variable "signed_identity_subject" {
  description = <<-EOT
    Fulcio certificate-subject regexp (keyless cosign) of the workflow that signs this repo's manifests artifact: the
    seed's verify subject for oci://<cluster.platform_registry>/manifests/tldr. This repo's release.yaml on main by
    default. Ignored on KMS-keyed clusters (cluster.keyed), which verify the artifact against the signing key instead.
    It no longer reaches TLDR_IMAGE_SUBJECT: the server image is tldr's own (image_subject).
  EOT
  type        = string
  nullable    = false
  default     = "^https://github\\.com/bitwise-media-group/technical-docs-app-manifests/\\.github/workflows/release\\.yaml@refs/heads/main$"
}

variable "image_subject" {
  description = <<-EOT
    Fulcio certificate-subject regexp (keyless cosign) the tldr server image (ghcr.io/bitwise-media-group/tldr) must be
    signed by, published as TLDR_IMAGE_SUBJECT: the manifests' verify-tldr-signature policy holds the image to it, on
    every cluster whatever its signing mode, together with the GitHub Actions issuer and the githubWorkflowRepository
    extension bitwise-media-group/tldr. The image is signed by goreleaser inside the org's reusable release workflow, so
    the subject is that workflow's job_workflow_ref (github-workflows' release.yaml) by default.
  EOT
  type        = string
  nullable    = false
  default     = "^https://github\\.com/bitwise-media-group/github-workflows/\\.github/workflows/release\\.yaml@.+$"

  validation {
    condition     = length(var.image_subject) > 0 && can(regexall(var.image_subject, ""))
    error_message = "image_subject must be a non-empty regular expression."
  }
}

variable "chart_subject" {
  description = <<-EOT
    Fulcio certificate-subject regexp (keyless cosign) tldr's Helm chart
    (oci://ghcr.io/bitwise-media-group/tldr/charts/tldr) must be signed by, published as TLDR_CHART_SUBJECT: the
    manifests' OCIRepository verifies every chart it pulls against it, with the GitHub Actions issuer, on every cluster
    whatever its signing mode. tldr's helm.yaml on main by default.
  EOT
  type        = string
  nullable    = false
  default     = "^https://github\\.com/bitwise-media-group/tldr/\\.github/workflows/helm\\.yaml@refs/heads/main$"

  validation {
    condition     = length(var.chart_subject) > 0 && can(regexall(var.chart_subject, ""))
    error_message = "chart_subject must be a non-empty regular expression."
  }
}

variable "extra_vars" {
  description = <<-EOT
    Further tldr-vars keys merged beside the ones this module owns. Keys must be SCREAMING_SNAKE_CASE and must not be
    one of this module's own keys (TLDR_*): set those through their own inputs.
  EOT
  type        = map(string)
  nullable    = false
  default     = {}

  validation {
    condition     = alltrue([for key in keys(var.extra_vars) : can(regex("^[A-Z][A-Z0-9_]*$", key))])
    error_message = "extra_vars must use SCREAMING_SNAKE_CASE keys (^[A-Z][A-Z0-9_]*$), the shape flux substitution reads."
  }

  validation {
    condition     = alltrue([for key in keys(var.extra_vars) : !startswith(key, "TLDR_")])
    error_message = "extra_vars must not set a key this module owns (TLDR_*) - use its input instead."
  }
}

variable "labels" {
  description = "Labels applied to the bucket."
  type        = map(string)
  nullable    = false
  default     = {}
}
