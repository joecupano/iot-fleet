#!/usr/bin/env bash
# Release rendering, validation, deploy gating and publishing per service (no AWS).
source "$(dirname "$0")/lib.sh"
R="$REPO/mgt-station/ops/release.sh"

# Releases render in ONE clean shell process with nothing pre-exported.
test_releases_render_in_one_clean_shell() {
  write_base_manifest b1 2.12.0
  write_base_manifest b2 2.12.1
  env -i PATH="$PATH" HOME="$T" FLEET_STATE_DIR="$FLEET_STATE_DIR" FLEET_ENV_FILE="$FLEET_ENV_FILE" \
    FAKE_AWS_RULES="$FAKE_AWS_RULES" FAKE_AWS_LOG="$FAKE_AWS_LOG" FAKE_AWS_STATE="$FAKE_AWS_STATE" \
    FLEET_ACTOR=tester bash --noprofile --norc -c '
      set -e
      source "'"$REPO"'/mgt-station/lib/common.sh"; source "'"$REPO"'/mgt-station/lib/release.sh"; load_env
      release_render Base-Canary b1 "'"$T"'/b1.json"
      release_render Base-Prod b2 "'"$T"'/b2.json"
      [ -z "${RELEASE:-}" ] || { echo "release values leaked into caller"; exit 1; }'
  assert_eq "$(json_get "$T/b1.json" targetArn)" "arn:aws:iot:us-east-1:111122223333:thinggroup/Base-Canary"
  assert_eq "$(json_get "$T/b1.json" deploymentName)" "Base-Canary-b1"
  python3 -I - "$T/b1.json" "$T/b2.json" <<'EOF2'
import json, sys
b1, b2 = (json.load(open(p)) for p in sys.argv[1:])
got = {k: v["componentVersion"] for k, v in b1["components"].items()}
assert got == {"aws.greengrass.SecureTunneling": "2.12.0", "aws.greengrass.SystemLogForwarder": "1.0.3",
               "com.ne2z.platform.HostUpdate": "1.0.0"}, got
hu = json.loads(b1["components"]["com.ne2z.platform.HostUpdate"]["configurationUpdate"]["merge"])
assert hu == {"Release": "b1"}, hu
assert b1["targetArn"].endswith("thinggroup/Base-Canary") and b2["targetArn"].endswith("thinggroup/Base-Prod")
assert b1["tags"] == {"fleet": "iot-fleet", "service": "Base", "release": "b1", "ring": "Base-Canary", "actor": "tester"}, b1["tags"]
abort = b1["iotJobConfiguration"]["abortConfig"]["criteriaList"][0]
assert abort["thresholdPercentage"] == 20 and abort["minNumberOfExecutedThings"] == 2
EOF2
  assert_no_aws
}

test_missing_manifest_and_misplaced_manifest_are_refused() {
  write_base_manifest r1 2.12.0
  run_ok "$R" render Base-Canary r1
  rm "$FLEET_STATE_DIR/releases/base/r1.env"
  run_fail "$R" render Base-Canary r1
  assert_contains "$OUT" "releases/base/r1.env not found"
  assert_no_aws
}

test_missing_component_fails_without_aws() {
  write_base_manifest r3 2.12.0
  sed -i '/HostUpdate/d' "$FLEET_STATE_DIR/releases/base/r3.env"
  run_fail "$R" render Base-Canary r3
  assert_contains "$OUT" "missing COMPONENT com.ne2z.platform.HostUpdate"
  run_fail "$R" deploy Base-Canary r3 --confirm Base-Canary:r3
  assert_no_aws
}

test_malformed_values_fail_without_aws() {
  write_base_manifest r5 2.12
  run_fail "$R" deploy Base-Canary r5 --confirm Base-Canary:r5
  assert_contains "$OUT" "malformed version for aws.greengrass.SecureTunneling"
  write_base_manifest r7 2.12.0
  echo 'EXTRA=$(touch /tmp/pwned)' >> "$FLEET_STATE_DIR/releases/base/r7.env"
  run_fail "$R" deploy Base-Canary r7 --confirm Base-Canary:r7
  assert_contains "$OUT" "unknown key EXTRA"
  write_base_manifest r8 2.12.0
  echo 'COMPONENT=com.ne2z.example.Tool=1.0.0' >> "$FLEET_STATE_DIR/releases/base/r8.env"
  run_fail "$R" render Base-Canary r8
  assert_contains "$OUT" "is not a component of Base"
  write_base_manifest r9 2.12.0
  echo 'CONFIG_GAIN=40' >> "$FLEET_STATE_DIR/releases/base/r9.env"
  run_fail "$R" render Base-Canary r9
  assert_contains "$OUT" "unknown key CONFIG_GAIN"
  run_fail "$R" deploy Base-Ring0 r7 --confirm x
  assert_contains "$OUT" "invalid ring"
  run_fail "$R" deploy Example-Canary r7 --confirm x
  assert_contains "$OUT" "invalid ring"
  assert_no_aws
}

# deploy_rules [things in Base-Prod, tab separated]
deploy_rules() {
  rules <<EOF2
[
 {"match": ["describe-component", "com.ne2z.platform.HostUpdate:versions:1.0.0"], "stdout": "DEPLOYABLE"},
 {"match": ["create-deployment", "--cli-input-json"], "stdout": "dep-0001"},
 {"match": ["create-job", "iotfleet-check-"], "stdout": "{}"},
 {"match": ["describe-job-execution", "detailsMap"], "stdout_file": "$T/host-report.json"},
 {"match": ["describe-job-execution", "execution.status"], "stdout": "SUCCEEDED"},
 {"match": ["list-thing-groups-for-thing", "edge-rpi-0000abcd"], "stdout": "Base-Canary"},
 {"match": ["list-thing-groups-for-thing", "edge-nuc-0000beef"], "stdout": "Base-Canary"},
 {"match": ["describe-thing", "edge-rpi-0000abcd", "attributes.arch"], "stdout": "aarch64"},
 {"match": ["describe-thing", "edge-nuc-0000beef", "attributes.arch"], "stdout": "x86_64"},
 {"match": ["describe-thing", "edge-rpi-1111abcd", "attributes.arch"], "stdout": "aarch64"},
 {"match": ["describe-thing", "edge-nuc-1111beef", "attributes.arch"], "stdout": "x86_64"},
 {"match": ["list-things-in-thing-group", "Base-Prod"], "stdout": "${1:-}"},
 {"match": ["list-effective-deployments", "dep-0001"], "stdout": "SUCCEEDED\t2020-01-01T00:00:00+00:00"},
 {"match": ["list-installed-components"], "stdout": "aws.greengrass.SecureTunneling\t2.12.0\tRUNNING\naws.greengrass.SystemLogForwarder\t1.0.3\tRUNNING\ncom.ne2z.platform.HostUpdate\t1.0.0\tFINISHED"},
 {"match": ["get-core-device"], "stdout": "HEALTHY"}
]
EOF2
}

host_report() {   # host_report <reboot_required> [packages_sha256]: what the canary's check job reports
  local hp to="$(printf 'c%.0s' $(seq 64))"; hp="$(sha256sum "$REPO/mgt-station/services/base/components/com.ne2z.platform.HostUpdate/host-prep.sh" | cut -c1-64)"
  printf '{"drift": "none", "host_update_release": "b1", "host_update_packages_to": "%s", "packages_sha256": "%s", "host_update_result": "ok", "host_update_detail": "none", "reboot_required": "%s", "host_prep_sha256": "%s", "nucleus_result": "none", "arch": "aarch64"}' \
    "$to" "${2:-$to}" "$1" "$hp" > "$T/host-report.json"
}

test_deploy_canary_then_gate_production() {
  write_base_manifest b1 2.12.0
  deploy_rules "edge-rpi-1111abcd"
  host_report no
  run_fail "$R" deploy Base-Prod b1 --confirm Base-Prod:b1
  assert_contains "$OUT" "no canary verification"
  assert_no_aws
  run_ok "$R" deploy Base-Canary b1 --confirm Base-Canary:b1
  assert_aws_count create-deployment 1
  # The exact rendered document was sent
  local cap; cap="$(awk -F'\t' '/create-deployment/{print $1}' "$FAKE_AWS_STATE/captures.idx")"
  python3 -I -c 'import json,sys; a=json.load(open(sys.argv[1])); b=json.load(open(sys.argv[2])); assert a==b' \
    "$FAKE_AWS_STATE/$cap" "$FLEET_STATE_DIR/build/deploy-Base-Canary-b1.json"
  grep -q $'\tb1\tdep-0001\t' "$FLEET_STATE_DIR/releases/Base-Canary.history"
  run_ok "$R" verify-canary base b1 edge-rpi-0000abcd
  assert_file "$FLEET_STATE_DIR/releases/base/b1.canary-aarch64"
  run_ok "$R" deploy Base-Prod b1 --confirm Base-Prod:b1
  assert_aws_count create-deployment 2
}

test_production_needs_a_canary_per_architecture() {
  write_base_manifest b1 2.12.0
  deploy_rules "edge-rpi-1111abcd\\tedge-nuc-1111beef"
  host_report no
  run_ok "$R" deploy Base-Canary b1 --confirm Base-Canary:b1
  run_ok "$R" verify-canary Base b1 edge-rpi-0000abcd
  run_fail "$R" deploy Base-Prod b1 --confirm Base-Prod:b1
  assert_contains "$OUT" "Base-Prod has devices with no canary verification of b1: x86_64"
  assert_aws_count create-deployment 1
  host_report no
  sed -i 's/"arch": "aarch64"/"arch": "x86_64"/' "$T/host-report.json"
  run_ok "$R" verify-canary base b1 edge-nuc-0000beef
  assert_file "$FLEET_STATE_DIR/releases/base/b1.canary-x86_64"
  run_ok "$R" deploy Base-Prod b1 --confirm Base-Prod:b1
  assert_aws_count create-deployment 2
}

test_host_update_must_be_verified_on_the_canary() {
  write_base_manifest b1 2.12.0
  deploy_rules
  host_report yes
  run_ok "$R" deploy Base-Canary b1 --confirm Base-Canary:b1
  # HostUpdate applied, but the device still needs its reboot: not verified
  run_fail "$R" verify-canary base b1 edge-rpi-0000abcd
  assert_contains "$OUT" "reboot it: iotctl device reboot edge-rpi-0000abcd"
  assert_no_file "$FLEET_STATE_DIR/releases/base/b1.canary-aarch64"
  # packages not at the change set's state (e.g. changed by hand in a shell): not verified
  host_report no "$(printf 'd%.0s' $(seq 64))"
  run_fail "$R" verify-canary base b1 edge-rpi-0000abcd
  assert_contains "$OUT" "is not the change set's"
  host_report no
  run_ok "$R" verify-canary base b1 edge-rpi-0000abcd
  assert_contains "$OUT" "host: packages at the change set's state"
  assert_file "$FLEET_STATE_DIR/releases/base/b1.canary-aarch64"
}

test_canary_verification_rejects_wrong_version_and_wrong_ring() {
  write_base_manifest b1 2.12.0
  deploy_rules
  host_report no
  sed -i 's/SecureTunneling\\t2.12.0/SecureTunneling\\t2.11.0/' "$FAKE_AWS_RULES"
  run_ok "$R" deploy Base-Canary b1 --confirm Base-Canary:b1
  run_fail "$R" verify-canary base b1 edge-rpi-0000abcd
  assert_contains "$OUT" "aws.greengrass.SecureTunneling is 2.11.0, release pins 2.12.0"
  assert_no_file "$FLEET_STATE_DIR/releases/base/b1.canary-aarch64"
  sed -i 's/"Base-Canary"}/"Base-Prod"}/' "$FAKE_AWS_RULES"
  run_fail "$R" verify-canary base b1 edge-rpi-0000abcd
  assert_contains "$OUT" "is not in Base-Canary"
}

test_edited_manifest_is_refused() {
  write_base_manifest b1 2.12.0
  deploy_rules
  run_ok "$R" deploy Base-Canary b1 --confirm Base-Canary:b1
  sed -i 's/SecureTunneling=2.12.0/SecureTunneling=2.12.1/' "$FLEET_STATE_DIR/releases/base/b1.env"
  : > "$FAKE_AWS_LOG"
  run_fail "$R" deploy Base-Canary b1 --confirm Base-Canary:b1
  assert_contains "$OUT" "changed after it was pinned"
  assert_no_aws
}

test_rollback_redeploys_previous_manifest() {
  write_base_manifest b1 2.12.0
  deploy_rules
  # b1 was previously promoted to production
  printf '2026-01-01T00:00:00Z\tb1\tdep-0000\t%s\n' "$(sha256sum "$FLEET_STATE_DIR/releases/base/b1.env" | cut -d' ' -f1)" \
    > "$FLEET_STATE_DIR/releases/Base-Prod.history"
  run_ok "$R" deploy Base-Prod b1 --rollback --confirm Base-Prod:b1
  assert_aws_count create-deployment 1
  write_base_manifest b9 2.12.0
  run_fail "$R" deploy Base-Prod b9 --rollback --confirm Base-Prod:b9
  assert_contains "$OUT" "only redeploys a manifest previously deployed"
}

test_prepare_pins_every_component_once() {
  rules <<'EOF'
[
 {"match": ["list-component-versions", "aws.greengrass.SecureTunneling"], "stdout": "1.0.19"},
 {"match": ["list-component-versions", "aws.greengrass.SystemLogForwarder"], "stdout": "1.0.3"}
]
EOF
  run_ok "$R" prepare base p9
  grep -qx 'COMPONENT=com.ne2z.platform.HostUpdate=1.0.0' "$FLEET_STATE_DIR/releases/base/p9.env"   # from the recipe
  run_fail "$R" prepare base p9
  assert_contains "$OUT" "immutable"
  run_fail "$R" prepare base p0 --config SNAPSHOT=20261201T000000Z   # packages are in HostUpdate, not a setting
  assert_contains "$OUT" "has no config SNAPSHOT"
  : > "$FAKE_AWS_LOG"
  run_ok "$R" prepare base p1
  grep -qx 'COMPONENT=com.ne2z.platform.HostUpdate=1.0.0' "$FLEET_STATE_DIR/releases/base/p1.env"
  ! grep -q '^CONFIG_' "$FLEET_STATE_DIR/releases/base/p1.env" || fail "Base has no release settings"
  grep -qx 'COMPONENT=aws.greengrass.SecureTunneling=1.0.19' "$FLEET_STATE_DIR/releases/base/p1.env"
  grep -qx 'COMPONENT=aws.greengrass.SystemLogForwarder=1.0.3' "$FLEET_STATE_DIR/releases/base/p1.env"
  assert_aws_count list-component-versions 2
  # Rendering for both rings reuses the recorded versions without asking AWS again
  : > "$FAKE_AWS_LOG"
  run_ok "$R" render Base-Canary p1; run_ok "$R" render Base-Prod p1
  assert_no_aws
}

test_prepare_validates_inputs() {
  run_fail "$R" prepare base r2 --component com.ne2z.example.Tool=1.0.0
  assert_contains "$OUT" "is not a component of Base"
  run_fail "$R" prepare base r2 --config GAIN=40
  assert_contains "$OUT" "has no config GAIN"
  run_fail "$R" prepare example r2
  assert_contains "$OUT" "unknown service 'example'"
  run_ok "$R" prepare Base r3 --component aws.greengrass.SecureTunneling=2.0.7 --component aws.greengrass.SystemLogForwarder=1.0.3
  grep -qx 'COMPONENT=aws.greengrass.SecureTunneling=2.0.7' "$FLEET_STATE_DIR/releases/base/r3.env"
  assert_no_aws
}

test_prepare_rejects_malformed_resolved_version() {
  rules <<'EOF'
[{"match": ["list-component-versions"], "stdout": "None"}]
EOF
  run_fail "$R" prepare base b2
  assert_no_file "$FLEET_STATE_DIR/releases/base/b2.env"
}

test_services_lists_the_registry() {
  run_ok "$R" services
  assert_contains "$OUT" "Base (base)"
  assert_contains "$OUT" "Base-Canary, Base-Prod"
  assert_no_aws
}

# A fixture service with one custom component, to exercise publishing: the
# shipped registry has only Base, whose HostUpdate needs workstation-built artifacts.
registry_with_example() {
  cp -r "$REPO/mgt-station/services" "$T/svc"
  local d="$T/svc/example/components/com.ne2z.example.Tool"
  mkdir -p "$d"
  printf 'SERVICE=Example\nDESCRIPTION=Example fixture service\nCOMPONENT_PREFIX=com.ne2z.example.\nCOMPONENTS=com.ne2z.example.Tool\n' > "$T/svc/example/service.conf"
  printf 'x' > "$d/tool-aarch64.zip"
  cat > "$d/recipe.yaml" <<EOF2
ComponentName: com.ne2z.example.Tool
ComponentVersion: "2.0.0"
Manifests:
  - Platform:
      os: linux
      architecture: aarch64
    Artifacts:
      - URI: s3://ART_BUCKET/com.ne2z.example.Tool/2.0.0/tool-aarch64.zip
EOF2
  python3 -I - "$REPO/mgt-station/services/base/deployment.template.json" "$T/svc/example/deployment.template.json" <<'EOF2'
import json, sys
d = json.load(open(sys.argv[1]))
d["components"] = {"com.ne2z.example.Tool": {"componentVersion": "{{VERSION:com.ne2z.example.Tool}}"}}
json.dump(d, open(sys.argv[2], "w"), indent=2)
EOF2
  export FLEET_SERVICES_DIR="$T/svc"
}

test_publish_stops_on_artifact_upload_failure() {
  registry_with_example
  rules <<EOF2
[
 {"match": ["describe-component"], $NF},
 {"match": ["head-object"], "stderr": "An error occurred (404) when calling the HeadObject operation: Not Found", "exit": 254},
 {"match": ["put-object"], "stderr": "upload failed: AccessDenied", "exit": 1}
]
EOF2
  run_fail "$R" publish com.ne2z.example.Tool 2.0.0
  assert_contains "$OUT" "artifact upload failed"
  assert_aws_count create-component-version 0
}

test_publish_stops_on_registration_failure() {
  registry_with_example
  rules <<EOF2
[
 {"match": ["describe-component"], $NF},
 {"match": ["head-object"], "stderr": "Not Found (404)", "exit": 254},
 {"match": ["put-object"], "stdout": ""},
 {"match": ["create-component-version"], "stderr": "InvalidParameterException", "exit": 254}
]
EOF2
  mkdir -p "$FLEET_STATE_DIR/releases/example"
  printf 'SERVICE=Example\nRELEASE=r1\nCOMPONENT=com.ne2z.example.Tool=2.0.0\n' > "$FLEET_STATE_DIR/releases/example/r1.env"
  run_fail "$R" publish-release example r1
  assert_contains "$OUT" "component registration failed for com.ne2z.example.Tool"
}

test_publish_only_the_fleets_own_components() {
  run_fail "$R" publish aws.greengrass.SecureTunneling 1.0.0
  assert_contains "$OUT" "only the fleet's own components are published"
  run_fail "$R" publish com.ne2z.example.Tool 1.0.0
  assert_contains "$OUT" "unknown component"
  # HostUpdate ships artifacts built on the workstation (the nucleus package and the change
  # sets): publishing refuses while any the recipe references is missing
  write_base_manifest b1 2.12.0
  run_fail "$R" publish-release base b1
  assert_contains "$OUT" "referenced by recipe is missing"
  assert_no_aws
}

test_publish_rerun_never_overwrites_registered_artifacts() {
  registry_with_example
  # the one artifact is already uploaded with the same content: nothing to do
  rules <<EOF2
[
 {"match": ["describe-component", "com.ne2z.example.Tool:versions:2.0.0"], "stdout": "DEPLOYABLE"},
 {"match": ["head-object"], "stdout": "$(printf x | sha256sum | cut -c1-64)"}
]
EOF2
  run_ok "$R" publish com.ne2z.example.Tool 2.0.0
  assert_aws_count put-object 0
  assert_aws_count create-component-version 0
}

# An edited artifact under an already registered version would never reach the devices: refuse.
test_publish_refuses_changed_artifact_under_a_registered_version() {
  registry_with_example
  rules <<EOF2
[
 {"match": ["describe-component", "com.ne2z.example.Tool:versions:2.0.0"], "stdout": "DEPLOYABLE"},
 {"match": ["head-object"], "stdout": "0000000000000000000000000000000000000000000000000000000000000000"}
]
EOF2
  run_fail "$R" publish com.ne2z.example.Tool 2.0.0
  assert_contains "$OUT" "already registered, but this station's"
  assert_contains "$OUT" "bump the component's version"
  assert_aws_count put-object 0
  assert_aws_count create-component-version 0
  # the same when the artifact was never uploaded
  rules <<EOF2
[
 {"match": ["describe-component", "com.ne2z.example.Tool:versions:2.0.0"], "stdout": "DEPLOYABLE"},
 {"match": ["head-object"], "stderr": "Not Found (404)", "exit": 254}
]
EOF2
  run_fail "$R" publish com.ne2z.example.Tool 2.0.0
  assert_contains "$OUT" "already registered, but this station's"
}

test_publish_refuses_different_unregistered_artifact() {
  registry_with_example
  rules <<EOF2
[
 {"match": ["describe-component"], $NF},
 {"match": ["head-object"], "stdout": "0000000000000000000000000000000000000000000000000000000000000000"}
]
EOF2
  run_fail "$R" publish com.ne2z.example.Tool 2.0.0
  assert_contains "$OUT" "exists with different content"
  assert_aws_count put-object 0
}

test_publish_checks_recipe_version_before_aws() {
  registry_with_example
  run_fail "$R" publish com.ne2z.example.Tool 9.9.9
  assert_contains "$OUT" "ComponentVersion is '2.0.0', expected '9.9.9'"
  assert_no_aws
}

test_documented_entry_points_are_executable() {
  local refs f mode missing=""
  refs="$(grep -ohE '(workstation/([0-9]+_[A-Za-z0-9_-]+|[a-z-]+|image/[a-z-]+|components/[a-z-]+|lib/policy)\.sh|mgt-station/(install\.sh|iotctl|renew-certs\.sh|ops/[a-z-]+\.sh)|edge/host-prep\.sh|tests/[a-z_]+\.(sh|py))' "$REPO/README.md" "$REPO"/docs/*.md | grep -vx workstation/env.sh | sort -u)"
  [ -n "$refs" ] || fail "no entry points found in README.md or docs/"
  # a script named without its folder, or by its old path (layout-tree lines aside)
  ! grep -nE '(^|[^/A-Za-z0-9_-])((\./)?([0-9]+_[A-Za-z0-9_-]+\.sh|setup-org\.sh|write-tokens?\.sh|build-image\.sh)|(station|ops|lib|bin|components|deployments|device|pi-setup)/)' "$REPO/README.md" "$REPO"/docs/*.md \
    | grep -vE '^[^:]+:[0-9]+:(│|├|└)' || fail "script named without its folder or by an old path (above)"
  for f in $refs; do
    [ -f "$REPO/$f" ] || { missing+=" $f(missing)"; continue; }
    mode="$(git -C "$REPO" ls-files -s -- "$f" | awk '{print $1}')"
    [ "$mode" = 100755 ] || missing+=" $f(index:${mode:-untracked})"
    [ -x "$REPO/$f" ] || missing+=" $f(not +x on disk)"
  done
  [ -z "$missing" ] || fail "not executable:$missing"
}

run_tests
