#!/usr/bin/env bash
# Steps 2 to 7 of the AWS setup under the separation of duties: the offline env script,
# the read-only verifier of what the account administrator built in the console, and the
# IoT administrator's own scripts (role alias, device policy, rings). Fake AWS CLI.
source "$(dirname "$0")/lib.sh"
V="$REPO/workstation/4_verify_console-setup.sh"
P() { echo "$FLEET_STATE_DIR/build/policies"; }
TOPIC=arn:aws:sns:us-east-1:111122223333:iot-fleet-access-alerts

# Console state that matches the rendered policies. $1: extra rules placed first.
console_rules() {
  local p; p="$(P)"
  rules <<EOF2
[ $1
  {"match": ["sts get-caller-identity"], "stdout": "111122223333"},
  {"match": ["iam get-role --role-name GreengrassV2TokenExchangeRole --query"], "stdout_file": "$p/tes-trust.json"},
  {"match": ["iam get-role-policy --role-name GreengrassV2TokenExchangeRole"], "stdout_file": "$p/tes.json"},
  {"match": ["iam list-role-policies"], "stdout": "1"},
  {"match": ["s3api head-bucket"], "stdout": ""},
  {"match": ["s3api get-public-access-block"], "stdout": "True\tTrue\tTrue\tTrue"},
  {"match": ["s3api get-bucket-encryption"], "stdout": "AES256"},
  {"match": ["s3api get-bucket-versioning"], "stdout": "Enabled"},
  {"match": ["s3api get-bucket-policy"], "stdout_file": "$p/art-bucket.json"},
  {"match": ["events describe-rule", "iot-fleet-access-elevated-session", "EventPattern"], "stdout_file": "$p/alerts/fleet/elevated-session.json"},
  {"match": ["events describe-rule", "iot-fleet-access-root", "EventPattern"], "stdout_file": "$p/alerts/fleet/root.json"},
  {"match": ["events describe-rule", "--query State"], "stdout": "ENABLED"},
  {"match": ["sns get-topic-attributes"], "stdout_file": "$p/alert-topic-fleet-us-east-1.json"},
  {"match": ["sns list-subscriptions-by-topic"], "stdout": "alerts@example.com"},
  {"match": ["cloudtrail describe-trails"], "stdout": "arn:aws:cloudtrail:us-east-1:999988887777:trail/iot-fleet-org-trail\tTrue"},
  {"match": ["cloudtrail get-trail-status"], "stdout": "True"}
]
EOF2
}

# the verifier renders first, so the files the rules point at exist before the first AWS call
prep() { run_ok "$REPO/workstation/lib/policy.sh" render --out "$(P)" >/dev/null; }

test_matching_console_setup_passes_and_changes_nothing() {
  prep; console_rules ""
  run_ok "$V"
  assert_contains "$OUT" "the console setup matches this checkout"
  assert_contains "$OUT" "not checked yet: needs the management station"
  assert_not_contains "$OUT" "FAIL"
  # read-only: every call is a get, list, describe or head
  local writes; writes="$(aws_calls | sed -E 's/^--region [a-z0-9-]+ //' | grep -vE '^(sts get-caller-identity|iam (get|list)-|s3api (head|get)-|events describe-rule|sns (get|list)-|cloudtrail (describe|get)-)' || true)"
  [ -z "$writes" ] || fail "the verifier made a call that is not a read: $writes"
}

test_a_changed_policy_is_reported() {
  prep
  echo '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":"s3:*","Resource":"*"}]}' > "$T/loose.json"
  console_rules "{\"match\": [\"iam get-role-policy --role-name GreengrassV2TokenExchangeRole\"], \"stdout_file\": \"$T/loose.json\"},"
  run_fail "$V"
  assert_contains "$OUT" "FAIL  GreengrassV2TokenExchangeRole inline policy IoTFleetTESScoped differs"
  assert_contains "$OUT" "the account administrator fixes the items marked FAIL"
}

test_missing_bucket_role_and_trail_are_reported() {
  prep
  console_rules '{"match": ["iam get-role --role-name GreengrassV2TokenExchangeRole --query"], "exit": 254, "stderr": "NoSuchEntity"},
  {"match": ["s3api head-bucket"], "exit": 254, "stderr": "Not Found"},
  {"match": ["cloudtrail describe-trails"], "stdout": ""},'
  run_fail "$V"
  assert_contains "$OUT" "FAIL  role GreengrassV2TokenExchangeRole does not exist"
  assert_contains "$OUT" "FAIL  bucket iot-fleet-artifacts-111122223333 does not exist"
  assert_contains "$OUT" "FAIL  no organization trail is logging"
}

test_a_loose_bucket_or_unconfirmed_alerts_are_reported() {
  prep
  console_rules '{"match": ["s3api get-public-access-block"], "stdout": "True\tTrue\tFalse\tTrue"},
  {"match": ["s3api get-bucket-versioning"], "stdout": "None"},
  {"match": ["sns list-subscriptions-by-topic"], "stdout": "None"},
  {"match": ["events describe-rule", "iot-fleet-access-root", "--query State"], "stdout": "DISABLED"},'
  run_fail "$V"
  assert_contains "$OUT" "FAIL  public access is not fully blocked"
  assert_contains "$OUT" "FAIL  versioning is not enabled"
  assert_contains "$OUT" "no confirmed subscription"
  assert_contains "$OUT" "rule iot-fleet-access-root is disabled"
}

test_the_wrong_account_stops_before_any_check() {
  prep; console_rules '{"match": ["sts get-caller-identity"], "stdout": "999988887777"},'
  run_fail "$V"
  assert_contains "$OUT" "not the fleet account 111122223333"
}

test_station_role_is_checked_only_with_the_station_option() {
  prep
  console_rules '{"match": ["iam get-role --role-name IoTFleetStationRole --query"], "exit": 254, "stderr": "NoSuchEntity"},
  {"match": ["rolesanywhere list-trust-anchors"], "stdout": "None"},'
  run_ok "$V"
  assert_aws_count "IoTFleetStationRole" 0
  run_fail "$V" --station
  assert_contains "$OUT" "FAIL  role IoTFleetStationRole does not exist"
}

test_station_role_trust_may_be_roles_anywhere_or_ec2() {
  local anchor=arn:aws:rolesanywhere:us-east-1:111122223333:trust-anchor/00000000-0000-4000-8000-000000000001
  run_ok "$REPO/workstation/lib/policy.sh" render --out "$(P)" --trust-anchor-arn "$anchor" >/dev/null
  local p; p="$(P)"
  console_rules "{\"match\": [\"iam get-role --role-name IoTFleetStationRole --query\"], \"stdout_file\": \"$p/station-trust-rolesanywhere.json\"},
  {\"match\": [\"iam get-role-policy --role-name IoTFleetStationRole\"], \"stdout_file\": \"$p/station.json\"},
  {\"match\": [\"rolesanywhere list-trust-anchors\"], \"stdout\": \"$anchor\"},
  {\"match\": [\"rolesanywhere get-trust-anchor\"], \"stdout\": \"True\"},
  {\"match\": [\"rolesanywhere list-profiles\"], \"stdout\": \"arn:aws:rolesanywhere:us-east-1:111122223333:profile/p\"},"
  run_ok "$V" --station
  assert_contains "$OUT" "ok    IoTFleetStationRole trust policy (station-trust-rolesanywhere.json)"
  assert_contains "$OUT" "Roles Anywhere trust anchor $anchor is enabled"
}

# ---- Step 2: offline
test_env_script_needs_no_aws_and_renders_the_console_policies() {
  mkdir -p "$T/ws"; cp -r "$REPO/workstation" "$REPO/shared" "$T/ws/"; mkdir -p "$T/ws/mgt-station"; cp -r "$REPO/mgt-station/services" "$T/ws/mgt-station/"
  unset FLEET_ENV_FILE FLEET_STATE_DIR
  run_fail "$T/ws/workstation/2_create_folder-n-environment.sh"
  assert_contains "$OUT" "--account <12-digit fleet account id> is required"
  run_fail "$T/ws/workstation/2_create_folder-n-environment.sh" --account 12345
  run_ok "$T/ws/workstation/2_create_folder-n-environment.sh" --account 111122223333 --region eu-west-1
  assert_contains "$OUT" "Account: 111122223333  Region: eu-west-1"
  grep -q 'ACCOUNT_ID:-111122223333' "$T/ws/workstation/env.sh" || fail "account not in env.sh"
  local f; for f in access-readonly access-breakglass access-iotadmin fleet-scp station station-trust-ec2 tes tes-trust art-bucket thing \
                    alert-topic-fleet-eu-west-1 alert-topic-fleet-us-east-1 alerts/fleet/root alerts/fleet/elevated-session; do
    assert_file "$T/ws/workstation/build/policies/$f.json"
  done
  assert_no_aws
  # an existing env.sh is kept
  run_ok "$T/ws/workstation/2_create_folder-n-environment.sh"
  assert_contains "$OUT" "leaving it unchanged"
}

test_render_adds_organization_documents_only_when_given() {
  run_ok "$REPO/workstation/lib/policy.sh" render --out "$T/p"
  assert_no_file "$T/p/org-trail-bucket.json"; assert_no_file "$T/p/station-trust-rolesanywhere.json"
  run_fail "$REPO/workstation/lib/policy.sh" render --out "$T/p" --org-id o-abcdefghij
  assert_contains "$OUT" "go together"
  run_ok "$REPO/workstation/lib/policy.sh" render --out "$T/p" --org-id o-abcdefghij --management-account 999988887777 --idc-region eu-west-1
  assert_file "$T/p/org-trail-bucket.json"; assert_file "$T/p/alerts/org/identity-center.json"; assert_file "$T/p/alert-topic-org-eu-west-1.json"
  grep -q '"arn:aws:s3:::iot-fleet-org-cloudtrail-999988887777/AWSLogs/o-abcdefghij/\*"' "$T/p/org-trail-bucket.json" || fail "org bucket"
  grep -q 'arn:aws:iam::999988887777:root' "$T/p/alert-topic-org-eu-west-1.json" || fail "topic in the management account"
  grep -q 'arn:aws:iam::999988887777:role' "$T/p/alerts/org/elevated-session.json" || fail "alert pattern for the management account"
}

# ---- Steps 5 to 7: the IoT administrator's scripts make no IAM change
test_role_alias_script_creates_only_the_alias() {
  rules <<'EOF2'
[ {"match": ["iot describe-role-alias"], "exit": 254, "stderr": "ResourceNotFoundException"},
  {"match": ["iot create-role-alias"], "stdout": "{}"} ]
EOF2
  run_ok "$REPO/workstation/5_create_role-alias.sh"
  assert_aws_count "iot create-role-alias --role-alias GreengrassV2TokenExchangeRoleAlias --role-arn arn:aws:iam::111122223333:role/GreengrassV2TokenExchangeRole" 1
  assert_aws_count "iam " 0
  : > "$FAKE_AWS_LOG"
  rules <<'EOF2'
[ {"match": ["iot describe-role-alias"], "stdout": "{}"} ]
EOF2
  run_ok "$REPO/workstation/5_create_role-alias.sh"
  assert_aws_count "create-role-alias" 0
}

test_no_workstation_script_changes_iam_organizations_or_identity_center() {
  local f bad=""
  for f in "$REPO"/workstation/[0-9]_*.sh; do
    case "$f" in */1_*|*/3_*) continue ;; esac   # 3_ only signs in
    ! grep -nE 'aws( --[a-z-]+ [^ ]+)* (iam (create|put|update|attach|delete|add|remove)|organizations|sso-admin|identitystore|s3api (create|put|delete)|rolesanywhere (create|update|delete)|cloudtrail (create|start|stop|update|delete)|sns (create|set|subscribe)|events put)' "$f" >/dev/null || bad+=" ${f##*/}"
  done
  [ -z "$bad" ] || fail "an IoT administrator script makes an account-administrator change:$bad"
}

run_tests
