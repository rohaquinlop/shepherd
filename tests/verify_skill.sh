#!/usr/bin/env bash
# The verify skill: frontmatter, mode files, portable paths, and the generated-skill contract.
# usage: bash tests/verify_skill.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DIR="$REPO/skills/verify"; SK="$DIR/SKILL.md"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
front() { awk 'NR==1 && $0!="---" {exit} NR>1 && $0=="---" {exit} NR>1' "$SK"; }

ok "frontmatter names the skill verify" '[[ -s "$SK" ]] && front | grep -qx "name: verify"'
ok "frontmatter has no tools key" '[[ -s "$SK" ]] && ! front | grep -q "^tools:"'
for f in app.md formal.md maintain.md; do
  ok "names and ships $f" 'grep -q "\`$f\`" "$SK" && [[ -s "$DIR/$f" ]]'
done
ok "no .cursor/ path" '[[ -d "$DIR" ]] && ! grep -rqF ".cursor/" "$DIR"'
ok "no /statechart reference" '[[ -d "$DIR" ]] && ! grep -rqF "/statechart" "$DIR"'
ok "generated skills must not set disable-model-invocation" 'grep -qF "Never set \`disable-model-invocation\` in a generated skill" "$SK"'
ok "generated skills are committed before fleet use" 'grep -i "fleet slice" "$SK" | grep -i "only after it is committed" | grep -qi "base"'
for k in kind run covers synced_at; do
  ok "verify.json documents $k" 'grep -qF "\"$k\"" "$SK"'
done
for f in app.md formal.md maintain.md; do
  ok "$f keeps the MIT notice" 'head -8 "$DIR/$f" | grep -q "Copyright (c) 2026 Lauren Tan" && head -8 "$DIR/$f" | grep -q "MIT"'
done

echo "pass=$pass fail=$fail"
(( fail == 0 ))
