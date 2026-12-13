#!/usr/bin/env bash
# Review economy on a throwaway repo with a local bare origin: slice-only
# source.md, bundle context diff, reviewer model choice, post-PR budget.
# usage: bash tests/review.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"; CLI="$REPO/scripts/shepherd.sh"
T=$(cd "$(mktemp -d)" && pwd -P); pass=0; fail=0
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
commit() { git -C "$R" -c user.name=t -c user.email=t@t commit -q "$@"; }
sh() { (cd "$R" && bash "$CLI" "$@"); }
model() { sh review-start "$@" 2>/dev/null | sed -n 's/^model: //p'; }
config() { mkdir -p "$R/.claude"; echo "$1" >"$R/.claude/shepherd.json"; }

R="$T/r"
git init -q --bare "$T/origin.git"
git init -q -b main "$R"; commit --allow-empty -m init
git -C "$R" remote add origin "$T/origin.git"; git -C "$R" push -q origin main
git -C "$R" switch -q -c feat/x
sh init --target main >/dev/null 2>&1

# 1. source.md for a slice keeps only that slice
cat >"$T/p.md" <<'EOF'
# Proposal: two slices

- **Verdict:** feasible

## Idea

idea text

## Rules that apply

rule text

## Impact map

impact text

## Options

options text

**Recommendation:** O1.

## Decisions

decision text

## Slices

### slice-1: first

slice one text

### slice-2: second

slice two text

## Next session

next text
EOF
src=$(sh source "$T/p.md#slice-1")
for want in "- **Verdict:** feasible" "rule text" "impact text" "**Recommendation:** O1." "decision text" "### slice-1: first" "slice one text"; do
  ok "source keeps: $want" 'grep -qF -- "$want" "$src"'
done
for drop in "### slice-2:" "slice two text" "idea text" "options text" "next text"; do
  ok "source drops: $drop" '! grep -qF -- "$drop" "$src"'
done
ok "source refuses a missing slice" '! sh source "$T/p.md#slice-9" 2>/dev/null'
sh source "$T/p.md" >/dev/null
ok "source without anchor copies the file" 'cmp -s "$T/p.md" "$src"'
sed -e '/^## Slices$/d' -e 's/^## Next session$/## Decisions/' "$T/p.md" >"$T/q.md"
sh source "$T/q.md#slice-1" >/dev/null
ok "slices under a kept section: other slice dropped" '! grep -qF "slice two text" "$src" && grep -qF "slice one text" "$src" && grep -qF "next text" "$src"'
sh source "$T/p.md#slice-1" >/dev/null

# 2. bundle: slice-only source; context diff omitted or capped
seq 1 50 >"$R/a.txt"; git -C "$R" add a.txt; commit -m a
sh policy-base add >/dev/null
b=$(sh bundle)
ok "bundle has no other slice" '! grep -qF "### slice-2:" "$b" && grep -qF "### slice-1: first" "$b"'
sh set "previous_candidate=$(git -C "$R" rev-parse main)"
echo b >"$R/b.txt"; git -C "$R" add b.txt; commit -m b
b=$(sh bundle)
ok "context diff omitted when the new diff covers the branch" '! grep -q "context only" "$b"'
sh set "previous_candidate=$(git -C "$R" rev-parse HEAD)"
echo c >"$R/c.txt"; git -C "$R" add c.txt; commit -m c
config '{"bundle_context_lines": 5}'
b=$(sh bundle)
ok "context diff capped" 'grep -q "context only" "$b" && grep -q "context diff cut at 5 of" "$b"'
sh policy-base remove

# 3. reviewer model: Opus only after an escalation
sh set max_reviews:=5 >/dev/null
ok "escalate refused on call 1" '! sh review-start --escalate x >/dev/null 2>&1 && [[ "$(sh get reviews)" == 0 ]]'
ok "call 1 default" '[[ "$(model)" == default ]]'
ok "call 2 sonnet" '[[ "$(model)" == sonnet ]]'
ok "call 3 opus after escalate" '[[ "$(model --escalate "DECISION: api shape")" == opus ]]'
ok "escalation recorded" 'grep -q "model opus" "$(sh dir)/decisions.md" && grep -q "escalated: DECISION: api shape" "$(sh dir)/decisions.md"'
sh set max_reviews:=3 >/dev/null
ok "verify default" '[[ "$(model --verify)" == default ]]'
ok "no Opus without escalation" '[[ $(grep -c "model opus" "$(sh dir)/decisions.md") -eq 1 ]]'
echo plan >"$(sh dir)/plan.md"; sh policy-base add >/dev/null
ok "plan call 1 default" '[[ "$(model --plan)" == default ]]'
ok "plan call 2 opus after escalate" '[[ "$(model --plan --escalate "design gap")" == opus ]]'
sh set plan_reviews:=0 implementer_model=sonnet >/dev/null
ok "plan call 1 with a sonnet implementer default" '[[ "$(model --plan)" == default ]]'
sh policy-base remove
sh set reviews:=0 max_reviews:=2 >/dev/null
ok "call 1 opus with a sonnet implementer" '[[ "$(model)" == opus ]]'
ok "call 2 sonnet with a sonnet implementer" '[[ "$(model)" == sonnet ]]'
ok "opus call 1 keeps the budget" '[[ "$(sh get max_reviews)" == 2 && "$(sh get reviews)" == 2 ]]'
sh set reviews:=0 implementer_model=claude-opus-5-5 >/dev/null
ok "call 1 default with an opus implementer" '[[ "$(model)" == default ]]'
sh set reviews:=0 max_reviews:=3 implementer_model:=null >/dev/null

# 4. post-PR budget
sh set "pr:=7" "round_reopenable:=true"
sh review-round --reason "CI round" >/dev/null
ok "post-PR budget defaults to 1" '[[ "$(sh get max_reviews)" == 1 ]]'
ok "post-PR call default" '[[ "$(model)" == default ]]'
config '{"max_reviews_after_pr": 2}'
sh review-round --user --reason "user" >/dev/null
ok "post-PR budget from config" '[[ "$(sh get max_reviews)" == 2 ]]'
sh set implementer_model=sonnet >/dev/null
ok "post-PR call 1 with a sonnet implementer default" '[[ "$(model)" == default ]]'
sh set implementer_model:=null >/dev/null

# 5. the run skill: Opus only under the escalation rule, reference files, CI watch, fleet interrupts
ok "skill: opus only in escalation" '[[ "$(grep -i opus "$REPO/skills/run/SKILL.md" | grep -vc handoff)" == 1 ]] && grep -i opus "$REPO/skills/run/SKILL.md" | grep -q "only way"'
SK="$REPO/skills/run/SKILL.md"
ok "skill: smaller than 21460 bytes" '(( $(wc -c <"$SK") < 21460 ))'
for f in plan-review.md exempt.md hosted-review.md sources.md verify-skills.md; do
  ok "skill: names and ships $f" 'grep -q "\`$f\`" "$SK" && [[ -s "$REPO/skills/run/$f" ]]'
done
ok "reviewer: rubric names verify-skill evidence" 'grep -q "result and evidence present" "$REPO/agents/reviewer.md"'
ok "reviewer: rubric checks acceptance tests unchanged and passing" 'grep -q "acceptance tests unchanged and passing" "$REPO/agents/reviewer.md"'
ok "verify-skills: committed before a fleet slice uses it" 'grep -q "must be committed" "$REPO/skills/run/verify-skills.md" && grep -q "fleet slice" "$REPO/skills/run/verify-skills.md"'
ok "skill: CI wait is wait-ci, not gh pr checks --watch" 'grep -qF "Run the \`watch:\` line in the background: \`\$SHEPHERD wait-ci\`" "$SK" && ! grep -q "gh pr checks" "$SK"'
ok "skill: a turn starts with next" 'grep -q "run \`\$SHEPHERD next\`" "$SK"'
ok "skill: fleet slice never uses the question tool" 'sed -n "/^## Interrupts/,/^## Never/p" "$SK" | grep -q "fleet self. succeeds), never use the question tool"'
ok "policy-base left no worktree" '[[ $(git -C "$R" worktree list | wc -l) -eq 1 ]]'
git -C "$R" switch -q -c feat/y; sh init --pr 9 >/dev/null 2>&1
ok "init --pr uses the post-PR budget" '[[ "$(sh get max_reviews)" == 2 ]]'

# 6. next prints one action from the phase, the budget, and the cleared tree
git init -q --bare "$T/next.git"
git init -q -b main "$T/next"
git -C "$T/next" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$T/next" remote add origin "$T/next.git"
git -C "$T/next" push -q origin main
git -C "$T/next" switch -q -c feat/n
nx() { (cd "$T/next" && bash "$CLI" "$@"); }
nxc() { git -C "$T/next" add -A && git -C "$T/next" -c user.name=t -c user.email=t@t commit -q -m "$1"; }
nx init --target main >/dev/null
ok "next on a new run is work" '[[ "$(nx next)" == *"phase: study"* && "$(nx next)" == *"action: work"* && "$(nx next)" == *"stops_left: 3"* ]]'
nx set phase=implement >/dev/null
ok "next implement is work" '[[ "$(nx next)" == *"action: work"* ]]'
nx set phase=waiting_ci >/dev/null
ok "next waits on CI" '[[ "$(nx next)" == *"action: wait"* && "$(nx next)" == *"phase=triage"* ]]'
nx set phase=waiting_user question=which-cache >/dev/null
ok "next asks the open question" '[[ "$(nx next)" == *"action: ask"* && "$(nx next)" == *"question: which-cache"* ]]'
nx set phase=done >/dev/null
ok "next stops when done" '[[ "$(nx next)" == *"action: stop"* && "$(nx next)" == *"reviews: 0 of 2"* && "$(nx next)" == *"report:"* ]]'
nx set phase=review >/dev/null
echo x >"$T/next/x.txt"
git -C "$T/next" add x.txt
ok "next says commit when the tree is dirty" '[[ "$(nx next)" == *"action: commit"* ]]'
nxc x
ok "next adds a policy base before review" '[[ "$(nx next)" == *"action: policy-base add"* ]]'
nx policy-base add >/dev/null
ok "next starts a review when the budget is open" '[[ "$(nx next)" == *"action: review-start"* && "$(nx next)" != *verify* ]]'
nx review-start >/dev/null
ok "next triages a review that covers HEAD" '[[ "$(nx next)" == *"action: triage-review"* && "$(nx next)" != *"verify: spent"* ]]'
echo y >"$T/next/y.txt"; nxc y
ok "next reviews again when HEAD moved and budget remains" '[[ "$(nx next)" == *"action: review-start"* && "$(nx next)" != *verify* ]]'
nx set reviews:=2 max_reviews:=2 >/dev/null
echo z >"$T/next/z.txt"; nxc z
ok "next asks when the budget is spent and HEAD moved" '[[ "$(nx next)" == *"action: ask"* && "$(nx next)" != *verify* ]]'
ok "accepting the tree does not need a verify call" 'nx clear --remediated --reason accept >/dev/null && [[ "$(nx get phase)" == push ]]'
tree=$(git -C "$T/next" rev-parse 'HEAD^{tree}')
nx set "cleared_tree=$tree" phase=push pr:=4 >/dev/null
ok "next names the PR on a cleared tree" '[[ "$(nx next)" == *"action: push"* && "$(nx next)" == *"pr: 4"* && "$(nx next)" == *"watch: wait-ci"* ]]'
ok "next push step prints the PR text rule" '[[ "$(nx next)" == *"pr text: "*"docs/proposals/"* ]]'
nx set phase=triage >/dev/null
ok "next names the triage step" '[[ "$(nx next)" == *"action: triage"* && "$(nx next)" == *"threads: threads"* && "$(nx next)" == *"hosted: none"* ]]'
git init -q -b main "$T/bare"
git -C "$T/bare" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i
ok "next with no state says start" '[[ "$(cd "$T/bare" && bash "$CLI" next)" == *"action: start"* ]]'
nx propose start --slug idea >/dev/null
ok "next stops while a proposal is active" '[[ "$(nx next)" == *"action: stop"* && "$(nx next)" == *proposal* ]]'
nx propose end >/dev/null
nx policy-base remove

# 7. acceptance tests: recorded, shown in the bundle, guarded by clear and next
git -C "$T/next" switch -q -c feat/acc
nx init --target main >/dev/null
echo 'exit 1' >"$T/next/t.sh"; nxc "test: acceptance"
acc=$(git -C "$T/next" rev-parse HEAD)
ok "acceptance refuses a file not in HEAD" '! nx acceptance nope.sh 2>/dev/null'
nx acceptance t.sh >/dev/null
ok "acceptance records sha and files; status shows them" \
  'nx status | jq -e --arg s "$acc" ".acceptance.sha == \$s and .acceptance.files == [\"t.sh\"]" >/dev/null'
echo 'exit 0' >"$T/next/t.sh"; nxc weaken
nx set phase=review >/dev/null; nx policy-base add >/dev/null
b=$(nx bundle)
ok "bundle shows the acceptance files and their diff" \
  'sed -n "/^## Acceptance tests/,/^## Diff/p" "$b" | grep -q "^- t.sh" && sed -n "/^## Acceptance tests/,/^## Diff/p" "$b" | grep -q "^+exit 0"'
nx review-start >/dev/null
ok "clear --reviewed refuses a changed acceptance file" '! nx clear --reviewed 2>/dev/null && [[ "$(nx get phase)" == review ]]'
ok "next names the changed acceptance file" '[[ "$(nx next)" == *"action: work"* && "$(nx next)" == *t.sh* ]]'
ok "acceptance refuses to record over a recorded set" '! nx acceptance t.sh 2>/dev/null && ! nx clear --reviewed 2>/dev/null'
nx decision --title acceptance-change --decision "weaken t.sh" --why "planner" >/dev/null
ok "an acceptance-change decision lets clear pass" 'nx clear --reviewed >/dev/null && [[ "$(nx get phase)" == push ]]'
echo 'exit 2' >"$T/next/t.sh"; nxc again
ok "the decision covers only the commit it approved" '[[ "$(nx next)" == *"action: work"* && "$(nx next)" == *t.sh* ]]'
nx policy-base remove

echo "pass=$pass fail=$fail"; rm -rf "$T"
(( fail == 0 ))
