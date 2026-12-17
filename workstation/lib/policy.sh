#!/usr/bin/env bash
# Render and lint every fleet AWS policy, including the people and organization
# ones only an administrator applies. No AWS calls.
#
#   workstation/lib/policy.sh render [--out DIR]     (default DIR: build/policies)
#
# Lints every scoped policy for wildcard actions and Resource "*". Steps 4, 5,
# 6 and 8 apply the rendered files; workstation/setup-org.sh attaches access-readonly
# and access-breakglass to the Identity Center permission sets and applies
# fleet-scp as the fleet account's service control policy.
set -euo pipefail
# shellcheck source=common.sh
source "$(cd "$(dirname "$0")" && pwd)/common.sh"
# shellcheck source=../../shared/lib/policy.sh
source "$FLEET_ROOT/../shared/lib/policy.sh"
usage() { sed -n '2,5s/^# \{0,1\}//p' "$0"; exit 2; }

case "${1:-}" in
  render) shift; out=""; [ "${1:-}" = "--out" ] && out="$2"
          render_policies "$out" thing tes tes-trust art-bucket access-readonly access-breakglass fleet-scp ;;
  *) usage ;;
esac
