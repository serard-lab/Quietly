# Update-Packages.psm1

<!-- script-source:begin -->
Source file: [`lib/Update-Packages.psm1`](../../../scripts/lib/Update-Packages.psm1)
<!-- script-source:end -->

Implements [Update-Packages.ps1](../Update-Packages.md). Exports only "Invoke-QuietScriptUpdatePackages". Imported without name checking; import defines the command without running the operation.

## Purpose

Keeps `Directory.Packages.props` (NuGet Central Package Management) current without proposing a
version that a target framework cannot restore. The repository now pins each package once, but a
multi-target workspace can pin a package per framework with a `Condition`, for example:

```xml
<PackageVersion Include="System.Management.Automation" Version="7.7.1" Condition="'$(TargetFramework)' == 'net11.0'" />
<PackageVersion Include="System.Management.Automation" Version="7.8.0" Condition="'$(TargetFramework)' == 'net12.0'" />
```

If System.Management.Automation 7.8.0 shipped only `net12.0` assets, moving such a `net11.0` pin to 7.8.0
would fail restore with NU1202. The module therefore reasons per **package x target framework**: one row
per pin and framework, and a proposal only when the newer version has assets for that framework.

## Usage

```powershell
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$WorkspaceRoot = <parent of scripts/>,
    [string]$PropsPath = '',                 # <WorkspaceRoot>/Directory.Packages.props
    [switch]$Apply,
    [switch]$IncludePrerelease,
    [ValidateRange(1, 32)][int]$ParallelMax = 4,
    [switch]$NoRestore
)
```

- **No switch:** prints the table, lists the proposals and asks which ones to write (`1,3`, `all`,
  `none`; empty means all).
- **`-WhatIf`:** runs the whole analysis (MSBuild and nuget.org), selects every proposal, prints each
  one as `What if: Id [tfm] current -> latest` and writes nothing. It never prompts, so it works in CI.
- **`-Apply`:** selects every proposal without prompting, writes, then runs the restore check.
- **`-IncludePrerelease`:** also considers pre-release versions. A pin that is already a pre-release
  always considers them.
- **`-NoRestore`:** skips the restore check after writing.
- **`-ParallelMax`:** bounds concurrent MSBuild evaluations and nuget.org requests.

Example output (`-WhatIf`, for the conditional pins above):

```powershell
  Version  Status              Package [tfm]
  ───────  ──────────────────  ──────────────────────────────────────────
  0.57.2   ✓                   Spectre.Console [net11.0]
  0.57.2   ✓                   Spectre.Console [net12.0]
  7.7.1    ✓ (7.8.0: net12.0)  System.Management.Automation [net11.0]
  7.8.0    ✓                   System.Management.Automation [net12.0]
```

The gray note says that a newer version exists, but only for the listed frameworks.

## How it resolves

1. **Inventory (MSBuild).** It lists every tracked `*.csproj` (`git ls-files`, falling back to a scan
   that never enters `.claude_tmp`, `.tmp`, `.dotnet`, `.git`, `artifacts`, `bin` or `obj` inside the checkout, whatever
   the case of the name, and follows no directory link; a checkout that itself lies
   under such a directory, as a CI run directory does, is still scanned). It then evaluates each project once per
   target framework:

   ```powershell
   dotnet msbuild <proj> -nologo -getItem:PackageVersion -getItem:PackageReference -getProperty:TargetFramework -p:TargetFramework=<tfm>
   ```

   Each `Condition` resolves exactly as restore resolves it. Only `PackageVersion` items whose
   `DefiningProjectFullPath` is `PropsPath` are kept. `dotnet` comes from the repository-local SDK
   listed in `global.json` `sdk.paths` when it exists, else from `PATH` (CI with `setup-dotnet`).
2. **Rows.** Each `<PackageVersion>` element is matched to the evaluated pins by `Id` and `Version`.
   It gets one row per framework that references it. If nothing references it, every framework where
   it is defined gets a row, marked `(unreferenced)`.
3. **Versions.** One `v3-flatcontainer/{id}/index.json` request per distinct id. Pre-release labels follow SemVer 2 precedence: dot-separated identifiers, numeric ones compared as numbers (`preview.10` is newer than `preview.9`).
4. **Frameworks of a candidate.** The module reads `registration5-gz-semver2/{id}/{version}.json`,
   then its `catalogEntry` leaf. The frameworks come from the `lib/<tfm>/`, `ref/<tfm>/` and
   `runtimes/*/lib/<tfm>/` paths in `packageEntries`. When there are none, it uses
   `dependencyGroups[].targetFramework`. Results are cached per id/version. The newest candidate of
   every element is prefetched in parallel.
5. **Compatibility.**
   - `netX.Y` and `netcoreappX.Y` are compatible with a target of the same or a later version.
   - A platform-specific framework (`net11.0-windows`) needs the same platform on the target.
   - `netstandard*` is compatible.
   - .NET Framework (`net4*`) is not.
   - A package with no recognized framework (tools, analyzers, content only) is treated as compatible.
     The restore check stays authoritative.
6. **Latest per row.** It walks the newer versions in descending SemVer order and stops at the first
   compatible one.
7. **Proposal per element.** It takes the lowest `Latest` across the element's rows, so a pin shared
   by several frameworks stays restorable for all of them. The proposal exists only if that version is
   newer than the current pin.

## Statuses

| Status | Meaning |
| --- | --- |
| `✓` | The pin is the newest compatible version (a gray note may name newer versions for other frameworks). |
| `↑ x.y.z` | `x.y.z` is newer and compatible with that framework. |
| `ambiguous` | Two elements share `Id` and `Version` under different conditions; they cannot be told apart from the evaluation, so nothing is proposed. |
| `no tfm` | No evaluated framework defines this pin (its condition matches none of them). |
| `fetch error` | nuget.org version list unavailable after three attempts. |
| `lookup error` | Catalog leaf unavailable for a candidate. |
| `not literal` | The `Version` attribute is a range or an MSBuild property (`$(...)`); it is neither compared nor rewritten. |

Projects that fail evaluation are listed as `eval error <project>: <message>` after the table.

## Effects

- **Report:** reads the props file and the `.csproj` files, runs MSBuild evaluations (no build, no
  restore) and calls `api.nuget.org`. When `GITHUB_STEP_SUMMARY` is set, it appends the same table
  to the job summary in Markdown.
- **Write (behind `ShouldProcess`):**
  - only the `Version` attribute of the targeted elements changes. An element is targeted only when
    its `Include`, current `Version` and `Condition` all match, whatever the attribute order. Comments
    are skipped.
  - the UTF-8 BOM is preserved when the file had one.
  - it throws `PackageVersionRewriteMismatch` if the number of rewritten elements differs from the
    selection.
- **Restore check:** runs `dotnet restore` on every project that references an updated pin (this
  writes their `obj/` assets).
  - On any failure, it writes the original file back, prints the NU codes (for example NU1202) and
    throws `PackageRestoreFailed`.
  - `-NoRestore` skips the check.

## Findings

- **Rollback leaves the obj/ assets behind.** A failed restore check rewrites the props file, but the `obj/project.assets.json` files of the projects that did restore keep the rejected versions until the next restore. Harmless for the file in git; a local build right after a rollback without a restore can see the stale assets.
- **The compatibility rules are an approximation of NuGet's.** `Test-QuietTfmCompatible` does not model fallbacks such as `portable-*` frameworks or `native`. It errs toward "compatible", and the restore check catches the rest. Packages with only `build/` or `analyzers/` content are always "compatible".
- **Ambiguity by `Id` + `Version`.** Two elements with the same id and version under different conditions cannot be distinguished from MSBuild's output and are reported as `ambiguous` rather than guessed.
- **Only double-quoted attributes are read.** An element written with single-quoted attributes is ignored (neither reported nor rewritten).
- **Candidate lookups are sequential after the prefetch.** Only the newest candidate of each element is fetched in parallel; walking older candidates for an incompatible framework issues one catalog request per version.
- **Synchronous file I/O.** The props file is small, so there is no practical impact, but it is inconsistent with the async convention, like `Sync-Credits.psm1`.
- **Network trust.** Only `api.nuget.org` is contacted, over HTTPS, and responses are parsed as JSON. No secret is read or sent. Private feeds from `nuget.config` are not consulted, so a package published only there shows `fetch error`.

### Fixed

- The framework cache was a generic `Dictionary`, which PowerShell copies when it binds it to the `[hashtable]` cache parameters: every prefetched and looked-up result was discarded and each candidate was fetched again. The cache is now a hashtable shared by the whole run, and duplicate id/version pairs are prefetched once.
- Pre-release labels were compared as one string, so `preview.9` ranked above `preview.10`. They now follow SemVer 2 identifier precedence.
- A `Version` that is a range or an MSBuild property made `Compare-QuietSemVer` throw during the prefetch and aborted the whole run. Such elements now get the `not literal` status.
- `<PackageVersion` and its `Version` attribute were matched case-sensitively, while MSBuild names are case-insensitive: a lowercase element was skipped, and an upper-case `VERSION` attribute was counted as rewritten without changing. Both now match case-insensitively (`PackageVersionOverride` stays excluded).
- A restore check that could not run at all (missing `dotnet`) left the props file updated; it now writes the original back and throws `PackageRestoreFailed`.
- Relative `-WorkspaceRoot` and `-PropsPath` now resolve against the PowerShell location, not the process directory.
- Every package id now has a version entry even if its parallel lookup produced no result, so such an id reads as `fetch error` instead of failing on a missing key. The framework cache key is built by one helper (`Get-QuietPackageTfmKey`) for lookup and storage.
- An element is proposed only from rows that were all checked: a row that could not be checked keeps its `Latest` at the current version or unset, which vetoes the element.
- A failed version lookup no longer sleeps after its third and last attempt.
- The job summary converts the platform directory separator to `/` instead of a hard-coded `\`, so a Linux file name containing a backslash is no longer rewritten.
- **Incomplete reports failed silently.** A run with `eval error`, `fetch error`, `lookup error`, `not literal`, `no tfm` or `ambiguous` rows still printed "All packages are up to date" and returned normally, so a dispatched `-WhatIf` job stayed green while some rows were never checked. Such a run now prints the table and errors, writes an `Incomplete check: N row(s) could not be checked and E project evaluation(s) failed` line to the job summary instead of "up to date", then throws `PackageCheckIncomplete` before any selection, so nothing is written and the job fails.
- The interactive `none` answer no longer has its own exit: it selects nothing and ends through the shared `No updates selected.` exit.
- Element parsing is shared by the inventory and the rewrite (`Read-QuietPackageVersionElement`), and parallel work goes through one runner (`Invoke-QuietPackageParallel`) that copies a self-contained module function into each runspace. Each runspace runs the text of `Invoke-QuietPackageParallelItem`, which unit tests also call in process.

### Tests

`test/scripts/unit/lib/Update-Packages.Tests.ps1` covers every function: framework parsing and compatibility tables, SemVer precedence with a seeded total-order property, literal versions, element parsing and targeted rewrites, catalog and flat-container reads with retries (a module-scoped `Invoke-RestMethod` double, never the network), the parallel runner, MSBuild evaluation through a fake `dotnet` script, tool discovery through fake `git`/`dotnet` scripts, and the whole command: exact console table and colors, statuses, prerelease rules, the lowest compatible proposal across frameworks, job summary, interactive selection, `-WhatIf`, `-Apply` with BOM preservation, restore failures and rollback. Parallel work runs sequentially through a mock of `Invoke-QuietPackageParallel`. Mutation target: `PackageUpdates`.

## Verdict

Fit for purpose: it resolves CPM conditions the way restore does and never proposes a version a framework cannot use. Heuristic gaps are caught by the restore check, with rollback. A run in which any row or project could not be checked fails with `PackageCheckIncomplete` and writes nothing.
<!-- script-contract:begin -->
## Execution contract

Purpose: Parses a NuGet or MSBuild target framework moniker into a family, a version and an optional platform.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
