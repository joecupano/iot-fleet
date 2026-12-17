# shellcheck shell=bash
# Role-neutral helpers for the IoT fleet scripts. Source, don't execute.
#
# Used by BOTH the administrator workstation and the management station, so it
# holds only what has no role in it: logging, validation, hashing, the
# environment loader. Anything that knows which machine it runs on (default
# environment file, who may run it, AWS credentials, enrollment, rings) lives in
# the role's own lib/common.sh, which sources this file:
#   workstation/lib/common.sh   administrator workstation
#   mgt-station/lib/common.sh   management station
# A role sets FLEET_ROOT and FLEET_DEFAULT_ENV before sourcing this file.
#
#   FLEET_ROOT         the role's folder (workstation/, mgt-station/ or /opt/iot-fleet)
#   FLEET_DEFAULT_ENV  environment file load_env reads unless FLEET_ENV_FILE is set
#   FLEET_STATE_DIR    where the role keeps state and build output (default: $FLEET_ROOT)
#   FLEET_ACTOR        the person acting
#   FLEET_POLL_SLEEP   seconds between status polls (default 10; tests use 0)

: "${FLEET_ROOT:?the role's lib/common.sh must set FLEET_ROOT}"
: "${FLEET_DEFAULT_ENV:?the role's lib/common.sh must set FLEET_DEFAULT_ENV}"
FLEET_STATE_DIR="${FLEET_STATE_DIR:-$FLEET_ROOT}"
export FLEET_STATE_DIR
FLEET_POLL_SLEEP="${FLEET_POLL_SLEEP:-10}"
FLEET_ACTOR="${FLEET_ACTOR:-$(id -un)}"
export FLEET_ACTOR
# Never open the AWS CLI pager (the "less" prompt that waits for q) in scripts.
export AWS_PAGER=""
# Service registry (one folder per service: service.conf, deployment template,
# components). On the station it is $FLEET_ROOT/services; the workstation reads
# the checkout's mgt-station/services.
if [ -z "${FLEET_SERVICES_DIR:-}" ]; then
  if [ -d "$FLEET_ROOT/services" ]; then FLEET_SERVICES_DIR="$FLEET_ROOT/services"
  else FLEET_SERVICES_DIR="$(cd "$FLEET_ROOT/.." && pwd)/mgt-station/services"; fi
fi
export FLEET_SERVICES_DIR

die()  { echo "ERROR: $*" >&2; exit 1; }
log()  { echo "==> $*" >&2; }
warn() { echo "WARNING: $*" >&2; }

load_env() {
  local f="${FLEET_ENV_FILE:-$FLEET_DEFAULT_ENV}"
  [ -f "$f" ] || die "$f not found"
  set -a
  # shellcheck disable=SC1090
  source "$f"
  # IoT endpoints recorded by `iotctl endpoints`
  [ ! -f "$FLEET_STATE_DIR/endpoints.env" ] || source "$FLEET_STATE_DIR/endpoints.env"
  set +a
  cd "$FLEET_ROOT" || die "cannot cd to $FLEET_ROOT"
  DEVICE_POLICY="${DEVICE_POLICY:-IoTFleetCoreDevicePolicy}"
  export DEVICE_POLICY
}

require_vars() {
  local v
  for v in "$@"; do [ -n "${!v:-}" ] || die "$v is not set (check the environment file)"; done
}

valid_semver()  { [[ "${1:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
valid_release() { [[ "${1:-}" =~ ^[a-z0-9][a-z0-9._-]{0,31}$ ]]; }

sha256_file() { sha256sum "$1" | awk '{print $1}'; }
now_iso()     { date -u +%Y-%m-%dT%H:%M:%SZ; }
