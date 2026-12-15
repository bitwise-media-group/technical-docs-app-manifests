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
  description = "The sites bucket: its name, its gs:// URL (what `tldr publish --bucket` takes) and whether this module created it."
  value = {
    name    = local.bucket_name
    url     = "gs://${local.bucket_name}"
    created = var.bucket.create
  }
}

output "reader_identity" {
  description = <<-EOT
    The direct Workload Identity principals the bucket grants name, keyed by role in the chart: server (the tldr KSA,
    objectViewer) and cleanup (the tldr-cleanup KSA, objectUser).
  EOT
  value = {
    server  = local.reader_member
    cleanup = local.cleanup_member
  }
}
