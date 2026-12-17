#!/usr/bin/env bash
# Ring membership of enrolled devices (mgt-station/ops/rings.sh = iotctl rings):
# exactly one base ring and one service always, production needs approval, no removal.
source "$(dirname "$0")/lib.sh"
R="$REPO/mgt-station/ops/rings.sh"
THING=edge-nuc-0000abcd

rings_rules() {  # rings_rules <groups, tab separated> [enrollment]
  rules <<EOF2
[
 {"match": ["describe-thing", "--query thingName"], "stdout": "$THING"},
 {"match": ["describe-thing", "attributes.enrollment"], "stdout": "${2:-active}"},
 {"match": ["describe-thing", "attributes.platform"], "stdout": "nuc"},
 {"match": ["describe-thing", "attributes.arch"], "stdout": "x86_64"},
 {"match": ["list-thing-groups-for-thing"], "stdout": "$1"},
 {"match": ["add-thing-to-thing-group"], "stdout": ""},
 {"match": ["remove-thing-from-thing-group"], "stdout": ""}
]
EOF2
}
audit() { cat "$FLEET_STATE_DIR/enrollments/$THING/rings.tsv"; }

test_show_lists_the_base_ring_read_only() {
  rings_rules 'Base-Canary'
  run_ok "$R" show "$THING"
  assert_contains "$OUT" "thing:    $THING (nuc, x86_64)"
  assert_contains "$OUT" "base:     Base-Canary"
  assert_no_mutation
}

# A device runs exactly one service: its service ring moves between stages, or to another service.
test_a_service_ring_moves_between_stages_and_services_with_confirmation() {
  registry_with_example; add_service other Other
  rings_rules 'Base-Canary\tExample-Canary'
  run_ok "$R" show "$THING"
  assert_contains "$OUT" "service:  Example-Canary"
  # the same service, another stage
  run_fail "$R" add "$THING" Example-Prod --confirm "$THING:service:Example-Prod"
  assert_contains "$OUT" "needs --approve-production"
  run_fail "$R" add "$THING" Example-Canary --confirm "$THING:service:Example-Canary"
  assert_contains "$OUT" "already in Example-Canary"
  assert_no_mutation
  run_ok "$R" add "$THING" Example-Prod --approve-production --confirm "$THING:service:Example-Prod"
  assert_not_contains "$OUT" "changes the service"
  assert_aws_count "add-thing-to-thing-group --thing-group-name Example-Prod" 1
  assert_aws_count "remove-thing-from-thing-group --thing-group-name Example-Canary" 1
  # a different service: said so, and confirmed with the service token
  run_fail "$R" add "$THING" Other-Canary --confirm "$THING:add:Other-Canary"
  assert_contains "$OUT" "This changes the service $THING runs: example to other"
  assert_contains "$OUT" "does not match '$THING:service:Other-Canary'"
  run_ok "$R" add "$THING" Other-Canary --confirm "$THING:service:Other-Canary"
  assert_aws_count "add-thing-to-thing-group --thing-group-name Other-Canary" 1
  assert_aws_count "remove-thing-from-thing-group --thing-group-name Example-Canary" 2
  assert_contains "$(audit)" $'\tservice\tOther-Canary\tExample-Canary\ttester'
  # base ring moves leave the service alone
  run_ok "$R" add "$THING" Base-Prod --approve-production --confirm "$THING:add:Base-Prod"
  assert_aws_count "remove-thing-from-thing-group --thing-group-name Example-Canary" 2
}

test_a_device_with_no_service_gets_its_first_and_never_two() {
  registry_with_example
  rings_rules 'Base-Canary'
  run_ok "$R" show "$THING"
  assert_contains "$OUT" "service:  none"
  run_ok "$R" add "$THING" Example-Canary --confirm "$THING:service:Example-Canary"
  assert_contains "$OUT" "its first service"
  assert_aws_count "add-thing-to-thing-group --thing-group-name Example-Canary" 1
  assert_aws_count remove-thing-from-thing-group 0
  rings_rules 'Base-Canary\tExample-Canary\tExample-Prod'
  run_fail "$R" show "$THING"
  assert_contains "$OUT" "is in two service rings"
}

test_a_device_without_exactly_one_base_ring_is_refused() {
  rings_rules ''
  run_fail "$R" show "$THING"
  assert_contains "$OUT" "is in no base ring"
  rings_rules 'Base-Canary\tBase-Prod'
  run_fail "$R" add "$THING" Base-Prod --approve-production --confirm "$THING:add:Base-Prod"
  assert_contains "$OUT" "is in two base rings"
  assert_no_mutation
}

test_production_needs_approval_and_the_move_is_audited() {
  rings_rules 'Base-Canary'
  run_fail "$R" add "$THING" Base-Prod --confirm "$THING:add:Base-Prod"
  assert_contains "$OUT" "needs --approve-production"
  assert_no_mutation
  run_fail "$R" add "$THING" Base-Prod --approve-production </dev/null
  assert_contains "$OUT" "approval required: re-run with --confirm $THING:add:Base-Prod"
  assert_no_mutation
  run_ok "$R" add "$THING" Base-Prod --approve-production --confirm "$THING:add:Base-Prod"
  assert_contains "$OUT" "leaving Base-Canary"
  # add first, then leave: the device is never without a base ring
  local add rm
  add="$(grep -n 'add-thing-to-thing-group --thing-group-name Base-Prod' "$FAKE_AWS_LOG" | cut -d: -f1)"
  rm="$(grep -n 'remove-thing-from-thing-group --thing-group-name Base-Canary' "$FAKE_AWS_LOG" | cut -d: -f1)"
  [ "$add" -lt "$rm" ] || fail "must add before removing"
  assert_contains "$(audit)" $'\tadd\tBase-Prod\tBase-Canary\ttester'
}

test_base_ring_moves_back_to_canary() {
  rings_rules 'Base-Prod'
  run_ok "$R" add "$THING" Base-Canary --confirm "$THING:add:Base-Canary"
  assert_aws_count "add-thing-to-thing-group --thing-group-name Base-Canary" 1
  assert_aws_count "remove-thing-from-thing-group --thing-group-name Base-Prod" 1
}

test_there_is_no_remove() {
  rings_rules 'Base-Canary'
  run_fail "$R" remove "$THING" Base-Canary --confirm "$THING:remove:Base-Canary"
  assert_no_aws
}

test_refusals() {
  rings_rules 'Base-Canary'
  run_fail "$R" add "$THING" Base-Canary --confirm "$THING:add:Base-Canary"
  assert_contains "$OUT" "already in Base-Canary"
  run_fail "$R" add "$THING" Other-Canary --confirm x
  assert_contains "$OUT" "invalid ring"
  run_fail "$R" add edge-rpi-XYZ Base-Canary --confirm x
  assert_contains "$OUT" "invalid thing name"
  assert_no_mutation
  # not yet enrolled: membership is set by iotctl enroll approve
  rings_rules 'Base-Canary' pending
  run_fail "$R" add "$THING" Base-Prod --approve-production --confirm "$THING:add:Base-Prod"
  assert_contains "$OUT" "has not completed enrollment"
  # a device in a group outside the base rings is not touched
  rings_rules 'Base-Canary\tLegacyGroup'
  run_fail "$R" add "$THING" Base-Prod --approve-production --confirm "$THING:add:Base-Prod"
  assert_contains "$OUT" "is not a base ring or a registered service's ring"
  assert_no_mutation
  assert_no_file "$FLEET_STATE_DIR/enrollments/$THING/rings.tsv"
}

test_iotctl_dispatches_rings() {
  grep -qE '^\s*rings\)\s+run ops rings' "$REPO/mgt-station/iotctl" || fail "iotctl does not dispatch 'rings'"
  grep -q 'iotctl rings show' "$REPO/mgt-station/iotctl" || fail "iotctl usage lacks rings"
}

run_tests
