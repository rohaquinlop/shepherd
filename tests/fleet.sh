#!/usr/bin/env bash
# shepherd fleet on a throwaway repo, with fake `claude` and `gh` on PATH.
# usage: bash tests/fleet.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"; CLI="$REPO/scripts/shepherd.sh"; HOOKS="$REPO/hooks"
T=$(cd "$(mktemp -d)" && pwd -P); pass=0; fail=0
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
sh() { (cd "$1" && shift && bash "$CLI" "$@"); }

FAKE="$T/fake"; mkdir -p "$FAKE/bin"; echo '[]' > "$FAKE/agents.json"
cat > "$FAKE/bin/claude" <<EOF
#!/usr/bin/env bash
echo "\${CLAUDE_CONFIG_DIR:-unset}" >> "$FAKE/cfg.log"
[[ -n "\${FAKE_NO_CLAUDE:-}" ]] && { echo called >> "$FAKE/forbidden.log"; exit 1; }
[[ "\$1" == logs ]] && { printf '%s\t%s\n' "\$PWD" "\$*" >> "$FAKE/claude.log"; seq 300; exit 0; }
if [[ "\$1" == agents ]]; then
  [[ -n "\${FAKE_FAIL_AGENTS:-}" ]] && exit 1
  [[ "\$*" == *--all* ]] && { cat "$FAKE/agents.json"; exit 0; }
  jq '[.[] | select(.state != "stopped")]' "$FAKE/agents.json"; exit 0
fi
[[ -n "\${FAKE_FAIL_BG:-}" && "\$1 \$2" == "--bg -n" ]] && exit 1
printf '%s\t%s\n' "\$PWD" "\$*" >> "$FAKE/claude.log"
if [[ "\$1 \$2" == "--bg -n" ]]; then
  [[ -n "\${FAKE_NO_JOB:-}" ]] && { echo "Starting background service…"; exit 0; }
  id=\$(uuidgen | tr '[:upper:]' '[:lower:]')
  jq --arg id "\$id" --arg name "\$3" --argjson t "\$(date +%s)000" '. + [{id: \$id[:8], kind: "background", sessionId: \$id, name: \$name, startedAt: \$t, state: "working"}]' "$FAKE/agents.json" > "$FAKE/agents.tmp" && mv "$FAKE/agents.tmp" "$FAKE/agents.json"
  echo "backgrounded · \${id:0:8} · \$3"
fi
EOF
cat > "$FAKE/bin/gh" <<EOF
#!/usr/bin/env bash
[[ "\$1 \$2" == "pr view" ]] && { cat "$FAKE/pr-\$3" 2>/dev/null || echo OPEN; exit 0; }
[[ "\$1" == stack ]] && { echo "\$*" >> "$FAKE/gh-stack.log"; [[ -z "\${FAKE_NO_STACK:-}" ]]; exit; }
exit 1
EOF
chmod +x "$FAKE/bin/claude" "$FAKE/bin/gh"
unset CLAUDE_CODE_ENTRYPOINT
export PATH="$FAKE/bin:$PATH" SHEPHERD_FLEET_INTERVAL=1 SHEPHERD_FLEET_START_TIMEOUT=1 CLAUDE_CODE_SESSION_ID=lead-1
claude() { echo called >> "$FAKE/function.log"; }
export -f claude

A="$T/a"; git init -q -b main "$A"; git -C "$A" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
P="$T/plan.md"
cat > "$P" <<'EOF'
# Proposal: test
## Slices
### slice-1: first
- **Depends on:** none
- **Files:** `a.sh`
### slice-2: second
- **Depends on:** slice-1
- **Files:** `b.sh`
### slice-3: overlaps one
- **Depends on:** none
- **Files:** `a.sh`
### slice-4: free
- **Depends on:** none
- **Files:** `c.sh`, `d.sh` (new)
- **Implementer:** sonnet effort low
### Notes
- **Files:** `z.sh`
## Open questions
EOF

rec="$A/.git/shepherd/_fleet/plan.json"
wt() { jq -r --arg n "$1" '.slices[$n].worktree' "$rec"; }
sess() { jq -r --arg n "$1" '.slices[$n].session' "$rec"; }
agents() { jq -n --argjson s "$1" '[$s | to_entries[] | {sessionId: .key, state: .value, status: "idle"}]' > "$FAKE/agents.json"; }
state() { local w; w=$(wt "$1"); shift; sh "$w" init >/dev/null; sh "$w" set "$@"; }
plan_sed() { sed -i.bak "$1" "$P" && rm "$P.bak"; }
order() { sh "$A" fleet status --json | jq -c '[.[].slice]'; }

out=$(sh "$A" fleet start "$P" --max 3)
ok "start dispatches free slices only" '[[ "$(cut -f2 "$FAKE/claude.log" | grep -o "#slice-[0-9]" | xargs)" == "#slice-1 #slice-4" ]]'
ok "session runs in its worktree" 'grep -q "^$(wt 1)	--bg -n shepherd-plan-slice-1 /shepherd:run $P#slice-1$" "$FAKE/claude.log"'
ok "record holds the real session id" '[[ "$(sess 1)" == "$(jq -r ".[] | select(.name == \"shepherd-plan-slice-1\") | .sessionId" "$FAKE/agents.json")" && "$(sh "$A" fleet status --json | jq -r ".[] | select(.slice == 1) | .category")" == running ]]'
ok "record maps slice to branch, worktree, session" '[[ "$(jq -r ".slices[\"1\"] | [.base, .branch] | join(\" \")" "$rec")" == "main fleet/plan/slice-1" && -d "$(wt 1)" && -n "$(sess 4)" ]]'
ok "parses depends and every backticked file" '[[ "$(jq -c "[.slices[\"2\"].depends, .slices[\"4\"].files]" "$rec")" == '"'"'[[1],["c.sh","d.sh"]]'"'"' ]]'
ok "parses the implementer model and effort" '[[ "$(jq -c "[.slices[\"4\"].implementer, .slices[\"4\"].effort, .slices[\"1\"].implementer, .slices[\"1\"].effort]" "$rec")" == '"'"'["sonnet","low",null,null]'"'"' ]]'
ok "a slice with an implementer line still starts on the user model" 'grep -q "^$(wt 4)	--bg -n shepherd-plan-slice-4 /shepherd:run $P#slice-4$" "$FAKE/claude.log"'
ok "the proposal card shows the implementer line" 'sh "$A" propose-card "$P" | grep -qx -- "- \*\*Implementer:\*\* sonnet effort low"'
printf '### slice-1: bad\n- **Depends on:** none\n- **Files:** `a.sh`\n- **Implementer:** sonnet effort huge\n' > "$T/effort.md"
EF="$T/ef"; git init -q -b main "$EF"; git -C "$EF" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
ok "an unknown effort fails fleet start with a clear message" '! sh "$EF" fleet start "$T/effort.md" 2>"$T/effort.err" && grep -q "slice-1: unknown effort huge" "$T/effort.err" && [[ ! -e "$EF/.git/shepherd/_fleet/effort.json" ]]'
ok "overlap and unmet dependency stay pending" '[[ "$(jq -r ".slices[\"2\"].session, .slices[\"3\"].session" "$rec" | xargs)" == "null null" ]]'

git -C "$(wt 1)" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
agents "{\"$(sess 1)\":\"done\",\"$(sess 4)\":\"done\"}"
state 1 phase=done pr:=11
sh "$A" fleet next >/dev/null
ok "stacked slice starts on its ready dependency" '[[ "$(jq -r ".slices[\"2\"].base" "$rec")" == fleet/plan/slice-1 && "$(git -C "$(wt 2)" rev-parse HEAD)" == "$(git -C "$(wt 1)" rev-parse HEAD)" ]]'
ok "overlap with an unmerged slice still waits" '[[ "$(jq -r ".slices[\"3\"].session" "$rec")" == null ]]'

agents "{\"$(sess 1)\":\"done\",\"$(sess 4)\":\"done\",\"$(sess 2)\":\"blocked\"}"
state 4 phase=waiting_user question=which
ok "status ranks ready, input, stalled, pending" '[[ "$(order)" == "[1,4,2,3]" ]]'
ok "status rows carry the fleet target" '[[ "$(sh "$A" fleet status --json | jq -r "[.[].target] | unique | join(\",\")")" == main ]]'
ok "status shows the question" '[[ "$(sh "$A" fleet status --json | jq -r ".[] | select(.slice == 4) | .question")" == which ]]'

ok "the first wait reports a slice already waiting" '[[ "$(sh "$A" fleet wait --timeout 0)" == *"slice-4: new/- -> input/waiting_user"* ]]'
(sleep 1; sh "$(wt 4)" set phase=implement) &
w=$(sh "$A" fleet wait --timeout 3); wait
ok "wait stays quiet when a slice goes back to running" '[[ "$w" == "no fleet change after 3s" ]]'

sh "$(wt 4)" set phase=waiting_user
ok "a change between two waits is reported at once" '[[ "$(sh "$A" fleet wait --timeout 0)" == "slice-4: running/implement -> input/waiting_user" ]]'
ok "an unchanged fleet times out" '! sh "$A" fleet wait --timeout 0 >/dev/null'
sh "$(wt 4)" set phase=implement; sh "$A" fleet wait --timeout 0 >/dev/null
sh "$(wt 4)" set phase=waiting_ci
ok "a phase change inside running stays quiet" '! sh "$A" fleet wait --timeout 0 >/dev/null'
sh "$(wt 4)" set phase=waiting_user
ok "a quiet change is still recorded" '[[ "$(sh "$A" fleet wait --timeout 0)" == "slice-4: running/waiting_ci -> input/waiting_user" ]]'
sh "$(wt 4)" set phase=implement; sh "$A" fleet wait --timeout 0 >/dev/null
echo MERGED > "$FAKE/pr-11"
sh "$A" fleet next >/dev/null
ok "next starts a slice once the overlap merged" '[[ "$(jq -r ".slices[\"3\"].base" "$rec")" == main ]]'
agents "{\"$(sess 1)\":\"done\",\"$(sess 4)\":\"done\",\"$(sess 2)\":\"blocked\",\"$(sess 3)\":\"busy\"}"
ok "wait skips the lead's own dispatch" '[[ "$(sh "$A" fleet wait --timeout 0)" != *slice-3* ]]'
printf '### slice-5: added\n- **Depends on:** slice-3\n- **Files:** `e.sh`\n' >> "$P"
sh "$A" fleet next >/dev/null
ok "next adds a slice appended by a re-plan" '[[ "$(jq -c ".slices[\"5\"] | [.title, .depends]" "$rec")" == '"'"'["added",[3]]'"'"' && "$(jq -r ".slices[\"3\"].session" "$rec")" != null ]]'
plan_sed 's/^### slice-5: added$/### slice-5: renamed/'
sh "$A" fleet next >/dev/null
ok "next takes an edit to a slice that has not started" '[[ "$(jq -r ".slices[\"5\"].title" "$rec")" == renamed ]]'
plan_sed 's/^- \*\*Depends on:\*\* slice-3$/- **Depends on:** slice-3, slice-9/'
ok "next refuses an edit to an unknown dependency" '! sh "$A" fleet next 2>/dev/null && [[ "$(jq -c ".slices[\"5\"].depends" "$rec")" == "[3]" ]]'
plan_sed 's/^- \*\*Depends on:\*\* slice-3, slice-9$/- **Depends on:** slice-3/'
printf '### slice-6: bad\n- **Depends on:** slice-9\n- **Files:** `f.sh`\n' >> "$P"
ok "next refuses a re-plan with an unknown dependency" '! sh "$A" fleet next 2>/dev/null && [[ "$(jq -r ".slices[\"6\"]" "$rec")" == null ]]'
plan_sed '/^### slice-6/,$d'
mv "$P" "$P.away"
ok "next fails when the proposal is gone" '! sh "$A" fleet next 2>/dev/null'
mv "$P.away" "$P"

echo "use option b" > "$T/answer.txt"
: > "$FAKE/claude.log"
sh "$A" fleet answer 4 "$T/answer.txt" >/dev/null
ok "answer stops, then resumes in the worktree" '[[ "$(cut -f2 "$FAKE/claude.log" | head -1)" == "stop $(sess 4 | cut -c1-8)" ]] && grep -q "^$(wt 4)	--bg --resume $(sess 4) use option b$" "$FAKE/claude.log"'
: > "$FAKE/claude.log"
ok "answer fails when claude agents fails, without resuming" '! FAKE_FAIL_AGENTS=1 sh "$A" fleet answer 4 "$T/answer.txt" 2>/dev/null && ! grep -q -- "--resume" "$FAKE/claude.log"'
sh "$(wt 4)" set phase=waiting_user; sh "$A" fleet wait --timeout 0 >/dev/null
sh "$A" fleet answer 4 "$T/answer.txt" >/dev/null
ok "the answered question stays quiet" '! sh "$A" fleet wait --timeout 0 >/dev/null'
sh "$(wt 4)" set question=again
ok "a new question after an answer wakes the lead" '[[ "$(sh "$A" fleet wait --timeout 0)" == "slice-4: input/waiting_user -> input/waiting_user" ]]'
ok "status takes --fleet after the subcommand" 'sh "$A" fleet status --fleet plan --json | jq -e "length > 0" >/dev/null'
ok "stop fails when claude agents fails" '! FAKE_FAIL_AGENTS=1 sh "$A" fleet stop >/dev/null 2>&1'
: > "$FAKE/claude.log"
ok "logs reads the recorded session, last 200 lines by default" '[[ "$(sh "$A" fleet logs 1 | wc -l | xargs)" == 200 && "$(sh "$A" fleet logs 1 --tail 5 | head -1)" == 296 ]] && [[ "$(cut -f2 "$FAKE/claude.log" | sort -u)" == "logs $(sess 1 | cut -c1-8)" ]]'
ok "attach prints the command" '[[ "$(sh "$A" fleet attach 1)" == "claude attach $(sess 1 | cut -c1-8)" ]]'
ok "status names claude agents as the place to watch" '[[ "$(sh "$A" fleet status | head -1)" == "watch slices: run \`claude agents\` in a terminal" ]]'
: > "$FAKE/cfg.log"
ok "every claude call inherits the env, never the shell function" 'CLAUDE_CONFIG_DIR="$T/cfg" sh "$A" fleet status >/dev/null && [[ "$(sort -u "$FAKE/cfg.log")" == "$T/cfg" && ! -e "$FAKE/function.log" ]]'
ok "self names the slice of its worktree" '[[ "$(sh "$(wt 2)" fleet self | jq -c "[.slug, .slice, .base]")" == '"'"'["plan",2,"fleet/plan/slice-1"]'"'"' ]]'
ok "self fails outside a slice worktree" '! sh "$A" fleet self >/dev/null 2>&1'
old=$(sess 4); sh "$(wt 4)" set phase=implement
ok "handoff moves the slice session to the new session" \
  'sh "$(wt 4)" handoff --model sonnet >/dev/null 2>&1 && [[ "$(sess 4)" != "$old" && "$(sess 4)" == "$(jq -r "[.[] | select(.name == \"shepherd-plan-slice-4\")] | sort_by(.startedAt) | last | .sessionId" "$FAKE/agents.json")" ]]'
sh "$A" fleet base 2 main
ok "base records a retargeted slice" '[[ "$(jq -r ".slices[\"2\"].base" "$rec")" == main ]]'
ok "base refuses an unknown slice" '! sh "$A" fleet base 9 main 2>/dev/null'
hook() { jq -n --arg cwd "$1" --arg s "${3:-lead-1}" '{cwd: $cwd, session_id: $s}' | bash "$HOOKS/$2"; }
sh "$A" fleet lead dispatching
ok "stop hook leaves other sessions in the lead checkout alone" '[[ -z "$(hook "$A" stop.sh other)" ]]'
ok "stop hook blocks an active lead phase" 'hook "$A" stop.sh | jq -e ".decision == \"block\" and (.reason | test(\"lead phase is .dispatching.\"))" >/dev/null'
hook "$A" stop.sh >/dev/null; hook "$A" stop.sh >/dev/null
ok "stop hook gives up after the cap" '[[ -z "$(hook "$A" stop.sh)" ]]'
sh "$A" fleet lead waiting_fleet
ok "stop hook lets waiting_fleet end the turn" '[[ -z "$(hook "$A" stop.sh)" ]]'
sh "$A" fleet lead dispatching; mkdir "$rec.lock"; echo $$ > "$rec.lock/pid"
ok "stop hook names a locked record instead of blocking" 'hook "$A" stop.sh | jq -e ".systemMessage | test(\"locked\")" >/dev/null'
rm -rf "$rec.lock"; sh "$A" fleet lead waiting_fleet
ok "session start is silent for another session" '[[ -z "$(hook "$A" session-start.sh other)" ]]'
ok "session start names the active lead" 'hook "$A" session-start.sh | jq -r .hookSpecificOutput.additionalContext | grep -q "shepherd lead is active .* fleet .plan. (phase: waiting_fleet)"'
sh "$A" fleet lead done
ok "a done lead is silent" '[[ -z "$(hook "$A" stop.sh)" && -z "$(hook "$A" session-start.sh)" ]]'
ok "lead refuses an unknown phase" '! sh "$A" fleet lead planning 2>/dev/null'
ok "lead refuses outside a Claude Code session" '! CLAUDE_CODE_SESSION_ID= sh "$A" fleet lead waiting_fleet 2>/dev/null'
sh "$A" fleet lead waiting_fleet; sh "$A" fleet base 2 main; pids=()
for i in 1 2 3 4 5; do sh "$A" fleet base 2 "b$i" & pids+=($!); sh "$A" fleet lead done & pids+=($!); done
rc=0; for p in "${pids[@]}"; do wait "$p" || rc=1; done
ok "parallel record writes keep each other" '(( rc == 0 )) && [[ "$(jq -r ".lead.phase, .slices[\"2\"].base" "$rec" | xargs)" == "done b"[1-5] && -z "$(ls "$rec".* 2>/dev/null)" ]]'
ok "start refuses a second run" '! sh "$A" fleet start "$P" 2>/dev/null'

ok "status fails without a fleet record" '(cd "$T" && git init -q -b main b) && ! out=$(sh "$T/b" fleet status 2>/dev/null) && [[ -z "$out" ]]'
ok "status fails when claude agents fails" '! FAKE_FAIL_AGENTS=1 sh "$A" fleet status >/dev/null 2>&1'

C="$T/c"; git init -q -b main "$C"; git -C "$C" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
ok "start refuses an unknown option" '[[ "$(sh "$C" fleet start "$P" --dispatch external 2>&1)" == *"unknown option --dispatch"* && ! -e "$C/.git/shepherd/_fleet/plan.json" ]]'
printf '### slice-1: x\n- **Depends on:** slice-9\n- **Files:** `a`\n' > "$T/bad.md"
ok "unknown dependency refused, no record" '! sh "$C" fleet start "$T/bad.md" 2>/dev/null && [[ ! -e "$C/.git/shepherd/_fleet/bad.json" ]]'
printf '### slice-1: x\n- **Depends on:** none\n- **Files:** `a`\n' > "$T/one.md"
ok "failed session start leaves no worktree or branch" '! FAKE_FAIL_BG=1 sh "$C" fleet start "$T/one.md" 2>/dev/null && [[ $(git -C "$C" worktree list | wc -l) -eq 1 ]] && [[ -z "$(git -C "$C" branch --list "fleet/*")" ]]'
git -C "$C" switch -q -c feat/t
ok "init --target sets the PR base" '[[ "$(jq -r .target_branch "$(sh "$C" init --target fleet/plan/slice-1)/state.json")" == fleet/plan/slice-1 ]]'
git -C "$C" switch -q main
echo '[{"sessionId":"stale","name":"shepherd-one-slice-1","startedAt":1,"state":"done"}]' > "$FAKE/agents.json"
ok "no new job within the timeout leaves no record, worktree, or branch" '! FAKE_NO_JOB=1 sh "$C" fleet next 2>/dev/null && [[ "$(jq -r ".slices[\"1\"].session" "$C/.git/shepherd/_fleet/one.json")" == null && $(git -C "$C" worktree list | wc -l) -eq 1 && -z "$(git -C "$C" branch --list "fleet/*")" ]]'
ok "next succeeds after a failed start" 'sh "$C" fleet next | grep -q "dispatched slice-1"'

repo() { git init -q -b main "$1"; git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init; }
picked() { jq -c '[.slices | to_entries[] | select(.value.session != null and .value.gate != "closed") | {k: .key, b: .value.base}]' "$1/.git/shepherd/_fleet/plan.json"; }
gates() { jq -r '[.slices[] | .gate // "-"] | join(" ")' "$1/.git/shepherd/_fleet/plan.json"; }
gate_rc() { { sh "$1" fleet gate --timeout 0; echo "rc=$?"; } | xargs; }
quiet() { [[ "$({ sh "$1" fleet wait --timeout 0; echo "rc=$?"; } | xargs)" == "no fleet change after 0s rc=3" ]]; }
wait_rc() { { sh "$1" fleet wait --timeout 0; echo "rc=$?"; } | xargs; }
xstart() { repo "$1"; CLAUDE_CODE_ENTRYPOINT=claude-desktop sh "$1" fleet start "$P" "${@:2}"; }
slice_wt() { jq -r --arg n "$2" '.slices[$n].worktree' "$1/.git/shepherd/_fleet/plan.json"; }
slice_set() { local r="$1" n="$2"; shift 2; (cd "$(slice_wt "$r" "$n")" && bash "$CLI" init >/dev/null && bash "$CLI" set "$@"); }
slice_done() { slice_set "$1" 1 phase=done pr:=21; }
F="$T/f"; repo "$F"; sh "$F" fleet start "$P" --max 3 >/dev/null; slice_done "$F"; sh "$F" fleet next >/dev/null

E="$T/e"; repo "$E"
erec="$E/.git/shepherd/_fleet/plan.json"
ewt() { jq -r --arg n "$1" '.slices[$n].worktree' "$erec"; }
export FAKE_NO_CLAUDE=1
eout=$(CLAUDE_CODE_ENTRYPOINT=claude-desktop sh "$E" fleet start "$P" --max 3)
ok "external start prints a line for every slice and runs no claude" '[[ "$(grep "	" <<<"$eout" | cut -f1 | xargs)" == "slice-1 slice-2 slice-3 slice-4 slice-5" ]] && grep -qx "slice-1	$(ewt 1)	/shepherd:run $P#slice-1" <<<"$eout" && [[ ! -e "$FAKE/forbidden.log" && -d "$(ewt 3)" ]]'
ok "external start opens free slices and gates the rest" '[[ "$(grep -v "	" <<<"$eout" | xargs)" == "opened slice-1 on main opened slice-4 on main" && "$(gates "$E")" == "open closed closed open closed" ]]'
ok "gated slices show as gated and the first wait stays quiet" '[[ "$(sh "$E" fleet status --json | jq -r "[.[] | select(.category == \"gated\") | .slice] | join(\",\")")" == 2,3,5 ]] && quiet "$E"'
ok "gate refuses a stray argument" '! sh "$(ewt 2)" fleet gate foo 2>/dev/null'
ok "gate times out while closed, self shows it" '[[ "$(gate_rc "$(ewt 2)")" == "gate still closed after 0s rc=3" && "$(sh "$(ewt 2)" fleet self | jq -r .gate)" == closed ]]'
ok "a desktop lead records app dispatch" '[[ "$(jq -r .dispatch "$erec")" == external && "$(sh "$E" fleet status | head -1)" == "watch slices: the desktop app sidebar" ]]'
ok "external slices are recorded and running" '[[ "$(jq -r "[.slices[\"1\"].dispatch, .slices[\"4\"].dispatch] | join(\" \")" "$erec")" == "external external" && "$(sh "$E" fleet status --json | jq -r "[.[] | select(.category == \"running\") | .slice] | join(\",\")")" == 1,4 ]]'
ok "answer refuses an unbound external slice" '! sh "$E" fleet answer 1 "$T/answer.txt" >/dev/null 2>&1'
sh "$E" fleet bind 1 app-session-1
ok "bind records the session ref" '[[ "$(jq -r ".slices[\"1\"].session" "$erec")" == app-session-1 ]] && ! sh "$E" fleet bind 9 x 2>/dev/null'
(cd "$(ewt 1)" && bash "$CLI" init >/dev/null && bash "$CLI" set phase=waiting_user question=which)
ok "external status follows the state file" '[[ "$(sh "$E" fleet status --json | jq -r ".[] | select(.slice == 1) | .category")" == input ]]'
ok "external answer prints the answer instead of resuming" '[[ "$(sh "$E" fleet answer 1 "$T/answer.txt" | tail -1)" == "use option b" ]]'
ok "logs and attach refuse an external slice" '! sh "$E" fleet logs 1 2>/dev/null && ! sh "$E" fleet attach 1 2>/dev/null'
ok "stop names external slices and runs no claude" '[[ "$(sh "$E" fleet stop | wc -l | xargs)" == 5 ]]'
git -C "$(ewt 1)" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
slice_done "$E"
enext=$(sh "$E" fleet next)
ok "next opens a stacked gated slice on its dependency and prints no start line" '[[ "$enext" == "opened slice-2 on fleet/plan/slice-1" && "$(git -C "$(ewt 2)" rev-parse HEAD)" == "$(git -C "$(ewt 1)" rev-parse HEAD)" && "$(gates "$E")" == "open open closed open closed" ]]'
ok "an opened gate releases its session with the base" '[[ "$(gate_rc "$(ewt 2)")" == "gate open: base fleet/plan/slice-1 rc=0" ]]'
ok "the lead opening a gate does not wake it" '[[ "$(wait_rc "$E")" == "handled without the lead: slice-1: running/- -> ready/done no change needs the lead after 0s rc=3" ]]'
ok "both modes pick the same slices, next keeps app dispatch without the env" '[[ "$(picked "$E")" == "$(picked "$F")" && "$(picked "$F")" == *slice-1* && ! -e "$FAKE/forbidden.log" ]]'
K="$T/k"; xstart "$K" --max 1 >/dev/null
ok "a free slice stays gated while slots are full" '[[ "$(gates "$K")" == "open closed closed closed closed" ]]'
touch "$(slice_wt "$K" 2)/stray"; slice_set "$K" 1 phase=done
knext=$(sh "$K" fleet next)
ok "a gated worktree with changes stays closed, the next slice opens" '[[ "$knext" == *"slice-2 stays gated"* && "$(gates "$K")" == "open closed open closed closed" && -e "$(slice_wt "$K" 2)/stray" ]]'
cp "$P" "$P.orig"; plan_sed 's/^- \*\*Depends on:\*\* slice-1$/- **Depends on:** none/'
L="$T/l"; xstart "$L" --max 5 >/dev/null
plan_sed '/^### slice-3/,/^###/s/`a.sh`/`x.sh`/'
ok "a re-plan reaches a gated slice" '[[ "$(gates "$L")" == "open open closed open closed" ]] && sh "$L" fleet next >/dev/null && [[ "$(gates "$L")" == "open open open open closed" ]]'
mv "$P.orig" "$P"
unset FAKE_NO_CLAUDE

G="$T/g"; repo "$G"; sh "$G" fleet start "$P" --max 1 >/dev/null; sh "$G" fleet wait --timeout 0 >/dev/null
slice_set "$G" 1 phase=done
ok "a done slice with no PR is finished and wakes the lead" '[[ "$(sh "$G" fleet wait --timeout 0)" == "slice-1: running/- -> finished/done" && "$(sh "$G" fleet status --json | jq -c ".[] | select(.slice == 1) | [.category, .commits]")" == '"'"'["finished",0]'"'"' ]]'
sh "$G" fleet next >/dev/null
ok "a finished slice with no commits counts as merged" '[[ "$(picked "$G")" == '"'"'[{"k":"1","b":"main"},{"k":"2","b":"main"}]'"'"' ]]'
H="$T/h"; repo "$H"; sh "$H" fleet start "$P" --max 1 >/dev/null
git -C "$(slice_wt "$H" 1)" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
slice_set "$H" 1 phase=done
sh "$H" fleet next >/dev/null
ok "a finished slice with commits frees its slot but blocks dependents and overlaps" '[[ "$(picked "$H")" == '"'"'[{"k":"1","b":"main"},{"k":"4","b":"main"}]'"'"' ]]'
: > "$FAKE/claude.log"
ok "logs refuses a bad --tail before calling claude" '! sh "$A" fleet logs 1 --tail x 2>/dev/null && ! grep -q "	logs " "$FAKE/claude.log"'

printf '### slice-1: x\n- **Depends on:** none\n' > "$T/nofiles.md"
NF="$T/nofiles"; repo "$NF"
ok "start refuses a slice with no Files line" '! sh "$NF" fleet start "$T/nofiles.md" 2>/dev/null && [[ ! -e "$NF/.git/shepherd/_fleet/nofiles.json" ]]'

S="$T/study"; repo "$S"
mkdir -p "$S/docs/proposals"
cat > "$S/docs/proposals/2026-01-01-old.md" <<'EOF'
# Proposal: old
- **Verdict:** feasible
## Idea
old
## Current state
UNIQUE_CURRENT_STATE_SHOULD_NOT_LEAK
EOF
goal="$T/goal.txt"; echo "add a helper" > "$goal"
out=$(sh "$S" propose-session "$goal" --timeout 0); rc=$?
ok "an already-final proposal is not a new study" '[[ $rc -eq 3 && "$out" == "no proposal after 0s" ]]'
(sleep 1
  cat > "$S/docs/proposals/2026-12-08-idea.md" <<'EOF'
# Proposal: idea
- **Verdict:** feasible
## Idea
ship it
## Rules that apply
- keep the helper (CLAUDE.md)
## Current state
UNIQUE_CURRENT_STATE_SHOULD_NOT_LEAK
## Decisions
| Decision | Why | Settled by |
|---|---|---|
| keep the helper | pattern | a.py |
## Slices
### slice-1: one
- **Depends on:** none
- **Files:** `a.sh`
| 1 | helper stays | `a.sh` fails before |
EOF
) &
out=$(sh "$S" propose-session "$goal" --timeout 5); rc=$?; wait
ok "propose-session returns a card and not the study" '[[ $rc -eq 0 && "$out" == *"verdict: feasible"* && "$out" == *"keep the helper (CLAUDE.md)"* && "$out" == *"### slice-1: one"* && "$out" != *UNIQUE_CURRENT_STATE_SHOULD_NOT_LEAK* ]]'
ok "propose-card with no file is the newest finished write-up" '[[ "$(sh "$S" propose-card)" == *"PROPOSAL: $S/docs/proposals/2026-12-08-idea.md"* ]]'
: > "$FAKE/forbidden.log"
out=$(FAKE_NO_CLAUDE=1 CLAUDE_CODE_ENTRYPOINT=claude-desktop sh "$S" propose-session "$goal")
ok "desktop propose-session prints a prompt and starts nothing" 'grep -qx "mode: external" <<<"$out" && grep -qx "prompt:" <<<"$out" && grep -qF "$goal" <<<"$out" && [[ ! -s "$FAKE/forbidden.log" ]]'

Q="$T/card.md"
cat > "$Q" <<'EOF'
# Proposal: card
- **Verdict:** feasible
## Current state
UNIQUE_CURRENT_STATE_SHOULD_NOT_LEAK
## Rules that apply
- keep the helper (CLAUDE.md)
## Decisions
| Decision | Why | Settled by |
|---|---|---|
| keep the helper | pattern | a.py |
## Slices
### slice-1: first
- **Depends on:** none
- **Files:** `a.sh`
### slice-2: second
- **Depends on:** slice-1
- **Files:** `b.sh`
EOF
U="$T/card"; repo "$U"; sh "$U" fleet start "$Q" --max 1 >/dev/null
cw() { jq -r --arg n "$1" '.slices[$n].worktree' "$U/.git/shepherd/_fleet/card.json"; }
: > "$FAKE/claude.log"
card=$(sh "$U" fleet card)
ok "a running fleet card has counts and not the study" '[[ "$card" == *"running: 1 pending: 1 gated: 0"* && "$card" == *"stops_left:"* && "$card" == *"wait_budget_s: 1800"* && "$card" != *UNIQUE_CURRENT_STATE_SHOULD_NOT_LEAK* && "$card" != *"keep the helper"* ]]'
ok "a card does not read slice logs" '! grep -q "	logs " "$FAKE/claude.log"'
sh "$(cw 1)" init >/dev/null
sh "$(cw 1)" set phase=waiting_user question=which-cache
card=$(sh "$U" fleet card)
ok "input with no recommendation asks" '[[ "$card" == *"slice-1 input"* && "$card" == *"question: which-cache"* && "$card" == *"recommendation: missing"* && "$card" == *"action: ask"* && "$card" == *"keep the helper (CLAUDE.md)"* && "$card" != *UNIQUE_CURRENT_STATE_SHOULD_NOT_LEAK* ]]'
sh "$(cw 1)" decision --title unsettled --decision "recommendation: keep the helper" --why "options: helper | new. no record of the check"
card=$(sh "$U" fleet card)
ok "a recommendation without checked asks" '[[ "$card" == *"recommendation: missing"* && "$card" == *"action: ask"* ]]'
sh "$(cw 1)" decision --title unsettled --decision "recommendation: keep the helper" --why "options: helper | new. checked: no rule settles it"
card=$(sh "$U" fleet card)
ok "a checked recommendation is an accept" '[[ "$card" == *"recommendation: keep the helper"* && "$card" == *"action: accept unless a rule or decision above forbids this recommendation"* ]]'
printf 'keep the helper\nproposal rules and decisions do not forbid it\n' > "$T/note.txt"
sh "$U" fleet note 1 "$T/note.txt" >/dev/null
ok "note appends a decision without dropping the study" '[[ "$(grep -c UNIQUE_CURRENT_STATE_SHOULD_NOT_LEAK "$Q")" == 1 && "$(grep -c "fleet card slice-1" "$Q")" == 1 ]]'
sh "$(cw 1)" set phase=done pr:=77
echo OPEN > "$FAKE/pr-77"
sh "$U" fleet next >/dev/null
echo MERGED > "$FAKE/pr-77"
sh "$(cw 2)" init >/dev/null
sh "$(cw 2)" set phase=waiting_user question=which-cache
sh "$(cw 2)" decision --title unsettled --decision "recommendation: keep the helper" --why "options: helper | new. checked: no rule settles it"
card=$(sh "$U" fleet card)
ok "a slice stacked on a merged base retargets" '[[ "$card" == *"slice-2 input action: retarget"* && "$card" == *"target: main"* && "$card" == *"recommendation: keep the helper"* && "$card" != *"action: accept"* && "$card" == *"slice-1 merged action: next"* ]]'
sid=$(jq -r '.slices["2"].session' "$U/.git/shepherd/_fleet/card.json")
jq --arg id "$sid" 'map(if .sessionId == $id then .state = "blocked" else . end)' "$FAKE/agents.json" > "$FAKE/agents.tmp" && mv "$FAKE/agents.tmp" "$FAKE/agents.json"
sh "$(cw 2)" set phase=implement
card=$(sh "$U" fleet card)
ok "a stalled slice prints attach and not a log" '[[ "$card" == *"slice-2 stalled action: tell the user"* && "$card" == *"attach: claude attach ${sid:0:8}"* ]]'
M="$T/m"; repo "$M"; sh "$M" fleet start "$P" --max 3 >/dev/null; sh "$M" fleet wait --timeout 0 >/dev/null
git -C "$(slice_wt "$M" 1)" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
slice_set "$M" 1 phase=done pr:=31
ok "a ready slice that blocks a pending slice wakes the lead after starting its dependent" '[[ "$(wait_rc "$M")" == "slice-1: running/- -> ready/done dispatched slice-2 on fleet/plan/slice-1 ("*") rc=0" ]]'
ok "the card names the merge that unblocks it" 'sh "$M" fleet card | grep -qx "merge: slice-1 (#31) then slice-3 can start; action: tell the user"'
echo MERGED > "$FAKE/pr-31"
ok "a merge runs fleet next and wait keeps waiting" '[[ "$(wait_rc "$M")" == "dispatched slice-3 on main ("*") handled without the lead: slice-1: ready/done -> merged/done no change needs the lead after 0s rc=3" ]]'
slice_set "$M" 2 phase=done pr:=32
ok "a ready slice stacked on a merged branch wakes the lead without next" '[[ "$(wait_rc "$M")" == "slice-2: running/- -> ready/done rc=0" ]]'
mkdir "$T/p2"; printf '### slice-1: x\n- **Depends on:** none\n- **Files:** `a`\n### slice-2: y\n- **Depends on:** none\n- **Files:** `b`\n' > "$T/p2/plan.md"
N="$T/n"; repo "$N"; sh "$N" fleet start "$T/p2/plan.md" >/dev/null; sh "$N" fleet wait --timeout 0 >/dev/null
slice_set "$N" 1 phase=done pr:=41
ok "a timeout names the changes it handled without the lead" '[[ "$(wait_rc "$N")" == "handled without the lead: slice-1: running/- -> ready/done no change needs the lead after 0s rc=3" ]]'
slice_set "$N" 2 phase=done pr:=42
ok "the first time every slice is ready wakes the lead" '[[ "$(wait_rc "$N")" == "slice-2: running/- -> ready/done rc=0" ]]'
echo MERGED > "$FAKE/pr-41"
ok "a merge after the report stays quiet" '[[ "$(wait_rc "$N")" == "handled without the lead: slice-1: ready/done -> merged/done no change needs the lead after 0s rc=3" ]]'
echo MERGED > "$FAKE/pr-42"
ok "the last merge wakes the lead" '[[ "$(wait_rc "$N")" == "slice-2: ready/done -> merged/done rc=0" ]]'
mkdir "$T/p4"; printf '### slice-1: r\n- **Depends on:** none\n- **Files:** `a`\n### slice-2: q\n- **Depends on:** slice-1\n- **Files:** `a`, `b`\n### slice-3: p\n- **Depends on:** none\n- **Files:** `a`\n' > "$T/p4/plan.md"
R="$T/r4"; repo "$R"; sh "$R" fleet start "$T/p4/plan.md" --max 3 >/dev/null; sh "$R" fleet wait --timeout 0 >/dev/null
git -C "$(slice_wt "$R" 1)" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
slice_set "$R" 1 phase=done pr:=95
ok "a pending slice the dispatched dependent still blocks does not wake the lead" '[[ "$(wait_rc "$R")" == "dispatched slice-2 on fleet/plan/slice-1 ("*") handled without the lead: slice-1: running/- -> ready/done no change needs the lead after 0s rc=3" ]]'

printf '### slice-1: bottom\n- **Depends on:** none\n- **Files:** `a.sh`\n### slice-2: middle\n- **Depends on:** slice-1\n- **Files:** `a.sh`\n### slice-3: top\n- **Depends on:** slice-2\n- **Files:** `a.sh`\n' > "$T/chain.md"
CH="$T/chain"; repo "$CH"; sh "$CH" fleet start "$T/chain.md" --max 3 >/dev/null
crec="$CH/.git/shepherd/_fleet/chain.json"
cwt() { jq -r --arg n "$1" '.slices[$n].worktree' "$crec"; }
cset() { (cd "$(cwt "$1")" && bash "$CLI" init >/dev/null && bash "$CLI" set "${@:2}"); }
cset 1 phase=done pr:=81
sh "$CH" fleet next >/dev/null
ok "a shared-file chain stacks the middle slice" '[[ "$(jq -r ".slices[\"2\"].base" "$crec")" == fleet/chain/slice-1 && "$(jq -r ".slices[\"3\"].session" "$crec")" == null ]]'
git -C "$(cwt 2)" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
cset 2 phase=done pr:=82
sh "$CH" fleet next >/dev/null
ok "a ready transitive dependency does not keep the top slice gated" '[[ "$(jq -r ".slices[\"3\"].base" "$crec")" == fleet/chain/slice-2 && "$(git -C "$(cwt 3)" rev-parse HEAD)" == "$(git -C "$(cwt 2)" rev-parse HEAD)" ]]'

stack_ready() {
  repo "$1"; sh "$1" fleet start "$P" --max 3 >/dev/null; sh "$1" fleet wait --timeout 0 >/dev/null
  git -C "$(slice_wt "$1" 1)" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
  slice_set "$1" 1 phase=done pr:="$2"; sh "$1" fleet wait --timeout 0 >/dev/null
  slice_set "$1" 2 phase=done pr:="$3"
}
stack_of() { jq -r '.slices["2"].stack' "$1/.git/shepherd/_fleet/plan.json"; }
links() { cat "$FAKE/gh-stack.log" 2>/dev/null | wc -l; }
before=$(links); ST="$T/st"; stack_ready "$ST" 51 52
ok "a slice on the target branch runs no gh stack command" '[[ $(links) -eq $before ]]'
ok "a ready slice on a ready slice is linked" '[[ "$(wait_rc "$ST")" == "slice-2: pending/- -> ready/done linked slice-2: #52 on #51 rc=0" && "$(tail -1 "$FAKE/gh-stack.log")" == "stack link 51 52" && "$(stack_of "$ST")" == 51 ]]'
echo MERGED > "$FAKE/pr-51"; sh "$ST" fleet wait --timeout 0 >/dev/null
ok "the card names the stack of a slice to retarget" 'sh "$ST" fleet card | grep -qx "stack: #51"'
NS="$T/ns"; stack_ready "$NS" 61 62
ok "without gh stack the wait prints one note and goes on" '[[ "$(FAKE_NO_STACK=1 wait_rc "$NS")" == "slice-2: pending/- -> ready/done note: \`gh stack link 61 62\` failed; slice-2 stays on its plain PR base rc=0" && "$(stack_of "$NS")" == null ]]'
ok "no gh stack command but link runs" '[[ -s "$FAKE/gh-stack.log" ]] && ! grep -qv "^stack link [0-9]* [0-9]*$" "$FAKE/gh-stack.log"'

echo "pass=$pass fail=$fail"; rm -rf "$T"
(( fail == 0 ))
