# shellcheck shell=bash
# Helpers for the administrator workstation's scripts. Source, don't execute.
# Role-neutral helpers (logging, load_env, hashing) are in shared/lib/common.sh,
# sourced below; only what belongs to the workstation is here. The management
# station has its own mgt-station/lib/common.sh and never gets this one.
#
#   FLEET_ROOT       workstation/ in the checkout
#   FLEET_ENV_FILE   environment file (default: $FLEET_ROOT/env.sh, written by
#                   workstation/2_create_folder-n-environment.sh)
#   FLEET_STATE_DIR  where build/ output lives (default: $FLEET_ROOT)

FLEET_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLEET_DEFAULT_ENV="$FLEET_ROOT/env.sh"
# shellcheck source=../../shared/lib/common.sh
source "$FLEET_ROOT/../shared/lib/common.sh"

# Stdlib-only Python helper (policy rendering, validation). -I: ignore user site/env.
fleetpy() { python3 -I "$FLEET_ROOT/lib/adminfleet.py" "$@"; }

# AWS setup steps run on the administrator's workstation with your `aws login`
# credentials, never on the management station, which holds no administrator
# credentials. Refuse there with a clear message, then load env.sh.
bootstrap_env() {
  if [ -e /etc/iot-fleet/station.env ] && [ -z "${FLEET_ENV_FILE:-}" ]; then
    die "this is an AWS bootstrap step: run it on the administrator workstation (with your SSO login, in its clone), not on the management station (docs/FIRST-TIME-SETUP.md, Part 3)"
  fi
  FLEET_ENV_FILE="${FLEET_ENV_FILE:-$FLEET_ROOT/env.sh}"
  [ -f "$FLEET_ENV_FILE" ] || die "$FLEET_ENV_FILE not found: run workstation/2_create_folder-n-environment.sh first"
  load_env
}
