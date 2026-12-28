# EnvFile.psm1

<!-- script-source:begin -->
Source file: [`lib/EnvFile.psm1`](../../../scripts/lib/EnvFile.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/EnvFile.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/EnvFile.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Read-QuietEnvText','ConvertFrom-QuietEnvLiteral','Get-QuietEnvValue','Set-QuietEnvValue'
```


Function-only library for bounded dotenv access. It does not source a shell file, expand variables,
evaluate commands, change process environment variables or enumerate unrelated values.

- `Get-QuietEnvValue -Path $path -Key KEY` returns null when the file/key is absent, and an empty
  string for an explicitly empty assignment. Keys are case-sensitive; duplicates fail.
- `Set-QuietEnvValue -Path $path -Key KEY -Value $value [-WhatIf] [-Confirm]` creates or atomically
  replaces one assignment as `KEY="value"`. It preserves unrelated lines/comments and consolidates
  duplicate assignments for that key. Output contains path/key/change metadata, never the value.

The reader accepts unquoted, single-quoted and double-quoted single-line values, optional `export`,
and trailing comments. Double quotes recognize escaped backslash and quote only; other backslashes
remain literal. `$variables` and `$(commands)` remain data. A one-MiB strict UTF-8 limit bounds input
and output; writes use UTF-8 without a BOM and LF. Multiline/NUL writes, invalid identifiers, malformed
quotes and oversized data fail. Writes reject any link at the target path (file or directory
symbolic link, or junction) with `EnvFileWriteLinkRejected`, clean their temporary file, and use
atomic replacement. A private `Get-QuietEnvEncoding` supplies the one strict UTF-8 encoding without
BOM used for reads, the size check and writes. Existing unrelated values are not printed. `-WhatIf` creates no file/directory.

Use [Update-EnvFile.psm1](../Update-EnvFile.md) for command-line access and
[Initialize-CiEnvironment.ps1](../Initialize-CiEnvironment.md) for deterministic Local/GitHub presets.
[`unit/lib/EnvFile.Tests.ps1`](../../../test/scripts/unit/lib/EnvFile.Tests.ps1) covers reading, decoding,
writing and previews, plus a seeded Unicode round-trip property (idempotent, other lines and secrets
untouched and unexposed), literal read examples, malformed assignments, CR/NUL rejection, duplicate repair and
BOM/CRLF normalization that WhatIf leaves untouched. On Windows a junction exercises the link
rejection without the privilege a file symbolic link requires. PSMutant mutates
`EnvFile.psm1` against those tests and requires 100 % (`test/scripts/psmutant.config.json`).
[`integration/entrypoints/EnvFileEntryPoints.Tests.ps1`](../../../test/scripts/integration/entrypoints/EnvFileEntryPoints.Tests.ps1)
runs `Initialize-CiEnvironment.ps1` (both presets: preview, write, idempotence) and `Update-EnvFile.ps1` in a
child process. These moved from the Tooling companion's dotenv campaign. Container runtime availability and
precedence live in `test/scripts/unit/lib/Common.Tests.ps1`.

## Line endings

Line endings are normalized through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, instead of a local copy of the same CRLF and lone-CR replacement.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reads at most one MiB of strict UTF-8 dotenv text without evaluating its contents.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
