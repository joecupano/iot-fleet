#!/bin/bash
#
# Step 2.4: Sign the workstation in to the lab's AWS account with `aws login`.
#
#   workstation/3_configure_credentials.sh [--remote]
#
# Run on the administrator's workstation, never on the management station.
#
# The simple lab is one standalone AWS account and one person. You sign in with your
# console credentials, an IAM user with MFA (docs/FIRST-TIME-SETUP.md, Step 2.1), and
# the AWS CLI receives short-lived credentials that it refreshes for up to 12 hours.
# No access keys are created or stored. Needs AWS CLI 2.32.0 or later (Step 2.2).
#
# A browser opens: sign in as your IAM user (not the root user) and approve.
#   --remote   no browser on this machine (VM, VDI, SSH): the CLI prints a URL; open it
#              in any browser, sign in, and paste the authorization code back here.
#
# The profile name is fixed to "fleet", which the later scripts expect. When commands
# fail with an expired session, run this script again (or: aws login --profile fleet).
#
# WORKSTATION
set -euo pipefail

PROFILE=fleet
REMOTE=()
REGION="${AWS_REGION:-us-east-1}"

for arg in "$@"; do
  case "$arg" in
    --remote|--use-device-code) REMOTE=(--remote) ;;
    *) echo "Unknown argument: $arg (usage: $0 [--remote])" >&2; exit 1 ;;
  esac
done

[ ! -e /etc/iot-fleet/station.env ] || { echo "ERROR: run this on the administrator workstation, not on the management station" >&2; exit 1; }
command -v aws >/dev/null || { echo "ERROR: aws not found; run workstation/1_install_aws-cli.sh first" >&2; exit 1; }

# aws login arrived in AWS CLI 2.32.0.
ver="$(aws --version 2>&1 | sed -n 's|^aws-cli/\([0-9][0-9.]*\).*|\1|p')"
if [ -z "$ver" ] || [ "$(printf '%s\n2.32.0\n' "$ver" | sort -V | head -1)" != 2.32.0 ]; then
  echo "ERROR: AWS CLI ${ver:-of unknown version} is too old for 'aws login' (needs 2.32.0 or later); run workstation/1_install_aws-cli.sh" >&2
  exit 1
fi

# The region must be set before aws login, or it prompts for one; the scripts use AWS_REGION.
if [ -z "$(aws configure get region --profile "$PROFILE" 2>/dev/null || true)" ]; then
  aws configure set region "$REGION" --profile "$PROFILE"
fi
# No pager: commands typed by hand would otherwise stop at a ":" prompt until you press q.
aws configure set cli_pager "" --profile "$PROFILE"

aws login --profile "$PROFILE" "${REMOTE[@]}"

# Refuse a root sign-in: use the IAM user from Step 2.1.
arn="$(AWS_PROFILE=$PROFILE aws sts get-caller-identity --query Arn --output text)"
case "$arn" in
  *:root) echo "ERROR: signed in as the root user. Sign in as your IAM user instead (Step 2.1): aws logout --profile $PROFILE, then re-run" >&2; exit 1 ;;
esac
echo "Signed in as $arn"
echo
echo "In each new shell before the next scripts: export AWS_PROFILE=$PROFILE"
echo "(workstation/env.sh already defaults to it.)"
