#!/usr/bin/env bash
# Service registry (mgt-station/services/<svc>/service.conf): validation rules,
# ring resolution, and how a second service flows into rings and policies.
source "$(dirname "$0")/lib.sh"
F() { python3 -I "$REPO/mgt-station/lib/stationfleet.py" "$@"; }

# a copy of the real registry, plus a synthetic "Example" service with one component (a fixture: the shipped registry has only Base)
registry_with_example() {
  cp -r "$REPO/mgt-station/services" "$T/svc"
  mkdir -p "$T/svc/example/components/com.ne2z.example.Decoder"
  cat > "$T/svc/example/service.conf" <<'EOF'
SERVICE=Example
DESCRIPTION=ADS-B decoder (1090 MHz)
COMPONENT_PREFIX=com.ne2z.example.
COMPONENTS=com.ne2z.example.Decoder
EOF
  printf 'ComponentName: com.ne2z.example.Decoder\nComponentVersion: "1.0.0"\n' > "$T/svc/example/components/com.ne2z.example.Decoder/recipe.yaml"
  python3 -I - "$REPO/mgt-station/services/base/deployment.template.json" "$T/svc/example/deployment.template.json" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
d["components"] = {"com.ne2z.example.Decoder": {"componentVersion": "{{VERSION:com.ne2z.example.Decoder}}"}}
json.dump(d, open(sys.argv[2], "w"), indent=2)
EOF
  export FLEET_SERVICES_DIR="$T/svc"
}

test_real_registry_is_valid() {
  run_ok F services
  assert_contains "$OUT" $'base\tBase\t'
  assert_eq "$(wc -l <<<"$OUT")" 1       # the baseline ships only Base
  run_ok F rings
  assert_eq "$(tr '\n' ' ' <<<"$OUT")" "Base-Canary Base-Prod "
}

test_rings_resolve_to_their_service() {
  run_ok F ring-info Base-Prod
  assert_contains "$OUT" "SERVICE_DIR=base"; assert_contains "$OUT" "STAGE=Prod"
  for r in Base-Ring0 base-Canary Base-canary Example-Canary Base-Staging ""; do
    run_fail F ring-info "$r"
  done
  run_ok F service-info Base; assert_contains "$OUT" "CANARY_RING=Base-Canary"
  run_ok F service-info base
  run_fail F service-info example
}

test_a_new_service_brings_its_rings() {
  registry_with_example
  run_ok F rings
  assert_contains "$OUT" "Example-Canary"; assert_contains "$OUT" "Example-Prod"
  run_ok F component-service com.ne2z.example.Decoder; assert_eq "$OUT" example
  # the new service's releases render to its own rings only
  mkdir -p "$FLEET_STATE_DIR/releases/example"
  printf 'SERVICE=Example\nRELEASE=a1\nCOMPONENT=com.ne2z.example.Decoder=1.0.0\n' > "$FLEET_STATE_DIR/releases/example/a1.env"
  run_ok "$REPO/mgt-station/ops/release.sh" render Example-Canary a1
  assert_contains "$OUT" '"com.ne2z.example.Decoder"'
  assert_not_contains "$OUT" "aws.greengrass.SecureTunneling"
  assert_no_aws
}

# break_registry <sed expression> <file under svc/>: expect the registry to be refused
refused() {
  local file="$1" expr="$2" want="$3"
  rm -rf "$T/svc"; registry_with_example
  if [ -n "$expr" ]; then sed -i "$expr" "$T/svc/$file"; fi
  run_fail F services
  assert_contains "$OUT" "$want"
}

test_registry_rules_are_enforced() {
  refused example/service.conf 's/^COMPONENT_PREFIX=.*/COMPONENT_PREFIX=com.ne2z./' "overlaps"
  refused example/service.conf 's/^COMPONENTS=.*/COMPONENTS=com.ne2z.example.Decoder com.ne2z.other.Receiver/' "outside COMPONENT_PREFIX"
  refused example/service.conf 's/^COMPONENTS=.*/COMPONENTS=com.ne2z.example.Decoder aws.greengrass.SecureTunneling/' "outside COMPONENT_PREFIX"
  refused example/service.conf 's/^COMPONENTS=.*/COMPONENTS=com.ne2z.example.Missing/' "has no components/com.ne2z.example.Missing/recipe.yaml"
  refused example/service.conf 's/^COMPONENT_PREFIX=.*/COMPONENT_PREFIX=org.example.example./' "COMPONENT_PREFIX must look like com.ne2z."
  refused example/service.conf 's/^SERVICE=.*/SERVICE=Radar/' "SERVICE must be example"
  refused example/service.conf '$a CONFIG_GAIN=[0-9]+' "must be an anchored regex"
  refused example/service.conf '$a CONFIG_GAIN=^([0-9]+$' "not a valid regex"
  refused example/service.conf '$a EXTRA=1' "unknown key EXTRA"
  refused base/service.conf 's/^COMPONENTS=.*/COMPONENTS=aws.greengrass.SecureTunneling com.ne2z.other.Receiver/' "Base deploys AWS-provided"
  refused base/service.conf 's/^COMPONENT_PREFIX=.*/COMPONENT_PREFIX=com.ne2z.base./' "the Base service's COMPONENT_PREFIX is com.ne2z.platform."
  rm -rf "$T/svc"; registry_with_example; rm "$T/svc/example/deployment.template.json"
  run_fail F services; assert_contains "$OUT" "deployment.template.json is missing"
  rm -rf "$T/svc"; registry_with_example; rm -r "$T/svc/base"
  run_fail F services; assert_contains "$OUT" "the base/ service (platform components) is missing"
}

test_template_must_match_the_release() {
  registry_with_example
  mkdir -p "$FLEET_STATE_DIR/releases/example"
  printf 'SERVICE=Example\nRELEASE=a1\nCOMPONENT=com.ne2z.example.Decoder=1.0.0\n' > "$FLEET_STATE_DIR/releases/example/a1.env"
  # a template that deploys a component the release does not pin
  python3 -I - "$T/svc/example/deployment.template.json" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1])); d["components"]["aws.greengrass.SecureTunneling"] = {"componentVersion": "2.0.0"}
json.dump(d, open(sys.argv[1], "w"))
EOF
  run_fail "$REPO/mgt-station/ops/release.sh" render Example-Canary a1
  assert_contains "$OUT" "the release pins"
  assert_no_aws
}

run_tests
