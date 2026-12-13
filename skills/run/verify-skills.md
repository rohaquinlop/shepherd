# Verify skills

Part of the run skill (`SKILL.md`, same directory). `$SHEPHERD`, the state dir, and stage numbers mean the same as there.

A verify skill is a project-local skill under `.claude/skills/` with a `verify.json` beside its
`SKILL.md` (`shepherd:verify` writes them). `$SHEPHERD verify-skills --changed` prints one line per
skill whose `covers` globs match a file changed on this branch: `<skill> <kind> <run>`, plus
`stale` when a covered file changed after the skill's `synced_at`.

`run` never creates a verify skill. It uses the ones that exist.

## Use each matched skill

Follow the matched skill's `SKILL.md`. Its steps win over this summary.

- **`app`**: drive the changed feature through the user's path (the UI, the CLI, the public API),
  not through internal setters or direct writes to state. Pass the skill the evidence directory
  `verify/<skill>/` in the state dir, so the proof stays out of the work tree.
- **`formal`**: run its check (`run` in `verify.json`) and keep its output under
  `verify/<skill>/` in the state dir.

Put each skill's result (pass or fail, with the command) and its evidence paths in `--verified`
at stage 3 step 4, so the reviewer can read them.

## New tests

Prove each new or changed test can fail: run `$SHEPHERD prove-fails -- <test command>` with the
command that runs only that test. It runs the command on the merge base with only the branch's
changed test files copied in, records a decision, and exits 0 if the test fails there, 1 if it
passes, 2 if it could not start the command. Put the exit code and verdict in `--verified`.
Prove acceptance tests (`SKILL.md`, Work) this way before `$SHEPHERD acceptance` records them.

- Exit 1: the test passes without the change, so it proves nothing. Rewrite it to check behavior
  the change adds or fixes, through the public path, not the implementation's internals.
- Exit 0: read the output. The test must fail on the behavior it checks, not on an unrelated
  error such as a missing fixture, a broken setup, or a wrong test path.

## Failures

A failing check on covered code is a finding. Fix the code, or report the failure with its
evidence in the done report. Never weaken a journey, property, model, or bound until the check
passes.

## `stale`

A covered file changed after `synced_at`, so the verification may no longer describe the code.
Record a `$SHEPHERD decision` with what changed. If this change alters the promise the
verification checks on purpose, update the verification in this PR, and move `synced_at` forward
only to a commit at which you confirmed the verification describes the covered code.

## Fleet slices

- A generated verify skill must be committed, and on this slice's base, before a fleet slice can
  use it. Claude Code loads project skills from the working tree, so an uncommitted skill in
  another worktree is not here.
- In a fleet slice (`$SHEPHERD fleet self` succeeds), refuse to drive an instance the skill marks
  shared: another slice may be using it. Record a decision, and name the skill as unverified in
  `--verified` and in the done report.
