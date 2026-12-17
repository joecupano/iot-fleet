#!/bin/bash
#
# 3. Configure short-lived IoT administrator credentials (IAM Identity Center / SSO).
#
# Run on the administrator's workstation, never on the management station.
#
# PREREQUISITE, done by hand in the AWS console before this script: IAM Identity Center
# must already be set up. This script only signs in to it; it creates nothing. The browser
# page asks you to sign in as an Identity Center USER (not an IAM user, not the root user),
# so these must exist first:
#   - the AWS Organization with the fleet member account
#   - IAM Identity Center enabled as an organization instance
#   - the group IoTFleetIoTAdmins with your user in it (accept the invitation email, set a
#     password, register MFA)
#   - the permission set IoTFleetIoTAdministrator, assigned to that group on the fleet account
# The AWS account administrator does all of that in the console (docs/FIRST-TIME-SETUP.md,
# Part 2). You never hold AdministratorAccess or any Organization-level access.
#
# You need your AWS access portal URL before you start. Find it in the AWS console:
#   IAM Identity Center > Dashboard > "AWS access portal URL"
#   (it looks like https://d-xxxxxxxxxx.awsapps.com/start or https://<alias>.awsapps.com/start)
# The wizard cannot continue without it.
#
# Answers to the wizard's questions:
#   SSO session name:         fleet                 (any name; reused by `aws sso login`)
#   SSO start URL:            <the access portal URL above>
#   SSO region:               the region IAM Identity Center is enabled in (for example us-east-1)
#   SSO registration scopes:  (press Enter)
# A browser opens: approve the request. Then choose the FLEET member account (for example
# iot-fleet) and the IoTFleetIoTAdministrator role.
#   CLI default region:       us-east-1
#   CLI default output:       json
# The profile name is fixed to "fleet", which the later scripts expect.
#
# Running on a VM, VDI, or over SSH (no local browser)?
#   The normal flow opens a browser and waits for a localhost callback that never arrives.
#   Pass --use-device-code to use the RFC 8628 device authorization flow instead: the script
#   prints a URL and a short code; open the URL in any browser on any machine, enter the
#   code, approve, and the CLI completes — no localhost callback needed.
#
# The session lasts several hours. When commands fail with "Token has expired", run:
#   aws sso login --profile fleet
#   (add --use-device-code if you are on a VM/VDI/SSH session)
#
set -euo pipefail

PROFILE=fleet
DEVICE_CODE=false

for arg in "$@"; do
  case "$arg" in
    --use-device-code) DEVICE_CODE=true ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

sso_login() {
  if $DEVICE_CODE; then
    aws sso login --profile "$PROFILE" --use-device-code
  else
    aws sso login --profile "$PROFILE"
  fi
}

command -v aws >/dev/null || { echo "ERROR: aws not found; run workstation/1_install_aws-cli.sh first" >&2; exit 1; }

if aws configure list-profiles | grep -qx "$PROFILE"; then
  echo "Profile '$PROFILE' already exists; logging in again."
  sso_login
else
  if $DEVICE_CODE; then
    aws configure sso --profile "$PROFILE" --use-device-code
  else
    aws configure sso --profile "$PROFILE"
  fi
fi

aws configure list-profiles | grep -qx "$PROFILE" \
  || { echo "ERROR: profile '$PROFILE' was not created (was the SSO start URL left blank?). Re-run." >&2; exit 1; }

# The CLI default region must not be empty: commands typed by hand would fail with
# "Invalid endpoint: https://iot..amazonaws.com". The scripts use AWS_REGION from env.sh.
if [ -z "$(aws configure get region --profile "$PROFILE" 2>/dev/null || true)" ]; then
  aws configure set region "${AWS_REGION:-us-east-1}" --profile "$PROFILE"
  echo "No default region was set for '$PROFILE'; set it to ${AWS_REGION:-us-east-1}."
fi

# No pager: commands typed by hand would otherwise stop at a ":" prompt until you press q.
aws configure set cli_pager "" --profile "$PROFILE"

# Check it worked
AWS_PROFILE=$PROFILE aws sts get-caller-identity

echo
echo "In each new shell before the next scripts: export AWS_PROFILE=$PROFILE"
echo "(workstation/2_create_folder-n-environment.sh already defaults to it.)"
