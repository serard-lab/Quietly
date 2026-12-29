#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:mutationModule = Import-QuietTestLibrary -Name 'Invoke-ScriptsMutation'
    $script:moduleName = $script:mutationModule.Name
    $script:operators = @('ArithmeticOperator', 'BinaryOperator', 'BitwiseOperator', 'BooleanLiteral', 'CaseSensitivity', 'ComparisonOperator', 'ConditionalBoundary', 'ConditionForcing', 'NegationRemoval', 'NumberBoundary', 'NumberLiteral', 'ReturnValue', 'StringLiteral', 'StringOperatorRemoval')
    # A workspace whose modules each have one unit test file, and a valid PSMutant configuration of them. Sign's tests
    # read build/pins.json, named in _inputs.
    $script:newWorkspace = {
        param([string[]]$Names = @('Sign', 'Twin'))
        $root = [IO.Path]::Combine($TestDrive, 'ws-' + [guid]::NewGuid().ToString('N'))
        $tests = [ordered]@{}
        foreach ($name in $Names) {
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'scripts', 'lib', "$name.psm1")) "function Get-$name { 1 }`n"
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'test', 'scripts', 'unit', 'lib', "$name.Tests.ps1")) "# fixture`n"
            $tests["scripts/lib/$name.psm1"] = @("test/scripts/unit/lib/$name.Tests.ps1")
        }
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'build', 'pins.json')) "{}`n"
        $document = [ordered]@{
            '_comment' = 'fixture'; mutate = @($Names | ForEach-Object { "scripts/lib/$_.psm1" }); tests = $tests; operators = $script:operators
            sandboxSubtrees = @('scripts', 'test/scripts', '.wsl'); coveredLinesOnly = $true; thresholds = [ordered]@{ high = 100; low = 100; break = 100 }
            reportPath = 'artifacts/script-mutation/report.json'
            '_inputs' = [ordered]@{ 'scripts/lib/Sign.psm1' = @('build/**') }
        }
        $config = [IO.Path]::Combine($root, 'test', 'scripts', 'psmutant.config.json')
        [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $document -Depth 6))
        [pscustomobject]@{ Root = $root; Config = $config; Run = [IO.Path]::Combine($root, 'run'); Cache = [IO.Path]::Combine($root, 'cache') }
    }
    # A full PSMutant report of the given per-file rows.
    $script:newReport = {
        param([object[]]$Rows, [object[]]$Mutants = @(), [int]$Uncovered = 0, [int]$Reused = 0)
        $sum = { param($Name) [int](($Rows | ForEach-Object { $_[$Name] } | Measure-Object -Sum).Sum) }
        $total = & $sum 'total'
        [ordered]@{
            mutationScore = if ($total) { [Math]::Round(100 * (& $sum 'killed') / $total, 2) } else { 100 }
            total = $total; killed = (& $sum 'killed'); survived = (& $sum 'survived'); timedOut = (& $sum 'timedOut')
            skippedAsUncovered = $Uncovered; reused = $Reused; staleEquivalents = @(); runtimeErrors = 0; perFile = @($Rows); mutants = @($Mutants)
        }
    }
    $script:row = {
        param([string]$File, [int]$Killed, [int]$Survived = 0, [int]$TimedOut = 0)
        [ordered]@{ file = $File; score = [Math]::Round(100 * $Killed / ($Killed + $Survived), 2); killed = $Killed; survived = $Survived; total = $Killed + $Survived; timedOut = $TimedOut }
    }
}

Describe 'Test-QuietScriptsMutationWindowsHost' {
    It 'tells whether this process runs on Windows' {
        & $script:mutationModule { Test-QuietScriptsMutationWindowsHost } | Should -Be $IsWindows
    }
}

Describe 'Get-QuietScriptsMutationTemporaryDirectory' {
    # One separator and 'tmp' follow the run directory: 52 letters after the root give a 57-byte directory.
    It 'keeps <Case>' -ForEach @(
        @{ Case = 'the run''s own directory on Windows, however long'; Run = '/' + ('a' * 200); Windows = $true }
        @{ Case = 'a Unix directory of 57 bytes, the longest that leaves room for a pipe socket'; Run = '/' + ('a' * 52); Windows = $false }
    ) {
        & $script:mutationModule { param($Run, $Windows) Get-QuietScriptsMutationTemporaryDirectory -RunDirectory $Run -Windows $Windows } $Run $Windows |
            Should -BeExactly ([IO.Path]::Combine($Run, 'tmp'))
    }

    It 'moves <Case> to a short directory named after the run' -ForEach @(
        @{ Case = 'a Unix directory of 58 bytes'; Run = '/' + ('a' * 53); Expected = '/tmp/quietly-mutation-756ccc4bfe6af954' }
        @{ Case = 'a Unix directory of 32 characters but 59 bytes'; Run = '/' + ([string][char]0xE9 * 27); Expected = '/tmp/quietly-mutation-dec9ce3b65457f45' }
    ) {
        & $script:mutationModule { param($Run) Get-QuietScriptsMutationTemporaryDirectory -RunDirectory $Run -Windows $false } $Run |
            Should -BeExactly $Expected
    }
}

Describe 'Get-QuietScriptsMutationRandom' {
    It 'draws from the minimum, included, to the maximum, excluded' {
        & $script:mutationModule { Get-QuietScriptsMutationRandom -Minimum 5 -Maximum 6 } | Should -Be 5
    }
}
Describe 'Resolve-QuietScriptsMutationWorkers' {
    It 'keeps a requested count of <Workers> on <Processors> processors' -ForEach @(
        @{ Workers = 7; Processors = 2 }
        @{ Workers = 1; Processors = 64 }
        @{ Workers = 64; Processors = 1 }
    ) {
        Resolve-QuietScriptsMutationWorkers -Workers $Workers -ProcessorCount $Processors | Should -Be $Workers
    }

    It 'uses <Expected> workers on <Processors> processors when the count is automatic' -ForEach @(
        @{ Processors = 1; Expected = 1 }
        @{ Processors = 2; Expected = 1 }
        @{ Processors = 3; Expected = 2 }
        @{ Processors = 4; Expected = 3 }
        @{ Processors = 5; Expected = 4 }
        @{ Processors = 12; Expected = 4 }
        @{ Processors = 4096; Expected = 4 }
    ) {
        Resolve-QuietScriptsMutationWorkers -Workers 0 -ProcessorCount $Processors | Should -Be $Expected
    }

    It 'defaults to the automatic count of this host' {
        Resolve-QuietScriptsMutationWorkers | Should -Be ([Math]::Max(1, [Math]::Min(4, [Environment]::ProcessorCount - 1)))
    }
}

Describe 'Invoke-QuietScriptInvokeScriptsMutation' {
    BeforeEach {
        $script:fixture = & $script:newWorkspace
        $script:hostLines = [Collections.Generic.List[string]]::new()
        $script:workerState = 'Success'
        $script:workerReport = & $script:newReport @((& $script:row 'scripts/lib/Sign.psm1' 4), (& $script:row 'scripts/lib/Twin.psm1' 3))
        $script:workerJournal = $null
        $script:seen = $null
        Mock Write-Host -ModuleName $script:moduleName { $script:hostLines.Add([string]$Object) }
        Mock Initialize-QuietTestTools -ModuleName $script:moduleName { [pscustomobject]@{ PesterModulePath = 'C:/tools/Pester/Pester.psd1'; PSMutantModulePath = 'C:/tools/PSMutant/PSMutant.psd1' } }
        # Never touch the real Defender preferences, even from an elevated session.
        Mock Enter-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName { $null }
        Mock Exit-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName {}
        Mock Test-QuietScriptsMutationWindowsHost -ModuleName $script:moduleName { $true }
        Mock Invoke-QuietScriptsSupervisedWorker -ModuleName $script:moduleName {
            $report = [IO.Path]::Combine($RunDirectory, 'report.json')
            $script:seen = [pscustomobject]@{
                Request = Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json
                Config = Get-Content -LiteralPath ([IO.Path]::Combine($RunDirectory, 'psmutant.config.json')) -Raw | ConvertFrom-Json -AsHashtable
                Previous = if ([IO.File]::Exists($report)) { [IO.File]::ReadAllText($report) } else { $null }
                TempExists = [IO.Directory]::Exists([IO.Path]::Combine($RunDirectory, 'tmp'))
                RequestTempExists = [IO.Directory]::Exists((Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json).TempDirectory)
                Environment = @('TEMP', 'TMP', 'TMPDIR' | ForEach-Object { [Environment]::GetEnvironmentVariable($_) })
                ModulePath = $ModulePath; WorkerFunction = $WorkerFunction; WorkspaceRoot = $WorkspaceRoot; Headless = [bool]$Headless; TimeoutSeconds = $TimeoutSeconds
            }
            if ($null -ne $script:workerReport) { [IO.File]::WriteAllText($report, ($script:workerReport | ConvertTo-Json -Depth 6)) }
            if ($null -ne $script:workerJournal) { [IO.File]::WriteAllText([IO.Path]::Combine($RunDirectory, 'mutants.jsonl'), (@($script:workerJournal | ForEach-Object { ConvertTo-Json -InputObject $_ -Compress }) -join "`n") + "`n") }
            [pscustomobject]@{ State = [pscustomobject]@{ State = $script:workerState } }
        }
        $script:common = @{ WorkspaceRoot = $fixture.Root; ConfigPath = $fixture.Config; Headless = $true; Seed = 4242; RunDirectory = $fixture.Run; CacheDirectory = $fixture.Cache }
        $script:slots = { @(if ([IO.Directory]::Exists($fixture.Cache)) { [IO.Directory]::GetDirectories($fixture.Cache) }) }
    }

    It 'writes the PSMutant configuration and the request of the selected modules, then supervises the worker' {
        $script:workerReport = & $script:newReport @((& $script:row 'scripts/lib/Twin.psm1' 3))
        $result = Invoke-QuietScriptInvokeScriptsMutation @common -Target Twin -Workers 3 -TimeoutSeconds 900 -Offline
        Should -Invoke Initialize-QuietTestTools -ModuleName $script:moduleName -Times 1 -Exactly -ParameterFilter { ($Tool -join ',') -ceq 'pester,psmutant' -and $Offline -and $WorkspaceRoot -ceq $script:fixture.Root -and [string]::IsNullOrEmpty($OutputDirectory) }
        $config = $script:seen.Config
        $config['mutate'] | Should -Be @('scripts/lib/Twin.psm1')
        @($config['tests'].Keys) | Should -Be @('scripts/lib/Twin.psm1')
        $config['tests']['scripts/lib/Twin.psm1'] | Should -Be @('test/scripts/unit/lib/Twin.Tests.ps1')
        $config['operators'] | Should -Be $script:operators
        $config['workers'] | Should -Be 3
        $config['runTimeoutSeconds'] | Should -Be 900
        $config['reportPath'] | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'report.json'))
        @($config.Keys | Where-Object { $_.StartsWith('_') }).Count | Should -Be 0
        $request = $script:seen.Request
        $request.WorkspaceRoot | Should -BeExactly $fixture.Root
        $request.RunDirectory | Should -BeExactly $fixture.Run
        $request.TempDirectory | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'tmp'))
        $request.ConfigPath | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'psmutant.config.json'))
        $request.Seed | Should -Be 4242
        $request.PesterModulePath | Should -BeExactly 'C:/tools/Pester/Pester.psd1'
        $request.PSMutantModulePath | Should -BeExactly 'C:/tools/PSMutant/PSMutant.psd1'
        $request.Incremental | Should -BeTrue
        $request.ResumeFrom | Should -BeExactly ''
        @($request.Modules) | Should -Be @('Twin')
        $script:seen.TempExists | Should -BeTrue
        $script:seen.WorkerFunction | Should -BeExactly 'Invoke-QuietScriptsMutationWorker'
        $script:seen.ModulePath | Should -BeExactly $script:mutationModule.Path
        $script:seen.WorkspaceRoot | Should -BeExactly $fixture.Root
        $script:seen.Headless | Should -BeTrue
        $script:seen.TimeoutSeconds | Should -Be 1500
        [IO.Directory]::Exists([IO.Path]::Combine($fixture.Run, 'tmp')) | Should -BeFalse
        $script:hostLines | Should -Contain "Scripts mutation: modules=Twin workers=3 seed=4242 cache=empty run=$($fixture.Run)"
        $result.State | Should -BeExactly 'Success'
        $result.Passed | Should -BeTrue
        $result.ExitCode | Should -Be 0
        $result.Seed | Should -Be 4242
        $result.Cache | Should -BeExactly 'empty'
        $result.Report | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'report.json'))
        $result.Markdown | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'report.md'))
        [IO.File]::ReadAllText($result.Markdown) | Should -Match '\A# Script mutation \(PSMutant\)\n\nPassed: state Success'
        [IO.File]::ReadAllBytes($result.Markdown)[0] | Should -Be ([byte][char]'#') -Because 'report.md has no byte order mark'
        @($result.Files.Name) | Should -Be @('Twin')
        $result.Result | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'result.json'))
        $judged = Get-Content -LiteralPath $result.Result -Raw | ConvertFrom-Json
        @($judged.PSObject.Properties.Name) | Should -Be @('SchemaVersion', 'State', 'Seed', 'Modules', 'Passed', 'Reasons', 'Score', 'Total', 'Killed', 'Survived', 'TimedOut', 'Uncovered', 'Equivalent', 'Reused', 'Files', 'Survivors', 'Expected')
        $judged.Expected | Should -BeNullOrEmpty -Because 'a complete report expects no more mutants than it judged'
        $judged.SchemaVersion, $judged.State, $judged.Seed, $judged.Passed, $judged.Score, $judged.Total, $judged.Killed, $judged.Survived | Should -Be @(1, 'Success', 4242, $true, 100, 3, 3, 0)
        @($judged.Modules) | Should -Be @('Twin')
        @($judged.Reasons).Count | Should -Be 0
        $judged.Files[0].Name, $judged.Files[0].File, $judged.Files[0].Score | Should -Be @('Twin', 'scripts/lib/Twin.psm1', 100)
    }

    It 'records a failed gate, its reasons and its survivors in result.json' {
        $mutant = [ordered]@{ Id = 4; Function = 'Get-Sign'; File = 'scripts/lib/Sign.psm1'; Line = 3; Operator = 'StringLiteral'; Description = "'zero' -> ''"; Status = 'Survived'; KilledBy = $null }
        $script:workerReport = & $script:newReport @((& $script:row 'scripts/lib/Sign.psm1' 1 1)) @($mutant)
        $script:workerState = 'Failed'
        $result = Invoke-QuietScriptInvokeScriptsMutation @common
        $judged = Get-Content -LiteralPath $result.Result -Raw | ConvertFrom-Json
        $judged.State, $judged.Passed | Should -Be @('Failed', $false)
        @($judged.Reasons) | Should -Be @('Sign 50 %, 1 survived')
        @($judged.Survivors).Count | Should -Be 1
        $judged.Survivors[0].Line | Should -Be 3
        $script:hostLines | Should -Contain "Survivor: scripts/lib/Sign.psm1:3 StringLiteral 'zero' -> ''"
        @($script:hostLines | Where-Object { $_ -like 'Declared equivalent:*' }).Count | Should -Be 0
    }

    It 'prints no survivor for a passed run whose surviving mutants are all declared equivalent, and counts them' {
        [IO.File]::WriteAllText([IO.Path]::Combine($fixture.Root, 'scripts', 'lib', 'Sign.psm1'), "# PSMutant-Equivalent: 1 -> 0: a proof of the fixture.`nfunction Get-Sign { 1 }`n")
        $mutant = [ordered]@{ Id = 4; Function = 'Get-Sign'; File = 'scripts/lib/Sign.psm1'; Line = 2; Operator = 'NumberLiteral'; Description = '1 -> 0'; Status = 'Survived'; KilledBy = @() }
        $script:workerReport = & $script:newReport @((& $script:row 'scripts/lib/Sign.psm1' 4)) @($mutant)
        $script:workerReport.declaredEquivalent = 1
        $result = Invoke-QuietScriptInvokeScriptsMutation @common
        $result.Passed | Should -BeTrue
        @($script:hostLines | Where-Object { $_ -like 'Survivor:*' }).Count | Should -Be 0
        $script:hostLines | Should -Contain 'Declared equivalent: 1 surviving mutants, each with a written proof, are not counted'
        $judged = Get-Content -LiteralPath $result.Result -Raw | ConvertFrom-Json
        $judged.Survived, $judged.Equivalent, @($judged.Survivors).Count | Should -Be @(0, 1, 0)
        [IO.File]::ReadAllText($result.Markdown) | Should -Not -Match 'Survivors'
    }

    It 'records a crash without a report as a failed result' {
        $script:workerReport = $null; $script:workerState = 'Crash'
        $judged = Get-Content -LiteralPath (Invoke-QuietScriptInvokeScriptsMutation @common -ErrorAction Stop).Result -Raw | ConvertFrom-Json
        $judged.State, $judged.Passed, $judged.Total | Should -Be @('Crash', $false, 0)
        @($judged.Reasons) | Should -Be @('no report')
        @($judged.Modules) | Should -Be @('Sign', 'Twin')
    }

    It 'judges the verdicts a stopped worker journaled when PSMutant wrote no report, and never passes' {
        $script:workerReport = $null; $script:workerState = 'Timeout'
        $script:workerJournal = @(
            [ordered]@{ Index = 1; Total = 4; Verdict = 'Killed'; File = 'Sign.psm1'; Line = 1; Description = '1 -> 2' }
            [ordered]@{ Index = 2; Total = 4; Verdict = 'Survived'; File = 'Twin.psm1'; Line = 1; Description = '1 -> 0' }
        )
        $result = Invoke-QuietScriptInvokeScriptsMutation @common
        $result.State, $result.Passed, $result.ExitCode | Should -Be @('Timeout', $false, 1)
        $judged = Get-Content -LiteralPath $result.Result -Raw | ConvertFrom-Json
        $judged.Passed, $judged.Expected, $judged.Total, $judged.Killed, $judged.Survived | Should -Be @($false, 4, 2, 1, 1)
        @($judged.Reasons) | Should -Be @('no report', 'stopped after 2 of 4 mutants: their verdicts come from mutants.jsonl, without a score', 'Twin, 1 survived')
        $judged.Survivors[0].File, $judged.Survivors[0].Line, $judged.Survivors[0].Description | Should -Be @('scripts/lib/Twin.psm1', 1, '1 -> 0')
        $script:hostLines | Should -Contain 'Mutation score: Sign partial mutants=1 killed=1 timeout=0 survived=0'
        $script:hostLines | Should -Contain 'Mutation score: Twin partial mutants=1 killed=0 timeout=0 survived=1'
        [IO.File]::ReadAllText($result.Markdown) | Should -Match '\| Twin \| partial \| 1 \| 0 \| 0 \| 1 \|'
        @(& $script:slots).Count | Should -Be 0 -Because 'a journal never seeds the next run'
    }

    It 'judges PSMutant''s report, not the journal, when the run wrote both' {
        $script:workerJournal = @([ordered]@{ Index = 1; Total = 9; Verdict = 'Survived'; File = 'Twin.psm1'; Line = 1; Description = '1 -> 0' })
        $judged = Get-Content -LiteralPath (Invoke-QuietScriptInvokeScriptsMutation @common).Result -Raw | ConvertFrom-Json
        $judged.Passed, $judged.Total, $judged.Survived | Should -Be @($true, 7, 0)
        $judged.Expected | Should -BeNullOrEmpty
    }

    It 'selects every module in configuration order, with the automatic worker count' {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        $script:seen.Config['mutate'] | Should -Be @('scripts/lib/Sign.psm1', 'scripts/lib/Twin.psm1')
        $script:seen.Config['workers'] | Should -Be (Resolve-QuietScriptsMutationWorkers -Workers 0)
        @($script:seen.Request.Modules) | Should -Be @('Sign', 'Twin')
    }

    It 'reads the pinned tools from -ToolsDirectory, resolved against the current location' {
        Push-Location -LiteralPath $fixture.Root
        try { $null = Invoke-QuietScriptInvokeScriptsMutation @common -ToolsDirectory 'tools' } finally { Pop-Location }
        Should -Invoke Initialize-QuietTestTools -ModuleName $script:moduleName -Times 1 -Exactly -ParameterFilter { $OutputDirectory -ceq [IO.Path]::Combine($script:fixture.Root, 'tools') -and !$Offline }
    }

    It 'saves a complete report in the slot of its selection and restores it into the next run' {
        $first = Invoke-QuietScriptInvokeScriptsMutation @common
        $first.Cache | Should -BeExactly 'empty'
        $script:seen.Previous | Should -BeNullOrEmpty
        $slot = @(& $script:slots)
        $slot.Count | Should -Be 1
        $selection = [Text.Encoding]::UTF8.GetBytes("scripts/lib/Sign.psm1`nscripts/lib/Twin.psm1")
        [IO.Path]::GetFileName($slot[0]) | Should -BeExactly ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($selection)).Substring(0, 16).ToLowerInvariant())
        [IO.File]::ReadAllText([IO.Path]::Combine($slot[0], 'report.json')) | Should -BeExactly ([IO.File]::ReadAllText($first.Report))
        $inputs = Get-Content -LiteralPath ([IO.Path]::Combine($slot[0], 'inputs.json')) -Raw | ConvertFrom-Json
        $inputs.Selection | Should -BeExactly "scripts/lib/Sign.psm1`nscripts/lib/Twin.psm1"
        @($inputs.Inputs.PSObject.Properties.Name) | Should -Be @('scripts/lib/Sign.psm1', 'scripts/lib/Twin.psm1')
        $saved = [IO.File]::ReadAllText($first.Report)

        $script:workerReport.killed = 99
        $second = Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-2'))
        $second.Cache | Should -BeExactly 'restored'
        $script:seen.Request.Incremental | Should -BeTrue
        $script:seen.Previous | Should -BeExactly $saved
        $script:hostLines | Should -Contain "Scripts mutation: modules=Sign,Twin workers=$(Resolve-QuietScriptsMutationWorkers) seed=4242 cache=restored run=$([IO.Path]::Combine($fixture.Root, 'run-2'))"
        (Get-Content -LiteralPath ([IO.Path]::Combine($slot[0], 'report.json')) -Raw | ConvertFrom-Json).killed | Should -Be 99
    }

    It 'keeps another slot for another selection' {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        $script:workerReport = & $script:newReport @((& $script:row 'scripts/lib/Sign.psm1' 4))
        $single = Invoke-QuietScriptInvokeScriptsMutation @common -Target Sign -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-2'))
        $single.Cache | Should -BeExactly 'empty'
        @(& $script:slots).Count | Should -Be 2
        $again = Invoke-QuietScriptInvokeScriptsMutation @common -Target Sign -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-3'))
        $again.Cache | Should -BeExactly 'restored'
    }

    It 'drops the previous report when a file that _inputs names <Case>' -ForEach @(
        @{ Case = 'changes'; Change = { param($Root) [IO.File]::WriteAllText([IO.Path]::Combine($Root, 'build', 'pins.json'), "{`"a`":1}`n") } }
        @{ Case = 'appears'; Change = { param($Root) $null = New-QuietTestFile ([IO.Path]::Combine($Root, 'build', 'more', 'extra.json')) "{}`n" } }
        @{ Case = 'disappears'; Change = { param($Root) [IO.File]::Delete([IO.Path]::Combine($Root, 'build', 'pins.json')) } }
    ) {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        & $Change $fixture.Root
        $result = Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-2'))
        $result.Cache | Should -BeExactly 'stale'
        $script:seen.Previous | Should -BeNullOrEmpty
        $script:seen.Request.Incremental | Should -BeTrue
        $third = Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-3'))
        $third.Cache | Should -BeExactly 'restored' -Because 'the second run saved the report of the new inputs'
        @($script:hostLines | Where-Object { $_ -ceq 'Mutation cache: an _inputs file changed since the previous report; every mutant runs' }).Count | Should -Be 1 -Because 'only the stale run says so'
    }

    It 'drops the previous report when a fingerprint differs only in case' {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        $inputs = [IO.Path]::Combine(@(& $script:slots)[0], 'inputs.json')
        $original = [IO.File]::ReadAllText($inputs)
        [IO.File]::WriteAllText($inputs, ($original -creplace '"scripts/lib/Sign.psm1": "([0-9a-f]{64})"', { '"scripts/lib/Sign.psm1": "' + $_.Groups[1].Value.ToUpperInvariant() + '"' }))
        [IO.File]::ReadAllText($inputs) | Should -Not -BeExactly $original
        [string]::Equals([IO.File]::ReadAllText($inputs), $original, [StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
        (Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-2'))).Cache | Should -BeExactly 'stale'
    }

    It 'never judges the restored previous report of a run that wrote none' {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        $saved = [IO.File]::ReadAllText([IO.Path]::Combine(@(& $script:slots)[0], 'report.json'))
        $script:workerReport = $null; $script:workerState = 'Crash'
        $result = Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-2'))
        $result.Cache | Should -BeExactly 'restored'
        $result.ExitCode | Should -Be 1
        @($result.Files).Count | Should -Be 0
        $script:hostLines | Should -Contain 'Mutation report: PSMutant wrote none; the previous report restored from the cache is not judged'
        $script:hostLines | Should -Contain 'Mutation gate: no report'
        @($script:hostLines | Where-Object { $_ -like 'Mutation score:*' }).Count | Should -Be 2 -Because 'only the first run printed scores'
        [IO.File]::ReadAllText([IO.Path]::Combine(@(& $script:slots)[0], 'report.json')) | Should -BeExactly $saved
    }

    It 'does not hash a report unless a cached report was restored' {
        Mock Get-FileHash -ModuleName $script:moduleName -ParameterFilter { [IO.Path]::GetFileName($LiteralPath) -ceq 'report.json' } { throw 'UnexpectedReportHash' }
        (Invoke-QuietScriptInvokeScriptsMutation @common).Passed | Should -BeTrue
        Should -Invoke Get-FileHash -ModuleName $script:moduleName -Exactly -Times 0 -ParameterFilter { [IO.Path]::GetFileName($LiteralPath) -ceq 'report.json' }
    }

    It 'requires exact equality between the restored and current hashes' {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        $script:hashes = [Collections.Generic.Queue[string]]::new()
        $script:hashes.Enqueue('a'*64)
        $script:hashes.Enqueue('A'*64)
        Mock Get-FileHash -ModuleName $script:moduleName -ParameterFilter { [IO.Path]::GetFileName($LiteralPath) -ceq 'report.json' } { [pscustomobject]@{Hash=$script:hashes.Dequeue()} }
        $result = Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory ([IO.Path]::Combine($fixture.Root, 'rewritten'))
        $result.Cache | Should -BeExactly 'restored'
        $result.Passed | Should -BeTrue
        $script:hashes.Count | Should -Be 0
    }

    It 'judges the report PSMutant rewrote over the restored one' {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        $script:workerState = 'Failed'
        $script:workerReport = & $script:newReport @((& $script:row 'scripts/lib/Sign.psm1' 4), (& $script:row 'scripts/lib/Twin.psm1' 1 1))
        $result = Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-2'))
        @($result.Files.Score) | Should -Be @(100, 50)
        $script:hostLines | Should -Not -Contain 'Mutation report: PSMutant wrote none; the previous report restored from the cache is not judged'
    }

    It 'treats a slot without its fingerprints as empty' {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        [IO.File]::Delete([IO.Path]::Combine(@(& $script:slots)[0], 'inputs.json'))
        (Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-2'))).Cache | Should -BeExactly 'empty'
        $script:seen.Previous | Should -BeNullOrEmpty
    }

    It 'neither reads nor writes the cache, and runs without -Incremental, with -NoCache' {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        $before = [IO.File]::ReadAllText([IO.Path]::Combine(@(& $script:slots)[0], 'report.json'))
        $script:workerReport.killed = 99
        $result = Invoke-QuietScriptInvokeScriptsMutation @common -NoCache -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-2'))
        $result.Cache | Should -BeExactly 'off'
        $script:seen.Request.Incremental | Should -BeFalse
        $script:seen.Previous | Should -BeNullOrEmpty
        [IO.File]::ReadAllText([IO.Path]::Combine(@(& $script:slots)[0], 'report.json')) | Should -BeExactly $before
    }

    It 'runs every mutant, incrementally, then saves the new report, with -RefreshCache' {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        $script:workerReport.killed = 99
        $result = Invoke-QuietScriptInvokeScriptsMutation @common -RefreshCache -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-2'))
        $result.Cache | Should -BeExactly 'refresh'
        $script:seen.Previous | Should -BeNullOrEmpty
        $script:seen.Request.Incremental | Should -BeTrue
        $script:hostLines | Should -Contain "Scripts mutation: modules=Sign,Twin workers=$(Resolve-QuietScriptsMutationWorkers) seed=4242 cache=refresh run=$([IO.Path]::Combine($fixture.Root, 'run-2'))"
        @(& $script:slots).Count | Should -Be 1
        (Get-Content -LiteralPath ([IO.Path]::Combine(@(& $script:slots)[0], 'report.json')) -Raw | ConvertFrom-Json).killed | Should -Be 99
        (Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory ([IO.Path]::Combine($fixture.Root, 'run-3'))).Cache | Should -BeExactly 'restored'
    }

    It 'saves <Case> and exits with <ExitCode>' -ForEach @(
        @{ Case = 'the report of a failed gate'; State = 'Failed'; Mode = $null; NoReport = $false; Saved = $true; ExitCode = 1 }
        @{ Case = 'nothing for a partial report'; State = 'Crash'; Mode = 'Partial'; NoReport = $false; Saved = $false; ExitCode = 1 }
        @{ Case = 'nothing for a partial failed run'; State = 'Failed'; Mode = 'Partial'; NoReport = $false; Saved = $false; ExitCode = 1 }
        @{ Case = 'nothing for a mis-cased success'; State = 'success'; Mode = $null; NoReport = $false; Saved = $false; ExitCode = 1 }
        @{ Case = 'nothing for a timed-out worker'; State = 'Timeout'; Mode = $null; NoReport = $false; Saved = $false; ExitCode = 1 }
        @{ Case = 'nothing for a crashed worker'; State = 'Crash'; Mode = $null; NoReport = $false; Saved = $false; ExitCode = 1 }
        @{ Case = 'nothing without a report'; State = 'Failed'; Mode = $null; NoReport = $true; Saved = $false; ExitCode = 1 }
    ) {
        $script:workerState = $State
        if ($Mode) { $script:workerReport.mode = $Mode }
        if ($NoReport) { $script:workerReport = $null }
        $result = Invoke-QuietScriptInvokeScriptsMutation @common
        $result.ExitCode | Should -Be $ExitCode
        $result.Passed | Should -BeFalse
        $result.State | Should -BeExactly $State
        @(& $script:slots).Count | Should -Be ([int]$Saved)
        [IO.File]::Exists($result.Markdown) | Should -BeTrue
    }

    It 'fails a successful worker whose report misses the gate' {
        $script:workerReport = & $script:newReport @((& $script:row 'scripts/lib/Sign.psm1' 4), (& $script:row 'scripts/lib/Twin.psm1' 1 1))
        $result = Invoke-QuietScriptInvokeScriptsMutation @common
        $result.State | Should -BeExactly 'Success'
        $result.Passed | Should -BeFalse
        $result.ExitCode | Should -Be 1
    }

    It 'prints the score of every module, the survivors, the mutants not covered, the reused verdicts and the reasons' {
        $mutant = [ordered]@{ Id = 4; Function = 'Get-Sign'; File = 'scripts/lib/Sign.psm1'; Line = 3; Operator = 'StringLiteral'; Description = "'zero' -> ''"; Status = 'Survived'; KilledBy = $null }
        $script:workerReport = & $script:newReport @((& $script:row 'scripts/lib/Sign.psm1' 1 1)) @($mutant) 2 1
        $result = Invoke-QuietScriptInvokeScriptsMutation @common
        $result.Uncovered | Should -Be 2
        $result.Reused | Should -Be 1
        $result.Score | Should -Be 50
        $script:hostLines | Should -Contain 'Mutation score: Sign 50 % mutants=2 killed=1 timeout=0 survived=1'
        $script:hostLines | Should -Contain 'Mutation score: Twin no mutant mutants=0 killed=0 timeout=0 survived=0'
        $script:hostLines | Should -Contain "Survivor: scripts/lib/Sign.psm1:3 StringLiteral 'zero' -> ''"
        $script:hostLines | Should -Contain 'Not covered: 2 mutants on lines that the tests of their module never run, or on a param() line alone'
        $script:hostLines | Should -Contain 'Reused: 1 verdicts of files whose key did not change'
        $script:hostLines | Should -Contain 'Mutation gate: Sign 50 %, 1 survived'
    }

    It 'prints neither the uncovered nor the reused line when there are none' {
        $null = Invoke-QuietScriptInvokeScriptsMutation @common
        @($script:hostLines | Where-Object { $_ -like 'Not covered:*' -or $_ -like 'Reused:*' -or $_ -like 'Mutation gate:*' -or $_ -like 'Survivor:*' }).Count | Should -Be 0
    }

    It 'rejects <Case> before preparing any tool' -ForEach @(
        @{ Case = 'an unknown target'; Arguments = @{ Target = @('Sign', 'Nope') }; Expected = 'ScriptMutationTargetUnknown: Nope' }
        @{ Case = 'a missing configuration'; Arguments = @{ ConfigPath = 'missing.json' }; Expected = 'ScriptMutationConfigMissing: *missing.json' }
        @{ Case = 'a resumed run without a report'; Arguments = @{ Resume = 'nowhere' }; Expected = 'ScriptMutationResumeInvalid: *nowhere' }
        @{ Case = '-RefreshCache with -NoCache'; Arguments = @{ RefreshCache = $true; NoCache = $true }; Expected = 'ScriptMutationCacheOptionsConflict' }
        @{ Case = '-RefreshCache with -Resume'; Arguments = @{ RefreshCache = $true; Resume = 'nowhere' }; Expected = 'ScriptMutationCacheOptionsConflict' }
    ) {
        $options = $common.Clone(); foreach ($key in $Arguments.Keys) { $options[$key] = $Arguments[$key] }
        { Invoke-QuietScriptInvokeScriptsMutation @options } | Should -Throw -ExpectedMessage $Expected
        Should -Invoke Initialize-QuietTestTools -ModuleName $script:moduleName -Times 0 -Exactly
        [IO.Directory]::Exists($fixture.Run) | Should -BeFalse
    }

    It 'gives PSMutant the temporary directory that its pipe sockets can live in, then deletes it' {
        Mock Test-QuietScriptsMutationWindowsHost -ModuleName $script:moduleName { $false }
        $short = [IO.Path]::Combine($TestDrive, 'short-' + [guid]::NewGuid().ToString('N'))
        Mock Get-QuietScriptsMutationTemporaryDirectory -ModuleName $script:moduleName { $short }.GetNewClosure()
        $result = Invoke-QuietScriptInvokeScriptsMutation @common
        $result.State | Should -BeExactly 'Success'
        Should -Invoke Get-QuietScriptsMutationTemporaryDirectory -ModuleName $script:moduleName -Times 1 -Exactly -ParameterFilter { $RunDirectory -ceq $script:fixture.Run -and $Windows -eq $false }
        $script:seen.Request.TempDirectory | Should -BeExactly $short
        $script:seen.RequestTempExists | Should -BeTrue
        $script:seen.TempExists | Should -BeFalse -Because 'the run directory holds no tmp of its own then'
        [IO.Directory]::Exists($short) | Should -BeFalse
    }

    It 'starts the worker with the temporary directory of the run, then restores its own: <Case>' -ForEach @(
        @{ Case = 'variables that were set'; Set = $true }
        @{ Case = 'variables that were not'; Set = $false }
    ) {
        $names = 'TEMP', 'TMP', 'TMPDIR'
        $Before = @($names | ForEach-Object { if ($Set) { [IO.Path]::Combine($TestDrive, "before-$_") } else { $null } })
        $saved = @($names | ForEach-Object { [Environment]::GetEnvironmentVariable($_) })
        try {
            for ($index = 0; $index -lt 3; $index++) { [Environment]::SetEnvironmentVariable($names[$index], $(if ($Set) { $Before[$index] } else { [NullString]::Value })) }
            $null = Invoke-QuietScriptInvokeScriptsMutation @common
            $after = @($names | ForEach-Object { [Environment]::GetEnvironmentVariable($_) })
        } finally {
            for ($index = 0; $index -lt 3; $index++) { [Environment]::SetEnvironmentVariable($names[$index], $(if ($null -eq $saved[$index]) { [NullString]::Value } else { $saved[$index] })) }
        }
        $temporary = [IO.Path]::Combine($fixture.Run, 'tmp')
        $script:seen.Environment | Should -Be @($temporary, $temporary, $temporary) -Because 'on Unix the pipe directory is read when the process starts'
        $after | Should -Be $Before
    }

    It 'refuses a visible monitor outside Windows before preparing any tool' {
        Mock Test-QuietScriptsMutationWindowsHost -ModuleName $script:moduleName { $false }
        $options = $common.Clone(); $options.Headless = $false
        { Invoke-QuietScriptInvokeScriptsMutation @options } | Should -Throw -ExpectedMessage 'Use the Windows host launcher for a visible local monitor; Headless is reserved for CI.'
        Should -Invoke Initialize-QuietTestTools -ModuleName $script:moduleName -Times 0 -Exactly
    }

    It 'rejects an existing run directory' {
        $null = [IO.Directory]::CreateDirectory($fixture.Run)
        { Invoke-QuietScriptInvokeScriptsMutation @common } | Should -Throw -ExpectedMessage 'TestRunDirectoryExists'
        Should -Invoke Invoke-QuietScriptsSupervisedWorker -ModuleName $script:moduleName -Times 0 -Exactly
    }

    It 'resolves a relative run directory against the current location' {
        Push-Location -LiteralPath $fixture.Root
        try { $result = Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory 'relative-run' } finally { Pop-Location }
        $result.RunDirectory | Should -BeExactly ([IO.Path]::Combine($fixture.Root, 'relative-run'))
    }

    It 'generates a seed and places the run and the cache under the workspace by default' {
        Mock Get-QuietReportRoot -ModuleName $script:moduleName { [IO.Path]::Combine($WorkspaceRoot, 'reports', $Category) }
        Mock Get-QuietScriptsMutationRandom -ModuleName $script:moduleName { 777 }
        # From the fixture, so a mutant that resolves a default path against the current location writes nothing here.
        Push-Location -LiteralPath $fixture.Root
        try { $result = Invoke-QuietScriptInvokeScriptsMutation -WorkspaceRoot $fixture.Root -ConfigPath $fixture.Config -Headless } finally { Pop-Location }
        $result.Seed | Should -Be 777
        Should -Invoke Get-QuietScriptsMutationRandom -ModuleName $script:moduleName -Times 1 -Exactly -ParameterFilter { $Minimum -eq 1 -and $Maximum -eq [int]::MaxValue }
        $script:seen.Request.Seed | Should -Be $result.Seed
        [IO.Path]::GetDirectoryName($result.RunDirectory) | Should -BeExactly ([IO.Path]::Combine($fixture.Root, 'reports', 'scripts-mutation'))
        [IO.Path]::GetFileName($result.RunDirectory) | Should -Match '\A\d{8}-\d{6}-[0-9a-f]{6}\z'
        @([IO.Directory]::GetDirectories([IO.Path]::Combine($fixture.Root, '.cache', 'script-mutation'))).Count | Should -Be 1
    }

    Context 'Defender exclusion' {
        It 'excludes the temporary directory, deletes it, then removes the exclusion' {
            $script:excluded = $null; $script:existedAtExit = $null
            Mock Enter-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName { $script:excluded = [pscustomobject]@{ Path = $Path; StaleRoot = $StaleRoot; Prompt = [bool]$AllowElevationPrompt }; [pscustomobject]@{ Path = $Path; Guardian = 42 } }
            Mock Exit-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName { $script:existedAtExit = [IO.Directory]::Exists($Exclusion.Path) }
            (Invoke-QuietScriptInvokeScriptsMutation @common).ExitCode | Should -Be 0
            $script:excluded.Path | Should -BeExactly ([IO.Path]::Combine($fixture.Run, 'tmp'))
            $script:excluded.StaleRoot | Should -BeExactly $fixture.Root
            $script:excluded.Prompt | Should -BeFalse
            Should -Invoke Enter-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName -Times 1 -Exactly -ParameterFilter { $PesterBoundParameters.ContainsKey('Confirm') -and !$PesterBoundParameters['Confirm'] }
            Should -Invoke Exit-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName -Times 1 -Exactly -ParameterFilter { $PesterBoundParameters.ContainsKey('Confirm') -and !$PesterBoundParameters['Confirm'] }
            $script:existedAtExit | Should -BeFalse
            $script:hostLines | Should -Contain "Defender exclusion: $([IO.Path]::Combine($fixture.Run, 'tmp')) until the campaign ends (elevated guardian)"
            $script:hostLines | Should -Contain 'Defender exclusion: removed'
        }

        It 'allows the elevation prompt only when told to: <Case>' -ForEach @(
            @{ Case = 'visible campaign'; Headless = $false; Prompt = $false; Reason = 'needs an elevated session, or -AllowElevationPrompt' }
            @{ Case = 'visible campaign told to ask'; Headless = $false; Prompt = $true; Reason = 'needs Microsoft Defender and its PowerShell cmdlets' }
            @{ Case = 'headless campaign told to ask'; Headless = $true; Prompt = $true; Reason = 'needs Microsoft Defender and its PowerShell cmdlets' }
        ) {
            $script:prompt = $null
            Mock Enter-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName { $script:prompt = [bool]$AllowElevationPrompt; $null }
            $options = $common.Clone(); $options.Headless = $Headless; $options.AllowElevationPrompt = $Prompt
            $null = Invoke-QuietScriptInvokeScriptsMutation @options
            $script:prompt | Should -Be $Prompt
            $script:hostLines | Should -Contain "Defender exclusion: not applied ($Reason)"
        }

        It 'goes on without the exclusion when <Case>' -ForEach @(
            @{ Case = 'it is not granted'; Throws = $false; Expected = 'Defender exclusion: not applied (needs an elevated session, or -AllowElevationPrompt)' }
            @{ Case = 'it fails'; Throws = $true; Expected = 'Defender exclusion: not applied (FixtureDenied)' }
        ) {
            if ($Throws) { Mock Enter-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName { throw 'FixtureDenied' } }
            (Invoke-QuietScriptInvokeScriptsMutation @common).ExitCode | Should -Be 0
            $script:hostLines | Should -Contain $Expected
            Should -Invoke Exit-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName -Times 0 -Exactly
        }

        It 'asks for no exclusion with <Case>' -ForEach @(
            @{ Case = '-NoDefenderExclusion'; Windows = $true; Arguments = @{ NoDefenderExclusion = $true } }
            @{ Case = 'a host other than Windows'; Windows = $false; Arguments = @{} }
        ) {
            if (!$Windows) { Mock Test-QuietScriptsMutationWindowsHost -ModuleName $script:moduleName { $false } }
            $null = Invoke-QuietScriptInvokeScriptsMutation @common @Arguments
            Should -Invoke Enter-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName -Times 0 -Exactly
            @($script:hostLines | Where-Object { $_ -like 'Defender exclusion:*' }).Count | Should -Be 0
        }

        It 'reports a temporary directory or an exclusion it could not remove, and still judges the run' {
            Mock Enter-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName { [pscustomobject]@{ Path = $Path; Guardian = $null } }
            Mock Exit-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName { throw 'FixtureBusy' }
            Mock Remove-QuietScriptsTemporaryDirectory -ModuleName $script:moduleName { throw 'FixtureLocked' }
            (Invoke-QuietScriptInvokeScriptsMutation @common).ExitCode | Should -Be 0
            $script:hostLines | Should -Contain "Temporary directory: removal failed (FixtureLocked); delete $([IO.Path]::Combine($fixture.Run, 'tmp'))"
            $script:hostLines | Should -Contain 'Defender exclusion: removal failed (FixtureBusy); the next run removes it'
        }

        It 'cleans up when the supervisor throws' {
            Mock Enter-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName { [pscustomobject]@{ Path = $Path; Guardian = 42 } }
            Mock Invoke-QuietScriptsSupervisedWorker -ModuleName $script:moduleName { throw 'FixtureWorkerDied' }
            { Invoke-QuietScriptInvokeScriptsMutation @common } | Should -Throw -ExpectedMessage 'FixtureWorkerDied'
            [IO.Directory]::Exists([IO.Path]::Combine($fixture.Run, 'tmp')) | Should -BeFalse
            Should -Invoke Exit-QuietDefenderTemporaryExclusion -ModuleName $script:moduleName -Times 1 -Exactly
        }
    }

    Context 'Resume' {
        BeforeEach {
            $script:previous = [IO.Path]::Combine($fixture.Root, 'previous')
            $null = New-QuietTestFile ([IO.Path]::Combine($script:previous, 'report.json')) '{"mode":"Partial"}'
            $null = New-QuietTestFile ([IO.Path]::Combine($script:previous, 'request.json')) '{"Seed":777}'
            # A slot that a cached run would restore: a resumed run must not.
            $null = Invoke-QuietScriptInvokeScriptsMutation @common -RunDirectory ([IO.Path]::Combine($fixture.Root, 'seeding'))
            $script:options = $common.Clone(); $script:options.Remove('Seed')
        }

        It 'continues the partial report with its seed, without the cache' {
            $result = Invoke-QuietScriptInvokeScriptsMutation @options -Resume $script:previous
            $result.Seed | Should -Be 777
            $result.Cache | Should -BeExactly 'off'
            $script:seen.Request.ResumeFrom | Should -BeExactly ([IO.Path]::Combine($script:previous, 'report.json'))
            $script:seen.Request.Incremental | Should -BeFalse
            $script:seen.Previous | Should -BeNullOrEmpty
        }

        It 'keeps a seed given on the command line' {
            (Invoke-QuietScriptInvokeScriptsMutation @common -Resume $script:previous).Seed | Should -Be 4242
        }

        It 'generates a seed when the earlier run recorded none' {
            [IO.File]::Delete([IO.Path]::Combine($script:previous, 'request.json'))
            (Invoke-QuietScriptInvokeScriptsMutation @options -Resume $script:previous).Seed | Should -BeGreaterThan 0
        }

        It 'resolves a relative run against the current location' {
            Push-Location -LiteralPath $fixture.Root
            try { $null = Invoke-QuietScriptInvokeScriptsMutation @common -Resume 'previous' } finally { Pop-Location }
            $script:seen.Request.ResumeFrom | Should -BeExactly ([IO.Path]::Combine($script:previous, 'report.json'))
        }
    }
}

Describe 'ConvertFrom-QuietScriptsMutationProgress' {
    It 'reads <Case>' -ForEach @(
        @{ Case = 'a killed mutant, after the indentation PSMutant prints'; Text = "  [12/340] x Sign.psm1:27 'zero' -> ''"; Expected = @(12, 340, 'Killed', 'Sign.psm1', 27, "'zero' -> ''") }
        @{ Case = 'a survivor, without indentation'; Text = '[1/2] . Twin.psm1:3 -ceq -> -eq'; Expected = @(1, 2, 'Survived', 'Twin.psm1', 3, '-ceq -> -eq') }
        @{ Case = 'a mutant that did not load, whose description holds a colon'; Text = "[2/2] ! Twin.psm1:8 'a:b' -> ''"; Expected = @(2, 2, 'Error', 'Twin.psm1', 8, "'a:b' -> ''") }
        @{ Case = 'an empty description'; Text = '[2/2] x Twin.psm1:8 '; Expected = @(2, 2, 'Killed', 'Twin.psm1', 8, '') }
    ) {
        $record = & $script:mutationModule { param($Text) ConvertFrom-QuietScriptsMutationProgress -Text $Text } $Text
        @($record.Keys) | Should -Be @('Index', 'Total', 'Verdict', 'File', 'Line', 'Description')
        $record.Index, $record.Total, $record.Verdict, $record.File, $record.Line, $record.Description | Should -Be $Expected
        $record.Index, $record.Total, $record.Line | Should -BeOfType [int]
    }

    It 'returns nothing for <Case>' -ForEach @(
        @{ Case = 'another line'; Text = 'Baseline green' }
        @{ Case = 'an empty line'; Text = '' }
        @{ Case = 'an upper-case mark'; Text = '[1/4] X A.psm1:4 removes a call' }
        @{ Case = 'an unknown mark'; Text = '[1/4] ? A.psm1:4 removes a call' }
        @{ Case = 'a mark before the counter'; Text = 'x [1/4] A.psm1:4 removes a call' }
        @{ Case = 'a mutant without a line'; Text = '[1/4] x A.psm1 removes a call' }
        @{ Case = 'a line followed by another'; Text = "[1/4] x A.psm1:4 removes a call`nnext" }
    ) {
        & $script:mutationModule { param($Text) ConvertFrom-QuietScriptsMutationProgress -Text $Text } $Text | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-QuietScriptsMutationWorker' {
    BeforeAll {
        $script:fakes = [IO.Path]::Combine($TestDrive, 'fakes')
        $script:fakePester = New-QuietTestFile ([IO.Path]::Combine($script:fakes, 'QuietFakePester.psm1')) "function Get-QuietFakePester { 'pester' }`n"
        $script:fakeMutant = New-QuietTestFile ([IO.Path]::Combine($script:fakes, 'QuietFakePSMutant.psm1')) @'
function Invoke-PSMutation {
    param([string]$ConfigFile, [string]$SourceRoot, [switch]$Incremental, [string]$ResumeFrom)
    $fake = [AppDomain]::CurrentDomain.GetData('QuietFakePSMutant')
    $fake.Calls.Add([pscustomobject]@{
        ConfigFile = $ConfigFile; SourceRoot = $SourceRoot; Incremental = [bool]$Incremental; ResumeFrom = $ResumeFrom; Bound = @($PSBoundParameters.Keys | Sort-Object)
        Temp = $env:TEMP; Tmp = $env:TMP; TmpDir = $env:TMPDIR; ScriptsRoot = $env:QUIETLY_SCRIPTS_ROOT; WorkspaceRoot = $env:QUIETLY_WORKSPACE_ROOT; Seed = $env:QUIETLY_TEST_SEED
        Pester = [bool](Get-Command Get-QuietFakePester -ErrorAction SilentlyContinue)
    })
    & $fake.Result
}
'@
        $script:variables = 'TEMP', 'TMP', 'TMPDIR', 'QUIETLY_SCRIPTS_ROOT', 'QUIETLY_WORKSPACE_ROOT', 'QUIETLY_TEST_SEED'
    }

    BeforeEach {
        $script:saved = @{}; foreach ($name in $script:variables) { $script:saved[$name] = [Environment]::GetEnvironmentVariable($name) }
        $script:rendering = $PSStyle.OutputRendering
        $env:QUIETLY_SCRIPTS_ROOT = 'C:/elsewhere/scripts'
        # The fake PSMutant, imported globally by the worker, reads its calls list and its result from this slot.
        $script:fake = @{ Calls = [Collections.Generic.List[object]]::new(); Result = $null }
        [AppDomain]::CurrentDomain.SetData('QuietFakePSMutant', $script:fake)
        $script:fake.Result = { 'progress'; [pscustomobject]@{ Mode = 'Full'; Score = 100; Killed = 9; Survived = 0; Total = 9; ExitCode = 0; FailureReason = 'None' } }
        $script:run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
        $script:request = [ordered]@{
            WorkspaceRoot = [IO.Path]::Combine($TestDrive, 'workspace'); RunDirectory = $script:run; TempDirectory = [IO.Path]::Combine($script:run, 'tmp'); Seed = 4242
            ConfigPath = [IO.Path]::Combine($script:run, 'psmutant.config.json'); PesterModulePath = $script:fakePester; PSMutantModulePath = $script:fakeMutant
            Incremental = $false; ResumeFrom = ''; Modules = @('Sign', 'Twin')
        }
        $script:writeRequest = { $path = New-QuietTestFile ([IO.Path]::Combine($script:run, 'request.json')) ($script:request | ConvertTo-Json -Depth 4); $path }
        $script:readState = {
            [pscustomobject]@{
                Status = Get-Content -LiteralPath ([IO.Path]::Combine($script:run, 'status.json')) -Raw | ConvertFrom-Json
                Summary = Get-Content -LiteralPath ([IO.Path]::Combine($script:run, 'summary.json')) -Raw | ConvertFrom-Json
            }
        }
    }

    AfterEach {
        foreach ($name in $script:variables) { [Environment]::SetEnvironmentVariable($name, $script:saved[$name]) }
        $PSStyle.OutputRendering = $script:rendering
        Remove-Module QuietFakePSMutant, QuietFakePester -Force -ErrorAction SilentlyContinue
        [AppDomain]::CurrentDomain.SetData('QuietFakePSMutant', $null)
    }

    It 'stops when the initial status cannot be written' {
        $path = & $script:writeRequest
        { Use-QuietTestNonTerminatingError -Module $script:mutationModule -Command Write-WorkspaceJson -Action {
            Invoke-QuietScriptsMutationWorker -RequestPath $path
        } } | Should -Throw '*QuietTestNonTerminatingError*'
        $script:fake.Calls.Count | Should -Be 0
    }

    It 'returns false for an unknown or differently cased progress marker, and journals nothing' {
        $status = @{Counters=@{Killed=0;Survived=0;Errors=0}}
        $journal = [IO.Path]::Combine($TestDrive, 'journal-' + [guid]::NewGuid().ToString('N') + '.jsonl')
        foreach ($line in 'Baseline green', '[1/4] X A.psm1:4 unexpected', '[2/4] ? A.psm1:4 unknown') {
            $changed = & $script:mutationModule {param($State,$Line,$Path) Add-QuietScriptsMutationProgress -Status $State -Text $Line -JournalPath $Path} $status $line $journal
            $changed | Should -BeOfType [bool]
            $changed | Should -BeFalse
        }
        $status.Counters.Errors | Should -Be 0
        [IO.File]::Exists($journal) | Should -BeFalse
    }

    It 'runs PSMutant in the run temporary directory and records a success' {
        Invoke-QuietScriptsMutationWorker -RequestPath (& $script:writeRequest)
        $call = @($script:fake.Calls)
        $call.Count | Should -Be 1
        $call[0].ConfigFile | Should -BeExactly $script:request.ConfigPath
        $call[0].SourceRoot | Should -BeExactly $script:request.WorkspaceRoot
        $call[0].Bound | Should -Be @('ConfigFile', 'SourceRoot')
        $call[0].Temp, $call[0].Tmp, $call[0].TmpDir | Should -Be @($script:request.TempDirectory, $script:request.TempDirectory, $script:request.TempDirectory)
        $call[0].ScriptsRoot | Should -BeNullOrEmpty
        $call[0].WorkspaceRoot | Should -BeExactly $script:request.WorkspaceRoot
        $call[0].Seed | Should -BeExactly '4242'
        $call[0].Pester | Should -BeTrue
        [IO.Directory]::Exists($script:request.TempDirectory) | Should -BeTrue
        $state = & $script:readState
        $state.Status.Project | Should -BeExactly 'Quietly.Scripts.Mutation'
        $state.Status.Task | Should -BeExactly 'Script mutation (Sign, Twin)'
        $state.Status.Workspace | Should -BeExactly $script:request.WorkspaceRoot
        $state.Status.ProjectDirectory | Should -BeExactly ([IO.Path]::Combine($script:request.WorkspaceRoot, 'scripts'))
        $state.Status.ProcessId | Should -Be $PID
        $state.Status.State | Should -BeExactly 'Success'
        $state.Status.Passed | Should -Be 9
        $state.Status.Failed | Should -Be 0
        $state.Status.Counters.Killed, $state.Status.Counters.Survived, $state.Status.Counters.Errors | Should -Be @(9, 0, 0)
        $state.Status.Error | Should -BeNullOrEmpty
        $state.Status.Expected | Should -Be 9 -Because 'without a progress line, the total is PSMutant''s'
        $state.Status.ExpectedPartial | Should -BeFalse
        $state.Status.Case | Should -BeExactly 'PSMutant'
        # ConvertFrom-Json reads the ISO 8601 times as dates.
        $state.Status.StartedUtc | Should -BeOfType [datetime]
        $state.Status.FinishedUtc | Should -BeOfType [datetime]
        $state.Status.FinishedUtc | Should -BeGreaterOrEqual $state.Status.StartedUtc
        $state.Summary.State.State | Should -BeExactly 'Success'
        $PSStyle.OutputRendering | Should -Be 'PlainText'
    }

    It 'passes <Case> to PSMutant' -ForEach @(
        @{ Case = '-Incremental'; Incremental = $true; ResumeFrom = ''; Bound = @('ConfigFile', 'Incremental', 'SourceRoot') }
        @{ Case = '-ResumeFrom'; Incremental = $false; ResumeFrom = 'C:/runs/old/report.json'; Bound = @('ConfigFile', 'ResumeFrom', 'SourceRoot') }
    ) {
        $script:request.Incremental = $Incremental; $script:request.ResumeFrom = $ResumeFrom
        Invoke-QuietScriptsMutationWorker -RequestPath (& $script:writeRequest)
        $call = $script:fake.Calls[0]
        $call.Bound | Should -Be $Bound
        $call.Incremental | Should -Be $Incremental
        $call.ResumeFrom | Should -BeExactly $ResumeFrom
    }

    It 'counts each mutant in status.json as PSMutant finishes it, and still writes every host line' {
        $script:snapshots = [Collections.Generic.List[object]]::new()
        $script:journals = [Collections.Generic.List[string]]::new()
        $script:fake.Result = {
            $snapshot = {
                $script:snapshots.Add((Get-Content -LiteralPath ([IO.Path]::Combine($script:run, 'status.json')) -Raw | ConvertFrom-Json))
                $script:journals.Add([IO.File]::ReadAllText([IO.Path]::Combine($script:run, 'mutants.jsonl')))
            }
            $script:initial = Get-Content -LiteralPath ([IO.Path]::Combine($script:run, 'status.json')) -Raw | ConvertFrom-Json
            Write-Host 'Baseline green'
            Write-Host '  [1/4] x A.psm1:4 removes a call'
            & $snapshot
            Write-Host '  [2/4] . A.psm1:9 flips a comparison'
            Write-Host '  [3/4] ! B.psm1:2 drops a brace'
            Write-Host '  [4/4] ? B.psm1:3 an unknown mark'
            Write-Host 'x [5/9] A.psm1:4 not at the start'
            & $snapshot
            Write-Information -MessageData 'quiet information' -Tags 'Other'
            [pscustomobject]@{ Mode = 'Full'; Score = 50; Killed = 5; Survived = 1; Total = 6; ExitCode = 1; FailureReason = 'BelowThreshold' }
        }
        $records = @(Invoke-QuietScriptsMutationWorker -RequestPath (& $script:writeRequest) 6>&1)
        $hostLines = @($records | Where-Object { $_.Tags -contains 'PSHOST' } | ForEach-Object { [string]$_.MessageData })
        $hostLines | Should -Contain 'Baseline green'
        $hostLines | Should -Contain '  [4/4] ? B.psm1:3 an unknown mark'
        @($records | Where-Object { $_.Tags -contains 'Other' }).MessageData | Should -BeExactly 'quiet information' -Because 'other information keeps its own tags'
        $hostLines | Should -Not -Contain 'quiet information'
        $script:initial.Passed, $script:initial.Failed, $script:initial.Counters.Killed, $script:initial.Counters.Survived, $script:initial.Counters.Errors | Should -Be @(0, 0, 0, 0, 0)
        $script:initial.State | Should -BeExactly 'Running'
        $first, $last = $script:snapshots
        $first.Counters.Killed, $first.Counters.Survived, $first.Counters.Errors | Should -Be @(1, 0, 0)
        $first.Passed, $first.Failed, $first.Expected, $first.ExpectedPartial | Should -Be @(1, 0, 4, $false)
        $first.State | Should -BeExactly 'Running'
        $last.Counters.Killed, $last.Counters.Survived, $last.Counters.Errors | Should -Be @(1, 1, 1) -Because 'only a known mark at the start of a line counts'
        $last.Expected | Should -Be 4
        $final = (& $script:readState).Status
        $final.Counters.Killed, $final.Counters.Survived, $final.Counters.Errors | Should -Be @(5, 1, 1) -Because 'PSMutant''s totals hold the verdicts it reused'
        $final.Expected | Should -Be 4 -Because 'the live total stays'
        $journal = [IO.File]::ReadAllText([IO.Path]::Combine($script:run, 'mutants.jsonl'))
        $journal | Should -BeExactly ((@(
            '{"Index":1,"Total":4,"Verdict":"Killed","File":"A.psm1","Line":4,"Description":"removes a call"}'
            '{"Index":2,"Total":4,"Verdict":"Survived","File":"A.psm1","Line":9,"Description":"flips a comparison"}'
            '{"Index":3,"Total":4,"Verdict":"Error","File":"B.psm1","Line":2,"Description":"drops a brace"}'
        ) -join "`n") + "`n")
        [IO.File]::ReadAllBytes([IO.Path]::Combine($script:run, 'mutants.jsonl'))[0] | Should -Be ([byte][char]'{') -Because 'mutants.jsonl has no byte order mark'
        $script:journals[0] | Should -BeExactly ($journal.Split("`n")[0] + "`n") -Because 'each verdict is written as PSMutant prints it'
    }

    It 'records a failed gate with its reason' {
        $script:fake.Result = { [pscustomobject]@{ Mode = 'Full'; Score = 80; Killed = 8; Survived = 2; Total = 10; ExitCode = 1; FailureReason = 'BelowThreshold' } }
        Invoke-QuietScriptsMutationWorker -RequestPath (& $script:writeRequest)
        $state = & $script:readState
        $state.Status.State | Should -BeExactly 'Failed'
        $state.Status.Error | Should -BeExactly 'BelowThreshold'
        $state.Status.Passed, $state.Status.Failed | Should -Be @(8, 2)
        $state.Summary.State.State | Should -BeExactly 'Failed'
    }

    It 'judges the last result object PSMutant writes' {
        $script:fake.Result = { [pscustomobject]@{ ExitCode = 1; Killed = 0; Survived = 1; Total = 1; FailureReason = 'BelowThreshold' }; [pscustomobject]@{ Other = 1 }; [pscustomobject]@{ ExitCode = 0; Killed = 3; Survived = 0; Total = 3; FailureReason = 'None' } }
        Invoke-QuietScriptsMutationWorker -RequestPath (& $script:writeRequest)
        (& $script:readState).Status.State | Should -BeExactly 'Success'
        (& $script:readState).Status.Passed | Should -Be 3
    }

    It 'records a crash when <Case>' -ForEach @(
        @{ Case = 'PSMutant writes no result'; Result = { 'only text' }; Missing = ''; Expected = 'ScriptMutationNoResult' }
        @{ Case = 'PSMutant throws'; Result = { throw 'FixtureBaselineRed' }; Missing = ''; Expected = 'FixtureBaselineRed' }
        @{ Case = 'PSMutant cannot be imported'; Result = { throw 'not reached' }; Missing = 'PSMutantModulePath'; Expected = '*QuietMissing.psm1*' }
        @{ Case = 'Pester cannot be imported'; Result = { throw 'not reached' }; Missing = 'PesterModulePath'; Expected = '*QuietMissing.psm1*' }
    ) {
        $script:fake.Result = $Result
        if ($Missing) { $script:request[$Missing] = [IO.Path]::Combine($TestDrive, 'QuietMissing.psm1') }
        Invoke-QuietScriptsMutationWorker -RequestPath (& $script:writeRequest)
        $state = & $script:readState
        $state.Status.State | Should -BeExactly 'Crash'
        $state.Status.Error | Should -BeLike $Expected
        $state.Status.FinishedUtc | Should -Not -BeNullOrEmpty
        $state.Summary.State.State | Should -BeExactly 'Crash'
        if ($Missing) { $script:fake.Calls.Count | Should -Be 0 }
    }
}
