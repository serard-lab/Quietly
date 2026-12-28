#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $workerModule = Import-QuietTestLibrary -Name 'Invoke-GitHubRunWorker'
    $script:libraryPath = $workerModule.Path
    $script:workspace = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..'))
    $script:pwsh = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
    $script:entry = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'Invoke-GitHubRunWorker.ps1')
    # The entry point exits the process on a non-success outcome, so each of these scenarios runs the real entry point
    # in its own pwsh. An alias in the module scope replaces the gh process runner, as a Pester mock would: aliases
    # resolve before functions, and the entry point reuses the library already loaded with the alias.
    $script:driver = @'
param([string]$LibraryPath, [string]$EntryPath, [string]$ScenarioPath, [string]$RunDirectory, [string]$WorkspaceRoot, [switch]$Preview)
$module = Import-Module $LibraryPath -PassThru -DisableNameChecking -ErrorAction Stop
& $module {
    param($scenarioPath)
    $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
    Import-Module ([IO.Path]::Combine($library, 'Common.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:FakeScenario = Get-Content -LiteralPath $scenarioPath -Raw | ConvertFrom-Json -AsHashtable
    $script:FakeCalls = [Collections.Generic.List[string]]::new()
    $script:FakeScenarioPath = $scenarioPath
    function script:Invoke-FakeGitHubProcess {
        param([string]$FilePath, [string[]]$ArgumentList, [int]$TimeoutSeconds, $State, [scriptblock]$OnOutput)
        $script:FakeCalls.Add("$FilePath $($ArgumentList -join ' ') timeout=$TimeoutSeconds")
        [IO.File]::WriteAllLines($script:FakeScenarioPath + '.calls', $script:FakeCalls)
        $key = if ($ArgumentList[1] -like '*/jobs*') { 'Jobs' } else { 'Run' }
        $queue = [Collections.Generic.List[object]]@($script:FakeScenario[$key])
        $response = $queue[0]
        if ($queue.Count -gt 1) { $queue.RemoveAt(0); $script:FakeScenario[$key] = $queue.ToArray() }
        if ($response -ceq 'FAIL') { return [pscustomobject]@{ Outcome = 'Failure' } }
        # gh prints [] for an empty projection; piping an empty array would print nothing and send a null line.
        $text = if ($response -ceq 'HUGE') { 'x' * 140000 } else { ConvertTo-Json -InputObject $response -Depth 6 -Compress }
        & $OnOutput ([pscustomobject]@{ Stream = 'stderr'; Text = 'progress noise' }) $State
        & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = $text }) $State
        [pscustomobject]@{ Outcome = 'Success' }
    }
    Set-Alias -Name Invoke-CiProcess -Value Invoke-FakeGitHubProcess -Scope Script
} $ScenarioPath
$null = & $EntryPath -RunId 4711 -Repository 'owner/repo' -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -WhatIf:$Preview
exit $(if ($LASTEXITCODE) { $LASTEXITCODE } else { 0 })
'@
    function Invoke-WorkerScenario($Scenario, [switch]$Preview) {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $run = [IO.Path]::Combine($root, 'run')
        $null = [IO.Directory]::CreateDirectory($run)
        $scenarioPath = [IO.Path]::Combine($root, 'scenario.json')
        [IO.File]::WriteAllText($scenarioPath, ($Scenario | ConvertTo-Json -Depth 8))
        $driverPath = [IO.Path]::Combine($root, 'driver.ps1')
        [IO.File]::WriteAllText($driverPath, $script:driver)
        $arguments = @('-NoProfile', '-NonInteractive', '-File', $driverPath, '-LibraryPath', $script:libraryPath, '-EntryPath', $script:entry, '-ScenarioPath', $scenarioPath, '-RunDirectory', $run, '-WorkspaceRoot', $script:workspace)
        if ($Preview) { $arguments += '-Preview' }
        $output = & $script:pwsh @arguments 2>&1 | Out-String
        $read = { param($name) $path = [IO.Path]::Combine($run, $name); if ([IO.File]::Exists($path)) { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json } }
        [pscustomobject]@{
            ExitCode = $LASTEXITCODE; Output = $output; Run = $run
            Status = & $read 'status.json'; Summary = & $read 'summary.json'; Jobs = & $read 'jobs.json'
            Calls = @(if ([IO.File]::Exists($scenarioPath + '.calls')) { [IO.File]::ReadAllLines($scenarioPath + '.calls') })
        }
    }
    $script:jobs = @(
        @{ id = 11; name = 'Windows x64'; status = 'completed'; conclusion = 'success'; started_at = '2026-01-01T00:00:00Z'; completed_at = '2026-01-01T00:05:00Z'; runner_name = 'r1' }
        @{ id = 12; name = 'Linux arm64'; status = 'in_progress'; conclusion = $null; started_at = '2026-01-01T00:00:00Z'; completed_at = $null; runner_name = 'r2' }
    )
}

Describe 'Invoke-QuietScriptInvokeGitHubRunWorker' {
    It 'records a successful run with its jobs and exits cleanly' {
        $result = Invoke-WorkerScenario @{ Run = @(@{ status = 'completed'; conclusion = 'success'; head_sha = 'abc123' }); Jobs = @(, $jobs) }
        $result.ExitCode | Should -Be 0 -Because $result.Output
        $result.Status.State | Should -BeExactly 'Success'
        $result.Status.RunId | Should -Be 4711
        $result.Status.Revision | Should -BeExactly 'abc123'
        $result.Status.Case | Should -BeExactly 'Run 4711 | completed | heartbeat; individual test counts remain unknown'
        $result.Status.FinishedUtc | Should -Not -BeNullOrEmpty
        $result.Status.Error | Should -BeNullOrEmpty
        @($result.Status.Runs.Platform) | Should -Be @('Windows x64', 'Linux arm64')
        @($result.Status.Runs.State) | Should -Be @('success', 'in_progress')
        @($result.Status.Runs.Identity) | Should -Be @('11', '12')
        @($result.Status.Runs.Runner) | Should -Be @('r1', 'r2')
        $result.Summary.State.State | Should -BeExactly 'Success'
        @($result.Jobs).Count | Should -Be 2
        $result.Calls | Should -Be @(
            "gh api repos/owner/repo/actions/runs/4711 --jq {status,conclusion,html_url,head_sha,run_started_at} timeout=45"
            "gh api repos/owner/repo/actions/runs/4711/jobs?per_page=100&page=1 --jq .jobs | map({id,name,status,conclusion,started_at,completed_at,runner_name}) timeout=45"
        )
    }

    It 'maps the <Conclusion> conclusion to <State> and exits with 1' -ForEach @(
        @{ Conclusion = 'failure'; State = 'Failed' }
        @{ Conclusion = 'cancelled'; State = 'Cancelled' }
        @{ Conclusion = 'timed_out'; State = 'Timeout' }
        @{ Conclusion = 'action_required'; State = 'Failed' }
    ) {
        $result = Invoke-WorkerScenario @{ Run = @(@{ status = 'completed'; conclusion = $Conclusion; head_sha = 'abc' }); Jobs = @(, @()) }
        $result.ExitCode | Should -Be 1
        $result.Status.State | Should -BeExactly $State
        $result.Summary.State.State | Should -BeExactly $State
    }


    It 'records a crash when GitHub <Case>' -ForEach @(
        @{ Case = 'cannot be queried'; Run = 'FAIL'; Error = 'GitHubStatusUnavailable' }
        @{ Case = 'returns an oversized status'; Run = 'HUGE'; Error = 'RemoteStatusTooLarge' }
    ) {
        $result = Invoke-WorkerScenario @{ Run = @($Run); Jobs = @(, @()) }
        $result.ExitCode | Should -Be 1
        $result.Status.State | Should -BeExactly 'Crash'
        $result.Status.Error | Should -BeExactly $Error
        $result.Summary.State.Error | Should -BeExactly $Error
        $result.Status.FinishedUtc | Should -Not -BeNullOrEmpty
    }

    It 'previews without querying GitHub or writing reports' {
        $result = Invoke-WorkerScenario @{ Run = @(@{ status = 'completed'; conclusion = 'success' }); Jobs = @(, @()) } -Preview
        $result.ExitCode | Should -Be 0
        $result.Calls.Count | Should -Be 0
        @(Get-ChildItem -LiteralPath $result.Run).Count | Should -Be 0
        $result.Output | Should -Match 'What if: Performing the operation "Execute automation: Invoke-GitHubRunWorker"'
    }
}

Describe 'Watch-QuietGitHubRun' {
    # In process: the watch returns its state instead of ending the process, so coverage sees it. The gh runner is
    # a double installed into this library instance only.
    BeforeAll {
        $script:workerLibrary = (Get-Command Invoke-QuietScriptInvokeGitHubRunWorker -CommandType Function).Module
        $script:ghDouble = {
            param([string]$FilePath, [string[]]$ArgumentList, [int]$TimeoutSeconds, $State, [scriptblock]$OnOutput)
            $key = if ($ArgumentList[1] -like '*/jobs*') { 'Jobs' } else { 'Run' }
            if ($key -ceq 'Jobs') { $script:requested.Add($ArgumentList[1]) }
            $script:queries.Add("$FilePath $($ArgumentList -join ' ') timeout=$TimeoutSeconds")
            # The status file as the monitor sees it while the watch asks its second question and the next ones.
            $status = [IO.Path]::Combine($script:watched, 'status.json')
            if ([IO.File]::Exists($status)) { $script:heartbeats.Add((Get-Content -LiteralPath $status -Raw | ConvertFrom-Json)) }
            $queue = @($script:answers[$key])
            $response = $queue[0]
            if ($queue.Count -gt 1) { $script:answers[$key] = @($queue | Select-Object -Skip 1) }
            if ($response -ceq 'FAIL') { return [pscustomobject]@{ Outcome = 'Failure' } }
            # A string is the exact answer of gh; anything else is written as JSON.
            $text = if ($response -is [string]) { $response } else { ConvertTo-Json -InputObject $response -Depth 6 -Compress }
            $null = & $OnOutput ([pscustomobject]@{ Stream = 'stderr'; Text = 'progress noise' }) $State
            $null = & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = $text }) $State
            [pscustomobject]@{ Outcome = 'Success' }
        }
        $script:begin = { param([string]$Directory)
            $script:requested = [Collections.Generic.List[string]]::new()
            $script:queries = [Collections.Generic.List[string]]::new()
            $script:heartbeats = [Collections.Generic.List[object]]::new()
            $script:watched = $Directory
            $null = [IO.Directory]::CreateDirectory($Directory)
        }
        # A completed run whose answer has exactly this many characters.
        $script:sized = { param([int]$Length)
            $json = '{"status":"completed","conclusion":"success","head_sha":"abc","html_url":"'
            $json + ('x' * ($Length - $json.Length - 2)) + '"}'
        }
        $script:watch = { param([hashtable]$Answers, [hashtable]$Parameters)
            $script:answers = $Answers
            $directory = [IO.Path]::Combine($TestDrive, 'watch-' + [guid]::NewGuid().ToString('N'))
            & $script:begin $directory
            $arguments = @{ RunId = 7; Repository = 'owner/repo'; WorkspaceRoot = $script:workspace; RunDirectory = $directory } + $Parameters
            $state = Use-QuietTestFunctionDouble -Module $script:workerLibrary -Doubles @{ 'Invoke-CiProcess' = $script:ghDouble } -Action {
                & $script:workerLibrary { param($Arguments) Watch-QuietGitHubRun @Arguments } $arguments
            }
            [pscustomobject]@{ State = $state; Directory = $directory; Status = (Get-Content -LiteralPath ([IO.Path]::Combine($directory, 'status.json')) -Raw | ConvertFrom-Json) }
        }
    }

    It 'saves a heartbeat while the run is active, then its terminal state' {
        $run = & $script:watch @{ Run = @(@{ status = 'in_progress'; conclusion = $null; head_sha = 'abc' }, @{ status = 'completed'; conclusion = 'success'; head_sha = 'abc' }); Jobs = @(, $jobs) } @{ PollMilliseconds = 1 }
        $run.State.State | Should -BeExactly 'Success'
        $run.Status.State | Should -BeExactly 'Success'
        $run.State.Case | Should -BeExactly 'Run 7 | completed | heartbeat; individual test counts remain unknown'
        @($script:answers.Run).Count | Should -Be 1 -Because 'the active answer was consumed by a first poll'
        $script:queries[0] | Should -BeExactly 'gh api repos/owner/repo/actions/runs/7 --jq {status,conclusion,html_url,head_sha,run_started_at} timeout=45'
        $script:heartbeats[0].State | Should -BeExactly 'Running'
        $script:heartbeats[0].Case | Should -BeExactly 'Run 7 | in_progress | heartbeat; individual test counts remain unknown'
        $summary = Get-Content -LiteralPath ([IO.Path]::Combine($run.Directory, 'summary.json')) -Raw | ConvertFrom-Json
        $summary.State.State | Should -BeExactly 'Success'
        @($run.State.Runs.State) | Should -Be @('success', 'in_progress')
    }

    It 'identifies the watch and dates it in round-trip format' {
        $run = & $script:watch @{ Run = @(@{ status = 'completed'; conclusion = 'success'; head_sha = 'abc' }); Jobs = @(, @()) } @{}
        $run.State.Project | Should -BeExactly 'Quietly + Quietly.Git'
        $run.State.Task | Should -BeExactly 'GitHub CI images and tests'
        $run.State.Platform | Should -BeExactly 'GitHub'
        $run.State.Workspace | Should -BeExactly $script:workspace
        $run.State.ProcessId | Should -Be $PID
        $run.State.ProjectDirectory | Should -BeExactly (& $script:workerLibrary { param($root) Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath 'Quietly' } $script:workspace)
        $run.State.StartedUtc | Should -MatchExactly '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00\z'
        $run.State.FinishedUtc | Should -MatchExactly '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00\z'
    }

    It 'stops at the first failed step' {
        $directory = [IO.Path]::Combine($TestDrive, 'failed-' + [guid]::NewGuid().ToString('N'))
        & $script:begin $directory
        $script:answers = @{ Run = @(@{ status = 'completed'; conclusion = 'success'; head_sha = 'abc' }); Jobs = @(, @()) }
        { Use-QuietTestFunctionDouble -Module $script:workerLibrary -Doubles @{ 'Invoke-CiProcess' = $script:ghDouble } -Action {
            Use-QuietTestNonTerminatingError -Module $script:workerLibrary -Command Resolve-QuietWorkspacePath -Action {
                & $script:workerLibrary { param($root, $directory) Watch-QuietGitHubRun -RunId 7 -Repository 'owner/repo' -WorkspaceRoot $root -RunDirectory $directory } $script:workspace $directory
            }
        } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
        $script:queries.Count | Should -Be 0
    }

    It 'lists <Total> jobs over <Pages> page(s)' -ForEach @(
        @{ Total = 99; Pages = 1 }
        @{ Total = 100; Pages = 2 }
        @{ Total = 203; Pages = 3 }
    ) {
        $all = @(foreach ($id in 1..$Total) { @{ id = $id; name = "job $id"; status = 'completed'; conclusion = 'success'; started_at = $null; completed_at = $null; runner_name = 'r' } })
        $listed = [Collections.Generic.List[object]]::new()
        foreach ($page in 0..($Pages - 1)) { $listed.Add(@($all | Select-Object -Skip (100 * $page) -First 100)) }
        # A page past the last one would crash the watch.
        $listed.Add('FAIL')
        $run = & $script:watch @{ Run = @(@{ status = 'completed'; conclusion = 'success'; head_sha = 'abc' }); Jobs = $listed.ToArray() } @{}
        $run.State.State | Should -BeExactly 'Success' -Because $run.State.Error
        @($run.State.Runs.Identity) | Should -Be @($all.id | ForEach-Object { [string]$_ })
        @(Get-Content -LiteralPath ([IO.Path]::Combine($run.Directory, 'jobs.json')) -Raw | ConvertFrom-Json).Count | Should -Be $Total
        @($script:requested) | Should -Be @(foreach ($page in 1..$Pages) { "repos/owner/repo/actions/runs/7/jobs?per_page=100&page=$page" })
    }

    It 'stops at its deadline without cancelling the remote run' {
        $run = & $script:watch @{ Run = @(@{ status = 'in_progress'; conclusion = $null; head_sha = 'abc' }); Jobs = @(, @()) } @{ Minutes = 0; PollMilliseconds = 1 }
        $run.State.State | Should -BeExactly 'Timeout'
        $run.State.Error | Should -BeExactly 'Remote run may still be active; it was not cancelled'
        $run.Status.FinishedUtc | Should -Not -BeNullOrEmpty
    }

    It 'maps a <Conclusion> run to <Expected>' -ForEach @(
        @{ Conclusion = 'cancelled'; Expected = 'Cancelled' }
        @{ Conclusion = 'timed_out'; Expected = 'Timeout' }
        @{ Conclusion = 'startup_failure'; Expected = 'Failed' }
    ) {
        $run = & $script:watch @{ Run = @(@{ status = 'completed'; conclusion = $Conclusion; head_sha = 'abc' }); Jobs = @(, @()) } @{}
        $run.State.State | Should -BeExactly $Expected
    }

    It 'accepts a status of 131,072 characters and records a crash for a longer one' {
        $run = & $script:watch @{ Run = @((& $script:sized 131072)); Jobs = @(, @()) } @{}
        $run.State.State | Should -BeExactly 'Success' -Because $run.State.Error
        $run = & $script:watch @{ Run = @((& $script:sized 131073)); Jobs = @(, @()) } @{}
        $run.State.State | Should -BeExactly 'Crash'
        $run.State.Error | Should -BeLike '*RemoteStatusTooLarge*'
        $run.State.Case | Should -BeExactly 'Waiting for remote job metadata; test counters unknown'
    }

    It 'records a crash when GitHub cannot be queried' {
        $run = & $script:watch @{ Run = @('FAIL'); Jobs = @(, @()) } @{}
        $run.State.State | Should -BeExactly 'Crash'
        $run.State.Error | Should -BeExactly 'GitHubStatusUnavailable'
    }

    It 'returns the state through the library command without ending the process' {
        $script:answers = @{ Run = @(@{ status = 'completed'; conclusion = 'failure'; head_sha = 'abc' }); Jobs = @(, @()) }
        $directory = [IO.Path]::Combine($TestDrive, 'entry-' + [guid]::NewGuid().ToString('N'))
        & $script:begin $directory
        $state = Use-QuietTestFunctionDouble -Module $script:workerLibrary -Doubles @{ 'Invoke-CiProcess' = $script:ghDouble } -Action {
            Invoke-QuietScriptInvokeGitHubRunWorker -RunId 7 -Repository 'owner/repo' -WorkspaceRoot $script:workspace -RunDirectory $directory -Confirm:$false
        }
        $state.State | Should -BeExactly 'Failed'
    }

    It 'previews the worker script and its operation without querying GitHub' {
        $directory = [IO.Path]::Combine($TestDrive, 'preview-' + [guid]::NewGuid().ToString('N'))
        & $script:begin $directory
        $transcript = [IO.Path]::Combine($TestDrive, 'whatif-' + [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $transcript -UseMinimalHeader
        try {
            $null = Use-QuietTestFunctionDouble -Module $script:workerLibrary -Doubles @{ 'Invoke-CiProcess' = $script:ghDouble } -Action {
                Invoke-QuietScriptInvokeGitHubRunWorker -RunId 7 -Repository 'owner/repo' -WorkspaceRoot $script:workspace -RunDirectory $directory -WhatIf
            }
        }
        finally { $null = Stop-Transcript }
        $text = [IO.File]::ReadAllText($transcript) -replace '\r?\n', ''
        $worker = [IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($script:libraryPath), '..', 'Invoke-GitHubRunWorker.ps1'))
        $text | Should -Match ([regex]::Escape("`"Execute automation: Invoke-GitHubRunWorker`" on target `"$worker`""))
        $script:queries.Count | Should -Be 0
        @([IO.Directory]::GetFileSystemEntries($directory)).Count | Should -Be 0
    }
}
