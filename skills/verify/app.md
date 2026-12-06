<!-- Adapted from pstack `create-verification-skill` (https://github.com/cursor/plugins/tree/main/pstack).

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

# verify: app mode

Part of the verify skill (`SKILL.md`, same directory). Its shared rules and its generated-skill contract apply here.

Generate `.claude/skills/verify-<app>/`: a skill that launches the real app, drives a feature the way a user does, and captures evidence.

## 1. Interview the repo

Answer these from the code. Ask the user only what you cannot observe.

- **Surface:** what does a user touch? A web UI, a CLI or TUI, a desktop app, an API, a mobile app, a library. A repo can have several. Pick the primary one and note the others.
- **Run:** how does the app start locally? Prefer the repo's own documented dev command (package scripts, Makefile, README quickstart). Note ports, env vars, seed data, and auth.
- **Drive:** how can an agent use it from a script? Use an existing harness first: end-to-end specs, expect scripts, PTY helpers, HTTP endpoints, a debug port. Only then pick a generic recipe: a browser automation protocol for web and desktop web apps, a tmux or PTY session for a CLI or TUI, plain HTTP for a service.
- **Observe:** what evidence can you capture? Screenshots, terminal transcripts, response bodies, logs, exit codes, database state.
- **Isolate:** can two instances run side by side (ports, data dirs, profiles)? If not, the generated skill says so and marks the instance as shared. Refusing to drive a shared instance twice is better than corrupting the user's session.

If the checkout does not build or start as it is, fix that first or report it precisely. A skill written against a broken base teaches wrong steps. When a missing asset that does not matter blocks startup (a static dir the API never serves, a sample config), the generated skill may create it at run time as an untracked file, marked as verification scaffolding, and remove it in cleanup. Scaffolding is never a change to tracked product files.

## 2. Write the skill

Write `.claude/skills/verify-<app>/SKILL.md` with the frontmatter and `verify.json` that `SKILL.md` requires (`"kind": "app"`, no `"synced_at"`). Ground each section in what the interview found:

- **Launch:** the exact command that starts the app for verification, and how to tell it is ready (a log line, a prompt). Launch reaches a usable state from an empty data dir, including migrations and seed data. Ready means usable, not only that a process answers: a database health check can pass while its init scripts still run. Include teardown. For a short-lived CLI or TUI there is no server to keep alive: launch means build the binary (or install dependencies) once, then start each drive in its own isolated PTY or tmux session.
- **Doctor:** one read-only check that answers "is this instance worth driving?": process up, right version or build, port owned by this run, auth valid. An agent runs it first, and again whenever something looks wrong.
- **Drive:** the harness recipe with real selectors and commands from this repo, not examples. Prefer stable handles (ARIA labels, data attributes, prompt strings, route paths) over coordinates and tab order.
- **Evidence:** what to capture for a proof, and where it goes (the caller's evidence directory, else the skill's default). State the proof standards:
  - exercise the real user path, not internal setters or test-only endpoints;
  - capture the action and the resulting state, not only the final screen;
  - check side effects (files written, rows inserted, messages sent) as well as what is visible;
  - use mocks only where a production boundary already isolates the external system;
  - when the safe path is a dry run or test mode, observe what it really skips (files, network, git refs). Do not trust its name: some dry runs still touch the network or open a browser.
- **Cleanup:** how to tear down what the run created, by the process or session it started, never by process name. Evidence stays at its named location.
- **Isolation:** whether two instances can run at once, and if not, that the instance is shared and an agent must not drive it while another run uses it.

## 3. Seed the feature map

Create `.claude/skills/verify-<app>/features/README.md` (an index) and one file per user-facing feature. Start with the top 3 to 5, from routes, commands, menus, or docs. Each feature file answers, from the user's point of view, under these four headings:

- `## Sub-features`: what the feature is and its parts.
- `## How to get to it (user POV)`: the route, command, or menu path.
- `## Driving it with <harness>`: the steps with this repo's real handles, and the observable end state that proves it works.
- `## Gotchas`: preconditions, flaky spots, and what the seed data lacks.

If the seed data lacks a precondition a journey needs, the journey reports a failure, and the reason goes in that feature's `Gotchas`. Never weaken the journey to make it pass. The map is the repo's maintained source for verification: a proof that drives one convenient entry point is incomplete when the map lists others. Add the code behind each mapped feature to `"covers"` in `verify.json`.

## 4. Prove it

Follow the generated skill once, end to end: launch, doctor, drive one mapped feature, capture evidence, clean up. One feature is enough; the map lets later runs cover the rest. After cleanup, check that the evidence still exists at its location. A cleanup that deletes the proof fails this step. Fix what fails, and run the generated cleanup after every failed attempt too, so broken attempts do not leave processes and ports behind.

If you proved it in a stand-in for the real target (a container instead of a fresh VM, a local stack instead of a remote one), list every setup step the stand-in did that the target will not. Those steps stay unverified until a run on the real target covers them.

## 5. Hand off

Tell the user: the surface you chose, how to launch and drive it, the features in the map, where the evidence went in the proof run, whether the instance is shared, and anything left unverified. Remind them to commit the skill (see `SKILL.md`). Point them at `/shepherd:verify maintain verify-<app>` to keep the map honest as the app changes.
