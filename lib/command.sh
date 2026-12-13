#!/usr/bin/env bash
# Split a Bash tool command into simple commands for the PreToolUse hooks.
# Sourced, never executed. Works on bash 3.2. Best-effort: the git pre-push
# gate is the guarantee (README Limits).
#
# shepherd_split_command CMD [--heredoc-data] fills SHEPHERD_SEGMENTS with one
# entry per simple command, its words joined by $SHEPHERD_SEP, and
# SHEPHERD_WORDS with every word, a quoted word split at its spaces. Quotes,
# backslashes, braces, and commas are dropped, so `pu''sh` and `pu{s,}h` read
# as `push`; a quoted or backslash-escaped space stays inside its word, and a
# quoted string may span lines (not in a heredoc body). A `#` comment is cut. The
# body of each `$(...)` or backticks is a segment of its own, and a `$` stays
# in its place. A segment ends at a newline, or at `;`, `&`, `|`, `(`, or `)`
# outside quotes. Leading `command`, `env`, `sudo`, `time`, `nohup`, `exec`,
# `eval`, `xargs`, shells, options, and `VAR=val` are dropped. The script
# after `-c`, or after `eval`, is split in turn, up to 4 levels deep.
# With --heredoc-data, a heredoc body is skipped unless its line runs a shell.

SHEPHERD_SEP=$'\x1f'
SHEPHERD_HEREDOC='(^|[^<])<<-?[[:space:]]*['\''"]?([A-Za-z_][A-Za-z0-9_]*)'
_SHEPHERD_HIDDEN=$'\x1e\x1d\x1c\x1b\x1a\x19\x18'

shepherd_split_command() {
  local t=${1//\\$'\n'/ } extra="" d='$'
  local sub='\$\(([^()]*)\)' tick='`([^`]*)`'
  _SHEPHERD_DATA=0
  [[ "${2:-}" == --heredoc-data ]] && _SHEPHERD_DATA=1
  SHEPHERD_SEGMENTS=() SHEPHERD_WORDS=()
  while [[ "$t" =~ $sub || "$t" =~ $tick ]]; do
    t=${t/"${BASH_REMATCH[0]}"/$d}
    extra+=$'\n'${BASH_REMATCH[1]}
  done
  _shepherd_split_body "$t$extra" 0
  return 0
}

# Hide the separators in a quoted run of text: space and tab, ; & | ( ) <.
_shepherd_hide() {
  local s=$1 h=$_SHEPHERD_HIDDEN
  s=${s//[[:space:]]/${h:0:1}}; s=${s//;/${h:1:1}}; s=${s//&/${h:2:1}}
  s=${s//|/${h:3:1}}; s=${s//\(/${h:4:1}}; s=${s//\)/${h:5:1}}; s=${s//</${h:6:1}}
  _SHEPHERD_OUT=$s
}

# One line with its quoted and backslash-escaped separators hidden, cut at an
# unquoted `#` that starts a word. The quote still open at its end stays in
# _SHEPHERD_Q for the next line.
_shepherd_protect() {
  local s=$1 out="" q=$_SHEPHERD_Q chunk c head rest
  while [[ -n "$s" ]]; do
    case "$q" in
      "") chunk=${s%%[\'\"\\]*} ;;
      "'") chunk=${s%%\'*} ;;
      *) chunk=${s%%[\"\\]*} ;;
    esac
    s=${s:${#chunk}}
    if [[ -z "$q" && "$chunk" == *#* ]]; then
      head="" rest=$chunk
      while [[ "$rest" == *#* ]]; do
        head+=${rest%%#*} rest=${rest#*#}
        c=" $out$head"
        [[ "${c: -1}" == [[:space:]\;\&\|\(] ]] && { chunk=$head s=""; break; }
        head+="#"
      done
    fi
    [[ -n "$q" ]] && { _shepherd_hide "$chunk"; chunk=$_SHEPHERD_OUT; }
    out+=$chunk
    [[ -n "$s" ]] || break
    c=${s:0:1}
    if [[ "$c" == '\' ]]; then
      _shepherd_hide "${s:1:1}"
      out+=\\$_SHEPHERD_OUT
      s=${s:2}
    else
      if [[ -z "$q" ]]; then q=$c; elif [[ "$c" == "$q" ]]; then q=""; fi
      out+=$c
      s=${s:1}
    fi
  done
  _SHEPHERD_OUT=$out _SHEPHERD_Q=$q
}

# Split protected lines into segments. A heredoc is found on the protected
# line, so a `<<` in quotes or a `<<<` is not one; its body lines reset the
# quote state, and with --heredoc-data they are dropped unless the line runs
# a shell.
_shepherd_split_body() {
  local body="" line seg w k script=0 scripts="" skip="" drop=0 h=$_SHEPHERD_HIDDEN
  local heredoc=$SHEPHERD_HEREDOC
  local shell='(^|[[:space:];&|(])(bash|sh|zsh|dash|ksh|eval|source|\.)([[:space:]]|$)'
  local -a words flat
  _SHEPHERD_Q=""
  while IFS= read -r line; do
    if [[ -n "$skip" ]]; then
      [[ "${line#"${line%%[![:space:]]*}"}" == "$skip" ]] && skip=""
      (( drop )) && continue
      _SHEPHERD_Q=""
      _shepherd_protect "$line"
      _SHEPHERD_Q=""
      body+=$_SHEPHERD_OUT$'\n'
      continue
    fi
    _shepherd_protect "$line"
    if [[ -z "$_SHEPHERD_Q" && "$_SHEPHERD_OUT" =~ $heredoc ]]; then
      skip=${BASH_REMATCH[2]} drop=0
      (( _SHEPHERD_DATA )) && [[ ! "$_SHEPHERD_OUT" =~ $shell ]] && drop=1
    fi
    body+=$_SHEPHERD_OUT
    if [[ -n "$_SHEPHERD_Q" ]]; then body+=${h:0:1}; else body+=$'\n'; fi
  done <<<"$1"
  body=${body//[\'\"\\\{\},]/}
  body=${body//[;&|()]/$'\n'}
  while IFS= read -r seg; do
    read -ra words <<<"$seg"
    for (( k = 0; k < ${#words[@]}; k++ )); do
      w=${words[k]}
      [[ "$w" == eval ]] && script=1
      [[ "$w" == *["$h"]* ]] || continue
      w=$(tr "$h" ' ;&|()<' <<<"$w")
      words[k]=$w
      { (( k )) && [[ "${words[k-1]}" == -c ]] || (( script )); } && scripts+=$w$'\n'
    done
    script=0
    seg="${words[*]:-}"
    read -ra flat <<<"${seg//[;&|()]/ }"
    SHEPHERD_WORDS+=(${flat[@]+"${flat[@]}"})
    while (( ${#words[@]} )); do
      case "${words[0]}" in
        -* | [A-Za-z_]*=*) words=("${words[@]:1}"); continue ;;
      esac
      case "${words[0]##*/}" in
        command | env | sudo | time | nohup | exec | eval | xargs | bash | sh | zsh | dash | ksh) words=("${words[@]:1}") ;;
        *) break ;;
      esac
    done
    (( ${#words[@]} )) || continue
    seg=$(IFS=$SHEPHERD_SEP; printf '%s' "${words[*]}")
    SHEPHERD_SEGMENTS+=("$seg")
  done <<<"$body"
  [[ -n "$scripts" ]] && (( $2 < 4 )) && _shepherd_split_body "$scripts" $(($2 + 1))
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
