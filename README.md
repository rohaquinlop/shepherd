# shepherd

A Claude Code plugin that drives one change from an issue to a merge-ready PR, and stops only for decisions that need you.

```
/shepherd:run 123                                     # GitHub issue
/shepherd:run TS-123                                  # Jira story
/shepherd:run https://<site>.atlassian.net/browse/TS-123
/shepherd:run <pasted story or problem statement>
```

study → brief → implement → targeted checks → **fresh read-only review (max 3)** → push → CI → triage comments → merge-ready

For a proposal slice with acceptance criteria, the planner first writes one failing test per criterion, proves each with `prove-fails`, commits them, and records them with `shepherd.sh acceptance <test files>`. `clear` and the push gate then refuse a tree that changes those files, unless a decision titled `acceptance-change` approved that commit. The review bundle shows the files and their diff since that commit.

A proposal slice can name its implementer with an optional `- **Implementer:** <model>[ effort <level>]` line after `- **Files:**` (effort: `low`, `medium`, `high`, `xhigh`, or `max`; `fleet start` refuses any other). Set it only for a mechanical or contained slice. The planner still runs on your model and sets `implementer_model` (and `implementer_effort`) from it; the lead never implements such a slice in its own session. No line keeps today's behavior.

When `implementer_model` is set in `state.json`, `next` then says `handoff`: `shepherd.sh handoff --model <model> [--effort LEVEL] [--reason TEXT]` starts a new main session on that model in the worktree (`claude --bg --model`), sets `role=implementer` and `phase=handed_off`, and, in a fleet slice, moves the slice's session to it. The implementer hands back with `handoff --model opus` after 2 failed review or CI rounds, or when an acceptance test must change; after a handoff only an Opus session may record `acceptance-change`.

The design follows the PR workflow in [pydantic-ai](https://github.com/pydantic/pydantic-ai) (`.agents/skills/pushing-commits-to-the-repo`): one agent writes the code, a separate agent with no chat history reviews it against the target branch's rules, and both iterate locally before CI and humans see the change.

## Diagnose first, fix in a fresh session

When the cause of a bug or incident is not known yet, start with:

```
/shepherd:diagnose <symptom, error, log, or ticket>
```

symptom and evidence → environment check → hypotheses, each settled by the cheapest discriminating check → reproduction → `docs/diagnoses/<date>-<slug>.md`

While a diagnosis is active, a hook blocks edits to anything in the repo except the write-up and a scratch dir for probes, and blocks git commands that commit, switch, reset, or push. The write-up ends with a prompt for the next step:

```
/shepherd:run docs/diagnoses/<date>-<slug>.md
```

The fix runs in a new session, so it starts from the proven facts instead of the diagnosis session's dead ends.

## Lead a whole goal

For a goal bigger than one PR (an idea, an issue, a whole Jira story), start with:

```
/shepherd:lead <goal, issue, Jira key, or docs/proposals/<file>.md>
```

propose, in its own session (the lead keeps a bounded card: verdict, rules, decisions, slice acceptance) → `shepherd.sh fleet start` (one `/shepherd:run` session per ready slice, each in its own worktree, stacked on its dependency's branch) → background `fleet wait` (starts the slices a ready or merged slice unblocks, links a ready stacked slice's PR into a GitHub stack with `gh stack link` when that extension is installed, and wakes the lead only for a judgment or for a merge only you can make) → `fleet card` settles a slice question when no printed rule or decision forbids the slice's recommendation, or asks you → start unblocked slices → report the merge queue

The lead never implements or merges. Slice sessions run in the background with your permission mode, so they need the allowlist below, or they stall on a prompt; `shepherd.sh fleet status` shows a stalled slice, and `shepherd.sh fleet attach N` prints the command that opens it. Slices run where the lead runs, so they use the same account. From the CLI, each slice is a background session (`claude --bg`); watch them with `claude agents`. From the desktop app, `fleet start` prints every slice instead, and the lead starts each as an app session in its worktree in its first turn and records it with `fleet bind N <session-ref>` (the app starts sessions only on the user's turn); a slice that cannot run yet waits in its session on `fleet gate` until `fleet next` opens its gate on its base, and only a slice added by a re-plan needs a new session; the slices show live in the app sidebar, `fleet status` reads them from their shepherd state, and `fleet answer` prints the answer for the lead to send. The first line of `fleet status` says where to watch. The dependency and file rules are the same in both modes. The lead's Stop hook and resume note follow the session that last set its phase; after `/clear` or a restart, run `/shepherd:lead <proposal>` again to resume.

## Propose before you build

When you have an idea and do not know yet if it is possible, start with:

```
/shepherd:propose <idea, issue, Jira key, or pasted text>
```

repo rules → current state → impact map (callers, siblings, duplicates) → assumptions, each settled by the cheapest read-only check → verdict → options with a rule-compliant recommendation → slices → `docs/proposals/<date>-<slug>.md`

The same guard as a diagnosis keeps the session read-only. Each slice is one PR with its dependencies and acceptance criteria. Implement in a new session:

```
/shepherd:run docs/proposals/<date>-<slug>.md            # every slice
/shepherd:run docs/proposals/<date>-<slug>.md#slice-1    # one slice
```

## Verify skills

To give a repo a scripted way to prove behavior, not only pass tests, run:

```
/shepherd:verify app                      # drive the real app, keep the evidence
/shepherd:verify formal [<area or bug>]   # formally check one high-risk property
/shepherd:verify maintain [<skill>]       # bring a verify skill back in line with the code
```

interview the repo → write `.claude/skills/verify-<app>/` or `.claude/skills/formal-<area>/` → prove it once → hand off

Each generated skill ships a `verify.json` beside its `SKILL.md`: `kind` (`app` or `formal`), `run` (its command), `covers` (path globs it verifies), and `synced_at` (formal only: the commit it was last confirmed against). Commit the generated skill: a fleet slice or other worktree sees it only once it is on that worktree's base. Adapted from [pstack](https://github.com/cursor/plugins/tree/main/pstack) (MIT).

## What runs where

| Part | Role |
|---|---|
| `skills/run` | The playbook. Claude follows it in your main session and writes the code there. It runs the project's verify skills that cover the changed files and hands their evidence to the reviewer. |
| `skills/diagnose` | Finds and proves a root cause, writes it to `docs/diagnoses/`. Never fixes. |
| `skills/propose` | Checks whether an idea is possible, writes a verdict, options, and slices to `docs/proposals/`. Never implements. |
| `skills/lead` | Coordinates a goal: a separate session proposes slices, the lead runs them in parallel through the fleet commands, settles a question from `fleet card` or asks you, reports the merge queue. A slice that fits in the lead session can be implemented there. Never merges. |
| `lib/fleet.sh` | `shepherd.sh fleet`: starts a background session per ready slice in its own worktree (or prepares it for an app session), tracks status from `claude agents`, shepherd state, and `gh`, and wakes the lead on changes. Runs every `claude` call. No model calls. |
| `skills/verify` | Writes a project-local verify skill that drives the real app (`app`) or formally checks one property (`formal`), proves it once, and keeps it in line with the code (`maintain`). Never edits product code in your work tree. |
| `skills/followup` | Parks a verified, out-of-scope side issue as a GitHub issue or Jira draft, after your yes. Never widens the current change. |
| `hooks/diagnose-guard.sh` | While a diagnosis or a proposal is active, blocks edits outside the write-up and scratch dir, and git commands that change state. |
| `agents/reviewer` | A fresh reviewer with only `Read`, `Grep`, and `Glob`. It reads a review bundle and the target branch's rules, then returns findings or `current at <sha>`. |
| `scripts/shepherd.sh` | State, decision log, review budget, review bundle, PR threads. |
| `hooks/session-start.sh` | Loads the brief and state into a new or cleared session on that branch, and tells a lead session its fleet after a restart, `/clear`, or compaction (a resumed session keeps its transcript, so it gets no note). |
| `hooks/pre-push.sh` | Blocks what the git gate cannot see. Blocks `gh pr merge` and `gh api` merge writes. Blocks `git config` writes of `core.hooksPath` or `extensions.worktreeConfig` or removal or rename of the `core` or `extensions` section, and file commands (`rm`, `mv`, `cp`, `ln`, `chmod`, `unlink`) on shepherd state, the gate dir, or `config.worktree`, or run from inside the state or gate dir, which turn the git gate off. Fleet worktrees under `shepherd/_fleet/` are not state. Blocks a call with a `push` word and `--no-verify`, `core.hooksPath`, `--git-dir`, `--work-tree`, or a name of `GIT_CONFIG*`, `GIT_DIR`, `GIT_COMMON_DIR`, or `GIT_WORK_TREE`, which can skip the git gate. Uncleared trees, force pushes, and remote deletes are left to the git gate. Only when the git gate is not installed, or the call has a `cd`, `pushd`, or `-C`, does it block a `git push` that forces or deletes, and a push unless HEAD's tree was cleared and its acceptance files are unchanged. Splits a call at lines and at `;`, `&`, `|`, and parentheses outside quotes, and reads `$()`, backticks, and the script of `-c` or `eval` as commands of their own. Blocks `gh pr create`, `gh pr edit`, `gh pr comment`, and `shepherd reply` when the title, body, body file, heredoc body, or reply file names a local-only path: a `docs/proposals/` or `docs/diagnoses/` file not on the target branch, a git dir's `shepherd/` or `worktrees/`, `.claude/worktrees/`, or a bare state file name. Without `jq` it blocks, on a branch with state, any call that names a push or a merge. |
| `hooks/git-pre-push.sh` | The git gate. `shepherd init` sets the worktree's `core.hooksPath` (per worktree, through `extensions.worktreeConfig`) to `shepherd/_githooks/` in its git dir. `init` copies the gate there, so a plugin update or move never leaves it missing. Its `pre-push` rejects a delete of a branch with state, and a push of one unless the pushed tree is the cleared tree, its acceptance files match their acceptance commit, and the push fast-forwards, whatever command ran it. Every other hook there runs the repo's own hook of that name (`hooks/git-chain.sh`). |
| `hooks/stop.sh` | Blocks the turn from ending while the loop or the lead is in an active phase (at most 3 times in a row). |

The hooks do nothing on branches without shepherd state (except the Stop and SessionStart hooks for an active lead, read from the fleet record), and the diagnose guard does nothing without an active diagnosis or proposal.

## Why it is cheap on tokens

- No orchestrator relays work: the main session implements.
- The reviewer gets a bundle (brief, diff or plan, PR discussion), not the conversation.
- One review of the finished diff per round, plus one retry (1 once the PR exists). A plan review is optional, not a step. The first call runs on Haiku, and so does every call once the PR exists and every call in a later round. A later call in round 1 before the PR runs on Sonnet. A call runs on Opus only when the previous call returned a `DECISION:` or a scope, public API, or design finding (`review-start --escalate`), or when it is the first call of round 1 before the PR and `implementer_model` is set and is not Opus (inside the same budget); `review-start` prints the model and records it in `decisions.md`.
- A new round starts with each comment or CI fix round on the PR, or when you ask shepherd to re-run reviews (`shepherd.sh review-round --user --reason "..."`).
- Small deltas such as formatter output, test-only fixes, and clean merges skip re-review.
- CI and hosted review are waited on by background commands (`shepherd.sh wait-ci`, `wait-review`), not by polling turns. `wait-ci` prints only failing checks. When HEAD has no `.github/workflows` and no check registers within `SHEPHERD_CI_GRACE` seconds (default 120), it exits 3 at once: no CI configured.
- A lead does not study the repo. `propose-session` runs that study in its own session and returns a bounded card. Each wake reads `fleet card` (the question, the slice's recommendation, and the proposal's rules and decisions), not the study and not the slice log.
- `shepherd.sh usage [--fleet SLUG | --branch B] [--json]` measures it. It reads the Claude Code transcripts of the branch's sessions and their subagents (counted once per message id) and prints tokens and USD by role and model: planner (before the first Edit or Write in the worktree, or `phase=implement`), implementer (also every session `handoff` started), reviewer, other subagents, and the fleet lead. Prices come from a dated table in `lib/usage.sh`. It also prints review calls, escalations, rounds, findings recorded as valid or dismissed, CI rounds, and hosted rounds from `state.json` and `decisions.md`. It reads only; nothing is sent anywhere.
- A run does not follow a stage list. While the phase is study or implement, `shepherd.sh next` says `work` and the model chooses how. The command still decides the push gate, and after that it prints the push, the CI watch, the triage, and the done report. A resumed session runs `next` instead of reloading the brief and the state file.

## When it interrupts you

shepherd decides by default. A choice is settled when the repo's rules, the source, the brief and decision log, an existing pattern in the code, or something the user said or a check in the session that directly answers the choice settles it. It records the choice and what settled it in `decisions.md`, and keeps going. Its own choices and recommendations must follow the repo's rules and cover the impact check (callers, siblings, duplicates, helpers); it never picks an option only because the diff is smaller.

It stops only for:

- A design, API, or behavioral choice that nothing above settles. The plan stays out of git.
- A Jira story it cannot fetch (no Jira MCP or CLI): it asks you to paste it.
- A claim it cannot reproduce here (credentials, VPN, a cluster).
- The review budget is spent and the last review does not cover HEAD: start a new round, or accept the tree as is.
- An empty repository (no commits, no default branch): it asks once to run the bootstrap command it prints (an empty initial commit on the target branch and a push).
- The PR is merge-ready. It never merges.

## Install

```bash
claude plugin marketplace add rohaquinlop/shepherd
claude plugin install shepherd@shepherd
```

Or, inside Claude Code:

```
/plugin marketplace add rohaquinlop/shepherd
/plugin install shepherd@shepherd
```

For local development, add a clone instead: `claude plugin marketplace add ./shepherd`.

Requires `git`, `gh` (authenticated), and `jq`.

## Permissions

The loop runs without you only if routine commands do not prompt. Allow at least:

```json
{
  "permissions": {
    "allow": [
      "Bash(*/scripts/shepherd.sh *)",
      "Bash(git status:*)", "Bash(git diff:*)", "Bash(git log:*)", "Bash(git add:*)",
      "Bash(git commit:*)", "Bash(git push:*)", "Bash(git fetch:*)", "Bash(git switch:*)",
      "Bash(gh pr view:*)", "Bash(gh pr checks:*)", "Bash(gh pr create:*)", "Bash(gh issue view:*)",
      "Bash(gh run view:*)"
    ]
  }
}
```

Add your repo's check commands (`uv run pytest:*`, `make lint:*`, ...). The pre-push hook still gates every `git push`.

## Per-repo config (optional)

`.claude/shepherd.json`:

```json
{
  "target_branch": "main",
  "verify": ["uv run ruff check", "uv run ty check", "uv run pytest {tests}"],
  "max_reviews": 2,
  "hosted_reviewers": ["coderabbitai"]
}
```

A Jira-based work repo:

```json
{
  "target_branch": "develop",
  "branch_pattern": "ts-{number}-{slug}",
  "pr_title": "{KEY}: {summary}",
  "verify": ["uv run ty check", "uv run pytest {tests}", "npx jscpd --min-lines 5 {changed_files}"]
}
```

| Key | Meaning | Default |
|---|---|---|
| `target_branch` | Branch PRs target and reviews read rules from | `origin/HEAD` |
| `verify` | Targeted checks; `{tests}` and `{changed_files}` are filled per change | commands in the repo's `CLAUDE.md`/`AGENTS.md` |
| `max_reviews` | Reviews of the finished diff per round, including one retry | `2` |
| `max_reviews_after_pr` | Review budget for each round that starts once the PR exists | `1` |
| `max_plan_reviews` | Optional plan reviews, separate from `max_reviews`. Not a required step | `2` |
| `hosted_reviewers` | Bot or user logins whose PR reviews shepherd waits for | none |
| `bundle_context_lines` | Line cap for the full branch diff a follow-up bundle adds as context (omitted when the new diff covers the branch) | `400` |
| `branch_pattern` | Branch name; `{type}`, `{ref}`, `{KEY}`, `{number}`, `{slug}`. Also renames a fresh branch a harness created for a new worktree (no commits, no upstream) | `{type}/{ref}-{slug}` |
| `pr_title` | PR title; `{KEY}`, `{summary}` | the repo's convention |
| `after_done` | What happens once the PR is merge-ready. `stop`: hand it back. `wait_merge`: wait in the background until the PR is merged or closed; once merged, switch to the target branch, fast-forward it, and report the next proposal slice whose dependencies are done. shepherd still never merges; ignored in a fleet slice, where the lead continues | `stop` |

`{ref}` is the issue number or the lowercased Jira key, `{KEY}` the uppercased key, `{number}` the part after the last `-`, `{slug}` a short lowercase form of the summary.

## Jira

shepherd reads a story through a Jira or Atlassian MCP server when one is connected, else through an installed Jira CLI. Without either, it asks you to paste the story. It saves the story to `source.md` in the state dir, and the reviewer gets it in the review bundle. It never comments on or transitions Jira issues.

## State

Per branch, in `shepherd/<branch>/` under the worktree's git dir (`git rev-parse --git-dir`: `.git/` in the main worktree, `.git/worktrees/<name>/` in a linked one). It is outside the work tree, so git never sees it and Claude Code's Bash edit diff does not list it (checked in Claude Code 2.1.328). Each worktree has its own, so parallel sessions in different worktrees never share state:

- `brief.md`: the task contract
- `source.md`: the Jira story or pasted text, verbatim, or the diagnosis or proposal (`shepherd.sh source FILE#slice-N` keeps only that slice of a proposal)
- `plan.md`: the implementation plan, never committed
- `decisions.md`: append-only log of decisions, review dispatches, and exemptions
- `last-bundle.md`: the last review bundle, kept when the clean checkout is removed
- `state.json`: phase, PR, review budget, cleared tree, role and implementer model after a handoff

Per worktree, in `shepherd/_githooks/` under the same git dir: the git gate's hook stubs and a copy of the gate (`gate/`). When `extensions.worktreeConfig` is unset, `init` sets it to `true` in the shared config, so per-worktree config applies to the whole repo. Running `shepherd init` again reinstalls them, so the copy matches the plugin after an update. To remove the gate: `git config --worktree --unset core.hooksPath`. It is not installed when the shared config sets `core.worktree` or `core.bare=true`, sets `extensions.worktreeConfig=false`, or the worktree sets its own `core.hooksPath`; `init` prints a warning and only the PreToolUse hook gates pushes (see Limits).

Per worktree, for an active diagnosis or proposal (one at a time), in `shepherd/_diagnose/` under the same git dir: `active.json` (turns the guard on; `kind` says which) and `scratch/<slug>/` for probes. The write-up itself is in `docs/diagnoses/` or `docs/proposals/`. It is a local working file: `start` adds that dir to `info/exclude` in the common git dir, so every worktree ignores it and the repo's `.gitignore` stays as it is.

For a fleet, in `shepherd/_fleet/` under the common git dir (shared by all worktrees): `<slug>.json` (the dispatch mode, each slice's dependencies, files, implementer model and effort, base, branch, worktree, and session, and the lead's phase) and `worktrees/<slug>-slice-N/`.

Older versions kept this in `.claude/shepherd/` in the work tree. The first shepherd command or hook in that worktree moves it to the git dir.

## Limits

- The git gate is the guarantee for pushes: for branches with shepherd state, it rejects uncleared trees, force pushes, and remote deletes. It does not check a push to a branch without state, so `git push origin <sha>:refs/heads/other` from a shepherd worktree passes. The PreToolUse hook is a small, best-effort deny over command text for what git cannot see: `--no-verify` and config or env overrides that skip the gate, merges, and removal of the gate or state. It does not check the tree, force pushes, or deletes when the git gate is installed. Where the git gate is not installed, or the call has a `cd`, `pushd`, or `-C`, it denies the force and delete flags and refspecs of a `git push` it can parse, and checks the tree only for a call with a literal `push` word: a git alias, the `git-push` binary, or `git send-pack` passes, and any command with a `push` word (`echo push`) is checked. It reads words, not shell syntax: it drops quotes and braces (`pu''sh` and `pu{s,}h` read as `push`) and does not decode escapes inside `$'…'`, so `--no-verify` hidden that way is not denied. A `push` word anywhere in a call with a `--no-verify` word is denied, even in a commit message (`git commit -m "push --no-verify"`). It does not see writes or deletes through redirects, `tee`, `sed -i`, `dd`, `find -delete`, or a script (`perl`, `python`) to the gate dir, `config.worktree`, or the branch state. It matches paths as written, after `//`, `/./`, and `x/..` collapse: a path built from a variable (`rm -rf "$D"`), a glob (`shep*`), or `..` from a cwd it treats as safe is not resolved. It denies `pr merge` and `api … /merge` words in any command, so `echo pr merge` is denied on a shepherd branch too. For PR text it reads `--title` and `--body` values, a body file, heredoc bodies, and the `shepherd reply` file; a body built by `$(…)` (`--body "$(cat f)"`) is not read, and a proposal or diagnosis path counts as on the target branch only once the last fetch saw it there.
- The gate dir becomes the worktree's whole hooks dir, and only client-side hooks are chained. If the worktree receives pushes, its server-side hooks (`pre-receive`, `update`, `post-receive`, `post-update`, `push-to-checkout`, `proc-receive`) do not run.
- The git gate does not see `git push --no-verify`, `git send-pack` (git runs no pre-push hook for it), or pushes from a worktree or clone where `init` did not run. `git worktree add` copies `config.worktree`, so a new worktree can point at another worktree's gate dir until `init` runs in it; if that worktree is removed, git runs no hooks there, neither the gate nor the repo's own. The PreToolUse hook denies `--no-verify` in Claude Code; a `--no-verify` push from your own terminal is not checked.
- The diagnose guard sees file edits and git commands, not shell redirects or `sed -i`. The skill forbids those, but the hook cannot block them. It reads words like the push hook, so a `bash -c` script nested more than 4 deep or a large brace expansion is read as plain words, not denied for its depth.
- The reviewer subagent starts in your working tree, so Claude Code may load that tree's `CLAUDE.md`. The reviewer is told to treat candidate instruction files as review material and to read rules from the clean target-branch checkout, but the harness does not enforce this.
- Fleet slices inherit the lead's environment, so an exported `CLAUDE_CONFIG_DIR` reaches them. A shell alias or function that sets it does not: slices then use Claude Code's default config dir.
- Invoking `/shepherd:run` authorizes branching, commits, pushes, and PR replies for that change. Your global "never commit unless asked" rule does not stop it.
