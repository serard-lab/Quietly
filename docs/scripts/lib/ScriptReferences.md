# ScriptReferences.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptReferences.psm1`](../../../scripts/lib/ScriptReferences.psm1)
<!-- script-source:end -->

## Purpose

Finds the script files that a script or a test names, so a change selects the tests and the mutation modules it reaches. Used by [ScriptsImpact.psm1](ScriptsImpact.md), and by [ScriptMutationConfig.psm1](ScriptMutationConfig.md) for its link-skipping tree walk.

## Usage

```powershell
Import-Module ./scripts/lib/ScriptReferences.psm1 -DisableNameChecking
Get-QuietScriptTreeFiles ./test/scripts/support
$cache = [Collections.Generic.Dictionary[string,string[]]]::new()
Get-QuietScriptReferences -ScriptsRoot ./scripts -Path ./scripts/lib/RunLog.psm1 -ReferenceCache $cache
```

| Function | Behavior |
| --- | --- |
| `Get-QuietScriptTreeFiles` | Every file under a directory, as full paths, without following links. Nothing for a missing directory. |
| `Get-QuietScriptReferences` | The script files one file names, as full paths. It finds each `<name>.psm1` or `<name>.ps1` that ends a quoted literal, with or without a path before it, and each `Import-QuietTestLibrary` name. Each name is resolved under `lib/`, then at the scripts root; a name found in both places returns both. With `-ReferenceCache`, each file is read once per computation. |

## Dependencies

PowerShell and .NET only.

## Side effects

None. It reads files and writes nothing.

## Critical findings review

- `scripts/lib/ScriptReferences.psm1:47`: the scan is textual. A dependency whose name is built at run time is not seen, and its change would not select the tests. Scripts therefore import each other by literal file name.
- `scripts/lib/ScriptReferences.psm1:43`: the cache holds results only while no file changes. A caller shares it within one computation, never across.
- `scripts/lib/ScriptReferences.psm1:18`: links are skipped, so a linked directory under the tests is never walked.
- Test-coverage gap: none known. `test/scripts/unit/lib/ScriptReferences.Tests.ps1` covers nested and linked directories, the quoted forms and `Import-QuietTestLibrary`, a name under `lib/` and at the root, and the shared cache, an empty result included.

## Verdict

Keep. It is the shared, tested core of the impact selection.

<!-- script-contract:begin -->
## Execution contract

Purpose: Lists the files under a directory, skipping links; nothing when it does not exist.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
