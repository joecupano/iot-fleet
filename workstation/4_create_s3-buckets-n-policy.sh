#!/bin/bash
#
# Step 3.5: S3 bucket
# ART_BUCKET holds component artifacts. It is private (public access blocked),
# encrypted, versioned and HTTPS-only, and denies writes from the device (TES) role.
# Safe to re-run: existing buckets are kept, settings are re-applied, and the
# result is verified. Use --verify to only check the settings.
#
# WORKSTATION
set -euo pipefail
cd "$(dirname "$0")" || exit 1
source lib/common.sh
bootstrap_env
require_vars AWS_REGION ACCOUNT_ID ART_BUCKET TES_ROLE TES_ALIAS

verify() {
  local B=$1 ok=1
  [ "$(aws s3api get-public-access-block --bucket "$B" --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,IgnorePublicAcls,BlockPublicPolicy,RestrictPublicBuckets]' --output text)" = "True	True	True	True" ] \
    && log "$B: public access blocked" || { warn "$B: public access block incomplete"; ok=0; }
  aws s3api get-bucket-encryption --bucket "$B" --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output text | grep -qE 'AES256|aws:kms' \
    && log "$B: default encryption on" || { warn "$B: no default encryption"; ok=0; }
  [ "$(aws s3api get-bucket-versioning --bucket "$B" --query Status --output text)" = Enabled ] \
    && log "$B: versioning enabled" || { warn "$B: versioning not enabled"; ok=0; }
  aws s3api get-bucket-policy --bucket "$B" --query Policy --output text | grep -q DenyInsecureTransport \
    && log "$B: HTTPS-only policy present" || { warn "$B: HTTPS-only policy missing"; ok=0; }
  [ "$ok" = 1 ]
}

if [ "${1:-}" != "--verify" ]; then
  lib/policy.sh render --out build/policies >/dev/null
  for B in "$ART_BUCKET"; do
    if aws s3api head-bucket --bucket "$B" 2>/dev/null; then
      log "$B exists"
    elif [ "$AWS_REGION" = "us-east-1" ]; then
      aws s3api create-bucket --bucket "$B" --region "$AWS_REGION"
    else
      aws s3api create-bucket --bucket "$B" --region "$AWS_REGION" \
        --create-bucket-configuration LocationConstraint="$AWS_REGION"
    fi
    aws s3api put-public-access-block --bucket "$B" \
      --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
    aws s3api put-bucket-encryption --bucket "$B" \
      --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'
    aws s3api put-bucket-versioning --bucket "$B" --versioning-configuration Status=Enabled
  done
  aws s3api put-bucket-policy --bucket "$ART_BUCKET"  --policy file://build/policies/art-bucket.json
fi

verify "$ART_BUCKET" || die "bucket settings incomplete"
