# shellcheck shell=bash
# Helpers for the management station's scripts. Source, don't execute.
# Role-neutral helpers (logging, load_env, hashing) are in shared/lib/common.sh,
# sourced below; only what belongs to the station is here. The administrator
# workstation has its own workstation/lib/common.sh and never gets this one.
#
#   FLEET_ROOT       /opt/iot-fleet once installed (mgt-station/ in the checkout)
#   FLEET_ENV_FILE   environment file (default: /etc/iot-fleet/station.env)
#   FLEET_ACTOR      the person acting (set by iotctl from SUDO_USER)
#   FLEET_STATE_DIR  where releases/, enrollments/, rotations/, jobs/,
#                   retirements/ and build/ live (default: $FLEET_ROOT)

FLEET_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLEET_DEFAULT_ENV=/etc/iot-fleet/station.env
# shared/ is installed beside lib/ (/opt/iot-fleet/shared); in a checkout it is a sibling of mgt-station/.
if [ -d "$FLEET_ROOT/shared/lib" ]; then FLEET_SHARED="$FLEET_ROOT/shared"; else FLEET_SHARED="$(cd "$FLEET_ROOT/.." && pwd)/shared"; fi
# shellcheck source=../../shared/lib/common.sh
source "$FLEET_SHARED/lib/common.sh"

# Every device is in exactly one base ring (platform components).
BASE_CANARY_RING=Base-Canary
BASE_PROD_RING=Base-Prod
# Edge device OS targets ("os:version_id:arch") accepted at enrollment and for
# patching: Ubuntu 24.04 on Raspberry Pi 4/5 (aarch64) and Intel N100 (x86_64).
# They must match what the host baseline (edge/host-prep.sh) supports.
FLEET_OS_TARGETS="${FLEET_OS_TARGETS:-ubuntu:24.04:aarch64 ubuntu:24.04:x86_64}"

# Stdlib-only Python helpers. -I: ignore user site/env.
fleetpy() { python3 -I "$FLEET_ROOT/lib/stationfleet.py" "$@"; }
enrollpy() { python3 -I "$FLEET_ROOT/lib/enrollsvc.py" "$@"; }

# Rings are <Service>-Canary and <Service>-Prod for each registered service.
valid_ring()    { [[ "${1:-}" =~ ^[A-Z][A-Za-z0-9]{1,15}-(Canary|Prod)$ ]] && fleetpy ring-info "$1" >/dev/null 2>&1; }
valid_thing()   { [[ "${1:-}" =~ ^edge-(rpi|nuc)-[0-9a-f]{8}$ ]]; }

need_ring()  { valid_ring "${1:-}"  || die "invalid ring '${1:-}': expected one of: $(fleet_rings | tr '\n' ' ')"; }
fleet_rings()  { fleetpy rings; }
ring_stage()   { printf '%s' "${1##*-}"; }                                   # Canary | Prod
ring_service() { fleetpy ring-info "$1" | sed -n 's/^SERVICE_DIR=//p'; }      # service folder
is_base_ring() { [ "${1:-}" = "$BASE_CANARY_RING" ] || [ "${1:-}" = "$BASE_PROD_RING" ]; }
# A service ring is a registered service's <Service>-Canary or <Service>-Prod, other than Base's.
is_service_ring() { valid_ring "${1:-}" && ! is_base_ring "$1"; }
# True when a service other than Base is registered: then every device runs exactly one of them.
has_services() { [ -n "$(fleetpy services | cut -f1 | grep -vx base || true)" ]; }
# need_service <folder or name>: prints the service folder (base)
need_service() {
  local d; d="$(fleetpy service-info "${1:-}" 2>/dev/null | sed -n 's/^SERVICE_DIR=//p')"
  [ -n "$d" ] || die "unknown service '${1:-}' (registered: $(fleetpy services | cut -f2 | tr '\n' ' '))"
  printf '%s' "$d"
}
service_fact() { fleetpy service-info "$1" | sed -n "s/^$2=//p"; }           # service_fact <svc> CANARY_RING
need_thing() { valid_thing "${1:-}" || die "invalid thing name '${1:-}': expected edge-rpi-<8 hex> or edge-nuc-<8 hex>"; }

# Operator approval. Pass the exact token the operator must confirm, plus the
# value they supplied with --confirm (may be empty). Without --confirm the
# operator must type the token on a terminal.
require_confirmation() {
  local token="$1" supplied="${2:-}" answer
  if [ -n "$supplied" ]; then
    [ "$supplied" = "$token" ] || die "--confirm '$supplied' does not match '$token'"
    return 0
  fi
  [ -t 0 ] || die "approval required: re-run with --confirm $token"
  read -r -p "Type '$token' to approve: " answer
  [ "$answer" = "$token" ] || die "not approved"
}

iso_to_epoch() { date -u -d "$1" +%s; }

# Run an AWS CLI call whose "not found" outcome is expected.
# Prints stdout; returns 0 found, 3 not found, dies on any other error.
aws_maybe() {
  local out err rc
  err="$(mktemp)"
  out="$(aws "$@" 2>"$err")" && rc=0 || rc=$?
  if [ "$rc" -eq 0 ]; then rm -f "$err"; printf '%s' "$out"; return 0; fi
  if grep -qE 'ResourceNotFound|NoSuchEntity|NotFound|Not Found|404|DoesNotExist|InvalidInstanceId' "$err"; then
    rm -f "$err"; return 3
  fi
  cat "$err" >&2; rm -f "$err"
  die "aws $1 $2 failed (exit $rc)"
}

state_dir() { local d="$FLEET_STATE_DIR/$1"; mkdir -p "$d"; chmod 700 "$d"; printf '%s' "$d"; }
