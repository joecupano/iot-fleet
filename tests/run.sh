#!/usr/bin/env bash
# Local checks + regression tests. No AWS account, credentials, network or Pi
# needed: all inputs are synthetic.
#
# Usage: tests/run.sh            (from anywhere)
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO" || exit 1
rc=0
step() { printf '\n== %s\n' "$*"; }

step "bash -n (syntax) on every shell script"
while IFS= read -r f; do
  bash -n "$f" || { echo "syntax error: $f"; rc=1; }
done < <(git ls-files -co --exclude-standard -- '*.sh'; printf '%s\n' tests/fakes/ssh)
for f in iot-rotate-device iot-staged-upgrade iot-firewall-refresh iot-wifi iot-growfs; do      # files embedded in host-prep.sh
  bash edge/host-prep.sh show-file "$f" | bash -n || { echo "syntax error: embedded $f"; rc=1; }
done
[ "$rc" = 0 ] && echo ok

step "python compile"
T0="$(mktemp -d)"; bash edge/host-prep.sh show-file iot-firstboot > "$T0/iot_firstboot.py"
bash edge/host-prep.sh show-file iot-jobs-agent > "$T0/iot_jobs_agent.py"
python3 -I -m py_compile tests/test_jobs_agent.py "$T0/iot_firstboot.py" "$T0/iot_jobs_agent.py" && echo ok || rc=1
rm -rf "$T0"
find "$REPO" -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null

step "git diff --check"
git diff --check HEAD && echo ok || rc=1

for t in tests/test_*.sh; do
  step "$t"
  bash "$t" || rc=1
done

step "tests/test_jobs_agent.py (device jobs agent: allow-list, reboot across boots, rotation hand-off)"
python3 -W ignore::ResourceWarning tests/test_jobs_agent.py 2>&1 | grep -vE 'iotfleet-[A-Za-z0-9_-]+: [A-Z_]+$' || true
python3 -W ignore::ResourceWarning tests/test_jobs_agent.py >/dev/null 2>&1 || rc=1
find "$REPO" -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null

step "documentation links (files and #anchors)"
python3 -I tests/check_doc_links.py || rc=1

step "result"
[ "$rc" = 0 ] && echo "ALL CHECKS PASSED" || echo "FAILURES (see above)"
exit "$rc"
