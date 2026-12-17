locals {
  aliases       = var.aliases == "" ? [] : [for a in split(",", var.aliases) : trimspace(a)]
  geo_locations = var.geo_restriction_type == "none" ? [] : [for c in split(",", var.geo_restriction_locations) : trimspace(c)]

  use_s3        = var.s3_bucket_name != ""
  s3_region     = var.s3_bucket_region != "" ? var.s3_bucket_region : var.region
  origin_domain = local.use_s3 ? "${var.s3_bucket_name}.s3.${local.s3_region}.amazonaws.com" : var.origin_domain_name
  root_document = var.default_root_object != "" ? var.default_root_object : "index.html"
  site_key      = substr(sha256(jsonencode([var.s3_bucket_name, var.s3_origin_path])), 0, 32)

  # AWS managed policy "SecurityHeadersPolicy": HSTS, nosniff, frame options, referrer policy.
  security_headers_policy_id = "67f7725c-6f97-4210-82d7-5512b31e9d03"
}

resource "aws_cloudfront_origin_access_control" "s3" {
  count = local.use_s3 ? 1 : 0

  name                              = "qovery-${local.site_key}"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_function" "spa" {
  count = local.use_s3 && var.spa_fallback ? 1 : 0

  name    = "qovery-spa-${local.site_key}"
  runtime = "cloudfront-js-2.0"
  publish = true
  code    = templatefile("${path.module}/spa.js.tftpl", { root_document = jsonencode(local.root_document) })

  lifecycle {
    # A new bucket or path renames the function, and CloudFront refuses to delete one still attached.
    create_before_destroy = true
  }
}

resource "aws_cloudfront_distribution" "this" {
  enabled             = var.enabled
  is_ipv6_enabled     = var.is_ipv6_enabled
  comment             = var.comment
  price_class         = var.price_class
  aliases             = local.aliases
  default_root_object = local.use_s3 ? local.root_document : (var.default_root_object == "" ? null : var.default_root_object)

  origin {
    domain_name              = local.origin_domain
    origin_id                = local.origin_domain
    origin_path              = local.use_s3 ? var.s3_origin_path : null
    origin_access_control_id = local.use_s3 ? aws_cloudfront_origin_access_control.s3[0].id : null

    dynamic "custom_origin_config" {
      for_each = local.use_s3 ? [] : [1]
      content {
        http_port              = var.origin_http_port
        https_port             = var.origin_https_port
        origin_protocol_policy = var.origin_protocol_policy
        origin_ssl_protocols   = ["TLSv1.2"]
      }
    }
  }

  default_cache_behavior {
    allowed_methods            = local.use_s3 ? ["GET", "HEAD"] : ["GET", "HEAD", "OPTIONS"]
    cached_methods             = ["GET", "HEAD"]
    target_origin_id           = local.origin_domain
    viewer_protocol_policy     = var.viewer_protocol_policy
    compress                   = true
    response_headers_policy_id = local.use_s3 ? local.security_headers_policy_id : null

    # forwarded_values is the self-contained caching config (no dependency on a managed
    # cache policy id). Pinned provider ~> 5.0 still supports it.
    forwarded_values {
      query_string = !local.use_s3
      cookies {
        forward = "none"
      }
    }

    dynamic "function_association" {
      for_each = aws_cloudfront_function.spa
      content {
        event_type   = "viewer-request"
        function_arn = function_association.value.arn
      }
    }

    min_ttl     = var.min_ttl
    default_ttl = var.default_ttl
    max_ttl     = var.max_ttl
  }

  # S3 answers 403 for a missing key when the reader can't list the bucket: both become a real 404.
  dynamic "custom_error_response" {
    for_each = local.use_s3 ? [403, 404] : []
    content {
      error_code            = custom_error_response.value
      response_code         = 404
      response_page_path    = "/404.html"
      error_caching_min_ttl = 10
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = var.geo_restriction_type
      locations        = local.geo_locations
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = var.acm_certificate_arn == "" ? true : null
    acm_certificate_arn            = var.acm_certificate_arn == "" ? null : var.acm_certificate_arn
    ssl_support_method             = var.acm_certificate_arn == "" ? null : "sni-only"
    minimum_protocol_version       = var.acm_certificate_arn == "" ? "TLSv1" : "TLSv1.2_2021"
  }

  tags = {
    Name        = local.origin_domain
    ManagedBy   = "qovery-blueprint"
    Blueprint   = "aws-cloudfront"
    ClusterName = var.qovery_cluster_name
  }
}
