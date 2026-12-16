# Use a separate state so the mock cannot reuse the unsuffixed bucket outputs.
mock_provider "aws" {}

mock_provider "random" {}

variables {
  region                 = "eu-west-3"
  qovery_cluster_name    = "test-cluster"
  qovery_cluster_id      = "z12345678"
  qovery_cluster_long_id = "12345678-1234-1234-1234-123456789012"
  bucket_name            = "My-Site"
  random_suffix          = true
}

override_resource {
  target = random_string.suffix
  values = {
    result = "abcd1234"
  }
}

run "random_suffix" {
  command = apply

  override_resource {
    target = aws_s3_bucket.this
    values = {
      id                          = "my-site-abcd1234"
      arn                         = "arn:aws:s3:::my-site-abcd1234"
      bucket_regional_domain_name = "my-site-abcd1234.s3.eu-west-3.amazonaws.com"
    }
  }

  assert {
    condition = (
      output.bucket_name == aws_s3_bucket.this.bucket &&
      output.bucket_arn == "arn:aws:s3:::${aws_s3_bucket.this.bucket}" &&
      output.bucket_regional_domain_name == "${aws_s3_bucket.this.bucket}.s3.eu-west-3.amazonaws.com"
    )
    error_message = "The bucket outputs must all use the suffixed bucket name."
  }

  assert {
    condition     = aws_s3_bucket.this.bucket == "my-site-abcd1234"
    error_message = "The suffix must be appended to the lowercased bucket name."
  }
}
