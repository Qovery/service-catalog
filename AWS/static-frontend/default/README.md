# Static frontend (S3 + CloudFront)

Deploys a static site from your Git repository: a private S3 bucket, a CloudFront distribution that serves it over HTTPS, and the site itself, built from the repository's own Dockerfile and uploaded into the bucket.

This is a `StackBlueprint`. It holds no Terraform of its own: it composes two released blueprints of this catalog and one Build, and q-core deploys them as three stages, in order, in one deployment. It is available only to organizations where Qovery has turned stacks on.

## What it creates

| Stage | Source | What it is |
| --- | --- | --- |
| `storage` | [`AWS/s3/default/1.5.0`](../../s3/default) | A private, versioned, encrypted bucket. CloudFront distributions of the account can read its `site/` folder, and nothing public can read it: Block Public Access is on. |
| `cdn` | [`AWS/cloudfront/default/1.3.0`](../../cloudfront/default) | A distribution in S3 mode on the bucket's `/site` folder: origin access control, SPA routing and security headers. |
| `site` | `Build` | Your project's Build, given when the stack is created. Each deployment builds the image, reads `site_folder` out of it and uploads the files to the bucket under `site/`. |

Each stage starts once the previous one is deployed, and reads what it needs from it: the `cdn` and `site` stages take the bucket's name and region from the `storage` stage's outputs. The site's URL is the `cdn` stage's `url` output.

## Variables

### Required

| Name | Type | Description |
| --- | --- | --- |
| `bucket_name` | string | Use 3–54 letters, digits or hyphens, starting and ending with a letter or digit. S3 reserves the prefix `xn--` and suffix `-s3alias`, regardless of case. The stack lowercases the name and appends a hyphen and 8 random letters or digits. |
| `site_folder` | string | Absolute path of the built site inside your image, such as `/usr/share/nginx/html` or `/app/dist`. Never `/`, and no `.` or `..` segment. The folder and its parents must hold only regular files and folders, since a link or a device fails the deployment, and at most 10 000 files and 512 MiB. Include `404.html` at the root of this folder for missing files. |

Every other input of the two members is either pinned by the stack (below) or left to the member's default.

## Create it

The repository needs a Dockerfile whose image holds the built site in `site_folder`. Qovery doesn't write one.

1. Create a Build of the repository in the environment's project, with the existing Build API: the Git repository, the Dockerfile's path and the build variables are set there. The environment must be on the Build's home cluster.
2. Create the stack with the existing blueprint endpoint, naming that Build for the `site` stage:

   ```
   POST /environment/{environmentId}/blueprint?deploy=true
   {
     "name": "my-site",
     "tag": "AWS/static-frontend/default/1.0.0",
     "icon": "app://qovery-console/cloudfront",
     "kind": "StackBlueprint",
     "variables": [
       {"name": "bucket_name", "value": "my-site"},
       {"name": "site_folder", "value": "/usr/share/nginx/html"}
     ],
     "stage_sources": [
       {"stage": "site", "build": {"build_id": "<build id>", "tag": "latest"}}
     ]
   }
   ```

3. Follow `GET /blueprint/{id}`: `members` lists each stage's service, and `latest_deployment.phase` and `latest_deployment.failed_member` say which stage runs or failed, and why.
4. Once it is deployed, open the site: its URL is the `cdn` member's `url` output. Qovery publishes each Terraform output of a member as a built-in variable of the environment, as for any Terraform blueprint: `QOVERY_OUTPUT_TERRAFORM_<short id>_<output>`, where the short id is `Z` and the first 8 characters of the `cdn` member's `service_id`. List them with `GET /variable?parent_id=<environmentId>&scope=ENVIRONMENT`, or on the environment's variables page in the console.

## What the stack pins, and why

These member inputs are set by the stack and can't be changed when it is created:

| Stage | Input | Value | Why |
| --- | --- | --- | --- |
| `storage` | `random_suffix` | `true` | A bucket name is global: the suffix keeps a stack, or a clone of its environment, from taking or guessing another one's bucket. |
| `storage` | `bucket_policy` | `true` | The CloudFront read is a statement of that policy, next to the TLS-only deny. |
| `storage` | `allow_cloudfront_read` | `true` | The distribution reads the private bucket through origin access control; the bucket stays private, with Block Public Access on. |
| `storage` | `cloudfront_read_prefix` | `site` | CloudFront reads the `site/` folder only. |
| `storage` | `force_destroy` | `true` | The bucket holds the uploaded site, which the next deployment rebuilds. Without it, deleting the stack stops at `BucketNotEmpty`. |
| `cdn` | `s3_origin_path` | `/site` | The same folder the bucket opens to CloudFront and the site is uploaded to. |
| `site` | `publish.prefix` | `site` | The site lands in the folder CloudFront reads, and nowhere else in the bucket. |

The bucket and the region the site is uploaded to come only from the `storage` stage's outputs, so a stack never writes outside its own bucket. The stack runs every member with the cluster's credentials (`spec.credentials: cluster`).

## Deploying and releasing

- **A deployment runs every stage**: the bucket and the distribution are planned and applied again (with no change when nothing moved), then the site is built and uploaded.
- **The upload order keeps open tabs working.** Every non-HTML file goes first, then the release record, then the HTML files, the root `index.html` last. Nothing is deleted, so a page opened before a release still loads its lazy files after it, and the new version shows on the next page load with no cache purge.
- **Cache headers.** A non-HTML file under `assets/`, `_next/static/` or `static/`, or one whose name has a hash segment (8 to 64 letters, digits or `_`, with at least one digit and one letter, between `.` or `-`), gets `Cache-Control: public, max-age=31536000, immutable`. Every other file, every HTML file included, gets `no-cache`. A file under those folders is cached for a year even without a hash in its name, so a changed `assets/logo.svg` stays stale in browsers: hash the names there, or keep a file you change in place elsewhere. The hash test is loose too: `background1.jpg` and `team2024.png` count as hashed, so they are cached for a year. Rename such a file whenever you change it, or give it a name with no such segment.
- **SPA routes** such as `/docs/setup` load `index.html` with HTTP 200 whenever the last path segment has no dot. The app handles unknown routes.
- **File requests** go directly to S3. These include paths with a dot in the last segment, such as `/docs/v1.2`, and all paths under `/assets` or `/.well-known`, even without a dot. For a missing file, CloudFront serves `404.html` with HTTP 404. If that page is missing too, CloudFront can return HTTP 403.
- **Everything in the folder is public.** A value the build writes into the files is served to anyone. Pass secrets to the build as Build secrets only, never as public build variables (`VITE_`, `NEXT_PUBLIC_`, …).
- **Each upload writes a release record**, `site/.qovery/releases/<execution id>.json`, and the distribution serves it publicly like any other file. It holds the ids, the image repository and digest, the commit id, the folder and the file list. It never holds the registry host, the AWS account or a secret.
- **A failed build or upload fails the deployment**, and the stack names the `site` stage and the cause. What the previous release uploaded keeps serving, except when the failure comes while the HTML uploads: some pages may then be on the new release already, so deploy again.

## Deleting it

Delete the stack with `DELETE /blueprint/{id}`. Its stages are deleted in reverse order: the site, then the distribution, then the bucket once the distribution is gone, with the files in it. A member can't be deleted, moved or changed on its own.

## Not in this version

- No custom domain: the site is served on the distribution's `*.cloudfront.net` domain.
- No preview per pull request, and no deployment on push: deploy the stack yourself.
- No upgrade or `PATCH` of a stack: create a new one to change its inputs or its version.
- No production environment: the `site` stage builds the Build's `latest` tag, which a production environment refuses.

## Quotas

Each stack creates one bucket, one distribution, one origin access control and one CloudFront function. An AWS account holds 200 distributions, and 100 origin access controls and 100 functions, by default.

**Storage grows with each release.** The bucket keeps versioning on, and each deployment uploads every file again, so every release adds an old version of each file. This version adds no lifecycle rule to expire them: 2 000 files and 100 releases keep 200 000 object versions, which are billed, and which deleting the stack removes one by one.

## Required AWS IAM permissions

The cluster's credentials must allow the actions below: the [S3](../../s3/default/README.md#required-aws-iam-permissions) and [CloudFront](../../cloudfront/default/README.md#required-aws-iam-permissions) members' own, plus `s3:PutObject` on the `site/` folder for the upload. The bucket deletes are used to empty the bucket on delete (`force_destroy`). The `acm` actions are only used with a custom domain, which this version doesn't set.

The bucket's random suffix doesn't narrow these resources: bucket names are chosen at create, so the actions cover every bucket the credentials can reach. What keeps the upload in its own bucket is the stack: the bucket and region come only from the `storage` stage's outputs, every key is built under `site/`, and each upload checks that the bucket belongs to the cluster's AWS account.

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
        "s3:GetBucketOwnershipControls",
        "s3:ListBucketVersions"
      ],
      "Resource": "arn:aws:s3:::*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "s3:DeleteObject",
        "s3:DeleteObjectVersion"
      ],
      "Resource": "arn:aws:s3:::*/*"
    },
    {
      "Effect": "Allow",
      "Action": "s3:PutObject",
      "Resource": "arn:aws:s3:::*/site/*"
    },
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
