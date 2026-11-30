# AWS S3 Bucket

Creates an S3 bucket with encryption, versioning, and public access block configured. The bucket name is automatically lowercased before creation.

## Variables

| Name            | Type   | Required | Sensitive | Default | Description                                                                                                                                                                                                                |
| --------------- | ------ | -------- | --------- | ------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `bucket_name`   | string | yes      |           | —       | Globally unique bucket name. Auto-lowercased. 3–63 chars; letters, digits, and hyphens only; must start and end with a letter or digit. Underscores, IP-address format, `xn--` prefix, and `-s3alias` suffix are rejected. |
| `versioning`    | bool   | no       |           | `true`  | Enable object versioning                                                                                                                                                                                                   |
| `encryption`    | bool   | no       |           | `true`  | Enable AES-256 server-side encryption                                                                                                                                                                                      |
| `force_destroy` | bool   | no       |           | `false` | Allow bucket deletion even if it contains objects                                                                                                                                                                          |
| `bucket_policy` | bool   | no       |           | `true`  | Enforce TLS: attach a bucket policy that denies plain HTTP requests                                                                                                                                                        |
| `role_arn`      | string | no       |           | —       | Unset = use the cluster credentials directly. Set an IAM role ARN of the cluster's AWS account to assume it; cross-account roles are not supported.                                                                        |
| `cloudfront_distribution_arn` | string | no | | — | Exact ARN of one CloudFront distribution. Requires `bucket_policy = true`. |
| `cloudfront_read_prefix` | string | no | | — | Optional object prefix (e.g. `preview-42`) readable by that distribution. Unset grants it reads across the bucket. |

## Outputs

| Name            | Description              |
| --------------- | ------------------------ |
| `bucket_arn`    | Bucket ARN               |
| `bucket_name`   | Bucket name (lowercased) |
| `bucket_region` | Bucket region            |

## CloudFront access

Set `cloudfront_distribution_arn` after deploying the [CloudFront blueprint](../../cloudfront/default) in private S3 mode. Set `cloudfront_read_prefix` to match its origin path without the leading slash if serving only one folder. Do not set a distribution wildcard. The same policy still enforces TLS, and S3 Block Public Access stays on. No new S3 deploy permissions are required.

## Upgrading to 1.2.0

`bucket_policy` defaults to `true`, so upgrading an existing bucket attaches the TLS policy. S3 holds a single policy per bucket: this one **replaces** any policy attached outside the blueprint. Preview the update before applying it (the plan shows `aws_s3_bucket_policy.this[0]` being created), and set `bucket_policy = false` if the bucket relies on a policy managed elsewhere. Setting it to `false` after the policy was replaced deletes the policy; it does not restore the previous one.

## Assuming an IAM role

Optional. Set the `role_arn` variable to make the blueprint assume an IAM role instead of using the configured credentials directly; leave it unset to use them as is.

- Format: `arn:aws:iam::<account-id>:role/<name>`, with an optional path (`role/<path>/<name>`). The `aws-cn`, `aws-us-gov` and `aws-iso*` partitions are accepted too.
- The role must be in the **same AWS account** as the credentials; cross-account roles are not supported.
- The role's trust policy must allow the deploy credentials' IAM principal to assume it.
- The role itself must carry the permissions listed in [Required AWS IAM permissions](#required-aws-iam-permissions).

## Required AWS IAM permissions

> When `role_arn` is set, Terraform makes these AWS calls as the assumed role, so the permissions below belong to that role. Access to a user-provided Terraform backend, if you use one, is not covered by `role_arn`: it keeps using the deploy credentials.

Unless `role_arn` is set, the credentials used to deploy this blueprint must allow the actions below. Resource scope: `arn:aws:s3:::*` (bucket-level) and `arn:aws:s3:::*/*` (object-level). The last two statements, `s3:ListBucketVersions` and the object deletes, are only needed when `force_destroy = true`: Terraform uses them to empty the bucket before deleting it.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "s3:CreateBucket",
        "s3:DeleteBucket",
        "s3:ListBucket",
        "s3:GetBucketLocation",
        "s3:GetBucketVersioning",
        "s3:PutBucketVersioning",
        "s3:GetEncryptionConfiguration",
        "s3:PutEncryptionConfiguration",
        "s3:GetBucketPublicAccessBlock",
        "s3:PutBucketPublicAccessBlock",
        "s3:GetBucketTagging",
        "s3:PutBucketTagging",
        "s3:GetBucketPolicy",
        "s3:PutBucketPolicy",
        "s3:DeleteBucketPolicy",
        "s3:GetBucketAcl",
        "s3:GetBucketCORS",
        "s3:GetBucketWebsite",
        "s3:GetBucketLogging",
        "s3:GetLifecycleConfiguration",
        "s3:GetReplicationConfiguration",
        "s3:GetAccelerateConfiguration",
        "s3:GetBucketRequestPayment",
        "s3:GetBucketObjectLockConfiguration",
        "s3:GetBucketOwnershipControls"
      ],
      "Resource": "arn:aws:s3:::*"
    },
    {
      "Effect": "Allow",
      "Action": "s3:ListBucketVersions",
      "Resource": "arn:aws:s3:::*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "s3:DeleteObject",
        "s3:DeleteObjectVersion"
      ],
      "Resource": "arn:aws:s3:::*/*"
    }
  ]
}
```
