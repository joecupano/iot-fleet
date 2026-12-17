# shellcheck shell=bash
# Shared helpers for the workstation scripts (image.sh, hostupdate.sh,
# image/build-image.sh, components/build-artifact.sh). Source, don't execute.
#
#   FLEET_ROOT         the workstation/ folder this lib/ is in
#   FLEET_STATE_DIR    where build/ lives (default: $FLEET_ROOT); point it at a
#                      bigger disk for image builds
#   FLEET_SERVICES_DIR the registry holding the HostUpdate component the
#                      change sets are written into (default: the checkout's
#                      mgt-station/services)
#   FLEET_ACTOR        the person acting (default: the login name)

FLEET_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLEET_STATE_DIR="${FLEET_STATE_DIR:-$FLEET_ROOT}"
FLEET_SERVICES_DIR="${FLEET_SERVICES_DIR:-$(cd "$FLEET_ROOT/.." && pwd)/mgt-station/services}"
FLEET_ACTOR="${FLEET_ACTOR:-$(id -un)}"
export FLEET_STATE_DIR FLEET_SERVICES_DIR FLEET_ACTOR

die()  { echo "ERROR: $*" >&2; exit 1; }
log()  { echo "==> $*" >&2; }
warn() { echo "WARNING: $*" >&2; }

sha256_file() { sha256sum "$1" | awk '{print $1}'; }
now_iso()     { date -u +%Y-%m-%dT%H:%M:%SZ; }
