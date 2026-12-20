# GitHubCi.psm1

<!-- script-source:begin -->
Source file: [`lib/GitHubCi.psm1`](../../../scripts/lib/GitHubCi.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/GitHubCi.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/GitHubCi.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Get-GitHubCiLinuxMatrix','Get-GitHubCiExecutionMatrix','Assert-GitHubCiLinuxResults','Assert-GitHubCiImagePreparationContext','Get-GitHubCiWindowsMatrix'
```


## Purpose and usage

Pure policy helpers shared by Linux matrix selection, aggregate gates and companion tests. imported declares functions; no product import, native process, network or publication occurs.

| Function | Contract |
| --- | --- |
| Get-GitHubCiWindowsMatrix | Four locked GA rows by default; explicit Preview opt-in requires a newer published host on both architectures and adds two rows. Returns the corresponding eight/ten-report requirement. |
| Get-GitHubCiLinuxMatrix | The four native Linux targets as a GitHub matrix: `platform` (debian or alpine), `rid` and reviewed `runner`, in a fixed order. The only place that names them: workflows and the execution matrix read it. |
| Get-GitHubCiExecutionMatrix | Exactly four unique Linux targets, correct native runners and verified immutable source-owned GHCR references. Available compatible images use job containers; misses use Docker fallback. Alpine ARM64 always uses fallback. |
| Assert-GitHubCiLinuxResults | Selection must succeed and every selected path must succeed. Only an unselected path may be skipped. |
| Assert-GitHubCiImagePreparationContext | images_only is accepted exclusively for workflow_dispatch on upstream refs/heads/develop; normal qualification retains existing event contexts. |

`Assert-GitHubCiImagePreparationContext` retains the `-Event` parameter name used by the workflow. Its implementation uses a separate variable name to avoid PowerShell's automatic `$Event` variable.

```mermaid
flowchart LR
    I[Four validated native targets] --> M[Disjoint container and fallback matrices]
    M --> RUN[Execute selected jobs]
    RUN --> A[Aggregate selected paths only]
    A --> G[Qualification gate]
    W[Cache-only request] --> C[Validate repository, ref and event]
    C --> P[Image producers only]
```

Every job container sets DOTNET_ROOT to `/usr/share/dotnet`, the SDK root: each image runs a self-contained PowerShell. Alpine ARM64 checkout/upload actions stay on Ubuntu while tests run in the real musl guest. Cache-only mode has no qualified revision receipt or publication eligibility for modules.

## Critical review and verdict

`scripts/lib/GitHubCi.psm1:1` centralizes policy without transport effects. Tests enumerate cache combinations, shuffled/invalid targets, references and terminal states, use targeted policy mutants, and cover 96 image-preparation contexts. This validates orchestration decisions, not hosted ARM execution or cache-transfer speed. See [Linux routing](../../ci/execution-model.md#linux-selection).

The Windows host matrix has a 64-case seeded property over shuffled lock order and the preview opt-in. `test/scripts/integration/workflows/CiHostMatrix.Tests.ps1` checks it against the reviewed `build/powershell-hosts.lock.json` and the `ci.yml` wiring: `run_preview` defaults to false, the planned matrix and report count are consumed, and the qualification gate needs the Windows, Linux and performance jobs.



<!-- script-contract:begin -->
## Execution contract

Purpose: Names the four native Linux targets once: container platform, runtime identifier and hosted runner.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
