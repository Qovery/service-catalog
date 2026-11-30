# Qovery-injected variables (auto-filled from cluster context)
variable "region" {
  type        = string
  description = "AWS region (used to configure the provider; CloudFront itself is global)"
}

variable "qovery_cluster_name" {
  type        = string
  description = "Qovery cluster name, used for resource tagging"
}

# User-provided variables
variable "origin_domain_name" {
  type        = string
  default     = ""
  description = "Unset in private S3 mode. Otherwise set a bare origin hostname, with no scheme or path."

  validation {
    condition     = var.origin_domain_name == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9.-]*$", var.origin_domain_name))
    error_message = "origin_domain_name must be a bare hostname without a scheme or path."
  }

  validation {
    condition     = (var.origin_domain_name != "") != (var.s3_bucket_name != "")
    error_message = "Set exactly one of origin_domain_name or s3_bucket_name."
  }
}

variable "s3_bucket_name" {
  type        = string
  default     = ""
  description = "Unset = use an HTTP origin. Set an existing private S3 bucket name to enable signed S3 requests."

  validation {
    condition     = var.s3_bucket_name == "" || can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.s3_bucket_name))
    error_message = "s3_bucket_name must be a lowercase bucket name."
  }
}

variable "s3_origin_path" {
  type        = string
  default     = ""
  description = "Unset = serve the bucket root in S3 mode. Set a prefix such as /preview-42, without a trailing slash."

  validation {
    condition     = var.s3_origin_path == "" || (var.s3_bucket_name != "" && can(regex("^(/[A-Za-z0-9_-]+)+$", var.s3_origin_path)))
    error_message = "s3_origin_path requires an S3 bucket and slash-prefixed segments containing letters, digits, hyphens or underscores."
  }
}

variable "spa_fallback" {
  type        = bool
  default     = true
  description = "In S3 mode, serve the root document for extensionless page routes. Asset requests keep their original path."
}

variable "comment" {
  type        = string
  default     = "Managed by Qovery blueprint"
  description = "Free text shown in the AWS console"
}

variable "enabled" {
  type        = bool
  default     = true
  description = "Whether the distribution accepts end-user requests"
}

variable "is_ipv6_enabled" {
  type        = bool
  default     = true
  description = "Enable IPv6 for the distribution"
}

variable "default_root_object" {
  type        = string
  default     = ""
  description = "Unset = index.html in S3 mode, no root document in HTTP origin mode."
}

variable "price_class" {
  type        = string
  default     = "PriceClass_100"
  description = "Edge location price class"

  validation {
    condition     = contains(["PriceClass_100", "PriceClass_200", "PriceClass_All"], var.price_class)
    error_message = "price_class must be one of: PriceClass_100, PriceClass_200, PriceClass_All."
  }
}

# Origin connection
variable "origin_protocol_policy" {
  type        = string
  default     = "https-only"
  description = "How CloudFront connects to the origin"

  validation {
    condition     = contains(["http-only", "https-only", "match-viewer"], var.origin_protocol_policy)
    error_message = "origin_protocol_policy must be one of: http-only, https-only, match-viewer."
  }
}

variable "origin_http_port" {
  type        = number
  default     = 80
  description = "Origin HTTP port"
}

variable "origin_https_port" {
  type        = number
  default     = 443
  description = "Origin HTTPS port"
}

# Viewer behavior
variable "viewer_protocol_policy" {
  type        = string
  default     = "redirect-to-https"
  description = "How viewers connect to CloudFront"

  validation {
    condition     = contains(["allow-all", "https-only", "redirect-to-https"], var.viewer_protocol_policy)
    error_message = "viewer_protocol_policy must be one of: allow-all, https-only, redirect-to-https."
  }
}

variable "min_ttl" {
  type        = number
  default     = 0
  description = "In seconds"
}

variable "default_ttl" {
  type        = number
  default     = 3600
  description = "In seconds, for responses without Cache-Control or Expires headers"
}

variable "max_ttl" {
  type        = number
  default     = 86400
  description = "In seconds; must be ≥ min_ttl"

  validation {
    condition     = var.max_ttl >= var.min_ttl
    error_message = "max_ttl must be greater than or equal to min_ttl."
  }
}

# Custom domain (optional)
variable "aliases" {
  type        = string
  default     = ""
  description = "Empty = the default *.cloudfront.net domain. Otherwise comma-separated custom domains (CNAMEs); requires acm_certificate_arn."

  validation {
    # CloudFront rejects aliases without a matching ACM certificate.
    condition     = var.aliases == "" || var.acm_certificate_arn != ""
    error_message = "acm_certificate_arn is required when aliases are set."
  }
}

variable "acm_certificate_arn" {
  type        = string
  default     = ""
  description = "Empty = default CloudFront certificate. Set it for the custom domains; must be in us-east-1."
}

# Geo restrictions
variable "geo_restriction_type" {
  type        = string
  default     = "none"
  description = "Geo restriction mode"

  validation {
    condition     = contains(["none", "whitelist", "blacklist"], var.geo_restriction_type)
    error_message = "geo_restriction_type must be one of: none, whitelist, blacklist."
  }
}

variable "geo_restriction_locations" {
  type        = string
  default     = ""
  description = "Comma-separated ISO 3166-1-alpha-2 country codes (e.g. US,FR). Required when geo_restriction_type is not none."

  validation {
    condition     = var.geo_restriction_type == "none" || var.geo_restriction_locations != ""
    error_message = "geo_restriction_locations is required when geo_restriction_type is whitelist or blacklist."
  }
}

variable "role_arn" {
  description = "Unset = use the cluster credentials directly. Set an IAM role ARN of the cluster's AWS account to assume it; cross-account roles are not supported."
  type        = string
  default     = ""

  validation {
    condition     = var.role_arn == "" || can(regex("^arn:aws(-cn|-us-gov|-iso|-iso-[bef])?:iam::[0-9]{12}:role(/|/[!-~]{1,510}/)[A-Za-z0-9+=,.@_-]{1,64}$", var.role_arn))
    error_message = "role_arn must be an IAM role ARN (arn:aws:iam::<account-id>:role/<name>)."
  }
}
