#!/usr/bin/env bash
# SessionStart hook. When a diagnosis is active, or the current branch has
# shepherd state, load it into context, so a new or cleared session resumes
# instead of starting over. Silent otherwise.

source "$(dirname "${BASH_SOURCE[0]}")/../lib/state.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/fleet.sh"

command -v jq >/dev/null || exit 0
cli="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/shepherd.sh"

input=$(cat)
cwd=$(jq -r '.cwd // empty' <<<"$input")
[[ -n "$cwd" ]] && cd "$cwd" 2>/dev/null

context=""

if shepherd_diagnose_active; then
  writeup=$(jq -r .writeup "$(shepherd_diagnose_file)")
  kind=$(jq -r '.kind // "diagnosis"' "$(shepherd_diagnose_file)")
  skill=diagnose
  [[ "$kind" == proposal ]] && skill=propose
  context="A shepherd ${kind} is active in this worktree (write-up: ${writeup}). Edits outside the write-up and its scratch dir are blocked. Resume it with the shepherd:${skill} skill; read the write-up first.
"
fi

if lead=$(fleet_lead_record "$(jq -r '.session_id // empty' <<<"$input")"); then
  context+="A shepherd lead is active in this checkout for fleet '$(jq -r .slug "$lead")' (phase: $(jq -r .lead.phase "$lead")). Resume it with the shepherd:lead skill. Run \`$cli fleet card --fleet $(jq -r .slug "$lead")\` and act on that card. Do not read the proposal's study or a slice log.
"
fi

if shepherd_is_active && [[ "$(shepherd_get phase)" != "done" ]]; then
  dir=$(shepherd_dir)
  role=$(shepherd_get role)
  [[ -n "$role" ]] && role=", role: $role on $(shepherd_get implementer_model)"
  context+="shepherd is active on this branch (phase: $(shepherd_get phase)${role}). Resume it with the shepherd:run skill. Run \`$cli next\` and do that action. Do not read the brief, the decisions, or the diff unless that action is work.
State dir: ${dir}"
fi

[[ -n "$context" ]] || exit 0

jq -n --arg ctx "$context" \
  '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $ctx}}'
