# -----------------------------------------------------------------------------
# AWS S3 Bucket
# -----------------------------------------------------------------------------

resource "random_string" "suffix" {
  count = var.random_suffix ? 1 : 0

  length  = 8
  upper   = false
  special = false
}

locals {
  bucket_name = var.random_suffix ? "${lower(var.bucket_name)}-${random_string.suffix[0].result}" : lower(var.bucket_name)
}

resource "aws_s3_bucket" "this" {
  bucket        = local.bucket_name
  force_destroy = var.force_destroy

  tags = {
    ManagedBy   = "terraform"
    Service     = "s3"
    ClusterName = var.qovery_cluster_name

    # Native-parity Qovery context tags, filled from the qbm.yml context variables.
    cluster_id      = var.qovery_cluster_id
    cluster_long_id = var.qovery_cluster_long_id
    region          = var.region
  }

  lifecycle {
    precondition {
      condition     = !var.allow_cloudfront_read || var.bucket_policy
      error_message = "allow_cloudfront_read needs the bucket policy it is written into: set bucket_policy to true, or allow_cloudfront_read to false."
    }

    precondition {
      condition     = var.cloudfront_read_prefix == "" || var.allow_cloudfront_read
      error_message = "cloudfront_read_prefix only applies to CloudFront reads: set allow_cloudfront_read to true, or leave cloudfront_read_prefix empty."
    }

    precondition {
      condition     = !var.random_suffix || length(var.bucket_name) <= 54
      error_message = "random_suffix adds 9 characters to bucket_name, past the 63-character S3 limit: shorten bucket_name to 54 characters or fewer, or set random_suffix to false."
    }
  }
}

resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id

  versioning_configuration {
    status = var.versioning ? "Enabled" : "Suspended"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  count  = var.encryption ? 1 : 0
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket = aws_s3_bucket.this.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_partition" "current" {
  count = var.allow_cloudfront_read ? 1 : 0
}

data "aws_caller_identity" "current" {
  count = var.allow_cloudfront_read ? 1 : 0
}

locals {
  cloudfront_read_resource = var.cloudfront_read_prefix == "" ? "${aws_s3_bucket.this.arn}/*" : "${aws_s3_bucket.this.arn}/${var.cloudfront_read_prefix}/*"

  cloudfront_read_statements = var.allow_cloudfront_read ? [{
    Sid       = "AllowCloudFrontRead"
    Effect    = "Allow"
    Principal = { Service = "cloudfront.amazonaws.com" }
    Action    = "s3:GetObject"
    Resource  = local.cloudfront_read_resource
    Condition = {
      ArnLike = {
        "aws:SourceArn" = "arn:${data.aws_partition.current[0].partition}:cloudfront::${data.aws_caller_identity.current[0].account_id}:distribution/*"
      }
      StringEquals = {
        "aws:SourceAccount" = data.aws_caller_identity.current[0].account_id
      }
    }
  }] : []
}

resource "aws_s3_bucket_policy" "this" {
  count  = var.bucket_policy ? 1 : 0
  bucket = aws_s3_bucket.this.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([{
      Sid       = "EnforceSecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource = [
        aws_s3_bucket.this.arn,
        "${aws_s3_bucket.this.arn}/*"
      ]
      Condition = {
        Bool = {
          "aws:SecureTransport" = "false"
        }
      }
    }], local.cloudfront_read_statements)
  })
}

