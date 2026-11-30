# Diagnosis: does shepherd use Claude Code the best way (lead, fleet, hooks, reviewer)?

<!-- Written by /shepherd:diagnose. A fresh session fixes from this file with `/shepherd:run <this path>`.
     Every claim says what it covers and what it did not check. Facts only from evidence; no guessed people, teams, or owners. -->

- **Status:** root cause likely (this is a design review, not a bug: the core design holds; the gaps are complexity, not wrong behavior)
- **Started:** 2026-11-30
- **Source:** reported in chat

## Symptom

The reporter thinks shepherd's implementation may not follow Claude Code best practice. Main example: `shepherd:lead` runs slices by shelling out to `claude --bg` from scripts, not with subagents. The reporter wants a review of the whole plugin against its intent: what can be better and simpler.

Context from the reporter: the CLI uses a personal subscription; the desktop app uses a work subscription. The script-based dispatch exists partly to keep that split.

Impact: maintenance cost and possible wrong-account usage. No failing behavior reported.

## Evidence

| # | Evidence | Where it came from | What it shows |
|---|---|---|---|
| E1 | Fleet starts each slice with `claude --bg -n <name> "/shepherd:run <proposal>#slice-N"` in its own worktree, then polls `claude agents --json --all` by name for up to 30 s to learn the session id. | `lib/fleet.sh:153-171` | Dispatch is a CLI wrapper. The id lookup by name is a race workaround. |
| E2 | `fleet answer` stops a live slice, then runs `claude --bg --resume <id> "<answer>"` from its worktree. | `lib/fleet.sh:395-412` | No scriptable "send message" exists, so answering costs a stop and a resume. |
| E3 | Two dispatch modes: `bg` (CLI) and `external` (desktop app session, then `fleet bind`), plus `fleet launch` as fallback. External slices are never `stalled`; status comes only from their state file. | `lib/fleet.sh:173-232`, `:125`, `skills/lead/SKILL.md:26-27` | About a third of the fleet code and lead skill text serves the second mode. |
| E4 | `CLAUDE_CONFIG_DIR` is recorded at `fleet start` and reused for every `claude` call; empty when the lead has none (commit `f4ba7ea`). | `lib/fleet.sh:76-86`, `:338`, git log | The account a `bg` slice bills to is the lead's `CLAUDE_CONFIG_DIR`, else Claude Code's default config dir. |
| E5 | `shepherd:run` relies on "set a wait phase, start a background command, end the turn; its exit wakes you" for reviewer, CI, hosted review, merge. The Stop hook blocks early stops in active phases (max 3). | `skills/run/SKILL.md:34-49`, `hooks/stop.sh` | A slice must be a session that can idle for hours and wake on its own background commands. |
| E6 | Docs: subagents can nest (default up to 3 levels). `AskUserQuestion` is removed in subagents. `Stop` in subagent frontmatter becomes `SubagentStop`. `SendMessage` resumes a subagent with its history. Agent tool supports `isolation: "worktree"`. | claude-code-guide lookup of code.claude.com/docs/en/sub-agents.md, hooks.md | A subagent could host a slice and its reviewer, but it ends when it stops; it cannot idle on a background CI wait and wake itself. Not tested live. |
| E7 | Docs: agent teams are experimental (`CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`), interactive only, no resume for in-process teammates, no documented per-teammate worktree, teammates spawn only foreground subagents. | code.claude.com/docs/en/agent-teams.md (via lookup) | Not a fit for long, parallel, worktree-isolated slices today. |
| E8 | Docs: a running background session takes new messages only from agent view or `claude attach`; no `claude send` command is documented. | code.claude.com/docs/en/agent-view.md (via lookup) | E2's stop+resume is forced by the platform, not a shepherd choice. |
| E9 | Docs: plugin agents ignore `permissionMode`, `hooks`, `mcpServers` in frontmatter. Plugin hooks in `hooks/hooks.json` run inside subagents. | code.claude.com/docs/en/plugins/components.md (via lookup) | The reviewer agent is set up the supported way (`tools`, `model`). Push gate hooks would still apply to subagent slices. |
| E10 | `lib/command.sh` (476 lines) is a bash tokenizer so `hooks/pre-push.sh` (240) and `hooks/diagnose-guard.sh` (195) can find pushes and git writes in command text. README Limits says the git `pre-push` gate is the real guarantee and the PreToolUse hook is best-effort. | `lib/command.sh:1-23`, `README.md` Limits | ~900 lines of bash, about a fifth of the repo, maintain a best-effort layer over a gate that already exists. |
| E11 | Reviewer is a plugin subagent with `tools: Read, Grep, Glob`, `model: haiku`; `review-start` picks Haiku for call 1, Sonnet for later round-1 calls, Opus only on escalation. | `agents/reviewer.md`, `scripts/shepherd.sh:402-425`, README "cheap on tokens" | Correct native use (fresh context, bundle-only prompt). The first-pass review runs on the smallest model. |
| E12 | `fleet wait` and `wait-review`/`wait-merge` are bash `sleep` loops run as background commands. | `lib/fleet.sh:359-382`, `scripts/shepherd.sh:696-718` | Matches the documented "background command wakes you" pattern. No model turns spent on polling. |
| E13 | All 5 test files pass on this checkout. | scratch run of `tests/*.sh` | No regression to explain; review is on design only. |
| E15 | A desktop app session has `CLAUDE_CODE_ENTRYPOINT=claude-desktop`, host-provided auth (`CLAUDE_CODE_SDK_HAS_HOST_AUTH_REFRESH=1`), its own `claude` binary (`CLAUDE_CODE_EXECPATH`, 2.1.331), and no `CLAUDE_CONFIG_DIR`. The `claude` on PATH is 2.1.325. | `env` in a desktop session | A desktop lead in `bg` mode runs the PATH CLI with the default `~/.claude` login. The reporter says that login is the personal account. |
| E16 | Reporter: the profile is chosen by where work starts (CLI = personal, desktop app = work); both share `~/.claude`. Slices in `bg` mode show no progress while they run; subagents show live progress. | reported in chat | The account rule is "same as where the lead runs". Visibility is a real gap of the current `bg` path. |
| E17 | Commit `84ba279` added the recorded config dir, `logs`/`attach`, and external dispatch in one change, for this Mac's two-account setup. Commit `f4ba7ea` then fixed a break on another machine caused by `CLAUDE_CONFIG_DIR` handling. 23 lines across `lib`, `scripts`, `hooks`, `skills`, `README.md`, `tests` still name `config_dir` or `CLAUDE_CONFIG_DIR`. | `git log`, `git show --stat f4ba7ea`, `grep` | A feature built for one machine broke another. The reporter wants the plugin to work on any machine with no setup. |
| E18 | Reporter: CLI and desktop app share `~/.claude`; the account comes from which app runs the session, not from a config dir. | reported in chat | Recording `CLAUDE_CONFIG_DIR` does not pick the account on this Mac. A child `claude --bg` already inherits an exported `CLAUDE_CONFIG_DIR` with no shepherd code. |
| E14 | Installed plugin is `0.7.0` (cache path); repo is `0.8.1`. Installed CLI is `2.1.325`; README cites checks in `2.1.328`. | skill base dir, `.claude-plugin/plugin.json` log, `claude --version` | The user runs an older shepherd than this repo. |

## Environment checked

- Repo: `main`, clean, HEAD `832c938` (0.8.1).
- Claude Code CLI 2.1.325: `--bg`, `agents`, `attach`, `logs`, `stop`, `rm`, `respawn`, `-w/--worktree` exist (`claude --help`).
- Installed shepherd plugin: 0.7.0 (E14).
- Docs read through a lookup agent, not opened directly by me; parts of the pages were truncated (E6–E9).

## Hypotheses

| # | Hypothesis | Status | Settled by |
|---|---|---|---|
| H1 | Slices should be subagents (Agent tool, `isolation: "worktree"`, background) instead of `claude --bg` sessions. | refuted as a drop-in (docs, not tested live) | E5, E6: a subagent returns when it stops, so every CI/review wait would need the lead to `SendMessage` it awake; the lead becomes a relay. No `AskUserQuestion`, no user attach/steer. Bills to the lead's account (E4 context). |
| H2 | Agent teams are a better fit. | refuted for now | E7 |
| H3 | The `claude --bg` wrapper is a hack around missing platform features. | partly confirmed | E1, E2, E8: the name-poll and stop+resume are workarounds for no returned session id and no `send`. The choice of `--bg` itself is sound. |
| H4 | Two dispatch modes add much complexity for one need: account choice. | likely | E3, E4, reporter's account context. Not measured as a line count per mode. |
| H5 | The command-text parser is the biggest simplification target. | likely | E10. Not checked: whether permission `deny` rules plus the git gate cover the same cases. |
| H6 | The reviewer misuses subagents. | refuted | E9, E11 |
| H7 | Background waits are polling anti-patterns. | refuted | E12 |
| H8 | A desktop lead in `bg` mode bills slices to the CLI's personal account. | likely | E4, E15, E16. Not run end to end (no `/usage` check in a started slice). |
| H10 | Machine-specific handling (`config_dir`) is the source of the portability breaks. | likely | E17, E18. Only the one break fixed in `f4ba7ea` is in evidence. |
| H9 | Slices are hard to watch because `bg` sessions are outside the app. | confirmed (reporter) | E16. A desktop lead in `external` mode gets app sessions, which show live in the sidebar. A CLI lead's slices show in `claude agents` agent view (docs, E8). Shepherd tells the user neither. |

## Root cause

Not a defect. The likely answer to "is it done the right way":

1. **Slices as top-level sessions is correct** (H1, H2 refuted). `shepherd:run` is a long-lived loop that idles on background commands and wakes itself (E5). Subagents and teammates cannot do that today (E6, E7). It also keeps the account split the reporter wants.
2. **The complexity is in the glue, not the idea** (H3, H4, H5):
   - `lib/fleet.sh:153-171`, `:395-412`: workarounds for no session id from `--bg` and no `send` (E1, E2, E8).
   - `lib/fleet.sh:173-232` and lead skill step 2.1: a second dispatch mode (E3).
   - `lib/command.sh` + PreToolUse push parsing: a best-effort layer over the git gate (E10).

## Reproduction

None needed: no failing behavior. Tests pass (E13).

## Ruled out

- Reviewer as a plugin subagent with a bundle-only prompt: native and correct (H6).
- Background `sleep` loops for CI, review, merge, fleet: the documented pattern (H7).
- Stop hook with a block cap and SessionStart resume note: native use of hooks (`hooks/stop.sh`, `hooks/session-start.sh`).

## Assumptions to confirm

- Doc facts E6–E9 came through a lookup agent from partly truncated pages. Confirm against the live docs before a redesign.
- Plugins cannot ship permission `deny` rules for users (needed to judge H5). Not checked.
- The reporter wants slices billed to the lead's account (desktop lead → work, CLI lead → personal). Not confirmed.

## Open checks

| Check | Owner | Exact command or steps |
|---|---|---|
| Which account a desktop-started `bg` slice uses (H8) | user | In the desktop app, run `/shepherd:lead` on a 1-slice proposal without `--dispatch external`, then in a terminal: `claude agents --json` and check `/usage` in that slice with `claude attach <id>` |
| Whether the git gate alone covers the cases E10 parses | Claude | Run `tests/hooks.sh` cases against the git `pre-push` gate only, with the PreToolUse hook disabled, in a scratch repo |

## Fix direction

Ranked by value / effort. Each is its own slice; none changes the review gate or "never merge".

Design rule for every item: shepherd works on any machine with `git`, `gh`, `jq`, `bash`, and Claude Code, with no env vars and no setup. It reads only facts the harness gives (`CLAUDE_CODE_ENTRYPOINT`) and never encodes one user's machine. A one-account machine and a two-account machine take the same code path.

0. **Remove the recorded config dir (H10).** Drop `config_dir` from the fleet record, `fleet_config_dir`, and the `CLAUDE_CONFIG_DIR=` wrapper in `fleet_claude`; call `claude` plainly. An exported `CLAUDE_CONFIG_DIR` still reaches child sessions through normal env inheritance. A shell alias or function that sets it is no longer honored; say so in README Limits.
1. **Slices run where the lead runs (H4, H8, H9).** Pick the dispatch mode from `CLAUDE_CODE_ENTRYPOINT` at `fleet start`, not from a flag: `claude-desktop` → `external` (app sessions: work account, live in the sidebar); anything else → `bg` (CLI: personal account, live in `claude agents`). Record the mode once in the fleet record; `fleet next` reads it. Drop `fleet launch`: from the desktop it starts a CLI session on the personal account. When the app refuses a worktree folder, the lead asks the user instead.
2. **Point the user at the live view (H9).** After dispatch, the lead says where to watch: the app sidebar (external) or `claude agents` (bg). `fleet status` prints the same line.
3. **Shrink the PreToolUse push parser (H5).** Keep the git `pre-push` gate as the guarantee and a small hook that denies only what git cannot see (`--no-verify`, `-c core.hooksPath`, `gh pr merge`, edits to state/gate paths). Measure what the tests lose first. Largest code reduction (~up to 900 lines touched); highest regression risk; do last.
4. **Keep `claude --bg` wrappers, but isolate the workarounds (H3).** Name-poll and stop+resume stay until Claude Code returns a session id from `--bg` and offers a scriptable send. Track that as an upstream request, not shepherd code.
5. **Update the installed plugin** to the repo version (E14) before judging live behavior.

Out of scope (one line each):
- Reviewer round 1 on Haiku may miss design issues; a quality trade-off to measure, not a simplicity issue.
- `skills/run/SKILL.md` is 329 lines of instructions; whether its length hurts adherence is unmeasured.

## Acceptance criteria

| # | Criterion | Test |
|---|---|---|
| 1 | With `CLAUDE_CODE_ENTRYPOINT=claude-desktop`, `fleet start` and `fleet next` print external dispatch lines and never call `claude --bg` | `tests/fleet.sh`: fake desktop env, fake `claude` log stays empty |
| 2 | Without it, slices start with `claude --bg` as today | `tests/fleet.sh` existing cases |
| 0 | No shepherd code reads or sets `CLAUDE_CONFIG_DIR`; the full test suite passes with every `CLAUDE_*` var unset | `grep -rn CLAUDE_CONFIG_DIR lib scripts hooks` is empty; `env -u CLAUDE_CONFIG_DIR -u CLAUDE_CODE_ENTRYPOINT bash tests/fleet.sh` passes |
| 2b | `fleet status` names where to watch the slices (app sidebar or `claude agents`) | `tests/fleet.sh`: status output line |
| 3 | Removing a dispatch path keeps the other green | `tests/fleet.sh` passes with the removed mode's cases dropped |
| 4 | A smaller push hook still denies `--no-verify`, `gh pr merge`, and gate-path edits; the git gate denies uncleared pushes | `tests/hooks.sh` and `tests/review.sh` pass |

## Deadlines

- none

## Next session

Account rule is settled by the reporter: slices use the profile of the place the lead runs (E16).

`/shepherd:run docs/diagnoses/2026-11-30-architecture-vs-claude-native-practices.md` — implement Fix direction items 0–2 as one PR, under the design rule above. Run item 3 as a later, separate run.
