#!/usr/bin/env bash
# Repository layout: each top-level folder holds what runs in one place.
#   workstation/   the administrator workstation (runs from the checkout)
#   mgt-station/   the management station (copied to /opt/iot-fleet by install.sh)
#   edge/          edge devices: host baseline (built into images) and session checks
#   shared/        what BOTH the workstation and the station use, and nothing role-specific
# Role-neutral code lives once, in shared/. Each role has its own entry points
# (common.sh, a fleet helper) that add what only that role may have, so reuse
# never hands one role the other's powers. edge/host-prep.sh has one source; install.sh places it.
source "$(dirname "$0")/lib.sh"

# The device baseline is committed once (edge/host-prep.sh). The HostUpdate component's file
# is placed by mgt-station/install.sh and by the test harness, and is never tracked.
test_host_prep_has_one_committed_source() {
  [ -z "$(git -C "$REPO" ls-files -- '*/host-prep.sh' | grep -vx 'edge/host-prep.sh')" ] || fail "a copy of host-prep.sh is committed"
  git -C "$REPO" check-ignore -q "$HP_COMPONENT" || fail "the component's host-prep.sh is not ignored by git"
}

# shared/ must stay role-neutral: no workstation- or station-only names in it, and
# neither role's code may be copied into it.
test_shared_is_role_neutral() {
  local bad="" w
  for w in bootstrap_env require_member_account access_breakglass access_readonly fleet_scp station_policy \
           enrollpy require_confirmation render_deployment parse_manifest recipe_fields /etc/iot-fleet \
           station.env sso_ ; do
    ! grep -rqF -- "$w" "$REPO/shared" || bad+=" $w"
  done
  [ -z "$bad" ] || fail "shared/ mentions role-specific names:$bad"
  [ -z "$(find "$REPO/shared" -type f ! -path '*/lib/*')" ] || fail "shared/ holds files outside shared/lib/"
}

# Each role gets its own half and none of the other's.
test_roles_do_not_carry_each_others_code() {
  local f
  for f in access_breakglass fleet_scp station_policy alert_pattern bootstrap_env require_member_account; do
    ! grep -rqF -- "$f" "$REPO/mgt-station" || fail "the management station carries administrator code: $f"
  done
  for f in render_deployment parse_manifest recipe_fields enrollpy require_confirmation; do
    ! grep -rqF -- "$f" "$REPO/workstation" || fail "the workstation carries station code: $f"
  done
  [ ! -e "$REPO/workstation/lib/stationfleet.py" ] && [ ! -e "$REPO/mgt-station/lib/adminfleet.py" ] || fail "a role has the other's fleet helper"
  # the station renders only the device and artifact policies
  cp -r "$REPO/mgt-station" "$REPO/shared" "$T/"
  run_ok "$T/mgt-station/ops/policy.sh" render --out "$T/spol"
  assert_file "$T/spol/thing.json"; assert_no_file "$T/spol/fleet-scp.json"; assert_no_file "$T/spol/access-breakglass.json"
  run_fail python3 -I "$T/mgt-station/lib/stationfleet.py" render-policy fleet-scp
}

test_old_top_level_folders_are_gone() {
  local d
  for d in station ops lib bin components deployments org image device pi-setup pi; do
    [ ! -e "$REPO/$d" ] || fail "$d/ is back at the top level"
  done
  ! ls "$REPO"/[0-9]_*.sh >/dev/null 2>&1 || fail "numbered scripts at the top level"
}

# mgt-station/ works on its own: install.sh copies only it to the station.
test_mgt_station_works_on_its_own() {
  mkdir -p "$T/repo-ms"; cp -r "$REPO/mgt-station" "$REPO/shared" "$REPO/edge" "$T/repo-ms/"; T_MS="$T/repo-ms/mgt-station"; rm -f "$T_MS/services/base/components/com.ne2z.platform.HostUpdate/host-prep.sh"
  export FLEET_SKIP_SYSTEM=1 STATION_ROOT="$T/sroot" FLEET_SYSRUN_LOG="$T/sysrun.log"
  mkdir -p "$T/sroot/etc/nginx"; : > "$FLEET_SYSRUN_LOG"
  printf 'root:x:0:\n' > "$T/sroot/etc/group"; printf 'root:x:0:0::/root:/bin/bash\n' > "$T/sroot/etc/passwd"
  printf 'events {}\nhttp {}\n' > "$T/sroot/etc/nginx/nginx.conf"
  run_ok "$T_MS/install.sh" --env "$REPO/tests/fixtures/station.env"
  local F="$T/sroot/opt/iot-fleet"
  assert_file "$F/shared/lib/common.sh"; assert_file "$F/shared/lib/fleetlib.py"; assert_file "$F/lib/stationfleet.py"
  assert_no_file "$F/lib/adminfleet.py"; assert_no_file "$F/lib/fleetlib.py"
  assert_file "$F/iotctl"; assert_file "$F/renew-certs.sh"; assert_file "$F/ops/release.sh"
  assert_file "$F/lib/common.sh"; assert_file "$F/bin/localproxy"
  cmp -s "$REPO/edge/host-prep.sh" "$F/services/base/components/com.ne2z.platform.HostUpdate/host-prep.sh" || fail "install.sh did not place edge/host-prep.sh in the component"
  [ -x "$F/services/base/components/com.ne2z.platform.HostUpdate/host-prep.sh" ] || fail "placed host-prep.sh is not executable"
  assert_no_file "$F/workstation"; assert_no_file "$F/tests"; assert_no_file "$F/mgt-station"
  grep -q "exec sudo -u iot-fleet /opt/iot-fleet/iotctl" "$T/sroot/usr/local/bin/iotctl"
  # the published baseline checksum is the Pi's
  assert_eq "$(cut -c1-64 "$T/sroot/etc/iot-fleet/public/host-prep.sha256")" "$(sha256sum "$REPO/edge/host-prep.sh" | cut -c1-64)"
  # a stale file from an older layout is removed on re-install
  mkdir -p "$F/station"; touch "$F/station/iotctl"
  run_ok "$T_MS/install.sh" --env "$REPO/tests/fixtures/station.env"
  assert_no_file "$F/station"
  run_ok "$F/ops/policy.sh" render --out "$T/pol"
  assert_file "$T/pol/thing.json"
  write_base_manifest b1 2.0.1
  run_ok "$T_MS/ops/release.sh" render Base-Canary b1
}

# workstation/ needs only itself, shared/, edge/ (the device baseline it puts in images)
# and the service registry mgt-station/services/ (rings, data prefixes for policies).
test_workstation_works_with_only_edge_and_registry() {
  mkdir -p "$T/repo/mgt-station"; cp -r "$REPO/workstation" "$REPO/shared" "$REPO/edge" "$T/repo/"
  cp -r "$REPO/mgt-station/services" "$T/repo/mgt-station/"
  run_ok "$T/repo/workstation/lib/policy.sh" render --out "$T/pol"
  assert_file "$T/pol/thing.json"; assert_file "$T/pol/fleet-scp.json"
  # Step 3.9: a relative CA path is read from where you ran it, not workstation/
  mkdir -p "$T/here"; echo "not a certificate" > "$T/here/ca.pem"
  OUT="$(cd "$T/here" && "$T/repo/workstation/8_create_station-role.sh" rolesanywhere ca.pem 2>&1)" && fail "accepted a non-CA file"
  assert_contains "$OUT" "is not a CA certificate"
}

run_tests
