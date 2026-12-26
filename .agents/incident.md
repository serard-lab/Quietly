---
kind: facet
scopes: **
facets: incident, security, release
---
# Incidents: undoing and reporting

Something wrong is already merged, tagged, published or exposed. Prevention: [security](security.md). Normal flow: [release](release.md), [publication](publication.md).

## First

1. Stop. Run nothing that could overwrite the evidence.
2. Preserve reports, receipts and diagnostics. Never delete one implicitly.
3. Tell the user what is known, what is unknown and what you have not touched.
4. Ask before any action in the table below. None of them is covered by an earlier authorization.

## What to do

| Situation | Do | Never |
| --- | --- | --- |
| a bad change is on `develop` | a revert through a pull request and the required CI | push to `develop`, force push, rewrite history |
| a release was interrupted | `Invoke-QuietRelease.ps1 -Resume`: it reconciles the remote state before acting | rerun from the start, retag |
| a tag points at the wrong commit | a new version with a new tag | move, delete or replace the tag |
| a bad version is on the Gallery | fix forward with a new version; unlisting is a manual decision of the owner | republish the same version |
| a bad image is on GHCR | a new image from a corrected source, consumed by digest | overwrite a digest reference |
| a secret was printed, committed or pushed | tell the owner at once: rotation is theirs and comes first | treat removal from the tree as a fix |
| a lock holds a wrong hash | correct it from the official source, with the review that was skipped | accept the downloaded bytes as the new truth |
| a cache serves stale content | request a renewal through the pull request option; consumers verify again | disable the verification |

A published identity (a version, a tag, a digest) is permanent. Every repair creates a new one.

## Vulnerability reports

- A vulnerability is reported and discussed privately, through GitHub Private Vulnerability Reporting, as [SECURITY.md](../SECURITY.md) says.
- Never describe an unfixed vulnerability in a public issue, a pull request, a commit message or a comment.
- A vulnerability in a wrapped third-party binary (`git`, `podman`, `dotnet`) goes to its upstream project.
- The fix is released in the latest version, then disclosed by the owner.

## After the repair

1. Write what happened as a dated record with its evidence: see [audits](audits.md).
2. Close the gap that allowed it with a check or a test: see [learnings](learnings.md).
3. State the residual exposure plainly: which versions, which revisions, since when.

## Do not

- Repair in silence. An unreported repair is a second incident.
- Combine the repair with unrelated changes.
- Claim that an exposure is closed before the rotated secret or the fixed version is confirmed.
