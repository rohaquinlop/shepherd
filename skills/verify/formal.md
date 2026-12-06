<!-- Adapted from pstack `create-formal-verification-skill` (https://github.com/cursor/plugins/tree/main/pstack).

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

# verify: formal mode

Part of the verify skill (`SKILL.md`, same directory). Its shared rules and its generated-skill contract apply here.

A test checks the cases someone thought to write. Formal verification checks every case in a stated scope: every order of steps in a model, every input up to a bound, or every input. Find the part of the repo where that matters most, verify one property of it, and generate `.claude/skills/formal-<area>/`: a skill that lets the next agent check a change against that property. The user must be able to trust the result and act on it without learning the verification language.

## 1. Choose the target from the code

If the user named an area or a bug, start there. A good target is a promise the code makes, where a break harms users and tests rarely reach the case that breaks it: concurrency, retries, state machines, parsers, unsafe code. Choose the strongest such target in the repo, not the one that is easiest to verify.

## 2. Let the question choose the tool

Pick the tool that answers the question at the lowest cost: a model checker, a proof assistant, an SMT-backed verifier, or another tool.

- Whether events can happen in a bad order usually suits a model checker over a small model of the design. TLA+ is the default for that, in any language.
- Whether the code itself behaves for every input (memory safety, overflow, a data-structure invariant) usually suits a verifier that runs on the code. If no verifier runs on this language, say so, and test the real code with generated inputs, not a hand model of the function.
- A property that must hold at every size, where a bound is not enough, can need a proof.

Prefer a tool the repo's developers can install and run, and tell the user why you chose it.

## 3. What makes it good

- **True to the code.** Every part of the model or proof points to code a reviewer can open. What the verification treats as one indivisible step is one indivisible step in the code. Names come from this repo.
- **Able to fail.** A check you have never seen fail proves nothing. Show each property failing on a broken variant of the code it guards, such as a removed check or a reordered step.
- **Honest about scope.** Say what is verified, under which bounds and assumptions, and what is left out. A pass covers the model or the bound, not the whole system.
- **Readable without the tool.** State the property and the harm in one plain sentence each. Tell a counterexample as a short sequence of steps in the code's words, not as the tool's trace.
- **Cheap to rerun.** One command, a pinned tool version, and a run short enough that the next agent uses it on every relevant change.
- **Kept in step with the code.** Record the files and functions each check covers, and the commit at which you last confirmed that the verification describes them.

## 4. Write the skill

Write `.claude/skills/formal-<area>/SKILL.md` with the frontmatter and `verify.json` that `SKILL.md` requires (`"kind": "formal"`, `"covers"` from the coverage record, `"synced_at"` the commit you checked). From the skill alone, the next agent must be able to:

- tell whether a change touches the verified code (the coverage record, matching `"covers"`);
- run the check (the `"run"` command and the tool version);
- tell a real bug from a modeling error: replay each counterexample step against the real code; a step the code cannot take is a modeling error;
- update the verification when a change alters the promise on purpose, and move `"synced_at"` forward only after it confirms that the verification describes the code at the new commit.

Put the property, the harm, the bounds, and the assumptions in the skill body. If the check is a model, tell the next agent to report each violation as the shortest sequence of steps in the code's words.

## 5. Prove it

Follow the generated skill once, as the next agent would, on a scratch change that breaks the property in the real code, made in a throwaway worktree as the shared rules in `SKILL.md` say. It must catch the break. Then remove that worktree and confirm, in the user's work tree, that the check is back where it started: passing, or failing only on the findings you will report. If the skill misses the break or a step does not run, fix the skill or the verification, not the scratch change.

## 6. Hand off

Tell the user: what you verified, which tool and why, the bounds, what the check found in plain words (each finding as steps in the code's words and its harm), how to run it, and what it does not cover. Suggest a second target only if you found a close one. Remind them to commit the skill (see `SKILL.md`). Point them at `/shepherd:verify maintain formal-<area>` for changes that skipped the check.
