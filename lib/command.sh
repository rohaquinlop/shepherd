#!/usr/bin/env bash
# Split a Bash tool command into simple commands for the PreToolUse hooks.
# Sourced, never executed. Works on bash 3.2. Best-effort: the git pre-push
# gate is the guarantee (README Limits).
#
# shepherd_split_command CMD [--heredoc-data] fills SHEPHERD_SEGMENTS with one
# entry per simple command, words joined by spaces, and SHEPHERD_WORDS with
# every word. Quotes, backslashes, braces, and commas are dropped, so `pu''sh`
# and `pu{s,}h` read as `push`. The body of each `$(...)` or backticks is a
# segment of its own, and a `$` stays in its place. A segment ends at a
# newline, `;`, `&`, `|`, `(`, or `)`. Leading `command`, `env`, `sudo`,
# `time`, `nohup`, `exec`, `eval`, `xargs`, shells, options, and `VAR=val` are
# dropped, so the script of `bash -c` reads as its own command.
# With --heredoc-data, a heredoc body is skipped unless its line runs a shell.

shepherd_split_command() {
  local t=${1//\\$'\n'/ } extra="" body="" skip="" line seg w d='$' data=0
  local sub='\$\(([^()]*)\)' tick='`([^`]*)`'
  local heredoc='<<-?[[:space:]]*['\''"]?([A-Za-z_][A-Za-z0-9_]*)'
  local shell='(^|[[:space:];&|(])(bash|sh|zsh|dash|ksh|eval|source|\.)([[:space:]]|$)'
  local -a words
  [[ "${2:-}" == --heredoc-data ]] && data=1
  SHEPHERD_SEGMENTS=() SHEPHERD_WORDS=()
  while [[ "$t" =~ $sub || "$t" =~ $tick ]]; do
    t=${t/"${BASH_REMATCH[0]}"/$d}
    extra+=$'\n'${BASH_REMATCH[1]}
  done
  while IFS= read -r line; do
    if [[ -n "$skip" ]]; then
      [[ "${line#"${line%%[![:space:]]*}"}" == "$skip" ]] && skip=""
      continue
    fi
    (( data )) && [[ ! "$line" =~ $shell && "$line" =~ $heredoc ]] && skip=${BASH_REMATCH[1]}
    body+=$line$'\n'
  done <<<"$t"
  body+=$extra
  body=${body//[\'\"\\\{\},]/}
  body=${body//[;&|()]/$'\n'}
  while IFS= read -r seg; do
    read -ra words <<<"$seg"
    SHEPHERD_WORDS+=(${words[@]+"${words[@]}"})
    while (( ${#words[@]} )); do
      case "${words[0]}" in
        -* | [A-Za-z_]*=*) words=("${words[@]:1}"); continue ;;
      esac
      case "${words[0]##*/}" in
        command | env | sudo | time | nohup | exec | eval | xargs | bash | sh | zsh | dash | ksh) words=("${words[@]:1}") ;;
        *) break ;;
      esac
    done
    (( ${#words[@]} )) && SHEPHERD_SEGMENTS+=("${words[*]}")
  done <<<"$body"
  return 0
}

# shepherd_names_git_env: a word the last shepherd_split_command read names
# GIT_CONFIG*, GIT_DIR, GIT_COMMON_DIR, or GIT_WORK_TREE, which can point git
# at other config or another repo. Case-insensitive.
shepherd_names_git_env() {
  local w
  w=$(tr '[:lower:]' '[:upper:]' <<<"${SHEPHERD_WORDS[*]:-}")
  [[ "$w" == *GIT_CONFIG* || "$w" == *GIT_DIR* || "$w" == *GIT_COMMON_DIR* || "$w" == *GIT_WORK_TREE* ]]
}

# shepherd_git_parse WORD...: when the words run git, sets SHEPHERD_GIT_SUB to
# the subcommand, SHEPHERD_GIT_ARGS to its arguments, SHEPHERD_GIT_CONFIG to
# the `-c` / `--config-env` settings before it, SHEPHERD_GIT_DIRS to its `-C`
# dirs, and SHEPHERD_GIT_REDIRECT to 1 when it sets --git-dir or --work-tree.
# Returns 1 for anything else.
shepherd_git_parse() {
  [[ "${1##*/}" == git ]] || return 1
  shift
  SHEPHERD_GIT_CONFIG=() SHEPHERD_GIT_DIRS=() SHEPHERD_GIT_REDIRECT=0
  while (( $# )); do
    case "$1" in
      -c | --config-env) SHEPHERD_GIT_CONFIG+=("${2:-}"); shift; (( $# )) && shift ;;
      --config-env=*) SHEPHERD_GIT_CONFIG+=("${1#*=}"); shift ;;
      -C) SHEPHERD_GIT_DIRS+=("${2:-}"); shift; (( $# )) && shift ;;
      --git-dir | --work-tree) SHEPHERD_GIT_REDIRECT=1; shift; (( $# )) && shift ;;
      --git-dir=* | --work-tree=*) SHEPHERD_GIT_REDIRECT=1; shift ;;
      --namespace) shift; (( $# )) && shift ;;
      -*) shift ;;
      *) break ;;
    esac
  done
  SHEPHERD_GIT_SUB="${1:-}"
  (( $# )) && shift
  SHEPHERD_GIT_ARGS=("$@")
}

# shepherd_gh_parse WORD...: sets SHEPHERD_GH_POS to the words that are not
# options (the value of -R / --repo dropped), and SHEPHERD_GH_WRITE to 1 when
# they set a method other than GET (-X, --method), or set none and send a
# field or --input, which makes `gh api` send a POST.
shepherd_gh_parse() {
  local a prev="" method="" fields=0
  SHEPHERD_GH_POS=()
  for a in "$@"; do
    case "$prev" in
      -R | --repo) prev=""; continue ;;
      -X | --method) method=$a ;;
    esac
    case "$a" in
      -X?*) method=${a#-X} ;;
      --method=*) method=${a#--method=} ;;
      -f | -F | --field | --raw-field | --input | -f?* | -F?* | --field=* | --raw-field=* | --input=*) fields=1 ;;
      -*) ;;
      *) SHEPHERD_GH_POS+=("$a") ;;
    esac
    prev=$a
  done
  case "$method" in
    [Gg][Ee][Tt]) SHEPHERD_GH_WRITE=0 ;;
    "") SHEPHERD_GH_WRITE=$fields ;;
    *) SHEPHERD_GH_WRITE=1 ;;
  esac
}
