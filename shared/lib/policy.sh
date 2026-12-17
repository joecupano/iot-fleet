# shellcheck shell=bash
# Role-neutral policy rendering. Source, don't execute; requires a role's lib/common.sh.
#
#   render_policies <out dir or ""> <kind>...
#
# Renders and lints the named policy kinds with the role's fleet helper (`fleetpy`).
# No AWS calls. Each role passes only the kinds it has any business reading:
#   workstation/lib/policy.sh   every policy, including the people and organization ones
#   mgt-station/ops/policy.sh   the device and artifact policies only
render_policies() {
  local out="$1" k; shift
  load_env; require_vars AWS_REGION ACCOUNT_ID ART_BUCKET TES_ROLE TES_ALIAS
  out="${out:-$FLEET_STATE_DIR/build/policies}"
  mkdir -p "$out"
  export AWS_REGION ACCOUNT_ID ART_BUCKET TES_ROLE TES_ALIAS
  for k in "$@"; do fleetpy render-policy "$k" --out "$out/$k.json"; done
  log "Rendered and linted policies in $out"
  ls "$out"
}
