# ReleaseTags.psm1

<!-- script-source:begin -->
Source file: [`lib/ReleaseTags.psm1`](../../../scripts/lib/ReleaseTags.psm1)
<!-- script-source:end -->

Every operator-created module tag annotation carries the same bounded `Quietly-Release-Batch` JSON (schema, exact commit and selected tag names). The tag workflow validates every member and elects one dependency-ordered leader. A Core/Git operation therefore runs one release qualification and one packaging build, publishing Core before Git. It retains independent module versions/tags; a separate PR validation is not reused as release evidence. Legacy/manual tags without batch metadata still trigger standalone release qualification.

## Purpose and usage

Shared release planning and orchestration behind [New-QuietPreviewTag](../New-QuietPreviewTag.md).

- `Get-QuietNextPreviewNumber` accepts a package name, numeric base version and local/remote tag records. It matches the complete escaped `<package>/v<base>-preview<N>` expression and computes the numeric maximum plus one. Other modules, versions, timestamps, malformed suffixes and peeled refs do not change the counter; overflow fails.
- `Get-QuietModuleReleaseSelection` computes the per-package versions, tags and manifest edits from already observed tag names. It reads manifests only, without Git or network access, and enforces the version, preview, collision and NoCommit rules. `Invoke-QuietModuleRelease` and [ReleaseFlow](ReleaseFlow.md) share it, so the facade can plan before switching branches.
- `Get-QuietReleaseMinimumConflict` lists each minimum above a selected release: the `RequiredModules` of every discovered manifest, and `QuietSession.MinimumVersion` in the engine of the released package. `Get-QuietReleaseLoweredMinimum` describes them for a confirmation.
- `Assert-QuietReleaseDeclaredMinimum` refuses a release with such a conflict, with `ReleaseVersionBelowDeclaredMinimum` and the declarers concerned. The selection calls it last. With `-LowerMinimum` it skips the refusal, except with `-NoCommit`: the committed files must satisfy the release by themselves.
- `Get-QuietDependencyManifestText` replaces the minimum of one `RequiredModules` entry. [Set-QuietCoreDependency](../Set-QuietCoreDependency.md) uses the same editor.
- `Get-QuietReleaseManifestText` uses AST source spans to edit `ModuleVersion` and `PrivateData.PSData.Prerelease`. It preserves GUIDs, dependencies and unrelated text, normalizes LF and creates missing prerelease metadata when a prerelease is requested. [New-Version](../New-Version.md) uses the same editor.
- `Invoke-QuietModuleRelease` discovers selected business packages, validates local and remote collisions and confirms a concrete plan. In Commit mode (versions differ from HEAD, no NoCommit) it commits the version edits through the checked commit callback on a work branch and creates no tag; the delivery branch is refused. With `-LowerMinimum` the same commit lowers the conflicting minimums, and the receipt lists them in `LoweredMinimums`. In Tag mode it checks delivery, creates annotated tags and atomically pushes exactly those tags unless NoPush. It never pushes a branch.
- `Assert-QuietReleaseTagSet` reads local refs only: every selected tag exists, is annotated, designates one shared commit, and its `Quietly-Release-Batch` members equal the selected set.
- `Assert-QuietReleaseDelivery` rejects selected tags already present remotely, fetches the remote delivery branch without tags and requires the release commit to be contained in it.
- `Push-QuietReleaseTags` combines both checks (only the local one under WhatIf) before an atomic push of existing local tags.

```mermaid
flowchart TD
    CALL[New-QuietPreviewTag.ps1 or ReleaseFlow] --> PUSHTAG{PushTag?}
    PUSHTAG -- yes --> LOCAL[Assert-QuietReleaseTagSet: annotated, one commit, full batch]
    LOCAL --> PUSHGUARD[Assert-QuietReleaseDelivery]
    PUSHGUARD -- contained --> ATOMIC
    PUSHGUARD -- not contained --> UNMERGED
    PUSHTAG -- no --> SELECT[Get-QuietModuleReleaseSelection with local and remote tags]
    SELECT --> MODE{Versions differ from HEAD and no NoCommit?}
    MODE -- yes --> BRANCH{HEAD on the delivery branch or detached?}
    BRANCH -- yes --> REFUSE[ReleaseCommitRequiresWorkBranch]
    BRANCH -- no --> COMMIT[Commit mode: manifest edits, Commit-Workspace, no tag]
    COMMIT --> PRSTEP[Deliver through a pull request]
    MODE -- no --> NOPUSH{NoPush?}
    NOPUSH -- yes --> KEEP[Create annotated tags locally, no push]
    NOPUSH -- no --> GUARD[Assert-QuietReleaseDelivery: tags absent remotely, commit on origin/delivery]
    GUARD -- not contained --> UNMERGED[ReleaseRevisionNotOnDeliveryBranch]
    GUARD -- contained --> CREATE[Create annotated tags]
    CREATE --> ATOMIC["push --atomic of the selected tags only"]
```

## Effects and boundaries

The Git callback uses the operator's local Quietly facade with bounded metadata. The commit callback reuses Commit-Workspace; no branch-push callback exists, because the protected delivery branch only receives pull requests. These callbacks are injectable for owned-repository integration tests; they are not public operator parameters.

`-WhatIf` reads local metadata only and writes no manifest, index, commit, tag or receipt. Its next-preview estimate is provisional with `RemoteChecked=false`. Every real invocation, including `-NoPush`, reads the configured remote's tag refs before changes. A failed remote read fails the operation. No existing local or remote tag is replaced; no force or automatic retry is used. A competing push can still reject the atomic tag push.

`-NoCommit` requires a clean checkout whose selected versions already match HEAD. `-NoPush` skips the delivery check and the tag push but still checks remote tags and creates local tags. After local tag creation, a repeated invocation for that identity refuses the existing tag; inspect the receipt and explicitly handle existing refs rather than forcing a retry.

Version edits are committed together; independently selected packages may receive different preview numbers. An ignored artifacts/releases/<id>/release.json records the mode, commits, created tags, the delivery check and completed pushes. TagPushState distinguishes NotRequested, Pending, Confirmed and Unknown. A client failure after an attempted push does not prove the server rejected it; inspect remote refs before any recovery. Failures retain owned changes/tags.

## Review and validation

`test/scripts/integration/lib/ReleaseTags.Tests.ps1` exercises metadata-driven discovery, real disposable commits, annotated tags, pushes to a private local bare repository, local and remote collisions, NoCommit, NoPush and no-write preview, delivery-branch refusals for commits and unmerged tags, PushTag batch validation and deferred delivery, and the batch outputs `Get-QuietReleasePlan.ps1 -ReadBatch` writes for the workflow. It runs the library in process and the `New-QuietPreviewTag.ps1` operator in a child pwsh, against the built Core module. No public Gallery publication is a test. Import declares functions only and performs no business action.

`test/scripts/unit/lib/ReleaseTags.Tests.ps1` covers every export offline, with an in-memory Git double and doubled target discovery. It checks numeric preview ordering (seeded), the counter overflow, annotated batch validation (missing, lightweight, two-revision and mismatching batch tags), the delivery guard and its argument validation, the WhatIf, atomic and failed tag pushes, the selection conflicts, and every orchestration outcome: a commit on a work branch, a refusal on the delivery branch or detached HEAD, a dirty checkout, a no-write preview, a commit that does not advance HEAD, a manifest changed after planning, batch tagging with an atomic push, NoPush, an unmerged revision, a checkout changed before tagging and an unknown push outcome.

Fixed defect: on Windows the receipt was written with the CRLF line endings that ConvertTo-Json emits. It is now normalized to LF, as the repository encoding rule requires.

Mutation review:
- `Push-QuietReleaseTags` used to set `TagPushState` to `Unknown` on a failed push and then discard the result. It now attaches the result to the exception as `Data['ReleaseTagPush']`, so the caller sees the `Unknown` state. The never-observable intermediate `Pending` assignment was removed.
- After tag creation, `Invoke-QuietModuleRelease` compared the set's revision with HEAD. That comparison could never fail, because `Assert-QuietReleaseTagSet` already rejects any created tag whose commit differs from the revision recorded in its batch (`ReleaseTagBatchMismatch`). Only the set check remains.
- Both manifest reads (planning and the pre-write recheck) go through the private `Read-QuietReleaseManifest`, a strict UTF-8 reader with exception fallbacks. Malformed bytes throw instead of turning into replacement characters.

The `ReleaseTagDelivery` mutation target covers these functions. The unit tests use a strict Git double that rejects any unexpected argument vector, and they capture the ShouldProcess descriptions through a transcript.

## Line endings

Fixed finding: line endings were normalized by replacing CRLF only, so a lone CR survived in LF-only output. They now go through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, which also converts a lone CR and keeps every other character.

<!-- script-contract:begin -->
## Execution contract

Purpose: Computes the next numeric preview from exact package/version tag names, independently of lexical ordering.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 2.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
