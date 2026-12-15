# Copyright 2026 BitWise Media Group Ltd
# SPDX-License-Identifier: MIT

# Plan-time contract tests with mocked aws and helm providers: the default
# bucket, its policy and the Pod Identity grants, an existing bucket,
# publisher grants, the vars contract - every key the manifests substitute
# (tests/tldr-vars.env, with the aws bucket URL of tests/tldr-vars.aws.env)
# is emitted - and the input guards.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111111111111"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "eu-west-2"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

mock_provider "helm" {}

variables {
  # terraform-aws-eks-flux's application_target, as a cluster root exports it
  cluster = {
    name              = "ci-test"
    namespace         = "flux-system"
    platform_registry = "111111111111.dkr.ecr.eu-west-2.amazonaws.com/platform"
    tree              = "aws"
    issuer            = "^https://token\\.actions\\.githubusercontent\\.com$"
    keyed             = false
    oidc_provider_arn = "arn:aws:iam::111111111111:oidc-provider/oidc.eks.eu-west-2.amazonaws.com/id/EXAMPLE"
    oidc_issuer       = "oidc.eks.eu-west-2.amazonaws.com/id/EXAMPLE"
    secret_prefix     = "ci-test-"
  }
}

run "default_creation" {
  command = plan

  assert {
    condition     = length(aws_s3_bucket.main) == 1 && aws_s3_bucket.main[0].bucket == "ci-test-tldr"
    error_message = "the default creates one bucket, <cluster.name>-tldr"
  }

  assert {
    condition = (
      aws_s3_bucket_public_access_block.main[0].block_public_policy
      && aws_s3_bucket_public_access_block.main[0].restrict_public_buckets
      && one(aws_s3_bucket_ownership_controls.main[0].rule).object_ownership == "BucketOwnerEnforced"
      && one(aws_s3_bucket_versioning.main[0].versioning_configuration).status == "Enabled"
    )
    error_message = "the bucket is private, bucket-owner-enforced and versioned"
  }

  assert {
    condition     = jsondecode(aws_s3_bucket_policy.main[0].policy).Statement[0].Sid == "DenyInsecureTransport" && length(jsondecode(aws_s3_bucket_policy.main[0].policy).Statement) == 1
    error_message = "without publishers the bucket policy only denies insecure transport"
  }

  assert {
    condition = (
      jsondecode(local.reader_policy).Statement[0].Action == ["s3:ListBucket"]
      && jsondecode(local.reader_policy).Statement[0].Resource == ["arn:aws:s3:::ci-test-tldr"]
      && jsondecode(local.reader_policy).Statement[1].Action == ["s3:GetObject"]
      && jsondecode(local.reader_policy).Statement[1].Resource == ["arn:aws:s3:::ci-test-tldr/*"]
    )
    error_message = "the server's role lists the bucket and reads its objects, nothing more"
  }

  assert {
    condition     = jsondecode(local.cleanup_policy).Statement[1].Action == ["s3:GetObject", "s3:DeleteObject"]
    error_message = "the cleanup role may also delete objects"
  }

  assert {
    condition     = sort(keys(output.workload_roles)) == tolist(["tldr", "tldr-cleanup"])
    error_message = "two Pod Identity roles: the server's and the cleanup job's"
  }

  assert {
    condition     = output.bucket.url == "s3://ci-test-tldr?region=eu-west-2" && output.bucket.created
    error_message = "the bucket output names the created bucket's s3:// URL with its region"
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
      && output.vars.TLDR_BUCKET_URL == "s3://ci-test-tldr?region=eu-west-2"
      && output.vars.TLDR_ALLOWED_GROUPS == ""
      && output.vars.TLDR_CLEANUP_SCHEDULE == "17 3 * * *"
      && output.vars.TLDR_KEEP_DEPLOYS == "3"
      && output.vars.TLDR_IMAGE_SUBJECT == "^https://github\\.com/bitwise-media-group/github-workflows/\\.github/workflows/release\\.yaml@.+$"
      && output.vars.TLDR_CHART_SUBJECT == "^https://github\\.com/bitwise-media-group/tldr/\\.github/workflows/helm\\.yaml@refs/heads/main$"
    )
    error_message = "the defaults must match the harness fixtures (tests/tldr-vars.env, tests/tldr-vars.aws.env)"
  }
}

run "application_seed" {
  command = plan

  assert {
    condition     = output.release == "application-tldr"
    error_message = "the seed is release application-tldr"
  }

  assert {
    condition     = module.application.tag_provider == "ECRArtifactTag" && module.application.oci_provider == "aws"
    error_message = "the image lives beneath the platform registry, so its tags are listed through the ECR API and pulled as provider aws"
  }

  assert {
    condition     = module.application.path == "./aws"
    error_message = "the seed applies the image's aws tree"
  }
}

run "existing_bucket" {
  command = plan

  variables {
    bucket = { create = false, name = "shared-docs", region = "us-east-1" }
  }

  assert {
    condition     = length(aws_s3_bucket.main) == 0 && length(aws_s3_bucket_policy.main) == 0
    error_message = "bucket.create = false creates no bucket and leaves its policy to its owner"
  }

  assert {
    condition     = output.vars.TLDR_BUCKET_URL == "s3://shared-docs?region=us-east-1" && !output.bucket.created
    error_message = "the existing bucket, in its own region, is the one the server reads"
  }

  assert {
    condition     = jsondecode(local.reader_policy).Statement[1].Resource == ["arn:aws:s3:::shared-docs/*"]
    error_message = "the identity-side grants follow the existing bucket"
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
    publishers = ["arn:aws:iam::222222222222:role/docs-publisher", "arn:aws:iam::111111111111:role/ci"]
  }

  assert {
    condition = (
      length(jsondecode(aws_s3_bucket_policy.main[0].policy).Statement) == 3
      && jsondecode(aws_s3_bucket_policy.main[0].policy).Statement[2].Principal.AWS == ["arn:aws:iam::111111111111:role/ci", "arn:aws:iam::222222222222:role/docs-publisher"]
      && jsondecode(aws_s3_bucket_policy.main[0].policy).Statement[2].Action == ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
      && jsondecode(aws_s3_bucket_policy.main[0].policy).Statement[1].Action == ["s3:ListBucket"]
    )
    error_message = "the bucket policy lets every publisher list the bucket and write its objects"
  }
}

run "publishers_need_an_owned_bucket" {
  command = plan

  variables {
    bucket     = { create = false, name = "shared-docs" }
    publishers = ["arn:aws:iam::111111111111:role/ci"]
  }

  expect_failures = [var.publishers]
}

run "publisher_must_be_an_arn" {
  command = plan

  variables {
    publishers = ["docs-publisher"]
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
    extra_vars = { TLDR_BUCKET_URL = "s3://elsewhere" }
  }

  expect_failures = [var.extra_vars]
}

run "invalid_host_rejected" {
  command = plan

  variables {
    host = "-oss"
  }

  expect_failures = [var.host]
}

run "keyed_cluster" {
  command = plan

  variables {
    cluster = {
      name              = "ci-test"
      namespace         = "flux-system"
      platform_registry = "111111111111.dkr.ecr.eu-west-2.amazonaws.com/platform"
      tree              = "aws"
      keyed             = true
      oidc_provider_arn = "arn:aws:iam::111111111111:oidc-provider/oidc.eks.eu-west-2.amazonaws.com/id/EXAMPLE"
      oidc_issuer       = "oidc.eks.eu-west-2.amazonaws.com/id/EXAMPLE"
      secret_prefix     = ""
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
