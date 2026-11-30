locals {
  use_s3        = var.s3_bucket_name != ""
  origin_domain = local.use_s3 ? data.aws_s3_bucket.origin[0].bucket_regional_domain_name : var.origin_domain_name

  root_document = var.default_root_object != "" ? var.default_root_object : "index.html"

  aliases       = var.aliases == "" ? [] : [for a in split(",", var.aliases) : trimspace(a)]
  geo_locations = var.geo_restriction_type == "none" ? [] : [for c in split(",", var.geo_restriction_locations) : trimspace(c)]
}

data "aws_s3_bucket" "origin" {
  count  = local.use_s3 ? 1 : 0
  bucket = var.s3_bucket_name
}

resource "aws_cloudfront_origin_access_control" "s3" {
  count                             = local.use_s3 ? 1 : 0
  name                              = "qovery-${substr(sha256(jsonencode([var.s3_bucket_name, var.s3_origin_path])), 0, 32)}"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_function" "spa" {
  count   = local.use_s3 && var.spa_fallback ? 1 : 0
  name    = "qovery-spa-${substr(sha256(jsonencode([var.s3_bucket_name, var.s3_origin_path])), 0, 32)}"
  runtime = "cloudfront-js-2.0"
  publish = true
  code    = templatefile("${path.module}/spa.js.tftpl", { root_document = jsonencode(local.root_document) })
}

resource "aws_cloudfront_distribution" "this" {
  enabled             = var.enabled
  is_ipv6_enabled     = var.is_ipv6_enabled
  comment             = var.comment
  price_class         = var.price_class
  aliases             = local.aliases
  default_root_object = local.use_s3 || var.default_root_object != "" ? local.root_document : null

  origin {
    domain_name              = local.origin_domain
    origin_id                = local.origin_domain
    origin_path              = local.use_s3 && var.s3_origin_path != "" ? var.s3_origin_path : null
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
    allowed_methods        = local.use_s3 ? ["GET", "HEAD"] : ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = local.origin_domain
    viewer_protocol_policy = var.viewer_protocol_policy
    compress               = true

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
