# TextLines.psm1

<!-- script-source:begin -->
Source file: [`lib/TextLines.psm1`](../../../scripts/lib/TextLines.psm1)
<!-- script-source:end -->

## Purpose and usage

The repository's single line-ending rule for the text that scripts generate, rewrite or record (receipts, JSON, Markdown, manifests, licenses, pull request bodies). Every library and entry point that writes LF text calls it instead of repeating its own `Replace` chain.

| Export | Contract |
| --- | --- |
| `ConvertTo-QuietLfText` | Returns `-Text` with each CRLF pair and each lone CR replaced by one LF. Every other character, including form feed, vertical tab, NEL (U+0085) and the Unicode line and paragraph separators (U+2028, U+2029), is kept. A null input returns an empty string. The result is idempotent. |

```powershell
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
$json = (ConvertTo-QuietLfText ($receipt | ConvertTo-Json -Depth 8)) + "`n"
```

## Dependencies and side effects

None: no import, no file or process access.

## Critical review and verdict

- Fixed finding: about thirty call sites in `scripts/lib` and in entry points normalized line endings themselves. Most of them replaced only CRLF (``.Replace("`r`n","`n")``), so a lone CR, as written by classic Mac tools or a truncated CRLF, survived into files the repository requires to be LF-only. Others used `String.ReplaceLineEndings("`n")`, which also rewrites form feeds, NEL and U+2028/U+2029 and could alter license or Markdown content. All of them now call this function.
- `ConvertTo-Json` escapes CR and the Unicode separators inside strings, so for JSON both rules give the same result; the shared function keeps one behavior for every kind of text.
- `RunEncoding.psm1` keeps its own `ConvertTo-RunLf`, with the same rule, because the run-profile helpers are self-contained.

Verdict: fit for purpose.

## Tests

- [`unit/lib/TextLines.Tests.ps1`](../../../test/scripts/unit/lib/TextLines.Tests.ps1): tabulated CRLF, lone CR, CR CR LF, LF CR, LF-only, empty and null inputs; preserved form feed, NEL, vertical tab and Unicode separators; a seeded property (300 cases over an alphabet of every line-break-like character) checking that no CR remains, that the other characters keep their order, that each line break becomes exactly one LF, and idempotence.
- Mutation target `TextLines`, `Break` 100.

<!-- script-contract:begin -->
## Execution contract

Purpose: Normalizes CRLF and lone CR line endings to LF, leaving every other character unchanged.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
