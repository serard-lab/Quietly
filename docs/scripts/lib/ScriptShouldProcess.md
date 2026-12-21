# ScriptShouldProcess.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptShouldProcess.psm1`](../../../scripts/lib/ScriptShouldProcess.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/ScriptShouldProcess.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/ScriptShouldProcess.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Get-QuietScriptShouldProcess','Test-QuietScriptShouldProcessPolicy'
```


## Purpose and usage

Read-only AST/policy library. Get-QuietScriptShouldProcess -Path <file> classifies standard ShouldProcess support, a function-only/empty library, a Pester test container or an unclassified entry point. Test-QuietScriptShouldProcessPolicy -WorkspaceRoot <root> checks new PowerShell scripts against build/script-shouldprocess.json.

### Test containers

The private `Get-QuietScriptPipelineElements` exposes the parser's pipeline elements. Only a single command qualifies as a declaration. Block names and the thin wrapper's target name must match exactly. PowerShell attribute and guard syntax may vary in case. The path scan preserves literal backslashes in Linux filenames when checking policy entries.

A `*.Tests.ps1` file is classified `TestContainer` when it has no param block and every top-level statement is a single `BeforeAll`, `AfterAll`, `BeforeDiscovery` or `Describe` command. Pester runs these blocks itself, so the file performs no effect when it is dot-sourced or discovered. `Test-QuietScriptShouldProcessPolicy` accepts this classification only for paths under `test/scripts/` and counts them in `TestContainers`. Anywhere else, or with any other top-level statement, the file stays an executable script that needs ShouldProcess.

Library modules may register a literal compatibility alias as module API setup. The policy also
accepts `Set-Alias ... -WhatIf:$false`, which keeps that in-memory registration available when a
module is imported under an ambient `-WhatIf` preference. The anchored alias and sibling-import
patterns already require the named command as the statement's only command, and only an actual
`$PSCmdlet.ShouldProcess(...)` invocation at the top level of a script (or of a thin wrapper's
target function) counts as a guard: a bare member access or an invocation inside a script block
does not. The policy walk drains its pending directory stack through `TryPop` over
`DirectoryInfo` enumerations and rejects linked directories exactly like linked files.

## Dependencies and side effects

Uses the host PowerShell parser, searched through [AstSearch.psm1](AstSearch.md), and UTF-8 JSON policy. Scans .ps1/.psm1 sources without executing them, excluding generated .git/bin/obj/lib/artifacts/.profilers/.cache/.vs trees and rejecting links. Authored scripts/lib sources are included, unlike generated lib outputs; a dedicated unsafe-module regression checks that boundary. In a Git checkout (a `.git` entry at the root) it also skips every file and directory that Git ignores, listed once with `git ls-files --others --ignored --exclude-standard --directory` through `Ci.Process.psm1`, so scratch scripts under `.claude_tmp/` never block a check; an untracked script that is not ignored is still checked, because a commit would add it. The repository is passed as `--git-dir` and `--work-tree`, so a `.git` that is not a repository never resolves to an enclosing one. Every listed line is an ignored path, so a failed or partial listing only checks more. A tree without `.git`, such as an exported index snapshot, is walked whole. No other native command, no build, network or file mutation.

## Critical review

- scripts/lib/ScriptShouldProcess.psm1:52 requires CmdletBinding(SupportsShouldProcess) and an actual top-level $PSCmdlet.ShouldProcess invocation. A custom WhatIf switch or attribute without a guard is rejected.
- A thin entry point is exactly a literal `Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/<Module>.psm1')) -DisableNameChecking -ErrorAction Stop` followed by `Invoke-QuietScript<Name> @PSBoundParameters`, whose target in that module declares SupportsShouldProcess and invokes `$PSCmdlet.ShouldProcess`. It may first set `$ErrorActionPreference='Stop'`, and nothing else, so that a parameter the target rejects fails the process instead of returning exit code 0. A `dynamicparam` block is not a statement and does not count. Like the call, the import is the only command of its statement: an import piped to another command is refused.
- scripts/lib/ScriptShouldProcess.psm1:151 applies the frozen pre-rule inventory separately: legacy files are reported as unqualified, never implicitly claimed safe. Function-only libraries delegate effects to public entry points.
- A new read-only entry point needs a meaningful policy justification and exact SHA-256. Changing its code invalidates that exception until reviewed. The gate cannot infer all external effects or prove that a guard dominates every mutation; runtime WhatIf regressions remain required.
- `test/scripts/unit/lib/ScriptShouldProcess.Tests.ps1` covers guarded scripts, thin wrappers, malformed contracts, stale exceptions and unguarded library modules; PSMutant judges it. `Commit-Workspace.Tests.ps1` refuses an unguarded script staged for commit.

## Verdict

Enforces the standard preview API for new executable scripts, with explicit legacy scope and reviewed read-only exceptions.

## .NET tooling review

The RAC-PS-003 placement guard at scripts/lib/ScriptShouldProcess.psm1:148 rejects every scripts/**/*.psm1 outside scripts/lib before consulting the frozen legacy inventory. Declarative module initialization is limited to function definitions, strict mode, exports, literal Set-Alias declarations and an exact sibling-module import; executable initializer statements remain unclassified. The .NET Layout suite independently generates accepted/rejected initializer corpora and removes the placement guard in a targeted mutant. AST classification is not execution qualification.

<!-- script-contract:begin -->
## Execution contract

Purpose: Classifies a PowerShell file without executing it; mutation previews require the standard API and a guard.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 2.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

Read-only property projections use script blocks so metadata remains available during WhatIf; mutating operations retain their existing operation guards.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
