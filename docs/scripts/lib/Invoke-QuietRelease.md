# Invoke-QuietRelease.psm1

<!-- script-source:begin -->
Source file: [`lib/Invoke-QuietRelease.psm1`](../../../scripts/lib/Invoke-QuietRelease.psm1)
<!-- script-source:end -->

Implements [Invoke-QuietRelease.ps1](../Invoke-QuietRelease.md). It also implements [New-QuietRelease.ps1](../New-QuietRelease.md). Exports `Invoke-QuietScriptInvokeQuietRelease` and `Invoke-QuietScriptNewQuietRelease`. Imported without name checking; import defines the command without running the operation.

## Purpose and usage

Wires [ReleaseFlow](ReleaseFlow.md) to the checkout's real tools and asks for one confirmation covering the whole flow:

- Git: an exact-argument callback bound to the shared [ReleaseGit](ReleaseGit.md) runner (label `release-flow`, failure code `ReleaseFlowGitFailed`), with bounded metadata (50 000 lines, 4 MiB, first value at most 4 KiB). A native failure is reported without retry.
- Commit: [`Add-QuietReleaseCommitPaths`](ReleaseGit.md) refuses any changed path other than the selected manifests and stages them, then `Commit-Workspace.ps1 -NoAll` runs.
- Branch push: accepts only `release/*` branches and delegates to `Push-Workspace.ps1`, which also posts the RAC-PR-001 checkpoint comment once the pull request exists.
- GitHub: `Invoke-QuietPullRequestTool` (60-second timeout, 256 KiB of metadata) for `gh pr list/create/view/merge`.

The repository is resolved from the remote URL (`github.com` HTTPS or SSH forms only). The local Core/Git modules must be the checkout's own; another loaded copy fails with `ReleaseFlowUnexpectedModulePath`. Core is imported into the global scope before Git, also under `-WhatIf`, because Git's handler registration resolves Core commands there.

`Invoke-QuietScriptNewQuietRelease` translates one version and one preview choice into that request, always with `LowerMinimum`, and asks for the single confirmation itself. Under `-WhatIf` it shows the text of that confirmation, then the flow previews its own plan.

Fixed defect: `pwsh -File scripts/Invoke-QuietRelease.ps1 -WhatIf` failed with `ManagedEngineAlreadyLoaded`. `-File` gives the preference to the global scope, where the loading modules read it, and only the function scope was reset. The import block now resets and restores both.

```mermaid
sequenceDiagram
    autonumber
    actor Operator
    participant Facade as Invoke-QuietRelease
    participant Git as Local Git
    participant Origin as origin
    participant GitHub as GitHub PR and CI
    participant Tags as release-tags.yml
    Operator->>Facade: -Module Core,Git -Version 0.3.0 -NextPreview -Merge
    Facade->>Operator: one confirmation for the whole plan
    Facade->>Origin: fetch develop (no tags)
    Facade->>Git: switch -c release/... FETCH_HEAD
    Facade->>Git: edit manifests and Commit-Workspace -NoAll
    Facade->>Origin: Push-Workspace release/... only
    Facade->>GitHub: gh pr create --base develop
    loop every PollSeconds until TimeoutMinutes
        Facade->>GitHub: gh pr view state, head, checks
        alt required check red, PR closed or head replaced
            GitHub-->>Facade: Fail, receipt keeps the failure, original branch restored
        else check green and -Merge
            Facade->>GitHub: gh pr merge --merge --match-head-commit
        else pending or no -Merge
            GitHub-->>Facade: Wait in one-second slices
        end
    end
    GitHub-->>Facade: MERGED with merge commit
    Facade->>Origin: fetch develop, require the merge commit on it
    Facade->>Git: switch --detach merge commit, create annotated tags
    Facade->>Origin: push --atomic release tags only
    Origin->>Tags: tag push starts release qualification
    Facade->>Git: switch back to the original branch
    opt Ctrl+C, failure or timeout
        Facade-->>Operator: Interrupted or failed receipt and the -Resume command
    end
```

## Dependencies and effects

Effects are those of the flow: one `release/*` branch locally and on the remote, one commit, one pull request, at most one merge request, the release tags, and ignored receipts under `artifacts/releases/<id>/`. Credentials are neither read from `.env` nor changed. WhatIf skips confirmation and delegates to the flow's local-only provisional plan.

## Review and validation

The facade wiring is covered by the workspace contracts (thin entry point, ShouldProcess, documentation). Its behavior is tested through ReleaseFlow with injected callbacks against an owned repository and a scripted GitHub double. The real `gh` integration is checked by operator use, not by the offline suite.

`test/scripts/unit/lib/Invoke-QuietRelease.Tests.ps1` covers the facade itself, using doubles for `quiet`, `Get-Module`/`Import-Module`, `Invoke-QuietReleaseFlow` and `Invoke-QuietPullRequestTool`:

- Core is always reimported globally and Git only when absent; a module from another checkout or a mismatched import is refused; module registration happens under `-WhatIf` and the preview preferences are restored.
- The checkout must be its repository root: a trailing separator is trimmed, the case comparison is platform-specific, and a relative path resolves against the current location.
- The preview messages for start and resume, and the confirmed call without its own preview or confirmation.
- Only the start options that were actually supplied are forwarded, including an explicit null preview; parameter validation is covered too.
- The Git adapter keeps the first non-empty line as its value, counts UTF-8 bytes, enforces the 4096-character value, 50000-line and 4 MiB bounds, and fails without retry on every failure signal.
- The GitHub adapter forwarding, and the refusals of the commit and push adapters.
- The request, refusals and preview of `Invoke-QuietScriptNewQuietRelease`, and the global preview preference during the imports.

The command adapters resolve the library's nested helpers only while the command runs, so the tests invoke them from inside the flow double. The commit and push adapters are tested up to the entry points that they start: doubles of `Commit-Workspace.ps1` and `Push-Workspace.ps1` record the exact request, and the real scripts are only started with arguments that they refuse. No test commits or pushes. The library is a PSMutant target.

<!-- script-contract:begin -->
## Execution contract

Purpose: Releases modules end to end: version commit on a release/* branch, pull request, required CI, merge commit, then tags.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 2.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/lib/Invoke-QuietRelease.psm1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
