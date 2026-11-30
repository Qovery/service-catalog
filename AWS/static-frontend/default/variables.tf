variable "region" {
  type = string
}
variable "name" {
  type = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,38}[a-z0-9]$", var.name))
    error_message = "Use a lowercase DNS label of 4 to 40 characters."
  }
}
variable "bucket_name" {
  type = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.bucket_name))
    error_message = "Use a valid bucket name."
  }
}
variable "release_prefix" {
  type    = string
  default = "preview"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,39}$", var.release_prefix))
    error_message = "Use a single lowercase path segment."
  }
}
