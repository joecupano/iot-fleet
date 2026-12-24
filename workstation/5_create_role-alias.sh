#!/bin/bash
#
# Step 2.6: Role alias for the device token exchange role
# Devices never hold AWS keys: each presents its certificate to the IoT credentials
# provider and receives temporary credentials for the Token Exchange role.
# workstation/4_create_aws-resources.sh created that role (GreengrassV2TokenExchangeRole,
# with its scoped inline policy IoTFleetTESScoped); this creates the role alias devices
# use to ask for it.
#
# Safe to re-run.
#
# WORKSTATION
set -euo pipefail
cd "$(dirname "$0")" || exit 1
source lib/common.sh
bootstrap_env
require_vars AWS_REGION ACCOUNT_ID TES_ROLE TES_ALIAS

if aws iot describe-role-alias --role-alias "$TES_ALIAS" >/dev/null 2>&1; then
  log "$TES_ALIAS exists"
else
  aws iot create-role-alias --role-alias "$TES_ALIAS" \
    --role-arn "arn:aws:iam::${ACCOUNT_ID}:role/${TES_ROLE}" --credential-duration-seconds 3600 >/dev/null
  log "created $TES_ALIAS"
fi
