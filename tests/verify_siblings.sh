#!/usr/bin/env bash
# propose, diagnose, and lead each point at project verify skills through `verify-skills`.
# The run skill reads a proposal slice through the trimmed source.md and its settled impact rows.
# usage: bash tests/verify_siblings.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
pass=0; fail=0
has() { tr -s ' \n' '  ' <"$1" | grep -qF -- "$2"; }
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }

for s in propose diagnose lead; do
  ok "$s names verify-skills once" '[[ $(grep -o "verify-skills" "$REPO/skills/$s/SKILL.md" | wc -l) -eq 1 ]]'
done

ok "sources.md: a #slice-N source reads the trimmed source.md" 'has "$REPO/skills/run/sources.md" "With an anchor, read the \`source.md\` it prints, not the whole proposal."'
ok "run stage 1: proposal slice checks the settled impact rows" 'has "$REPO/skills/run/SKILL.md" "For a \`#slice-N\` proposal source, check each impact map row marked in scope for this slice"'
ok "run stage 1: other sources keep the full impact check" 'has "$REPO/skills/run/SKILL.md" "For any other source, find and read"'

echo "passed $pass, failed $fail"
(( fail == 0 ))
