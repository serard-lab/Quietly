---
kind: facet
scopes: **
facets: review, qualification
---
# Reviewing a change

Applies to your own diff before a commit and to someone else's pull request. Design questions: [design](design.md). Evidence wording: [qualification](qualification.md).

## Order

Review in this order and stop at the first blocking level: a design remark on a change that leaks a secret is noise.

| # | Question | Blocking when |
| --- | --- | --- |
| 1 | Scope: one concern, no unrelated file, no other task's work? | unrelated or generated artifacts are included |
| 2 | Safety: secrets, pins, publication rights, destructive actions? | any rule of [security](security.md) is broken |
| 3 | Correctness: does it do what the requirement says, on every supported host? | a concrete input gives a wrong result |
| 4 | Evidence: tests for the new behaviour, with the right technique, honestly reported? | behaviour changed without a test that would fail without it |
| 5 | Contracts: preview, docs, generated blocks, locks, compatibility? | a gate would fail, or a public surface changed silently |
| 6 | Design: boundaries, duplication, naming? | the change crosses a boundary of [architecture](architecture.md) |

## A finding

State the defect, where it is, and the scenario that shows it. A finding without a failure scenario is an opinion.

```text
scripts/lib/AgentInstructions.psm1:42 (blocking)
Defect: the relative path is built with a backslash replacement.
Scenario: on Linux the separator is already '/', so a file name that contains '\' is rewritten.
Fix: split on the platform separator and join with '/'.
```

| Level | Meaning |
| --- | --- |
| blocking | wrong result, broken rule or missing evidence: must change |
| should fix | correct today, fragile tomorrow: change or answer |
| note | a remark, no action expected |

## Habits

- Treat a reported case as a sample. Search for the rest of the class and handle it in the same change.
- Check claims against the code: a cited script, parameter or path exists; a number comes from a run.
- Read the tests before the code. They say what the author believes the contract is.
- Verify a finding before reporting it. Say when you could not.

## Your own change, before committing

```powershell
# Objective: List every pending path, then read the full diff of each file the same way.
pwsh -NoProfile -Command "& ./scripts/Invoke-Quiet.ps1 -Companion Git -Code { quiet -AsObject git status }"
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1
```

Git goes through `quiet`, like every native command: see [reporting](reporting.md).

1. Every created, modified or deleted file is intended.
2. No debug output, temporary script or local path remains.
3. The message describes the resulting behaviour and the validation that ran.

## Answering a review

- Answer a whole round at once, with one push, not one push per comment.
- Post one checkpoint comment per authorized push (RAC-PR-001). Never edit someone else's comment: see [git](git.md).
- A disagreement is answered with evidence, not with silence or a silent revert.
