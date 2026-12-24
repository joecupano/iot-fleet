#!/bin/bash
#
# Step 2.3: working folders, env.sh (resource names) and the rendered policies.
#
#   workstation/2_create_folder-n-environment.sh --account <12-digit fleet account id> [--region us-east-1] [--force]
#
# Needs no AWS credentials and makes no AWS calls. The policies it renders
# (build/policies/) are what workstation/4_create_aws-resources.sh applies
# (docs/FIRST-TIME-SETUP.md, Part 2). An existing env.sh is preserved; pass
# --force to regenerate it.
#
# WORKSTATION
set -euo pipefail
cd "$(dirname "$0")" || exit 1
[ ! -e /etc/iot-fleet/station.env ] || { echo "ERROR: this is an AWS bootstrap step: run it on the administrator workstation, not on the management station (docs/FIRST-TIME-SETUP.md)" >&2; exit 1; }
mkdir -p ./{iam,iot,releases,build}
install -d -m 0700 ./ssh

account="" region=us-east-1 force=""
while [ $# -gt 0 ]; do
  case "$1" in
    --account) account="${2:-}"; shift 2 ;;
    --region) region="${2:-}"; shift 2 ;;
    --force) force=1; shift ;;
    *) sed -n '3,6s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
  esac
done

if [ -f env.sh ] && [ -z "$force" ]; then
  echo "env.sh already exists; leaving it unchanged (use --force to regenerate)."
else
  [[ "$account" =~ ^[0-9]{12}$ ]] || { echo "ERROR: --account <12-digit lab account id> is required (shown at the top right of the AWS console)" >&2; exit 2; }
  [[ "$region" =~ ^[a-z]{2}(-gov)?-[a-z]+-[0-9]$ ]] || { echo "ERROR: --region is not a region name: $region" >&2; exit 2; }
  cat > env.sh <<ENV
# Lab account resource names, read by every workstation/ script (not committed).
export AWS_PROFILE=\${AWS_PROFILE:-fleet}
export AWS_REGION=\${AWS_REGION:-$region}
export ACCOUNT_ID=\${ACCOUNT_ID:-$account}
export ART_BUCKET=iot-fleet-artifacts-\${ACCOUNT_ID}
export TES_ROLE=GreengrassV2TokenExchangeRole
export TES_ALIAS=GreengrassV2TokenExchangeRoleAlias
export DEVICE_POLICY=IoTFleetCoreDevicePolicy         # scoped per-device IoT policy (Step 2.7)
ENV
fi

source ./env.sh
echo "Account: $ACCOUNT_ID  Region: $AWS_REGION  Artifact bucket: $ART_BUCKET"
lib/policy.sh render
