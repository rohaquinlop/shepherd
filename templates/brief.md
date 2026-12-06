# Brief

<!-- The task contract. Keep it short: it loads into every session on this branch.
     Research notes do not go here. Rewrite only when the task itself changes. -->

## Source
- <issue/PR URL, or "free text"> — type: <bug|improvement|feature>

## Problem
<1–2 sentences>

## Current vs. expected
<bugs only; delete for features>

## Scope
**In:**
- <...>

**Out:**
- <...>

## Success criteria
| # | Criterion | Test |
|---|-----------|------|
| 1 | <...> | <test path or "to add"> |

## Constraints
- <backward compatibility, public API, performance, repo rules that apply>

## Affected surface
- <file> — <role>

## Impact
| Code | Relation | In scope |
|------|----------|----------|
| <file:symbol> | <caller, sibling, duplicate, helper> | <yes or no, and why> |

## Safety fact
<!-- The one fact this change is safe because of. Write `unproven` if it is not proven.
     Adapted from pstack `blast-radius` (https://github.com/cursor/plugins/tree/main/pstack), MIT, Copyright (c) 2026 Lauren Tan. -->
- **Fact:** <one line, or `unproven`>
- **Level:** <1 said so | 2 `file:line` | 3 walked the failure | 4 ran code | 5 reproduced in the app>
- **Proof:** <the command and its output, or why level 4 cannot be reached>
