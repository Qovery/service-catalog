# AWS CloudFront

Creates an AWS CloudFront distribution in front of a single HTTP/S origin (an ALB, application host, or S3 website endpoint) or a folder of a private S3 bucket, with configurable caching, price class, optional custom domains, and geo restrictions.

By default the distribution serves over the CloudFront-managed `*.cloudfront.net` certificate; set `aliases` + `acm_certificate_arn` (certificate must be in **us-east-1**) to serve custom domains.

## Credentials

Uses the Qovery cluster's AWS credentials (`credentials.default: cluster`). The credentials must allow the CloudFront and (when using ACM) certificate actions listed under [Required IAM permissions](#required-aws-iam-permissions). When `role_arn` is set, the listed permissions are needed by that role instead (see [Assuming an IAM role](#assuming-an-iam-role)).

## Variables

### Origin (set exactly one)

| Name                 | Type   | Description                                                                                          |
| -------------------- | ------ | ---------------------------------------------------------------------------------------------------- |
| `origin_domain_name` | string | Custom mode: the origin hostname CloudFront pulls from (e.g. an ALB, app host, or S3 website endpoint). Bare hostname, no scheme or path. |
| `s3_bucket_name`     | string | S3 mode: a private bucket of the cluster's AWS account, read through an origin access control. 3–63 lowercase letters, digits or hyphens, starting and ending with a letter or digit; no dots. See [Serve a private S3 bucket](#serve-a-private-s3-bucket). |

### S3 mode

For a custom origin, leave `s3_bucket_region` and `s3_origin_path` empty. The blueprint validates any explicit bucket region in both modes, but only uses it for S3 origins. Custom origins reject `s3_origin_path` and ignore `spa_fallback`.

| Name               | Type   | Default          | Description |
| ------------------ | ------ | ---------------- | ----------- |
| `s3_bucket_region` | string | cluster region   | Commercial AWS region of the bucket. Defaults to the cluster region. |
| `s3_origin_path`   | string | bucket root      | Folder served as the site root, e.g. `/site` or `/site/v1`: folder names of letters, digits, `_` or `-`, each after a `/`, no trailing `/`, no `.` or `..`. |
| `spa_fallback`     | bool   | `true`           | A path whose last part has no dot loads the root document, so deep links open the app. Paths under `/assets/` and `/.well-known/` are never rewritten. `false` serves every path as is. |

### Distribution

| Name                  | Type   | Default                     | Description                                             |
| --------------------- | ------ | --------------------------- | ------------------------------------------------------- |
| `comment`             | string | `Managed by Qovery blueprint` | Distribution comment shown in the AWS console         |
| `enabled`             | bool   | `true`                      | Whether the distribution accepts end-user requests      |
| `is_ipv6_enabled`     | bool   | `true`                      | Enable IPv6                                             |
| `default_root_object` | string |                             | Object returned for the root URL (e.g. `index.html`). Empty = none in custom mode, `index.html` in S3 mode, where deep links load it too. |
| `price_class`         | string | `PriceClass_100`            | `PriceClass_100`, `PriceClass_200`, or `PriceClass_All` |

### Custom origin connection

Custom mode only: S3 mode always connects over HTTPS with signed requests.

| Name                     | Type   | Default      | Description                                            |
| ------------------------ | ------ | ------------ | ------------------------------------------------------ |
| `origin_protocol_policy` | string | `https-only` | `http-only`, `https-only`, or `match-viewer`           |
| `origin_http_port`       | number | `80`         | Origin HTTP port                                       |
| `origin_https_port`      | number | `443`        | Origin HTTPS port                                      |

### Caching / viewer

| Name                     | Type   | Default             | Description                                             |
| ------------------------ | ------ | ------------------- | ------------------------------------------------------- |
| `viewer_protocol_policy` | string | `redirect-to-https` | `allow-all`, `https-only`, or `redirect-to-https`. `allow-all` is refused in S3 mode. |
| `min_ttl`                | number | `0`                 | Minimum cache TTL (seconds). Must be `0` in S3 mode, so a new `index.html` shows on the next page load. |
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

- Caching uses the self-contained `forwarded_values` config (query string forwarded in custom mode only, cookies never), so the blueprint doesn't depend on a managed cache policy id. The AWS provider is pinned to `~> 5.0`.
- CloudFront is a global service; the provider `region` (from the cluster) only configures the AWS client.

## Serve a private S3 bucket

Set `s3_bucket_name` instead of `origin_domain_name`. The distribution then reads the bucket's regional endpoint (`<bucket>.s3.<region>.amazonaws.com`, `aws` partition) through an origin access control that signs every request, so the bucket stays private with Block Public Access on.

1. Create the bucket with the [S3 blueprint](../../s3/default): `bucket_policy = true`, `allow_cloudfront_read = true`, and `cloudfront_read_prefix` set to `s3_origin_path` without its leading `/` (`site` for `/site`). The S3 blueprint stays the only writer of the bucket policy; this blueprint never touches it.
2. Deploy this blueprint with `s3_bucket_name`, `s3_origin_path` and, when the bucket is in another region than the cluster, `s3_bucket_region`.
3. Upload a release in this order, and delete nothing a page still open may load:
   - hashed and other non-HTML files first, with `Cache-Control: public, max-age=31536000, immutable` on hashed files;
   - the other HTML files, then the root `index.html` last, with `Cache-Control: no-cache`.
4. Serve the `url` output. It is public: put only public site files under the prefix.

What S3 mode sets, whatever the other variables say:

- **GET and HEAD only**, no query string forwarded, `min_ttl = 0`, and `allow-all` refused.
- **Security headers**: the AWS managed `SecurityHeadersPolicy` (HSTS, `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy`, `X-XSS-Protection`).
- **A real 404**: S3 answers 403 for a missing key (the distribution can't list the bucket) and 404 for a missing bucket. Both become a 404 with the site's `/404.html`, cached 10 seconds. Ship a `404.html` at the root of the folder.
- **Deep links** (`spa_fallback`): a CloudFront function on viewer requests sends a path whose last part has no dot to the root document. A last part with a dot is a file and is never rewritten, so a missing `/assets/app.js` is a 404, never the app with a 200; a route like `/docs/v1.2` is treated as a file too.

Quotas: each distribution in S3 mode creates one origin access control and, with `spa_fallback`, one CloudFront function. An AWS account holds 100 of each by default. Changing `s3_bucket_name` or `s3_origin_path` renames both; the new function is attached before the old one is deleted.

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
        "cloudfront:CreateOriginAccessControl",
        "cloudfront:GetOriginAccessControl",
        "cloudfront:UpdateOriginAccessControl",
        "cloudfront:DeleteOriginAccessControl",
        "cloudfront:CreateFunction",
        "cloudfront:DescribeFunction",
        "cloudfront:GetFunction",
        "cloudfront:UpdateFunction",
        "cloudfront:PublishFunction",
        "cloudfront:DeleteFunction",
        "acm:DescribeCertificate",
        "acm:ListCertificates"
      ],
      "Resource": "*"
    }
  ]
}
```

The `OriginAccessControl` and `Function` actions are used in S3 mode only. S3 mode needs no S3 action: CloudFront reads the bucket under the policy the S3 blueprint writes.
