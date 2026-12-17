#!/usr/bin/env bash
# SSH to one device through an AWS IoT secure tunnel.
#
#   iotctl tunnel ssh <thing> [--minutes N (1-120, default 30)] [--confirm <thing>:ssh]
#       Interactive session as iot-admin on the device (the only account), using
#       the station's key on your behalf; your account name is recorded. The device's
#       sshd is normally off: this first runs the ssh-enable job (AWS IoT Jobs), which
#       starts it for N minutes, then opens the tunnel. The device host key must match
#       the key pinned at enrollment. On exit the tunnel closes and the ssh-disable job
#       ends the window; if that cannot reach the device, the window ends by itself.
#   iotctl tunnel list [<thing>]          open tunnels
#   iotctl tunnel close <tunnel-id>       close a tunnel left open
#
# Requires the aws.greengrass.SecureTunneling component on the device (part of
# every release), the device's jobs agent, and `localproxy` on the management station.
set -euo pipefail
# shellcheck source=../lib/common.sh
source "$(cd "$(dirname "$0")/.." && pwd)/lib/common.sh"
# shellcheck source=../lib/iot.sh
source "$FLEET_ROOT/lib/iot.sh"
# shellcheck source=../lib/jobs.sh
source "$FLEET_ROOT/lib/jobs.sh"
# shellcheck source=../lib/tunnel.sh
source "$FLEET_ROOT/lib/tunnel.sh"

WINDOW_THING=""
# End the device's shell window after the tunnel closes. Best effort: the device ends it itself.
end_window() {
  tunnel_close
  [ -n "$WINDOW_THING" ] || return 0
  local t="$WINDOW_THING"; WINDOW_THING=""
  job_run ssh-disable "$t" 60 || warn "could not confirm that sshd is off on $t; its window ends by itself"
}
TUNNEL_EXIT_HOOK=end_window
usage() { sed -n '2,17s/^# \{0,1\}//p' "$0"; exit 2; }

case "${1:-}" in
  ssh)
    shift; thing="${1:-}"; shift || usage
    minutes="$TUNNEL_MINUTES"; confirm=""
    while [ $# -gt 0 ]; do
      case "$1" in --minutes) minutes="${2:-}"; shift 2 ;; --confirm) confirm="${2:-}"; shift 2 ;; *) die "unknown option $1" ;; esac
    done
    [[ "$minutes" =~ ^[0-9]+$ ]] && [ "$minutes" -ge 1 ] && [ "$minutes" -le "$SSH_MAX_MINUTES" ] || die "--minutes must be 1-$SSH_MAX_MINUTES"
    need_enrolled "$thing"
    [ -n "$(pinned_host_key "$thing")" ] || die "no pinned SSH host key for $thing (enroll it with --ssh-host-key)"
    command -v "${FLEET_LOCALPROXY:-localproxy}" >/dev/null || die "localproxy not found (install it or set FLEET_LOCALPROXY)"
    echo "Open a shell on $thing for up to $minutes minutes (starts sshd on the device for that window)"
    require_confirmation "$thing:ssh" "$confirm"
    doc="$(mktemp)"; printf '{"action": "ssh-enable", "minutes": %s}\n' "$minutes" > "$doc"
    rc=0; job_run ssh-enable "$thing" "${FLEET_SSH_ENABLE_WAIT:-300}" "$doc" || rc=$?
    rm -f "$doc"
    [ "$rc" = 0 ] || die "sshd was not enabled on $thing; no tunnel opened"
    WINDOW_THING="$thing"; trap end_window EXIT
    log "sshd on $thing is on until $(job_detail "$JOB_ID" "$thing" ssh_until)"
    tunnel_open "$thing" "$minutes"
    tunnel_shell ;;
  list)
    load_env
    if [ -n "${2:-}" ]; then need_thing "$2"; set -- --thing-name "$2"; else set --; fi
    aws iotsecuretunneling list-tunnels "$@" \
      --query 'tunnelSummaries[].[tunnelId,status,description,createdAt]' --output table ;;
  close)
    [[ "${2:-}" =~ ^[0-9a-f-]{36}$ ]] || die "usage: close <tunnel-id>"
    load_env
    aws iotsecuretunneling close-tunnel --tunnel-id "$2" --delete ;;
  *) usage ;;
esac
