#!/usr/bin/env bash
# Creates the backup bucket and a user that can only write to it.
# Run it once in AWS CloudShell. It prints the access key at the end.
set -euo pipefail

bucket=bru-li-vaultwarden-backup
region=eu-west-1
user=vaultwarden-backup

aws s3api create-bucket --bucket "$bucket" --region "$region" \
  --create-bucket-configuration "LocationConstraint=$region" \
  --object-lock-enabled-for-bucket >/dev/null
aws s3api put-public-access-block --bucket "$bucket" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

# Objects can be written and read. Only the lock files can be deleted, and the
# user has no permission to bypass the retention.
policy="$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:ListBucket", "s3:ListBucketVersions", "s3:GetBucketLocation",
                 "s3:GetBucketVersioning", "s3:GetBucketObjectLockConfiguration"],
      "Resource": "arn:aws:s3:::$bucket"
    },
    {
      "Effect": "Allow",
      "Action": ["s3:GetObject", "s3:PutObject", "s3:GetObjectRetention", "s3:PutObjectRetention"],
      "Resource": "arn:aws:s3:::$bucket/vaultwarden/*"
    },
    {
      "Effect": "Allow",
      "Action": ["s3:DeleteObject", "s3:DeleteObjectVersion"],
      "Resource": "arn:aws:s3:::$bucket/vaultwarden/locks/*"
    }
  ]
}
EOF
)"
aws iam create-user --user-name "$user" >/dev/null
aws iam put-user-policy --user-name "$user" --policy-name backup --policy-document "$policy"

echo "Bucket and user ready. Access key (shown only once):"
aws iam create-access-key --user-name "$user" \
  --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text
