#!/usr/bin/env bash
# propose, diagnose, and lead each point at project verify skills through `verify-skills`.
# usage: bash tests/verify_siblings.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }

for s in propose diagnose lead; do
  ok "$s names verify-skills once" '[[ $(grep -o "verify-skills" "$REPO/skills/$s/SKILL.md" | wc -l) -eq 1 ]]'
done

echo "passed $pass, failed $fail"
(( fail == 0 ))
