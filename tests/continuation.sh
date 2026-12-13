#!/usr/bin/env bash
# After a push and a merge-ready PR: wait-ci, wait-merge, after-merge,
# source-commit of a write-up, and empty repositories, on throwaway repos with a
# local bare origin and a stub `gh` that prints the PR state from a file, or the
# next check state from $T/ci.
# usage: bash tests/continuation.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"; CLI="$REPO/scripts/shepherd.sh"; HOOKS="$REPO/hooks"
T=$(cd "$(mktemp -d)" && pwd -P); pass=0; fail=0
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
commit() { git -C "$1" -c user.name=t -c user.email=t@t commit -q "${@:2}"; }
sh() { (cd "$1" && shift && bash "$CLI" "$@"); }
pr_state() { printf '%s\n' "$1" >"$T/pr-state"; }
ci_seq() { rm -rf "$T/ci"; mkdir "$T/ci"; local i=0 c; for c in "$@"; do i=$((i+1)); printf '%s' "$c" >"$T/ci/$i"; done; }

mkdir "$T/bin"
cat >"$T/bin/gh" <<STUB
#!/bin/sh
if [ "\$2" = checks ]; then
  [ -f "$T/ci-warn" ] && echo "A new release of gh is available" >&2
  f=\$(ls "$T/ci" | head -n1); s=0
  case "\$(cat "$T/ci/\$f")" in
    "") echo "no checks reported on the 'x' branch" >&2; s=1 ;;
    ERR) echo "HTTP 401: Bad credentials" >&2; s=1 ;;
    *) cat "$T/ci/\$f" ;;
  esac
  [ "\$(ls "$T/ci" | wc -l)" -gt 1 ] && rm "$T/ci/\$f"; exit \$s
fi
cat "$T/pr-state"
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"

git init -q --bare "$T/origin.git"
git init -q -b main "$T/r"; commit "$T/r" --allow-empty -m init
git -C "$T/r" remote add origin "$T/origin.git"; git -C "$T/r" push -q -u origin main
git -C "$T/r" switch -q -c feat/x
sh "$T/r" init >/dev/null 2>&1
echo a >"$T/r/a.txt"; git -C "$T/r" add a.txt; commit "$T/r" -m a

# 1. wait-merge exit codes
ok "wait-merge needs a PR" '! sh "$T/r" wait-merge --timeout 0 >/dev/null 2>&1'
sh "$T/r" set pr:=7
pr_state MERGED; ok "wait-merge: merged exits 0" 'sh "$T/r" wait-merge --timeout 0 | grep -q "PR #7 merged"'
pr_state CLOSED; sh "$T/r" wait-merge --timeout 0 >/dev/null; ok "wait-merge: closed exits 4" '[[ $? -eq 4 ]]'
pr_state OPEN; sh "$T/r" wait-merge --timeout 0 >/dev/null; ok "wait-merge: open past timeout exits 3" '[[ $? -eq 3 ]]'

# 1b. wait-ci
ci() { printf '{"name":"%s","bucket":"%s","link":"https://ci/%s"}' "$1" "$2" "$1"; }
wait_ci() { SHEPHERD_FLEET_INTERVAL=0 sh "$T/r" wait-ci "$@"; }
ci_seq "" "[$(ci t pending)]" "[$(ci t pass)]"
wait_ci --timeout 5 >"$T/out"
ok "wait-ci: waits through no checks and pending, then exits 0" '[[ $? -eq 0 ]] && grep -q "CI green on PR #7" "$T/out" && [[ "$(ls "$T/ci")" == 3 ]]'
touch "$T/ci-warn"; ci_seq "[$(ci t pass)]"; wait_ci --timeout 0 >"$T/out" 2>&1
ok "wait-ci: a gh notice on stderr does not break the JSON" '[[ $? -eq 0 ]] && grep -q "CI green" "$T/out"'
rm "$T/ci-warn"
ci_seq "[$(ci a pass),$(ci b fail),$(ci c cancel),$(ci d skipping)]"
wait_ci --timeout 0 >"$T/out"; ok "wait-ci: red exits 1" '[[ $? -eq 1 ]]'
ok "wait-ci: prints only failing and cancelled checks" 'grep -q "https://ci/b" "$T/out" && grep -q "https://ci/c" "$T/out" && ! grep -qE "ci/a|ci/d" "$T/out"'
ci_seq ""; wait_ci --timeout 0 >"$T/out"; ok "wait-ci: no checks past timeout exits 3" '[[ $? -eq 3 ]] && grep -q "no checks registered" "$T/out"'
ci_seq "[]"; wait_ci --timeout 0 >"$T/out"; ok "wait-ci: an empty check list past timeout says no checks" '[[ $? -eq 3 ]] && grep -q "no checks registered" "$T/out"'
ci_seq "[$(ci t pending)]"; wait_ci --timeout 0 >"$T/out"; ok "wait-ci: pending past timeout exits 3" '[[ $? -eq 3 ]] && grep -q "still pending" "$T/out"'
ci_seq ERR; wait_ci --timeout 5 >"$T/out" 2>&1
ok "wait-ci: a gh error exits 2 with the error, not as no checks" '[[ $? -eq 2 ]] && grep -q "Bad credentials" "$T/out" && ! grep -q "no checks registered" "$T/out"'

# 2. waiting_merge lets the turn end; an active phase does not
stop() { jq -n --arg d "$T/r" '{cwd:$d}' | bash "$HOOKS/stop.sh"; }
sh "$T/r" set phase=waiting_merge; ok "stop hook passes waiting_merge" '[[ -z "$(stop)" ]]'
sh "$T/r" set phase=implement; ok "stop hook blocks implement" 'stop | grep -q block'
sh "$T/r" set phase=waiting_merge

# 2b. handoff to an implementer session
mkdir -p "$T/hb"; : >"$T/claude.log"
cat >"$T/hb/claude" <<STUB
#!/usr/bin/env bash
if [[ "\$1" == agents ]]; then
  [[ -f "$T/agents.json" ]] && cat "$T/agents.json" || echo '[]'; exit 0
fi
printf '%s\t%s\n' "\$PWD" "\$*" >>"$T/claude.log"
jq -nc --arg name "\$3" --argjson t "\$(date +%s)000" '[{sessionId: "impl-1", name: \$name, startedAt: \$t, state: "working"}]' >"$T/agents.json"
STUB
chmod +x "$T/hb/claude"
H="$T/h"; git -C "$T/r" worktree add -q -b feat/h "$H" main
handoff() { (cd "$H" && PATH="$T/hb:$PATH" CLAUDE_CODE_SESSION_ID=planner-1 SHEPHERD_FLEET_START_TIMEOUT=2 bash "$CLI" "$@"); }
sh "$H" init >/dev/null 2>&1; sh "$H" set phase=implement
echo dirty >"$H/a.txt"; git -C "$H" add a.txt
ok "handoff refuses uncommitted changes" '! handoff handoff --model sonnet >/dev/null 2>&1 && [[ ! -s "$T/claude.log" && "$(sh "$H" get phase)" == implement ]]'
commit "$H" -m dirty
ok "next never prints handoff without implementer_model" '! handoff next | grep -q "action: handoff"'
printf 'b\n' >"$T/brief.md"; sh "$H" brief "$T/brief.md" >/dev/null; sh "$H" acceptance a.txt; sh "$H" set implementer_model=sonnet
ok "next prints handoff once the brief and acceptance tests exist" 'handoff next | grep -q "action: handoff"'
handoff handoff --model sonnet --reason "contained slice" >/dev/null 2>&1
ok "handoff starts claude --bg --model sonnet in the worktree" 'grep -qE "^$H	--bg -n [^ ]+ --model sonnet /shepherd:run" "$T/claude.log"'
ok "handoff sets handed_off, the role, and the model" '[[ "$(sh "$H" get phase) $(sh "$H" get role) $(sh "$H" get implementer_model)" == "handed_off implementer sonnet" ]]'
ok "handoff records the new session in a decision" 'grep -q "^- \*\*Decision:\*\* session impl-1$" "$(sh "$H" dir)/decisions.md"'
ok "stop hook passes handed_off" '[[ -z "$(jq -n --arg d "$H" "{cwd:\$d}" | bash "$HOOKS/stop.sh")" ]]'
ok "next tells the planner to stop and another session to take over" \
  'handoff next | grep -q "action: stop" && (cd "$H" && CLAUDE_CODE_SESSION_ID=impl-1 bash "$CLI" next) | grep -q "action: take-over"'
ok "session start names the role" 'jq -n --arg d "$H" "{cwd:\$d}" | bash "$HOOKS/session-start.sh" | jq -r .hookSpecificOutput.additionalContext | grep -q "role: implementer on sonnet"'
ok "a non-Opus implementer cannot record acceptance-change" '! sh "$H" decision --title acceptance-change --decision x --why y >/dev/null 2>&1'
sh "$H" set phase=implement implementer_model=opus
ok "an Opus implementer records acceptance-change" 'sh "$H" decision --title acceptance-change --decision x --why y'
git -C "$H" -c user.name=t -c user.email=t@t commit -q --allow-empty -m e
sh "$H" set phase=implement role:=null implementer_model:=null
mkdir -p "$T/hf"; printf '#!/bin/sh\nexit 1\n' >"$T/hf/claude"; chmod +x "$T/hf/claude"
ok "handoff refuses an unknown effort" ': >"$T/claude.log"; handoff handoff --model sonnet --effort huge 2>&1 | grep -q "unknown effort huge" && [[ ! -s "$T/claude.log" && "$(sh "$H" get phase)" == implement ]]'
sh "$H" set implementer_model=sonnet implementer_effort=low
ok "next passes the effort to handoff" 'handoff next | grep -qx "then: run handoff --model sonnet --effort low, then end the turn"'
: >"$T/claude.log"; handoff handoff --model sonnet --effort low >/dev/null 2>&1
ok "handoff --effort starts claude with that effort" 'grep -qE "^$H	--bg -n [^ ]+ --model sonnet --effort low /shepherd:run" "$T/claude.log" && [[ "$(sh "$H" get implementer_effort)" == low ]]'
git -C "$H" -c user.name=t -c user.email=t@t commit -q --allow-empty -m f
sh "$H" set phase=implement role:=null implementer_model:=null implementer_effort:=null
ok "a failed start reverts the state" \
  '! (cd "$H" && PATH="$T/hf:$PATH" bash "$CLI" handoff --model sonnet) >/dev/null 2>&1 && [[ "$(sh "$H" get phase)" == implement && -z "$(sh "$H" get role)" ]]'
ok "the desktop app path prints the prompt and starts nothing" \
  ': >"$T/claude.log"; (cd "$H" && PATH="$T/hb:$PATH" CLAUDE_CODE_ENTRYPOINT=claude-desktop bash "$CLI" handoff --model sonnet) | grep -q "^prompt: /shepherd:run" && [[ ! -s "$T/claude.log" && "$(sh "$H" get phase)" == handed_off ]]'
git -C "$T/r" worktree remove --force "$H"

# 3. after-merge
pr_state OPEN; ok "after-merge refuses an unmerged PR" '! sh "$T/r" after-merge >/dev/null 2>&1 && [[ "$(git -C "$T/r" branch --show-current)" == feat/x ]]'
git clone -q -b main "$T/origin.git" "$T/other"
git -C "$T/other" fetch -q "$T/r" feat/x && git -C "$T/other" merge -q --ff-only FETCH_HEAD
commit "$T/other" --allow-empty -m "merge commit"; git -C "$T/other" push -q origin main
pr_state MERGED
echo b >"$T/r/a.txt"
ok "after-merge refuses uncommitted changes" '! sh "$T/r" after-merge >/dev/null 2>&1 && [[ "$(git -C "$T/r" branch --show-current)" == feat/x ]]'
git -C "$T/r" checkout -q a.txt
state="$T/r/.git/shepherd/feat__x"
ok "origin main moved past the branch" '[[ "$(git -C "$T/origin.git" rev-parse main)" != "$(git -C "$T/r" rev-parse main)" ]]'
ok "after-merge switches to the target at the remote tip" \
  'sh "$T/r" after-merge | grep -q "on main" && [[ "$(git -C "$T/r" branch --show-current)" == main && "$(git -C "$T/r" rev-parse HEAD)" == "$(git -C "$T/origin.git" rev-parse main)" ]]'
ok "after-merge records the merge and sets done" 'grep -q "PR #7 merged" "$state/decisions.md" && [[ "$(jq -r .phase "$state/state.json")" == done ]]'

W="$T/wt"; git -C "$T/r" worktree add -q -b feat/y "$W" main
sh "$W" init >/dev/null 2>&1; sh "$W" set pr:=8
ok "after-merge stays put when the target is checked out elsewhere" \
  'sh "$W" after-merge | grep -q "checked out in $T/r" && [[ "$(git -C "$W" branch --show-current)" == feat/y ]]'
git -C "$T/r" switch -q -c parked
mkdir -p "$T/r/.git/shepherd/_fleet"
jq -n --arg w "$W" '{slug:"s", target:"main", slices:{"1":{worktree:$w, base:"main"}}}' >"$T/r/.git/shepherd/_fleet/s.json"
ok "after-merge stays put in a fleet slice" \
  'sh "$W" after-merge | grep -q "fleet slice" && [[ "$(git -C "$W" branch --show-current)" == feat/y ]]'
rm "$T/r/.git/shepherd/_fleet/s.json"; git -C "$T/r" switch -q main

# 4. source-commit
git -C "$T/r" switch -q -c feat/z; sh "$T/r" init >/dev/null 2>&1
mkdir -p "$T/r/docs/proposals"; P="$T/r/docs/proposals/2026-01-01-idea.md"
printf '# Proposal: Add the idea\n\nbody\n' >"$P"
echo staged >"$T/r/s.txt"; git -C "$T/r" add s.txt
git -C "$T/r" config user.name t; git -C "$T/r" config user.email t@t
ok "source-commit commits an untracked write-up" 'sh "$T/r" source-commit docs/proposals/2026-01-01-idea.md | grep -q committed'
ok "commit subject is docs(proposals): <title>" '[[ "$(git -C "$T/r" log -1 --format=%s)" == "docs(proposals): Add the idea" ]]'
ok "commit holds only the write-up" '[[ "$(git -C "$T/r" show --name-only --format= HEAD)" == docs/proposals/2026-01-01-idea.md ]] && git -C "$T/r" diff --cached --name-only | grep -qx s.txt'
ok "source-commit records a decision" 'grep -q "source committed" "$T/r/.git/shepherd/feat__z/decisions.md"'
ok "source-commit leaves a committed write-up alone" 'sh "$T/r" source-commit "$P" | grep -q "already committed" && [[ "$(git -C "$T/r" log -1 --format=%s)" == "docs(proposals): Add the idea" ]]'
echo more >>"$P"
ok "source-commit commits a modified write-up" 'sh "$T/r" source-commit "$P#slice-1" | grep -q committed && [[ -z "$(git -C "$T/r" status --porcelain -- "$P")" ]]'
printf 'docs/ignored.md\n' >>"$T/r/.git/info/exclude"; printf '# Proposal: Hidden\n' >"$T/r/docs/ignored.md"
ok "source-commit reports an ignored write-up" 'sh "$T/r" source-commit "$T/r/docs/ignored.md" | grep -q "ignored by git"'
printf '# Proposal: Outside\n' >"$T/outside.md"; head=$(git -C "$T/r" rev-parse HEAD)
ok "source-commit skips a file outside the worktree" 'sh "$T/r" source-commit "$T/outside.md" | grep -q "outside this worktree" && [[ "$(git -C "$T/r" rev-parse HEAD)" == "$head" ]]'

# 5. empty repository
git init -q --bare "$T/empty.git"; git clone -q "$T/empty.git" "$T/e" 2>/dev/null
git -C "$T/e" config user.name t; git -C "$T/e" config user.email t@t
boot='git symbolic-ref HEAD refs/heads/main && git commit --allow-empty -m "chore: initial commit" && git push -u origin main'
ok "branch-name in an empty repo names the bootstrap command" \
  '! sh "$T/e" branch-name --apply --summary x 2>"$T/err" >/dev/null && grep -q "no commits yet" "$T/err" && grep -qF "$boot" "$T/err"'
ok "init in an empty repo names the bootstrap command" \
  '! sh "$T/e" init 2>"$T/err" >/dev/null && grep -qF "$boot" "$T/err" && ! grep -q "not inside a git repository" "$T/err"'
ok "propose start in an empty repo prints the bootstrap note" 'sh "$T/e" propose start --slug idea | grep -qF "note: this repository has no commits yet"'
sh "$T/e" propose end >/dev/null
ok "the bootstrap command makes branch-name work" \
  '(cd "$T/e" && eval "$boot") >/dev/null 2>&1 && git -C "$T/empty.git" rev-parse -q --verify main >/dev/null && [[ "$(sh "$T/e" branch-name --apply --summary x)" == feat/x ]]'

# 6. docs
ok "README documents after_done" 'grep -q "^| \`after_done\` |" "$REPO/README.md"'
ok "skill waits for a merge only when after_done is wait_merge" 'grep -q "^4\. If \`after_done\` in \`.claude/shepherd.json\` is \`wait_merge\`" "$REPO/skills/run/SKILL.md"'
ok "skill runs wait-ci in the background" 'grep -qF "in the background: \`\$SHEPHERD wait-ci\`" "$REPO/skills/run/SKILL.md"'
ok "skill runs wait-merge in the background" 'grep -q "wait-merge\` \*\*as a background command\*\*" "$REPO/skills/run/SKILL.md"'

echo "pass=$pass fail=$fail"; git -C "$T/r" worktree remove --force "$W"; rm -rf "$T"
(( fail == 0 ))
