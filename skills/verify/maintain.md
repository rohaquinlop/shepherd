<!-- Adapted from pstack `maintain-verification-skill` and `maintain-formal-verification-skill` (https://github.com/cursor/plugins/tree/main/pstack).

MIT License

Copyright (c) 2026 Lauren Tan

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
-->

# verify: maintain mode

Part of the verify skill (`SKILL.md`, same directory). Its shared rules and its generated-skill contract apply here.

A verify skill rots when the code changes and the skill does not. An `app` skill's map describes features that moved. A `formal` check keeps passing on a description of code that no longer exists, and that pass is the dangerous case, because it looks like a proof. This mode is the upkeep loop for both.

## Find the target

With `<skill>`, maintain that one. Without it, list `.claude/skills/*/verify.json`, and also any project skill that drives the app or runs a verifier against named code but has no `verify.json`. One candidate → use it. Several → ask the user which. None → stop, and point at `/shepherd:verify app` or `/shepherd:verify formal`.

Read the skill and its `verify.json`. `"kind"` picks the pass below. A skill without `verify.json` gets one at the end of the pass, per `SKILL.md`.

## Edit scope

Edit only the verify skill's own folder (its `SKILL.md`, `verify.json`, feature map, helper scripts) and the verification it owns (models, harnesses, property files). Never edit product code; a scratch break goes in a throwaway worktree, as the shared rules in `SKILL.md` say. A behavior the skill describes that the app no longer has is either drift (fix the skill) or a product bug (report it; do not hide it in the skill).

## App pass

The unit of rigor is the feature: cover every feature file from source and drive every feature live.

Outcome, one for the pass:

- **clean**: every feature got source and live coverage; nothing worth shipping. No branch, no PR.
- **changed**: one PR ships proven corrections to the map, the harness, or the skill text.
- **blocked**: coverage could not finish, or a proven fix could not ship safely. Say exactly what blocked it.

Steps:

1. **Index.** Read `features/README.md` and list its sibling files. Fix missing, extra, duplicate, or dead entries.
2. **Source wave.** One read-only subagent per feature file, run at the same time. Each explains how the feature works from source, flags likely drift with `file:line`, and returns one recipe to drive it live. Subagents never drive the app and never edit files. Ask each for a short return: summary, source entry points, drift or none, one recipe.
3. **Reconcile.** Every feature file has a summary. Merge overlapping recipes into as few app states as practical. Spot-check cited drift; do not re-prove clean claims. Look at recent changes for user-facing surfaces missing from the map, and call one missing only with a concrete source path. Update `"covers"` to match the map.
4. **Live pass.** Required even when the source looks clean. You drive; follow the skill's own launch model (one long-lived instance driven serially for a server or UI, a fresh isolated session per drive for a short-lived CLI). Drive every feature at least once, and hold these the whole pass:
   - run doctor before the first drive, on each fresh session, and after any failed drive; where doctor cannot see the failure (a stuck UI on a healthy process), reset to a known state or relaunch;
   - check that the evidence so far survives every cleanup, at its named location;
   - clean up what a failed drive left, whether the session is stuck, exited, or shared (for a shared instance, clean the residue, not the instance).

   A doctor failure caused by drift in the skill is drift: fix it and retry once, restarting only what the fix invalidated, before you call the pass `blocked`. A feature you cannot reach is `verified-unreachable` only with the concrete prerequisite (auth, entitlement, OS, external state) and the route you tried; if the map omits that prerequisite, that is drift. Drive every harness fix live again before it ships. Final teardown comes after the last drive.
5. **Triage.** A wrong or missing user-POV description is doc drift: fix it. Working behavior the harness cannot drive is a harness gap: fix it. App behavior that is broken is a product bug: report it to the user and keep it out of this PR.
6. **Ship or stop.** For `changed`: re-read every changed file, then open one PR of proven corrections. For `clean` or `blocked`: no PR; report the outcome and the coverage.

Keep short run notes (features covered, unreachable prerequisites, confirmed drift, outcome) in a scratch location. Do not commit them.

## Formal pass

Outcome, one per check:

- **in sync**: nothing since `"synced_at"` alters what the check describes, and the check passes.
- **updated**: the code changed, the verification now describes the new code, and the check passes.
- **bug**: the verification describes the current code, and the code breaks the property. This is a finding about the code, not drift.
- **blocked**: the check could not be brought back in line or could not run. Say exactly why.

A check can be both `updated` and `bug`: the update makes it describe the code again, and then the property fails.

Steps:

1. **Collect each check:** its property, the code it covers, bounds and assumptions, the command, and `"synced_at"`. If the skill has no sync commit, use the last commit that changed the verification files, and say so.
2. **Run it as it is,** before you change anything, and record the result. A pass says the old description still holds, not that the code is correct. Do not judge a failure until step 5.
3. **Read every change to covered code.** Diff the covered files from `"synced_at"` to `HEAD`, and read each commit message. A covered function that was renamed, split, or moved is still covered. New code that writes the state a check guards is in scope. Classify each change:
   - **No effect:** it alters nothing the verification describes. Check this against the model or harness, not the commit message.
   - **Shape changed:** one indivisible step became two, a branch was added or removed, a check moved, a new path reaches the guarded state, or a value range changed. The model or harness must change.
   - **Promise changed on purpose:** evidence in the change (doc comment, tests, changelog, commit message) says so. The property must change; cite the evidence.
   - **Promise may be broken:** the code changed and nothing says the promise did. A failure that follows is a bug candidate.
4. **Update from the code, not from the result.** Change the model or harness so each changed part points again to code a reviewer can open, one indivisible step to one step. Write the update before you rerun, never shaped by what makes it pass. Change a property only for a promise that changed on purpose, and write down the old wording, the new wording, and the evidence. Keep the bounds unless the change makes them wrong; if you reduce one, say so.
5. **Rerun and judge each result.**
   - **Pass:** break the new code the way the property guards against (remove a new check, reorder a new step), confirm the check catches it, then remove the worktree that holds the break.
   - **Fail:** replay the counterexample against the real code, step by step. A step the code cannot take means the verification is wrong: fix it and say what was wrong. If every step can happen, it is a bug: name the commit that introduced it, tell the counterexample as steps in the code's words, and state the harm in one sentence. A cheap reproduction against the real code is evidence for the report; do not commit it to product code.
6. **Update the skill:** coverage, `"covers"`, commands, bounds, assumptions. Set `"synced_at"` to the commit you checked. Do not move it for a `blocked` check, and say so. Then follow the skill once as the next agent would, so you know its steps still run.

Report, for each check: the outcome and the commits you read; what changed in the verification and why (shape changed, or promise changed with its evidence); the rerun result and the break that showed it can still fail; each bug in plain words with its harm and introducing commit; and what the verification still does not cover. Say which failures were drift and which were bugs. For a check that passed before the update and fails after, say that the old pass was on a stale description.

Put the verification update in a change of its own, apart from any product fix.
