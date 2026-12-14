mock_provider "aws" {}

variables {
  region                 = "eu-west-3"
  qovery_cluster_name    = "test-cluster"
  qovery_cluster_id      = "z12345678"
  qovery_cluster_long_id = "12345678-1234-1234-1234-123456789012"
  bucket_name            = "my-site"
}

override_resource {
  target          = aws_s3_bucket.this
  override_during = plan
  values = {
    id                          = "my-site"
    arn                         = "arn:aws:s3:::my-site"
    bucket_regional_domain_name = "my-site.s3.eu-west-3.amazonaws.com"
  }
}

override_resource {
  target          = random_string.suffix
  override_during = plan
  values = {
    result = "abcd1234"
  }
}

override_data {
  target          = data.aws_caller_identity.current
  override_during = plan
  values = {
    account_id = "123456789012"
  }
}

run "defaults_keep_the_1_4_1_policy" {
  command = plan

  assert {
    condition     = aws_s3_bucket_policy.this[0].policy == "{\"Statement\":[{\"Action\":\"s3:*\",\"Condition\":{\"Bool\":{\"aws:SecureTransport\":\"false\"}},\"Effect\":\"Deny\",\"Principal\":\"*\",\"Resource\":[\"arn:aws:s3:::my-site\",\"arn:aws:s3:::my-site/*\"],\"Sid\":\"EnforceSecureTransport\"}],\"Version\":\"2012-10-17\"}"
    error_message = "With the defaults, the bucket policy must stay byte-equal to 1.4.1's TLS-only policy."
  }

  assert {
    condition     = length(data.aws_caller_identity.current) == 0
    error_message = "With the defaults, the caller identity must not be read."
  }

  assert {
    condition     = length(random_string.suffix) == 0
    error_message = "With the defaults, no random suffix must be created."
  }

  assert {
    condition     = aws_s3_bucket.this.bucket == "my-site"
    error_message = "With the defaults, the bucket must keep its lowercased name."
  }
}

run "read_on_a_prefix" {
  command = plan

  variables {
    allow_cloudfront_read  = true
    cloudfront_read_prefix = "site"
  }

  assert {
    condition     = length(jsondecode(aws_s3_bucket_policy.this[0].policy).Statement) == 2
    error_message = "The policy must hold the TLS deny and the CloudFront read, nothing else."
  }

  assert {
    condition     = jsondecode(aws_s3_bucket_policy.this[0].policy).Statement[0].Sid == "EnforceSecureTransport"
    error_message = "The TLS deny must stay the first statement."
  }

  assert {
    condition = jsondecode(aws_s3_bucket_policy.this[0].policy).Statement[1] == {
      Sid       = "AllowCloudFrontRead"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "arn:aws:s3:::my-site/site/*"
      Condition = {
        ArnLike      = { "aws:SourceArn" = "arn:aws:cloudfront::123456789012:distribution/*" }
        StringEquals = { "aws:SourceAccount" = "123456789012" }
      }
    }
    error_message = "The CloudFront read must allow only s3:GetObject on the prefix, to distributions of this account."
  }
}

run "read_without_a_prefix" {
  command = plan

  variables {
    allow_cloudfront_read = true
  }

  assert {
    condition     = jsondecode(aws_s3_bucket_policy.this[0].policy).Statement[1].Resource == "arn:aws:s3:::my-site/*"
    error_message = "With no prefix, the CloudFront read must cover the whole bucket."
  }
}

run "random_suffix" {
  command = plan

  variables {
    bucket_name   = "My-Site"
    random_suffix = true
  }

  override_resource {
    target          = aws_s3_bucket.this
    override_during = plan
    values = {
      id                          = "my-site-abcd1234"
      arn                         = "arn:aws:s3:::my-site-abcd1234"
      bucket_regional_domain_name = "my-site-abcd1234.s3.eu-west-3.amazonaws.com"
    }
  }

  assert {
    condition     = aws_s3_bucket.this.bucket == "my-site-abcd1234"
    error_message = "The suffix must be appended to the lowercased bucket name."
  }

  assert {
    condition     = output.bucket_regional_domain_name == "my-site-abcd1234.s3.eu-west-3.amazonaws.com"
    error_message = "bucket_regional_domain_name must be the bucket's regional domain."
  }
}

run "read_needs_bucket_policy" {
  command = plan

  variables {
    allow_cloudfront_read = true
    bucket_policy         = false
  }

  expect_failures = [aws_s3_bucket.this]
}

run "prefix_needs_read" {
  command = plan

  variables {
    cloudfront_read_prefix = "site"
  }

  expect_failures = [aws_s3_bucket.this]
}

run "prefix_with_a_leading_slash" {
  command = plan

  variables {
    allow_cloudfront_read  = true
    cloudfront_read_prefix = "/site"
  }

  expect_failures = [var.cloudfront_read_prefix]
}

run "prefix_with_a_trailing_slash" {
  command = plan

  variables {
    allow_cloudfront_read  = true
    cloudfront_read_prefix = "site/"
  }

  expect_failures = [var.cloudfront_read_prefix]
}

run "prefix_with_a_dot_dot_segment" {
  command = plan

  variables {
    allow_cloudfront_read  = true
    cloudfront_read_prefix = "a/../b"
  }

  expect_failures = [var.cloudfront_read_prefix]
}

run "suffix_on_a_55_character_name" {
  command = plan

  variables {
    bucket_name   = "a234567890123456789012345678901234567890123456789012345"
    random_suffix = true
  }

  expect_failures = [aws_s3_bucket.this]
}
