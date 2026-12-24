#!/usr/bin/env bash
# Render and lint every fleet AWS policy. No AWS calls and no credentials.
#
#   workstation/lib/policy.sh render [--out DIR] [--trust-anchor-arn ARN]
#
# DIR defaults to build/policies. Always rendered: thing, tes, tes-trust, art-bucket,
# station, station-trust-ec2. With --trust-anchor-arn (the Roles Anywhere trust anchor,
# created by workstation/4_create_aws-resources.sh --station rolesanywhere):
# station-trust-rolesanywhere. Every scoped policy is linted for wildcard actions and
# Resource "*".
set -euo pipefail
# shellcheck source=common.sh
source "$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=../../shared/lib/policy.sh
source "$FLEET_ROOT/../shared/lib/policy.sh"
usage() { sed -n '2,10s/^# \{0,1\}//p' "$0"; exit 2; }

cmd_render() {
  local out="" anchor=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --out) out="${2:?}"; shift 2 ;;
      --trust-anchor-arn) anchor="${2:?}"; shift 2 ;;
      *) usage ;;
    esac
  done
  load_env; require_vars AWS_REGION ACCOUNT_ID
  out="${out:-$FLEET_STATE_DIR/build/policies}"
  render_policies "$out" thing tes tes-trust art-bucket station station-trust-ec2 >/dev/null
  [ -z "$anchor" ] || fleetpy render-policy station-trust-rolesanywhere --trust-anchor-arn "$anchor" \
    --out "$out/station-trust-rolesanywhere.json"
  log "Rendered and linted policies in $out"
  (cd "$out" && find . -name '*.json' | sort | sed 's|^\./||')
}

case "${1:-}" in
  render) shift; cmd_render "$@" ;;
  *) usage ;;
esac
