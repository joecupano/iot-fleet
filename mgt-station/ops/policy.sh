#!/usr/bin/env bash
# Render and lint the device and artifact AWS policies, offline. The station
# reads only these; the people, organization and station-role policies belong to
# the administrator workstation (workstation/lib/policy.sh). No AWS calls.
#
#   policy.sh render [--out DIR]     (default DIR: build/policies)
set -euo pipefail
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
# shellcheck source=../../shared/lib/policy.sh
source "$FLEET_SHARED/lib/policy.sh"
usage() { sed -n '2,4s/^# \{0,1\}//p' "$0"; exit 2; }

case "${1:-}" in
  render) shift; out=""; [ "${1:-}" = "--out" ] && out="$2"
          render_policies "$out" thing tes tes-trust art-bucket ;;
  *) usage ;;
esac
