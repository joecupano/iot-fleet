# shellcheck shell=bash
# Minimal test harness. Each test file sources this, defines test_* functions,
# and calls run_tests. Every test gets a fresh temporary directory, the fake
# `ssh` on PATH, and its own state directory.

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0; FAILED=()

setup() {
  T="$(mktemp -d "${TMPDIR:-/tmp}/fleet-test.XXXXXX")"
  export FLEET_STATE_DIR="$T/state"
  export PATH="$REPO/tests/fakes:$ORIG_PATH"
  export FLEET_ACTOR=tester
  mkdir -p "$FLEET_STATE_DIR"
}
teardown() { rm -rf "$T"; }
ORIG_PATH="$PATH"

fail() { echo "    ASSERTION FAILED: $*" >&2; return 1; }
assert_eq()       { [ "$1" = "$2" ] || fail "expected '$2', got '$1' ${3:-}"; }
assert_contains() { grep -qF -- "$2" <<<"$1" || fail "expected output to contain '$2'. Output was:
$1"; }
assert_not_contains() { ! grep -qF -- "$2" <<<"$1" || fail "output unexpectedly contains '$2'"; }
assert_file()     { [ -f "$1" ] || fail "missing file $1"; }
assert_no_file()  { [ ! -e "$1" ] || fail "file should not exist: $1"; }
# run_ok/run_fail capture combined output in $OUT
run_ok()   { OUT="$("$@" 2>&1)" || fail "command failed: $*
$OUT"; }
run_fail() { if OUT="$("$@" 2>&1)"; then fail "command unexpectedly succeeded: $*
$OUT"; fi; }

json_get() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."):
    d = d[int(k)] if k.isdigit() else d[k]
print(d if not isinstance(d,(dict,list)) else json.dumps(d, sort_keys=True))' "$1" "$2"; }

write_base_manifest() {  # write_base_manifest <rel> <securetunneling> [logforwarder] [hostupdate]
  mkdir -p "$FLEET_STATE_DIR/releases/base"
  cat > "$FLEET_STATE_DIR/releases/base/$1.env" <<EOF
SERVICE=Base
RELEASE=$1
COMPONENT=aws.greengrass.SecureTunneling=$2
COMPONENT=aws.greengrass.SystemLogForwarder=${3:-1.0.3}
COMPONENT=com.ne2z.platform.HostUpdate=${4:-1.0.0}
EOF
}

run_tests() {
  local t
  for t in $(declare -F | awk '{print $3}' | grep '^test_'); do
    setup
    # Not inside if/&&: errexit must stay active in the subshell
    ( set -e; "$t" ); local rc=$?
    if [ "$rc" = 0 ]; then PASS=$((PASS+1)); echo "  ok   $t"
    else FAIL=$((FAIL+1)); FAILED+=("$t"); echo "  FAIL $t"; fi
    teardown
  done
  echo "$(basename "$0"): $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
}
