---
kind: facet
scopes: **
facets: conduct, security
---
# Agent conduct: what needs no permission, what needs one, what is never done

Authorization is explicit, scoped and never inherited. Git commands: [git](git.md). Secrets and publication rights: [security](security.md).

## Always, without asking

- Work through `scripts/` on the current work branch.
- Read the scope and facet files of what you touch before changing it.
- Run the checks and the tests that the change affects, and say exactly what ran.
- Report what was skipped, filtered, stopped or not run as such.
- Update the docs and the instruction files in the same change.
- Preview with `-WhatIf` when an operation writes outside the checkout.

## Ask first

| Action | Why |
| --- | --- |
| run a script or command that could switch branches | preserve the user's checkout and pending work, as required by [AGENTS.md](../AGENTS.md#always) |
| push a branch, open a pull request, post a comment | outward-facing; a commit authorizes no push |
| follow the CI of a pushed branch, unless the request was to follow the pull request | a push authorizes no monitoring |
| run a mutation campaign on the workstation | it takes hours, and CI owns it: see [testing](testing.md) |
| merge, tag, release, publish | each is a separate authorization |
| install a tool, an SDK or an editor extension; pull an image; start a daemon | changes the machine |
| `Fix-WindowsDefender.ps1`, or anything that needs elevation | changes a system security setting |
| delete a branch, an archive, a report or a diagnostic | not recoverable |
| lower a pin, widen a supported version range, add a read-only exception | weakens a guarantee |
| move another task's pending work, including through a stash | it is not yours |

An authorization covers the named action, on the named target, once. Having the tool, the token or an earlier approval is not an authorization.

## Never

- Edit, commit or push on `develop`. Force push. Replace a tag or a published version.
- Bypass a check, use a CI-skip directive, or merge with `--admin`.
- Print, stage, commit or pass a secret. Send a real publication as a test.
- Hard-code a user name, an email address or a home path, or send one to an external service.
- Rerun a failed job to see whether it turns green: see [debugging](debugging.md).
- Present a guess as an observation, or a partial run as a qualification.

## A dirty working tree

- Pending changes that you did not make belong to another task. Do not reset, clean, stash or reformat them.
- Commit only your own paths: stage them and use `Commit-Workspace.ps1 -NoAll`.
- `Start-QuietWorkBranch.ps1` carries pending work over through a retained stash. Say so before running it in a dirty tree.

## Attribution

- A commit trailer credits the agent only when requested: `-CoAuthoredBy`. None by default.
- A comment or a description that you write states what you actually ran, on which revision. Never claim a review, a test or an approval that did not happen.

## Economy

- Deliver a bounded summary, never a dump. Read a report file or a summary line before a full log.
- Ask for one decision at a time, with your recommendation, and keep working on what does not depend on it.

## When blocked

1. Diagnose: an error, a timeout or a locked file is usually an obstacle, not a wall.
2. A guard that someone placed on purpose (a protected branch, a withheld credential, a failing gate) is a wall. Do not work around it.
3. Say what is blocked, what you tried and what you need.
