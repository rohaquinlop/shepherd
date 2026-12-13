#!/usr/bin/env bash
# Fleet: run a proposal's slices as parallel shepherd:run sessions, one per
# git worktree. Sourced after lib/state.sh by scripts/shepherd.sh and the hooks.
#
# The record lives in the common git dir, so every worktree sees the same one:
#   shepherd/_fleet/<slug>.json        dispatch; slices: title, depends, files, implementer, effort, base, branch, worktree, session, dispatch, stack
#   shepherd/_fleet/worktrees/<slug>-slice-N/   the slice's worktree
#
# A dependent slice is stacked: it starts once each dependency is merged or
# ready (phase done with a PR), with at most one unmerged dependency, whose
# branch becomes its base. A file shared with a ready or landed transitive
# dependency is already on that base, so it does not block the slice.
# A finished slice (phase done, no PR) with no commits
# ahead of its base counts as merged. From the desktop app, every slice gets a
# worktree and a session at start, since the app starts sessions only on the
# user's turn; a slice that cannot run yet waits in its session behind a closed
# gate (`fleet gate`) until `fleet next` opens it. Status is read live from
# `claude agents --json`, each worktree's shepherd state, and `gh`; nothing here
# calls a model.

FLEET_RANK='{"ready":0,"input":1,"finished":2,"stalled":3,"running":4,"gated":5,"pending":6,"merged":7}'
FLEET_EFFORT='^(low|medium|high|xhigh|max)$'
FLEET_LANDED='def landed: .category == "merged" or (.category == "finished" and .commits == 0);'

fleet_dir() { printf '%s/_fleet' "$(shepherd_common_base)"; }

# Applies a jq filter to a record under a lock: the background `fleet wait`
# writes `.seen` while the lead writes `.lead`, so an unlocked write can drop
# the other one.
fleet_write() {
  local record="$1" tmp rc=1
  shift
  shepherd_lock "$record.lock" 2>/dev/null || { echo "shepherd: fleet record $record is locked by another write" >&2; return 1; }
  tmp=$(mktemp "$record.XXXXXX") && jq "$@" "$record" >"$tmp" && mv "$tmp" "$record" && rc=0
  (( rc == 0 )) || rm -f "$tmp"
  rm -rf "$record.lock"
  return "$rc"
}

fleet_record() {
  local slug="$1" dir files
  dir=$(fleet_dir)
  if [[ -n "$slug" ]]; then
    [[ -f "$dir/$slug.json" ]] || die "no fleet '$slug'"
    printf '%s/%s.json' "$dir" "$slug"
    return
  fi
  files=$(find "$dir" -maxdepth 1 -name '*.json' 2>/dev/null)
  [[ -n "$files" ]] || die "no fleet started; run \`shepherd fleet start <proposal>\`"
  (( $(wc -l <<<"$files") == 1 )) || die "several fleets; pass --fleet <slug>: $(xargs -n1 basename <<<"$files" | sed 's/\.json$//' | xargs)"
  printf '%s' "$files"
}

# One TSV row per slice: number, title, dependency numbers, files (comma-joined),
# implementer model, effort, and ok|bad. bad means the slice heading has no
# Depends on line or no Files line.
fleet_parse() {
  awk '
    function flush() {
      if (n == "") return
      printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", n, title, deps, files, model, effort, (has_dep && has_files ? "ok" : "bad")
    }
    /^### slice-[0-9]+:/ {
      flush()
      n = $2; sub(/^slice-/, "", n); sub(/:$/, "", n)
      title = $0; sub(/^### slice-[0-9]+:[ \t]*/, "", title)
      deps = ""; files = ""; model = ""; effort = ""; has_dep = 0; has_files = 0; next
    }
    n != "" && /^- \*\*Depends on:\*\*/ {
      has_dep = 1
      line = $0
      while (match(line, /slice-[0-9]+/)) {
        d = substr(line, RSTART + 6, RLENGTH - 6)
        deps = deps (deps == "" ? "" : ",") d
        line = substr(line, RSTART + RLENGTH)
      }
    }
    n != "" && /^- \*\*Files:\*\*/ {
      has_files = 1
      line = $0
      while (match(line, /`[^`]+`/)) {
        f = substr(line, RSTART + 1, RLENGTH - 2)
        files = files (files == "" ? "" : ",") f
        line = substr(line, RSTART + RLENGTH)
      }
    }
    n != "" && /^- \*\*Implementer:\*\*/ {
      line = $0; sub(/^- \*\*Implementer:\*\*/, "", line); gsub(/`/, "", line)
      split(line, w)
      model = w[1]
      if (w[2] == "effort") effort = w[3]
    }
    /^###? / && n != "" { flush(); n = "" }
    END { flush() }
  ' "$1"
}

fleet_agents() { command claude agents --json --all 2>/dev/null || die "\`claude agents --json\` failed"; }

fleet_live() {
  local agents
  agents=$(command claude agents --json 2>/dev/null) || die "\`claude agents --json\` failed"
  jq -e --arg s "$1" 'any(.[]; .sessionId == $s)' >/dev/null <<<"$agents"
}

fleet_halt() {
  fleet_live "$1" || return 0
  command claude stop "${1:0:8}" >/dev/null 2>&1 || die "cannot stop session ${1:0:8}"
}

# Live view of every slice as a JSON array, ranked.
fleet_rows() {
  local record="$1" agents='[]' n wt state branch pr pr_state commits rows="[]"
  if jq -e 'any(.slices[]; .session != null and .dispatch != "external")' "$record" >/dev/null; then
    agents=$(fleet_agents) || exit 1
  fi
  for n in $(jq -r '.slices | keys[]' "$record" | sort -n); do
    wt=$(jq -r --arg n "$n" '.slices[$n].worktree // empty' "$record")
    state='{}'; branch=""; pr_state=""; commits=""
    if [[ -n "$wt" && -d "$wt" ]]; then
      state=$(cd "$wt" && f=$(shepherd_state_file) && [[ -f "$f" ]] && cat "$f" || echo '{}')
      branch=$(git -C "$wt" branch --show-current 2>/dev/null)
      pr=$(jq -r '.pr // empty' <<<"$state")
      [[ -n "$pr" ]] && pr_state=$(cd "$wt" && gh pr view "$pr" --json state -q .state 2>/dev/null)
      [[ -z "$pr" && "$(jq -r '.phase // empty' <<<"$state")" == done ]] &&
        commits=$(git -C "$wt" rev-list --count "$(jq -r --arg n "$n" '.slices[$n].base' "$record")..HEAD" 2>/dev/null)
    fi
    rows=$(jq --arg n "$n" --argjson state "$state" --argjson agents "$agents" \
      --arg branch "$branch" --arg pr_state "$pr_state" --argjson commits "${commits:-null}" \
      --slurpfile rec "$record" --argjson rank "$FLEET_RANK" '
      ($rec[0].slices[$n]) as $s
      | ([$agents[] | select(.sessionId == $s.session)][0] // null) as $a
      | ($state.phase // null) as $phase
      | (if $pr_state == "MERGED" then "merged"
         elif $s.session == null then "pending"
         elif $s.gate == "closed" then "gated"
         elif $phase == "done" and ($state.pr != null) then "ready"
         elif $phase == "done" then "finished"
         elif $phase == "waiting_user" then "input"
         elif $s.dispatch != "external" and ($a == null or $a.state == "blocked") then "stalled"
         else "running" end) as $cat
      | . + [{slice: ($n | tonumber), title: $s.title, category: $cat, rank: $rank[$cat],
              phase: $phase, pr: ($state.pr // null), question: ($state.question // null), commits: $commits,
              branch: (if $branch == "" then $s.branch else $branch end), base: $s.base, target: $rec[0].target,
              session: $s.session, dispatch: ($s.dispatch // null), agent: ($a.state // null),
              depends: $s.depends, files: $s.files}]
      ' <<<"$rows")
  done
  jq 'sort_by(.rank, .slice)' <<<"$rows"
}

# Base for a pending slice, or empty when it cannot start yet.
fleet_base() {
  local rows="$1" n="$2" target="$3"
  jq -r --argjson n "$n" --arg target "$target" "$FLEET_LANDED"'
    def ancestors($by; $ids):
      ([$ids[] | ($by[tostring].depends // [])[]] | unique) as $next
      | if ($next - $ids | length) == 0 then $ids
        else ancestors($by; ($ids + $next | unique))
        end;
    (map({key: (.slice | tostring), value: .}) | from_entries) as $by
    | $by[$n | tostring] as $s
    | [$s.depends[] | $by[tostring]] as $deps
    | ancestors($by; ($s.depends // [])) as $anc
    | if any($deps[]; (landed or .category == "ready") | not) then empty
      elif ([$deps[] | select(.category == "ready")] | length) > 1 then empty
      elif any(.[]; .category != "pending" and .category != "gated" and (landed | not) and .slice != $n
               and (.slice as $x | $anc | index($x) | not)
               and ((.files - (.files - $s.files)) | length) > 0) then empty
      else ([$deps[] | select(.category == "ready") | .branch][0] // $target) end
  ' <<<"$rows"
}

# Session id of the background job named $1 that started at or after epoch
# second $2. `claude --bg` picks the id itself and can exit 0 without starting a
# job, so the job is looked up by its name until it shows up or time runs out.
fleet_await_session() {
  local name="$1" since="$2" timeout="${SHEPHERD_FLEET_START_TIMEOUT:-30}" start=$SECONDS session
  while :; do
    session=$(command claude agents --json --all 2>/dev/null | jq -r --arg name "$name" --argjson since "$since" '
      [.[] | select(.name == $name and (.startedAt // 0) >= $since * 1000)] | sort_by(.startedAt) | last | .sessionId // empty' 2>/dev/null)
    [[ -n "$session" ]] && { printf '%s' "$session"; return 0; }
    (( SECONDS - start < timeout )) || return 1
    sleep 1
  done
}

fleet_bg() {
  local wt="$1" name="$2" prompt="$3" since
  since=$(date +%s)
  (cd "$wt" && command claude --bg -n "$name" "${@:4}" "$prompt" >/dev/null) && fleet_await_session "$name" "$since"
}

fleet_ref() {
  if git rev-parse --verify -q "origin/$1" >/dev/null; then printf 'origin/%s' "$1"; else printf '%s' "$1"; fi
}

fleet_dispatch() {
  local record="$1" n="$2" base="$3" mode="$4" gate="${5:-}" slug proposal branch wt name session
  slug=$(jq -r .slug "$record")
  proposal=$(jq -r .proposal "$record")
  branch="fleet/$slug/slice-$n"
  wt="$(fleet_dir)/worktrees/$slug-slice-$n"
  name="shepherd-$slug-slice-$n"
  git worktree add -q -b "$branch" "$wt" "$(fleet_ref "$base")" || die "cannot create worktree for slice-$n"
  # Recorded before the start, so the session's own `fleet self` finds it. The
  # job name holds the session's place until its real id is known (or, for an
  # external slice, until `fleet bind`).
  if ! fleet_write "$record" --arg n "$n" --arg base "$base" --arg branch "$branch" --arg wt "$wt" --arg session "$name" \
    --arg mode "$mode" --arg gate "$gate" '.slices[$n] += {base: $base, branch: $branch, worktree: $wt, session: $session}
      + (if $mode == "external" then {dispatch: "external"} else {} end)
      + (if $gate == "" then {} else {gate: $gate} end)'; then
    git worktree remove --force "$wt"
    git branch -D -q "$branch"
    die "cannot write the fleet record"
  fi
  if [[ "$mode" == external ]]; then
    printf 'slice-%s\t%s\t%s\n' "$n" "$wt" "/shepherd:run $proposal#slice-$n"
    return
  fi
  if ! session=$(fleet_bg "$wt" "$name" "/shepherd:run $proposal#slice-$n"); then
    fleet_write "$record" --arg n "$n" '.slices[$n] += {base: null, branch: null, worktree: null, session: null}' \
      || echo "shepherd: set .slices[\"$n\"].base, .branch, .worktree, and .session to null in $record, or slice-$n never starts" >&2
    git worktree remove --force "$wt"
    git branch -D -q "$branch"
    die "cannot start the session for slice-$n; if a job named $name shows up later, stop it"
  fi
  fleet_write "$record" --arg n "$n" --arg session "$session" '.slices[$n].session = $session' \
    || die "slice-$n runs as session $session; set .slices[\"$n\"].session to it in $record"
  echo "dispatched slice-$n on $base ($wt)"
}

# Moves a gated slice's idle worktree onto its base and opens the gate. A
# worktree with changes stays closed, so no edit is dropped.
fleet_open() {
  local record="$1" n="$2" base="$3" wt
  wt=$(jq -r --arg n "$n" '.slices[$n].worktree' "$record")
  if [[ -n "$(git -C "$wt" status --porcelain 2>/dev/null)" ]]; then
    echo "slice-$n stays gated: $wt has changes"
    return 1
  fi
  git -C "$wt" reset -q --hard "$(fleet_ref "$base")" || { echo "slice-$n stays gated: cannot move it onto $base"; return 1; }
  fleet_write "$record" --arg n "$n" --arg base "$base" '.slices[$n] += {base: $base, gate: "open"}' || die "cannot write the fleet record"
  echo "opened slice-$n on $base"
}

fleet_bind() {
  local record="$1" n="$2" ref="$3"
  [[ -n "$n" && -n "$ref" ]] || die "fleet bind <slice> <session-ref>"
  jq -e --arg n "$n" '.slices[$n].dispatch == "external"' "$record" >/dev/null || die "slice-$n is not an external slice"
  fleet_write "$record" --arg n "$n" --arg ref "$ref" '.slices[$n].session = $ref' || die "cannot write the fleet record"
}

fleet_cli_session() {
  local record="$1" n="$2" session
  jq -e --arg n "$n" '.slices[$n].dispatch == "external"' "$record" >/dev/null \
    && die "slice-$n is an external session; open it where it runs"
  session=$(jq -r --arg n "$n" '.slices[$n].session // empty' "$record")
  [[ -n "$session" ]] || die "slice-$n has not started"
  [[ "$session" == "shepherd-$(jq -r .slug "$record")-slice-$n" ]] && die "slice-$n is still starting"
  printf '%s' "${session:0:8}"
}

fleet_logs() {
  local record="$1" n="$2" lines=200 session
  if [[ "$3" == "--tail" ]]; then
    [[ "$4" =~ ^[0-9]+$ ]] || die "fleet logs <slice> [--tail N]"
    lines="$4"
  fi
  session=$(fleet_cli_session "$record" "$n") || exit 1
  command claude logs "$session" | tail -n "$lines"
}

fleet_attach() {
  local record="$1" n="$2" session
  session=$(fleet_cli_session "$record" "$n") || exit 1
  echo "claude attach $session"
}

fleet_slices() {
  local parsed bad
  parsed=$(fleet_parse "$1")
  bad=$(awk -F '\t' '$7 == "bad" { printf "slice-%s ", $1 }' <<<"$parsed")
  [[ -z "${bad// /}" ]] || die "missing Depends on or Files line: ${bad% }"
  bad=$(awk -F '\t' -v re="$FLEET_EFFORT" '$6 != "" && $6 !~ re { printf "slice-%s: unknown effort %s; ", $1, $6 }' <<<"$parsed")
  [[ -z "$bad" ]] || die "${bad%; } (use low, medium, high, xhigh, or max)"
  jq -Rn '
    [inputs | split("\t") | {key: .[0], value: {
      title: .[1],
      depends: (if .[2] == "" then [] else (.[2] | split(",") | map(tonumber)) end),
      files: (if .[3] == "" then [] else (.[3] | split(",")) end),
      implementer: (if .[4] == "" then null else .[4] end),
      effort: (if .[5] == "" then null else .[5] end),
      base: null, branch: null, worktree: null, session: null}}] | from_entries' <<<"$parsed"
}

fleet_missing() {
  jq -r '(keys) as $k | [.[].depends[] | tostring | select(. as $d | $k | index($d) | not)] | unique | map("slice-" + .) | join(", ")' <<<"$1"
}

# A started slice stays as recorded: its session has already read the proposal.
# A gated slice keeps its session and worktree but takes the new title,
# dependencies, files, and implementer: its session reads the proposal only once the gate opens.
fleet_sync() {
  local record="$1" proposal slices missing merge
  proposal=$(jq -r .proposal "$record")
  [[ -f "$proposal" ]] || die "proposal $proposal is gone"
  slices=$(fleet_slices "$proposal")
  merge='$s + .slices | with_entries(if $s[.key] == null then .
    elif .value.session == null then .value = $s[.key]
    elif .value.gate == "closed" then .value += ($s[.key] | {title, depends, files, implementer, effort})
    else . end)'
  missing=$(fleet_missing "$(jq --argjson s "$slices" "$merge" "$record")")
  [[ -z "$missing" ]] || die "unknown dependency: $missing"
  fleet_write "$record" --argjson s "$slices" ".slices = ($merge)" || die "cannot write the fleet record"
}

fleet_next() {
  local record="$1" mode max target rows n base active dispatched=0 skip=" "
  fleet_sync "$record"
  mode=$(fleet_mode "$record")
  max=$(jq -r '.max // 3' "$record")
  target=$(jq -r .target "$record")
  git fetch -q origin 2>/dev/null
  while :; do
    rows=$(fleet_rows "$record") || exit 1
    active=$(jq '[.[] | select(.category == "running" or .category == "input" or .category == "stalled")] | length' <<<"$rows")
    (( active < max )) || break
    base=""
    for n in $(jq -r '.[] | select(.category == "pending" or .category == "gated") | .slice' <<<"$rows" | sort -n); do
      [[ "$skip" == *" $n "* ]] && continue
      base=$(fleet_base "$rows" "$n" "$target")
      [[ -n "$base" ]] && break
    done
    [[ -n "$base" ]] || break
    if jq -e --arg n "$n" '.slices[$n].gate == "closed"' "$record" >/dev/null; then
      fleet_open "$record" "$n" "$base" || { skip+="$n "; continue; }
    else
      fleet_dispatch "$record" "$n" "$base" "$mode"
    fi
    dispatched=$((dispatched + 1))
  done
  (( dispatched > 0 )) || echo "nothing to dispatch"
}

fleet_start() {
  local proposal="$1" max=3 mode=bg slug record dir slices missing n
  shift
  while (( $# )); do
    case "$1" in
      --max) [[ -n "$2" ]] || die "--max takes a number"; max="$2"; shift 2 ;;
      *) die "unknown option $1" ;;
    esac
  done
  [[ -f "$proposal" ]] || die "fleet start <proposal> [--max N]"
  proposal=$(cd "$(dirname "$proposal")" && pwd -P)/$(basename "$proposal")
  slug=$(basename "$proposal" .md)
  dir=$(fleet_dir)
  record="$dir/$slug.json"
  [[ -f "$record" ]] && die "fleet '$slug' already started; use \`shepherd fleet next\`"
  slices=$(fleet_slices "$proposal")
  [[ "$slices" != "{}" ]] || die "no \`### slice-N:\` sections in $proposal"
  missing=$(fleet_missing "$slices")
  [[ -z "$missing" ]] || die "unknown dependency: $missing"
  [[ "${CLAUDE_CODE_ENTRYPOINT:-}" == claude-desktop ]] && mode=external
  mkdir -p "$dir/worktrees"
  jq -n --arg slug "$slug" --arg proposal "$proposal" --arg target "$(shepherd_target_branch)" \
    --argjson max "$max" --arg now "$(shepherd_now)" --argjson slices "$slices" \
    --arg mode "$mode" \
    '{slug: $slug, proposal: $proposal, target: $target, max: $max, created: $now, dispatch: $mode, slices: $slices}' \
    >"$record.tmp" && mv "$record.tmp" "$record" || die "cannot write the fleet record"
  if [[ "$mode" == external ]]; then
    for n in $(jq -r 'keys[]' <<<"$slices" | sort -n); do
      fleet_dispatch "$record" "$n" "$(jq -r .target "$record")" external closed
    done
  fi
  fleet_next "$record"
}

fleet_mode() { jq -r '.dispatch // "bg"' "$1"; }

fleet_watch() {
  if [[ "$(fleet_mode "$1")" == external ]]; then echo "watch slices: the desktop app sidebar"
  else echo "watch slices: run \`claude agents\` in a terminal"; fi
}

fleet_status() {
  local record="$1" json="$2" rows
  rows=$(fleet_rows "$record") || exit 1
  if [[ "$json" == "--json" ]]; then
    jq 'map(del(.rank))' <<<"$rows"
    return
  fi
  fleet_watch "$record"
  jq -r '.[] | [("slice-" + (.slice | tostring)), .category, (.phase // "-"),
    (if .pr then "#" + (.pr | tostring) else "-" end), (.branch // "-"), (.question // "")] | @tsv' <<<"$rows"
}

# Runs "$@" every SHEPHERD_FLEET_INTERVAL seconds until it succeeds (0) or
# $1 seconds pass (1).
fleet_poll() {
  local timeout="$1" interval="${SHEPHERD_FLEET_INTERVAL:-30}" start=$SECONDS
  shift
  while :; do
    "$@" && return 0
    (( SECONDS - start < timeout )) || return 1
    sleep "$interval"
  done
}

fleet_snapshot() {
  jq -c 'map({slice, category, phase, pr, question}) | sort_by(.slice)' <<<"$1"
}

# True when a slice the lead must retarget (input or ready) sits on the branch
# of a merged slice.
fleet_stacked() {
  jq -e '[.[] | select(.category == "merged") | .branch] as $m
    | any(.[]; (.category == "input" or .category == "ready") and (.base as $b | any($m[]; . == $b)))' <<<"$1" >/dev/null
}

# Prints each pending slice that cannot start now but could once every ready
# slice is merged: only the user's merge moves it.
fleet_merge_blocked() {
  local rows="$1" target merged n
  target=$(jq -r '.[0].target' <<<"$rows")
  merged=$(jq -c 'map(if .category == "ready" then .category = "merged" else . end)' <<<"$rows")
  for n in $(jq -r '.[] | select(.category == "pending") | .slice' <<<"$rows"); do
    [[ -z "$(fleet_base "$rows" "$n" "$target")" && -n "$(fleet_base "$merged" "$n" "$target")" ]] && echo "$n"
  done
}

# True when the changes need no judgment: every one is a move to ready or
# merged, no slice is stacked on a merged branch, no pending slice waits only
# on a merge, `fleet next` printed no app start line, and the fleet did not
# just become all ready, merged, or finished, nor all landed.
fleet_mechanical() {
  local changed="$1" rows="$2" old="$3" out="$4"
  ! grep -Evq ' -> (ready|merged)/' <<<"$changed" || return 1
  ! fleet_stacked "$rows" || return 1
  [[ -z "$(fleet_merge_blocked "$rows")" ]] || return 1
  [[ "$out" != *$'\t'* ]] || return 1
  jq -en --argjson a "$old" --argjson b "$rows" "$FLEET_LANDED"'
    def done: length > 0 and all(.[]; .category == "ready" or .category == "merged" or .category == "finished");
    ($b | done) as $now
    | ($now and ($a | done | not)) or ($b | all(.[]; landed))
    | not' >/dev/null
}

# Links each slice that just turned ready into a GitHub stack on the open PR of
# the slice whose branch is its base, and records that PR as `.stack`. It
# passes PR numbers only, so `gh stack link` pushes nothing; it never runs any
# other `gh stack` command.
fleet_link() {
  local record="$1" rows="$2" changed="$3" n prs wt
  for n in $(sed -En 's/^slice-([0-9]+): .* -> ready\/.*/\1/p' <<<"$changed"); do
    jq -e --arg n "$n" '.slices[$n].stack == null' "$record" >/dev/null || continue
    prs=$(jq -r --argjson n "$n" 'first(.[] | select(.slice == $n)) as $s
      | first(.[] | select(.slice != $n and .branch == $s.base and .pr != null and .category != "merged"))
      | "\(.pr) \($s.pr)"' <<<"$rows")
    [[ -n "$prs" ]] || continue
    wt=$(jq -r --arg n "$n" '.slices[$n].worktree' "$record")
    if (cd "$wt" && gh stack link "${prs%% *}" "${prs#* }" >/dev/null 2>&1); then
      fleet_write "$record" --arg n "$n" --argjson pr "${prs%% *}" '.slices[$n].stack = $pr' || exit 1
      echo "linked slice-$n: #${prs#* } on #${prs%% *}"
    else
      echo "note: \`gh stack link ${prs}\` failed; slice-$n stays on its plain PR base"
    fi
  done
}

# Prints the changes that need the lead since `seen` (set by fleet_wait). A
# move to ready or merged runs `fleet next` here and prints what it started;
# it wakes the lead only when fleet_mechanical says it needs judgment.
fleet_changed() {
  local record="$1" rows now_rows changed old="$seen" out="" next
  rows=$(fleet_rows "$record") || exit 1
  now_rows=$(fleet_snapshot "$rows")
  [[ "$now_rows" != "$seen" ]] || return 1
  # Only a category change, or a new question while input, needs the lead;
  # a phase or PR change inside a category is recorded but stays quiet.
  changed=$(jq -rn --argjson a "$seen" --argjson b "$now_rows" '
    [$b[] as $r | (first($a[] | select(.slice == $r.slice)) // {category: "new"}) as $o
     | select($o.category != $r.category or ($r.category == "input" and $o.question != $r.question))
     | "slice-\($r.slice): \($o.category)/\($o.phase // "-") -> \($r.category)/\($r.phase // "-")"] | .[]')
  seen=$now_rows
  fleet_save_seen "$record" "$seen"
  # The lead's own dispatches, gate openings, answers, and re-plans move a
  # slice from new, pending, gated, input, or ready to running, pending, or
  # gated; those do not wake it.
  changed=$(grep -Ev '^slice-[0-9]+: (new|pending|gated|input|ready)/[^ ]* -> (running|pending|gated)/' <<<"$changed")
  [[ -n "$changed" ]] || return 1
  out=$(fleet_link "$record" "$rows" "$changed") || exit 1
  if grep -Eq ' -> (ready|merged)/' <<<"$changed" && ! fleet_stacked "$rows"; then
    next=$(fleet_next "$record") || exit 1
    next=$(grep -vx 'nothing to dispatch' <<<"$next")
    if [[ -n "$next" ]]; then
      out+="${out:+$'\n'}$next"
      rows=$(fleet_rows "$record") || exit 1
    fi
  fi
  if fleet_mechanical "$changed" "$rows" "$old" "$out"; then
    [[ -z "$out" ]] || echo "$out"
    handled+="${handled:+$'\n'}$changed"
    return 1
  fi
  echo "$changed"
  [[ -z "$out" ]] || echo "$out"
}

# Compares against the snapshot the last wait saw (`.seen` in the record), so a
# change made while the lead was busy between two waits is still reported. The
# first wait compares against nothing, so it reports a slice already waiting.
fleet_wait() {
  local record="$1" timeout="${2:-1800}" seen handled=""
  seen=$(jq -c '.seen // []' "$record")
  fleet_poll "$timeout" fleet_changed "$record" && return 0
  if [[ -n "$handled" ]]; then
    echo "handled without the lead:"
    echo "$handled"
    echo "no change needs the lead after ${timeout}s"
  else
    echo "no fleet change after ${timeout}s"
  fi
  exit 3
}

fleet_save_seen() {
  fleet_write "$1" --argjson seen "$2" '.seen = $seen' || die "cannot write the fleet record"
}

fleet_set_base() {
  local record="$1" n="$2" base="$3"
  [[ -n "$n" && -n "$base" ]] || die "fleet base <slice> <branch>"
  jq -e --arg n "$n" '.slices[$n].session != null' "$record" >/dev/null || die "slice-$n has not started"
  fleet_write "$record" --arg n "$n" --arg base "$base" '.slices[$n].base = $base' || die "cannot write the fleet record"
}

fleet_answer() {
  local record="$1" n="$2" file="$3" session wt
  [[ -n "$n" && -f "$file" ]] || die "fleet answer <slice> <file>"
  session=$(jq -r --arg n "$n" '.slices[$n].session // empty' "$record")
  wt=$(jq -r --arg n "$n" '.slices[$n].worktree // empty' "$record")
  [[ -n "$session" && -d "$wt" ]] || die "slice-$n has no session"
  if jq -e --arg n "$n" '.slices[$n].dispatch == "external"' "$record" >/dev/null; then
    [[ "$session" == "shepherd-$(jq -r .slug "$record")-slice-$n" ]] && die "slice-$n is not bound yet; run \`fleet bind $n <session-ref>\` first"
    echo "slice-$n runs as external session $session in $wt; send it this answer:"
    cat "$file"
    return
  fi
  # Resuming a live session copies it into the caller's cwd, so stop it first
  # and resume from its own worktree.
  fleet_halt "$session"
  (cd "$wt" && command claude --bg --resume "$session" "$(cat "$file")" >/dev/null) || die "cannot resume slice-$n"
  echo "answered slice-$n"
}

fleet_stop() {
  local record="$1" session
  jq -r '.slices | to_entries[] | select(.value.dispatch == "external" and .value.session != null)
    | "not stopped: slice-\(.key) runs as external session \(.value.session); stop it where it runs"' "$record"
  for session in $(jq -r '.slices[] | select(.dispatch != "external") | .session // empty' "$record"); do
    fleet_live "$session" || continue
    command claude stop "${session:0:8}" >/dev/null 2>&1 || die "cannot stop session ${session:0:8}"
    echo "stopped ${session:0:8}"
  done
}

fleet_find() {
  local filter="$1" root file
  shift
  root=$(shepherd_root) || return 1
  for file in "$(fleet_dir)"/*.json; do
    [[ -f "$file" ]] || continue
    jq -e --arg r "$root" "$@" "$filter" "$file" >/dev/null && { printf '%s' "$file"; return 0; }
  done
  return 1
}

fleet_lead_record() { fleet_find '.lead.root == $r and .lead.phase != "done" and .lead.session == $s' --arg s "$1"; }

fleet_lead() {
  local record="$1" phase="$2"
  shepherd_in_list "$phase" "$SHEPHERD_LEAD_ACTIVE_PHASES $SHEPHERD_LEAD_WAIT_PHASES" \
    || die "fleet lead <$SHEPHERD_LEAD_ACTIVE_PHASES $SHEPHERD_LEAD_WAIT_PHASES>"
  [[ -n "${CLAUDE_CODE_SESSION_ID:-}" ]] || die "fleet lead runs only in a Claude Code session (CLAUDE_CODE_SESSION_ID is not set)"
  fleet_write "$record" --arg phase "$phase" --arg root "$(shepherd_root)" --arg now "$(shepherd_now)" \
    --arg session "$CLAUDE_CODE_SESSION_ID" \
    '.lead = {phase: $phase, root: $root, session: $session, stop_blocks: 0, updated_at: $now}' || die "cannot write the fleet record"
}

fleet_self_record() { fleet_find 'any(.slices[]; .worktree == $r)' || die "this worktree is not a fleet slice"; }

fleet_self() {
  local file
  file=$(fleet_self_record) || exit 1
  jq --arg r "$(shepherd_root)" '
    . as $f | .slices | to_entries[] | select(.value.worktree == $r)
    | {slug: $f.slug, slice: (.key | tonumber), base: .value.base, target: $f.target, gate: (.value.gate // "open")}
  ' "$file"
}

fleet_gate_open() { jq -e --arg r "$2" 'any(.slices[]; .worktree == $r and .gate != "closed")' "$1" >/dev/null; }

# Run in a gated slice's session, in the background: exits 0 once the lead's
# `fleet next` opens the gate, 3 when it is still closed after the timeout.
fleet_gate() {
  local timeout=1800 file root
  if (( $# )); then
    [[ $# -eq 2 && "$1" == "--timeout" && "$2" =~ ^[0-9]+$ ]] || die "fleet gate [--timeout S]"
    timeout="$2"
  fi
  file=$(fleet_self_record) || exit 1
  root=$(shepherd_root)
  if fleet_poll "$timeout" fleet_gate_open "$file" "$root"; then
    echo "gate open: base $(jq -r --arg r "$root" '.slices[] | select(.worktree == $r) | .base' "$file")"
    return 0
  fi
  echo "gate still closed after ${timeout}s"
  exit 3
}

# Lines under one ## heading, capped. The last line is "...truncated" when the cap hits.
proposal_section() {
  local file="$1" heading="$2" max="${3:-40}"
  awk -v heading="$heading" -v max="$max" '
    $0 == "## " heading { on = 1; next }
    on && /^## / { exit }
    on {
      n++
      if (n <= max) print
      else if (n == max + 1) { print "...truncated"; exit }
    }
  ' "$file"
}

proposal_show() {
  local body
  body=$(proposal_section "$@")
  if [[ -z "$body" ]]; then echo none; else printf '%s\n' "$body"; fi
}

proposal_verdict_line() {
  sed -n 's/^- \*\*Verdict:\*\* //p' "$1" | head -1
}

# Slice headings plus the lines the lead acts on. Omits the study sections.
proposal_slice_blocks() {
  awk '
    /^### slice-[0-9]+:/ { on = 1; n = 0; print; next }
    /^## / { on = 0; next }
    on && (/^- \*\*Depends on:\*\*/ || /^- \*\*Files:\*\*/ || /^- \*\*Implementer:\*\*/ || /^- \*\*Scope:\*\*/ || /^\|/) {
      n++
      if (n <= 30) print
      else if (n == 31) print "...truncated"
    }
  ' "$1"
}

proposal_card() {
  local file="$1" slices
  [[ -f "$file" ]] || die "propose-card FILE"
  printf 'evidence: this card only; do not read the rest of the proposal file\n'
  printf 'PROPOSAL: %s\n' "$file"
  printf 'verdict: %s\n' "$(proposal_verdict_line "$file")"
  echo "idea:"
  proposal_show "$file" "Idea" 20
  echo "rules:"
  proposal_show "$file" "Rules that apply"
  echo "decisions:"
  proposal_show "$file" "Decisions"
  echo "open:"
  proposal_show "$file" "Open questions"
  echo "slices:"
  slices=$(proposal_slice_blocks "$file")
  if [[ -z "$slices" ]]; then echo none; else printf '%s\n' "$slices"; fi
}

# Last decision's Decision and Why lines, one per line. Empty when there is none.
slice_last_decision() {
  local dir="$1"
  [[ -f "$dir/decisions.md" ]] || return 0
  awk '
    /^## / { d = ""; w = "" }
    /^- \*\*Decision:\*\*/ { sub(/^- \*\*Decision:\*\* /, ""); d = $0 }
    /^- \*\*Why:\*\*/ { sub(/^- \*\*Why:\*\* /, ""); w = $0 }
    END { printf "%s\n%s\n", d, w }
  ' "$dir/decisions.md"
}

card_clip() {
  local s="$1" n="$2"
  (( ${#s} > n )) && s="${s:0:n}..."
  printf '%s' "$s"
}

# The lead's only slice evidence on a wake. The study (current state, impact
# map, assumptions) and the slice logs stay out: that re-read is the token cost.
fleet_card() {
  local record="$1" rows proposal n cat base target wt dir fields rec why merged_n commits question retargeted blocks blocked
  rows=$(fleet_rows "$record") || exit 1
  proposal=$(jq -r .proposal "$record")
  echo "evidence: this card only; do not read the study sections or a slice log"
  printf 'proposal: %s\n' "$proposal"
  blocks=$(jq -r '.lead.stop_blocks // 0' "$record")
  echo "stops_left: $(( SHEPHERD_MAX_STOP_BLOCKS - blocks < 0 ? 0 : SHEPHERD_MAX_STOP_BLOCKS - blocks ))"
  echo "wait_budget_s: 1800"
  jq -r '
    "running: \(map(select(.category == "running")) | length) pending: \(map(select(.category == "pending")) | length) gated: \(map(select(.category == "gated")) | length)"
  ' <<<"$rows"
  blocked=$(fleet_merge_blocked "$rows" | sed 's/^/slice-/' | paste -sd, -)
  [[ -z "$blocked" ]] || echo "merge: $(jq -r '[.[] | select(.category == "ready")] | sort_by(.slice) | map("slice-\(.slice) (#\(.pr))") | join(" ")' <<<"$rows") then $blocked can start; action: tell the user"
  if jq -e 'any(.[]; .category == "input")' >/dev/null <<<"$rows"; then
    echo "verdict: $(proposal_verdict_line "$proposal")"
    echo "rules:"
    proposal_show "$proposal" "Rules that apply"
    echo "decisions:"
    proposal_show "$proposal" "Decisions"
  fi
  while IFS= read -r row; do
    [[ -n "$row" ]] || continue
    n=$(jq -r .slice <<<"$row")
    cat=$(jq -r .category <<<"$row")
    base=$(jq -r '.base // ""' <<<"$row")
    target=$(jq -r '.target // ""' <<<"$row")
    merged_n=$(jq -r --arg b "$base" '.[] | select(.category == "merged" and .branch == $b) | .slice' <<<"$rows" | head -1)
    retargeted=0
    if [[ "$cat" == "input" || "$cat" == "ready" ]] && [[ -n "$merged_n" && "$base" != "$target" ]]; then
      echo "slice-$n $cat action: retarget"
      printf 'base: %s\ntarget: %s\n' "$base" "$target"
      jq -r --arg n "$n" '.slices[$n].stack // empty | "stack: #\(.)"' "$record"
      retargeted=1
      [[ "$cat" == "input" ]] || continue
    elif [[ "$cat" == "ready" || "$cat" == "merged" ]]; then
      echo "slice-$n $cat action: next"
      continue
    elif [[ "$cat" == "finished" ]]; then
      commits=$(jq -r '.commits // ""' <<<"$row")
      if [[ "$commits" == "0" ]]; then
        echo "slice-$n finished action: next"
      else
        echo "slice-$n finished action: ask"
        printf 'branch: %s\ncommits: %s\n' "$(jq -r '.branch // ""' <<<"$row")" "$commits"
      fi
      continue
    elif [[ "$cat" == "stalled" ]]; then
      echo "slice-$n stalled action: tell the user"
      printf 'attach: %s\n' "$(fleet_attach "$record" "$n")"
      continue
    elif [[ "$cat" != "input" ]]; then
      continue
    fi
    [[ "$retargeted" == 1 ]] || echo "slice-$n input"
    question=$(jq -r '.question // ""' <<<"$row")
    printf 'question: %s\n' "$(card_clip "${question:-missing}" 300)"
    rec=""; why=""
    wt=$(jq -r --arg n "$n" '.slices[$n].worktree // ""' "$record")
    if [[ -n "$wt" && -d "$wt" ]]; then
      dir=$(cd "$wt" && shepherd_dir 2>/dev/null) || dir=""
      if [[ -n "$dir" ]]; then
        fields=$(slice_last_decision "$dir")
        rec=${fields%%$'\n'*}
        why=${fields#*$'\n'}
        why=${why%%$'\n'*}
      fi
    fi
    case "$rec" in
      "recommendation: "*) rec="${rec#recommendation: }" ;;
      *) rec="" ;;
    esac
    if [[ -n "$rec" && "$why" == *"checked:"* ]]; then
      printf 'recommendation: %s\nwhy: %s\n' "$(card_clip "$rec" 300)" "$(card_clip "$why" 400)"
      [[ "$retargeted" == 1 ]] || echo "action: accept unless a rule or decision above forbids this recommendation"
    else
      [[ "$retargeted" == 1 ]] || echo "recommendation: missing"
      [[ "$retargeted" == 1 ]] || echo "action: ask"
    fi
  done < <(jq -c '.[] | select(.category == "ready" or .category == "merged" or .category == "input" or .category == "stalled" or .category == "finished")' <<<"$rows")
}

# Appends one Decisions row from the answer file (line 1 decision, line 2 why)
# so the lead does not open the proposal to record it.
fleet_note() {
  local record="$1" n="$2" file="$3" proposal decision why row
  [[ -n "$n" && -f "$file" ]] || die "fleet note <slice> <file>"
  proposal=$(jq -r .proposal "$record")
  [[ -f "$proposal" ]] || die "proposal $proposal is gone"
  decision=$(sed -n '1p' "$file" | tr '|' '/')
  why=$(sed -n '2p' "$file" | tr '|' '/')
  [[ -n "$decision" ]] || die "fleet note: the file is empty"
  [[ -n "$why" ]] || why="proposal rules and decisions do not forbid it"
  decision=$(card_clip "$decision" 200)
  why=$(card_clip "$why" 200)
  row="| $decision | $why | fleet card slice-$n |"
  ROW="$row" awk '
    BEGIN { row = ENVIRON["ROW"]; seen = 0; in_d = 0; buf = "" }
    $0 == "## Decisions" { seen = 1; in_d = 1; buf = $0 "\n"; next }
    in_d && /^## / { printf "%s%s\n", buf, row; in_d = 0; buf = ""; print; next }
    in_d { buf = buf $0 "\n"; next }
    { print }
    END {
      if (in_d) printf "%s%s\n", buf, row
      else if (!seen) printf "\n## Decisions\n\n| Decision | Why | Settled by |\n|---|---|---|\n%s\n", row
    }
  ' "$proposal" >"$proposal.note" && mv "$proposal.note" "$proposal" || { rm -f "$proposal.note"; die "cannot write $proposal"; }
  echo "noted slice-$n"
}

cmd_fleet() {
  local sub="$1" slug="" record
  shift
  [[ "$sub" == start ]] && { fleet_start "$@"; return; }
  [[ "$sub" == self ]] && { fleet_self; return; }
  [[ "$sub" == gate ]] && { fleet_gate "$@"; return; }
  if [[ "$1" == "--fleet" ]]; then slug="$2"; shift 2; fi
  case "$sub" in
    status|wait|next|card|answer|note|stop|lead|base|logs|attach|bind) record=$(fleet_record "$slug") || exit 1 ;;
  esac
  case "$sub" in
    status) fleet_status "$record" "$1" ;;
    wait) [[ "$1" == "--timeout" ]] && shift; fleet_wait "$record" "$1" ;;
    next) fleet_next "$record" ;;
    card) fleet_card "$record" ;;
    answer) fleet_answer "$record" "$@" ;;
    note) fleet_note "$record" "$@" ;;
    stop) fleet_stop "$record" ;;
    lead) fleet_lead "$record" "$1" ;;
    base) fleet_set_base "$record" "$@" ;;
    logs) fleet_logs "$record" "$@" ;;
    attach) fleet_attach "$record" "$1" ;;
    bind) fleet_bind "$record" "$@" ;;
    *) die "fleet start <proposal> [--max N] | status [--json] | wait [--timeout S] | next | card | answer N FILE | note N FILE | base N BRANCH | logs N [--tail N] | attach N | bind N REF | stop | lead PHASE (each takes --fleet SLUG after it) | self | gate [--timeout S]" ;;
  esac
}
