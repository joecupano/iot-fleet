#!/usr/bin/env bash
# Ring membership of an enrolled device (run through: iotctl rings ...).
# Every device is in exactly one base ring and runs exactly one service (its
# service ring, once a service besides Base is registered).
#
#   show <thing>                                     its base ring and service ring
#   add <thing> <ring> [--approve-production] [--confirm <thing>:add:<ring>]
#       A base ring: moves the device between Base-Canary and Base-Prod.
#   add <thing> <service ring> [--approve-production] [--confirm <thing>:service:<ring>]
#       A service ring (<Service>-Canary or <Service>-Prod): moves the device to
#       that stage, or to a different service, which replaces the components of
#       its current service with the new one's.
#       A production ring needs --approve-production.
#
# There is no "remove": a device always needs its base ring (secure tunnel,
# host updates) and its one service. Retire the device instead.
# Membership only: the device's identity (certificate, host key) never changes
# here. Greengrass applies the change on the device's next deployment check.
set -euo pipefail
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
# shellcheck source=../lib/iot.sh
source "$FLEET_ROOT/lib/iot.sh"
usage() { sed -n '2,19s/^# \{0,1\}//p' "$0"; exit 2; }

record() {   # record <thing> <action> <ring> [<replaced ring>]
  local d; d="$(state_dir enrollments)/$1"; mkdir -p "$d"
  printf '%s\t%s\t%s\t%s\t%s\n' "$(now_iso)" "$2" "$3" "${4:--}" "$FLEET_ACTOR" >> "$d/rings.tsv"
}

cmd_show() {
  local thing="${1:-}"; need_enrolled "$thing"
  resolve_rings "$thing"
  echo "thing:    $thing ($(thing_attr "$thing" platform), $(thing_attr "$thing" arch))"
  echo "base:     $BASE_RING"
  if has_services || [ -n "$SERVICE_RING" ]; then echo "service:  ${SERVICE_RING:-none (assign one: iotctl rings add $thing <service ring>)}"; fi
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
  local replaced action
  if is_base_ring "$ring"; then
    action=add; replaced="$BASE_RING"
  else
    action=service; replaced="$SERVICE_RING"
  fi
  [ "$replaced" != "$ring" ] || die "$thing is already in $ring"
  if [ -n "$replaced" ]; then echo "Add $thing to $ring (leaving $replaced)"; else echo "Add $thing to $ring (its first service)"; fi
  if [ "$action" = service ] && [ -n "$replaced" ] && [ "$(ring_service "$replaced")" != "$(ring_service "$ring")" ]; then
    echo "This changes the service $thing runs: $(ring_service "$replaced") to $(ring_service "$ring"). The next deployment removes the old service's components and installs the new one's."
  fi
  require_confirmation "$thing:$action:$ring" "$confirm"
  # Add first, then leave the old ring: the device is never without a base ring or its service.
  aws iot add-thing-to-thing-group --thing-group-name "$ring" --thing-name "$thing" >/dev/null \
    || die "add-thing-to-thing-group $ring failed"
  if [ -n "$replaced" ]; then
    aws iot remove-thing-from-thing-group --thing-group-name "$replaced" --thing-name "$thing" >/dev/null \
      || die "remove-thing-from-thing-group $replaced failed; $thing is now in both. Remove it from $replaced in the AWS console or retry this command"
  fi
  record "$thing" "$action" "$ring" "$replaced"
  log "$thing is in $ring${replaced:+ (left $replaced)}. Check it with: iotctl status $thing"
}

cmd="${1:-}"; shift || usage
case "$cmd" in
  show) cmd_show "$@" ;;
  add) cmd_add "$@" ;;
  *) usage ;;
esac
