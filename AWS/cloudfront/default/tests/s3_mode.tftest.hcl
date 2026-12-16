# Mocked apply, not plan: override_during = plan needs Terraform 1.11, and `terraform init` on the
# blueprint's default 1.9.7 parses this file. No provider here reaches AWS.
mock_provider "aws" {}

variables {
  region              = "eu-west-3"
  qovery_cluster_name = "test-cluster"
}

override_resource {
  target = aws_cloudfront_origin_access_control.s3
  values = {
    id = "E2QOVERYOAC"
  }
}

override_resource {
  target = aws_cloudfront_function.spa
  values = {
    arn = "arn:aws:cloudfront::123456789012:function/qovery-spa-test"
  }
}

run "custom_mode_keeps_1_2_1" {
  command = apply

  variables {
    origin_domain_name = "app.example.com"
  }

  assert {
    condition     = length(aws_cloudfront_origin_access_control.s3) == 0 && length(aws_cloudfront_function.spa) == 0
    error_message = "Custom mode must create no origin access control and no function."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.origin).origin_id == "app.example.com" && one(aws_cloudfront_distribution.this.origin).domain_name == "app.example.com"
    error_message = "Custom mode must keep origin_domain_name as the origin and its id."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.origin).origin_access_control_id == null && one(aws_cloudfront_distribution.this.origin).origin_path == null
    error_message = "Custom mode must set no origin access control and no origin path."
  }

  assert {
    condition     = length(one(aws_cloudfront_distribution.this.origin).custom_origin_config) == 1
    error_message = "Custom mode must keep the custom origin config."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].allowed_methods == toset(["GET", "HEAD", "OPTIONS"])
    error_message = "Custom mode must keep the three methods."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].forwarded_values[0].query_string == true
    error_message = "Custom mode must keep forwarding query strings."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].response_headers_policy_id == null
    error_message = "Custom mode must attach no response headers policy."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.default_cache_behavior[0].function_association) == 0
    error_message = "Custom mode must associate no function."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.custom_error_response) == 0
    error_message = "Custom mode must map no error response."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_root_object == null
    error_message = "Custom mode must keep no root object by default."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.tags.Name == "app.example.com"
    error_message = "Custom mode must keep origin_domain_name as the Name tag."
  }
}

run "s3_mode_serves_a_private_prefix" {
  command = apply

  variables {
    s3_bucket_name = "my-site-abcd1234"
    s3_origin_path = "/site"
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.origin).domain_name == "my-site-abcd1234.s3.eu-west-3.amazonaws.com"
    error_message = "S3 mode must use the bucket's regional domain in the cluster region."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.origin).origin_id == "my-site-abcd1234.s3.eu-west-3.amazonaws.com" && aws_cloudfront_distribution.this.default_cache_behavior[0].target_origin_id == "my-site-abcd1234.s3.eu-west-3.amazonaws.com" && aws_cloudfront_distribution.this.tags.Name == "my-site-abcd1234.s3.eu-west-3.amazonaws.com"
    error_message = "The origin id, the target origin and the Name tag must be the regional domain."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.origin).origin_path == "/site"
    error_message = "S3 mode must serve s3_origin_path."
  }

  assert {
    condition     = length(one(aws_cloudfront_distribution.this.origin).custom_origin_config) == 0
    error_message = "S3 mode must have no custom origin config."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.origin).origin_access_control_id == "E2QOVERYOAC"
    error_message = "S3 mode must sign origin requests with its origin access control."
  }

  assert {
    condition     = aws_cloudfront_origin_access_control.s3[0].signing_behavior == "always" && aws_cloudfront_origin_access_control.s3[0].signing_protocol == "sigv4" && aws_cloudfront_origin_access_control.s3[0].origin_access_control_origin_type == "s3"
    error_message = "The origin access control must always sign S3 requests with SigV4."
  }

  assert {
    condition     = can(regex("^qovery-[0-9a-f]{32}$", aws_cloudfront_origin_access_control.s3[0].name))
    error_message = "The origin access control name must be qovery- and a 32-character site key."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].allowed_methods == toset(["GET", "HEAD"])
    error_message = "S3 mode must allow GET and HEAD only."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].forwarded_values[0].query_string == false
    error_message = "S3 mode must not forward query strings."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].response_headers_policy_id == "67f7725c-6f97-4210-82d7-5512b31e9d03"
    error_message = "S3 mode must attach the managed SecurityHeadersPolicy."
  }

  assert {
    condition = toset([
      for r in aws_cloudfront_distribution.this.custom_error_response :
      "${r.error_code}>${r.response_code} ${r.response_page_path} ${r.error_caching_min_ttl}"
      ]) == toset([
      "403>404 /404.html 10",
      "404>404 /404.html 10",
    ])
    error_message = "S3 mode must turn both S3's 403 and 404 into a 404 with /404.html, cached 10 s."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_root_object == "index.html"
    error_message = "S3 mode must default the root object to index.html."
  }

  assert {
    condition     = aws_cloudfront_function.spa[0].runtime == "cloudfront-js-2.0" && aws_cloudfront_function.spa[0].publish == true
    error_message = "The routing function must be published on cloudfront-js-2.0."
  }

  assert {
    condition     = strcontains(aws_cloudfront_function.spa[0].code, "request.uri = '/' + \"index.html\";")
    error_message = "The routing function must rewrite to the root document, as a JSON string."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.default_cache_behavior[0].function_association).event_type == "viewer-request" && one(aws_cloudfront_distribution.this.default_cache_behavior[0].function_association).function_arn == "arn:aws:cloudfront::123456789012:function/qovery-spa-test"
    error_message = "The routing function must run on viewer requests."
  }
}

run "s3_mode_in_another_region" {
  command = apply

  variables {
    s3_bucket_name   = "my-site-abcd1234"
    s3_bucket_region = "us-east-1"
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.origin).domain_name == "my-site-abcd1234.s3.us-east-1.amazonaws.com"
    error_message = "S3 mode must use s3_bucket_region when it is set."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.this.origin).origin_path == ""
    error_message = "With no s3_origin_path, S3 mode must serve the bucket root."
  }
}

run "s3_mode_with_a_root_document" {
  command = apply

  variables {
    s3_bucket_name      = "my-site-abcd1234"
    default_root_object = "app.html"
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_root_object == "app.html"
    error_message = "S3 mode must keep default_root_object when it is set."
  }

  assert {
    condition     = strcontains(aws_cloudfront_function.spa[0].code, "request.uri = '/' + \"app.html\";")
    error_message = "The routing function must rewrite to default_root_object."
  }
}

run "s3_mode_without_spa_fallback" {
  command = apply

  variables {
    s3_bucket_name = "my-site-abcd1234"
    spa_fallback   = false
  }

  assert {
    condition     = length(aws_cloudfront_function.spa) == 0
    error_message = "With spa_fallback = false, no function must be created."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.default_cache_behavior[0].function_association) == 0
    error_message = "With spa_fallback = false, no function must be associated."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.this.custom_error_response) == 2
    error_message = "With spa_fallback = false, 403 and 404 must still become a 404."
  }
}

run "refuses_both_origins" {
  command = plan

  variables {
    origin_domain_name = "app.example.com"
    s3_bucket_name     = "my-site-abcd1234"
  }

  expect_failures = [var.s3_bucket_name]
}

run "refuses_no_origin" {
  command = plan

  expect_failures = [var.s3_bucket_name]
}

run "refuses_a_scheme_in_origin_domain_name" {
  command = plan

  variables {
    origin_domain_name = "https://app.example.com"
  }

  expect_failures = [var.origin_domain_name]
}

run "refuses_allow_all_in_s3_mode" {
  command = plan

  variables {
    s3_bucket_name         = "my-site-abcd1234"
    viewer_protocol_policy = "allow-all"
  }

  expect_failures = [var.viewer_protocol_policy]
}

run "refuses_a_min_ttl_in_s3_mode" {
  command = plan

  variables {
    s3_bucket_name = "my-site-abcd1234"
    min_ttl        = 60
  }

  expect_failures = [var.min_ttl]
}

run "refuses_an_uppercase_bucket" {
  command = plan

  variables {
    s3_bucket_name = "My-Bucket"
  }

  expect_failures = [var.s3_bucket_name]
}

run "refuses_a_dotted_bucket" {
  command = plan

  variables {
    s3_bucket_name = "a.b.c"
  }

  expect_failures = [var.s3_bucket_name]
}

run "refuses_a_path_without_a_leading_slash" {
  command = plan

  variables {
    s3_bucket_name = "my-site-abcd1234"
    s3_origin_path = "site"
  }

  expect_failures = [var.s3_origin_path]
}

run "refuses_a_path_with_a_trailing_slash" {
  command = plan

  variables {
    s3_bucket_name = "my-site-abcd1234"
    s3_origin_path = "/site/"
  }

  expect_failures = [var.s3_origin_path]
}

run "refuses_a_path_with_a_dot_segment" {
  command = plan

  variables {
    s3_bucket_name = "my-site-abcd1234"
    s3_origin_path = "/../x"
  }

  expect_failures = [var.s3_origin_path]
}

run "refuses_a_path_without_a_bucket" {
  command = plan

  variables {
    origin_domain_name = "app.example.com"
    s3_origin_path     = "/site"
  }

  expect_failures = [var.s3_origin_path]
}

run "refuses_a_partial_region" {
  command = plan

  variables {
    s3_bucket_name   = "my-site-abcd1234"
    s3_bucket_region = "eu-west"
  }

  expect_failures = [var.s3_bucket_region]
}

run "refuses_govcloud_region" {
  command = plan

  variables {
    s3_bucket_name   = "my-site-abcd1234"
    s3_bucket_region = "us-gov-west-1"
  }

  expect_failures = [var.s3_bucket_region]
}

run "refuses_china_region" {
  command = plan

  variables {
    s3_bucket_name   = "my-site-abcd1234"
    s3_bucket_region = "cn-north-1"
  }

  expect_failures = [var.s3_bucket_region]
}

run "refuses_china_cluster_region" {
  command = plan

  variables {
    s3_bucket_name = "my-site-abcd1234"
    region         = "cn-northwest-1"
  }

  expect_failures = [var.s3_bucket_region]
}
