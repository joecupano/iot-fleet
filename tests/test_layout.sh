#!/usr/bin/env bash
# Repository layout: each top-level folder holds what runs in one place.
#   workstation/   the administrator workstation (runs from the checkout)
#   edge/          edge devices: host baseline (built into images)
# The only file that exists twice is the device baseline; the copy must stay identical.
source "$(dirname "$0")/lib.sh"

# original|copy
COPIES=(
  "edge/host-prep.sh|workstation/services/base/components/com.ne2z.platform.HostUpdate/host-prep.sh"
)

test_copies_are_identical() {
  local p a b bad=""
  for p in "${COPIES[@]}"; do
    a="${p%%|*}" b="${p#*|}"
    cmp -s "$REPO/$a" "$REPO/$b" || bad+="
      $a and $b differ. Keep the one you edited and copy it over the other, e.g.: cp $a $b"
  done
  [ -z "$bad" ] || fail "copies differ:$bad"
}

test_old_top_level_folders_are_gone() {
  local d
  for d in station ops lib bin components deployments org image device pi-setup pi mgt-station; do
    [ ! -e "$REPO/$d" ] || fail "$d/ is back at the top level"
  done
  ! ls "$REPO"/[0-9]_*.sh >/dev/null 2>&1 || fail "numbered scripts at the top level"
}

# workstation/ needs only itself and edge/ (the device baseline it puts in images).
test_workstation_works_with_only_edge() {
  mkdir -p "$T/repo"; cp -r "$REPO/workstation" "$REPO/edge" "$T/repo/"
  OUT="$("$T/repo/workstation/image.sh" 2>&1)" || true
  assert_contains "$OUT" "workstation/image.sh pin-base"
  OUT="$("$T/repo/workstation/hostupdate.sh" 2>&1)" || true
  assert_contains "$OUT" "workstation/hostupdate.sh states list"
}

test_documented_entry_points_are_executable() {
  local refs f mode missing=""
  refs="$(grep -ohE '(workstation/([0-9]+_[A-Za-z0-9_-]+|[a-z-]+|image/[a-z-]+|components/[a-z-]+)\.sh|edge/host-prep\.sh|tests/[a-z_]+\.(sh|py))' "$REPO/README.md" "$REPO"/docs/*.md | grep -vx workstation/env.sh | sort -u)"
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
