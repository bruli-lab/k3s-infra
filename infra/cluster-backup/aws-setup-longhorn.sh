#!/usr/bin/env bash
# Creates the bucket of the Longhorn backups, its user and a spending alert.
# Run it once in AWS CloudShell. It prints the access key at the end.
set -euo pipefail

bucket=bru-li-longhorn-backup
region=eu-west-1
user=longhorn-backup
limit=5 # USD a month, for the whole AWS account

read -rp "Email for the spending alert: " email
[[ "$email" == *@* ]] || { echo "An email is needed" >&2; exit 1; }

# Without versions: what Longhorn deletes stops costing money
aws s3api create-bucket --bucket "$bucket" --region "$region" \
  --create-bucket-configuration "LocationConstraint=$region" >/dev/null
aws s3api put-public-access-block --bucket "$bucket" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-lifecycle-configuration --bucket "$bucket" --lifecycle-configuration \
  '{"Rules":[{"ID":"unfinished-uploads","Status":"Enabled","Filter":{},"AbortIncompleteMultipartUpload":{"DaysAfterInitiation":7}}]}' >/dev/null

# Longhorn needs to delete to apply its retention
aws iam create-user --user-name "$user" >/dev/null
aws iam put-user-policy --user-name "$user" --policy-name backup --policy-document "$(cat <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": "s3:ListBucket", "Resource": "arn:aws:s3:::$bucket" },
    { "Effect": "Allow", "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
      "Resource": "arn:aws:s3:::$bucket/*" }
  ]
}
JSON
)"

# An email at 80 % of the limit, and another if the month is going to exceed it
subscriber="[{\"SubscriptionType\":\"EMAIL\",\"Address\":\"$email\"}]"
aws budgets create-budget --account-id "$(aws sts get-caller-identity --query Account --output text)" \
  --budget "{\"BudgetName\":\"monthly-limit\",\"BudgetLimit\":{\"Amount\":\"$limit\",\"Unit\":\"USD\"},\"TimeUnit\":\"MONTHLY\",\"BudgetType\":\"COST\"}" \
  --notifications-with-subscribers "[
    {\"Notification\":{\"NotificationType\":\"ACTUAL\",\"ComparisonOperator\":\"GREATER_THAN\",\"Threshold\":80,\"ThresholdType\":\"PERCENTAGE\"},\"Subscribers\":$subscriber},
    {\"Notification\":{\"NotificationType\":\"FORECASTED\",\"ComparisonOperator\":\"GREATER_THAN\",\"Threshold\":100,\"ThresholdType\":\"PERCENTAGE\"},\"Subscribers\":$subscriber}]"

echo "Bucket, user and alert ready. Access key (shown only once):"
aws iam create-access-key --user-name "$user" \
  --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text
