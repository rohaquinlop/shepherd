#!/usr/bin/env bash
# PreToolUse hook on Bash. On a branch with shepherd state, it denies what the
# git pre-push gate (hooks/git-pre-push.sh) cannot see, for each simple
# command in the call (see lib/command.sh):
#   - `gh pr merge` and `gh api` merge writes: shepherd never merges
#   - `git config` writes of core.hooksPath or extensions.worktreeConfig,
#     removal or rename of the core or extensions section, and
#     rm/mv/cp/ln/chmod/unlink of a path in a git dir's shepherd/ (branch
#     state, the gate dir; not shepherd/_fleet/) or of config.worktree, or any
#     of them run from inside such a dir (the hook's cwd, or a `cd` to it
#     earlier in the call): they turn the git gate off
#   - a call with a `push` word and a `--no-verify`, `core.hooksPath`,
#     `--git-dir`, or `--work-tree` word, or a word that names GIT_CONFIG*,
#     GIT_DIR, GIT_COMMON_DIR, or GIT_WORK_TREE: they can skip the git gate.
#     It needs no `git` word, so `$g push` and `$(command -v git) push` count
#   - `gh pr create|edit|comment` and `shepherd reply` whose title, body, body
#     file, heredoc body, or reply file names a local-only path: a
#     docs/proposals/ or docs/diagnoses/ file not on the target branch, a git
#     dir's shepherd/ or worktrees/, .claude/worktrees/, or a bare state file
#     name. A reviewer cannot open them
# The git gate rejects uncleared trees, force pushes, and deletes of branches
# with state. Only when the worktree's core.hooksPath is not the gate dir (the
# gate is not installed), or the call has a `cd`, `pushd`, or `-C` (the push
# may run where no gate is), does this hook check the push: it then denies a
# `git push` that forces or deletes, and a call with a `push` word unless the
# worktree is clean, HEAD's tree is the cleared tree, and its acceptance files
# match their acceptance commit.
# Every other command, and every branch without state, passes through. A call
# whose text names none of push, merge, config, shepherd, _githooks, reply, or
# gh and pr, run outside the shepherd dir, exits before any git command.
# Without jq it cannot read the call, so on a branch with state (read from the
# hook's own cwd) it denies any call that names a push or a merge.

source "$(dirname "${BASH_SOURCE[0]}")/../lib/state.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/command.sh"

input=$(cat)

if ! command -v jq >/dev/null; then
  text=${input//\\\"/}
  [[ "$text" == *'"command"'* ]] || exit 0
  text=${text#*\"command\"}; text=${text#*\"}; text=${text%%\"*}
  [[ "$text" == *push* || "$text" == *merge* ]] || exit 0
  shepherd_is_active || exit 0
  echo "shepherd: jq is not installed, so the push gate cannot read this command. Install jq, then retry." >&2
  exit 2
fi

cmd=$(jq -r '.tool_input.command // empty' <<<"$input")
cwd=$(jq -r '.cwd // empty' <<<"$input")
[[ -n "$cwd" ]] && cd "$cwd" 2>/dev/null

deny() {
  jq -n --arg r "shepherd: $1" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  exit 0
}

MERGE_REASON="never merge a shepherd PR. Set phase=done and hand the PR back to the user."
GATE_REASON="never change or remove the git pre-push gate or shepherd state (core.hooksPath, extensions.worktreeConfig, shepherd/ in the git dir) on a shepherd branch. Ask the user to do it."
FORCE_REASON="never force-push a shepherd branch. Push follow-up commits so earlier reviews stay valid."
DELETE_REASON="never delete a shepherd branch on the remote. It holds the PR head reviewers read."
PR_TEXT_REASON="PR text names %s, a local-only file a reviewer cannot open. Describe the change itself (its title, scope, acceptance criteria). Cite only files on the target branch, issues, and URLs."
VERIFY_REASON="never skip the git pre-push gate (--no-verify, core.hooksPath, GIT_CONFIG*, GIT_DIR, --git-dir, --work-tree). Clear the tree with the review gate, then push."

# Merge words anywhere in the command, not only after a `gh` word, so
# `$(command -v gh) pr merge` and `find -exec gh pr merge` count: no git-level
# gate stops a merge.
is_merge() {
  local a k merge_path=0 api=0
  shepherd_gh_parse "$@"
  for (( k = 0; k < ${#SHEPHERD_GH_POS[@]}; k++ )); do
    [[ "${SHEPHERD_GH_POS[k]}" == pr && "${SHEPHERD_GH_POS[k+1]:-}" == merge ]] && return 0
    [[ "${SHEPHERD_GH_POS[k]}" == api ]] && api=1
  done
  (( api )) || return 1
  for a in "$@"; do
    [[ "$a" == *mergePullRequest* ]] && return 0
    [[ "${a%%\?*}" =~ (^|/)pulls/[^/]+/merge/?$ ]] && merge_path=1
  done
  (( merge_path && SHEPHERD_GH_WRITE ))
}

# The title, body, and body-file text of a `gh pr create|edit|comment`, or the
# FILE of a `shepherd reply`. Returns 1 for any other command. It runs in a
# subshell, so case-sensitive options (-B base vs -b body) stay apart.
pr_text() {
  local k a file="" found=0
  shopt -u nocasematch
  if [[ "${1##*/}" == shepherd.sh || "${1##*/}" == shepherd ]] && [[ "${2:-}" == reply ]]; then
    file=${4:-}
  else
    shepherd_gh_parse "$@"
    for (( k = 0; k < ${#SHEPHERD_GH_POS[@]}; k++ )); do
      [[ "${SHEPHERD_GH_POS[k]}" == pr && "${SHEPHERD_GH_POS[k+1]:-}" =~ ^(create|edit|comment)$ ]] && found=1
    done
    (( found )) || return 1
    for (( k = 1; k <= $#; k++ )); do
      a=${!k}
      case "$a" in
        -t | --title | -b | --body) k=$((k + 1)); printf '%s\n' "${!k:-}" ;;
        --title=* | --body=*) printf '%s\n' "${a#*=}" ;;
        -F | --body-file) k=$((k + 1)); file=${!k:-} ;;
        --body-file=*) file=${a#*=} ;;
      esac
    done
  fi
  [[ -n "$file" && -f "$file" ]] && cat "$file"
  return 0
}

# The body lines of each heredoc in the call, so a body passed as
# `--body "$(cat <<'EOF' ...)"` or written to a body file in the same call is
# read.
heredoc_bodies() {
  local line end="" re='<<-?[[:space:]]*['\''"]?([A-Za-z_][A-Za-z0-9_]*)'
  while IFS= read -r line; do
    if [[ -n "$end" ]]; then
      [[ "${line#"${line%%[![:space:]]*}"}" == "$end" ]] && { end=""; continue; }
      printf '%s\n' "$line"
    elif [[ "$line" =~ $re ]]; then
      end=${BASH_REMATCH[1]}
    fi
  done <<<"$1"
}

# The first local-only path TEXT names, else nothing.
local_only_ref() {
  local rest=$1 m target ref
  local re='docs/(proposals|diagnoses)/[A-Za-z0-9._/-]*[A-Za-z0-9_-]|\.git/shepherd|\.git/worktrees/|\.claude/worktrees/|_fleet/worktrees/|(^|[^A-Za-z0-9_./-])(state\.json|decisions\.md|brief\.md|plan\.md|source\.md)'
  target=$(shepherd_get target_branch); ref=$target
  git rev-parse -q --verify "origin/$target" >/dev/null && ref=origin/$target
  while [[ "$rest" =~ $re ]]; do
    m=${BASH_REMATCH[0]}
    rest=${rest#*"$m"}
    [[ -n "${BASH_REMATCH[3]}" ]] && m=${BASH_REMATCH[3]}
    [[ "$m" == docs/* ]] && git cat-file -e "$ref:$m" 2>/dev/null && continue
    echo "$m"
    return
  done
}

# A force push or a remote delete in `git push` words: the reason, else nothing.
rewrite_reason() {
  local a flags
  shepherd_git_parse "$@" && [[ "$SHEPHERD_GIT_SUB" == push ]] || return 0
  for a in ${SHEPHERD_GIT_ARGS[@]+"${SHEPHERD_GIT_ARGS[@]}"}; do
    case "$a" in
      --*)
        a=${a%%=*}
        if (( ${#a} >= 5 )) && [[ "--force-with-lease" == "$a"* || "--force" == "$a"* ]]; then echo "$FORCE_REASON"; return; fi
        if (( ${#a} >= 4 )) && [[ "--delete" == "$a"* || "--mirror" == "$a"* ]]; then echo "$DELETE_REASON"; return; fi
        if (( ${#a} >= 5 )) && [[ "--prune" == "$a"* ]]; then echo "$DELETE_REASON"; return; fi ;;
      -?*)
        flags=${a#-}
        flags=${flags%%o*}
        [[ "$flags" == *f* ]] && { echo "$FORCE_REASON"; return; }
        [[ "$flags" == *d* ]] && { echo "$DELETE_REASON"; return; } ;;
      +*) echo "$FORCE_REASON"; return ;;
      :*) echo "$DELETE_REASON"; return ;;
    esac
  done
}

# A write to core.hooksPath or extensions.worktreeConfig, or a removal or
# rename of the core or extensions section, after a `config` word, whatever
# runs it (`$g config`, `$(command -v git) config`). Reads pass. The splitter
# drops quotes, so a redirect word (`2>&1`) is read as a value, not skipped.
is_gate_config_write() {
  local seen=0 pos=0 arg=0 key=0 write=0 read=0 section=0 w
  for w in "$@"; do
    if (( ! seen )); then
      [[ "$w" == config ]] && seen=1
      continue
    fi
    if (( arg )); then
      arg=0
      continue
    fi
    case "$w" in
      -f | --file | --blob | --type | --default | --comment | --value | --url) arg=1 ;;
      --get* | --list | -l) read=1 ;;
      --remove-section | --rename-section) write=1 section=1 ;;
      --unset* | --add | --replace-all) write=1 ;;
      -*) ;;
      *)
        pos=$((pos + 1))
        if (( pos == 1 )); then
          case "$w" in
            get | list) read=1; continue ;;
            unset) write=1; continue ;;
            remove-section | rename-section) write=1 section=1; continue ;;
          esac
        fi
        if (( section )); then
          [[ "$w" == core || "$w" == extensions ]] && key=1
        elif [[ "$w" == *hookspath* || "$w" == *worktreeconfig* ]]; then
          key=1
        elif (( key )); then
          write=1
        fi ;;
    esac
  done
  (( key && write && ! read ))
}

# A path in a git dir's shepherd/ (branch state, the gate dir) or a
# config.worktree. Fleet slice worktrees live under shepherd/_fleet/, so that
# subtree is not state. A leading /shepherd is the tail of a substituted path
# (`$(git rev-parse --git-dir)/shepherd`), since the splitter leaves only a `$`
# for the `$(...)`. The path is matched after `//`, `/./`, and `x/..`
# collapse; a leading `..` stays, so `/../shepherd` (beside the git dir) is
# not state.
is_state_path() {
  local IFS=/ part p
  local -a parts kept=()
  read -ra parts <<<"$1"
  for part in ${parts[@]+"${parts[@]}"}; do
    case "$part" in
      '' | .) ;;
      ..)
        if (( ${#kept[@]} )) && [[ "${kept[${#kept[@]}-1]}" != .. ]]; then
          unset "kept[${#kept[@]}-1]"
        else
          kept+=(..)
        fi ;;
      *) kept+=("$part") ;;
    esac
  done
  p="${kept[*]}"
  [[ "$1" == /* ]] && p=/$p
  [[ ( "$p" == */_fleet/* || "$p" == */_fleet ) && "$p" != *..* ]] && return 1
  [[ "$p" == *_githooks* || "$p" == config.worktree || "$p" == */config.worktree \
    || "$p" == /shepherd || "$p" == /shepherd/* \
    || "$p" == .git/shepherd || "$p" == .git/shepherd/* || "$p" == */.git/shepherd || "$p" == */.git/shepherd/* \
    || "$p" == */worktrees/*/shepherd || "$p" == */worktrees/*/shepherd/* ]]
}

shopt -s nocasematch
is_state_path "$PWD" && in_state=1 || in_state=0
text=${cmd//[\'\"\\\{\},]/}
(( in_state )) || [[ "$text" == *push* || "$text" == *merge* || "$text" == *config* || "$text" == *shepherd* || "$text" == *_githooks* \
  || "$text" == *reply* || ( "$text" == *gh* && "$text" == *pr* ) ]] || exit 0
shopt -u nocasematch
shepherd_is_active || exit 0
shepherd_split_command "$cmd"
push=0 merge=0 bypass=0 moved=0 reason="" pr_cmd=0 pr_body=""
shopt -s nocasematch
for w in ${SHEPHERD_WORDS[@]+"${SHEPHERD_WORDS[@]}"}; do
  [[ "$w" == push ]] && push=1
  [ "$w" = -C ] && moved=1
  [[ "$w" == --no-v* || "$w" == *hookspath* || "$w" == --git-dir* || "$w" == --work-tree* ]] && bypass=1
done
shepherd_names_git_env && bypass=1
for seg in ${SHEPHERD_SEGMENTS[@]+"${SHEPHERD_SEGMENTS[@]}"}; do
  IFS=$SHEPHERD_SEP read -ra argv <<<"$seg"
  case "${argv[0]##*/}" in
    cd | pushd)
      moved=1
      is_state_path "${argv[1]:-}" && in_state=1 ;;
    rm | mv | ln | chmod | unlink | cp)
      (( in_state )) && reason=${reason:-$GATE_REASON}
      for w in "${argv[@]:1}"; do
        is_state_path "${w#\$}" && reason=${reason:-$GATE_REASON}
      done ;;
  esac
  is_merge "${argv[@]}" && merge=1
  if body=$(pr_text "${argv[@]}"); then pr_cmd=1 pr_body+=$body$'\n'; fi
  is_gate_config_write "${argv[@]}" && reason=${reason:-$GATE_REASON}
done
shopt -u nocasematch

(( merge )) && deny "$MERGE_REASON"
[[ -n "$reason" ]] && deny "$reason"
if (( pr_cmd )); then
  ref=$(local_only_ref "$pr_body$(heredoc_bodies "$cmd")")
  [[ -n "$ref" ]] && deny "$(printf "$PR_TEXT_REASON" "$ref")"
fi
(( push )) || exit 0
(( bypass )) && deny "$VERIFY_REASON"

(( moved )) || [[ "$(git config core.hooksPath 2>/dev/null)" != "$(shepherd_githooks_dir)" ]] || exit 0
for seg in ${SHEPHERD_SEGMENTS[@]+"${SHEPHERD_SEGMENTS[@]}"}; do
  IFS=$SHEPHERD_SEP read -ra argv <<<"$seg"
  reason=$(rewrite_reason "${argv[@]}")
  [[ -n "$reason" ]] && deny "$reason"
done
if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
  deny "the worktree has uncommitted changes. Commit the exact state you reviewed, then push."
fi
head_tree=$(git rev-parse 'HEAD^{tree}')
cleared_tree=$(shepherd_get cleared_tree)
[[ "$head_tree" == "$cleared_tree" ]] || deny "HEAD tree $head_tree is not cleared (cleared: ${cleared_tree:-none}). Run the review gate, or record an exempt delta with \`shepherd clear --exempt <class> --reason <why>\`, then push."
refusal=$(shepherd_acceptance_refusal "$(shepherd_state_file)" HEAD)
[[ -z "$refusal" ]] || deny "$refusal"

exit 0
