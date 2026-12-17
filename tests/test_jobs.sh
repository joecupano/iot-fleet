#!/usr/bin/env bash
# One-off device actions through AWS IoT Jobs (mgt-station/ops/device.sh =
# iotctl device; lib/jobs.sh): job naming, documents, waiting, confirmation,
# production approval for ring-wide reboots. Fake AWS only.
source "$(dirname "$0")/lib.sh"
D="$REPO/mgt-station/ops/device.sh"
THING=edge-rpi-0000abcd

device_rules() {   # device_rules <final status> [extra rules, JSON, with trailing comma]
  rules <<EOF
[
 ${2:-}
 {"match": ["describe-thing", "--query thingName"], "stdout": "$THING"},
 {"match": ["describe-thing", "attributes.enrollment"], "stdout": "active"},
 {"match": ["create-job"], "stdout": "{}"},
 {"match": ["describe-job-execution", "detailsMap"], "stdout": "{\"drift\": \"none\", \"reboot_required\": \"no\", \"boot_id\": \"b2\", \"previous_boot_id\": \"b1\", \"reason\": \"agent said no\"}"},
 {"match": ["describe-job-execution", "execution.status"], "stdout": "QUEUED", "times": 2},
 {"match": ["describe-job-execution", "execution.status"], "stdout": "$1"},
 {"match": ["cancel-job"], "stdout": "{}"},
 {"match": ["list-job-executions-for-thing"], "stdout": "iotfleet-check-$THING-20261206T120000Z\tSUCCEEDED\t1.0\n6c9d8b8e-0000\tSUCCEEDED\t1.0"},
 {"match": ["describe-job", "--job-id"], "stdout": "IN_PROGRESS\tarn:aws:iot:us-east-1:111122223333:thinggroup/Base-Canary\t3\t0\t1\t1"}
]
EOF
}
job_doc() { grep -F create-job "$FAKE_AWS_STATE/captures.idx" | tail -1 | cut -f1 | xargs -I{} cat "$FAKE_AWS_STATE/{}"; }

test_check_waits_and_prints_the_report() {
  device_rules SUCCEEDED
  run_ok "$D" check "$THING"
  assert_contains "$OUT" "drift:                 none"
  assert_contains "$OUT" "reboot_required:       no"
  assert_aws_count "create-job --job-id iotfleet-check-$THING-" 1
  assert_aws_count "--targets arn:aws:iot:us-east-1:111122223333:thing/$THING" 1
  assert_aws_count "--target-selection SNAPSHOT" 1
  assert_eq "$(job_doc)" '{"action": "check"}'
  assert_aws_count "describe-job-execution --job-id iotfleet-check-" 4     # 3 polls + details
  grep -qP "\tiotfleet-check-$THING-[0-9]{8}T[0-9]{6}Z\tcheck\t$THING\ttester$" "$FLEET_STATE_DIR/jobs/jobs.tsv" || fail "job not recorded"
}

test_failed_or_rejected_job_fails_with_the_reason() {
  device_rules REJECTED
  run_fail "$D" check "$THING"
  assert_contains "$OUT" "REJECTED agent said no"
}

test_offline_device_times_out_without_cancelling() {
  device_rules QUEUED
  run_fail "$D" check "$THING" --wait 0
  assert_contains "$OUT" "still QUEUED on $THING"
  assert_aws_count cancel-job 0
}

test_reboot_needs_confirmation_and_reports_new_boot() {
  device_rules SUCCEEDED
  run_fail "$D" reboot "$THING" </dev/null
  assert_contains "$OUT" "approval required: re-run with --confirm $THING:reboot"
  assert_aws_count create-job 0
  run_ok "$D" reboot "$THING" --confirm "$THING:reboot"
  assert_contains "$OUT" "$THING rebooted (b1 -> b2)"
  assert_eq "$(job_doc)" '{"action": "reboot"}'
}

test_ring_reboot_rolls_out_and_production_needs_approval() {
  device_rules SUCCEEDED
  run_fail "$D" reboot --ring Base-Prod --confirm Base-Prod:reboot
  assert_contains "$OUT" "needs --approve-production"
  assert_aws_count create-job 0
  run_ok "$D" reboot --ring Base-Prod --approve-production --confirm Base-Prod:reboot
  assert_aws_count "--targets arn:aws:iot:us-east-1:111122223333:thinggroup/Base-Prod" 1
  assert_aws_count '"maximumPerMinute": 10' 1
  assert_aws_count '"thresholdPercentage": 20' 1
  assert_aws_count describe-job-execution 0           # does not wait
  run_fail "$D" reboot --ring NotARing --confirm NotARing:reboot
  assert_contains "$OUT" "invalid ring"
}

test_jobs_lists_only_fleet_jobs_and_job_shows_counts() {
  device_rules SUCCEEDED
  run_ok "$D" jobs "$THING"
  assert_contains "$OUT" "iotfleet-check-$THING-20261206T120000Z"
  assert_not_contains "$OUT" "6c9d8b8e"
  run_ok "$D" job "iotfleet-reboot-Base-Canary-20261206T120000Z"
  assert_contains "$OUT" "succeeded: 3  failed: 0  queued: 1  in progress: 1"
}

test_cancel_and_input_validation() {
  device_rules SUCCEEDED
  local id="iotfleet-reboot-Base-Canary-20261206T120000Z"
  run_fail "$D" cancel "$id" </dev/null
  assert_contains "$OUT" "--confirm $id:cancel"
  run_ok "$D" cancel "$id" --confirm "$id:cancel"
  assert_aws_count "cancel-job --job-id $id" 1
  : > "$FAKE_AWS_LOG"
  run_fail "$D" cancel '6c9d8b8e-greengrass;rm' --confirm x
  assert_contains "$OUT" "invalid job id"
  run_fail "$D" check 'edge-rpi-XYZ;id'
  assert_contains "$OUT" "invalid thing name"
  assert_no_aws
}

test_not_enrolled_device_is_refused() {
  device_rules SUCCEEDED '{"match": ["describe-thing", "attributes.enrollment"], "stdout": "pending"},'
  run_fail "$D" check "$THING"
  assert_contains "$OUT" "has not completed enrollment"
  assert_aws_count create-job 0
}

# job_docs: every job document created, oldest first
job_docs() { grep -F create-job "$FAKE_AWS_STATE/captures.idx" | cut -f1 | while read -r f; do cat "$FAKE_AWS_STATE/$f"; done; }

test_diag_is_a_read_only_report() {
  device_rules SUCCEEDED
  run_ok "$D" diag "$THING"
  assert_eq "$(job_doc)" '{"action": "diag"}'
  assert_aws_count "create-job --job-id iotfleet-diag-$THING-" 1
  assert_contains "$OUT" "boot_id:"
}

test_logs_asks_for_one_allow_listed_log_and_prints_it_in_order() {
  device_rules SUCCEEDED '{"match": ["describe-job-execution", "detailsMap"], "stdout": "{\"log_2\": \"third line\", \"log_1\": \"first line\"}"},'
  run_ok "$D" logs "$THING" --unit agent --lines 20 --level warning
  assert_eq "$(job_doc)" '{"action": "logs", "unit": "agent", "lines": 20, "level": "warning"}'
  assert_contains "$OUT" $'first line\nthird line'          # log_1, then log_2: oldest first
  # no unit, a unit that is not allow-listed, or out-of-range options never reach AWS
  : > "$FAKE_AWS_LOG"
  run_fail "$D" logs "$THING"
  assert_contains "$OUT" "--unit must be one of"
  run_fail "$D" logs "$THING" --unit 'agent;id'
  run_fail "$D" logs "$THING" --unit /var/log/auth.log
  run_fail "$D" logs "$THING" --unit agent --lines 61
  assert_contains "$OUT" "--lines must be 1-60"
  run_fail "$D" logs "$THING" --unit agent --level debug
  assert_contains "$OUT" "--level must be"
  assert_aws_count create-job 0
}

# The device's sshd is off: the shell needs a job that opens a bounded window first.
tunnel_env() {
  export FAKE_LP_LOG="$T/lp.log" FAKE_SSH_LOG="$T/ssh.log" FAKE_SSH_DIR="$T/sshout" FLEET_LOCALPROXY="$REPO/tests/fakes/localproxy"
  mkdir -p "$FAKE_SSH_DIR" "$FLEET_STATE_DIR/ssh"; : > "$FAKE_LP_LOG"; : > "$FAKE_SSH_LOG"
  ssh-keygen -q -t ed25519 -N '' -C '' -f "$T/hk"
  echo "$THING $(cut -d' ' -f1,2 "$T/hk.pub")" > "$FLEET_STATE_DIR/ssh/known_hosts"
  : > "$FLEET_STATE_DIR/ssh/id_ed25519"
}
TUNNEL_ID=0b1c2d3e-0000-4000-8000-000000000009
tunnel_rules() {   # tunnel_rules <final job status>
  device_rules "$1" '{"match": ["open-tunnel"], "stdout": "'$TUNNEL_ID'\ttoken-value"},
 {"match": ["close-tunnel"], "stdout": ""},
 {"match": ["describe-job-execution", "detailsMap"], "stdout": "{\"ssh_until\": \"2026-12-17T12:00:00Z\", \"ssh\": \"on\"}"},'
}
T_LN() { grep -n -- "$1" "$FAKE_AWS_LOG" | head -1 | cut -d: -f1; }

test_tunnel_ssh_enables_sshd_first_and_ends_the_window_after() {
  tunnel_env; tunnel_rules SUCCEEDED
  run_fail "$REPO/mgt-station/ops/tunnel.sh" ssh "$THING" --minutes 15 </dev/null
  assert_contains "$OUT" "approval required: re-run with --confirm $THING:ssh"
  assert_aws_count create-job 0
  run_ok "$REPO/mgt-station/ops/tunnel.sh" ssh "$THING" --minutes 15 --confirm "$THING:ssh" </dev/null
  assert_contains "$OUT" "sshd on $THING is on until 2026-12-17T12:00:00Z"
  assert_eq "$(job_docs | head -1)" '{"action": "ssh-enable", "minutes": 15}'
  assert_eq "$(job_docs | tail -1)" '{"action": "ssh-disable"}'
  assert_aws_count "create-job --job-id iotfleet-ssh-enable-$THING-" 1
  assert_aws_count "create-job --job-id iotfleet-ssh-disable-$THING-" 1
  assert_aws_count "maxLifetimeTimeoutMinutes=15" 1
  # order: sshd on, then the tunnel, then the tunnel closes, then sshd off
  local en tun cl dis
  en="$(T_LN 'create-job --job-id iotfleet-ssh-enable')"; tun="$(T_LN 'open-tunnel')"
  cl="$(T_LN 'close-tunnel')"; dis="$(T_LN 'create-job --job-id iotfleet-ssh-disable')"
  [ "$en" -lt "$tun" ] && [ "$tun" -lt "$cl" ] && [ "$cl" -lt "$dis" ] || fail "wrong order: enable=$en open=$tun close=$cl disable=$dis"
  grep -q "iot-admin@127.0.0.1" "$FAKE_SSH_LOG" || fail "no ssh session"
}

test_tunnel_ssh_opens_nothing_when_sshd_cannot_be_enabled() {
  tunnel_env; tunnel_rules REJECTED
  run_fail "$REPO/mgt-station/ops/tunnel.sh" ssh "$THING" --confirm "$THING:ssh"
  assert_contains "$OUT" "sshd was not enabled on $THING; no tunnel opened"
  assert_aws_count open-tunnel 0
  assert_aws_count "create-job --job-id iotfleet-ssh-disable" 0
  [ ! -s "$FAKE_SSH_LOG" ] || fail "ssh ran without a window"
}

test_tunnel_ssh_checks_its_inputs_before_touching_the_device() {
  tunnel_env; tunnel_rules SUCCEEDED
  for m in 0 121 abc ''; do
    run_fail "$REPO/mgt-station/ops/tunnel.sh" ssh "$THING" --minutes "$m" --confirm "$THING:ssh"
    assert_contains "$OUT" "--minutes must be 1-120"
  done
  rm -f "$FLEET_STATE_DIR/ssh/known_hosts"
  run_fail "$REPO/mgt-station/ops/tunnel.sh" ssh "$THING" --confirm "$THING:ssh"
  assert_contains "$OUT" "no pinned SSH host key"
  FLEET_LOCALPROXY=/nonexistent/localproxy run_fail "$REPO/mgt-station/ops/tunnel.sh" ssh "$THING" --confirm "$THING:ssh"
  assert_aws_count create-job 0
  assert_aws_count open-tunnel 0
}

test_iotctl_dispatches_device() {
  grep -qE '^\s*device\)\s+run ops device' "$REPO/mgt-station/iotctl" || fail "iotctl does not dispatch 'device'"
}

run_tests
