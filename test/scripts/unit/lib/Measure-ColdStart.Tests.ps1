#requires -Version 7.6
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:coldModule = Import-QuietTestLibrary -Name 'Measure-ColdStart'
    $script:dependencyNames = @('RunFormat', 'RunStatistics', 'RunProfiler', 'RunEncoding', 'RunColdStart')
    # Only the copies loaded here are removed afterwards: a later test that imports its own copy of one of
    # these libraries (RunProfiler.Tests uses a TestDrive copy) needs a unique module name for its mocks.
    $script:preloadedDependencies = @(Get-Module -Name $dependencyNames -All)
    $script:paths = & $coldModule {
        param([string[]]$Dependencies)
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        foreach ($dependency in $Dependencies) {
            Import-Module ([IO.Path]::Combine($library, "$dependency.psm1")) -DisableNameChecking -ErrorAction Stop
        }
        [pscustomobject]@{
            Library = $library
            Entry = [IO.Path]::GetFullPath([IO.Path]::Combine($library, '../Measure-ColdStart.ps1'))
            Workspace = Split-Path ([IO.Path]::GetDirectoryName($library)) -Parent
        }
    } $dependencyNames
    $script:runner = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))

    function Invoke-ColdStart {
        param([hashtable]$Parameters = @{})
        $arguments = @{ BaselineModule = $baseline; CandidateModule = $candidate; Runs = 20; Warmup = 1; BootstrapResamples = 100; LogLevel = 'Off'; Confirm = $false }
        foreach ($key in $Parameters.Keys) { if ($null -eq $Parameters[$key]) { $arguments.Remove($key) } else { $arguments[$key] = $Parameters[$key] } }
        Invoke-QuietScriptMeasureColdStart @arguments
    }

    function Get-ColdFailure([scriptblock]$Action) {
        try { $null = & $Action } catch { return $_.Exception.Message }
        throw 'ExpectedFailure'
    }

    function Format-Duration($Value) { & $coldModule { param($v) Format-RunDuration $v } $Value }
    function Format-Size($Value, [switch]$Signed) { & $coldModule { param($v, $s) Format-RunDataSize $v -Signed:$s } $Value $Signed }
}

AfterAll {
    Get-Module -Name $dependencyNames -All | Where-Object { $_ -notin $preloadedDependencies } | Remove-Module -Force
}

Describe 'Invoke-QuietScriptMeasureColdStart' {
    BeforeEach {
        $script:root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $script:baseline = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'base', 'Core.psd1')) -Text '@{}'
        $script:candidate = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'r2r', 'Core.psd1')) -Text '@{}'
        $script:world = @{
            Samples = @{ Base = @(100.0, 50.0, 5.0); Cand = @(90.0, 40.0, 5.0) }
            Fail = { param($index, $variant) $false }
            Launch = { param($index) $false }
            Markers = 1
            Outcome = 'Success'
            FailureStream = 'stderr'
            FailureLine = 'COLDSTART-FAILURE first-call code=QuietBroken'
            Profile = 'PROFILE C:\profiles\import report.json'
        }
        $script:children = [Collections.Generic.List[object]]::new()
        Mock Invoke-CiProcess -ModuleName 'Measure-ColdStart' {
            $worker = @($ArgumentList)[3]
            $variant = if ($worker.Contains($candidate)) { 'Cand' } else { 'Base' }
            $profiled = $worker.Contains('Invoke-RunProfiled')
            $index = $script:children.Count
            $script:children.Add([pscustomobject]@{ FilePath = $FilePath; Arguments = @($ArgumentList); TimeoutSeconds = $TimeoutSeconds; Variant = $variant; Profiled = $profiled })
            if (& $world.Launch $index) { throw 'launch refused' }
            & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = 'RESULTS 1 2 3' }) $State
            & $OnOutput ([pscustomobject]@{ Stream = 'STDOUT'; Text = 'RESULT 7 8 9' }) $State
            if (& $world.Fail $index $variant) {
                & $OnOutput ([pscustomobject]@{ Stream = $world.FailureStream; Text = $world.FailureLine }) $State
                return [pscustomobject]@{ Outcome = 'Failed'; ExitCode = 1 }
            }
            for ($marker = 0; $marker -lt $world.Markers; $marker++) {
                if ($profiled) { & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = $world.Profile }) $State }
                else {
                    $sample = $world.Samples[$variant]
                    & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = ('RESULT {0} {1} {2} ' -f $sample[0], $sample[1], $sample[2]) }) $State
                }
            }
            & $OnOutput ([pscustomobject]@{ Stream = 'stderr'; Text = 'RESULT 9 9 9' }) $State
            [pscustomobject]@{ Outcome = $world.Outcome; ExitCode = $(if ($world.Outcome -ceq 'Success') { 0 } else { 1 }) }
        }
        Mock Import-Module -ModuleName 'Measure-ColdStart' {}
        Mock Get-RunModuleFootprintBytes -ModuleName 'Measure-ColdStart' { if ($ManifestPath -ceq $candidate) { 3MB } else { 1MB } }
        Mock Get-RunModuleHostedPathBytes -ModuleName 'Measure-ColdStart' { if ($ManifestPath -ceq $candidate) { 1MB } else { 2MB } }
        Mock Get-RunModulePackageBytes -ModuleName 'Measure-ColdStart' { if ($ManifestPath -ceq $candidate) { 5MB } else { 4MB } }
    }

    Context 'preview and validation' {
        It 'previews the entry point without measuring' {
            $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
            $null = Start-Transcript -LiteralPath $path -UseMinimalHeader
            try { $output = Invoke-QuietScriptMeasureColdStart -CandidateModule $candidate -WhatIf } finally { $null = Stop-Transcript }
            ([IO.File]::ReadAllText($path) -replace '\r?\n', '') | Should -Match ([regex]::Escape('"Execute automation: Measure-ColdStart" on target "' + $paths.Entry + '"'))
            $output | Should -BeNullOrEmpty
            $children.Count | Should -Be 0
        }

        It 'refuses a missing <Which> manifest' -ForEach @(@{ Which = 'baseline' }, @{ Which = 'candidate' }) {
            $missing = [IO.Path]::Combine($root, 'missing.psd1')
            $key = if ($Which -eq 'baseline') { 'BaselineModule' } else { 'CandidateModule' }
            Get-ColdFailure { Invoke-ColdStart @{ $key = $missing } } | Should -BeExactly "ModuleManifestNotFound: $missing"
            $children.Count | Should -Be 0
        }

        It 'refuses a directory as a manifest' {
            Get-ColdFailure { Invoke-ColdStart @{ CandidateModule = $root } } | Should -BeExactly "ModuleManifestNotFound: $root"
        }

        It 'defaults the baseline to the checkout Core manifest' {
            Get-ColdFailure { Invoke-ColdStart @{ BaselineModule = $null; CandidateModule = [IO.Path]::Combine($root, 'none.psd1') } } | Out-Null
            $expected = [IO.Path]::GetFullPath([IO.Path]::Combine($paths.Workspace, 'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/FrenchExDev2.QuietCli.Core.PoSh.psd1'))
            $arguments = @{ CandidateModule = $candidate; Runs = 3; Warmup = 0; BootstrapResamples = 100; LogLevel = 'Off'; Confirm = $false }
            if (Test-Path -LiteralPath $expected) {
                $null = Invoke-QuietScriptMeasureColdStart @arguments
                $children[0].Arguments[3] + $children[1].Arguments[3] | Should -Match ([regex]::Escape("Import-Module '$expected' -Force"))
            }
            else { Get-ColdFailure { Invoke-QuietScriptMeasureColdStart @arguments } | Should -BeExactly "ModuleManifestNotFound: $expected" }
        }

        It 'runs the Windows PowerShell executable with the default command interpreter arguments' {
            Invoke-QuietTestAsPlatform -Module $coldModule -Platform Windows -ScriptBlock { $null = Invoke-ColdStart @{ Runs = 3; Warmup = 0 } }
            $children[0].FilePath | Should -BeExactly ([IO.Path]::Combine($PSHOME, 'pwsh.exe'))
            $json = ConvertTo-Json -Compress -InputObject @([IO.Path]::Combine([Environment]::SystemDirectory, 'cmd.exe'), '/d', '/c', 'exit', '0')
            $children[0].Arguments[3] | Should -MatchExactly ([regex]::Escape($json))
        }

        It 'stops on a nonterminating logger initialization error' {
            { Use-QuietTestNonTerminatingError -Module $coldModule -Command New-RunLogger -Action {
                Invoke-ColdStart @{ Runs = 3; Warmup = 0 }
            } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
        }

        It 'runs the Unix PowerShell host and the true child command on a Unix host' {
            Invoke-QuietTestAsPlatform -Module $coldModule -Platform Linux -ScriptBlock { $null = Invoke-ColdStart @{ Runs = 3; Warmup = 0 } }
            $children[0].FilePath | Should -BeExactly ([IO.Path]::Combine($PSHOME, 'pwsh'))
            $children[0].Arguments[3] | Should -Match ([regex]::Escape('["true"]'))
        }

        It 'rejects <Parameter> = <Value>' -ForEach @(
            @{ Parameter = 'Runs'; Value = 2 }
            @{ Parameter = 'Warmup'; Value = -1 }
            @{ Parameter = 'RunTimeoutSeconds'; Value = 9 }
            @{ Parameter = 'BootstrapResamples'; Value = 99 }
            @{ Parameter = 'Confidence'; Value = 0.4 }
            @{ Parameter = 'LogLevel'; Value = 'Verbose' }
            @{ Parameter = 'BaselineLabel'; Value = '' }
        ) {
            { Invoke-ColdStart @{ $Parameter = $Value } } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptMeasureColdStart'
        }
    }

    Context 'paired campaign' {
        It 'preserves eight levels when serializing the campaign document' {
            Mock ConvertTo-Json -ModuleName Measure-ColdStart {
                if ($InputObject -is [Collections.IDictionary]) { throw "CampaignDepth=$Depth" }
                Microsoft.PowerShell.Utility\ConvertTo-Json -InputObject $InputObject -Compress
            }
            Get-ColdFailure { Invoke-ColdStart @{ Runs = 3; Warmup = 0; OutputPath = [IO.Path]::Combine($root, 'depth.json') } } | Should -BeExactly 'CampaignDepth=8'
        }

        It 'alternates seeded pairs of fresh children and reports the paired verdicts' {
            $outputPath = [IO.Path]::Combine($root, 'out', 'samples.json')
            $output = @(Invoke-ColdStart @{ Seed = 7; OutputPath = $outputPath; RunTimeoutSeconds = 33 })
            $children.Count | Should -Be 42
            @($children | Where-Object { $_.FilePath -cne $runner -or $_.TimeoutSeconds -ne 33 }).Count | Should -Be 0
            @($children[0].Arguments[0..2]) | Should -BeExactly @('-NoProfile', '-NonInteractive', '-Command')
            $random = [Random]::new(7)
            $expected = foreach ($pair in 1..21) { if ($random.Next(2) -eq 0) { 'Base'; 'Cand' } else { 'Cand'; 'Base' } }
            @($children.Variant) | Should -BeExactly @($expected)

            $document = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
            $document.Parameters.BaselineModule | Should -BeExactly $baseline
            $document.Parameters.CandidateModule | Should -BeExactly $candidate
            $document.Parameters.BaselineLabel | Should -BeExactly 'baseline'
            $document.Parameters.CandidateLabel | Should -BeExactly 'candidate'
            $document.Parameters.Runs | Should -Be 20
            $document.Parameters.Warmup | Should -Be 1
            $document.Parameters.Seed | Should -Be 7
            $document.Parameters.BootstrapResamples | Should -Be 100
            $document.Parameters.Confidence | Should -Be 0.95
            $document.Environment.PowerShell | Should -BeExactly $PSVersionTable.PSVersion.ToString()
            $document.Environment.RuntimeIdentifier | Should -BeExactly ([Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier)
            $document.Pairs.Count | Should -Be 20
            $document.Pairs[0].Baseline.Import | Should -Be 100
            $document.Pairs[0].Candidate.First | Should -Be 40
            $document.Summary.Import.Verdict | Should -BeExactly 'faster'
            $document.Summary.'First call'.Verdict | Should -BeExactly 'faster'
            $document.Summary.'Second call'.Verdict | Should -BeExactly 'inconclusive'
            $document.Summary.Import.Difference.Median | Should -Be -10
            $document.Summary.Import.Baseline.N | Should -Be 20
            $document.Footprint.BaselineBytes | Should -Be 1MB
            $document.Footprint.CandidateBytes | Should -Be 3MB
            $document.Footprint.DifferenceBytes | Should -Be 2MB
            $document.Footprint.BaselineHostedBytes | Should -Be 2MB
            $document.Footprint.CandidateHostedBytes | Should -Be 1MB
            $document.Footprint.HostedDifferenceBytes | Should -Be (-1MB)
            $document.Footprint.BaselinePackageBytes | Should -BeNullOrEmpty
            $document.Footprint.PackageDifferenceBytes | Should -BeNullOrEmpty
            $document.Profiles.Count | Should -Be 0
            $document.Counters.'run.started' | Should -Be 42
            $document.Counters.'run.succeeded' | Should -Be 42
            $document.Counters.'pair.warmup' | Should -Be 1
            $document.Counters.'pair.measured' | Should -Be 20
            $document.Counters.'bootstrap.resamples' | Should -Be 300
            $document.Counters.'verdict.faster' | Should -Be 2
            $document.Counters.'verdict.inconclusive' | Should -Be 1
            [IO.File]::ReadAllText($outputPath) | Should -Match '\n\z'

            $output[0] | Should -BeExactly ''
            $output[1] | Should -BeExactly 'Project: QuietCli.Core.PoSh | Task: cold-start A/B (20 measured pairs, 1 warm-up, seed 7)'
            $output[2] | Should -BeExactly "Workspace: $($paths.Workspace)"
            $output[4] | Should -BeLike "Module footprint: 'On disk' is every file under the module root*(run with -MeasurePackageSize to fill it, shown as - otherwise) publish. Static, not a timing measurement."
            $text = $output -join "`n"
            $text | Should -Match ([regex]::Escape((Format-Size (2MB) -Signed)))
            $text | Should -Match ([regex]::Escape((Format-Size (-1MB) -Signed)))
            $text | Should -Match 'Paired difference \(candidate minus baseline\), 95% bootstrap interval of the median, 100 resamples'
            $text | Should -Match 'Second call +│ +20 +│'
            $text | Should -Match '│ Variant +│  N │ Duration'
            $text | Should -Match 'faster'
            $output[-1] | Should -Match '\ATotal Duration: '
            $output -join "`n" | Should -Not -Match 'PSProfiler report'
        }

        It 'reports labels, package sizes and profiles when requested' {
            $output = @(Invoke-ColdStart @{ Runs = 3; Warmup = 0; BaselineLabel = 'jit'; CandidateLabel = 'r2r'; MeasurePackageSize = $true; ProfileImport = $true; ProfileDirectory = 'C:\profiles'; ProfilerModulePath = 'C:\tools\Profiler.psd1'; OutputPath = [IO.Path]::Combine($root, 'p.json') })
            $profiles = @($children | Where-Object Profiled)
            $profiles.Count | Should -Be 2
            @($profiles.Variant) | Should -BeExactly @('Base', 'Cand')
            $profiles[0].Arguments[3] | Should -Match ([regex]::Escape("-OutputDirectory 'C:\profiles' -Label 'import-jit' -ProfilerModulePath 'C:\tools\Profiler.psd1'"))
            $profiles[1].Arguments[3] | Should -Match "-Label 'import-r2r'"
            $profiles[0].Arguments[3] | Should -Match ([regex]::Escape("Import-Module '" + [IO.Path]::Combine($paths.Library, 'RunProfiler.psm1') + "'"))
            $profiles[0].Arguments[3] | Should -Match ([regex]::Escape("'Import-Module ''$baseline'' -Force'"))
            @($output | Where-Object { $_ -like 'PSProfiler report: *' }) | Should -BeExactly @('PSProfiler report: C:\profiles\import report.json', 'PSProfiler report: C:\profiles\import report.json')
            $document = Get-Content -LiteralPath ([IO.Path]::Combine($root, 'p.json')) -Raw | ConvertFrom-Json -AsHashtable
            $document.Footprint.BaselinePackageBytes | Should -Be 4MB
            $document.Footprint.CandidatePackageBytes | Should -Be 5MB
            $document.Footprint.PackageDifferenceBytes | Should -Be 1MB
            $document.Counters.'profile.exported' | Should -Be 2
            $document.Counters.'package.jit.ok' | Should -Be 1
            $document.Summary.Import.Verdict | Should -BeExactly 'too-few-pairs'
            $output[4] | Should -Not -Match 'MeasurePackageSize'
            ($output -join "`n") | Should -Match ([regex]::Escape((Format-Size (1MB) -Signed)))
            ($output -join "`n") | Should -Match 'jit'
        }

        It 'builds a child script that times the configured command for one module' {
            $null = Invoke-ColdStart @{ Runs = 3; Warmup = 0; ChildCommand = @('git', '--version') }
            $worker = $children[0].Arguments[3]
            $worker | Should -Match ([regex]::Escape("Import-Module '$($children[0].Variant -eq 'Base' ? $baseline : $candidate)' -Force"))
            $worker | Should -Match ([regex]::Escape("ConvertFrom-Json '[`"git`",`"--version`"]'"))
            $parseErrors = $null
            $null = [Management.Automation.Language.Parser]::ParseInput($worker, [ref]$null, [ref]$parseErrors)
            $parseErrors.Count | Should -Be 0
        }

        It 'resolves relative manifests and output against the current location' {
            Push-Location -LiteralPath $root
            try { $null = Invoke-ColdStart @{ Runs = 3; Warmup = 0; BaselineModule = 'base/Core.psd1'; CandidateModule = 'r2r/Core.psd1'; OutputPath = 'relative.json' } }
            finally { Pop-Location }
            $document = Get-Content -LiteralPath ([IO.Path]::Combine($root, 'relative.json')) -Raw | ConvertFrom-Json -AsHashtable
            $document.Parameters.BaselineModule | Should -BeExactly $baseline
            $document.Parameters.CandidateModule | Should -BeExactly $candidate
        }

        It 'writes leveled log lines to the log file' {
            $log = [IO.Path]::Combine($root, 'logs', 'cold.log')
            $null = Invoke-ColdStart @{ Runs = 3; Warmup = 0; LogPath = $log; LogLevel = 'Debug' }
            $lines = [IO.File]::ReadAllLines($log)
            $lines | Should -Contain ($lines | Where-Object { $_ -match "\[INFO \] coldstart: baseline 'baseline' = $([regex]::Escape($baseline)) \(1\.00 MiB on disk\)\z" })
            @($lines | Where-Object { $_ -match "\[INFO \] coldstart: candidate 'candidate' = .+ \(3\.00 MiB on disk\)\z" }).Count | Should -Be 1
            @($lines | Where-Object { $_ -match "\[INFO \] coldstart: plan: 0 warm-up \+ 3 measured pairs, seed 20261107, child '.+'\z" }).Count | Should -Be 1
            @($lines | Where-Object { $_ -match '\[DEBUG\] coldstart: pair 1: import 100/90ms first 50/40ms\z' }).Count | Should -Be 1
            @($lines | Where-Object { $_ -match '\[INFO \] coldstart: pair 3/3, elapsed ' }).Count | Should -Be 1
            @($lines | Where-Object { $_ -match '\[TRACE\]' }).Count | Should -Be 0
        }

        It 'spaces updates by whole pairs with a minimum interval of one' {
            & $coldModule { Get-ColdStartProgressInterval 3 } | Should -Be 1
            & $coldModule { Get-ColdStartProgressInterval 38 } | Should -Be 1
            & $coldModule { Get-ColdStartProgressInterval 40 } | Should -Be 2
        }

        It 'estimates remaining time from completed pairs including warmup' {
            & $coldModule { Get-ColdStartRemainingMilliseconds 51 2 5 } | Should -Be 76.5
            & $coldModule { Get-ColdStartRemainingMilliseconds 120 5 5 } | Should -Be 0
        }

        It 'reports progress about every twentieth of the campaign' {
            $log = [IO.Path]::Combine($root, 'progress.log')
            $null = Invoke-ColdStart @{ Runs = 39; Warmup = 1; LogPath = $log; LogLevel = 'Info' }
            $progress = @([IO.File]::ReadAllLines($log) | Where-Object { $_ -match 'coldstart: pair (\d+)/40,' } | ForEach-Object { [int]([regex]::Match($_, 'pair (\d+)/40').Groups[1].Value) })
            $progress | Should -BeExactly @(2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 32, 34, 36, 38, 40)
        }
    }

    Context 'failed runs' {
        It 'discards a whole pair once and never retries it' {
            $world.Fail = { param($index, $variant) $index -eq 4 }
            $outputPath = [IO.Path]::Combine($root, 'f.json')
            $null = Invoke-ColdStart @{ Runs = 5; Warmup = 0; OutputPath = $outputPath }
            $children.Count | Should -Be 9
            $document = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
            $document.Pairs.Count | Should -Be 4
            $document.Counters.'pair.discarded' | Should -Be 1
            $document.Counters.'run.failed' | Should -Be 1
            $document.Counters.'run.succeeded' | Should -Be 8
            $document.Counters.'log.warn' | Should -Be 1
        }

        It 'aborts after more than MaxFailedPairs failed pairs with the child failure' {
            $world.Fail = { param($index, $variant) $variant -eq 'Cand' }
            Get-ColdFailure { Invoke-ColdStart @{ Runs = 5; Warmup = 0; MaxFailedPairs = 2 } } | Should -BeExactly 'ChildRunFailed: outcome=Failed exit=1 marker=RESULT count=0 stage=first-call code=QuietBroken'
            @($children | Where-Object Variant -eq 'Cand').Count | Should -Be 3
        }

        It 'tolerates exactly MaxFailedPairs failures' {
            $script:candidateFailures = 0
            $world.Fail = { param($index, $variant) $variant -eq 'Cand' -and $script:candidateFailures++ -lt 2 }
            $outputPath = [IO.Path]::Combine($root, 't.json')
            $null = Invoke-ColdStart @{ Runs = 5; Warmup = 0; MaxFailedPairs = 2; OutputPath = $outputPath }
            $document = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
            $document.Counters.'pair.discarded' | Should -Be 2
            $document.Pairs.Count | Should -Be 3
        }

        It 'rejects exactly two usable pairs after a failure' {
            $world.Fail = { param($index, $variant) $index -eq 0 }
            Get-ColdFailure { Invoke-ColdStart @{ Runs = 3; Warmup = 0 } } | Should -BeExactly 'TooFewMeasuredPairs: 2'
        }

        It 'refuses fewer than three measured pairs' {
            # The first run of the first two pairs fails, so each discarded pair started a single child.
            $world.Fail = { param($index, $variant) $index -lt 2 }
            Get-ColdFailure { Invoke-ColdStart @{ Runs = 3; Warmup = 0 } } | Should -BeExactly 'TooFewMeasuredPairs: 1'
            $children.Count | Should -Be 4
        }

        It 'counts a warm-up failure as a discarded pair' {
            $world.Fail = { param($index, $variant) $index -eq 0 }
            $outputPath = [IO.Path]::Combine($root, 'w.json')
            $null = Invoke-ColdStart @{ Runs = 3; Warmup = 1; OutputPath = $outputPath }
            $document = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
            $document.Counters.'pair.discarded' | Should -Be 1
            $document.Counters.ContainsKey('pair.warmup') | Should -BeFalse
            $document.Pairs.Count | Should -Be 3
        }

        It 'reports <Case>' -ForEach @(
            @{ Case = 'a launch failure'; Setup = { $world.Launch = { param($index) $true } }; Expected = 'ChildRunFailed: launch=launch refused' }
            @{ Case = 'a missing result'; Setup = { $world.Markers = 0 }; Expected = 'ChildRunFailed: outcome=Success exit=0 marker=RESULT count=0 stage= code=' }
            @{ Case = 'two results'; Setup = { $world.Markers = 2 }; Expected = 'ChildRunFailed: outcome=Success exit=0 marker=RESULT count=2 stage= code=' }
            @{ Case = 'a failed child that printed one result'; Setup = { $world.Outcome = 'TimedOut' }; Expected = 'ChildRunFailed: outcome=TimedOut exit=1 marker=RESULT count=1 stage= code=' }
            @{ Case = 'an unrecognised failure line'; Setup = { $world.Fail = { param($index, $variant) $true }; $world.FailureLine = 'COLDSTART-FAILURE install code=X' }; Expected = 'ChildRunFailed: outcome=Failed exit=1 marker=RESULT count=0 stage= code=' }
            @{ Case = 'a failure on the wrong stream'; Setup = { $world.Fail = { param($index, $variant) $true }; $world.FailureStream = 'STDERR' }; Expected = 'ChildRunFailed: outcome=Failed exit=1 marker=RESULT count=0 stage= code=' }
            @{ Case = 'an uppercase stage'; Setup = { $world.Fail = { param($index, $variant) $true }; $world.FailureLine = 'COLDSTART-FAILURE IMPORT code=X' }; Expected = 'ChildRunFailed: outcome=Failed exit=1 marker=RESULT count=0 stage= code=' }
            @{ Case = 'an invalid failure code'; Setup = { $world.Fail = { param($index, $variant) $true }; $world.FailureLine = 'COLDSTART-FAILURE import code=1bad' }; Expected = 'ChildRunFailed: outcome=Failed exit=1 marker=RESULT count=0 stage= code=' }
            @{ Case = 'an invalid sample'; Setup = { $world.Samples.Base = @(-1.0, 2.0, 3.0); $world.Samples.Cand = @(-1.0, 2.0, 3.0) }; Expected = 'ColdSampleInvalid' }
        ) {
            . $Setup
            Get-ColdFailure { Invoke-ColdStart @{ Runs = 3; Warmup = 0; MaxFailedPairs = 0 } } | Should -BeExactly $Expected
        }
    }

    Context 'generated child scripts' {
        It 'prints invariant RESULT timings and named failures from a real child' {
            $null = Invoke-ColdStart @{ Runs = 3; Warmup = 0 }
            $worker = @($children | Where-Object Variant -eq 'Base')[0].Arguments[3]
            $stub = [IO.Path]::Combine($root, 'base', 'Core.psm1')
            [IO.File]::WriteAllText($stub, @'
function quiet { param([switch]$AsObject, [scriptblock]$Output, [scriptblock]$Complete, [Parameter(ValueFromRemainingArguments)]$Rest)
    if ($env:QUIET_STUB -eq 'fail') { return [pscustomobject]@{ Outcome = 'Failed'; Error = @([pscustomobject]@{ Code = $env:QUIET_STUB_CODE }) } }
    [pscustomobject]@{ Outcome = 'Success'; Error = @() }
}
'@)
            [IO.File]::WriteAllText($baseline, "@{ RootModule = 'Core.psm1'; ModuleVersion = '1.0.0'; FunctionsToExport = @('quiet') }")
            $run = {
                param([string]$Mode, [string]$Code)
                $env:QUIET_STUB = $Mode; $env:QUIET_STUB_CODE = $Code
                try { $output = & $runner -NoProfile -NonInteractive -Command $worker 2>&1; [pscustomobject]@{ Exit = $LASTEXITCODE; Lines = @($output | ForEach-Object { [string]$_ }) } }
                finally { Remove-Item Env:QUIET_STUB, Env:QUIET_STUB_CODE -ErrorAction SilentlyContinue }
            }
            $success = & $run 'ok' ''
            $success.Exit | Should -Be 0
            @($success.Lines) | Should -HaveCount 1
            $success.Lines[0] | Should -Match '\ARESULT \d+\.\d{3} \d+\.\d{3} \d+\.\d{3}\z'
            $failure = & $run 'fail' 'QuietBroken'
            $failure.Exit | Should -Be 1
            $failure.Lines | Should -Contain 'COLDSTART-FAILURE first-call code=QuietBroken'
            $fallback = & $run 'fail' 'not a code'
            $fallback.Lines | Should -Contain 'COLDSTART-FAILURE first-call code=RuntimeException'
        }
    }

    Context 'report and log text' {
        BeforeAll {
            function Get-LogLines([string]$Path) {
                @([IO.File]::ReadAllLines($Path) | ForEach-Object { $_ -replace '\A\d\d:\d\d:\d\d\.\d{3} ', '' -replace 'elapsed [0-9.]+[a-z]+, remaining about [0-9.]+[a-z]+\z', 'elapsed <t>, remaining about <t>' })
            }
            $script:defaultChild = if ($IsWindows) { @([IO.Path]::Combine([Environment]::SystemDirectory, 'cmd.exe'), '/d', '/c', 'exit', '0') } else { @('true') }
        }

        It 'prints the complete report and traces every step' {
            $log = [IO.Path]::Combine($root, 'trace.log')
            $outputPath = [IO.Path]::Combine($root, 'out.json')
            $output = @(Invoke-ColdStart @{ Runs = 3; Warmup = 1; Seed = 7; MeasurePackageSize = $true; ProfileImport = $true; ProfileDirectory = 'C:\profiles'; ChildCommand = @('tool', '--flag'); LogPath = $log; LogLevel = 'Trace'; OutputPath = $outputPath })
            $text = ($output -join "`n") -replace "`r`n", "`n"
            $lines = $text -split "`n"
            $lines[-1] | Should -Match '\ATotal Duration: [0-9.]+[a-z]+\z'
            ($lines[0..($lines.Count - 2)] -join "`n") | Should -BeExactly ((@(
                ''
                'Project: QuietCli.Core.PoSh | Task: cold-start A/B (3 measured pairs, 1 warm-up, seed 7)'
                "Workspace: $($paths.Workspace)"
                ''
                "Module footprint: 'On disk' is every file under the module root (every bundled RID, used or not); 'Hosted path' is only the CLR/RID slot this process actually loads, including a selected ReadyToRun child (Auto hosting); 'Package' is the .nupkg size Compress-PSResource would publish. Static, not a timing measurement."
                '┌───────────────────────────────────┬───────────┬─────────────┬──────────────────┐'
                '│ Variant                           │   On disk │ Hosted path │ Package (.nupkg) │'
                '├───────────────────────────────────┼───────────┼─────────────┼──────────────────┤'
                '│ baseline                          │  1.00 MiB │    2.00 MiB │         4.00 MiB │'
                '│ candidate                         │  3.00 MiB │    1.00 MiB │         5.00 MiB │'
                '│ Difference (candidate - baseline) │ +2.00 MiB │   -1.00 MiB │        +1.00 MiB │'
                '└───────────────────────────────────┴───────────┴─────────────┴──────────────────┘'
                ''
                '┌─────────────┬───────────┬───┬───────────────────┬───────────────┬───────────────┬────────────────┐'
                '│ Phase       │ Variant   │ N │ Duration (median) │ Duration (Q1) │ Duration (Q3) │ Duration (min) │'
                '├─────────────┼───────────┼───┼───────────────────┼───────────────┼───────────────┼────────────────┤'
                '│ Import      │ baseline  │ 3 │             100ms │         100ms │         100ms │          100ms │'
                '│ Import      │ candidate │ 3 │              90ms │          90ms │          90ms │           90ms │'
                '│ First call  │ baseline  │ 3 │              50ms │          50ms │          50ms │           50ms │'
                '│ First call  │ candidate │ 3 │              40ms │          40ms │          40ms │           40ms │'
                '│ Second call │ baseline  │ 3 │               5ms │           5ms │           5ms │            5ms │'
                '│ Second call │ candidate │ 3 │               5ms │           5ms │           5ms │            5ms │'
                '└─────────────┴───────────┴───┴───────────────────┴───────────────┴───────────────┴────────────────┘'
                ''
                'Paired difference (candidate minus baseline), 95% bootstrap interval of the median, 100 resamples'
                '┌─────────────┬───────┬───────────────────┬───────────────────┬────────────────────┬───────────────┐'
                '│ Phase       │ Pairs │ Duration (median) │ Duration (CI low) │ Duration (CI high) │ Verdict       │'
                '├─────────────┼───────┼───────────────────┼───────────────────┼────────────────────┼───────────────┤'
                '│ Import      │     3 │             -10ms │             -10ms │              -10ms │ too-few-pairs │'
                '│ First call  │     3 │             -10ms │             -10ms │              -10ms │ too-few-pairs │'
                '│ Second call │     3 │               0ms │               0ms │                0ms │ too-few-pairs │'
                '└─────────────┴───────┴───────────────────┴───────────────────┴────────────────────┴───────────────┘'
                'PSProfiler report: C:\profiles\import report.json'
                'PSProfiler report: C:\profiles\import report.json'
            ) -join "`n"))

            $logLines = Get-LogLines $log
            $written = [array]::IndexOf($logLines, "[INFO ] coldstart: samples written to $outputPath")
            $written | Should -BeGreaterThan 0
            $logLines[0..$written] | Should -BeExactly @(
                "[INFO ] coldstart: baseline 'baseline' = $baseline (1.00 MiB on disk, 4.00 MiB packaged)"
                "[INFO ] coldstart: candidate 'candidate' = $candidate (3.00 MiB on disk, 5.00 MiB packaged)"
                "[INFO ] coldstart: plan: 1 warm-up + 3 measured pairs, seed 7, child 'tool --flag'"
                '[TRACE] coldstart: pair 1 order 0,1'
                '[INFO ] coldstart: pair 1/4, elapsed <t>, remaining about <t>'
                '[TRACE] coldstart: pair 2 order 1,0'
                '[DEBUG] coldstart: pair 2: import 100/90ms first 50/40ms'
                '[INFO ] coldstart: pair 2/4, elapsed <t>, remaining about <t>'
                '[TRACE] coldstart: pair 3 order 1,0'
                '[DEBUG] coldstart: pair 3: import 100/90ms first 50/40ms'
                '[INFO ] coldstart: pair 3/4, elapsed <t>, remaining about <t>'
                '[TRACE] coldstart: pair 4 order 0,1'
                '[DEBUG] coldstart: pair 4: import 100/90ms first 50/40ms'
                '[INFO ] coldstart: pair 4/4, elapsed <t>, remaining about <t>'
                '[DEBUG] coldstart: Import: median difference -10ms, CI [-10ms, -10ms] -> too-few-pairs'
                '[DEBUG] coldstart: First call: median difference -10ms, CI [-10ms, -10ms] -> too-few-pairs'
                '[DEBUG] coldstart: Second call: median difference 0ms, CI [0ms, 0ms] -> too-few-pairs'
                "[INFO ] coldstart: profiling import of 'baseline'"
                "[INFO ] coldstart: profiling import of 'candidate'"
                "[INFO ] coldstart: samples written to $outputPath"
            )
            $counters = @($logLines[($written + 1)..($logLines.Count - 1)] | ForEach-Object { [regex]::Match($_, '\A\[INFO \] coldstart: │ (\S[^│]*?) +│ +\S+ │\z') } | Where-Object Success | ForEach-Object { $_.Groups[1].Value })
            $counters | Should -BeExactly @(
                'Counter'
                'bootstrap.First call.count', 'bootstrap.First call.ms', 'bootstrap.First call.ok'
                'bootstrap.Import.count', 'bootstrap.Import.ms', 'bootstrap.Import.ok', 'bootstrap.resamples'
                'bootstrap.Second call.count', 'bootstrap.Second call.ms', 'bootstrap.Second call.ok'
                'log.debug', 'log.info', 'log.trace'
                'package.baseline.count', 'package.baseline.ms', 'package.baseline.ok'
                'package.candidate.count', 'package.candidate.ms', 'package.candidate.ok'
                'pair.measured', 'pair.warmup', 'profile.exported', 'run.started', 'run.succeeded', 'total.ms', 'verdict.too-few-pairs'
            )
        }

        It 'logs discarded pairs and the abort at the default Info level with the default child' {
            $log = [IO.Path]::Combine($root, 'abort.log')
            $world.Fail = { param($index, $variant) $variant -eq 'Cand' }
            Get-ColdFailure { Invoke-ColdStart @{ Runs = 3; Warmup = 0; MaxFailedPairs = 1; LogPath = $log; LogLevel = $null } } | Should -BeLike 'ChildRunFailed: *'
            $failure = 'ChildRunFailed: outcome=Failed exit=1 marker=RESULT count=0 stage=first-call code=QuietBroken'
            Get-LogLines $log | Should -BeExactly @(
                "[INFO ] coldstart: baseline 'baseline' = $baseline (1.00 MiB on disk)"
                "[INFO ] coldstart: candidate 'candidate' = $candidate (3.00 MiB on disk)"
                "[INFO ] coldstart: plan: 0 warm-up + 3 measured pairs, seed 20261107, child '$($defaultChild -join ' ')'"
                "[WARN ] coldstart: pair 1 discarded: $failure"
                '[INFO ] coldstart: pair 1/3, elapsed <t>, remaining about <t>'
                "[WARN ] coldstart: pair 2 discarded: $failure"
                '[ERROR] coldstart: more than 1 failed pairs, aborting'
            )
        }

        It 'counts a launch failure as a failed run' {
            $world.Launch = { param($index) $index -eq 0 }
            $outputPath = [IO.Path]::Combine($root, 'launch.json')
            $null = Invoke-ColdStart @{ Runs = 4; Warmup = 0; OutputPath = $outputPath }
            $document = Get-Content -LiteralPath $outputPath -Raw | ConvertFrom-Json -AsHashtable
            $document.Counters.'run.failed' | Should -Be 1
            $document.Counters.'pair.discarded' | Should -Be 1
            @($document.Parameters.ChildCommand) | Should -BeExactly $defaultChild
        }

        It 'profiles into the default temporary directory' {
            $null = Invoke-ColdStart @{ Runs = 3; Warmup = 0; ProfileImport = $true }
            @($children | Where-Object Profiled)[0].Arguments[3] | Should -Match ([regex]::Escape("-OutputDirectory '" + [IO.Path]::Combine([IO.Path]::GetTempPath(), 'QuietCli2-coldstart-profiles') + "'"))
        }

        It 'imports its five helper libraries from the library directory' {
            $null = Invoke-ColdStart @{ Runs = 3; Warmup = 0 }
            $scripts = [IO.Path]::GetDirectoryName($paths.Library)
            foreach ($helper in 'RunFormat', 'RunStatistics', 'RunProfiler', 'RunEncoding', 'RunColdStart') {
                Should -Invoke Import-Module -ModuleName 'Measure-ColdStart' -ParameterFilter { $Name -ceq [IO.Path]::Combine($scripts, "lib/$helper.psm1") } -Times 1 -Exactly
            }
            Should -Invoke Import-Module -ModuleName 'Measure-ColdStart' -Times 5 -Exactly
        }
    }
}
