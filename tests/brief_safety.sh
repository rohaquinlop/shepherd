#!/usr/bin/env bash
# The safety fact: brief and proposal templates, reviewer rubric, and slice sourcing.
# usage: bash tests/brief_safety.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
section() { awk '/^#+ Safety fact$/ {on=1; next} on && /^#+ / {exit} on' "$1"; }

for t in brief.md proposal.md; do
  f="$REPO/templates/$t"
  ok "$t has a Safety fact section" 'grep -qE "^#+ Safety fact$" "$f"'
  for level in "1 said so" "2 \`file:line\`" "3 walked the failure" "4 ran code" "5 reproduced in the app"; do
    ok "$t names level $level" 'section "$f" | grep -qF -- "$level"'
  done
  ok "$t says unproven" 'section "$f" | grep -qF "unproven"'
done
ok "brief Safety fact follows Impact" 'awk "/^## Impact$/ {i=NR} /^## Safety fact$/ {s=NR} END {exit !(i && s > i)}" "$REPO/templates/brief.md"'
ok "reviewer rubric 7 names the safety fact" 'awk "/^7\\. / {on=1} on && /^$/ {exit} on" "$REPO/agents/reviewer.md" | grep -qi "safety fact"'

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
git init -q -b main "$T/r" && git -C "$T/r" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
cp "$REPO/templates/proposal.md" "$T/p.md"
( cd "$T/r" && bash "$REPO/scripts/shepherd.sh" init >/dev/null 2>&1 )
src=$(cd "$T/r" && bash "$REPO/scripts/shepherd.sh" source "$T/p.md#slice-1" 2>/dev/null)
ok "a slice's source.md keeps the proposal's Safety fact" '[[ -n "$src" ]] && section "$src" | grep -qF "4 ran code"'

echo "pass=$pass fail=$fail"
(( fail == 0 ))
