<!-- markdownlint-disable MD033 -->
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="icons/Quietly-pillars-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="icons/Quietly-pillars-light.webp" />
    <img src="icons/Quietly-pillars-light.webp" alt="Quietly turns CLI output into structured data and real-time events. Less noise for AI. More control for developers." />
  </picture>
</p>
<!-- markdownlint-enable MD033 -->

# Quietly

**10,000 tests. 3 failures.** The first failure appears 15 seconds into the run.

You can start investigating it while the suite is still running. When the run ends, your AI agent can review the three failures without reading 9,997 passing results.

**Quietly** is an open-source PowerShell module built on .NET. The `quiet` command reads stdout and stderr as your CLI runs. PowerShell callbacks turn that stream into **structured data and real-time events** without changing the CLI.

[Install](#how-to-install) · [Try the 10,000-test example](#try-the-10000-test-example) · [Quick start](#quick-start) · [Documentation](docs/README.md)

**Preview** · PowerShell 7.7+ · Windows and Linux · [MIT license](#license)

| Who uses Quietly? | What can they do with one test run? |
| --- | --- |
| [Developers](#for-developers) | Inspect expected and actual values in PowerShell as soon as a test fails. |
| [Teams](#for-teams) | Share one parser across local scripts, CI jobs and [AI agents](#ai-agents). |
| [Enterprises](#for-enterprises) | Control which fields leave the process, limit response sizes and measure usage across workflows. |

## Why Quietly

You can package callbacks for a particular CLI in a reusable PowerShell module called a *companion*. A test runner illustrates how the three pillars work together.

### 1. Token Efficiency

Let code count the passes and extract each failure. An agent reviewing the run could receive just the totals and three rows of evidence.

**10,000 tests · 9,997 passed · 3 failed**

| Failed test | Expected | Actual | Location |
| --- | --- | --- | --- |
| `RejectExpiredSession` | HTTP 401 | HTTP 200 | `SessionTests.cs:42` |
| `ApplyDiscount` | USD 90 | USD 100 | `CheckoutTests.cs:78` |
| `RemoveLastItem` | 0 items | 1 item | `CartTests.cs:31` |

Omitting the 9,997 passing records leaves more room in the agent's context for the code behind `SessionTests.cs:42`. **Why did the server accept an expired session?**

### 2. Structured Output

Parse each failure into an object with `Test`, `Expected`, `Actual` and `Location` fields. A developer can inspect those objects in PowerShell, CI can group them by test name, and an agent can receive a size-limited JSON or YAML view of the same result.

Quietly reports the command outcome and whether it read and analyzed all the output. Your companion can also compare the number of results with the 10,000 tests the runner planned.

### 3. Event-Driven Automation

As soon as the runner reports `RejectExpiredSession`, the companion can emit a `TestFailed` event from its output callback.

```powershell
$runtime.Emit('TestFailed', $failure)
```

One listener can update a dashboard. Another can queue an investigation for an agent. Both can act 15 seconds into the run, while the other tests continue.

Pass these callbacks to `-Listeners`. Events are transient by default. Add `-CollectEvents` to inspect them later in `$result.Events`. The local collection has no automatic size limit, so the example below emits only failures. [How listeners work](docs/README-streaming.md#callback-pitfalls)

### Try the 10,000-test example

This simulation uses [Quietly Core](#how-to-install) and Node.js. Node.js only generates sample output. It emits 10,000 records without the 15-second delay. **No test framework, companion or LLM is required.**

<!-- markdownlint-disable MD033 -->
<details>
<summary>Run the PowerShell example and inspect the three failures</summary>

```powershell
$runner = @'
const failures = new Map([
  [42,   "FAIL|RejectExpiredSession|HTTP 401|HTTP 200|SessionTests.cs:42"],
  [310,  "FAIL|ApplyDiscount|USD 90|USD 100|CheckoutTests.cs:78"],
  [8050, "FAIL|RemoveLastItem|0 items|1 item|CartTests.cs:31"]
]);
for (let i = 1; i <= 10000; i++) console.log(failures.get(i) ?? "PASS");
'@

$result = quiet -AsObject -UI:$false -CollectEvents -RecordDelimiter "`n" `
    -Data @{ Passed = 0 } -OnStdOut {
        param($line, $runtime)
        $text = $line.Text.TrimEnd()
        if ($text -ceq 'PASS') {
            $runtime.Data.Passed++
            return
        }
        $fields = $text.Split('|')
        if ($fields.Count -ne 5 -or $fields[0] -cne 'FAIL') {
            throw 'Unexpected test record'
        }
        $failure = [pscustomobject]@{
            Test = $fields[1]
            Expected = $fields[2]
            Actual = $fields[3]
            Location = $fields[4]
        }
        $runtime.Emit('TestFailed', $failure)
    } -Listeners {
        param($event, $runtime)
        Write-Host "Failed: $($event.Data.Test) at $($event.Data.Location)"
    } -FilePath node -ArgumentList @('-e', $runner)

[void]$result.OnFailure({ throw 'Could not read the full test stream.' })
if ($result.Data.Passed + $result.Events.Count -ne 10000) {
    throw 'Expected 10,000 test results.'
}
"$($result.Data.Passed) passed, $($result.Events.Count) failed"
$result.Events | ForEach-Object { $_.Data } | Format-Table
```

The listener prints each failure as it arrives. At the end, the script prints `9997 passed, 3 failed` and the table above. `OnFailure` checks that the generator and parser completed successfully. The three simulated test failures are separate events that your CI policy can act on.

</details>
<!-- markdownlint-enable MD033 -->

## For developers

How many files are staged, and how many are still untracked? With [Quietly.Git](src/Git/src/Quietly.Git/README.md) loaded, run this in a Git working tree.

```powershell
$status = quiet -AsObject git status
[void]$status.OnFailure({ throw 'Git status failed or was incomplete.' })

$status.Data.Branch
$status.Data.Counts | Select-Object Staged, Unstaged, Untracked
```

For example, on `main` with one staged file and two untracked files, you get the following result.

```text
main

Staged Unstaged Untracked
------ -------- ---------
     1        0         2
```

`OnFailure` runs the block if the command fails, Quietly reports an error, or the output or analysis is incomplete.

## How to install

Build Quietly from source for this preview. The API and companion coverage may change.

### From a source checkout

Use PowerShell 7.7 or later on [Windows or Linux, x64 or ARM64](docs/README-PSGallery.md#runtime-requirements-and-supported-platforms). Install Git, the [.NET SDK pinned in `global.json`](global.json) and the CLI tools you want to use. [SDK setup](docs/README-dotnet-and-global-dot-json.md)

```powershell
git clone https://github.com/serard-lab/Quietly.git
Set-Location Quietly
./scripts/Initialize-Workspace.ps1 -Restore
./scripts/Build-Workspace.ps1
```

Then open a new PowerShell session at the repository root and import the built modules. `Quietly` is the core module, and `Quietly.Git` adds the Git commands.

```powershell
Import-Module ./src/Core/src/Quietly/Quietly.psd1 -DisableNameChecking -ErrorAction Stop
Import-Module ./src/Git/src/Quietly.Git/Quietly.Git.psd1 -DisableNameChecking -ErrorAction Stop
```

## Quick start

### React to a Git event and share the result

Run `git status` once. A listener reports how many files are staged. A projection selects just the branch and counts to share with another program.

```powershell
$status = quiet -AsObject -Listeners {
    param($event, $runtime)
    if ($event.Type -eq 'GitStatusSummary') {
        Write-Host "Staged files: $($event.Data.Counts.Staged)"
    }
} -Projection {
    param($data, $budget)
    [ordered]@{
        Branch    = $data.Branch
        Staged    = $data.Counts.Staged
        Unstaged  = $data.Counts.Unstaged
        Untracked = $data.Counts.Untracked
    }
} git status

[void]$status.OnFailure({ throw 'Git status failed or was incomplete.' })
Out-QuietResult $status -AsYaml -MaxOutputBytes 4096
```

`Out-QuietResult` formats the existing result without running Git again. Use `-AsJson` for JSON. The full object stays available locally in `$status.Data`.

In this excerpt, `Completeness` shows that Quietly read and analyzed all the output. `Truncation` tells the recipient whether the size limits left anything out.

```yaml
Outcome: Success
Data: {Branch: main, Staged: 1, Unstaged: 0, Untracked: 2}
Completeness: {Source: true, Analysis: true}
Truncation: {Applied: false, Omitted: 0, OmittedExact: true}
```

### Work with another CLI

For a tool without a companion, supply your own callbacks. Here `-OnStdOut` reads each line and `-OnComplete` builds a PowerShell object. Put Quietly options before the executable.

```powershell
$result = quiet -AsObject -RecordDelimiter "`n" -Data @{ Version = $null } `
    -OnStdOut {
        param($event, $runtime)
        $runtime.Data.Version = $event.Text.Trim()
    } -OnComplete {
        param($runtime)
        [pscustomobject]@{ SdkVersion = $runtime.Data.Version }
    } dotnet --version

$result.OnFailure({ throw 'Could not read the .NET SDK version.' }).Data
```

To share only selected fields, add `-Projection`. With a companion, keep its parser by omitting `-OnStdOut`, `-OnComplete` and other analysis callbacks. [Streaming, callbacks and results](docs/README-streaming.md)

<!-- markdownlint-disable MD033 -->
<details>
<summary>Example · Keep SDK paths local and share only versions</summary>

`-OnComplete` builds `$sdks.Data` once. `-Projection` runs each time you format the result as JSON or YAML. The local object keeps the SDK installation paths.

```powershell
$sdks = quiet -AsObject -RecordDelimiter "`n" -Data @{ Items = [Collections.Generic.List[object]]::new() } `
    -OnStdOut {
        param($event, $runtime)
        # A line looks like: 11.0.100 [C:\Program Files\dotnet\sdk]
        $version, $folder = $event.Text.Trim() -split ' ', 2
        $runtime.Data.Items.Add([pscustomobject]@{ Version = $version; Folder = $folder.Trim('[]') })
    } -OnComplete {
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

Here is an example of the local records and an excerpt of the shared YAML.

```text
Version  Folder
-------  ------
10.0.405 C:\Program Files\dotnet\sdk
11.0.101 C:\Program Files\dotnet\sdk
```

```yaml
Data:
  Count: 2
  Versions: ["10.0.405", "11.0.101"]
Completeness: {Source: true, Analysis: true}
Error: []
Truncation: {Applied: false, Omitted: 0, OmittedExact: true}
```

</details>
<!-- markdownlint-enable MD033 -->

## For teams

Put the parser in a PowerShell module and test it against the CLI versions your team uses. Developers, CI jobs and AI agents can all call the same handler. When a tool changes its output, update the parser in one place.

<a name="example-a-companion-module-git-under-development"></a>

### Companion modules

| Companion | What you can do | Coverage |
| --- | --- | --- |
| [Quietly.Git](src/Git/src/Quietly.Git/README.md) | Read status, inspect history and compare changes. [Command reference](docs/README-git-command-reference.md) | Git 2.40–2.56. Qualification varies by command, version and platform. |
| [Quietly.Vagrant](src/Vagrant/src/Quietly.Vagrant/README.md) | Follow `vagrant up` and `vagrant provision` with events and a dashboard per machine. | Vagrant 2.3 and 2.4. Provider qualification is partial. |

Use [`New-QuietModule`](docs/README-modules.md#write-your-own-module) to start your own companion. A team building the test runner example could agree on the fields of `TestFailed` and let each consumer decide how to respond.

### Automate a code review task

Run `quiet -Timer 1s git status` to refresh the working tree every second until you press Ctrl+C, or `quiet -Watch . -WatchSkip .git/ git status` to refresh it only when a file changes. A listener can also react to individual changes, for example by linting a PowerShell file after you edit it.

<!-- markdownlint-disable MD033 -->
<details>
<summary>Example · Lint changed PowerShell files and collect findings</summary>

This example combines three features.

- `-Timer 1s` runs Git again one second after the previous run ends.
- `-Listeners` receives `GitStatusEntry` events for listed files. The listener checks the file hash before starting the linter.
- `$runtime.Emit(...)` turns each line from the linter into a `LintFinding` event. `-CollectEvents` keeps those findings in the linter result.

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

quiet -Timer 1s -AsObject -Listeners {
    param($event, $runtime)
    if ($event.Type -eq 'GitStatusSummary' -and $event.Data.Mode -eq 'HotPaths') {
        Write-Warning 'More than 20 changes: Git status is summarized, files are not linted.'
    }
    if ($event.Type -ne 'GitStatusEntry') { return }

    $path = $event.Data.Entry.Path
    if ($path -notlike '*.ps1' -or !(Test-Path -LiteralPath $path -PathType Leaf)) { return }

    $version = (Get-FileHash -LiteralPath $path).Hash
    if ($checked[$path] -eq $version) { return }

    $lint = quiet -AsObject -CollectEvents -RecordDelimiter "`n" -OnStdOut {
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

Example output after fixing two problems in `build.ps1` and adding `tools/deploy.ps1`.

```text
build.ps1 - 2 finding(s)
  line 2: PSAvoidUsingCmdletAliases
  line 1: PSUseDeclaredVarsMoreThanAssignments
build.ps1 - 0 finding(s)
tools/deploy.ps1 - 1 finding(s)
  line 1: PSAvoidUsingWriteHost
```

Press Ctrl+C to stop. The script also stops with an error if Git or the linter fails, so a broken linter is never mistaken for clean code. Above 20 changed files, Git status switches to a summary. The script warns that linting may be incomplete.

To use another linter, change the command and the `-OnStdOut` block that reads its output. [Events and listeners](docs/README-streaming.md#callback-pitfalls) · [Watch options](src/Core/src/Quietly/README.md#watch-a-command)

</details>
<!-- markdownlint-enable MD033 -->

## AI agents

Give Codex or Claude Code a specific question to answer. For example, “Which tests failed, what did they expect, and was the run complete?” Keep the comparison logic in the handler and use `-Projection` and `-MaxOutputBytes` to bound the response.

From the root of the project your agent works on, preview the instruction files for Codex (`-Agents`), Claude Code (`-Claude`) or both. Run the second command to apply the changes.

```powershell
Add-QuietAgentInstruction -Path . -Agents -Claude -WhatIf
Add-QuietAgentInstruction -Path . -Agents -Claude
```

The command writes only the instruction files it lists and keeps your existing text. It installs no hook and changes no agent setting. [Agent setup](docs/README-agents.md)

## For enterprises

Start with one read-only command that several teams already parse. Compare the old and new results on the same inputs, including failures and interrupted runs. Check each target platform before rolling the handler out to CI.

### FinOps and total cost of ownership (TCO)

Use [`Get-QuietlyGain`](docs/README-measurements.md) to compare native output bytes with delivered bytes. Quietly can count tokens in the delivered text. To estimate savings, compare actual model usage and pricing across equivalent workloads, then include the cost of maintaining the shared parser. A smaller response alone cannot establish a lower bill.

### Data handling and operational limits

Quietly runs with the caller's permissions. It provides no sandbox.

| Question | Answer |
| --- | --- |
| What does telemetry store? | A local SQLite database holds metadata and counters. It excludes command output, business data and delivered text. Set `telemetry.enabled: false` to disable measurement writes. [Configuration](docs/README-configuration.md) |
| Can we replay a failure? | Opt in to [Recall](docs/README-recall.md) to analyze output again without rerunning the command. `-SaveRecall` writes raw output to disk. Recordings can contain secrets and have no automatic expiry. |
| How are dependencies checked? | Quietly verifies bundled components against pinned hashes before the engine starts. [Integrity details](docs/README-privacy-and-integrity-internals.md) |
| What has been tested? | Each report identifies the revision, scenarios and environments it covers. [Tests and qualification](docs/README-qualification.md) |
| How do we report a vulnerability? | Report it privately through GitHub. See the [security policy](SECURITY.md) for supported releases. |

## Documentation and contributing

- [Browse the documentation](docs/README.md) for usage guides, CI instructions and audits.
- [Explore the Core reference](src/Core/src/Quietly/README.md) for options, result fields, hosting and limits.
- [Build, test and contribute](docs/README-development.md).

## License

[MIT](src/Core/src/Quietly/LICENSE)

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
