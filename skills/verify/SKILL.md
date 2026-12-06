---
name: verify
description: Create or maintain a project-local verify skill, so an agent can prove behavior and not only pass tests. `app` makes a skill that launches the real app, drives a feature the way a user does, and keeps the evidence. `formal` makes a skill that formally checks one high-risk property (a race, a retry, a state machine, a parser) with the tool that fits. `maintain` brings an existing verify skill back in line with the code. Use for /shepherd:verify, "make a verify skill for this repo", "model-check this", or when a project has no scripted way to prove its behavior.
argument-hint: "app | formal [<area or bug>] | maintain [<skill>]"
disable-model-invocation: true
---

# shepherd: verify

Write a project-local skill that proves behavior in this repo, or keep one honest. The skill you write is for the next agent, not for a human: it reads it cold, in the middle of a change, and has never seen the app or your work.

## Route

Read the argument and follow the mode file in this skill's base directory:

| Argument | Mode | File |
|---|---|---|
| `app` | Create a skill that drives the real app and captures evidence | `app.md` |
| `formal [<area or bug>]` | Create a skill that formally checks one property | `formal.md` |
| `maintain [<skill>]` | Bring an existing verify skill back in line with the code | `maintain.md` |

With no argument, list the verify skills that exist (`.claude/skills/*/verify.json`), then ask the user once which mode to run, with your recommendation: `app` when the repo has a user-facing surface and no `app` skill, else `maintain`.

## Shared rules

These hold in every mode:

- **Interview the repo, not the user.** Answer every question you can from the code, docs, scripts, and config. Ask the user only what you cannot observe, such as credentials or an external system's state.
- **Write for a cold agent.** Use this repo's real commands, paths, selectors, and nouns. Leave no placeholders. A helper script the skill ships is executable, and the skill body shows how to call it.
- **Prove the generated skill once before hand-off.** Follow it end to end as the next agent would. A skill that was never run is a draft, not a deliverable. When a step fails, fix the skill, not the scenario.
- **Never edit product code in the user's work tree.** Edit only the verify skill's own files and the verification it owns. A scratch change that breaks the code on purpose, to prove a check can fail, goes in a throwaway `git worktree` outside the user's work tree, and you remove that worktree after the proof. Before you run the check there, copy in the uncommitted files it needs from the user's tree: the verify skill's folder, the verification it owns, and any uncommitted changes to the covered code, so the check runs on the same files. Never use `git checkout`, `git stash`, or `git reset` on the user's work tree to drop it. A behavior that is broken in the product is a finding for the user, not a change for this run, unless the user asks for the fix.
- **Findings stay findings.** Never weaken a journey, a property, a model, or a bound until the check passes. Report the failure with its evidence in the code's own words.
- **Kill only what you started.** Never stop a process by name. Tear down only the instances, sessions, and scratch state this run created.
- **Evidence survives cleanup.** Cleanup removes instances and scratch state, never the proof. After cleanup, check that the evidence is still at its named location.

## The generated skill

Every verify skill this skill writes follows one contract, so any agent or script can find it and tell when it applies.

- **Location:** `.claude/skills/verify-<app>/` for `app` mode, `.claude/skills/formal-<area>/` for `formal` mode. `<app>` and `<area>` are short kebab-case names from this repo.
- **Frontmatter:** `name` equal to the folder name, and a `description` that names the app or area, what it proves, and when to reach for it. Without frontmatter the skill never registers. Never set `disable-model-invocation` in a generated skill, and never add a `tools:` key: other agents must be able to call it with their full toolset.
- **Evidence location:** the skill takes an evidence directory from its caller and has a default outside the work tree (or in a git-ignored path), so proof is never committed.
- **`verify.json`** beside the generated `SKILL.md`:

  ```json
  {
    "kind": "app",
    "run": "<one command from this repo that runs the check, or launches the app for verification>",
    "covers": ["<repo-relative path glob, such as src/billing/**>"],
    "synced_at": "<commit SHA>"
  }
  ```

  - `"kind"`: `"app"` or `"formal"`.
  - `"run"`: the exact command, as the skill body gives it.
  - `"covers"`: the files whose change this skill should verify. For `app`, the code behind the mapped features. For `formal`, the files and functions each check covers.
  - `"synced_at"`: `formal` only. The commit at which you last confirmed that the verification describes the covered code. Move it forward only after you confirm that at the new commit.

- **Commit it.** Claude Code loads project skills from the working tree, so another worktree, such as a fleet slice, sees a verify skill only after it is committed and on that worktree's base. Tell the user this at hand-off, and commit the skill only when they ask.
