#!/bin/bash
#
# Step 2.5: Create the fleet's AWS resources in the lab account (and, later, the station's).
#
#   workstation/4_create_aws-resources.sh
#   workstation/4_create_aws-resources.sh --station rolesanywhere --ca <rolesanywhere-ca.pem>
#   workstation/4_create_aws-resources.sh --station ec2
#
# Simple lab: one AWS account, one person, signed in with `aws login` as an IAM user that
# holds AdministratorAccess (Step 2.4). This replaces the console work of the multi-account
# design. Every policy comes from workstation/lib/policy.sh, so what is applied is what
# the tests check.
#
# Without options (Step 2.5):
#   - GreengrassV2TokenExchangeRole (the devices' role), trust tes-trust.json, inline
#     policy IoTFleetTESScoped (tes.json)
#   - the artifact bucket: public access blocked, SSE-S3, versioning, art-bucket.json
# With --station (Step 3.5, after the management station is installed):
#   rolesanywhere  the trust anchor iot-fleet-station from the station's Roles Anywhere CA,
#                  IoTFleetStationRole (trust bound to that anchor, inline IoTFleetStation),
#                  the profile iot-fleet-station; prints the RA_* lines for station.env
#   ec2            IoTFleetStationRole trusted by EC2, and its instance profile, to attach
#                  to the station's instance
#
# Safe to re-run: existing resources are brought back in line with the rendered policies.
# A changed CA (a new management station) replaces the trust anchor's certificate.
#
# WORKSTATION
set -euo pipefail
cd "$(dirname "$0")" || exit 1
source lib/common.sh
bootstrap_env
require_vars AWS_REGION ACCOUNT_ID ART_BUCKET TES_ROLE

station="" ca=""
while [ $# -gt 0 ]; do
  case "$1" in
    --station) station="${2:-}"; shift 2 ;;
    --ca) ca="${2:-}"; shift 2 ;;
    *) sed -n '3,7s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
  esac
done
case "$station" in
  ""|ec2) [ -z "$ca" ] || die "--ca goes with --station rolesanywhere" ;;
  rolesanywhere)
    [ -n "$ca" ] && [ -s "$ca" ] || die "--station rolesanywhere needs --ca <file>: the station's /etc/iot-fleet/rolesanywhere-ca.pem (Step 3.5)"
    openssl x509 -in "$ca" -noout -text 2>/dev/null | grep -q 'CA:TRUE' || die "$ca is not a CA certificate" ;;
  *) die "--station is rolesanywhere or ec2" ;;
esac

have="$(aws sts get-caller-identity --query Account --output text)"
[ "$have" = "$ACCOUNT_ID" ] || die "the profile is signed in to account $have, not the lab account $ACCOUNT_ID in env.sh"

P="$FLEET_STATE_DIR/build/policies"
lib/policy.sh render --out "$P" >/dev/null

# ensure_role <role> <trust file> <inline policy name> <policy file>
ensure_role() {
  local role="$1" trust="$2" name="$3" pol="$4" p
  if aws iam get-role --role-name "$role" >/dev/null 2>&1; then
    aws iam update-assume-role-policy --role-name "$role" --policy-document "file://$trust"
    log "$role exists; trust policy applied"
  else
    aws iam create-role --role-name "$role" --assume-role-policy-document "file://$trust" \
      --tags Key=fleet,Value=iot-fleet >/dev/null
    log "created $role"
  fi
  aws iam put-role-policy --role-name "$role" --policy-name "$name" --policy-document "file://$pol"
  # The rendered policy is the role's only permission: drop anything else.
  for p in $(aws iam list-role-policies --role-name "$role" --query PolicyNames --output text); do
    [ "$p" = "$name" ] || { aws iam delete-role-policy --role-name "$role" --policy-name "$p"; warn "removed extra inline policy $p from $role"; }
  done
  for p in $(aws iam list-attached-role-policies --role-name "$role" --query 'AttachedPolicies[].PolicyArn' --output text); do
    [ "$p" = None ] || { aws iam detach-role-policy --role-name "$role" --policy-arn "$p"; warn "detached $p from $role"; }
  done
  log "$role inline policy $name applied"
}

if [ -z "$station" ]; then
  echo "Device role"
  ensure_role "$TES_ROLE" "$P/tes-trust.json" IoTFleetTESScoped "$P/tes.json"

  echo "Artifact bucket $ART_BUCKET"
  if aws s3api head-bucket --bucket "$ART_BUCKET" 2>/dev/null; then
    log "$ART_BUCKET exists"
  elif [ "$AWS_REGION" = us-east-1 ]; then
    aws s3api create-bucket --bucket "$ART_BUCKET" >/dev/null; log "created $ART_BUCKET"
  else
    aws s3api create-bucket --bucket "$ART_BUCKET" --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
    log "created $ART_BUCKET"
  fi
  aws s3api put-public-access-block --bucket "$ART_BUCKET" \
    --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  aws s3api put-bucket-encryption --bucket "$ART_BUCKET" \
    --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'
  aws s3api put-bucket-versioning --bucket "$ART_BUCKET" --versioning-configuration Status=Enabled
  aws s3api put-bucket-policy --bucket "$ART_BUCKET" --policy "file://$P/art-bucket.json"
  log "$ART_BUCKET: public access blocked, SSE-S3, versioning on, bucket policy applied"
  log "next: workstation/5_create_role-alias.sh (Step 2.6)"
  exit 0
fi

if [ "$station" = ec2 ]; then
  echo "Management station role (EC2)"
  ensure_role IoTFleetStationRole "$P/station-trust-ec2.json" IoTFleetStation "$P/station.json"
  if aws iam get-instance-profile --instance-profile-name IoTFleetStationRole >/dev/null 2>&1; then
    log "instance profile IoTFleetStationRole exists"
  else
    aws iam create-instance-profile --instance-profile-name IoTFleetStationRole >/dev/null
    log "created instance profile IoTFleetStationRole"
  fi
  if [ -z "$(aws iam get-instance-profile --instance-profile-name IoTFleetStationRole --query "InstanceProfile.Roles[?RoleName=='IoTFleetStationRole'].RoleName" --output text)" ]; then
    aws iam add-role-to-instance-profile --instance-profile-name IoTFleetStationRole --role-name IoTFleetStationRole
  fi
  log "attach the instance profile IoTFleetStationRole to the station's instance (IMDSv2 required):"
  echo "  aws ec2 associate-iam-instance-profile --instance-id <station instance id> --iam-instance-profile Name=IoTFleetStationRole"
  exit 0
fi

echo "Management station role (IAM Roles Anywhere)"
fp="$(openssl x509 -in "$ca" -noout -fingerprint -sha256 | sed 's/.*=//')"
log "station Roles Anywhere CA fingerprint: $fp (install.sh printed the one to expect)"
want="$(openssl x509 -in "$ca")"
anchor="$(aws rolesanywhere list-trust-anchors --query "trustAnchors[?name=='iot-fleet-station'].trustAnchorArn | [0]" --output text)"
src_json() {   # the trust anchor source, as JSON, from the CA file
  python3 -I -c 'import json, sys; print(json.dumps({"sourceType": "CERTIFICATE_BUNDLE", "sourceData": {"x509CertificateData": open(sys.argv[1]).read()}}))' "$ca"
}
if [ -n "$anchor" ] && [ "$anchor" != None ]; then
  have_ca="$(aws rolesanywhere get-trust-anchor --trust-anchor-id "${anchor##*/}" --query trustAnchor.source.sourceData.x509CertificateData --output text)"
  if [ "$(printf '%s\n' "$have_ca" | openssl x509 2>/dev/null)" = "$want" ]; then
    log "trust anchor iot-fleet-station holds this CA"
  else
    aws rolesanywhere update-trust-anchor --trust-anchor-id "${anchor##*/}" --source "$(src_json)" >/dev/null
    warn "trust anchor iot-fleet-station held a different CA (an older station?); replaced it with this one"
  fi
  aws rolesanywhere enable-trust-anchor --trust-anchor-id "${anchor##*/}" >/dev/null
else
  anchor="$(aws rolesanywhere create-trust-anchor --name iot-fleet-station --source "$(src_json)" --enabled \
    --tags key=fleet,value=iot-fleet --query trustAnchor.trustAnchorArn --output text)"
  log "created trust anchor $anchor"
fi

lib/policy.sh render --out "$P" --trust-anchor-arn "$anchor" >/dev/null
ensure_role IoTFleetStationRole "$P/station-trust-rolesanywhere.json" IoTFleetStation "$P/station.json"
role_arn="arn:aws:iam::$ACCOUNT_ID:role/IoTFleetStationRole"

profile="$(aws rolesanywhere list-profiles --query "profiles[?name=='iot-fleet-station'].profileArn | [0]" --output text)"
if [ -n "$profile" ] && [ "$profile" != None ]; then
  aws rolesanywhere update-profile --profile-id "${profile##*/}" --role-arns "$role_arn" --duration-seconds 3600 >/dev/null
  aws rolesanywhere enable-profile --profile-id "${profile##*/}" >/dev/null
  log "profile iot-fleet-station exists; role and session length applied"
else
  profile="$(aws rolesanywhere create-profile --name iot-fleet-station --role-arns "$role_arn" --duration-seconds 3600 \
    --enabled --tags key=fleet,value=iot-fleet --query profile.profileArn --output text)"
  log "created profile $profile"
fi

echo
echo "Add these lines to station.env on the management station, then run install.sh again (Step 3.5):"
echo "RA_TRUST_ANCHOR_ARN=$anchor"
echo "RA_PROFILE_ARN=$profile"
echo "RA_ROLE_ARN=$role_arn"
