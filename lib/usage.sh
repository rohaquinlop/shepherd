#!/usr/bin/env bash
# shepherd usage: token cost by role and model, plus review and CI quality
# signals, for one branch or a whole fleet. Reads Claude Code transcripts and
# shepherd state; writes and sends nothing. Sourced by scripts/shepherd.sh
# after lib/state.sh and lib/fleet.sh.
#
# Transcripts live in <config>/projects/<worktree path, every character
# outside [A-Za-z0-9] replaced by ->/: <session>.jsonl for a main session and
# <session>/subagents/agent-<id>.jsonl (+ .meta.json) for its subagents.
# Claude Code writes one line per content block, so one message's usage
# repeats; it is counted once per message id.
#
# Roles: a main session on the branch is the planner until its first Edit or
# Write to a file inside the worktree, or its first `set ... phase=implement`
# (whichever comes first), and the implementer from then on. A run that edits
# only through Bash and never sets that phase counts as planner throughout. A
# session that `handoff` started (its id in a "handoff to" decision) is the
# implementer from its first line. A
# shepherd:reviewer subagent is the reviewer, any other subagent is subagent,
# and the fleet lead's session is the lead.

# USD per million tokens, from the claude-api skill (SKILL.md "Current Models", cached
# 2026-11-03; shared/models.md for cache reads). Cache writes cost 1.25x input
# (5m TTL) or 2x input (1h TTL), per shared/prompt-caching.md "Economics".
# Haiku 5.5's higher rate for prompts over 100K tokens is not modeled.
USAGE_PRICES_AS_OF="2026-11-03"
USAGE_PRICES='{
  "claude-fable-5-2": {"input": 8, "output": 40, "cache_read": 0.20},
  "claude-opus-5-5": {"input": 4, "output": 20, "cache_read": 0.20},
  "claude-sonnet-5-5": {"input": 2, "output": 10, "cache_read": 0.10},
  "claude-haiku-5-5": {"input": 0.10, "output": 0.50, "cache_read": 0.01}
}'

usage_project_dir() {
  printf '%s/projects/%s' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '-')"
}

# Timestamp of the first Edit/Write to a file under WORKTREE, or the first
# phase=implement, in BRANCH's main sessions, or nothing.
usage_first_edit() {
  local dir="$1" branch="$2" wt="$3" files
  files=$(find "$dir" -maxdepth 1 -name '*.jsonl' 2>/dev/null)
  [[ -n "$files" ]] || return 0
  xargs jq -r --arg b "$branch" --arg wt "$wt/" '
    select(.type == "assistant" and .gitBranch == $b)
    | select(any(.message.content[]?; .type == "tool_use"
        and (((.name == "Edit" or .name == "Write" or .name == "NotebookEdit")
              and ((.input.file_path // .input.notebook_path // "") | startswith($wt)))
          or (.name == "Bash" and ((.input.command // "") | test("\\bset\\b[^\\n]*\\bphase=implement\\b"))))))
    | .timestamp' <<<"$files" 2>/dev/null | sort | head -n 1
}

# One JSON row per assistant line of FILE: {id, model, role, slice, usage}.
# BRANCH empty keeps every line; ROLE empty splits planner/implementer at EDIT.
usage_file_rows() {
  local file="$1" branch="$2" role="$3" edit="$4" slice="$5"
  jq -c --arg b "$branch" --arg role "$role" --arg t "$edit" --arg slice "$slice" '
    select(.type == "assistant" and .message.usage != null and (.message.model // "<synthetic>") != "<synthetic>")
    | select($b == "" or .gitBranch == $b)
    | {id: .message.id, model: .message.model, slice: $slice, usage: .message.usage,
       role: (if $role != "" then $role elif $t != "" and .timestamp >= $t then "implementer" else "planner" end)}
  ' "$file" 2>/dev/null
}

usage_subagent_rows() {
  local file="$1" branch="$2" slice="$3" role
  role=$(jq -r 'if .agentType == "shepherd:reviewer" then "reviewer" else "subagent" end' "${file%.jsonl}.meta.json" 2>/dev/null)
  usage_file_rows "$file" "$branch" "${role:-subagent}" "" "$slice"
}

# Session ids that `handoff` started, from a state dir's decisions.md.
usage_handoff_sessions() {
  awk '/^## /{h = ($0 ~ / — handoff to /); next} h && /^- \*\*Decision:\*\* session /{print $4}' "$1/decisions.md" 2>/dev/null
}

# Rows for BRANCH's sessions in WORKTREE's transcript dir.
usage_branch_rows() {
  local wt="$1" branch="$2" slice="$3" dir edit f handed role
  dir=$(usage_project_dir "$wt")
  [[ -d "$dir" ]] || return 0
  edit=$(usage_first_edit "$dir" "$branch" "$wt")
  handed=$(usage_handoff_sessions "$(usage_state_dir "$wt" "$branch")")
  for f in "$dir"/*.jsonl; do
    [[ -f "$f" ]] || continue
    role=""
    grep -qxF "$(basename "$f" .jsonl)" <<<"$handed" && role=implementer
    usage_file_rows "$f" "$branch" "$role" "$edit" "$slice"
  done
  for f in "$dir"/*/subagents/agent-*.jsonl; do
    [[ -f "$f" ]] && usage_subagent_rows "$f" "$branch" "$slice"
  done
}

usage_lead_rows() {
  local root="$1" session="$2" dir f
  dir=$(usage_project_dir "$root")
  [[ -f "$dir/$session.jsonl" ]] && usage_file_rows "$dir/$session.jsonl" "" lead "" ""
  for f in "$dir/$session"/subagents/agent-*.jsonl; do
    [[ -f "$f" ]] && usage_subagent_rows "$f" "" ""
  done
}

# Rows on stdin -> cost rows by role and model, de-duplicated by message id.
usage_cost() {
  jq -s --argjson prices "$USAGE_PRICES" '
    def r4: . * 10000 | round / 10000;
    group_by(.id) | map(.[0])
    | map(.usage as $u | {
        role, model,
        input: ($u.input_tokens // 0),
        output: ($u.output_tokens // 0),
        cache_write_5m: (if $u.cache_creation then ($u.cache_creation.ephemeral_5m_input_tokens // 0) else ($u.cache_creation_input_tokens // 0) end),
        cache_write_1h: ($u.cache_creation.ephemeral_1h_input_tokens // 0),
        cache_read: ($u.cache_read_input_tokens // 0)})
    | group_by([.role, .model])
    | map(.[0].model as $m | $prices[$m] as $p
        | {role: .[0].role, model: $m, messages: length,
           input: (map(.input) | add), output: (map(.output) | add),
           cache_write_5m: (map(.cache_write_5m) | add), cache_write_1h: (map(.cache_write_1h) | add),
           cache_read: (map(.cache_read) | add)}
        | .usd = (if $p == null then null else
            ((.input + 1.25 * .cache_write_5m + 2 * .cache_write_1h) * $p.input
             + .output * $p.output + .cache_read * $p.cache_read) / 1000000 | r4 end))'
}

# Quality signals from a branch state dir, or null when it has no state.json.
usage_quality() {
  local dir="$1"
  [[ -f "$dir/state.json" ]] || { echo null; return; }
  awk '
    function flush() { if (title != "") printf "%s\t%s\t%s\n", title, dec, why }
    /^## / { flush(); title = $0; sub(/^## [^ ]+ — /, "", title); dec = ""; why = ""; next }
    /^- \*\*Decision:\*\* / { dec = $0; sub(/^- \*\*Decision:\*\* /, "", dec); next }
    /^- \*\*Why:\*\* / { why = $0; sub(/^- \*\*Why:\*\* /, "", why); next }
    END { flush() }
  ' "$dir/decisions.md" 2>/dev/null | jq -R -s --slurpfile st "$dir/state.json" '
    [split("\n")[] | select(length > 0) | split("\t") | {title: .[0], decision: (.[1] // ""), why: (.[2] // "")}] as $d
    | ($d | map(select(.title | test("reserved")))) as $calls
    | ($d | map(select(.title | test("reserved") | not))) as $other
    | $st[0] as $s
    | {review_calls: ($calls | length),
       escalations: ($calls | map(select(.why | test("escalated:"))) | length),
       review_rounds: ($s.review_round // 1),
       findings_valid: ($other | map(select(.decision | test("^valid"; "i"))) | length),
       findings_dismissed: ($other | map(select((.title | test("dismiss"; "i")) or (.decision | test("^(dismiss|invalid)"; "i")))) | length),
       ci_rounds: ($d | map(select((.title | test("^review round [0-9]+ started")) and (.why | startswith("CI round")))) | length),
       hosted_rounds: ($s.hosted_rounds // 0),
       pr: ($s.pr // null)}'
}

usage_state_dir() {
  local wt="$1" branch="$2" gitdir
  gitdir=$(git -C "$wt" rev-parse --path-format=absolute --git-dir 2>/dev/null) || return 0
  shepherd_branch_dir "$gitdir/shepherd" "$branch"
}

usage_branch_json() {
  local branch="$1" wt cost
  wt=$(shepherd_branch_worktree "$branch")
  [[ -n "$wt" ]] || wt=$(shepherd_root)
  cost=$(usage_branch_rows "$wt" "$branch" "" | usage_cost)
  jq -n --arg b "$branch" --arg asof "$USAGE_PRICES_AS_OF" --argjson cost "$cost" \
    --argjson q "$(usage_quality "$(usage_state_dir "$wt" "$branch")")" '
    {scope: "branch", branch: $b, prices_as_of: $asof, cost: $cost,
     total_usd: ($cost | map(.usd // 0) | add // 0 | . * 10000 | round / 10000), quality: $q}'
}

usage_fleet_json() {
  local record n wt branch rows="" slices="[]" cost q lead_root lead_session
  record=$(fleet_record "$1") || exit 1
  while IFS=$'\t' read -r n wt branch; do
    cost=$(usage_branch_rows "$wt" "$branch" "$n")
    rows+="$cost"$'\n'
    q=$(usage_quality "$(usage_state_dir "$wt" "$branch")")
    slices=$(jq -c --arg n "$n" --arg b "$branch" --argjson q "$q" --argjson c "$(usage_cost <<<"$cost")" \
      '. + [{slice: $n, branch: $b, total_usd: ($c | map(.usd // 0) | add // 0 | . * 10000 | round / 10000), quality: $q}]' <<<"$slices")
  done < <(jq -r '.slices | to_entries[] | select(.value.worktree != null and .value.branch != null)
    | [.key, .value.worktree, .value.branch] | @tsv' "$record")
  lead_root=$(jq -r '.lead.root // empty' "$record")
  lead_session=$(jq -r '.lead.session // empty' "$record")
  [[ -n "$lead_root" && -n "$lead_session" ]] && rows+=$(usage_lead_rows "$lead_root" "$lead_session")
  cost=$(usage_cost <<<"$rows")
  jq -n --arg f "$(jq -r .slug "$record")" --arg asof "$USAGE_PRICES_AS_OF" --argjson cost "$cost" --argjson s "$slices" '
    {scope: "fleet", fleet: $f, prices_as_of: $asof, cost: $cost,
     total_usd: ($cost | map(.usd // 0) | add // 0 | . * 10000 | round / 10000),
     slices: ($s | sort_by(.slice | tonumber))}'
}

usage_text() {
  local out="$1"
  jq -r '"usage: \(.scope) \(.branch // .fleet) (prices as of \(.prices_as_of))"' <<<"$out"
  jq -r '(["role", "model", "msgs", "input", "output", "write_5m", "write_1h", "read", "usd"] | @tsv),
    (.cost[] | [.role, .model, .messages, .input, .output, .cache_write_5m, .cache_write_1h, .cache_read, (.usd // "?")] | @tsv)' \
    <<<"$out" | column -t -s $'\t'
  jq -r '
    def q: if . == null then "no state"
      else "reviews \(.review_calls) (escalated \(.escalations)), rounds \(.review_rounds), findings \(.findings_valid) valid / \(.findings_dismissed) dismissed, CI rounds \(.ci_rounds), hosted rounds \(.hosted_rounds)" end;
    "total usd: \(.total_usd)",
    if .scope == "branch" then "quality: \(.quality | q)"
    else (.slices[] | "slice-\(.slice) \(.branch): usd \(.total_usd); \(.quality | q)") end' <<<"$out"
}

cmd_usage() {
  local fleet="" branch="" json="" out
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --fleet) [[ -n "${2:-}" ]] || die "usage --fleet SLUG"; fleet="$2"; shift 2 ;;
      --branch) [[ -n "${2:-}" ]] || die "usage --branch BRANCH"; branch="$2"; shift 2 ;;
      --json) json=1; shift ;;
      *) die "usage [--fleet SLUG | --branch BRANCH] [--json]" ;;
    esac
  done
  [[ -z "$fleet" || -z "$branch" ]] || die "usage: --fleet and --branch are exclusive"
  if [[ -n "$fleet" ]]; then
    out=$(usage_fleet_json "$fleet") || exit 1
  else
    out=$(usage_branch_json "${branch:-$(shepherd_branch)}") || exit 1
  fi
  if [[ -n "$json" ]]; then
    jq -S . <<<"$out"
  else
    usage_text "$out"
  fi
}
