# BinaryHeaders.psm1

<!-- script-source:begin -->
Source file: [`lib/BinaryHeaders.psm1`](../../../scripts/lib/BinaryHeaders.psm1)
<!-- script-source:end -->

## Purpose and usage

Exports `Get-QuietPeMachine -Path <file>` and `Get-QuietElfHeader -Path <file>`. The first
reads the PE machine field; the second reads a bounded ELF64 little-endian header and returns
its `Machine` and whether a `PT_INTERP` segment requests an interpreter (`HasInterpreter`).
Neither loads or executes the subject. SourceIdentity re-exports the PE reader for
compatibility; RuntimeTargets imports both for managed-assembly and apphost checks and keeps
re-exporting `Get-QuietElfHeader` for its existing consumers. The diagnostic container probe
imports this module directly, so it stays free of imports itself.

## Dependencies and effects

Import with `-DisableNameChecking -ErrorAction Stop`. Import defines the function without
business effects. The command uses System.IO binary readers, closes both reader and stream
on every path, and rejects missing MZ/PE signatures and invalid offsets, a non-ELF64 or
big-endian header (`InvalidElf64Header`), and program header tables with entries under 56
bytes, more than 1024 entries or past the end of the file (`InvalidElfProgramHeaders`). It does not import
the product, start a native process, access the network or change files.

## Validation and limits

[`unit/lib/BinaryHeaders.Tests.ps1`](../../../test/scripts/unit/lib/BinaryHeaders.Tests.ps1)
covers both readers with synthetic PE and ELF headers, each malformed byte of the ELF
identification and the program header bounds; the `BinaryHeaders` mutation target requires
`Break = 100`. The Tooling layout regression exercises the publication validator with a synthetic x64 PE
header. A valid machine field establishes header architecture only; it proves neither binary
authenticity nor runtime compatibility. Runtime and integrity qualification remain separate.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reads the actual PE machine field without loading or executing a managed assembly or native apphost.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
