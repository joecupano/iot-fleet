#!/usr/bin/env bash
# Retire one device.
#
#   ops/retire.sh <thing>                                   read-only preview (default)
#   ops/retire.sh <thing> --apply --confirm <thing>
#
# Apply, in order (each step is skipped if already done, so a rerun after a
# partial failure finishes the job):
#   1. REVOKE every certificate attached to the thing (immediate loss of access)
#   2. detach policies and the thing association from those certificates
#   3. remove the thing from all its rings
#   4. delete the Greengrass core device record
#   5. close any open secure tunnels and unpin the SSH host key
#   6. delete the thing
# Refuses if any certificate is shared with another thing. Certificates stay
# REVOKED (not deleted) for audit.
set -euo pipefail
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
# shellcheck source=../lib/iot.sh
source "$FLEET_ROOT/lib/iot.sh"
# shellcheck source=../lib/tunnel.sh
source "$FLEET_ROOT/lib/tunnel.sh"
usage() { sed -n '2,18s/^# \{0,1\}//p' "$0"; exit 2; }

thing="${1:-}"; shift || usage
apply=0 confirm=""
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) apply=1; shift ;; --confirm) confirm="$2"; shift 2 ;;
    *) die "unknown option $1" ;;
  esac
done
need_thing "$thing"
load_env
record="$(state_dir retirements)/$thing.json"

exists=0; thing_exists "$thing" && exists=1
certs="" groups=""
if [ "$exists" = 1 ]; then certs="$(thing_principals "$thing")"; groups="$(thing_groups "$thing")"; fi
core="$(core_device_status "$thing")"
tunnels="$(none_to_empty "$(aws iotsecuretunneling list-tunnels --thing-name "$thing" \
           --query "tunnelSummaries[?status=='OPEN'].tunnelId" --output text)")"
hostkey="$(pinned_host_key "$thing")"

echo "Retirement preview for $thing"
echo "  thing:        $( [ "$exists" = 1 ] && echo present || echo absent)"
echo "  groups:       ${groups:-none}"
shared=0
for c in $certs; do
  owners="$(principal_things "$c")"
  only_word "$owners" "$thing" || shared=1
  printf '  certificate:  %s %s policies=[%s]%s\n' "$(cert_id "$c")" "$(cert_status "$c")" \
    "$(cert_policies "$c" | tr '\t' ' ')" "$(only_word "$owners" "$thing" || echo " SHARED with: $owners")"
done
[ -n "$certs" ] || echo "  certificates: none attached"
echo "  core device:  $core"
echo "  tunnels:      ${tunnels:-none open}"
echo "  SSH host key: $( [ -n "$hostkey" ] && echo pinned || echo "not pinned")"

if [ "$exists" = 0 ] && [ "$core" = NOT_REGISTERED ] && [ -z "$tunnels" ] && [ -z "$hostkey" ]; then
  if [ -f "$record" ]; then log "$thing is already retired ($record)"; exit 0; fi
  die "$thing not found in IoT or Greengrass"
fi
[ "$shared" = 0 ] || die "a certificate is shared with another thing; refusing to revoke it. Detach it from $thing manually."
if [ "$apply" = 0 ]; then
  echo; echo "Preview only. To retire: ops/retire.sh $thing --apply --confirm $thing"
  exit 0
fi

require_confirmation "$thing" "$confirm"

# 1-2. certificates
revoked=()
for c in $certs; do
  id="$(cert_id "$c")"; revoked+=("$id")
  [ "$(cert_status "$c")" = REVOKED ] || { aws iot update-certificate --certificate-id "$id" --new-status REVOKED; log "revoked $id"; }
  for p in $(cert_policies "$c"); do aws iot detach-policy --policy-name "$p" --target "$c"; log "detached $p from $id"; done
  aws iot detach-thing-principal --thing-name "$thing" --principal "$c"; log "detached $id from $thing"
done
# 3. groups
for g in $groups; do aws iot remove-thing-from-thing-group --thing-group-name "$g" --thing-name "$thing"; log "removed from $g"; done
# 4. Greengrass
if [ "$core" != NOT_REGISTERED ]; then aws greengrassv2 delete-core-device --core-device-thing-name "$thing"; log "deleted core device"; fi
# 5. tunnels + pinned host key
for tid in $tunnels; do aws iotsecuretunneling close-tunnel --tunnel-id "$tid" --delete; log "closed tunnel $tid"; done
if [ -n "$hostkey" ]; then unpin_host_key "$thing"; log "unpinned SSH host key"; fi
# close the first-boot enrollment record (and revoke its token if still open)
enrollpy queue-forget "$thing" >/dev/null 2>&1 && log "closed enrollment record" || true
# 6. thing (detach is eventually consistent; retry briefly)
if [ "$exists" = 1 ]; then
  for i in 1 2 3 4 5 6; do
    aws iot delete-thing --thing-name "$thing" 2>/dev/null && break
    [ "$i" = 6 ] && die "delete-thing failed; re-run this command to finish"
    sleep "$FLEET_POLL_SLEEP"
  done
  log "deleted thing"
fi
prev=""; [ -f "$record" ] && prev="$(cat "$record")"
cat > "$record" <<EOF
{"thing":"$thing","retiredAt":"$(now_iso)","retiredBy":"$FLEET_ACTOR","revokedCertificates":[$(printf '"%s",' "${revoked[@]:-}" | sed 's/,$//; s/^""$//')],"previous":${prev:-null}}
EOF
log "Retired $thing. Sanitize the hardware before reuse (docs/DEVICE-MANAGEMENT.md 'Retire a device')."
