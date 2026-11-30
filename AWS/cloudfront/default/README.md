# AWS CloudFront

Creates an AWS CloudFront distribution in front of a single HTTP/S origin (an ALB, application host, or S3 website endpoint) or a private S3 bucket with configurable caching, price class, optional custom domains, and geo restrictions.

By default the distribution serves over the CloudFront-managed `*.cloudfront.net` certificate; set `aliases` + `acm_certificate_arn` (certificate must be in **us-east-1**) to serve custom domains.

## Credentials

Uses the Qovery cluster's AWS credentials (`credentials.default: cluster`). The credentials must allow the CloudFront and (when using ACM) certificate actions listed under [Required IAM permissions](#required-aws-iam-permissions). When `role_arn` is set, the listed permissions are needed by that role instead (see [Assuming an IAM role](#assuming-an-iam-role)).

## Variables

### Origin mode (choose one)

| Name | Type | Default | Description |
| --- | --- | --- | --- |
| `origin_domain_name` | string | | HTTP/S mode: bare origin hostname without a scheme or path. |
| `s3_bucket_name` | string | | Private S3 mode: name of an existing bucket, using its regional REST endpoint and signed requests. |
| `s3_origin_path` | string | | S3 only: `/preview-42` or another slash-prefixed object path, without a trailing slash. Unset serves the bucket root. |
| `spa_fallback` | bool | `true` | S3 only: rewrite extensionless routes to the root document. Requests under `/assets`, `/.well-known`, and final path segments containing a dot are left as is. |

### Distribution

| Name                  | Type   | Default                     | Description                                             |
| --------------------- | ------ | --------------------------- | ------------------------------------------------------- |
| `comment`             | string | `Managed by Qovery blueprint` | Distribution comment shown in the AWS console         |
| `enabled`             | bool   | `true`                      | Whether the distribution accepts end-user requests      |
| `is_ipv6_enabled`     | bool   | `true`                      | Enable IPv6                                             |
| `default_root_object` | string |                             | Unset = `index.html` in S3 mode, no root document in HTTP origin mode.    |
| `price_class`         | string | `PriceClass_100`            | `PriceClass_100`, `PriceClass_200`, or `PriceClass_All` |

### Origin

| Name                     | Type   | Default      | Description                                            |
| ------------------------ | ------ | ------------ | ------------------------------------------------------ |
| `origin_protocol_policy` | string | `https-only` | `http-only`, `https-only`, or `match-viewer`           |
| `origin_http_port`       | number | `80`         | Origin HTTP port                                       |
| `origin_https_port`      | number | `443`        | Origin HTTPS port                                      |

### Caching / viewer

| Name                     | Type   | Default             | Description                                             |
| ------------------------ | ------ | ------------------- | ------------------------------------------------------- |
| `viewer_protocol_policy` | string | `redirect-to-https` | `allow-all`, `https-only`, or `redirect-to-https`       |
| `min_ttl`                | number | `0`                 | Minimum cache TTL (seconds)                             |
| `default_ttl`            | number | `3600`              | Default cache TTL (seconds)                             |
| `max_ttl`                | number | `86400`             | Maximum cache TTL (seconds); must be `>= min_ttl`       |

### Custom domain & geo

| Name                        | Type   | Default | Description                                                                       |
| --------------------------- | ------ | ------- | --------------------------------------------------------------------------------- |
| `aliases`                   | string |         | Comma-separated custom domains (CNAMEs). Requires `acm_certificate_arn`.           |
| `acm_certificate_arn`       | string |         | ACM cert ARN for the custom domains (**must be in us-east-1**).                    |
| `geo_restriction_type`      | string | `none`  | `none`, `whitelist`, or `blacklist`                                               |
| `geo_restriction_locations` | string |         | Comma-separated ISO country codes (e.g. `US,FR`). Required when type is not `none`. |

### IAM role

| Name       | Type   | Default | Description                                                                                                                                         |
| ---------- | ------ | ------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| `role_arn` | string | —       | Unset = use the cluster credentials directly. Set an IAM role ARN of the cluster's AWS account to assume it; cross-account roles are not supported. |

## Outputs

| Name               | Description                                                     |
| ------------------ | --------------------------------------------------------------- |
| `distribution_id`  | CloudFront distribution ID                                      |
| `distribution_arn` | CloudFront distribution ARN                                     |
| `domain_name`      | CloudFront domain name (`*.cloudfront.net`) to point traffic at |
| `url`              | Full HTTPS URL of the distribution (`https://<domain_name>`)    |
| `hosted_zone_id`   | CloudFront hosted zone ID (for a Route53 alias record)          |
| `status`           | Distribution deployment status                                  |
| `etag`             | Current version identifier (ETag)                               |

## Notes

- Caching uses the self-contained `forwarded_values` config (query strings forwarded only for HTTP origins, cookies never), so the blueprint doesn't depend on a managed cache policy id. The AWS provider is pinned to `~> 5.0`.
- CloudFront is a global service; the provider `region` (from the cluster) only configures the AWS client.

## Publish a static SPA from private S3

1. Create an [S3 blueprint](../../s3/default) with its managed bucket policy enabled. Keep S3 Block Public Access on.
2. Deploy this blueprint with `s3_bucket_name` and optionally `s3_origin_path = /preview-42`. Use one distinct bucket/prefix combination per distribution. The endpoint does not have read access until step 3.
3. Set `cloudfront_distribution_arn` on the S3 blueprint to this distribution's `distribution_arn` output. If using `s3_origin_path`, set `cloudfront_read_prefix` to that same path without the leading slash. CloudFront never writes the bucket policy.
4. From CI, upload assets before publishing `index.html` at the same prefix. Keep prior fingerprinted assets to support open tabs and rollbacks. Use `Cache-Control: no-cache` on the entry HTML with `min_ttl = 0`, and `Cache-Control: public, max-age=31536000, immutable` only for fingerprinted files. Set `max_ttl = 31536000` if the edge cache should also honor the full one-year TTL.
5. Use the `url` output. This is a public HTTPS viewer endpoint; the bucket itself remains private. Do not publish private content without separate viewer access controls. A missing asset may return S3's 403 rather than 404, but must not be served as successful HTML by the SPA rewrite.

## Assuming an IAM role

Optional. Set the `role_arn` variable to make the blueprint assume an IAM role instead of using the configured credentials directly; leave it unset to use them as is.

- Format: `arn:aws:iam::<account-id>:role/<name>`, with an optional path (`role/<path>/<name>`). The `aws-cn`, `aws-us-gov` and `aws-iso*` partitions are accepted too.
- The role must be in the **same AWS account** as the credentials; cross-account roles are not supported.
- The role's trust policy must allow the deploy credentials' IAM principal to assume it.
- The role itself must carry the permissions listed in [Required AWS IAM permissions](#required-aws-iam-permissions).

## Required AWS IAM permissions

> When `role_arn` is set, Terraform makes these AWS calls as the assumed role, so the permissions below belong to that role. Access to a user-provided Terraform backend, if you use one, is not covered by `role_arn`: it keeps using the deploy credentials.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "cloudfront:CreateDistribution",
        "cloudfront:GetDistribution",
        "cloudfront:UpdateDistribution",
        "cloudfront:DeleteDistribution",
        "cloudfront:TagResource",
        "cloudfront:UntagResource",
        "cloudfront:ListTagsForResource",
        "acm:DescribeCertificate",
        "acm:ListCertificates"
      ],
      "Resource": "*"
    }
  ]
}
```


Private S3 mode additionally needs `s3:ListBucket` and `s3:GetBucketLocation` on the origin bucket for the lookup, and CloudFront create/read/update/delete origin access control permissions. When `spa_fallback` is enabled, it also needs CloudFront create/describe/get/update/publish/delete function permissions. The deploy role does not need `s3:GetObject` for serving and does not modify the S3 policy.
