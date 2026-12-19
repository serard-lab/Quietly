# RunProfileStore.psm1

<!-- script-source:begin -->
Source file: [`lib/RunProfileStore.psm1`](../../../scripts/lib/RunProfileStore.psm1)
<!-- script-source:end -->

## Purpose

A run profile is a data file named `<Name>.profile.psd1`. It binds a script under `scripts/` to a default set of arguments. `Read-RunProfile` checks the restricted language and requires one hashtable. The declared name must match the file name exactly. Only the lowercase `.ps1` extension is accepted for the target script. See `test/scripts/unit/lib/RunProfileStore.Tests.ps1` for the file and value contracts.

## Usage

Profiles default to `scripts/RunProfiles` and target scripts to `scripts/`.
- `Get-RunProfileDirectory([string] $Directory)` / `Get-RunScriptDirectory([string] $Directory)` — path resolvers.
- `Test-RunProfileName([string] $Name)` — `$true` iff `$Name` matches `^[a-z0-9][a-z0-9-]{0,63}\z` (case-sensitive).
- `Get-RunProfilePath([string] $Name, [string] $Directory)` — Mandatory `$Name`; throws `RunProfileInvalidName` if invalid.
- `Get-RunProfileNames([string] $Directory)` — lists valid profile names found in a directory (empty array if the directory doesn't exist).
- `Test-RunProfileValue($Value)` — `$true` for string/bool/int/long, finite double, or a flat array of those. A nested array is refused: `@(@(x))` reads back flattened, so it cannot round-trip. The private `Test-RunProfileScalar` and `ConvertTo-RunProfileScalarLiteral` check and render one scalar without recursion.
- `Assert-RunProfile($Profile, [string] $ExpectedName)` — validates schema: must be a `[hashtable]`, keys restricted to `SchemaVersion, Name, Description, Script, Parameters`, `SchemaVersion` must equal `1`, `Name` must be a valid profile name (and match `$ExpectedName` if given), `Script` must match `^[A-Za-z0-9][A-Za-z0-9._-]*\.ps1\z`, `Parameters` must be a hashtable with valid parameter names/values.
- `Read-RunProfile([string] $Path)` (Mandatory) — reads text via `RunEncoding`, requires the file name to end in `.profile.psd1`, parses with `[scriptblock]::Create` + `CheckRestrictedLanguage` with empty command and variable lists (no commands; the restricted language itself always permits `$true`, `$false` and `$null`), requires exactly one yielded hashtable value, validates it.
- `ConvertTo-RunProfileLiteral($Value)` / `ConvertTo-RunProfileSource([hashtable] $Profile)` — render a profile back to deterministic, sorted, culture-invariant PowerShell source text.
- `Write-RunProfile([hashtable] $Profile, [string] $Directory, [switch] $Force)` — writes the file, throws `RunProfileExists` unless `-Force`.
- `Merge-RunProfileArguments([hashtable] $Profile, [hashtable] $Arguments)` — caller arguments override profile defaults.
- `Resolve-RunProfileTarget([hashtable] $Profile, [string] $ScriptDirectory)` — throws `RunProfileTargetNotFound` if the declared `Script` doesn't exist under the script directory.
- `Assert-RunTargetParameters([string] $TargetPath, [hashtable] $Parameters)` (Mandatory both) — throws `RunProfileUnknownParameter` if a parameter key isn't declared by the target script.

Example:
```powershell
Import-Module ./scripts/lib/RunProfileStore.psm1 -DisableNameChecking -ErrorAction Stop
$runProfile = Read-RunProfile ./scripts/RunProfiles/coldstart-100.profile.psd1
$parameters = Merge-RunProfileArguments -Profile $runProfile -Arguments @{ Runs = 50 }
$target = Resolve-RunProfileTarget -Profile $runProfile
Assert-RunTargetParameters -TargetPath $target -Parameters $parameters
& $target @parameters
```

Functions that accept profile data use the internal parameter name `runProfile` to avoid
PowerShell's automatic `$PROFILE` variable. The public `-Profile` name remains available as an
alias for existing callers.

## Dependencies

- Imports `RunFormat.psm1` (for `ConvertTo-RunSingleQuoted`) and `RunEncoding.psm1` (for `Read-RunTextFile`/`Write-RunTextFile`), both siblings in `scripts/lib/`.
- Uses `[scriptblock]::Create` + `CheckRestrictedLanguage` (a .NET/PowerShell API, not an external tool) as its sole security boundary for untrusted profile content.
- `Assert-RunTargetParameters` calls `Get-Command -Name $TargetPath -CommandType ExternalScript`, which requires the target `.ps1` to be loadable/parseable by PowerShell itself.
- Filesystem-only; no network, no git, no native process.

## Side effects

- `Write-RunProfile` creates the profile directory if missing and writes/overwrites a `.profile.psd1` file (guarded by `-Force` unless the file doesn't already exist).
- All other exported functions are read-only / pure.

## Findings

- FIXED: `ConvertTo-RunProfileLiteral $null` called `.GetType()` on null while composing its error, so it failed with a generic null-method error instead of the coded `RunProfileUnsupportedValue`. It now reports `RunProfileUnsupportedValue: null`, which `test/scripts/unit/lib/RunProfileStore.Tests.ps1` asserts.
- Files that yield no values or several values fail with `RunProfileMalformed`. The reader rejects command execution and undeclared variables before evaluating the data.
- Integer parameters support `[int]` (`[int32]`) and `[long]`. Finite doubles use the invariant culture and retain enough digits to recover their original value.
- CONVENTION: `Get-RunProfileNames` (lines 69-84) does `[IO.Path]::GetFileName($file).Substring(0, ...)` twice per iteration instead of computing it once into a local — a minor duplication, not a bug.
- DESIGN: `Assert-RunTargetParameters` (lines 242-256) resolves `Get-Command -CommandType ExternalScript` every call; for a profile-running loop over many profiles this re-parses the target script's `param()` block repeatedly with no caching, though this is unlikely to matter at the scale this tooling runs at (dozens of profiles, not thousands).
- Encoding/line-ending discipline is correctly delegated to `RunEncoding.psm1` throughout (`Read-RunProfile` via `Read-RunTextFile`, `Write-RunProfile` via `Write-RunTextFile`), consistent with repo convention.
- Testability: `test/scripts/unit/lib/RunProfileStore.Tests.ps1` imports the module directly, and `test/scripts/integration/entrypoints/RunProfileEntryPoints.Tests.ps1` drives `New-RunProfile.ps1` and `Invoke-RunProfile.ps1`. PSMutant mutates the module against those tests (`test/scripts/psmutant.config.json`).

- Mutation: `RunProfileStore` is a PSMutant module of `test/scripts/psmutant.config.json`. The equivalents of the former engine do not carry over to PSMutant's mutants: an equivalent that PSMutant reports is declared there with its proof. The tests require the detail of every `RunProfileNotDataOnly` error and reject null parameter values. Fixed defect: validation and rendering used to recurse into every array item. A scalar that reached the array branch enumerated itself without end, and the 13 mutants that did so ran until the mutation deadline instead of failing. Arrays now hold scalars only. The two former null-guard equivalents disappeared with the guard. The former explicit `'true','false','null'` variable list was removed: `CheckRestrictedLanguage` always allows those three variables, so the list could not change any outcome.

## Verdict

Solid, deliberately defensive design (restricted-language parsing is the right call for a file format that must never execute); no rework needed, and the only worthwhile improvement is enriching `RunProfileUnsupportedValue`/`RunProfileInvalidParameterName` error messages with the actual offending type/value for faster diagnosis.

<!-- script-contract:begin -->
## Execution contract

Purpose: Standard for run profiles: named, data-only PowerShell files that bind a script to a set of default arguments.

Boundary: **Library**. Preview API: **Unclassified**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
