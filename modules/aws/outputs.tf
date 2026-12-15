# Copyright 2026 BitWise Media Group Ltd
# SPDX-License-Identifier: MIT

output "release" {
  description = "The seed release (application-tldr) in the cluster's flux namespace, reconciled by every apply."
  value       = module.application.release
}

output "vars" {
  description = <<-EOT
    The tldr-vars ConfigMap contents: every application-owned key the manifests substitute - the host label, the bucket
    URL, the allowed groups, the cleanup schedule and retention and the image and chart signing subjects - plus
    extra_vars.
  EOT
  value       = merge(var.extra_vars, local.vars)
}

output "host" {
  description = <<-EOT
    The host label: tldr is served at https://<host>.<PLATFORM_DOMAIN>. The domain is a cluster var terraform does not
    see here, so the full URL is the caller's to compose.
  EOT
  value       = var.host
}

output "bucket" {
  description = <<-EOT
    The sites bucket: its name, ARN, region, its s3:// URL (what `tldr publish --bucket` takes) and whether this module
    created it.
  EOT
  value = {
    name    = local.bucket_name
    arn     = local.bucket_arn
    region  = local.bucket_region
    url     = local.vars.TLDR_BUCKET_URL
    created = var.bucket.create
  }
}

output "workload_roles" {
  description = "The Pod Identity role ARNs, keyed as the grants: tldr (the server) and tldr-cleanup (the CronJob)."
  value       = module.application.workload_roles
}
