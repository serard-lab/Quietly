<!-- markdownlint-disable MD033 -->
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="icons/Quietly-midnight.svg" />
    <source media="(prefers-color-scheme: light)" srcset="icons/Quietly.svg" />
    <img src="icons/Quietly.svg" alt="Quietly logo" width="150px" />
  </picture>
</p>
<!-- markdownlint-enable MD033 -->

# Quietly

**Run command-line tools from PowerShell and get structured results instead of text to parse.**

Put `quiet` in front of a native command. Quietly (pronounced "Quietly") streams the command's output, extracts the data you need and tells you whether the run and its analysis are complete. Your scripts, pipelines and AI agents work with objects or with size-limited JSON and YAML.

```powershell
$result = quiet -AsObject git status
$result.Outcome        # Success
$result.Completeness   # Source: True, Analysis: True
$result.Data.Branch    # main
$result.Data.Counts    # Unstaged, Staged, Untracked, Conflicted...
```

[Install](#how-to-install) · [Quick start](#quick-start) · [AI agents](#ai-agents) · [For enterprises](#for-enterprises) · [Documentation](docs/README.md)

> **Preview, under heavy development.** APIs and companion coverage may change. Test Quietly on your own commands and platforms before you depend on it.

## Why Quietly

| You are | What you get |
| --- | --- |
| **A developer** | Named fields instead of regular expressions over console text, a live view of a command with `-Watch`, and the option to analyze recorded output again without rerunning the command. |
| **A development team** | One result format across scripts and CI, parsers shared as PowerShell modules, and a clear failure when output is cut short or only partly analyzed. |
| **An enterprise** | MIT-licensed code that runs on your machines, measurements kept in a local database that you can turn off, and documented security and qualification limits. |

If a tool already returns the JSON you need and you only have to read it once, call it directly. Quietly helps when you also need streaming, completeness checks, bounded output or a parser that several people reuse.

## How to install

Quietly is not yet available on PowerShell Gallery. For now, build it from source.

### From a source checkout

You need:

- PowerShell 7.7 or later on Windows or Linux, x64 or ARM64. [Platform details](docs/README-PSGallery.md#runtime-requirements-and-supported-platforms)
- Git and the [.NET SDK pinned in `global.json`](global.json). [SDK setup](docs/README-dotnet-and-global-dot-json.md)
- The tools you want to run through Quietly, installed separately.

```powershell
git clone https://github.com/FrenchExDev2/Quietly.git
Set-Location Quietly
./scripts/Initialize-Workspace.ps1 -Restore
./scripts/Build-Workspace.ps1
```

Then open a new PowerShell session at the repository root and import the built modules. `Quietly` is the core module, and `Quietly.Git` adds the Git commands.

```powershell
Import-Module ./src/Core/src/Quietly/Quietly.psd1 -ErrorAction Stop
Import-Module ./src/Git/src/Quietly.Git/Quietly.Git.psd1 -ErrorAction Stop
```

## Quick start

### Use a supported command

Run this in a Git working tree. `OnFailure` runs its block if the command failed, the output was incomplete or the analysis did not finish.

```powershell
$status = quiet -AsObject git status
[void]$status.OnFailure({ throw 'git status failed or its result is incomplete.' })

$status.Data.Branch
$status.Data.Counts | Select-Object Staged, Unstaged, Untracked
```

Output, in a repository with one staged, one unstaged and one untracked file:

```text
main

Staged Unstaged Untracked
------ -------- ---------
     1        1         1
```

### Share a result

To pass a result to another program or an agent, choose the fields with `-Projection` and set a size limit. `Out-QuietResult` formats the result without running Git again.

```powershell
$status = quiet -AsObject -Projection {
    param($data, $budget)
    [ordered]@{
        Branch    = $data.Branch
        Staged    = $data.Counts.Staged
        Unstaged  = $data.Counts.Unstaged
        Untracked = $data.Counts.Untracked
    }
} git status

Out-QuietResult $status -AsYaml -MaxOutputBytes 4096
```

Output, in the same repository. `InvocationId` changes on every run.

```yaml
SchemaVersion: 1
Outcome: Success
InvocationId: "106bd3787c544325ad5befc9d0e03c72"
Context: null
ExitCode: null
RequestedExitCode: null
Data: {Branch: main, Staged: 1, Unstaged: 1, Untracked: 1}
Completeness: {Source: true, Analysis: true}
Error: []
Truncation: {Applied: false, Omitted: 0, OmittedExact: true}
```

### Use any other command

Tell Quietly what to keep. `-StdOut` reads each line as it arrives, and `-Complete` builds the result. Quietly options go before the command name.

```powershell
$result = quiet -AsObject -RecordDelimiter "`n" -Data @{ Version = $null } `
    -StdOut {
        param($event, $runtime)
        $runtime.Data.Version = $event.Text.Trim()
    } -Complete {
        param($runtime)
        [pscustomobject]@{ SdkVersion = $runtime.Data.Version }
    } dotnet --version

$result.OnFailure({ throw 'Could not read the .NET SDK version.' }).Data
```

Output, with the SDK version installed on your machine:

```text
SdkVersion
----------
11.0.100
```

[Streaming, callbacks and results](docs/README-streaming.md)

### Choose between `-Complete` and `-Projection`

`-Complete` builds the result. `-Projection` chooses which part of it to share.

| | `-Complete` | `-Projection` |
| --- | --- | --- |
| **Purpose** | Turn what the callbacks read into `$result.Data` | Select the fields written to JSON or YAML |
| **Runs** | Once, when the command ends | Each time the result is formatted as JSON or YAML |
| **Receives** | `$runtime`, including your `$runtime.Data` | `$data`, the finished result, and `$budget`, the size limits |
| **Changes `$result.Data`** | Yes | No, the full result stays available locally |
| **Without a companion** | You write it, usually with `-StdOut` | Optional |
| **With a companion** | The companion does this work for you | Optional |

This example uses both, without a companion. `-Complete` keeps the version and folder of each SDK. `-Projection` shares only the versions, so local paths stay out of the YAML.

```powershell
$sdks = quiet -AsObject -RecordDelimiter "`n" -Data @{ Items = [Collections.Generic.List[object]]::new() } `
    -StdOut {
        param($event, $runtime)
        # A line looks like: 11.0.100 [C:\Program Files\dotnet\sdk]
        $version, $folder = $event.Text.Trim() -split ' ', 2
        $runtime.Data.Items.Add([pscustomobject]@{ Version = $version; Folder = $folder.Trim('[]') })
    } -Complete {
        param($runtime)
        [pscustomobject]@{ Count = $runtime.Data.Items.Count; Sdks = $runtime.Data.Items.ToArray() }
    } -Projection {
        param($data, $budget)
        [ordered]@{ Count = $data.Count; Versions = @($data.Sdks.Version) }
    } dotnet --list-sdks

[void]$sdks.OnFailure({ throw 'Could not list the .NET SDKs.' })
$sdks.Data.Sdks
Out-QuietResult $sdks -AsYaml -MaxOutputBytes 4096
```

Example output. Your versions and folders will differ.

```text
Version  Folder
-------  ------
10.0.405 C:\Program Files\dotnet\sdk
11.0.101 C:\Program Files\dotnet\sdk
```

```yaml
SchemaVersion: 1
Outcome: Success
InvocationId: "947e8f63c6b049f49c287d115056ca78"
Context: null
ExitCode: 0
RequestedExitCode: null
Data:
  Count: 2
  Versions: ["10.0.405", "11.0.101"]
Completeness: {Source: true, Analysis: true}
Error: []
Truncation: {Applied: false, Omitted: 0, OmittedExact: true}
```

> **With a companion, use `-Projection` and leave out `-Complete`.** Passing `-Complete`, `-StdOut` or another analysis callback replaces the companion's parser. For example, `quiet -Complete { ... } git status` receives no branch or counts unless you also read the output yourself.

### Put it together: lint files as you change them

This script checks `git status` every second and lints each PowerShell file you change. It combines three features:

- **`-Watch 1s`** runs the command again one second after the previous run ends.
- **`-Listeners { param($event, $runtime) ... }`** reacts to events. The Git companion sends one `GitStatusEntry` event per changed file, and the listener runs the linter on that file.
- **`$runtime.Emit(type, data)`** sends your own events. Here, each line from the linter becomes a `LintFinding` event, and `-CollectEvents` keeps them in the result.

Install the linter once with `Install-PSResource PSScriptAnalyzer`. Save the script as `watch-lint.ps1` and run it from the root of your repository, in a session where the `Quietly` and `Quietly.Git` modules are imported.

```powershell
# The linter runs in its own process and writes one JSON line per finding.
$linter = @'
$ErrorActionPreference = 'Stop'
Invoke-ScriptAnalyzer -Path $args[0] | ForEach-Object {
    [ordered]@{ Line = $_.Line; Rule = $_.RuleName } | ConvertTo-Json -Compress
}
'@

# Remember each version already checked, so an unchanged file is not linted again.
$checked = @{}

quiet -Watch 1s -AsObject -Listeners {
    param($event, $runtime)
    if ($event.Type -eq 'GitStatusSummary' -and $event.Data.Mode -eq 'HotPaths') {
        Write-Warning 'More than 20 changes: Git status is summarized, files are not linted.'
    }
    if ($event.Type -ne 'GitStatusEntry') { return }

    $path = $event.Data.Entry.Path
    if ($path -notlike '*.ps1' -or !(Test-Path -LiteralPath $path -PathType Leaf)) { return }

    $version = (Get-FileHash -LiteralPath $path).Hash
    if ($checked[$path] -eq $version) { return }

    $lint = quiet -AsObject -CollectEvents -RecordDelimiter "`n" -StdOut {
        param($event, $runtime)
        $runtime.Emit('LintFinding', ($event.Text | ConvertFrom-Json))
    } -FilePath pwsh -ArgumentList @('-NoProfile', '-CommandWithArgs', $linter, $path)
    [void]$lint.OnFailure({ throw "The linter failed on $path." })

    $checked[$path] = $version
    Write-Host "$path - $($lint.Events.Count) finding(s)"
    foreach ($finding in $lint.Events) {
        Write-Host "  line $($finding.Data.Line): $($finding.Data.Rule)"
    }
} git status --untracked-files=all | ForEach-Object {
    [void]$_.OnFailure({ throw 'git status or the linter failed.' })
}
```

Output, when `build.ps1` starts with two problems, is then fixed, and `tools/deploy.ps1` is added:

```text
build.ps1 - 2 finding(s)
  line 2: PSAvoidUsingCmdletAliases
  line 1: PSUseDeclaredVarsMoreThanAssignments
build.ps1 - 0 finding(s)
tools/deploy.ps1 - 1 finding(s)
  line 1: PSAvoidUsingWriteHost
```

Press Ctrl+C to stop. The script also stops with an error if Git or the linter fails, so a broken linter is never mistaken for clean code. Above 20 changed files, the Git companion summarizes the changes instead of listing each file, and the script warns you that it is not linting.

To use another linter, change the command and the `-StdOut` block that reads its output. [Events and listeners](docs/README-streaming.md#callback-pitfalls) · [Watch options](src/Core/src/Quietly/README.md#watch-a-command)

### Go further

- **Watch a command:** `quiet -Watch 1s git status` refreshes a live view until you press Ctrl+C. [Watch options](src/Core/src/Quietly/README.md#watch-a-command)
- **Record now, analyze later:** `-SaveRecall` stores the raw output on disk so you can run a new parser on it, even in another session. [Recall](docs/README-recall.md)
- **Measure the reduction:** `Get-QuietlyGain` compares the size of the original output with what was delivered. [Measurements](docs/README-measurements.md)

<a name="example-a-companion-module-git-under-development"></a>

## Companion modules

A companion module teaches Quietly to understand one tool, so nobody has to write that parser again.

| Module | Covers | Limits |
| --- | --- | --- |
| [Quietly.Git](src/Git/src/Quietly.Git/README.md) | 58 Git commands, including `status`, `log` and `diff`. [Command reference](docs/README-git-command-reference.md) | Git 2.40 to 2.56. Qualification varies by command, version and platform. |
| [Quietly.Vagrant](src/Vagrant/src/Quietly.Vagrant/README.md) | `vagrant up` and `vagrant provision`, with a live dashboard per machine | Vagrant 2.3 and 2.4. Provider qualification is partial. |

Teams can package parsers for their own tools the same way. `New-QuietModule` creates the starting point. [Create a companion](docs/README-modules.md#write-your-own-module)

## AI agents

Agents often receive far more console text than they need. With Quietly they get the selected data, within a size limit you set, and can see when a result is incomplete.

From the root of the project your agent works on, add the instructions for Codex (`-Agents`), Claude Code (`-Claude`) or both. Preview the changes first.

```powershell
Add-QuietAgentInstruction -Path . -Agents -Claude -WhatIf
Add-QuietAgentInstruction -Path . -Agents -Claude
```

The command writes only the instruction files it lists and keeps your existing text. It installs no hook and changes no agent setting. [Agent setup](docs/README-agents.md)

## For enterprises

| Question | Answer |
| --- | --- |
| What is stored? | Metadata and counters, in a local SQLite database. Command output, business data and delivered text are excluded. [Measurements and privacy](docs/README-measurements.md) |
| Can we turn that off? | Yes. Set `telemetry.enabled: false` in the YAML configuration. [Configuration](docs/README-configuration.md) |
| When is raw output kept? | Only when a caller asks for it with Recall. Saved recordings contain the original output, including any secrets in it, and do not expire automatically. [Recall](docs/README-recall.md) |
| Are bundled components checked? | Yes. Their versions, hashes and licenses are locked, and integrity is verified before the engine starts. [Integrity details](docs/README-privacy-and-integrity-internals.md) |
| What has been tested? | Each report covers a specific revision, scenario and environment. A supported platform is not a guarantee for every command. [Tests and qualification](docs/README-qualification.md) |
| How are vulnerabilities handled? | Report them privately through GitHub. Fixes go to the latest release only. [Security policy](SECURITY.md) |

Quietly runs commands with the permissions of the person or service that calls it. It is not a sandbox.

To evaluate it, start with one read-only command that your team already parses, compare the results on your own platforms, then decide whether to extend it to CI or agents.

## Documentation and contributing

- [Documentation index](docs/README.md): guides, module references, CI and audits
- [Core reference](src/Core/src/Quietly/README.md): options, results, hosting and limits
- [Development guide](docs/README-development.md): build, test and contribute

## License

[MIT](src/Core/src/Quietly/LICENSE)

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
