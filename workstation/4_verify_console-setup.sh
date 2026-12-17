#!/bin/bash
#
# Step 4: Check what the AWS account administrator built in the console (read-only)
#
#   workstation/4_verify_console-setup.sh [--station]
#
# Compares the fleet account with the policies this checkout renders
# (workstation/lib/policy.sh, build/policies/). Makes only read calls, so it runs under
# the IoT administrator's permission set, and changes nothing. Reports every difference
# and exits non-zero if any check fails, so the account administrator can fix the
# console and you can re-run it. Checks:
#   - the Token Exchange role: trust policy and IoTFleetTESScoped
#   - the artifact bucket: public access block, encryption, versioning, bucket policy
#   - the access alerts (rules iot-fleet-access-elevated-session and -root) and their
#     topic, in us-east-1 and AWS_REGION
#   - an organization trail that is logging
#   - with --station (after the management station is installed): the station role,
#     its policy and its trust (Roles Anywhere or EC2), and the Roles Anywhere trust
#     anchor and profile
# The Organization-level setup (service control policy, permission sets, the
# management account's trail and alerts) is outside the fleet account; the account
# administrator checks it in the console (docs/FIRST-TIME-SETUP.md, Part 2).
#
# WORKSTATION
set -euo pipefail
cd "$(dirname "$0")" || exit 1
source lib/common.sh
bootstrap_env
require_vars AWS_REGION ACCOUNT_ID ART_BUCKET TES_ROLE DEVICE_POLICY

station=""
while [ $# -gt 0 ]; do
  case "$1" in --station) station=1; shift ;; *) sed -n '3,4s/^# \{0,1\}//p' "$0" >&2; exit 2 ;; esac
done

P="$FLEET_STATE_DIR/build/policies" T="$FLEET_STATE_DIR/build/verify"
mkdir -p "$T"
lib/policy.sh render --out "$P" >/dev/null
bad=0
ok()   { echo "  ok    $*"; }
fail() { echo "  FAIL  $*"; bad=1; }
note() { echo "  --    $*"; }

# same <what> <live json file> <rendered file>
same() {
  if [ -s "$2" ] && fleetpy json-equal "$2" "$3"; then ok "$1"; else fail "$1 differs from ${3#"$FLEET_STATE_DIR"/} (paste that file again)"; fi
}

have="$(aws sts get-caller-identity --query Account --output text)"
[ "$have" = "$ACCOUNT_ID" ] || die "the profile is signed in to $have, not the fleet account $ACCOUNT_ID"
echo "Fleet account $ACCOUNT_ID, region $AWS_REGION"

role_checks() {   # role_checks <role> <inline policy name> <policy file> <trust file...>
  local role="$1" name="$2" pol="$3" f; shift 3
  if ! aws iam get-role --role-name "$role" --query Role.AssumeRolePolicyDocument --output json > "$T/trust.json" 2>/dev/null; then
    fail "role $role does not exist"; return
  fi
  local match=""
  for f in "$@"; do fleetpy json-equal "$T/trust.json" "$f" 2>/dev/null && match="$f"; done
  if [ -n "$match" ]; then ok "$role trust policy (${match##*/})"; else fail "$role trust policy matches none of: $(printf '%s ' "${@##*/}")"; fi
  aws iam get-role-policy --role-name "$role" --policy-name "$name" --query PolicyDocument --output json > "$T/inline.json" 2>/dev/null || : > "$T/inline.json"
  same "$role inline policy $name" "$T/inline.json" "$pol"
  local n; n="$(aws iam list-role-policies --role-name "$role" --query 'length(PolicyNames)' --output text)"
  [ "$n" = 1 ] && ok "$role has only that inline policy" || fail "$role has $n inline policies; it should have only $name"
}

echo "Token Exchange role"
role_checks "$TES_ROLE" IoTFleetTESScoped "$P/tes.json" "$P/tes-trust.json"

echo "Artifact bucket $ART_BUCKET"
if aws s3api head-bucket --bucket "$ART_BUCKET" 2>/dev/null; then
  [ "$(aws s3api get-public-access-block --bucket "$ART_BUCKET" --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,IgnorePublicAcls,BlockPublicPolicy,RestrictPublicBuckets]' --output text 2>/dev/null | tr '\t' ' ')" = "True True True True" ] \
    && ok "public access fully blocked" || fail "public access is not fully blocked"
  [ "$(aws s3api get-bucket-encryption --bucket "$ART_BUCKET" --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output text 2>/dev/null)" = AES256 ] \
    && ok "default encryption AES256" || fail "default encryption is not AES256"
  [ "$(aws s3api get-bucket-versioning --bucket "$ART_BUCKET" --query Status --output text 2>/dev/null)" = Enabled ] \
    && ok "versioning enabled" || fail "versioning is not enabled"
  aws s3api get-bucket-policy --bucket "$ART_BUCKET" --query Policy --output text > "$T/bucket-policy.json" 2>/dev/null || : > "$T/bucket-policy.json"
  same "bucket policy" "$T/bucket-policy.json" "$P/art-bucket.json"
else
  fail "bucket $ART_BUCKET does not exist (or this profile can't see it)"
fi

echo "Access alerts"
for r in $(printf '%s\n' us-east-1 "$AWS_REGION" | sort -u); do
  for k in elevated-session root; do
    if aws --region "$r" events describe-rule --name "iot-fleet-access-$k" --query EventPattern --output text > "$T/rule.json" 2>/dev/null; then
      same "$r: rule iot-fleet-access-$k pattern" "$T/rule.json" "$P/alerts/fleet/$k.json"
      [ "$(aws --region "$r" events describe-rule --name "iot-fleet-access-$k" --query State --output text)" = ENABLED ] \
        && ok "$r: rule iot-fleet-access-$k is enabled" || fail "$r: rule iot-fleet-access-$k is disabled"
    else
      fail "$r: rule iot-fleet-access-$k does not exist"
    fi
  done
  if aws --region "$r" sns get-topic-attributes --topic-arn "arn:aws:sns:$r:$ACCOUNT_ID:iot-fleet-access-alerts" --query Attributes.Policy --output text > "$T/topic.json" 2>/dev/null; then
    same "$r: topic policy" "$T/topic.json" "$P/alert-topic-fleet-$r.json"
    [ -n "$(aws --region "$r" sns list-subscriptions-by-topic --topic-arn "arn:aws:sns:$r:$ACCOUNT_ID:iot-fleet-access-alerts" --query "Subscriptions[?SubscriptionArn!='PendingConfirmation'].Endpoint" --output text | grep -v '^None$')" ] \
      && ok "$r: an email subscription is confirmed" || fail "$r: no confirmed subscription on the topic"
  else
    fail "$r: topic iot-fleet-access-alerts does not exist"
  fi
done

echo "Audit trail"
trail=""
while read -r name isorg; do
  [ "$isorg" = True ] || continue
  [ "$(aws cloudtrail get-trail-status --name "$name" --query IsLogging --output text 2>/dev/null)" = True ] && trail="$name"
done < <(aws cloudtrail describe-trails --query 'trailList[?IsMultiRegionTrail==`true`].[TrailARN,IsOrganizationTrail]' --output text)
[ -n "$trail" ] && ok "organization trail ${trail##*/} is logging" || fail "no organization trail is logging for this account"

echo "Management-station role"
if [ -n "$station" ]; then
  role_checks IoTFleetStationRole IoTFleetStation "$P/station.json" "$P/station-trust-ec2.json" "$P/station-trust-rolesanywhere.json"
  anchor="$(aws rolesanywhere list-trust-anchors --query "trustAnchors[?name=='iot-fleet-station'].trustAnchorArn | [0]" --output text 2>/dev/null || true)"
  if [ -n "$anchor" ] && [ "$anchor" != None ]; then
    [ "$(aws rolesanywhere get-trust-anchor --trust-anchor-id "${anchor##*/}" --query trustAnchor.enabled --output text)" = True ] \
      && ok "Roles Anywhere trust anchor $anchor is enabled" || fail "trust anchor $anchor is disabled"
    prof="$(aws rolesanywhere list-profiles --query "profiles[?name=='iot-fleet-station'].profileArn | [0]" --output text)"
    [ -n "$prof" ] && [ "$prof" != None ] && ok "Roles Anywhere profile $prof" || fail "no Roles Anywhere profile iot-fleet-station"
  else
    note "no Roles Anywhere trust anchor (fine if the station runs on EC2 with IoTFleetStationRole)"
  fi
else
  note "not checked yet: needs the management station (re-run with --station after Part 4)"
fi

if [ "$bad" = 0 ]; then log "the console setup matches this checkout"; else die "the console setup differs from this checkout: the account administrator fixes the items marked FAIL"; fi
