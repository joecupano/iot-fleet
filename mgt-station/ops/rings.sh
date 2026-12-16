#!/usr/bin/env bash
# Ring membership of an enrolled device (run through: iotctl rings ...).
# Every device is in exactly one base ring.
#
#   show <thing>                                     its base ring
#   add <thing> <ring> [--approve-production] [--confirm <thing>:add:<ring>]
#       Moves the device between Base-Canary and Base-Prod.
#       Base-Prod needs --approve-production.
#
# There is no "remove": a device always needs its base ring (secure tunnel,
# host updates). Retire the device instead.
# Membership only: the device's identity (certificate, host key) never changes
# here. Greengrass applies the change on the device's next deployment check.
set -euo pipefail
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
# shellcheck source=../lib/iot.sh
source "$FLEET_ROOT/lib/iot.sh"
usage() { sed -n '2,13s/^# \{0,1\}//p' "$0"; exit 2; }

record() {   # record <thing> <action> <ring> [<replaced ring>]
  local d; d="$(state_dir enrollments)/$1"; mkdir -p "$d"
  printf '%s\t%s\t%s\t%s\t%s\n' "$(now_iso)" "$2" "$3" "${4:--}" "$FLEET_ACTOR" >> "$d/rings.tsv"
}

cmd_show() {
  local thing="${1:-}"; need_enrolled "$thing"
  resolve_rings "$thing"
  echo "thing:    $thing ($(thing_attr "$thing" platform), $(thing_attr "$thing" arch))"
  echo "base:     $BASE_RING"
}

cmd_add() {
  local thing="${1:-}" ring="${2:-}" prod_ok=0 confirm=""; shift 2 || usage
  while [ $# -gt 0 ]; do
    case "$1" in
      --approve-production) prod_ok=1; shift ;;
      --confirm) confirm="${2:-}"; shift 2 ;;
      *) die "unknown option $1" ;;
    esac
  done
  need_ring "$ring"
  [ "$(ring_stage "$ring")" != Prod ] || [ "$prod_ok" = 1 ] || die "adding $thing to $ring (production) needs --approve-production"
  need_enrolled "$thing"
  resolve_rings "$thing"
  local replaced action=add
  is_base_ring "$ring" || die "$ring is not a base ring ($BASE_CANARY_RING or $BASE_PROD_RING)"
  [ "$BASE_RING" != "$ring" ] || die "$thing is already in $ring"
  replaced="$BASE_RING"
  echo "Add $thing to $ring (leaving $replaced)"
  require_confirmation "$thing:$action:$ring" "$confirm"
  # Add first, then leave the old ring: the device is never without a base ring.
  aws iot add-thing-to-thing-group --thing-group-name "$ring" --thing-name "$thing" >/dev/null \
    || die "add-thing-to-thing-group $ring failed"
  aws iot remove-thing-from-thing-group --thing-group-name "$replaced" --thing-name "$thing" >/dev/null \
    || die "remove-thing-from-thing-group $replaced failed; $thing is now in both. Remove it from $replaced in the AWS console or retry this command"
  record "$thing" "$action" "$ring" "$replaced"
  log "$thing is in $ring (left $replaced). Check it with: iotctl status $thing"
}

cmd="${1:-}"; shift || usage
case "$cmd" in
  show) cmd_show "$@" ;;
  add) cmd_add "$@" ;;
  *) usage ;;
esac
