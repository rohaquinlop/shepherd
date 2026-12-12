#!/usr/bin/env bash
# shepherd usage on fixture transcripts and a fixture state dir: duplicate
# usage lines, the planner/implementer split, a reviewer subagent, quality
# signals from decisions.md, the --json shape, and a fleet with its lead.
# usage: bash tests/usage.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"; CLI="$REPO/scripts/shepherd.sh"
T=$(cd "$(mktemp -d)" && pwd -P); pass=0; fail=0
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
sh() { (cd "$R" && CLAUDE_CONFIG_DIR="$T/cfg" bash "$CLI" "$@"); }
msg() {
  jq -nc --arg id "$1" --arg model "$2" --arg ts "$3" --arg b "$4" --argjson u "$5" --argjson c "${6:-[]}" \
    '{type: "assistant", timestamp: $ts, gitBranch: $b, message: {id: $id, model: $model, usage: $u, content: $c}}'
}

R="$T/r"
git init -q -b main "$R"; git -C "$R" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$R" switch -q -c feat/x
sh init --target main >/dev/null 2>&1
P="$T/cfg/projects/$(printf '%s' "$R" | tr -c 'A-Za-z0-9' '-')"
mkdir -p "$P/s1/subagents"

write="[{\"type\": \"tool_use\", \"name\": \"Write\", \"input\": {\"file_path\": \"$R/a.txt\"}}]"
outside='[{"type": "tool_use", "name": "Write", "input": {"file_path": "/tmp/brief.md"}}]'
{
  msg m1 claude-opus-5-5 2026-12-01T00:00:01Z feat/x \
    '{"input_tokens": 10, "output_tokens": 100, "cache_creation_input_tokens": 1000, "cache_creation": {"ephemeral_5m_input_tokens": 0, "ephemeral_1h_input_tokens": 1000}, "cache_read_input_tokens": 2000}' "$outside"
  msg m1 claude-opus-5-5 2026-12-01T00:00:01Z feat/x \
    '{"input_tokens": 10, "output_tokens": 100, "cache_creation_input_tokens": 1000, "cache_creation": {"ephemeral_5m_input_tokens": 0, "ephemeral_1h_input_tokens": 1000}, "cache_read_input_tokens": 2000}'
  msg m2 claude-opus-5-5 2026-12-01T00:00:02Z feat/x \
    '{"input_tokens": 1, "output_tokens": 50, "cache_creation_input_tokens": 500, "cache_read_input_tokens": 0}' "$write"
  msg m3 claude-opus-5-5 2026-12-01T00:00:03Z feat/x '{"input_tokens": 2, "output_tokens": 10, "cache_read_input_tokens": 3000}'
  msg m4 claude-opus-5-5 2026-12-01T00:00:04Z main '{"input_tokens": 999, "output_tokens": 999}'
  msg m5 '<synthetic>' 2026-12-01T00:00:05Z feat/x '{"input_tokens": 0, "output_tokens": 0}'
} >"$P/s1.jsonl"
r1=$(msg r1 claude-haiku-5-5 2026-12-01T00:00:02Z feat/x \
  '{"input_tokens": 100, "output_tokens": 200, "cache_creation": {"ephemeral_5m_input_tokens": 1000, "ephemeral_1h_input_tokens": 0}, "cache_read_input_tokens": 0}')
printf '%s\n%s\n' "$r1" "$r1" >"$P/s1/subagents/agent-a.jsonl"
echo '{"agentType": "shepherd:reviewer"}' >"$P/s1/subagents/agent-a.meta.json"

sh decision --title "pre-push review 1 of 3 reserved at aaa" --decision "dispatched; model default" --why "tree t1"
sh decision --title "review 1 finding 1" --decision "valid: missing check" --why "reviewer"
sh decision --title "Review 1 #2 race: dismissed" --decision "no lock added" --why "no overlap"
sh decision --title "finding rules" --decision "a finding marked dismissed in prose" --why "not a triage entry"
sh decision --title "pre-push review 2 of 3 reserved at bbb" --decision "dispatched; model opus" --why "tree t2; escalated: design finding"
sh decision --title "review round 2 started" --decision "budget reset to 0 of 1" --why "CI round on PR #5"
sh set review_round:=2 hosted_rounds:=1 pr:=5

# 1-4. de-duplicated tokens, roles, subagent model, quality, stable --json
cat >"$T/expected.json" <<'EOF'
{
  "branch": "feat/x",
  "cost": [
    {"cache_read": 3000, "cache_write_1h": 0, "cache_write_5m": 500, "input": 3, "messages": 2, "model": "claude-opus-5-5", "output": 60, "role": "implementer", "usd": 0.0043},
    {"cache_read": 2000, "cache_write_1h": 1000, "cache_write_5m": 0, "input": 10, "messages": 1, "model": "claude-opus-5-5", "output": 100, "role": "planner", "usd": 0.0104},
    {"cache_read": 0, "cache_write_1h": 0, "cache_write_5m": 1000, "input": 100, "messages": 1, "model": "claude-haiku-5-5", "output": 200, "role": "reviewer", "usd": 0.0002}
  ],
  "prices_as_of": "2026-11-03",
  "quality": {"ci_rounds": 1, "escalations": 1, "findings_dismissed": 1, "findings_valid": 1, "hosted_rounds": 1, "pr": 5, "review_calls": 2, "review_rounds": 2},
  "scope": "branch",
  "total_usd": 0.0149
}
EOF
sh usage --json >"$T/got.json"
ok "--json matches the expected file" 'diff <(jq -S . "$T/expected.json") "$T/got.json"'
ok "a duplicated message counts once" '[[ $(jq ".cost[] | select(.role == \"planner\") | .messages" "$T/got.json") == 1 ]]'
ok "the reviewer subagent keeps its model" '[[ $(jq -r ".cost[] | select(.role == \"reviewer\") | .model" "$T/got.json") == claude-haiku-5-5 ]]'
ok "--json is identical across runs" 'sh usage --json | cmp -s - "$T/got.json"'
ok "text output has the total" 'sh usage | grep -qx "total usd: 0.0149"'

# 5. a run that edits through Bash splits at phase=implement
phase='[{"type": "tool_use", "name": "Bash", "input": {"command": "bash $S set phase=implement"}}]'
{
  msg y1 claude-opus-5-5 2026-12-02T00:00:01Z feat/y '{"input_tokens": 1}'
  msg y2 claude-opus-5-5 2026-12-02T00:00:02Z feat/y '{"input_tokens": 1}' "$phase"
  msg y3 claude-opus-5-5 2026-12-02T00:00:03Z feat/y '{"input_tokens": 1}'
} >"$P/s2.jsonl"
ok "phase=implement starts the implementer" \
  '[[ $(sh usage --branch feat/y --json | jq -c "[[.cost[] | [.role, .messages]], .quality]") == "[[[\"implementer\",2],[\"planner\",1]],null]" ]]'

# 5b. a session started by handoff is the implementer from its first message
msg h1 claude-sonnet-5-5 2026-12-01T00:00:00Z feat/x '{"input_tokens": 1}' >"$P/impl1.jsonl"
sh decision --title "handoff to sonnet" --decision "session impl1" --why "contained slice"
ok "a handed-off session counts as implementer" \
  '[[ $(sh usage --json | jq -c "[.cost[] | select(.model == \"claude-sonnet-5-5\") | [.role, .messages]]") == "[[\"implementer\",1]]" ]]'
rm "$P/impl1.jsonl"

# 6. fleet: slices plus the lead session
mkdir -p "$R/.git/shepherd/_fleet"
jq -n --arg r "$R" '{slug: "f", lead: {root: $r, session: "lead1"},
  slices: {"1": {worktree: $r, branch: "feat/x"}, "2": {worktree: null, branch: null}}}' >"$R/.git/shepherd/_fleet/f.json"
msg l1 claude-sonnet-5-5 2026-12-01T00:00:09Z main '{"input_tokens": 1000, "output_tokens": 100}' >"$P/lead1.jsonl"
sh usage --fleet f --json >"$T/fleet.json"
ok "fleet counts the lead under its role" '[[ $(jq ".cost[] | select(.role == \"lead\") | .usd" "$T/fleet.json") == 0.003 ]]'
ok "fleet lists started slices only" '[[ $(jq -c "[.slices[].slice]" "$T/fleet.json") == "[\"1\"]" ]]'
ok "fleet total adds the lead" '[[ $(jq .total_usd "$T/fleet.json") == 0.0179 ]]'
ok "an unknown fleet fails" '! sh usage --fleet nope >/dev/null 2>&1'

rm -rf "$T"
echo "pass=$pass fail=$fail"
(( fail == 0 ))
