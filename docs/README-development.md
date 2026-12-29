# Development

Automation entry points use `Verb-Noun` names and contain no functions. Put functions in `scripts/lib/*.psm1`, import with `-DisableNameChecking -ErrorAction Stop` and compose paths with `System.IO.Path`. Document the entry point and its library separately. Data profiles use `.profile.psd1`. `Test-ScriptLayout.ps1` enforces these rules through the shared local, commit and CI registry; see [the automation contract](README-automation-contracts.md).

[Back to the Quietly overview](../README.md) · [Local tests and reports](README-qualification-local.md) · [Hosted qualification](README-qualification-github.md) · [Repository and distribution](README-distribution.md)

Prepare a new machine with the [development workstation guide](README-development-workstation.md):
PowerShell bootstrap, the exact .NET SDK, Git, VS Code Stable/Insiders, Podman, wrkflw and native/diagnostic tools
on Windows, Debian, Ubuntu, Alpine and Fedora. Its host-aware installer also offers read-only checks.

The local workflow is **checkout → verify sources → build → fresh PowerShell session → import local manifests → execute → inspect YAML**. The source projects retain their internal directory and manifest names.

[Internal sources and external dependency locks](README-source-identity.md) explains the Git
and execution-evidence boundary. Use `Commit-Workspace.ps1` for a checked checkpoint and
`Invoke-WorkspaceCi.ps1` for an explicitly selected test run; neither operation implies the other.

## Check out, build and run Core

Use PowerShell Core 7.7+, Git and the exact .NET SDK pinned in `global.json`. Build before importing the local modules. Close sessions that already loaded this checkout's assemblies before rebuilding.

**1. Check out and build.**

The commands start in a parent directory of your choice and clone the whole monorepo into `$HOME/src/Quietly`. For an existing checkout, set `$checkout` to its root and skip the clone. Git performs this initial bootstrap before local `quiet` is available; the build script uses the engine-independent process helper.

```powershell
$checkout = Join-Path $HOME 'src/Quietly'
New-Item -ItemType Directory -Path (Split-Path $checkout -Parent) -Force | Out-Null
git clone --branch develop https://github.com/serard-lab/Quietly.git $checkout
if ($LASTEXITCODE -ne 0) { throw 'CheckoutFailed' }
Set-Location $checkout
./scripts/Initialize-Workspace.ps1 -Restore
./scripts/Build-Workspace.ps1
```

All paths are relative to the monorepo root. `Initialize-Workspace.ps1` validates projects discovered from their manifests; `-Restore` also restores and verifies pinned external Core resources. Git identifies committed internal sources, while build/test artifacts retain actual source and binary identities. Internal edits require no committed source-lock refresh. A successful build creates the compiled engine and companion binaries; it does not publish or install a Gallery package.

**2. Import and run in a fresh session.**

**Open a new PowerShell Core 7.7+ session with its normal profile**, then paste the following block. Reassigning `$checkout` makes the new session independent of variables from the build session.

```powershell
$checkout = Join-Path $HOME 'src/Quietly'
Set-Location $checkout
Import-Module ./src/Core/src/Quietly/Quietly.psd1 -ErrorAction Stop
Get-Alias quiet

$r = quiet -AsObject -C sdk-version -WorkingDirectory (Get-Location).Path `
    -RecordDelimiter "`n" -Data @{ Version = $null; Records = 0 } `
    -OnOutput {
        param($event, $runtime)
        if ($event.Stream -eq 'stdout') {
            $runtime.Data.Version = $event.Text.Trim()
            $runtime.Data.Records++
        }
    } `
    -OnComplete {
        param($runtime)
        if ($runtime.Data.Records -ne 1) { throw 'ExpectedOneSdkVersion' }
        [pscustomobject]@{ SdkVersion = $runtime.Data.Version }
    } `
    dotnet --version
[void]$r.OnFailure({ throw 'IncompleteSdkVersion' })
Out-QuietResult $r -AsYaml -MaxItems 5 -MaxOutputBytes 4096
```

YAML excerpt; invocation IDs and other envelope metadata are omitted. The version shown is the SDK selected in this checkout. `-OnOutput` reads one native record; `-OnComplete` creates `{ SdkVersion }`. `-AsObject` keeps that result local, and `Out-QuietResult -AsYaml` formats the same result without executing `dotnet` again.

```yaml
Outcome: Success
Context: sdk-version
Data: {SdkVersion: "11.0.100"}
Completeness: {Source: true, Analysis: true}
```

The source manifest above loads the local Core project. The [Gallery installation guide](README-PSGallery.md) uses `Quietly` for both `Install-PSResource` and `Import-Module`.

## Run the Git companion

After the shared build, open a fresh session and follow the [Git quick start](../src/Git/src/Quietly.Git/README.md#quick-start). It imports both local manifests, defines the repository explicitly and shows the handler's YAML projection.

## Rebuild and validate

A built module needs no SDK to import or run. Source builds need the pinned SDK and the bundled native resources; import does not compile or install dependencies. Keep `engine.hosting` at `Auto` unless a specific host is being qualified. Imports of rebuilt assemblies require a new PowerShell process.

From the checkout root, use `./scripts/Invoke-WorkspaceCi.ps1 -Suite Core -SkipBuild` for a Core development check, `-Suite Git` for the Git companion, `-Suite Vagrant` for Vagrant, or `-Suite All` for all discovered companions. See [local tests and reports](README-qualification-local.md) for suite scopes, monitoring and saved reports, and [hosted qualification](README-qualification-github.md) for GitHub triggers, environments and evidence.

If bundled Linux PTY bridges must be regenerated, read the help for [Build-PtyBridge.ps1](../scripts/Build-PtyBridge.ps1): it requires an existing pinned Zig compiler or the explicit `-DownloadCompiler` option. Normal builds verify existing bridges and do not silently install a compiler.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
