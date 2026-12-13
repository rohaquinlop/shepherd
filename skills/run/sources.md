# Sources

Part of the run skill (`SKILL.md`, same directory). `$SHEPHERD`, the state dir, and stage numbers mean the same as there.

Parse the argument:

- Diagnosis write-up (a path under `docs/diagnoses/`) → read it. Its symptom, root cause,
  reproduction, fix direction, and acceptance criteria are the starting brief. If its status is
  not `root cause confirmed`, the study stage must confirm the cause first. Copy it to
  `source.md`, and use the ticket it names, if any, as `--issue` or `--jira`.
- Proposal write-up (a path under `docs/proposals/`, optionally ending in `#slice-N`) → without
  an anchor, read it. With `#slice-N`, do not read the proposal itself: before `init`, read only
  its verdict line and the slice's **Depends on** line (`grep -m1 '^- \*\*Verdict:\*\*' <path>`;
  `grep -A2 '^### slice-N:' <path>`), and after `init` read the trimmed `source.md` (see the
  end of this item).
  Its verdict must be `feasible` or `feasible with conditions`; otherwise stop and report the
  verdict. With `#slice-N`, the source is the `### slice-N:` section plus the proposal's rules,
  impact map, decisions, and recommendation. If `$SHEPHERD fleet self` succeeds, this worktree is
  a fleet slice. While `gate` is `closed`, end the turn on a background `$SHEPHERD fleet gate`.
  The fleet checked its dependencies, and its `base` (a dependency's
  branch for a stacked slice, else the target branch) goes to `init --target`, so reviews and the
  PR use it. Otherwise check that every slice it depends on is done (its acceptance tests exist
  and pass on the target branch), else stop and name the missing slice. Without an anchor, the
  source is every slice. Its acceptance criteria are the starting brief, and its decisions are
  settled: record them with `$SHEPHERD decision` instead of asking again. After `init`, write
  `source.md` with `$SHEPHERD source <path>[#slice-N]` (with an anchor it keeps only the verdict,
  that slice, and the rules, impact map, decisions, and recommendation). With an anchor, read the
  `source.md` it prints, not the whole proposal. If the slice has an
  `- **Implementer:** <model>[ effort <level>]` line, run
  `$SHEPHERD set implementer_model=<model>`, plus `implementer_effort=<level>` when it names one.
  This session stays the planner on the user's model. Use the ticket it names, if any, as
  `--issue` or `--jira`. The PR carries the slice's title, never `slice-N of <path>`.
- GitHub issue (a number, `#N`, or a github.com issue URL) →
  `gh issue view <N> --json title,body,comments,labels,state`
- GitHub PR → `gh pr view <N> --json title,body,headRefName,comments,reviews`, check out its
  branch, and treat the existing commits as already implemented (go to stage 3 after the brief).
- Jira key (`[A-Z][A-Z0-9]+-[0-9]+`, e.g. `TS-123`) or a `.../browse/<KEY>` URL → fetch the story
  with a Jira or Atlassian MCP tool when one is available (for example `getJiraIssue`), else with
  an installed Jira CLI. If neither works, interrupt and ask the user to paste the story.
- Pasted story or free text → that text is the source. If its title or header names a story key
  (for example `TS-123: Add retry`), treat it as that Jira story. A key-shaped token elsewhere in
  the text (`UTF-8`, `ISO-8601`) is not a story key.
