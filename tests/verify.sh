#!/usr/bin/env bash
# verify-skills: list project verify skills and match them to the branch diff, on a throwaway repo.
# usage: bash tests/verify.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"; CLI="$REPO/scripts/shepherd.sh"
T=$(cd "$(mktemp -d)" && pwd -P); pass=0; fail=0
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
sh() { (cd "$1" && shift && bash "$CLI" "$@"); }
commit() { git -C "$R" add -A && git -C "$R" -c user.name=t -c user.email=t@t commit -q -m "$1"; }
skill() { mkdir -p "$R/.claude/skills/$1" && printf '%s\n' "$2" >"$R/.claude/skills/$1/verify.json"; }
TAB=$'\t'

R="$T/r"; git init -q -b main "$R"
mkdir -p "$R/src/api" "$R/src/ui" "$R/docs"
echo a >"$R/src/api/a.sh"; echo u >"$R/src/ui/u.js"; echo d >"$R/docs/d.md"
skill verify-ui '{"kind": "app", "run": "npm run verify ui", "covers": ["src/ui/**"]}'
skill formal-api '{"kind": "formal", "run": "make tla", "covers": ["src/api/**"], "synced_at": "PLACEHOLDER"}'
commit init
jq --arg s "$(git -C "$R" rev-parse HEAD)" '.synced_at = $s' "$R/.claude/skills/formal-api/verify.json" >"$T/v" && mv "$T/v" "$R/.claude/skills/formal-api/verify.json"
skill broken '{"kind": "app", "run": '
skill no-covers '{"kind": "app", "run": "x"}'
commit "sync and broken skills"
git -C "$R" switch -q -c feat/x

out=$(sh "$R" verify-skills 2>"$T/err"); rc=$?
ok "lists the two valid skills" '[[ $rc -eq 0 && "$out" == "formal-api${TAB}formal${TAB}make tla"$'"'\n'"'"verify-ui${TAB}app${TAB}npm run verify ui" ]]'
ok "warns on broken and incomplete verify.json" 'grep -q "skipping broken" "$T/err" && grep -q "skipping no-covers" "$T/err"'

out=$(sh "$R" verify-skills --changed 2>/dev/null); rc=$?
ok "no change: exit 0, no output" '[[ $rc -eq 0 && -z "$out" ]]'

echo d2 >>"$R/docs/d.md"; commit "uncovered change"
ok "uncovered change matches nothing" '[[ -z "$(sh "$R" verify-skills --changed 2>/dev/null)" ]]'

echo u2 >>"$R/src/ui/u.js"; commit "ui change"
out=$(sh "$R" verify-skills --changed 2>/dev/null)
ok "--changed keeps only the covered skill" '[[ "$out" == "verify-ui${TAB}app${TAB}npm run verify ui" ]]'

echo new >"$R/src/api/new.sh"
out=$(sh "$R" verify-skills --changed 2>/dev/null)
ok "untracked covered file counts, stale after synced_at" '[[ "$(grep formal-api <<<"$out")" == "formal-api${TAB}formal${TAB}make tla${TAB}stale" ]]'
commit "api change"
sync=$(git -C "$R" rev-parse HEAD)
jq --arg s "$sync" '.synced_at = $s' "$R/.claude/skills/formal-api/verify.json" >"$T/v" && mv "$T/v" "$R/.claude/skills/formal-api/verify.json"
commit "resync"
out=$(sh "$R" verify-skills --changed 2>/dev/null)
ok "resynced skill is not stale" '[[ "$(grep formal-api <<<"$out")" == "formal-api${TAB}formal${TAB}make tla" ]]'

jq '.synced_at = "0000000000000000000000000000000000000000"' "$R/.claude/skills/formal-api/verify.json" >"$T/v" && mv "$T/v" "$R/.claude/skills/formal-api/verify.json"
out=$(sh "$R/src" verify-skills --changed 2>"$T/err")
ok "unknown synced_at warns and is stale, from a subdir" '[[ "$(grep formal-api <<<"$out")" == *"${TAB}stale" ]] && grep -q "not a commit" "$T/err"'

ok "rejects stray arguments" '! sh "$R" verify-skills --bogus 2>/dev/null'

rm -rf "$T"
echo "passed $pass, failed $fail"
(( fail == 0 ))
