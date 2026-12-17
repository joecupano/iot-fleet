#!/usr/bin/env bash
# Render and lint every fleet AWS policy and alert pattern: the ones the AWS account
# administrator pastes into the console and the ones the IoT administrator's scripts
# apply. No AWS calls and no credentials.
#
#   workstation/lib/policy.sh render [--out DIR] [--trust-anchor-arn ARN]
#                                    [--org-id ID --management-account ID] [--idc-region R]
#
# DIR defaults to build/policies. Always rendered: thing, tes, tes-trust, art-bucket,
# station, station-trust-ec2, access-readonly, access-breakglass, access-iotadmin,
# fleet-scp, and the fleet-account alert topic policies and patterns (alerts/fleet).
# With --trust-anchor-arn (the Roles Anywhere trust anchor, created after the station
# is installed): station-trust-rolesanywhere. With --org-id and --management-account:
# org-trail-bucket and the management-account alert topic policies and patterns
# (alerts/org). --idc-region is the IAM Identity Center region (default AWS_REGION).
# Every scoped policy is linted for wildcard actions and Resource "*".
set -euo pipefail
# shellcheck source=common.sh
source "$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=../../shared/lib/policy.sh
source "$FLEET_ROOT/../shared/lib/policy.sh"
usage() { sed -n '2,15s/^# \{0,1\}//p' "$0"; exit 2; }

cmd_render() {
  local out="" anchor="" org="" mgmt="" idc="" r k a d
  while [ $# -gt 0 ]; do
    case "$1" in
      --out) out="${2:?}"; shift 2 ;;
      --trust-anchor-arn) anchor="${2:?}"; shift 2 ;;
      --org-id) org="${2:?}"; shift 2 ;;
      --management-account) mgmt="${2:?}"; shift 2 ;;
      --idc-region) idc="${2:?}"; shift 2 ;;
      *) usage ;;
    esac
  done
  { [ -z "$org" ] && [ -z "$mgmt" ]; } || { [ -n "$org" ] && [ -n "$mgmt" ]; } \
    || die "--org-id and --management-account go together"
  load_env; require_vars AWS_REGION ACCOUNT_ID
  out="${out:-$FLEET_STATE_DIR/build/policies}"
  render_policies "$out" thing tes tes-trust art-bucket station station-trust-ec2 \
    access-readonly access-breakglass access-iotadmin fleet-scp >/dev/null
  [ -z "$anchor" ] || fleetpy render-policy station-trust-rolesanywhere --trust-anchor-arn "$anchor" \
    --out "$out/station-trust-rolesanywhere.json"
  idc="${idc:-$AWS_REGION}"
  mkdir -p "$out/alerts/fleet"
  for k in elevated-session root; do fleetpy render-alert "$k" --out "$out/alerts/fleet/$k.json"; done
  for r in $(printf '%s\n' us-east-1 "$AWS_REGION" | sort -u); do
    fleetpy render-policy alert-topic --topic "arn:aws:sns:$r:$ACCOUNT_ID:iot-fleet-access-alerts" \
      --out "$out/alert-topic-fleet-$r.json"
  done
  if [ -n "$mgmt" ]; then
    mkdir -p "$out/alerts/org"
    ACCOUNT_ID="$mgmt" fleetpy render-policy trail-bucket --bucket "iot-fleet-org-cloudtrail-$mgmt" \
      --trail iot-fleet-org-trail --org-id "$org" --out "$out/org-trail-bucket.json"
    for k in identity-center organization elevated-session root; do
      ACCOUNT_ID="$mgmt" fleetpy render-alert "$k" --out "$out/alerts/org/$k.json"
    done
    for r in $(printf '%s\n' us-east-1 "$idc" "$AWS_REGION" | sort -u); do
      ACCOUNT_ID="$mgmt" fleetpy render-policy alert-topic --topic "arn:aws:sns:$r:$mgmt:iot-fleet-access-alerts" \
        --out "$out/alert-topic-org-$r.json"
    done
  fi
  log "Rendered and linted policies in $out"
  (cd "$out" && find . -name '*.json' | sort | sed 's|^\./||')
}

case "${1:-}" in
  render) shift; cmd_render "$@" ;;
  *) usage ;;
esac
