# Copyright 2026 BitWise Media Group Ltd
# SPDX-License-Identifier: MIT

# Plan-time contract tests with mocked google and helm providers: the default
# bucket and grants, an existing bucket, publisher grants, the vars contract -
# every key the manifests substitute (tests/tldr-vars.env) is emitted - and
# the input guards.

mock_provider "google" {}

mock_provider "helm" {}

variables {
  # terraform-google-gke-flux's application_target, as a cluster root exports it
  cluster = {
    name              = "ci-test"
    namespace         = "flux-system"
    platform_registry = "us-central1-docker.pkg.dev/ci-test-project/platform"
    tree              = "google"
    issuer            = "^https://token\\.actions\\.githubusercontent\\.com$"
    keyed             = false
    project           = "ci-test-project"
    project_number    = "111111111111"
    workload_pool     = "ci-test-project.svc.id.goog"
    secret_prefix     = "ci-test-"

    location             = "us-central1"
    node_locations       = ["us-central1-a", "us-central1-b"]
    node_service_account = "ci-test-nodes@ci-test-project.iam.gserviceaccount.com"
  }
}

run "default_creation" {
  command = plan

  assert {
    condition     = length(google_storage_bucket.main) == 1 && google_storage_bucket.main[0].name == "ci-test-tldr"
    error_message = "the default creates one bucket, <cluster.name>-tldr"
  }

  assert {
    condition = (
      google_storage_bucket.main[0].project == "ci-test-project"
      && google_storage_bucket.main[0].location == "us-central1"
      && google_storage_bucket.main[0].public_access_prevention == "enforced"
      && google_storage_bucket.main[0].uniform_bucket_level_access
      && google_storage_bucket.main[0].versioning[0].enabled
    )
    error_message = "the bucket is private, versioned and in the cluster's project and region"
  }

  assert {
    condition = (
      google_storage_bucket_iam_member.main["principal://iam.googleapis.com/projects/111111111111/locations/global/workloadIdentityPools/ci-test-project.svc.id.goog/subject/ns/tldr/sa/tldr"].role == "roles/storage.objectViewer"
      && google_storage_bucket_iam_member.main["principal://iam.googleapis.com/projects/111111111111/locations/global/workloadIdentityPools/ci-test-project.svc.id.goog/subject/ns/tldr/sa/tldr-cleanup"].role == "roles/storage.objectUser"
    )
    error_message = "the server KSA reads the bucket and the cleanup KSA may delete in it, as direct Workload Identity principals"
  }

  assert {
    condition     = length(google_storage_bucket_iam_member.main) == 2
    error_message = "no publishers means only the two in-cluster grants"
  }

  assert {
    condition     = output.bucket.url == "gs://ci-test-tldr" && output.bucket.created
    error_message = "the bucket output names the created bucket's gs:// URL"
  }
}

run "vars_contract" {
  command = plan

  # exactly the keys tests/tldr-vars.env carries - the set the manifests
  # substitute bare, which the harness renders strictly
  assert {
    condition = sort(keys(output.vars)) == tolist([
      "TLDR_ALLOWED_GROUPS", "TLDR_BUCKET_URL", "TLDR_CHART_SUBJECT", "TLDR_CLEANUP_SCHEDULE", "TLDR_HOST",
      "TLDR_IMAGE_SUBJECT", "TLDR_KEEP_DEPLOYS",
    ])
    error_message = "tldr-vars must carry exactly the keys the manifests consume"
  }

  assert {
    condition = (
      output.vars.TLDR_HOST == "oss"
      && output.vars.TLDR_BUCKET_URL == "gs://ci-test-tldr"
      && output.vars.TLDR_ALLOWED_GROUPS == ""
      && output.vars.TLDR_CLEANUP_SCHEDULE == "17 3 * * *"
      && output.vars.TLDR_KEEP_DEPLOYS == "3"
      && output.vars.TLDR_IMAGE_SUBJECT == "^https://github\\.com/bitwise-media-group/github-workflows/\\.github/workflows/release\\.yaml@.+$"
      && output.vars.TLDR_CHART_SUBJECT == "^https://github\\.com/bitwise-media-group/tldr/\\.github/workflows/helm\\.yaml@refs/heads/main$"
    )
    error_message = "the defaults must match the harness fixture (tests/tldr-vars.env)"
  }
}

run "application_seed" {
  command = plan

  assert {
    condition     = output.release == "application-tldr"
    error_message = "the seed is release application-tldr"
  }

  assert {
    condition     = module.application.tag_provider == "GARArtifactTag" && module.application.oci_provider == "gcp"
    error_message = "the image lives beneath the platform registry, so its tags are listed through the Artifact Registry API and pulled as provider gcp"
  }

  assert {
    condition     = module.application.path == "./google"
    error_message = "the seed applies the image's google tree"
  }
}

run "settings" {
  command = plan

  variables {
    host           = "docs"
    allowed_groups = ["platform@example.com", "eng@example.com", "eng@example.com"]
    cleanup        = { schedule = "0 */6 * * *", keep = 5 }
    cluster = {
      name              = "ci-test"
      namespace         = "flux-system"
      platform_registry = "us-central1-docker.pkg.dev/ci-test-project/platform"
      tree              = "google"
      issuer            = "^https://token\\.actions\\.githubusercontent\\.com$"
      keyed             = false
      project           = "ci-test-project"
      project_number    = "111111111111"
      workload_pool     = "ci-test-project.svc.id.goog"
      secret_prefix     = ""
      location          = "europe-west2-b"
    }
  }

  assert {
    condition = (
      output.vars.TLDR_HOST == "docs" && output.host == "docs"
      && output.vars.TLDR_ALLOWED_GROUPS == "eng@example.com,platform@example.com"
      && output.vars.TLDR_CLEANUP_SCHEDULE == "0 */6 * * *"
      && output.vars.TLDR_KEEP_DEPLOYS == "5"
    )
    error_message = "the settings are published, the groups de-duplicated and sorted"
  }

  assert {
    condition     = google_storage_bucket.main[0].location == "europe-west2"
    error_message = "a zonal cluster's bucket goes in the zone's region"
  }
}

run "existing_bucket" {
  command = plan

  variables {
    bucket = { create = false, name = "shared-docs" }
  }

  assert {
    condition     = length(google_storage_bucket.main) == 0
    error_message = "bucket.create = false creates no bucket"
  }

  assert {
    condition     = alltrue([for m in values(google_storage_bucket_iam_member.main) : m.bucket == "shared-docs"])
    error_message = "the grants name the existing bucket"
  }

  assert {
    condition     = output.vars.TLDR_BUCKET_URL == "gs://shared-docs" && !output.bucket.created
    error_message = "the existing bucket is the one the server reads"
  }
}

run "existing_bucket_needs_a_name" {
  command = plan

  variables {
    bucket = { create = false }
  }

  expect_failures = [var.bucket]
}

run "publisher_grants" {
  command = plan

  variables {
    publishers = [
      "serviceAccount:docs-ci@ci-test-project.iam.gserviceaccount.com",
      "principalSet://iam.googleapis.com/projects/111111111111/locations/global/workloadIdentityPools/github/attribute.repository_owner/bitwise-media-group",
    ]
  }

  assert {
    condition     = length(google_storage_bucket_iam_member.main) == 4
    error_message = "each publisher gets a grant beside the two in-cluster ones"
  }

  assert {
    condition = (
      google_storage_bucket_iam_member.main["serviceAccount:docs-ci@ci-test-project.iam.gserviceaccount.com"].role == "roles/storage.objectUser"
      && google_storage_bucket_iam_member.main["principalSet://iam.googleapis.com/projects/111111111111/locations/global/workloadIdentityPools/github/attribute.repository_owner/bitwise-media-group"].role == "roles/storage.objectUser"
    )
    error_message = "publishers may write (and overwrite site.json) in the bucket"
  }
}

run "publisher_must_be_a_member" {
  command = plan

  variables {
    publishers = ["docs-ci@ci-test-project.iam.gserviceaccount.com"]
  }

  expect_failures = [var.publishers]
}

run "signing_subjects" {
  command = plan

  variables {
    signed_identity_subject = "^https://github\\.com/example/manifests/\\.github/workflows/release\\.yaml@refs/heads/main$"
    image_subject           = "^https://github\\.com/example/workflows/\\.github/workflows/release\\.yaml@.+$"
    chart_subject           = "^https://github\\.com/example/tldr/\\.github/workflows/helm\\.yaml@refs/heads/main$"
  }

  # the manifests artifact's subject is the seed's alone: the server image and
  # chart are tldr's, each with its own subject
  assert {
    condition = (
      output.vars.TLDR_IMAGE_SUBJECT == "^https://github\\.com/example/workflows/\\.github/workflows/release\\.yaml@.+$"
      && output.vars.TLDR_CHART_SUBJECT == "^https://github\\.com/example/tldr/\\.github/workflows/helm\\.yaml@refs/heads/main$"
    )
    error_message = "image_subject and chart_subject are published as TLDR_IMAGE_SUBJECT and TLDR_CHART_SUBJECT"
  }
}

run "image_subject_must_be_a_regexp" {
  command = plan

  variables {
    image_subject = "^https://github\\.com/(unclosed"
  }

  expect_failures = [var.image_subject]
}

run "chart_subject_must_not_be_empty" {
  command = plan

  variables {
    chart_subject = ""
  }

  expect_failures = [var.chart_subject]
}

run "extra_vars_cannot_shadow" {
  command = plan

  variables {
    extra_vars = { TLDR_HOST = "evil" }
  }

  expect_failures = [var.extra_vars]
}

run "invalid_host_rejected" {
  command = plan

  variables {
    host = "Docs.example"
  }

  expect_failures = [var.host]
}

run "keyed_cluster" {
  command = plan

  variables {
    cluster = {
      name              = "ci-test"
      namespace         = "flux-system"
      platform_registry = "us-central1-docker.pkg.dev/ci-test-project/platform"
      tree              = "google"
      keyed             = true
      project           = "ci-test-project"
      project_number    = "111111111111"
      workload_pool     = "ci-test-project.svc.id.goog"
      secret_prefix     = ""
      location          = "us-central1"
    }
  }

  # modules/application refuses a keyless subject on a keyed cluster without
  # an explicit issuer; reaching a plan proves the seed switched to keyed.
  assert {
    condition     = output.release == "application-tldr"
    error_message = "a KMS-keyed cluster must seed tldr verified against the cosign-pub Secret"
  }
}

run "image_follows_the_edge_channel" {
  command = plan

  variables {
    image = { channel = "edge", semver = "^0.2.0-0" }
  }

  assert {
    condition     = output.release == "application-tldr"
    error_message = "a bounded edge channel passes straight through to the seed"
  }
}
