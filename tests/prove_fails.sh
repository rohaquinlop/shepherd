#!/usr/bin/env bash
# prove-fails: run a branch's new test on the merge base, on throwaway repos.
# usage: bash tests/prove_fails.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"; CLI="$REPO/scripts/shepherd.sh"
T=$(cd "$(mktemp -d)" && pwd -P); pass=0; fail=0
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
sh() { (cd "$T/r" && bash "$CLI" "$@"); }
gitc() { git -C "$T/r" -c user.name=t -c user.email=t@t "$@"; }
worktrees() { git -C "$T/r" worktree list | wc -l | tr -d ' '; }

git init -q --bare "$T/origin.git"
git init -q -b main "$T/r"
echo 'echo old' > "$T/r/app.sh"
gitc add app.sh && gitc commit -q -m init
gitc remote add origin "$T/origin.git" && gitc push -q origin main
gitc switch -q -c feat/x
sh init >/dev/null
echo 'echo new' > "$T/r/app.sh"
mkdir -p "$T/r/tests"
echo '[[ "$(bash app.sh)" == new ]]' > "$T/r/tests/new_test.sh"
echo 'true' > "$T/r/tests/always_test.sh"
printf '#!/bin/sh\ntrue\n' > "$T/r/tool.sh"; chmod +x "$T/r/tool.sh"
echo './tool.sh' > "$T/r/tests/tool_test.sh"
gitc add app.sh tool.sh tests/new_test.sh tests/tool_test.sh && gitc commit -q -m change
decisions="$(sh dir)/decisions.md"

# 1. a test that fails on the base: exit 0, decision recorded, product change not copied
out=$(sh prove-fails -- bash tests/new_test.sh); rc=$?
ok "fails on base: exit 0" '[[ $rc -eq 0 ]]'
ok "fails on base: verdict printed" 'grep -q "fails without the change" <<<"$out"'
ok "fails on base: decision recorded" 'grep -q "prove-fails: bash tests/new_test.sh" "$decisions" && grep -q "exit 1 on merge base" "$decisions"'
ok "untracked test file copied" 'grep -q "tests/always_test.sh" "$decisions"'
ok "fails on base: worktree removed" '[[ $(worktrees) -eq 1 ]]'

# 2. a test that passes on the base: exit 1
sh prove-fails -- bash tests/always_test.sh >/dev/null; rc=$?
ok "passes on base: exit 1" '[[ $rc -eq 1 ]]'
ok "passes on base: decision says it proves nothing" 'grep -q "proves nothing" "$decisions"'
ok "passes on base: worktree removed" '[[ $(worktrees) -eq 1 ]]'

# 2b. a test that exits 127 on the base because the change adds the command it calls
sh prove-fails -- bash tests/tool_test.sh >/dev/null; rc=$?
ok "test that exits 127 on base: exit 0" '[[ $rc -eq 0 ]]'

# 3. setup errors exit 2
sh prove-fails bash tests/new_test.sh 2>/dev/null; rc=$?
ok "missing -- exits 2" '[[ $rc -eq 2 ]]'
sh prove-fails -- no_such_command_xyz 2>/dev/null; rc=$?
ok "command not found exits 2, no decision" '[[ $rc -eq 2 && $(worktrees) -eq 1 ]] && ! grep -q no_such_command_xyz "$decisions"'
rm "$T/r/tests/always_test.sh"
gitc switch -q -c feat/empty main
sh init >/dev/null
sh prove-fails -- true 2>/dev/null; rc=$?
ok "no changed test file exits 2" '[[ $rc -eq 2 && $(worktrees) -eq 1 ]]'

rm -rf "$T"
echo "$pass passed, $fail failed"
(( fail == 0 ))
