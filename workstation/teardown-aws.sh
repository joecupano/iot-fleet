#!/bin/bash
#
# Lab reset: remove the fleet's AWS resources from the lab account.
#
#   workstation/teardown-aws.sh [--devices-only]                          inventory (read-only)
#   workstation/teardown-aws.sh [--devices-only] --apply --confirm <account id>   delete
#
# Without --apply nothing is changed: every deletion is printed as "would: aws ...".
# --confirm must repeat the lab account id from env.sh, and the profile must be signed
# in to that account.
#
# Everything (a full rebuild, docs/LAB-SETUP.md), in this order:
#   1. Greengrass: deployments to the rings (active ones cancelled first), edge-* core
#      devices, every version of the fleet's com.ne2z.* components
#   2. tunnels to edge-* things; iotfleet-* jobs and the rings' Greengrass deployment jobs
#   3. edge-* things (principals detached) and fleet certificates: those attached to an
#      edge-* thing or carrying the device policy, and detached REVOKED ones (what
#      iotctl retire leaves behind)
#   4. the device IoT policy, the role alias, the rings (<Service>-Canary, <Service>-Prod)
#   5. Roles Anywhere: profile and trust anchor iot-fleet-station
#   6. IAM: IoTFleetStationRole (and its instance profile), the device role
#   7. the artifact bucket, every object version included
#   8. the /aws/greengrass/* log groups
# --devices-only: a new test run on the same setup (docs/LAB-SETUP.md, "Reset between
#   test runs"). Parts 2, 3 and 8 and the core devices only; keeps the releases,
#   components, rings, policies, roles, bucket and the station's access.
#
# Power off the devices and the management station first, so nothing re-creates what
# this deletes. Use a dedicated lab account: anything else in it named like the fleet's
# resources (edge-*, com.ne2z.*, *-Canary/*-Prod, /aws/greengrass/*) is removed too.
#
# WORKSTATION
set -euo pipefail
cd "$(dirname "$0")" || exit 1
source lib/common.sh
bootstrap_env
require_vars AWS_REGION ACCOUNT_ID ART_BUCKET TES_ROLE TES_ALIAS DEVICE_POLICY

apply="" confirm="" devices_only=""
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) apply=1; shift ;;
    --confirm) confirm="${2:-}"; shift 2 ;;
    --devices-only) devices_only=1; shift ;;
    *) sed -n '3,6s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
  esac
done
if [ -n "$apply" ]; then
  [ "$confirm" = "$ACCOUNT_ID" ] || die "--apply needs --confirm $ACCOUNT_ID (the lab account in env.sh)"
fi
have="$(aws sts get-caller-identity --query Account --output text)"
[ "$have" = "$ACCOUNT_ID" ] || die "the profile is signed in to account $have, not the lab account $ACCOUNT_ID in env.sh"

n=0
act() {   # act <aws args...>: run it with --apply, otherwise show it
  n=$((n+1))
  if [ -n "$apply" ]; then echo "  aws $*"; aws "$@" >/dev/null || warn "failed: aws $*"
  else echo "  would: aws $*"; fi
}
q() { aws "$@" --output text 2>/dev/null | tr '\t' '\n' | grep -v '^None$' | grep -v '^$' || true; }
ring() { case "$1" in *-Canary|*-Prod) return 0 ;; *) return 1 ;; esac; }
iot="arn:aws:iot:$AWS_REGION:$ACCOUNT_ID"
rings="$(q iot list-thing-groups --query 'thingGroups[].groupName' | while read -r g; do ring "$g" && echo "$g"; done || true)"
echo "Lab account $ACCOUNT_ID, region $AWS_REGION$([ -n "$devices_only" ] && echo ', devices only')$([ -z "$apply" ] && echo ' (inventory: nothing is changed)')"

echo "1. Greengrass"
if [ -z "$devices_only" ]; then
  while read -r id status target; do
    [ -n "$id" ] || continue
    ring "${target##*/}" || continue
    [ "$status" != ACTIVE ] || act greengrassv2 cancel-deployment --deployment-id "$id"
    act greengrassv2 delete-deployment --deployment-id "$id"
  done < <(aws greengrassv2 list-deployments --history-filter ALL --query 'deployments[].[deploymentId,deploymentStatus,targetArn]' --output text 2>/dev/null | grep -v '^None$' || true)
fi
for t in $(q greengrassv2 list-core-devices --query 'coreDevices[].coreDeviceThingName'); do
  case "$t" in edge-*) act greengrassv2 delete-core-device --core-device-thing-name "$t" ;; esac
done
if [ -z "$devices_only" ]; then
  for c in $(q greengrassv2 list-components --scope PRIVATE --query "components[?starts_with(componentName,'com.ne2z.')].arn"); do
    for v in $(q greengrassv2 list-component-versions --arn "$c" --query 'componentVersions[].arn'); do
      act greengrassv2 delete-component --arn "$v"
    done
  done
fi

echo "2. Tunnels and jobs"
for t in $(q iotsecuretunneling list-tunnels --query "tunnelSummaries[?status=='OPEN'].tunnelId"); do
  case "$(q iotsecuretunneling describe-tunnel --tunnel-id "$t" --query tunnel.destinationConfig.thingName)" in
    edge-*) act iotsecuretunneling close-tunnel --tunnel-id "$t" --delete ;;
  esac
done
for j in $(q iot list-jobs --query "jobs[?starts_with(jobId,'iotfleet-')].jobId"); do
  act iot delete-job --job-id "$j" --force
done
if [ -z "$devices_only" ]; then
  for g in $rings; do
    for j in $(q iot list-jobs --namespace-id aws-gg-deployment --thing-group-name "$g" --query 'jobs[].jobId'); do
      act iot delete-job --job-id "$j" --namespace-id aws-gg-deployment --force
    done
  done
fi

echo "3. Things and certificates"
certs=""
for t in $(q iot list-things --query "things[?starts_with(thingName,'edge-')].thingName"); do
  for p in $(q iot list-thing-principals --thing-name "$t" --query principals); do
    act iot detach-thing-principal --thing-name "$t" --principal "$p"
    certs+="$p"$'\n'
  done
  act iot delete-thing --thing-name "$t"
done
for p in $(q iot list-targets-for-policy --policy-name "$DEVICE_POLICY" --query targets); do certs+="$p"$'\n'; done
while read -r arn status; do
  [ "$status" = REVOKED ] || continue
  [ -z "$(q iot list-principal-things --principal "$arn" --query things)" ] && certs+="$arn"$'\n'
done < <(aws iot list-certificates --query 'certificates[].[certificateArn,status]' --output text 2>/dev/null | grep -v '^None$' || true)
for c in $(printf '%s' "$certs" | grep "^$iot:cert/" | sort -u); do
  for pol in $(q iot list-attached-policies --target "$c" --query 'policies[].policyName'); do
    act iot detach-policy --policy-name "$pol" --target "$c"
  done
  [ "$(q iot describe-certificate --certificate-id "${c##*/}" --query certificateDescription.status)" = REVOKED ] \
    || act iot update-certificate --certificate-id "${c##*/}" --new-status INACTIVE
  act iot delete-certificate --certificate-id "${c##*/}"
done

if [ -z "$devices_only" ]; then
  echo "4. Device policy, role alias, rings"
  if aws iot get-policy --policy-name "$DEVICE_POLICY" >/dev/null 2>&1; then
    for v in $(q iot list-policy-versions --policy-name "$DEVICE_POLICY" --query 'policyVersions[?!isDefaultVersion].versionId'); do
      act iot delete-policy-version --policy-name "$DEVICE_POLICY" --policy-version-id "$v"
    done
    act iot delete-policy --policy-name "$DEVICE_POLICY"
  fi
  ! aws iot describe-role-alias --role-alias "$TES_ALIAS" >/dev/null 2>&1 || act iot delete-role-alias --role-alias "$TES_ALIAS"
  for g in $rings; do act iot delete-thing-group --thing-group-name "$g"; done

  echo "5. Roles Anywhere"
  for p in $(q rolesanywhere list-profiles --query "profiles[?name=='iot-fleet-station'].profileId"); do
    act rolesanywhere delete-profile --profile-id "$p"
  done
  for a in $(q rolesanywhere list-trust-anchors --query "trustAnchors[?name=='iot-fleet-station'].trustAnchorId"); do
    act rolesanywhere delete-trust-anchor --trust-anchor-id "$a"
  done

  echo "6. IAM roles"
  for r in IoTFleetStationRole "$TES_ROLE"; do
    aws iam get-role --role-name "$r" >/dev/null 2>&1 || continue
    for p in $(q iam list-role-policies --role-name "$r" --query PolicyNames); do
      act iam delete-role-policy --role-name "$r" --policy-name "$p"
    done
    for a in $(q iam list-attached-role-policies --role-name "$r" --query 'AttachedPolicies[].PolicyArn'); do
      act iam detach-role-policy --role-name "$r" --policy-arn "$a"
    done
    for ip in $(q iam list-instance-profiles-for-role --role-name "$r" --query 'InstanceProfiles[].InstanceProfileName'); do
      act iam remove-role-from-instance-profile --instance-profile-name "$ip" --role-name "$r"
    done
    act iam delete-role --role-name "$r"
  done
  ! aws iam get-instance-profile --instance-profile-name IoTFleetStationRole >/dev/null 2>&1 \
    || act iam delete-instance-profile --instance-profile-name IoTFleetStationRole

  echo "7. Artifact bucket $ART_BUCKET"
  if aws s3api head-bucket --bucket "$ART_BUCKET" 2>/dev/null; then
    # Versioned: every object version and delete marker goes, 1,000 at a time.
    if [ -n "$apply" ]; then
      while batch="$(aws s3api list-object-versions --bucket "$ART_BUCKET" --no-paginate --max-keys 1000 --output json | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
objs = [{"Key": o["Key"], "VersionId": o["VersionId"]} for o in (d.get("Versions") or []) + (d.get("DeleteMarkers") or [])][:1000]
print(json.dumps({"Objects": objs, "Quiet": True}) if objs else "")')" && [ -n "$batch" ]; do
        aws s3api delete-objects --bucket "$ART_BUCKET" --delete "$batch" >/dev/null
      done
    fi
    n=$((n+1)); echo "  $([ -n "$apply" ] && echo emptied || echo 'would: empty (every object version)') $ART_BUCKET"
    act s3api delete-bucket --bucket "$ART_BUCKET"
  fi
fi

echo "8. Log groups"
for g in $(q logs describe-log-groups --log-group-name-prefix /aws/greengrass --query 'logGroups[].logGroupName'); do
  act logs delete-log-group --log-group-name "$g"
done

echo
if [ -z "$apply" ]; then
  log "$n change(s) would be made. To make them: $0 $([ -n "$devices_only" ] && echo '--devices-only ')--apply --confirm $ACCOUNT_ID"
else
  log "$n change(s) made. Run $0 again: it should list nothing. Detaching is asynchronous, so a thing or certificate that refused to go usually goes on a second run."
fi
