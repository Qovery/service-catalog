output "bucket_arn" {
  description = "Bucket ARN"
  value       = aws_s3_bucket.this.arn
}

output "bucket_name" {
  description = "Bucket name, lowercased, with the random suffix when set"
  value       = aws_s3_bucket.this.id
}

output "bucket_region" {
  description = "Bucket region"
  value       = aws_s3_bucket.this.region
}

output "bucket_regional_domain_name" {
  description = "Regional domain name, <bucket>.s3.<region>.amazonaws.com"
  value       = aws_s3_bucket.this.bucket_regional_domain_name
}
