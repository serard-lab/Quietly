---
kind: facet
scopes: **
facets: errors, reporting
---
# Errors, outcomes and limits

Progress lines and reports: [reporting](reporting.md). Product error codes for users: [troubleshooting](../docs/agents/troubleshooting.md).

## Coded errors

An error is a stable code, optionally followed by a detail. Tests and consumers match the code, so it is part of the contract.

```powershell
throw 'ReportRootMissing'
throw ('ReportInvalid: '+$detail)
```

```text
AgentInstructionsInvalid: AGENTS.md: broken link docs/missing.md; .agents/other.md: unknown facet nope
```

- PascalCase, named for the condition, not for the function that found it.
- One code per condition. Do not reuse a code for a different cause.
- The detail names the offending item: a path, a key, a value. Never a secret, never an unrelated value.
- A validation reports every violation at once, in a stable order, so one run is enough to fix them all.
- Renaming a code is a breaking change: see [compatibility](compatibility.md).

## Fail explicitly

- Reject invalid, empty or duplicate input. Never pick a silent default.
- An unknown value stays unknown: null or `Unknown`, never a guessed number.
- Network, TLS and authentication failures are Unknown. Never infer absence from them.
- Catch only what you can handle. A caught error is rethrown with its code, or turned into a reported outcome.
- Only typed errors may leave a parser of external input. An untyped exception found by fuzzing is a defect: see [testing](testing.md).

## Bound everything

- Bound every buffer, loop and wait.
- A timeout is a reported outcome, not a retry.
- A size limit fails with its own code, as `VersionProbeTooLarge` does for a version probe.

## Outcomes

| State | Meaning |
| --- | --- |
| `Success` | everything in scope ran and passed |
| `NotApplicable` | the workspace has nothing for this check to inspect |
| `Preview` | `-WhatIf`: nothing was written |
| skipped, filtered, partial, stopped, timed out | reported with that word; never success |
| `Unknown` | the answer could not be obtained |

```text
Progress: Validate workspace contract ScriptLayout.
Summary: ScriptLayout = Success
Workspace check failed: ScriptsReadme; ScriptsReadmeNonCompliant: docs/scripts/README.md (Stale)
```

## Processes

- A failure exits nonzero. A success exits zero. Nothing else carries the verdict.
- A child that reports a structured result writes it on success and on failure, and keeps the nonzero exit for a rejection.
- Do not assert on wrapped console text. Assert on the code, the structured result or the exit status.

## Do not

- Swallow an error to keep a batch going, unless the batch reports each failed item.
- Turn a failure into a warning to pass a gate.
- Write a message that needs the source code to be understood.
