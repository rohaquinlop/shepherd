#!/usr/bin/env bash
# Push gates on a throwaway repo with a local bare origin: the PreToolUse hook
# (hooks/pre-push.sh) and the git gate `shepherd init` installs.
# usage: bash tests/hooks.sh [shepherd checkout]   (default: this checkout)
set -u
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"; CLI="$REPO/scripts/shepherd.sh"; HOOKS="$REPO/hooks"
T=$(cd "$(mktemp -d)" && pwd -P); pass=0; fail=0
ok() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
commit() { git -C "$1" -c user.name=t -c user.email=t@t commit -q "${@:2}"; }

git init -q --bare "$T/origin.git"
git init -q -b main "$T/r"; commit "$T/r" --allow-empty -m init
git -C "$T/r" remote add origin "$T/origin.git"
mkdir "$T/r/.husky"
for h in pre-push pre-commit; do
  printf '#!/bin/sh\necho "%s $*" >>"%s/repo-hook.log"\n' "$h" "$T" >"$T/r/.husky/$h"; chmod +x "$T/r/.husky/$h"
done
git -C "$T/r" config core.hooksPath .husky
git -C "$T/r" add .husky; commit "$T/r" -m husky; git -C "$T/r" push -q origin main
: >"$T/repo-hook.log"
W="$T/wt"; git -C "$T/r" worktree add -q -b feat/x "$W" main
(cd "$W" && bash "$CLI" init >/dev/null)
commit "$W" --allow-empty -m a

probe() { jq -n --arg c "$1" --arg d "${2:-$W}" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$d}' | bash "$HOOKS/${3:-pre-push.sh}"; }
denied() { probe "$@" | grep -q '"deny"'; }
pushes() { (cd "$W" && eval "$1") >/dev/null 2>&1; }
clear_head() { (cd "$W" && bash "$CLI" set "cleared_tree=$(git rev-parse 'HEAD^{tree}')"); }

# 1. uncleared tree: git rejects every shape; the hook leaves it to the git gate
shapes=(
  $'echo ok\ngit push origin feat/x'
  'bash -c "git push origin feat/x"'
  'command git push origin feat/x'
  '`git push origin feat/x`'
  'env FOO=1 git push origin feat/x'
  'git push origin +feat/x'
  'git push origin HEAD:refs/heads/feat/x'
  'git push origin $(git rev-parse HEAD):refs/heads/feat/x'
)
for c in "${shapes[@]}"; do
  ok "git rejects uncleared: ${c//$'\n'/\\n}" '! pushes "$c"'
done
ok "origin has no feat/x" '! git -C "$T/origin.git" rev-parse -q --verify refs/heads/feat/x >/dev/null'
ok "main worktree keeps its hooksPath" '[[ "$(git -C "$T/r" config core.hooksPath)" == .husky ]]'
ok "hook leaves an uncleared push to the git gate" '! denied "git push origin feat/x"'
ok "hook checks the tree when the push may run elsewhere" \
  'denied "git -C ../r push origin feat/x" && denied "cd ../r && git push origin feat/x"'
ok "hook leaves bash -c and git -c pushes to the git gate" '! denied "bash -c \"git push origin feat/x\"" && ! denied "git -c user.name=t push origin feat/x"'
git -C "$W" config --worktree --unset core.hooksPath
ok "hook denies an uncleared push when the git gate is not installed" 'denied "git push origin feat/x"'
(cd "$W" && bash "$CLI" init >/dev/null)

# 2. cleared tree: --no-verify, hooksPath overrides, merges, and gate removal still denied
clear_head
deep='git push --no-verify origin feat/x'; for _ in 1 2 3 4 5 6; do deep="bash -c $(printf %q "$deep")"; done
for c in 'git push --no-verify origin feat/x' \
  'git -c core.hooksPath=/dev/null push origin feat/x' 'GIT_CONFIG_COUNT=1 git push origin feat/x' \
  $'export GIT_CONFIG_PARAMETERS=x\ngit push origin feat/x' 'if true; then git push --no-verify origin feat/x; fi' \
  'eval "git push --no-verify origin feat/x"' \
  'while true; do gh pr merge 1; done' \
  '$(command -v git) push --no-verify origin feat/x' 'g=git; $g push --no-verify origin feat/x' \
  'GIT_CONFIG_COUNT=1 $(command -v git) push origin feat/x' \
  "$deep" 'gh -R o/r pr merge 1' 'gh -R o/r api -X PUT repos/o/r/pulls/1/merge' \
  'gh api -X PUT "repos/o/r/pulls/1/merge?x=1"' "\$'gh' pr merge 1" \
  'GIT_DIR=$(git rev-parse --git-common-dir) git push origin other:feat/x' 'git --git-dir=../r/.git push origin feat/x' \
  "zsh -c 'git push --no-verify origin feat/x'" 'git {push,} --no-verify origin feat/x' 'git pu{s,}h --no-v{e,}rify origin feat/x' \
  "git pu''sh --no-verify origin feat/x" \
  'git config --worktree --unset core.hooksPath; ls' 'git config extensions.worktreeConfig false' \
  'rm -rf .git/worktrees/wt/shepherd/_githooks' 'rm -f ../r/.git/worktrees/wt/shepherd/feat__x/state.json' \
  'rm -rf ../r/.git/worktrees/wt/shepherd' 'rm -f ../r/.git/worktrees/wt/config.worktree' \
  'cd ../r/.git/worktrees/wt/shepherd/_githooks && rm -f pre-push' '(cd ../r/.git/worktrees/wt/shepherd && rm -rf feat__x)' \
  'rm -rf .git/worktrees/wt/shepherd/_fleet/../_githooks' '$(command -v gh) pr merge 1' 'g=gh; $g pr merge 1' \
  'caffeinate -i gh pr merge 1' 'find . -exec gh pr merge {} \;' '$(command -v gh) api -X PUT repos/o/r/pulls/1/merge' \
  'rm -rf $(git rev-parse --git-dir)/shepherd' 'g=git; $g config --unset core.hooksPath' \
  '$(command -v git) config --worktree --unset core.hooksPath' 'git config --worktree core.hooksPath /tmp/x' \
  'git config --worktree --remove-section core' 'git config --worktree --rename-section core x' 'git config --worktree --rename-section x core' \
  'git config --rename-section x extensions' 'git config remove-section core' 'git config unset core.hooksPath' \
  'git config core.hooksPath 2>&1 /x' 'git config --comment --get core.hooksPath /x' 'git config -f get core.hooksPath /x' \
  'rm -rf $(git rev-parse --git-dir)//shepherd' 'rm -rf $(git rev-parse --git-dir)/./shepherd' \
  'rm -rf $(git rev-parse --git-dir)/x/../shepherd' 'gh pr {merge,} 1' \
  'gh pr mer{g,}e 1' 'rm -rf .git/worktrees/wt/sh{e,}pherd' \
  'export GIT_{DIR,}=../r/.git; git push origin feat/x' 'env GIT_{DIR,}=../r/.git git push origin feat/x' \
  'cd "/x/My Repo/.git/shepherd" && rm -f state.json' 'bash -c "cd x; git push --no-verify origin feat/x"' \
  'export GIT_"DIR"=../r/.git; git push origin feat/x' 'declare -x GIT_{CONFIG_COUNT,}=1; git push origin feat/x'; do
  ok "hook denies: ${c//$'\n'/\\n}" 'denied "$c"'
done
for c in 'grep -n hooksPath hooks/pre-push.sh' 'grep GIT_CONFIG .husky/pre-push' \
  'git push -u origin feat/x' 'git config user.name t' 'git push -F origin feat/x' 'rm -f shepherd-notes.txt' \
  'rm -f docs/shepherd/x' 'git config --get core.hooksPath' 'git config --worktree core.hooksPath' \
  'git config --get core.hooksPath 2>&1' 'git config get core.hooksPath 2>&1' 'git config --remove-section alias' \
  'rm -rf $(git rev-parse --git-dir)/../shepherd' 'git push origin "{a,b}"' 'mkdir -p a/{b,c}'; do
  ok "hook allows: $c" '! denied "$c"'
done
ok "push then rm -f is not a force push" '! denied "git push origin feat/x && rm -f x"'
for c in 'git -C . push --force origin feat/x' 'cd . && git push -uf origin feat/x' 'git -C . push origin +feat/x' \
  'git -C . push --force-with-lease origin feat/x' 'git -C . push origin :feat/x' 'cd . && git push -d origin feat/x' \
  'git -C . push --delete origin feat/x' 'git -C . push --mirror origin' 'git -C . push --prune origin feat/x'; do
  ok "hook denies a force or delete push that may run elsewhere: $c" 'denied "$c"'
done
ok "hook allows a cleared push that may run elsewhere" '! denied "git -C . push -u origin feat/x"'
git -C "$W" config --worktree --unset core.hooksPath
ok "hook denies force and delete pushes when the git gate is not installed" \
  'denied "git push --force origin feat/x" && denied "git push --delete origin feat/x" && ! denied "git push -u origin feat/x"'
(cd "$W" && bash "$CLI" init >/dev/null)
ok "cleared push passes" 'pushes "git push -u origin feat/x"'
ok "git gate chains to the repo pre-push" 'grep -q "^pre-push origin" "$T/repo-hook.log"'
commit "$W" --amend --allow-empty -m b; clear_head
for c in 'git push --force origin feat/x' 'git push -f origin feat/x' 'git push -uf origin feat/x' 'git push origin +feat/x' \
  'git push --force-with-lease origin feat/x'; do
  ok "git rejects a rewrite of a cleared tree: $c" '! pushes "$c"'
done
for c in 'git push origin :feat/x' 'git push --delete origin feat/x' 'git push -d origin feat/x'; do
  ok "git rejects deleting a shepherd branch: $c" '! pushes "$c" && git -C "$T/origin.git" rev-parse -q --verify refs/heads/feat/x >/dev/null'
done
echo 'exit 1' >"$W/t.sh"; git -C "$W" add t.sh; commit "$W" -m acc
(cd "$W" && bash "$CLI" acceptance t.sh >/dev/null)
echo 'exit 0' >"$W/t.sh"; git -C "$W" add t.sh; commit "$W" -m weaken; clear_head
ok "git rejects a cleared tree that changed an acceptance file" \
  '(cd "$W" && git push origin HEAD:refs/heads/acc 2>&1) | grep -q "acceptance file t.sh changed"'
git -C "$W" config --worktree --unset core.hooksPath
ok "hook denies a changed acceptance file when the git gate is not installed" 'denied "git push origin feat/x"'
(cd "$W" && bash "$CLI" init >/dev/null && bash "$CLI" set acceptance:=null >/dev/null)

# 3. merges
ok "hook denies gh pr merge on line 2" 'denied $'"'"'echo ok\ngh pr merge 1'"'"''
ok "hook denies gh api PUT merge" 'denied "gh api -X PUT repos/o/r/pulls/1/merge"'
ok "hook allows gh api GET merge" '! denied "gh api repos/o/r/pulls/1/merge"'
for c in $'git commit -m "a\nb" && gh pr merge 1' $'git commit -m "a\nb" && rm -rf .git/shepherd' \
  $'git commit -m "a\nb" && git config core.hooksPath x' $'cat > f <<EOF\ndon\'t\nEOF\ngh pr merge 1' \
  $'git commit -m "a <<<x\nb" && rm -rf .git/shepherd' $'echo hi # don\'t\nrm -rf .git/shepherd' $'echo hi # don\'t\ngh pr merge 1'; do
  ok "hook denies after a multi-line quote: ${c//$'\n'/\\n}" 'denied "$c"'
done

# 3b. PR text never cites local-only files
mkdir -p "$W/docs/proposals" "$T/r/docs/proposals"; echo x >"$W/docs/proposals/x.md"; echo y >"$T/r/docs/proposals/y.md"
git -C "$T/r" add docs; commit "$T/r" -m prop; git -C "$T/r" push -q origin main
printf 'Implements docs/proposals/x.md#slice-2.\n' >"$T/body-local.md"
printf 'Fixes #68. See docs/proposals/y.md and https://example.com/a.\n' >"$T/body-ok.md"
ok "hook denies a PR body file naming an untracked proposal, and names it" \
  'probe "gh pr create --title t --body-file $T/body-local.md" | grep -q "docs/proposals/x.md"'
for c in 'gh pr create --title t --body "see decisions.md"' 'gh pr edit 3 -b "notes in .git/shepherd/feat__x"' \
  'gh pr comment 3 --body="from brief.md"' "gh pr create --title 'per source.md' --body x" \
  'gh pr create -t "see decisions.md" -b x' "gh pr create -t t -F $T/body-local.md" "gh pr edit 3 --body-file=$T/body-local.md" \
  "gh pr create --title=state.json --body x" \
  $'gh pr create --title t --body "$(cat <<\'EOF\'\nSee .claude/worktrees/a (local).\nEOF\n)"'; do
  ok "hook denies PR text naming a local-only path: ${c//$'\n'/\\n}" 'denied "$c"'
done
ok "hook allows a PR body naming a target-branch file, an issue, or a URL" \
  '! denied "gh pr create -B docs/proposals/x.md --title t --body ok" && ! denied $'"'"'cat <<<x\ngh pr create --title t --body ok\necho decisions.md'"'"' && ! denied "gh pr create --title t --body-file $T/body-ok.md" && ! denied "gh pr create --base fleet/x/slice-9 --title t --body \"Fixes #68\""'
ok "hook denies shepherd reply with a file naming a local-only path" \
  'denied "bash $CLI reply 12 $T/body-local.md" && ! denied "bash $CLI reply 12 $T/body-ok.md"'
rm -rf "$W/docs"

# 4. no jq on PATH
mkdir "$T/bin"; for b in cat dirname git; do ln -s "$(command -v "$b")" "$T/bin/$b"; done
nojq() { jq -n --arg c "$2" '{tool_input:{command:$c}}' | (cd "$1" && PATH="$T/bin" "$BASH" "$HOOKS/pre-push.sh" 2>/dev/null); }
ok "no jq: push denied" 'nojq "$W" "git push origin feat/x"; [[ $? == 2 ]]'
ok "no jq: other command passes" 'nojq "$W" "ls"'
ok "no jq: push on a branch without state passes" 'nojq "$T/r" "git push origin main"'
ok "no jq: a path naming merge does not deny ls" \
  'jq -n "{tool_input:{command:\"ls\"}, cwd:\"/x/fix-merge\", transcript_path:\"/push\"}" | (cd "$W" && PATH="$T/bin" "$BASH" "$HOOKS/pre-push.sh")'

# 4b. the pre-push stub runs a copy of the gate, not the plugin path
GH="$T/r/.git/worktrees/wt/shepherd/_githooks"
F="$T/r/.git/shepherd/_fleet/worktrees/s"; git -C "$T/r" worktree add -q -b feat/z "$F" main
(cd "$F" && bash "$CLI" init >/dev/null 2>&1)
ok "hook allows rm in a fleet slice worktree under shepherd/_fleet" \
  '! jq -n --arg d "$F" "{tool_input:{command:\"rm -f notes.txt\"}, cwd:\$d}" | bash "$HOOKS/pre-push.sh" | grep -q "\"deny\""'
ok "hook denies rm -f pre-push run from inside the gate dir" \
  'jq -n --arg d "$GH" "{tool_input:{command:\"rm -f pre-push\"}, cwd:\$d}" | bash "$HOOKS/pre-push.sh" | grep -q "\"deny\""'
ok "gate copy installed, stub has no plugin path" '[[ -f "$GH/gate/hooks/git-pre-push.sh" && -f "$GH/gate/lib/state.sh" ]] && ! grep -q "$REPO" "$GH/pre-push"'

# 5. other hooks chain; a branch without state passes the git gate
: >"$T/repo-hook.log"
commit "$W" --allow-empty -m c
ok "repo pre-commit still runs in the gated worktree" 'grep -q "^pre-commit" "$T/repo-hook.log"'
git -C "$W" switch -q -c other
ok "stateless branch push passes" 'pushes "git push origin other" && grep -q "^pre-push origin" "$T/repo-hook.log"'

W2="$T/wt2"; git -C "$W" worktree add -q -b feat/y "$W2" main
(cd "$W2" && bash "$CLI" init >/dev/null 2>&1)
ok "a worktree added from a gated one gets its own gate" \
  '[[ "$(git -C "$W2" config --worktree core.hooksPath)" == "$T/r/.git/worktrees/wt2/shepherd/_githooks" ]]'

# 6. diagnose guard: git and gh writes per command, scratch repos and heredoc text pass
scr=$(cd "$T/r" && bash "$CLI" diagnose start --slug g | sed -n 's/^scratch: //p')
git init -q "$scr/repo"; commit "$scr/repo" --allow-empty -m init
git init -q "$scr/wt"; git -C "$scr/wt" config core.worktree "$T/r"
git init -q "$scr/sp ace"; commit "$scr/sp ace" --allow-empty -m init
deep='git commit -m x'; for _ in 1 2 3 4 5 6; do deep="bash -c $(printf %q "$deep")"; done
gdenied() { denied "$1" "${2:-$T/r}" diagnose-guard.sh; }
for c in $'echo ok\ngit commit -m x' 'git clean -fdx' 'git tag v1' 'gh issue comment 1 -b x' 'gh -R o/r issue close 1' \
  'gh issue edit 1 --title x' 'git worktree add ../x' 'git worktree remove ../x' 'git update-ref refs/heads/x HEAD' \
  'git push --no-verify origin main' 'git branch -D x' 'gh api -X POST repos/o/r/issues/1/comments' \
  'gh api --method=PATCH repos/o/r/issues/1' 'gh api repos/o/r/issues/1/comments -f body=x' \
  'gh api graphql -f query="mutation { x }"' $'bash <<EOF\ngit commit -m x\nEOF' $'cat <<EOF | sh\ngit commit -m x\nEOF' \
  $'cat <<EOF\n$(git commit -m x)\nEOF' $'cat <<EOF\ntext\nEOF\ngit commit -m x' $'(( a << 2 ))\ngit commit -m x' \
  "cd $scr && git branch -D main" \
  "(cd $scr/repo && git commit -m x); git commit -m y" "cd $scr/repo; cd $T/r; git commit -m x" \
  "cd $scr/repo && git -C ../../.. commit -m x" "cd $scr/repo && GIT_DIR=$T/r/.git git commit -m x" \
  "git -C $scr/repo --git-dir=$T/r/.git commit -m x" "git -C $scr/nope commit -m x" "bash -c 'cd $scr/repo'; git commit -m x" \
  "git -C $scr/repo -c core.worktree=$T/r clean -fdx" "GIT_CONFIG_COUNT=1 git -C $scr/repo clean -fdx" \
  "git -C $scr/wt clean -fdx" "git -C $scr/repo push origin main" 'gh api graphql -F query=@m.graphql' 'gh api graphql -f query="${Q}{ x }"' 'gh api graphql -f query="query Q { $(cat m) }"' 'gh api graphql -f query="query Q { `cat m` }"' \
  'gh api graphql -f query="$(cat m.graphql)"' "$deep" 'gh pr close 1' 'gh issue create -t x' 'git branch -f x' \
  'git {commit,} -m x' 'gh issue {comment,} 1 -b x' \
  'gh api graphql -f query="{ viewer }" -f query="$M"' 'gh api graphql -f query="{ viewer }" -F query="$M"' "gh api graphql -f query=\$'\\x6dutation { viewer { login } }'" \
  'gh api graphql -f query="{ viewer }" -fquery="$M"' 'gh api graphql -f query="{ viewer }" --raw-field=query="$(cat m)"' \
  'gh api graphql -f query="{ viewer }" -f "$K=$V"' 'gh api graphql -f query="{ viewer }" -f=query="$M"' \
  'gh api graphql -f query="{ viewer }" -if "$K=$V"' 'gh api graphql -f query="{ viewer }" -iFquery="$M"' \
  'gh api graphql -R $R -f query="{ viewer { login } }"' 'gh api graphql -f query="{ viewer }" -f q=x $X' \
  'sh -c "gh api graphql -f query=\"{ viewer }\"$(cat m)"' 'eval "gh api graphql -f query=\"{ viewer }\"$(cat m)"' \
  'gh api graphql -f query="{ viewer }" $(echo -F query=mutation)' 'gh api graphql -f query="{ viewer }" `echo -F query=mutation`' \
  'gh api graphql $(echo -F query=mutation) -f query="{ viewer }"' \
  "export GIT_{DIR,}=$T/r/.git; git -C $scr/repo commit -m x" "env GIT_{DIR,}=$T/r/.git git -C $scr/repo commit -m x" \
  "export GIT_\"DIR\"=$T/r/.git; git -C $scr/repo commit -m x"; do
  ok "guard denies: ${c//$'\n'/\\n}" 'gdenied "$c"'
done
for c in "git -C $scr/repo commit -m x" "cd $scr/repo && git add . && git commit -m x" \
  "cat > $scr/n.md <<'EOF'"$'\ngit commit -m x\nEOF' $'cat <<-EOF\n\tgit commit -m x\n\tEOF\necho done' \
  'git log --grep commit' 'git tag' 'git tag -l "v*"' 'git branch -a' 'gh api repos/o/r/pulls' \
  'gh api graphql -f query="{ viewer { login } }"' 'gh issue view 1' 'git tag --sort refname' 'echo "git commit -m x"' 'git status' \
  'echo $HOME; gh api graphql -f query="{ viewer { login } }"' \
  'git log --format="{a,b}"' 'find . -exec gh pr view {} \;' 'gh api graphql -fquery="{ viewer { login } }"' \
  'gh api graphql --raw-field=query="{ viewer { login } }" -F n=1' 'git log {a,b,c,d,e,f,g,h,i,j,k,l}'; do
  ok "guard allows: ${c//$'\n'/\\n}" '! gdenied "$c"'
done
ok "guard allows git run from a scratch repo cwd" '! gdenied "git commit -m x" "$scr/repo"'
ok "guard reads a quoted path with a space as one word" \
  '! gdenied "cd \"$scr/sp ace\" && git commit -m x" && gdenied "git -C \"$T/a b\" commit -m x" && gdenied "bash -c \"cd /tmp; git commit -m x\""'
for c in $'cat <<<x\ngit commit -m y' $'echo "<<x"\ngit commit -m y' $'echo hi # don\'t\ngit commit -m y'; do
  ok "guard denies after a herestring, a quoted <<, or a comment: ${c//$'\n'/\\n}" 'gdenied "$c"'
done
ok "guard denies git on the real repo from a scratch repo cwd" 'gdenied "git -C $T/r commit -m x" "$scr/repo"'
ok "guard denies an edit in the real repo from a scratch repo cwd" \
  'jq -n --arg d "$scr/repo" --arg f "$T/r/src.c" "{tool_name:\"Write\", tool_input:{file_path:\$f}, cwd:\$d}" | bash "$HOOKS/diagnose-guard.sh" | grep -q "\"deny\""'
(cd "$T/r" && bash "$CLI" diagnose end >/dev/null)
ok "SessionStart skips resume" '[[ "$(jq -r ".hooks.SessionStart[].matcher" "$REPO/hooks/hooks.json")" == "startup|clear|compact" ]]'

echo "pass=$pass fail=$fail"; git -C "$T/r" worktree remove --force "$W"; git -C "$T/r" worktree remove --force "$W2"; rm -rf "$T"
(( fail == 0 ))
