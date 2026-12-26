---
kind: facet
scopes: **
facets: learnings, testing
---
# Learnings: correct once

When a mistake repeats, or a review catches a whole class of defect, fix its cause where the next agent will meet it. Maintaining the files: [agent-instructions](agent-instructions.md).

## Choose the strongest home

| Strength | Home | Use when |
| --- | --- | --- |
| 1 | a check in the registry | the rule is decidable from the tree: see [add-check](add-check.md) |
| 2 | a test, with the triggering input | the defect is a behaviour: see [testing](testing.md) |
| 3 | a rule in the owning `.agents` file | judgment is needed, and no tool can decide |
| 4 | a README or a script doc | it explains, it does not constrain |

A rule that a check can enforce does not belong in prose alone. A lesson that only a comment in a pull request records is lost.

## Examples

| What happened | Where it went |
| --- | --- |
| a null character in a link target raised an untyped exception | the parser excludes control characters, and a deterministic test names the fuzz seed and the case |
| a hashtable literal at the start of a line was reported as an `@` import | the rule was narrowed to an `@` followed by a path character, with a test for each accepted form |
| replacing `\` by `/` left a mutant that only Linux could kill | the code splits on the platform separator; the rule is in [platforms](platforms.md) |
| the instructions cited a script that no longer existed | the reference was corrected, and the writing rule now requires checking that a cited script exists |

## Write the lesson as a rule

- State the rule and the reason in one or two lines, then one real example.
- Put it in the file that owns the path or the activity. Do not start a list of anecdotes.
- Remove a rule whose reason no longer holds. A stale rule costs every later task.

```markdown
- Convert a path by splitting on the platform separator, not by replacing `\`: on Linux a backslash is a legal file-name character.
```

## When the instructions are wrong

- A cited script, parameter or path that does not exist is a defect of these files. Fix it in the same change.
- A rule that contradicts the code: find out which one is right before changing either, then align both.
- A rule that blocked a correct change: say so, and propose the narrower rule.

## What is not a learning

- The status of one task, a list of what was done, a decision that only matters once.
- A workaround for one machine. Report the environment instead: see [debugging](debugging.md).
- A preference without a consequence.

## Reporting a gap

When a missing test hook, a missing diagnostic or a missing script made a task unverifiable, say so in the final report: what could not be verified, and which tool would have made it possible. That gap is a candidate for the next script.
