# -----------------------------------------------------------------------------
# Qovery Variables
# -----------------------------------------------------------------------------

variable "region" {
  description = "AWS region (from cluster, overridable)"
  type        = string
}

variable "qovery_cluster_name" {
  description = "Qovery cluster name (for tagging)"
  type        = string
}

# Emitted as cost/identification tags on the bucket. Filled from the qbm.yml context variables and
# carrying no default, so a value that never arrives fails at variable resolution rather than
# tagging the bucket with an empty id.
variable "qovery_cluster_id" {
  description = "Qovery cluster short id (engine kubernetes_cluster_id)."
  type        = string
}

variable "qovery_cluster_long_id" {
  description = "Qovery cluster long id."
  type        = string
}

# -----------------------------------------------------------------------------
# User Variables
# -----------------------------------------------------------------------------

variable "bucket_name" {
  description = "Globally unique, auto-lowercased: 3–63 letters, digits or hyphens, starting and ending with a letter or digit. No underscores."
  type        = string

  validation {
    condition     = length(var.bucket_name) >= 3 && length(var.bucket_name) <= 63
    error_message = "bucket_name must be between 3 and 63 characters."
  }

  validation {
    # Underscores, spaces, and other special chars are forbidden even after lowercasing.
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", lower(var.bucket_name)))
    error_message = "bucket_name must contain only letters, digits, and hyphens, and must start and end with a letter or digit. Underscores are not allowed."
  }

  validation {
    # AWS reserved prefix for S3 access point aliases.
    condition     = !startswith(lower(var.bucket_name), "xn--")
    error_message = "bucket_name must not start with 'xn--'."
  }

  validation {
    condition     = !endswith(lower(var.bucket_name), "-s3alias")
    error_message = "bucket_name must not end with '-s3alias'."
  }

  validation {
    # Bucket names that look like IP addresses are rejected by AWS.
    condition     = !can(regex("^\\d+\\.\\d+\\.\\d+\\.\\d+$", var.bucket_name))
    error_message = "bucket_name must not be formatted as an IP address (e.g. 192.168.1.1)."
  }
}

variable "versioning" {
  description = "Enable object versioning"
  type        = bool
  default     = true
}

variable "encryption" {
  description = "Enable server-side encryption (AES-256)"
  type        = bool
  default     = true
}

variable "force_destroy" {
  description = "Allow bucket deletion even if it contains objects"
  type        = bool
  default     = false
}

variable "bucket_policy" {
  description = "Enforce TLS: attach a bucket policy that denies plain HTTP requests"
  type        = bool
  default     = true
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

variable "cloudfront_distribution_arn" {
  type        = string
  default     = ""
  description = "Unset = no CloudFront access. Set the exact ARN of one distribution; requires the blueprint-managed bucket policy."

  validation {
    condition     = var.cloudfront_distribution_arn == "" || can(regex("^arn:aws:cloudfront::[0-9]{12}:distribution/[A-Z0-9]+$", var.cloudfront_distribution_arn))
    error_message = "cloudfront_distribution_arn must be the ARN of one CloudFront distribution, without wildcards."
  }
}

variable "cloudfront_read_prefix" {
  type        = string
  default     = ""
  description = "Unset = allow the configured distribution to read the entire bucket. Set an object prefix without leading or trailing slashes."

  validation {
    condition     = var.cloudfront_read_prefix == "" || can(regex("^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*$", var.cloudfront_read_prefix))
    error_message = "cloudfront_read_prefix must contain slash-separated segments of letters, digits, hyphens or underscores."
  }
}
