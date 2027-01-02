# New-QuietCompanion.psm1

<!-- script-source:begin -->
Source file: [`lib/New-QuietCompanion.psm1`](../../../scripts/lib/New-QuietCompanion.psm1)
<!-- script-source:end -->

`Invoke-QuietScriptNewQuietCompanion` implements [New-QuietCompanion.ps1](../New-QuietCompanion.md). Importing the library loads only workspace helpers. The `scripts/` directory holding the branch, credits and metadata entry scripts comes from the private helper `Get-QuietCompanionScriptRoot`; tests redefine it to run fixture scripts and restore it.

Get-QuietCompanionScaffoldPlan validates the inputs and lists the branch and exact destination paths without writing.

With `-NoExecutable` the plan carries no executable, and the product manifest is rendered without `Binary`, with a description and READMEs that name no native tool. An executable given with it fails with `CompanionExecutableOptionsConflict` before any effect.

With `-NoGitBranch` the generator reads the current branch through `quiet git status` and accepts any branch that `Resolve-QuietWorkBranchName` accepts. A delivery branch, a `release/*` branch, a kind written in another case, a detached or unborn checkout and an incomplete status all fail with `CompanionActiveBranchRequired`.

The private `Get-NewCompanionEncoding` creates a strict UTF-8 encoding on demand. Invalid catalogue or license bytes stop generation. Scaffold files use LF and have no byte order mark.

The generator validates the requested group and credits, delegates branch creation to the workspace branch script and stages the package, test package, catalogue, solutions and credits. It uses the existing project, catalogue, solution and workflow readers to validate the staged result. The checksum-pinned YAML parser must already be prepared by the checkout's resource tooling.

The generated manifests and PowerShell sources require the `Major.Minor` of the `StableVersion` of `build/powershell-hosts.lock.json`, read through [PowerShellStrictness](PowerShellStrictness.md), and the sources set strict mode first, so a new companion passes [Test-PowerShellStrictness.ps1](../Test-PowerShellStrictness.md).

The new `companions` entry in `build/companions.yaml` includes its source and test directories. The generator also refreshes the GitHub PR checklist with the options declared for that companion.

Installation checks each destination and replaces files from temporary siblings. If installation fails, it restores the previous shared file bytes and removes the files and empty directories it created. The result reports the chosen branch, executable, parser variant and affected paths.

## Line endings

Fixed finding: line endings were normalized by replacing CRLF only, so a lone CR survived in LF-only output. They now go through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, which also converts a lone CR and keeps every other character.

<!-- script-contract:begin -->
## Execution contract

Purpose: Creates strict UTF-8 for reading source files and writing scaffold files without a byte order mark.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
