#!/usr/bin/env bash
# The simple lab's AWS setup, one account and one person: the offline env script, the
# sign-in script, the script that creates the fleet's and the station's AWS resources,
# the IoT setup scripts, and the lab teardown. Fake AWS CLI.
source "$(dirname "$0")/lib.sh"
C="$REPO/workstation/4_create_aws-resources.sh"
D="$REPO/workstation/teardown-aws.sh"
P() { echo "$FLEET_STATE_DIR/build/policies"; }
ANCHOR=arn:aws:rolesanywhere:us-east-1:111122223333:trust-anchor/00000000-0000-4000-8000-000000000001
PROFILE=arn:aws:rolesanywhere:us-east-1:111122223333:profile/00000000-0000-4000-8000-000000000002

# A CA certificate like the one install.sh makes for Roles Anywhere: make_ca <file> [CN]
make_ca() {
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj "/CN=${2:-test RA CA}" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -keyout "$1.key" -out "$1" 2>/dev/null
}
# captured <file:// path suffix>: the payload the fake AWS captured for that file
captured() { local c; c="$(grep -F -- "$1" "$FAKE_AWS_STATE/captures.idx" | tail -1 | cut -f1)"; cat "$FAKE_AWS_STATE/$c"; }

# A fresh account: nothing exists. $1: extra rules placed first.
fresh_rules() {
  rules <<EOF2
[ $1
  {"match": ["sts get-caller-identity"], "stdout": "111122223333"},
  {"match": ["iam get-role "], "exit": 254, "stderr": "NoSuchEntity"},
  {"match": ["iam create-role"], "stdout": "{}"},
  {"match": ["iam put-role-policy"], "stdout": ""},
  {"match": ["iam list-role-policies --role-name GreengrassV2TokenExchangeRole"], "stdout": "IoTFleetTESScoped"},
  {"match": ["iam list-role-policies --role-name IoTFleetStationRole"], "stdout": "IoTFleetStation"},
  {"match": ["iam list-attached-role-policies"], "stdout": ""},
  {"match": ["s3api head-bucket"], "exit": 254, "stderr": "Not Found"},
  {"match": ["s3api create-bucket"], "stdout": "{}"},
  {"match": ["s3api put-"], "stdout": ""}
]
EOF2
}

# ---- Step 2.3: offline
test_env_script_needs_no_aws_and_renders_the_policies() {
  mkdir -p "$T/ws"; cp -r "$REPO/workstation" "$REPO/shared" "$T/ws/"; mkdir -p "$T/ws/mgt-station"; cp -r "$REPO/mgt-station/services" "$T/ws/mgt-station/"
  unset FLEET_ENV_FILE FLEET_STATE_DIR
  run_fail "$T/ws/workstation/2_create_folder-n-environment.sh"
  assert_contains "$OUT" "--account <12-digit lab account id> is required"
  run_fail "$T/ws/workstation/2_create_folder-n-environment.sh" --account 12345
  run_ok "$T/ws/workstation/2_create_folder-n-environment.sh" --account 111122223333 --region eu-west-1
  assert_contains "$OUT" "Account: 111122223333  Region: eu-west-1"
  grep -q 'ACCOUNT_ID:-111122223333' "$T/ws/workstation/env.sh" || fail "account not in env.sh"
  local f; for f in station station-trust-ec2 tes tes-trust art-bucket thing; do
    assert_file "$T/ws/workstation/build/policies/$f.json"
  done
  # the multi-account documents are gone from this branch
  for f in fleet-scp access-iotadmin access-readonly access-breakglass; do assert_no_file "$T/ws/workstation/build/policies/$f.json"; done
  assert_no_aws
  run_ok "$T/ws/workstation/2_create_folder-n-environment.sh"
  assert_contains "$OUT" "leaving it unchanged"
}

test_render_adds_the_roles_anywhere_trust_only_when_given() {
  run_ok "$REPO/workstation/lib/policy.sh" render --out "$T/p"
  assert_no_file "$T/p/station-trust-rolesanywhere.json"
  run_ok "$REPO/workstation/lib/policy.sh" render --out "$T/p" --trust-anchor-arn "$ANCHOR"
  grep -q "\"$ANCHOR\"" "$T/p/station-trust-rolesanywhere.json" || fail "trust not bound to the anchor"
  run_fail "$REPO/workstation/lib/policy.sh" render --out "$T/p" --org-id o-abcdefghij
}

# ---- Step 2.4: sign-in
signin_rules() {   # signin_rules <cli version> <caller arn>
  rules <<EOF2
[ {"match": ["--version"], "stdout": "aws-cli/$1 Python/3.13.7 Linux/6.8 exe/x86_64.ubuntu.24"},
  {"match": ["configure get region"], "stdout": ""},
  {"match": ["configure set"], "stdout": ""},
  {"match": ["login --profile fleet"], "stdout": ""},
  {"match": ["sts get-caller-identity"], "stdout": "$2"} ]
EOF2
}

test_signin_uses_aws_login_and_never_access_keys() {
  signin_rules 2.32.4 arn:aws:iam::111122223333:user/lab
  run_ok "$REPO/workstation/3_configure_credentials.sh" --remote
  assert_aws_count "login --profile fleet --remote" 1
  assert_aws_count "configure set region us-east-1 --profile fleet" 1
  assert_contains "$OUT" "Signed in as arn:aws:iam::111122223333:user/lab"
  assert_aws_count "configure sso" 0; assert_aws_count "aws_access_key_id" 0; assert_aws_count "create-access-key" 0
}

test_signin_refuses_an_old_cli_and_the_root_user() {
  signin_rules 2.31.9 arn:aws:iam::111122223333:user/lab
  run_fail "$REPO/workstation/3_configure_credentials.sh"
  assert_contains "$OUT" "too old for 'aws login'"
  assert_aws_count "login --profile" 0
  : > "$FAKE_AWS_LOG"
  signin_rules 2.40.0 arn:aws:iam::111122223333:root
  run_fail "$REPO/workstation/3_configure_credentials.sh"
  assert_contains "$OUT" "signed in as the root user"
}

# ---- Step 2.5: device role and bucket
test_create_makes_the_device_role_and_a_locked_down_bucket() {
  fresh_rules ""
  run_ok "$C"
  assert_aws_count "iam create-role --role-name GreengrassV2TokenExchangeRole" 1
  assert_aws_count "iam put-role-policy --role-name GreengrassV2TokenExchangeRole --policy-name IoTFleetTESScoped" 1
  # what was applied is exactly what policy.sh renders
  captured "tes-trust.json" > "$T/applied-trust.json"; captured "/tes.json" > "$T/applied-tes.json"
  cmp -s "$T/applied-trust.json" "$(P)/tes-trust.json" || fail "trust policy differs from the rendered one"
  cmp -s "$T/applied-tes.json" "$(P)/tes.json" || fail "inline policy differs from the rendered one"
  assert_aws_count "s3api create-bucket --bucket iot-fleet-artifacts-111122223333" 1
  assert_aws_count "create-bucket-configuration" 0      # us-east-1 takes no location constraint
  assert_aws_count "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true" 1
  assert_aws_count '"SSEAlgorithm":"AES256"' 1
  assert_aws_count "put-bucket-versioning --bucket iot-fleet-artifacts-111122223333 --versioning-configuration Status=Enabled" 1
  assert_aws_count "put-bucket-policy" 1
  captured "art-bucket.json" > "$T/applied-bucket.json"
  cmp -s "$T/applied-bucket.json" "$(P)/art-bucket.json" || fail "bucket policy differs from the rendered one"
  assert_aws_count "IoTFleetStationRole" 0
}

test_create_brings_existing_resources_back_in_line() {
  fresh_rules '{"match": ["iam get-role --role-name GreengrassV2TokenExchangeRole"], "stdout": "{}"},
  {"match": ["iam update-assume-role-policy"], "stdout": ""},
  {"match": ["iam list-role-policies --role-name GreengrassV2TokenExchangeRole"], "stdout": "IoTFleetTESScoped\tHandMade"},
  {"match": ["iam delete-role-policy"], "stdout": ""},
  {"match": ["iam list-attached-role-policies"], "stdout": "arn:aws:iam::aws:policy/AdministratorAccess"},
  {"match": ["iam detach-role-policy"], "stdout": ""},
  {"match": ["s3api head-bucket"], "stdout": ""},'
  run_ok "$C"
  assert_aws_count "iam create-role" 0; assert_aws_count "s3api create-bucket" 0
  assert_aws_count "iam update-assume-role-policy --role-name GreengrassV2TokenExchangeRole" 1
  assert_aws_count "iam delete-role-policy --role-name GreengrassV2TokenExchangeRole --policy-name HandMade" 1
  assert_aws_count "iam delete-role-policy --role-name GreengrassV2TokenExchangeRole --policy-name IoTFleetTESScoped" 0
  assert_aws_count "iam detach-role-policy --role-name GreengrassV2TokenExchangeRole --policy-arn arn:aws:iam::aws:policy/AdministratorAccess" 1
  assert_aws_count "put-bucket-policy" 1
}

test_create_in_another_region_sets_the_bucket_location() {
  cp "$REPO/tests/fixtures/env.sh" "$T/env.sh"; echo 'export AWS_REGION=eu-west-1' >> "$T/env.sh"; export FLEET_ENV_FILE="$T/env.sh"
  fresh_rules ""
  run_ok "$C"
  assert_aws_count "s3api create-bucket --bucket iot-fleet-artifacts-111122223333 --create-bucket-configuration LocationConstraint=eu-west-1" 1
}

test_create_refuses_the_wrong_account_and_bad_options() {
  rules <<'EOF2'
[ {"match": ["sts get-caller-identity"], "stdout": "999988887777"} ]
EOF2
  run_fail "$C"
  assert_contains "$OUT" "signed in to account 999988887777, not the lab account 111122223333"
  assert_no_mutation
  : > "$FAKE_AWS_LOG"
  run_fail "$C" --station rolesanywhere
  assert_contains "$OUT" "needs --ca"
  run_fail "$C" --station ec2 --ca /etc/hostname
  run_fail "$C" --station other
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=leaf -addext basicConstraints=critical,CA:FALSE -keyout "$T/leaf.key" -out "$T/leaf.pem" 2>/dev/null
  run_fail "$C" --station rolesanywhere --ca "$T/leaf.pem"
  assert_contains "$OUT" "is not a CA certificate"
  assert_no_aws
}

# ---- Step 3.5: the station's access
test_station_roles_anywhere_creates_anchor_role_and_profile() {
  make_ca "$T/ca.pem"
  fresh_rules "{\"match\": [\"rolesanywhere list-trust-anchors\"], \"stdout\": \"None\"},
  {\"match\": [\"rolesanywhere create-trust-anchor --name iot-fleet-station\"], \"stdout\": \"$ANCHOR\"},
  {\"match\": [\"rolesanywhere list-profiles\"], \"stdout\": \"None\"},
  {\"match\": [\"rolesanywhere create-profile --name iot-fleet-station --role-arns arn:aws:iam::111122223333:role/IoTFleetStationRole --duration-seconds 3600\"], \"stdout\": \"$PROFILE\"},"
  run_ok "$C" --station rolesanywhere --ca "$T/ca.pem"
  assert_contains "$OUT" "RA_TRUST_ANCHOR_ARN=$ANCHOR"
  assert_contains "$OUT" "RA_PROFILE_ARN=$PROFILE"
  assert_contains "$OUT" "RA_ROLE_ARN=arn:aws:iam::111122223333:role/IoTFleetStationRole"
  assert_contains "$OUT" "$(openssl x509 -in "$T/ca.pem" -noout -fingerprint -sha256 | sed 's/.*=//')"
  grep -F "rolesanywhere create-trust-anchor" "$FAKE_AWS_LOG" | grep -qF "BEGIN CERTIFICATE" || fail "the anchor does not carry the CA"
  assert_aws_count "iam create-role --role-name IoTFleetStationRole" 1
  captured "station-trust-rolesanywhere.json" > "$T/applied.json"
  grep -qF "\"$ANCHOR\"" "$T/applied.json" || fail "the role's trust is not bound to the new anchor"
  captured "/station.json" > "$T/applied-station.json"
  cmp -s "$T/applied-station.json" "$(P)/station.json" || fail "station policy differs from the rendered one"
  # only the station: the device role and the bucket are Step 2.5's
  assert_aws_count "GreengrassV2TokenExchangeRole" 0; assert_aws_count "s3api" 0
}

test_station_roles_anywhere_replaces_the_ca_of_an_older_station() {
  make_ca "$T/ca.pem" new; make_ca "$T/old.pem" old
  local old; old="$(python3 -I -c 'import json,sys; print(json.dumps(open(sys.argv[1]).read()))' "$T/old.pem")"
  fresh_rules "{\"match\": [\"rolesanywhere list-trust-anchors\"], \"stdout\": \"$ANCHOR\"},
  {\"match\": [\"rolesanywhere get-trust-anchor\"], \"stdout\": $old},
  {\"match\": [\"rolesanywhere update-trust-anchor\"], \"stdout\": \"{}\"},
  {\"match\": [\"rolesanywhere enable-trust-anchor\"], \"stdout\": \"{}\"},
  {\"match\": [\"rolesanywhere list-profiles\"], \"stdout\": \"$PROFILE\"},
  {\"match\": [\"rolesanywhere update-profile\"], \"stdout\": \"{}\"},
  {\"match\": [\"rolesanywhere enable-profile\"], \"stdout\": \"{}\"},"
  run_ok "$C" --station rolesanywhere --ca "$T/ca.pem"
  assert_aws_count "rolesanywhere update-trust-anchor --trust-anchor-id 00000000-0000-4000-8000-000000000001" 1
  assert_contains "$OUT" "held a different CA"
  assert_aws_count "create-trust-anchor" 0; assert_aws_count "create-profile" 0
  # the same CA again: no update
  local same; same="$(python3 -I -c 'import json,sys; print(json.dumps(open(sys.argv[1]).read()))' "$T/ca.pem")"
  : > "$FAKE_AWS_LOG"; rm -f "$FAKE_AWS_STATE"/count-*
  fresh_rules "{\"match\": [\"rolesanywhere list-trust-anchors\"], \"stdout\": \"$ANCHOR\"},
  {\"match\": [\"rolesanywhere get-trust-anchor\"], \"stdout\": $same},
  {\"match\": [\"rolesanywhere enable-trust-anchor\"], \"stdout\": \"{}\"},
  {\"match\": [\"rolesanywhere list-profiles\"], \"stdout\": \"$PROFILE\"},
  {\"match\": [\"rolesanywhere update-profile\"], \"stdout\": \"{}\"},
  {\"match\": [\"rolesanywhere enable-profile\"], \"stdout\": \"{}\"},"
  run_ok "$C" --station rolesanywhere --ca "$T/ca.pem"
  assert_aws_count "update-trust-anchor" 0
  assert_contains "$OUT" "holds this CA"
}

test_station_ec2_makes_the_role_and_its_instance_profile() {
  fresh_rules '{"match": ["iam get-instance-profile --instance-profile-name IoTFleetStationRole --query"], "stdout": ""},
  {"match": ["iam get-instance-profile"], "exit": 254, "stderr": "NoSuchEntity", "times": 1},
  {"match": ["iam create-instance-profile --instance-profile-name IoTFleetStationRole"], "stdout": "{}"},
  {"match": ["iam add-role-to-instance-profile --instance-profile-name IoTFleetStationRole --role-name IoTFleetStationRole"], "stdout": ""},'
  run_ok "$C" --station ec2
  assert_aws_count "iam create-role --role-name IoTFleetStationRole" 1
  captured "station-trust-ec2.json" > "$T/applied.json"
  grep -q '"ec2.amazonaws.com"' "$T/applied.json" || fail "not trusted by EC2"
  assert_aws_count "iam create-instance-profile" 1; assert_aws_count "iam add-role-to-instance-profile" 1
  assert_contains "$OUT" "associate-iam-instance-profile"
  assert_aws_count "rolesanywhere" 0
}

# ---- Steps 2.6 to 2.8 make no IAM change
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

test_only_the_create_and_teardown_scripts_touch_iam_or_s3() {
  local f bad=""
  for f in "$REPO"/workstation/[0-9]_*.sh "$REPO"/workstation/*.sh; do
    case "$f" in */4_create_aws-resources.sh|*/teardown-aws.sh) continue ;; esac
    ! grep -nE 'aws( --[a-z-]+ [^ ]+)* (iam (create|put|update|attach|delete|add|remove|detach)|s3api (create|put|delete)|rolesanywhere (create|update|delete|enable))' "$f" >/dev/null || bad+=" ${f##*/}"
  done
  [ -z "$bad" ] || fail "a workstation script changes IAM, S3 or Roles Anywhere:$bad"
  ! grep -rnE 'organizations|sso-admin|identitystore|create-access-key' "$REPO/workstation" --include=*.sh || fail "a script reaches for the Organization, Identity Center or access keys"
}

# ---- teardown
teardown_rules() {
  local g=arn:aws:greengrass:us-east-1:111122223333 i=arn:aws:iot:us-east-1:111122223333
  rules <<EOF2
[ {"match": ["sts get-caller-identity"], "stdout": "111122223333"},
  {"match": ["iot list-thing-groups"], "stdout": "Base-Canary\tBase-Prod\tSomethingElse"},
  {"match": ["greengrassv2 list-deployments"], "stdout": "d-active\tACTIVE\t$i:thinggroup/Base-Canary\nd-old\tCOMPLETED\t$i:thinggroup/Base-Prod\nd-other\tACTIVE\t$i:thinggroup/SomethingElse"},
  {"match": ["greengrassv2 list-core-devices"], "stdout": "edge-rpi-0000abcd\tother-core"},
  {"match": ["greengrassv2 list-components"], "stdout": "$g:components:com.ne2z.platform.HostUpdate"},
  {"match": ["greengrassv2 list-component-versions"], "stdout": "$g:components:com.ne2z.platform.HostUpdate:versions:1.0.0"},
  {"match": ["iotsecuretunneling list-tunnels"], "stdout": "tun-edge\ttun-other"},
  {"match": ["iotsecuretunneling describe-tunnel --tunnel-id tun-edge"], "stdout": "edge-rpi-0000abcd"},
  {"match": ["iotsecuretunneling describe-tunnel --tunnel-id tun-other"], "stdout": "other-thing"},
  {"match": ["iot list-jobs --namespace-id aws-gg-deployment --thing-group-name Base-Canary"], "stdout": "gg-job-1"},
  {"match": ["iot list-jobs --namespace-id aws-gg-deployment"], "stdout": ""},
  {"match": ["iot list-jobs"], "stdout": "iotfleet-check-1"},
  {"match": ["iot list-things"], "stdout": "edge-rpi-0000abcd"},
  {"match": ["iot list-thing-principals --thing-name edge-rpi-0000abcd"], "stdout": "$i:cert/aaaa"},
  {"match": ["iot list-targets-for-policy"], "stdout": "$i:cert/aaaa"},
  {"match": ["iot list-certificates"], "stdout": "$i:cert/aaaa\tACTIVE\n$i:cert/rrrr\tREVOKED\n$i:cert/kkkk\tREVOKED"},
  {"match": ["iot list-principal-things --principal $i:cert/kkkk"], "stdout": "other-thing"},
  {"match": ["iot list-principal-things"], "stdout": ""},
  {"match": ["iot list-attached-policies --target $i:cert/aaaa"], "stdout": "IoTFleetCoreDevicePolicy"},
  {"match": ["iot list-attached-policies"], "stdout": ""},
  {"match": ["iot describe-certificate --certificate-id rrrr"], "stdout": "REVOKED"},
  {"match": ["iot describe-certificate"], "stdout": "ACTIVE"},
  {"match": ["iot get-policy --policy-name IoTFleetCoreDevicePolicy"], "stdout": "{}"},
  {"match": ["iot list-policy-versions"], "stdout": "1"},
  {"match": ["iot describe-role-alias"], "stdout": "{}"},
  {"match": ["rolesanywhere list-profiles"], "stdout": "prof-1"},
  {"match": ["rolesanywhere list-trust-anchors"], "stdout": "anchor-1"},
  {"match": ["iam get-role --role-name"], "stdout": "{}"},
  {"match": ["iam list-role-policies --role-name IoTFleetStationRole"], "stdout": "IoTFleetStation"},
  {"match": ["iam list-role-policies"], "stdout": "IoTFleetTESScoped"},
  {"match": ["iam list-attached-role-policies"], "stdout": ""},
  {"match": ["iam list-instance-profiles-for-role --role-name IoTFleetStationRole"], "stdout": "IoTFleetStationRole"},
  {"match": ["iam list-instance-profiles-for-role"], "stdout": ""},
  {"match": ["iam get-instance-profile"], "exit": 254, "stderr": "NoSuchEntity"},
  {"match": ["s3api head-bucket"], "stdout": ""},
  {"match": ["s3api list-object-versions"], "stdout": "{\"Versions\": [{\"Key\": \"a\", \"VersionId\": \"v1\"}]}", "times": 1},
  {"match": ["s3api list-object-versions"], "stdout": "{}"},
  {"match": ["logs describe-log-groups"], "stdout": "/aws/greengrass/GreengrassSystemComponent/us-east-1/System"},
  {"match": [" delete-"], "stdout": ""}, {"match": [" cancel-"], "stdout": ""}, {"match": [" close-"], "stdout": ""},
  {"match": [" detach-"], "stdout": ""}, {"match": [" update-certificate"], "stdout": ""}, {"match": [" remove-"], "stdout": ""}
]
EOF2
}

test_teardown_inventory_changes_nothing() {
  teardown_rules
  run_ok "$D"
  assert_no_mutation
  assert_contains "$OUT" "inventory: nothing is changed"
  assert_contains "$OUT" "would: aws greengrassv2 cancel-deployment --deployment-id d-active"
  assert_contains "$OUT" "would: aws iot delete-thing --thing-name edge-rpi-0000abcd"
  assert_contains "$OUT" "--apply --confirm 111122223333"
}

test_teardown_apply_needs_the_account_confirmed() {
  teardown_rules
  run_fail "$D" --apply
  assert_contains "$OUT" "--apply needs --confirm 111122223333"
  run_fail "$D" --apply --confirm 999988887777
  assert_no_mutation
}

test_teardown_removes_the_fleet_and_nothing_else() {
  teardown_rules
  run_ok "$D" --apply --confirm 111122223333
  assert_aws_count "greengrassv2 cancel-deployment --deployment-id d-active" 1
  assert_aws_count "greengrassv2 delete-deployment --deployment-id d-old" 1
  assert_aws_count "d-other" 0                                   # not a fleet ring
  assert_aws_count "delete-core-device --core-device-thing-name edge-rpi-0000abcd" 1
  assert_aws_count "other-core" 0
  assert_aws_count "greengrassv2 delete-component --arn arn:aws:greengrass:us-east-1:111122223333:components:com.ne2z.platform.HostUpdate:versions:1.0.0" 1
  assert_aws_count "close-tunnel --tunnel-id tun-edge --delete" 1; assert_aws_count "close-tunnel --tunnel-id tun-other" 0
  assert_aws_count "iot delete-job --job-id iotfleet-check-1 --force" 1
  assert_aws_count "iot delete-job --job-id gg-job-1 --namespace-id aws-gg-deployment --force" 1
  assert_aws_count "iot detach-thing-principal --thing-name edge-rpi-0000abcd" 1
  assert_aws_count "iot delete-thing --thing-name edge-rpi-0000abcd" 1
  assert_aws_count "iot detach-policy --policy-name IoTFleetCoreDevicePolicy --target arn:aws:iot:us-east-1:111122223333:cert/aaaa" 1
  assert_aws_count "update-certificate --certificate-id aaaa --new-status INACTIVE" 1
  assert_aws_count "update-certificate --certificate-id rrrr" 0   # REVOKED stays REVOKED
  assert_aws_count "delete-certificate --certificate-id aaaa" 1; assert_aws_count "delete-certificate --certificate-id rrrr" 1
  assert_aws_count "certificate-id kkkk" 0                         # revoked but someone else's thing holds it
  assert_aws_count "iot delete-policy --policy-name IoTFleetCoreDevicePolicy" 1
  assert_aws_count "iot delete-role-alias --role-alias GreengrassV2TokenExchangeRoleAlias" 1
  assert_aws_count "delete-thing-group --thing-group-name Base-Canary" 1; assert_aws_count "delete-thing-group --thing-group-name Base-Prod" 1
  assert_aws_count "SomethingElse" 0
  assert_aws_count "rolesanywhere delete-profile --profile-id prof-1" 1; assert_aws_count "rolesanywhere delete-trust-anchor --trust-anchor-id anchor-1" 1
  assert_aws_count "iam remove-role-from-instance-profile --instance-profile-name IoTFleetStationRole --role-name IoTFleetStationRole" 1
  assert_aws_count "iam delete-role --role-name IoTFleetStationRole" 1; assert_aws_count "iam delete-role --role-name GreengrassV2TokenExchangeRole" 1
  assert_aws_count 's3api delete-objects --bucket iot-fleet-artifacts-111122223333' 1
  assert_aws_count "s3api delete-bucket --bucket iot-fleet-artifacts-111122223333" 1
  assert_aws_count "logs delete-log-group --log-group-name /aws/greengrass/GreengrassSystemComponent/us-east-1/System" 1
}

test_teardown_devices_only_keeps_the_setup() {
  teardown_rules
  run_ok "$D" --devices-only --apply --confirm 111122223333
  assert_aws_count "iot delete-thing --thing-name edge-rpi-0000abcd" 1
  assert_aws_count "delete-certificate --certificate-id aaaa" 1
  assert_aws_count "delete-core-device" 1
  assert_aws_count "iot delete-job --job-id iotfleet-check-1" 1
  assert_aws_count "logs delete-log-group" 1
  local k; for k in delete-deployment cancel-deployment delete-component "namespace-id aws-gg-deployment" delete-thing-group delete-policy \
                    delete-role-alias rolesanywhere "iam " "s3api "; do assert_aws_count "$k" 0; done
}

run_tests
