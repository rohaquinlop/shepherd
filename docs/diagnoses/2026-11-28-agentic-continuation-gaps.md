# Diagnosis: agentic flow stops for mechanical steps (post-merge, proposal commit, chained push, empty repo)

<!-- Written by /shepherd:diagnose. A fresh session fixes from this file with `/shepherd:run <this path>`.
     Every claim says what it covers and what it did not check. Facts only from evidence; no guessed people, teams, or owners. -->

- **Status:** root cause confirmed (all four gaps; each is missing behavior, not a regression)
- **Started:** 2026-11-28
- **Source:** reported in chat, from a real session on shepherd 0.7.1

## Symptom

An agentic shepherd flow needs the user for mechanical steps, not only for decisions. Four places:

1. After `/shepherd:run` reaches `phase=done`, the user must merge, then `git switch <target> && git pull --ff-only`, then open a new session for the next proposal slice.
2. A proposal that `shepherd:propose` wrote on the default branch stays uncommitted. The next `/shepherd:run` commits it by hand.
3. `shepherd clear --reviewed && git push ...` in one Bash call is denied ("HEAD tree ... is not cleared").
4. In an empty GitHub repository (`isEmpty: true`, no default branch) the flow cannot start: PRs have no base.

Impact: every slice of a proposal costs the user at least one manual round trip; an empty repo blocks the flow entirely.

Constraints from the reporter: shepherd never merges (unchanged); review gate unchanged; CLI stays portable; tests for each change in `tests/`; new `.claude/shepherd.json` keys documented in `README.md`.

## Evidence

| # | Evidence | Where it came from | What it shows |
|---|---|---|---|
| E1 | Stage 8 "Done" ends at set `phase=done`, report, notify. Nothing after. | `skills/run/SKILL.md:262-270` | No post-merge step exists in single-session runs. |
| E2 | `done` is a wait phase; no `waiting_merge` phase exists. | `lib/state.sh:23-24` | The Stop hook lets the turn end at `done`; a new wait phase must be added to `SHEPHERD_WAIT_PHASES`. |
| E3 | `cmd_wait_review` loops `sleep 60` + `gh pr view` inside the CLI, run as a background command. | `scripts/shepherd.sh:669-684` | Precedent for a background wait in the CLI, not in the model. A merge wait can reuse the shape. |
| E4 | Fleet already derives `merged` from `gh pr view --json state` and `fleet next` starts unblocked slices; the lead handles retargeting. | `lib/fleet.sh:103-133`, `skills/lead/SKILL.md:42-61` | Continuation under `shepherd:lead` already exists. The gap is only the single-session (no fleet) path. |
| E5 | `git switch main` in a linked worktree fails: `fatal: 'main' is already used by worktree at ...`, exit 128. | scratch `wt-switch.sh` / `wt-switch.out` | The post-merge switch cannot run in a fleet slice worktree (or any linked worktree whose target is checked out elsewhere). |
| E6 | Intake for a proposal source reads it, writes `source.md`; no step commits the proposal file. `branch-name --apply` uses `git switch -c`, which carries untracked and modified files to the new branch. | `skills/run/SKILL.md:87-100`, `scripts/shepherd.sh:150-166` | The proposal file rides along uncommitted. |
| E7 | Push gate checks `git status --porcelain --untracked-files=no`. | `hooks/pre-push.sh:224`, `scripts/shepherd.sh:521` | An untracked new proposal never blocks a push, so it can stay uncommitted forever. A modified tracked proposal blocks both `clear` and push. |
| E8 | Fleet stores the proposal as an absolute path in the main checkout; slices read it there. | `lib/fleet.sh:326`, `:194`, `:197` | Under a fleet, slices work with an uncommitted proposal, but no slice branch carries it. Lead "never commits" (`skills/lead/SKILL.md:65`). |
| E9 | Hook output for `shepherd clear --reviewed && git push origin feat/x`: `HEAD tree 4b825dc... is not cleared (cleared: none). Run the review gate, or record an exempt delta ..., then push.` Same push alone after `clear` in a separate call: allowed. | scratch `repro.sh` / `repro.out` | Reproduces gap 3. The message gives no hint that the chain is the cause. |
| E10 | The hook reads `cleared_tree` from state when the hook runs, before any segment of the call runs. The splitter drops separators (`;`, `&&`, `\|\|` all end a segment the same way). | `hooks/pre-push.sh:228-232`, `lib/command.sh:6-8` | The hook cannot tell `clear && push` from `clear; push` today. |
| E11 | The git pre-push gate re-checks `cleared_tree` at push time, but it is not installed in some configs (`core.worktree`, `core.bare=true`, `extensions.worktreeConfig=false`, a worktree-level `core.hooksPath`). | `hooks/git-pre-push.sh:1-12`, `README.md` State section | Letting the PreToolUse hook trust a chained `clear` would leave no gate in those configs. |
| E12 | Empty bare remote, fresh clone: `origin/HEAD` none, no HEAD commit. `branch-name --apply` prints `HEAD`, exit 128. `init` fails with `shepherd: not inside a git repository`. | scratch `repro.sh` / `repro.out` | Reproduces gap 4. The error is misleading: it is a git repo with an unborn HEAD. |
| E13 | `shepherd_branch` is `git rev-parse --abbrev-ref HEAD`, which prints `HEAD` and fails on an unborn branch. `shepherd_target_branch` silently falls back to `main` when `origin/HEAD` is missing. | `lib/state.sh:31`, `lib/state.sh:202-210`, `scripts/shepherd.sh:61` | Root of the misleading error and the silent default. |

## Environment checked

- Repo: this checkout, branch `main`, clean, HEAD `194de77` (version bump to 0.7.1).
- Repros ran against this checkout's `scripts/shepherd.sh` and `hooks/pre-push.sh` (same code as the installed 0.7.1 plugin cache was not diffed; see Assumptions).
- Tools: bash, git, jq present. `gh` not exercised (empty-repo check of `gh repo view --json isEmpty` not run against GitHub).

## Hypotheses

| # | Hypothesis | Status | Settled by |
|---|---|---|---|
| H1 | Single-session run has no post-done step; fleet already continues after merge. | confirmed | E1, E4 |
| H2 | A post-merge `git switch <target>` can run in any checkout. | refuted | E5: fails in a linked worktree whose target is checked out elsewhere |
| H3 | `/shepherd:run` never commits a proposal source file. | confirmed | E6, E7 |
| H4 | The push hook denies `clear && push` because it reads state before the call runs. | confirmed | E9, E10 |
| H5 | The hook could safely trust a preceding `shepherd clear` in the same call. | refuted as a safe default | E10 (no separator info, so `clear; push` looks the same), E11 (git gate may be absent) |
| H6 | In an empty repo, `branch-name`/`init` fail with a misleading error and the target silently defaults to `main`. | confirmed | E12, E13 |

## Root cause

1. **No continuation after merge** (single session only). `skills/run/SKILL.md:262-270` ends at `done`. No CLI command waits for a merge, and no phase represents it (`lib/state.sh:24`). Fleet mode already covers it (`lib/fleet.sh:121`, `skills/lead/SKILL.md:46`).
2. **Proposal left uncommitted.** Intake for a proposal (`skills/run/SKILL.md:87-100`) has no commit step. The push gate ignores untracked files (`hooks/pre-push.sh:224`), so nothing forces it.
3. **Chained clear and push.** `hooks/pre-push.sh:228-232` compares HEAD's tree to `cleared_tree` before the call runs; the message (`:231`) does not mention the chain.
4. **Empty repository.** `lib/state.sh:31` fails on an unborn HEAD, so `scripts/shepherd.sh:61` reports "not inside a git repository". `lib/state.sh:202-210` hides the missing default branch by falling back to `main`.

## Reproduction

`.git/shepherd/_diagnose/scratch/agentic-continuation-gaps/repro.sh` (output in `repro.out`):

```
== H3: chained clear && push
shepherd: HEAD tree 4b825dc642cb6eb9a060e54bf8d69288fbee4904 is not cleared (cleared: none). Run the review gate, or record an exempt delta with `shepherd clear --exempt <class> --reason <why>`, then push.
after clear in a separate call:
(empty = allowed)
== H4: empty remote
warning: You appear to have cloned an empty repository.
origin/HEAD: none
HEAD commit: none
branch-name:
HEAD
exit=128
init:
shepherd: not inside a git repository
exit=1
```

`wt-switch.sh` (output in `wt-switch.out`): `fatal: 'main' is already used by worktree at ...`, exit 128.

Gaps 1 and 2 are missing steps in skill text; they have no runtime repro beyond E1 and E6.

## Ruled out

- Fleet/lead lacks post-merge continuation: ruled out (E4). Only single-session runs lack it.
- Making the hook trust a chained `clear` as the default fix: ruled out as unsafe without separator tracking and with the git gate possibly absent (E10, E11).
- Switching to the target branch after merge in every checkout: ruled out for linked worktrees (E5).

## Assumptions to confirm

- The installed plugin cache (0.7.1) matches this checkout's code. Not diffed.
- `gh repo view --json isEmpty,defaultBranchRef` returns `isEmpty: true` and a null `defaultBranchRef` for an empty repo (reporter's evidence; not run here).
- `gh pr view <n> --json state` returns `MERGED` / `CLOSED` / `OPEN` (fleet relies on `MERGED`, `lib/fleet.sh:121`; `CLOSED` not checked).
- Whether a `docs(proposals)` commit counts as an exempt delta for the review gate or is reviewed with the rest. `skills/run/exempt.md` not read.

## Open checks

| Check | Owner | Exact command or steps |
|---|---|---|
| Empty-repo shape from GitHub | Claude (fix session) | `gh repo view <owner/repo> --json isEmpty,defaultBranchRef` on any empty test repo the user names |
| Is the proposal commit exempt or reviewed? | Claude (fix session) | read `skills/run/exempt.md` |

## Fix direction

1. **Post-done merge wait (opt-in).** New `.claude/shepherd.json` key `after_done`: `"stop"` (default, current behavior) or `"wait_merge"`. Add a CLI command (shape of `wait-review`: shell loop, run as a background command, model ends the turn) that waits until the PR is `MERGED` or `CLOSED`, with a timeout. Add a wait phase (for example `waiting_merge`) to `SHEPHERD_WAIT_PHASES`. On `MERGED`: fetch, switch to the target, `--ff-only`, record a decision, and for a proposal source report the next slice whose dependencies are met as `/shepherd:run <proposal>#slice-N`. On `CLOSED`: stop and report. Skip the switch in a linked worktree whose target is checked out elsewhere, and in a fleet slice (`fleet self` succeeds): the lead already continues there (E4, E5). No merge call anywhere; the merge ban in `hooks/pre-push.sh` is unchanged.
2. **Commit the proposal source.** In run intake, after `branch-name --apply`: if the proposal path is untracked or modified, commit only that file as the first commit (`docs(proposals): <title>`) and record it with `shepherd decision`. Under a fleet the lead does not commit (E8); decide in the fix session whether slice-1 or no slice commits it.
3. **Chained clear and push.** Keep the gate as is. When the denied call also contains a `shepherd clear` segment, say so: "run `shepherd clear` in a separate Bash call first, then push". Detection uses the existing splitter segments.
4. **Empty repository.** Detect an unborn HEAD and a missing `origin/HEAD` before branching. Fail with one exact bootstrap command (an empty initial commit on the target branch plus `git push -u origin <target>`), or run it after one explicit user yes. Replace the misleading "not inside a git repository" for this case. Apply in `shepherd:run` intake and `shepherd:propose`.

Out of scope:
- `shepherd_target_branch` silently defaults to `main` when `origin/HEAD` is unset in any repo, not only empty ones (`lib/state.sh:209`).

## Acceptance criteria

| # | Criterion | Test |
|---|---|---|
| 1 | With `after_done: "wait_merge"`, the merge-wait command exits 0 and prints the merged state when the PR is merged, a distinct code when closed unmerged, and the timeout code otherwise. With no key, `done` behaves as today. | new test with a stubbed `gh` on `PATH` |
| 2 | The new wait phase lets the turn end (Stop hook does not block it). | `tests/state_dir.sh` or a new stop-hook case |
| 3 | After a merge in the main checkout, the branch is the target at the remote tip; in a linked worktree the switch is skipped with a message. | new test on a throwaway repo with a bare origin |
| 4 | Run intake commits an untracked or modified proposal as the first branch commit with a `docs(proposals):` subject, and logs a decision. | new test, or skill-text check if intake stays in the skill |
| 5 | `shepherd clear --reviewed && git push ...` is still denied, and the reason names the separate-call fix. A plain push after a separate `clear` is still allowed. | `tests/hooks.sh` |
| 6 | In a clone of an empty remote, `branch-name` and `init` fail with a message that names the empty repo and the bootstrap command, not "not inside a git repository". | `tests/state_dir.sh` |
| 7 | `README.md` documents `after_done` in the config table. | doc review |

## Deadlines

- none

## Next session

`/shepherd:run docs/diagnoses/2026-11-28-agentic-continuation-gaps.md`

The fixer must know:
- Merging stays outside the agent. Do not add any merge path; the merge ban in `hooks/pre-push.sh` stays.
- Fleet mode already continues after merge (`lib/fleet.sh:121`, `skills/lead/SKILL.md:46`). Only add the single-session path, and skip it in fleet slices.
- Do not make the push hook trust a chained `clear` (E10, E11); change only the message.
- Repro scripts are in `.git/shepherd/_diagnose/scratch/agentic-continuation-gaps/`.
- Settle first: which slice commits the proposal under a fleet (fix direction 2).
