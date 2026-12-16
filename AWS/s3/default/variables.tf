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

variable "allow_cloudfront_read" {
  description = "Unset = no CloudFront access. Set true to let CloudFront distributions of this AWS account read objects; needs bucket_policy."
  type        = bool
  default     = false
}

variable "cloudfront_read_prefix" {
  description = "Unset = CloudFront reads the whole bucket. Set a folder such as site or site/v1, no leading or trailing /, to limit reads to it; needs allow_cloudfront_read."
  type        = string
  default     = ""

  validation {
    condition     = var.cloudfront_read_prefix == "" || can(regex("^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*$", var.cloudfront_read_prefix))
    error_message = "cloudfront_read_prefix must be folder names of letters, digits, '_' or '-' joined by '/', with no leading or trailing '/' and no '.' or '..' (e.g. site or site/v1)."
  }
}

variable "random_suffix" {
  description = "Unset = the bucket is named bucket_name. Set true to add a random 8-character suffix (bucket_name then 54 chars max); changing it replaces the bucket."
  type        = bool
  default     = false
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
