#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    $script:symbols = @{ Passed = [string][char]0x2713; Failed = [string][char]0x2717; Skipped = [string][char]0x221E; Inconclusive = '?' }
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:shards = Import-QuietTestLibrary -Name 'ScriptsTestShards'
    $script:root = [IO.Path]::Combine($TestDrive, 'tests')
    $script:file = { param([string]$Name) [IO.Path]::Combine($script:root, 'unit', $Name) }
    $script:item = { param([string]$File, [int]$Part = 1, [int]$Parts = 1, [string[]]$Lines = @(), [string[]]$ExcludedLines = @()) [pscustomobject]@{ File = $File; Part = $Part; Parts = $Parts; Lines = $Lines; ExcludedLines = $ExcludedLines; Known = $true; Weight = 1.0 } }
    $script:report = { param([int]$Passed = 1, [int]$Failed = 0, [int]$Skipped = 0, [int]$NotRun = 0, [object[]]$Cases = @(), [object[]]$Failures = @(), $Incomplete = $false)
        @{ Passed = [long]$Passed; Failed = [long]$Failed; Skipped = [long]$Skipped; NotRun = [long]$NotRun; Incomplete = $Incomplete; Cases = $Cases; Failures = $Failures } }
    $script:shard = { param($Item, $Report, $JUnit, [string]$Problem) [pscustomobject]@{ Item = $Item; File = $Item.File; Directory = 'd'; Seconds = 1.0; Report = $Report; JUnit = $JUnit; Error = $Problem } }
    $script:plan = { param([string[]]$Files) [ordered]@{ Kind = 'Unit'; Files = $Files; Partial = $false } }
}

Describe 'Get-QuietScriptsTestWorkerCount' {
    It 'uses every processor but two by default, at least one, and never more than the files' {
        Get-QuietScriptsTestWorkerCount -FileCount 40 -ProcessorCount 12 | Should -Be 10
        Get-QuietScriptsTestWorkerCount -FileCount 40 -ProcessorCount 4 | Should -Be 2
        Get-QuietScriptsTestWorkerCount -FileCount 40 -ProcessorCount 1 | Should -Be 1
        Get-QuietScriptsTestWorkerCount -FileCount 40 -ProcessorCount 2 | Should -Be 1
        Get-QuietScriptsTestWorkerCount -FileCount 40 -ProcessorCount 3 | Should -Be 1
        Get-QuietScriptsTestWorkerCount -FileCount 5 -ProcessorCount 12 | Should -Be 5
        Get-QuietScriptsTestWorkerCount -ThrottleLimit 3 -FileCount 40 -ProcessorCount 12 | Should -Be 3
        Get-QuietScriptsTestWorkerCount -ThrottleLimit 30 -FileCount 40 -ProcessorCount 12 | Should -Be 30
        (Get-Command Get-QuietScriptsTestWorkerCount).Parameters.ContainsKey('Coverage') | Should -BeFalse -Because 'a coverage run is parallel too'
    }
}

Describe 'ConvertTo-QuietScriptsTestKey' {
    It 'names a file by its path relative to the tests root with forward slashes' {
        ConvertTo-QuietScriptsTestKey -Path ([IO.Path]::Combine($root, 'unit', 'lib', 'A.Tests.ps1')) -TestsRoot $root | Should -BeExactly 'unit/lib/A.Tests.ps1'
    }
}

Describe 'Read-QuietScriptsTestDurations' {
    BeforeEach {
        $script:reports = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $script:save = { param([string]$Run, [string]$Text) $null = New-QuietTestFile -Path ([IO.Path]::Combine($script:reports, $Run, 'durations.json')) -Text $Text }
    }

    It 'returns no duration without a report root' {
        $durations = Read-QuietScriptsTestDurations -ReportRoot ([IO.Path]::Combine($TestDrive, 'absent'))
        $durations.GetType() | Should -Be ([Collections.Generic.Dictionary[string, double]])
        $durations.Count | Should -Be 0
    }

    It 'keeps the newest duration of each file, whatever its case' {
        & $save '20260101-000000-aaaaaa' '{"Files":[{"Path":"unit/A.Tests.ps1","Seconds":5},{"Path":"unit/B.Tests.ps1","Seconds":7.5}]}'
        & $save '20260102-000000-bbbbbb' '{"Files":[{"Path":"UNIT/a.tests.ps1","Seconds":9}]}'
        $durations = Read-QuietScriptsTestDurations -ReportRoot $reports
        $durations.Count | Should -Be 2
        $durations['unit/A.Tests.ps1'] | Should -Be 9
        $durations['unit/B.Tests.ps1'] | Should -Be 7.5
    }

    It 'skips unreadable, oversized and malformed records' {
        & $save '20260101-000000-a' '{"Files":[{"Path":"unit/Good.Tests.ps1","Seconds":"3.25"}]}'
        & $save '20260102-000000-b' 'not json'
        & $save '20260103-000000-c' '[1,2]'
        & $save '20260104-000000-d' ('{"Files":[{"Path":"x","Seconds":1}],"Pad":"' + ('p' * 1MB) + '"}')
        & $save '20260105-000000-e' '{"Files":[1,{"Seconds":2},{"Path":3,"Seconds":2},{"Path":"neg","Seconds":-1},{"Path":"nan","Seconds":"NaN"},{"Path":"bool","Seconds":true},{"Path":"inf","Seconds":"Infinity"},{"Path":"zero","Seconds":0}]}'
        $null = [IO.Directory]::CreateDirectory([IO.Path]::Combine($reports, '20260106-000000-f'))
        $durations = Read-QuietScriptsTestDurations -ReportRoot $reports
        @($durations.Keys | Sort-Object) | Should -Be @('unit/Good.Tests.ps1', 'zero')
        $durations['unit/Good.Tests.ps1'] | Should -Be 3.25
    }

    It 'reads a record of exactly 1 MB and skips one that is not strict UTF-8' {
        $prefix = '{"Files":[{"Path":"big","Seconds":1}],"Pad":"'
        $text = $prefix + ('p' * (1MB - $prefix.Length - 2)) + '"}'
        $big = [IO.Path]::Combine($reports, '20260101-000000-a', 'durations.json')
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($big))
        [IO.File]::WriteAllBytes($big, [Text.Encoding]::ASCII.GetBytes($text))
        [IO.FileInfo]::new($big).Length | Should -Be 1MB
        $invalid = [IO.Path]::Combine($reports, '20260102-000000-b', 'durations.json')
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($invalid))
        [IO.File]::WriteAllBytes($invalid, [byte[]]@([Text.Encoding]::ASCII.GetBytes('{"Files":[{"Path":"bad') + [byte]0xFF + [Text.Encoding]::ASCII.GetBytes('","Seconds":1}]}')))
        $over = [IO.Path]::Combine($reports, '20260103-000000-c', 'durations.json')
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($over))
        [IO.File]::WriteAllBytes($over, [Text.Encoding]::ASCII.GetBytes($text.Replace('"big"', '"over"')))
        [IO.FileInfo]::new($over).Length | Should -Be (1MB + 1)
        @((Read-QuietScriptsTestDurations -ReportRoot $reports).Keys) | Should -Be @('big')
    }

    It 'reads at most Limit readable records, newest first' {
        & $save '20260101-000000-a' '{"Files":[{"Path":"old","Seconds":1}]}'
        & $save '20260102-000000-b' 'broken'
        & $save '20260103-000000-c' '{"Files":[{"Path":"new","Seconds":2}]}'
        @((Read-QuietScriptsTestDurations -ReportRoot $reports -Limit 1).Keys) | Should -Be @('new')
        @((Read-QuietScriptsTestDurations -ReportRoot $reports -Limit 2).Keys | Sort-Object) | Should -Be @('new', 'old')
    }
}

Describe 'Get-QuietScriptsTestLines' {
    It 'returns the start line of each It command, sorted and unique' {
        $path = New-QuietTestFile -Path (& $file 'Lines.Tests.ps1') -Text @'
Describe 'd' {
    It 'one' { 1 }
    it 'two <n>' -ForEach @(
        @{ n = 1 }
    ) {
        2
    }
    Context 'c' { It 'three' `
        { 3 } }
}
'@
        $lines = Get-QuietScriptsTestLines -Path $path
        $lines | Should -BeOfType [int]
        $lines | Should -Be @(2, 3, 8) -Because 'Pester filters a test by the line of its It command, not of its script block'
    }

    It 'selects, through a real Pester exclude-line filter, every test of the file exactly once and keeps -Skip' {
        # The contract with Pester itself: excluding every line but one runs that line's tests, together they run all of
        # them, and a skipped test stays skipped (a line include filter would run it explicitly).
        $path = New-QuietTestFile -Path (& $file 'Real.Tests.ps1') -Text (@(
                "Describe 'd' {"
                "    It 'one' { 1 }"
                "    It 'two <n>' -ForEach @("
                '        @{ n = 1 }'
                '        @{ n = 2 }'
                '    ) {'
                '        2'
                '    }'
                "    Context 'c' { It 'three' ``"
                '        { 3 } }'
                "    It 'four' -Skip:`$true { 4 }"
                '}'
            ) -join "`n")
        $lines = Get-QuietScriptsTestLines -Path $path
        $lines | Should -Be @(2, 3, 9, 11)
        $runner = New-QuietTestFile -Path (& $file 'run-filter.ps1') -Text (@(
                'param($Pester, $Path, [string]$Excluded)'
                'Import-Module $Pester -Force'
                '$configuration = New-PesterConfiguration'
                "`$configuration.Run.Path = `$Path; `$configuration.Run.PassThru = `$true; `$configuration.Output.Verbosity = 'None'"
                '$configuration.Filter.ExcludeLine = @($Excluded -split '','' | ForEach-Object { "${Path}:$_" })'
                '$result = Invoke-Pester -Configuration $configuration'
                "(@(`$result.Tests | Where-Object Result -EQ 'Passed' | ForEach-Object ExpandedName) + @(`$result.Tests | Where-Object Result -EQ 'Skipped' | ForEach-Object { 'skipped ' + `$_.ExpandedName })) -join '|'"
            ) -join "`n")
        $pwsh = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }))
        $selected = foreach ($line in $lines) { & $pwsh -NoProfile -NonInteractive -File $runner (Get-Module Pester).Path $path (@($lines | Where-Object { $_ -ne $line }) -join ',') }
        $selected | Should -Be @('one', 'two 1|two 2', 'three', 'skipped four')
    }

    It 'returns no line for a syntax error, a body that is not literal, or no test' {
        foreach ($text in "Describe 'd' { It 'x' { 1 }`n", "Describe 'd' { It 'a' { 1 }; It 'b' -Test `$body }`n", "Describe 'd' { }`n") {
            $lines = Get-QuietScriptsTestLines -Path (New-QuietTestFile -Path (& $file 'None.Tests.ps1') -Text $text)
            $lines.GetType() | Should -Be ([int[]])
            $lines.Count | Should -Be 0
        }
    }
}

Describe 'Get-QuietScriptsTestShardPlan' {
    BeforeAll {
        $script:a = & $file 'A.Tests.ps1'; $script:b = & $file 'B.Tests.ps1'; $script:c = & $file 'C.Tests.ps1'; $script:d = & $file 'D.Tests.ps1'
        $script:planOf = { param([hashtable]$Durations, [hashtable]$Sizes = @{}, [hashtable]$Lines = @{}, [int]$Workers = 2, [switch]$NoSplit, [double]$MinimumSeconds = 20, [string[]]$Order = @($a, $b, $c, $d))
            $known = [Collections.Generic.Dictionary[string, double]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($key in $Durations.Keys) { $known[$key] = $Durations[$key] }
            Get-QuietScriptsTestShardPlan -Files $Order -TestsRoot $root -Durations $known -Sizes $Sizes -TestLines $Lines -Workers $Workers -NoSplit:$NoSplit -MinimumSeconds $MinimumSeconds }
        $script:describe = { param($items) @($items | ForEach-Object { '{0}:{1}/{2}' -f [IO.Path]::GetFileName($_.File), $_.Part, $_.Parts }) }
    }

    It 'starts files without a duration first, largest first, then timed files longest first' {
        $items = & $planOf @{ 'unit/A.Tests.ps1' = 5; 'unit/C.Tests.ps1' = 9 } @{ $b = 10; $d = 300 }
        & $describe $items | Should -Be @('D.Tests.ps1:1/1', 'B.Tests.ps1:1/1', 'C.Tests.ps1:1/1', 'A.Tests.ps1:1/1')
        @($items.Known) | Should -Be @($false, $false, $true, $true)
        @($items.Weight) | Should -Be @(300, 10, 9, 5)
    }

    It 'orders the same whatever the order of the files given: <Case>' -ForEach @(
        @{ Case = 'equal weights'; Durations = @{ 'unit/D.Tests.ps1' = 4; 'unit/B.Tests.ps1' = 4; 'unit/C.Tests.ps1' = 4; 'unit/A.Tests.ps1' = 4 }; Sizes = @{}; Expected = @('A.Tests.ps1:1/1', 'B.Tests.ps1:1/1', 'C.Tests.ps1:1/1', 'D.Tests.ps1:1/1') }
        @{ Case = 'known and unknown'; Durations = @{ 'unit/A.Tests.ps1' = 5; 'unit/B.Tests.ps1' = 9 }; Sizes = 'sizes'; Expected = @('D.Tests.ps1:1/1', 'C.Tests.ps1:1/1', 'B.Tests.ps1:1/1', 'A.Tests.ps1:1/1') }
    ) {
        $sizes = if ($Sizes -is [string]) { @{ $c = 10; $d = 300 } } else { $Sizes }
        foreach ($order in @(@($a, $b, $c, $d), @($d, $c, $b, $a), @($c, $a, $d, $b), @($b, $d, $a, $c))) {
            & $describe (& $planOf $Durations $sizes -Order $order) | Should -Be $Expected -Because ('files given as ' + (@($order | ForEach-Object { [IO.Path]::GetFileName($_) }) -join ', '))
        }
    }

    It 'keeps the parts of a file in order, however many there are' {
        # Past 16 items List.Sort is no longer stable, so equal weights must be ordered by part.
        $items = & $planOf @{ 'unit/A.Tests.ps1' = 2000 } -Lines @{ $a = [int[]](1..40) } -Workers 64 -MinimumSeconds 1
        $parts = @($items | Where-Object File -EQ $a)
        $parts.Count | Should -Be 40
        @($parts.Part) | Should -Be @(1..40)
    }

    It 'keeps ordinal path order between equal weights' {
        & $describe (& $planOf @{ 'unit/D.Tests.ps1' = 4; 'unit/B.Tests.ps1' = 4; 'unit/C.Tests.ps1' = 4; 'unit/A.Tests.ps1' = 4 }) | Should -Be @('A.Tests.ps1:1/1', 'B.Tests.ps1:1/1', 'C.Tests.ps1:1/1', 'D.Tests.ps1:1/1')
    }

    It 'splits a file longer than the target, dealing its tests round-robin' {
        # Total 400 s over 2 x 2 workers: a 100 s target, so the 300 s file makes three parts of 100 s.
        $items = & $planOf @{ 'unit/A.Tests.ps1' = 300; 'unit/B.Tests.ps1' = 60; 'unit/C.Tests.ps1' = 30; 'unit/D.Tests.ps1' = 10 } -Lines @{ $a = [int[]](3, 8, 13, 21, 34, 55, 89); $b = [int[]](1, 2) }
        & $describe $items | Should -Be @('A.Tests.ps1:1/3', 'A.Tests.ps1:2/3', 'A.Tests.ps1:3/3', 'B.Tests.ps1:1/1', 'C.Tests.ps1:1/1', 'D.Tests.ps1:1/1')
        $items[0].Lines | Should -Be @("${a}:3", "${a}:21", "${a}:89")
        $items[0].ExcludedLines | Should -Be @("${a}:8", "${a}:13", "${a}:34", "${a}:55")
        $items[1].Lines | Should -Be @("${a}:8", "${a}:34")
        $items[2].Lines | Should -Be @("${a}:13", "${a}:55")
        $items[2].ExcludedLines | Should -Be @("${a}:3", "${a}:8", "${a}:21", "${a}:34", "${a}:89")
        @($items[0..2].Weight) | Should -Be @(100, 100, 100)
        $items[3].Lines.GetType() | Should -Be ([string[]])
        $items[3].Lines.Count | Should -Be 0
        $items[3].ExcludedLines.GetType() | Should -Be ([string[]])
        $items[3].ExcludedLines.Count | Should -Be 0
    }

    It 'never makes more parts than tests, nor splits a file without two tests, an untimed file or a filtered run' {
        & $describe (& $planOf @{ 'unit/A.Tests.ps1' = 1000; 'unit/B.Tests.ps1' = 1000 } -Lines @{ $a = [int[]](1, 2); $b = [int[]](4) } -Workers 8 -MinimumSeconds 1) | Should -Be @('C.Tests.ps1:1/1', 'D.Tests.ps1:1/1', 'B.Tests.ps1:1/1', 'A.Tests.ps1:1/2', 'A.Tests.ps1:2/2')
        & $describe (& $planOf @{} -Lines @{ $a = [int[]](1, 2, 3) } -MinimumSeconds 1) | Should -Be @('A.Tests.ps1:1/1', 'B.Tests.ps1:1/1', 'C.Tests.ps1:1/1', 'D.Tests.ps1:1/1')
        & $describe (& $planOf @{ 'unit/A.Tests.ps1' = 1000 } -Lines @{ $a = [int[]](1, 2, 3) } -NoSplit -MinimumSeconds 1) | Should -Contain 'A.Tests.ps1:1/1'
    }

    It 'splits in two a file just longer than the target, and lists the tests of each part' {
        # Total 21 s over 2 x 1 worker: a 10.5 s target, which the 11 s file exceeds.
        $items = & $planOf @{ 'unit/A.Tests.ps1' = 11; 'unit/B.Tests.ps1' = 10 } -Lines @{ $a = [int[]](1, 2, 3) } -Workers 1 -MinimumSeconds 1
        & $describe $items | Should -Be @('C.Tests.ps1:1/1', 'D.Tests.ps1:1/1', 'B.Tests.ps1:1/1', 'A.Tests.ps1:1/2', 'A.Tests.ps1:2/2')
        $items[3].Lines | Should -Be @("${a}:1", "${a}:3")
        $items[4].Lines | Should -Be @("${a}:2")
        @($items[3..4].Weight) | Should -Be @(5.5, 5.5)
    }

    It 'keeps whole a file whose tests could not be listed' {
        & $describe (& $planOf @{ 'unit/A.Tests.ps1' = 1000 } -Lines @{ $a = [int[]]@() } -MinimumSeconds 1) | Should -Contain 'A.Tests.ps1:1/1'
    }

    It 'keeps a file whole up to the minimum part duration' {
        & $describe (& $planOf @{ 'unit/A.Tests.ps1' = 20 } -Lines @{ $a = [int[]](1, 2) } -Workers 64) | Should -Contain 'A.Tests.ps1:1/1'
        & $describe (& $planOf @{ 'unit/A.Tests.ps1' = 0; 'unit/B.Tests.ps1' = 0 } -Lines @{ $a = [int[]](1, 2) } -MinimumSeconds 1) | Should -Be @('C.Tests.ps1:1/1', 'D.Tests.ps1:1/1', 'A.Tests.ps1:1/1', 'B.Tests.ps1:1/1') -Because 'a file recorded at 0 s still runs once'
        & $describe (& $planOf @{ 'unit/A.Tests.ps1' = 20.5 } -Lines @{ $a = [int[]](1, 2) } -Workers 64) | Should -Contain 'A.Tests.ps1:2/2'
    }
}

Describe 'New-QuietScriptsTestShardRequest' {
    BeforeAll {
        $script:request = @{ WorkspaceRoot = 'w'; ScriptsRoot = 's'; RunDirectory = 'r'; Seed = 42; PesterModulePath = 'p'; Workers = 4
            Plan = @{ Kind = 'All'; TestsRoot = $root; Files = @('x', 'y'); FullNameFilter = @(); Tag = @(); ExcludeTag = @(); Partial = $true } }
    }

    It 'runs one file with the run tools and seed, without coverage or line filter' {
        $directory = [IO.Path]::Combine($TestDrive, 'item')
        $child = New-QuietScriptsTestShardRequest -Request $request -Item (& $item 'x') -Directory $directory
        $child.WorkspaceRoot, $child.ScriptsRoot, $child.Seed, $child.PesterModulePath | Should -Be @('w', 's', 42, 'p')
        $child.RunDirectory | Should -BeExactly $directory
        $child.Plan.Files | Should -Be @('x')
        $child.Plan.Partial | Should -BeTrue
        $child.CoverageTarget | Should -BeNullOrEmpty
        $child.CoverageCommands | Should -BeFalse
        $child.Configuration.Contains('CodeCoverage') | Should -BeFalse
        $child.Configuration.Run.Path | Should -Be @('x')
        $child.Configuration.TestResult.OutputPath | Should -BeExactly ([IO.Path]::Combine($directory, 'results.junit.xml'))
        $child.Configuration.Filter.Contains('Line') | Should -BeFalse
        $child.Contains('Workers') | Should -BeFalse
        $request.Plan.Files | Should -Be @('x', 'y') -Because 'the run request is not changed'
    }

    It 'runs the files of a coverage group, measures the run targets and saves its commands, without a threshold of its own' {
        $measured = @{} + $request
        $measured.CoverageTarget = 85
        $measured.EngineManifest = 'C:/engine/Core.psd1'
        $measured.TimeoutSeconds = 600
        $measured.Configuration = @{ CodeCoverage = @{ Path = @('s/lib/A.psm1', 's/lib/B.psm1') } }
        $group = [pscustomobject]@{ File = 'x'; Files = @('x', 'y'); Part = 1; Parts = 1; Lines = @(); ExcludedLines = @() }
        $directory = [IO.Path]::Combine($TestDrive, 'group')
        $child = New-QuietScriptsTestShardRequest -Request $measured -Item $group -Directory $directory
        $child.Plan.Files | Should -Be @('x', 'y')
        $child.Configuration.Run.Path | Should -Be @('x', 'y')
        $child.CoverageTarget | Should -BeNullOrEmpty
        $child.CoverageCommands | Should -BeTrue
        $child.Configuration.CodeCoverage.Enabled | Should -BeTrue
        $child.Configuration.CodeCoverage.Path | Should -Be @('s/lib/A.psm1', 's/lib/B.psm1')
        $child.Configuration.CodeCoverage.CoveragePercentTarget | Should -Be 85
        $child.Configuration.CodeCoverage.OutputPath | Should -BeExactly ([IO.Path]::Combine($directory, 'coverage.xml'))
        ($child.Keys -join ',') | Should -BeExactly 'WorkspaceRoot,ScriptsRoot,RunDirectory,Seed,PesterModulePath,Plan,CoverageTarget,CoverageCommands,Configuration,Announce,EngineManifest,TimeoutSeconds'
        $child.Announce | Should -BeTrue -Because 'every work item announces its count'
        $child.EngineManifest, $child.TimeoutSeconds | Should -Be @('C:/engine/Core.psd1', 600) -Because 'a Quietly launcher reads the engine and the run limit'
    }

    It 'selects the tests of a part by excluding the others, so a -Skip condition still applies' {
        $filter = (New-QuietScriptsTestShardRequest -Request $request -Item (& $item 'x' 2 3 @('x:4', 'x:9') @('x:2', 'x:7')) -Directory 'd').Configuration.Filter
        $filter.ExcludeLine | Should -Be @('x:2', 'x:7')
        $filter.Contains('Line') | Should -BeFalse
    }
}

Describe 'Read-QuietScriptsTestShard' {
    BeforeEach { $script:directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N')); $null = [IO.Directory]::CreateDirectory($directory) }

    It 'returns the saved report and JUnit document' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'report.json')) -Text '{"Passed":2}'
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'results.junit.xml')) -Text '<testsuites tests="2"/>'
        $result = Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory -Seconds 3.5
        $result.File, $result.Directory, $result.Seconds | Should -Be @('f', $directory, 3.5)
        $result.Report.Passed | Should -Be 2
        $result.JUnit.DocumentElement.GetAttribute('tests') | Should -BeExactly '2'
        $result.Error | Should -BeNullOrEmpty
        $result.Coverage | Should -BeNullOrEmpty -Because 'only a coverage group saves commands'
    }

    It 'returns the commands a coverage group saved, and none when the document is unreadable' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'report.json')) -Text '{"Passed":2}'
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'coverage.commands.json')) -Text '{"Executed":["lib/A.psm1:1:1:1:9"],"Missed":[]}'
        $result = Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory -Seconds 1
        $result.Coverage -is [Collections.IDictionary] | Should -BeTrue
        $result.Coverage['Executed'] | Should -Be @('lib/A.psm1:1:1:1:9')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'coverage.commands.json')) -Text '{'
        (Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory -Seconds 1).Coverage | Should -BeNullOrEmpty
    }

    It 'explains an unreadable report and keeps going without a JUnit document' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'report.json')) -Text '{broken'
        $result = Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory
        $result.Report | Should -BeNullOrEmpty
        $result.JUnit | Should -BeNullOrEmpty
        $result.Error | Should -BeExactly 'report.json is unreadable'
    }

    It 'keeps a readable report without a JUnit document when the JUnit file is unreadable' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'report.json')) -Text '{"Passed":1}'
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'results.junit.xml')) -Text '<broken'
        $result = Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory
        $result.Report.Passed | Should -Be 1
        $result.JUnit | Should -BeNullOrEmpty
        $result.Error | Should -BeNullOrEmpty
    }

    It 'takes the error the worker saved, or says no report was saved' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'status.json')) -Text '{"Error":"ScriptsTestPesterVersionMismatch"}'
        (Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory).Error | Should -BeExactly 'ScriptsTestPesterVersionMismatch'
        [IO.File]::WriteAllText([IO.Path]::Combine($directory, 'status.json'), '{"Error":null}')
        (Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory).Error | Should -BeExactly 'the worker saved no report'
        [IO.File]::Delete([IO.Path]::Combine($directory, 'status.json'))
        (Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory).Error | Should -BeExactly 'the worker saved no report'
    }

    It 'writes no error record when the JUnit document or the saved status is missing' {
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'report.json')) -Text '{"Passed":1}'
        $output = @(Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory 2>&1)
        @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] }) | Should -BeNullOrEmpty -Because 'a missing results.junit.xml is an expected outcome'
        $output[-1].Report.Passed | Should -Be 1
        $output[-1].JUnit | Should -BeNullOrEmpty
        [IO.File]::Delete([IO.Path]::Combine($directory, 'report.json'))
        $output = @(Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory 2>&1)
        @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] }) | Should -BeNullOrEmpty -Because 'a missing status.json is an expected outcome'
        $output[-1].Error | Should -BeExactly 'the worker saved no report'
    }

    It 'explains a report that another process holds, without an error record' {
        $path = [IO.Path]::Combine($directory, 'report.json')
        $null = New-QuietTestFile -Path $path -Text '{"Passed":1}'
        $held = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        try { $output = @(Read-QuietScriptsTestShard -Item (& $item 'f') -Directory $directory 2>&1) } finally { $held.Dispose() }
        @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] }) | Should -BeNullOrEmpty
        $output[-1].Report | Should -BeNullOrEmpty
        $output[-1].Error | Should -BeExactly 'report.json is unreadable'
    }
}

Describe 'Merge-QuietScriptsTestShardReports' {
    It 'adds whole files in plan order and succeeds without failure' {
        $one = & $report 2 0 1 1 @(@{ Name = 'a'; Result = 'Passed' }, @{ Name = 'n'; Result = 'NotRun' })
        $two = & $report 3 0 0 0 @(@{ Name = 'b'; Result = 'Passed' })
        $merged = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1', 'f2')) -Seed 7 -Shards @((& $shard (& $item 'f2') $two), (& $shard (& $item 'f1') $one))
        $merged.State | Should -BeExactly 'Success'
        $merged.Passed, $merged.Failed, $merged.Skipped, $merged.NotRun, $merged.Total | Should -Be @(5, 0, 1, 1, 6)
        $merged.Incomplete | Should -BeFalse
        $merged.Partial | Should -BeFalse
        $merged.Project | Should -BeExactly 'Scripts.Tests'
        $merged.Seed | Should -Be 7
        $merged.Kind | Should -BeExactly 'Unit'
        $merged.Files | Should -Be @('f1', 'f2')
        $merged.Coverage | Should -BeNullOrEmpty
        @($merged.Cases.Name) | Should -Be @('a', 'n', 'b')
        ($merged.Keys -join ',') | Should -BeExactly 'Project,Kind,State,Passed,Failed,Skipped,NotRun,Total,Partial,Incomplete,Seed,Files,Coverage,Cases,Failures'
    }

    It 'keeps each file failure and propagates an incomplete file' {
        $failed = & $report 1 2 0 0 @() @(@{ Name = 'x'; Message = 'boom' })
        $merged = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1', 'f2')) -Shards @((& $shard (& $item 'f1') $failed), (& $shard (& $item 'f2') (& $report -Incomplete $true)))
        $merged.State | Should -BeExactly 'Failed'
        $merged.Failed | Should -Be 2
        $merged.Incomplete | Should -BeTrue
        @($merged.Failures.Message) | Should -Be @('boom')
    }

    It 'keeps the partial flag of the plan and drops empty case and failure entries' {
        $partialPlan = & $plan @('f1'); $partialPlan.Partial = $true
        $merged = Merge-QuietScriptsTestShardReports -Plan $partialPlan -Shards @(& $shard (& $item 'f1') (& $report 1 1 0 0 @($null, @{ Name = 'a'; Result = 'Passed' }) @($null, @{ Name = 'x'; Message = 'boom' })))
        $merged.Partial | Should -BeTrue
        $merged.Incomplete | Should -BeFalse -Because 'as many failed as passed tests are still executed tests'
        @($merged.Cases).Count | Should -Be 1
        @($merged.Failures).Count | Should -Be 1
    }

    It 'counts a file without a usable report as one failure: <Case>' -ForEach @(
        @{ Case = 'crashed'; Saved = $null; Problem = 'worker crashed'; Expected = 'ScriptsTestShardFailed: worker crashed' }
        @{ Case = 'negative count'; Saved = @{ Passed = -1L; Failed = 0L; Skipped = 0L; NotRun = 0L }; Problem = $null; Expected = 'ScriptsTestShardFailed: malformed report counts' }
        @{ Case = 'textual count'; Saved = @{ Passed = '1'; Failed = 0L; Skipped = 0L; NotRun = 0L }; Problem = $null; Expected = 'ScriptsTestShardFailed: malformed report counts' }
        @{ Case = 'missing count'; Saved = @{ Passed = 1L; Failed = 0L; Skipped = 0L }; Problem = $null; Expected = 'ScriptsTestShardFailed: malformed report counts' }
        @{ Case = 'report that is not an object'; Saved = 5; Problem = $null; Expected = 'ScriptsTestShardFailed: malformed report counts' }
    ) {
        $merged = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1', 'f2')) -Shards @((& $shard (& $item 'f1') $Saved $null $Problem), (& $shard (& $item 'f2') (& $report 4)))
        $merged.Passed, $merged.Failed | Should -Be @(4, 1)
        $merged.Incomplete | Should -BeTrue
        $merged.State | Should -BeExactly 'Failed'
        $merged.Failures[0].Name | Should -BeExactly 'f1'
        $merged.Failures[0].Message | Should -BeExactly $Expected
        $merged.Failures[0].StackTrace | Should -BeExactly ''
    }

    It 'fails a planned file that never ran' {
        $merged = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1', 'f2')) -Shards @(& $shard (& $item 'f1') (& $report 1))
        $merged.Failed | Should -Be 1
        $merged.Incomplete | Should -BeTrue
        $merged.Failures[0].Message | Should -BeExactly 'ScriptsTestShardFailed: 1 of 1 part(s) never run'
    }

    It 'counts the passed, failed and skipped tests as the executed total' {
        $merged = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1')) -Shards @(& $shard (& $item 'f1') (& $report 3 1 2 0))
        $merged.Passed, $merged.Failed, $merged.Skipped, $merged.Total | Should -Be @(3, 1, 2, 6)
        $merged.Incomplete | Should -BeFalse
    }

    It 'succeeds with as many skipped as passed tests' {
        $merged = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1')) -Shards @(& $shard (& $item 'f1') (& $report 1 0 1 0))
        $merged.Incomplete | Should -BeFalse
        $merged.State | Should -BeExactly 'Success'
    }

    It 'calls a run without any executed test incomplete' {
        $merged = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1')) -Shards @(& $shard (& $item 'f1') (& $report 0 0 0 3))
        $merged.Incomplete | Should -BeTrue
        $merged.State | Should -BeExactly 'Failed'
    }

    It 'joins the parts of a split file, keeping only the cases each part ran' {
        $first = & $report 2 0 0 2 @(@{ Name = 'a'; Result = 'Passed' }, @{ Name = 'b'; Result = 'NotRun' }, @{ Name = 'c'; Result = 'Passed' }, @{ Name = 'd'; Result = 'NotRun' })
        $second = & $report 1 0 1 2 @(@{ Name = 'a'; Result = 'NotRun' }, @{ Name = 'b'; Result = 'Passed' }, @{ Name = 'c'; Result = 'NotRun' }, @{ Name = 'd'; Result = 'Skipped' })
        $merged = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1')) -Shards @((& $shard (& $item 'f1' 2 2) $second), (& $shard (& $item 'f1' 1 2) $first))
        $merged.State | Should -BeExactly 'Success'
        $merged.Passed, $merged.Skipped, $merged.NotRun, $merged.Total | Should -Be @(3, 1, 0, 4)
        @($merged.Cases.Name) | Should -Be @('a', 'c', 'b', 'd')
    }

    It 'drops from a part only the cases whose result is exactly NotRun' {
        $first = & $report 1 0 0 1 @(@{ Name = 'a'; Result = 'Passed' }, @{ Name = 'b'; Result = 'NotRun' })
        $second = & $report 1 0 0 1 @(@{ Name = 'a'; Result = 'notrun' }, @{ Name = 'b'; Result = 'Passed' })
        $merged = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1')) -Shards @((& $shard (& $item 'f1' 1 2) $first), (& $shard (& $item 'f1' 2 2) $second))
        @($merged.Cases | ForEach-Object { $_.Name + '=' + $_.Result }) | Should -BeExactly @('a=Passed', 'a=notrun', 'b=Passed')
    }

    It 'fails a split file whose parts do not run each test once: <Case>' -ForEach @(
        @{ Case = 'a test run by no part'; First = @(1, 0, 0, 2); Second = @(1, 0, 0, 2) }
        @{ Case = 'a test run twice'; First = @(2, 0, 0, 1); Second = @(2, 0, 0, 1) }
        @{ Case = 'parts discovering different tests'; First = @(2, 0, 0, 1); Second = @(1, 0, 0, 1) }
    ) {
        $merged = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1')) -Shards @((& $shard (& $item 'f1' 1 2) (& $report @First)), (& $shard (& $item 'f1' 2 2) (& $report @Second)))
        $merged.Incomplete | Should -BeTrue
        $merged.State | Should -BeExactly 'Failed'
        $merged.Failures[-1].Message | Should -BeExactly 'ScriptsTestShardFailed: its 2 parts did not run each discovered test exactly once'
    }

    It 'does not check the split of a file whose part failed or is missing' {
        $failedPart = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1')) -Shards @((& $shard (& $item 'f1' 1 2) (& $report 1 1 0 0)), (& $shard (& $item 'f1' 2 2) (& $report 1 0 0 1)))
        $failedPart.Failed | Should -Be 1
        $failedPart.Incomplete | Should -BeFalse -Because 'a failing setup may leave tests unrun; the failure already fails the run'
        $missing = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1')) -Shards @(& $shard (& $item 'f1' 1 3) (& $report 1 0 0 2))
        @($missing.Failures.Message) | Should -Be @('ScriptsTestShardFailed: 2 of 3 part(s) never run')
        $crashed = Merge-QuietScriptsTestShardReports -Plan (& $plan @('f1')) -Shards @((& $shard (& $item 'f1' 1 2) $null $null 'gone'), (& $shard (& $item 'f1' 2 2) (& $report 1 0 0 1)))
        @($crashed.Failures.Message) | Should -Be @('ScriptsTestShardFailed: gone')
    }
}

Describe 'Get-QuietScriptsCoverageGroups' {
    BeforeAll {
        $script:paths = { param([string[]]$Names) [string[]]@(foreach ($name in $Names) { & $file "$name.Tests.ps1" }) }
        $script:keyed = { param([hashtable]$Values) $table = @{}; foreach ($name in $Values.Keys) { $table["unit/$name.Tests.ps1"] = $Values[$name] }; $table }
        $script:sized = { param([hashtable]$Values) $table = @{}; foreach ($name in $Values.Keys) { $table[(& $file "$name.Tests.ps1")] = $Values[$name] }; $table }
        $script:names = { param($Groups) @(foreach ($group in $Groups) { @($group.Files | ForEach-Object { [IO.Path]::GetFileName($_).Replace('.Tests.ps1', '') }) -join '+' }) -join ' | ' }
        $script:groupsOf = { param([string[]]$Names, [hashtable]$Durations, [hashtable]$Sizes, [int]$Workers = 2)
            Get-QuietScriptsCoverageGroups -Files (& $paths $Names) -TestsRoot $root -Durations (& $keyed $Durations) -Sizes (& $sized $Sizes) -Workers $Workers }
        $script:even = @{ a = 100; b = 100; c = 100; d = 100; e = 100 }
    }

    It 'gives the heaviest file to the lightest group, and of two groups as light the first as small' {
        $groups = & $groupsOf @('a', 'b', 'c', 'd', 'e') @{ a = 50; b = 40; c = 30; d = 20; e = 10 } $even
        (& $names $groups) | Should -BeExactly 'a+d+e | b+c'
        $groups.Weight | Should -Be @(80, 70)
        $groups[0].File | Should -BeExactly (& $file 'a.Tests.ps1')
        $groups[1].File | Should -BeExactly (& $file 'b.Tests.ps1')
        @($groups.Part) + @($groups.Parts) | Should -Be @(1, 1, 1, 1)
        $groups[0].Lines.Count | Should -Be 0 -Because 'a group runs whole files'
        $groups[0].ExcludedLines.Count | Should -Be 0 -Because 'a group runs whole files'
        , $groups | Should -BeOfType ([object[]])
    }

    It 'lists the files of a group in plan order and names it by the first' {
        $groups = & $groupsOf @('e', 'd', 'c', 'b', 'a') @{ a = 50; b = 40; c = 30; d = 20; e = 10 } $even
        (& $names $groups) | Should -BeExactly 'e+d+a | c+b'
        $groups[0].File | Should -BeExactly (& $file 'e.Tests.ps1')
    }

    It 'weighs files by size when none has a recorded duration' {
        $groups = & $groupsOf @('a', 'b', 'c', 'd', 'e') @{} @{ a = 10; b = 500; c = 20; d = 300; e = 30 }
        (& $names $groups) | Should -BeExactly 'b | a+c+d+e'
        $groups.Weight | Should -Be @(500, 360)
    }

    It 'weighs a file without a duration by its size at the recorded seconds per byte' {
        $groups = & $groupsOf @('a', 'b', 'c') @{ a = 10 } @{ a = 100; b = 300; c = 50 }
        (& $names $groups) | Should -BeExactly 'b | a+c'
        $groups.Weight | Should -Be @(30, 15)
    }

    It 'weighs a byte as one when the recorded files give no rate (<Case>)' -ForEach @(
        @{ Case = 'no second'; Seconds = 0; Bytes = 100; Expected = @(7, 0) }
        @{ Case = 'no byte'; Seconds = 5; Bytes = 0; Expected = @(7, 5) }
    ) {
        $groups = & $groupsOf @('a', 'b') @{ a = $Seconds } @{ a = $Bytes; b = 7 }
        (& $names $groups) | Should -BeExactly 'b | a'
        $groups.Weight | Should -Be $Expected
    }

    It 'takes a rate from recorded files of less than one second and of one byte' {
        $groups = & $groupsOf @('a', 'b') @{ a = 0.5 } @{ a = 1; b = 4 }
        (& $names $groups) | Should -BeExactly 'b | a'
        $groups.Weight | Should -Be @(2, 0.5)
    }

    It 'deals files without weight in turn, so that no group stays empty' {
        $groups = & $groupsOf @('a', 'b', 'c', 'd') @{ a = 0; b = 0; c = 0; d = 0 } $even
        (& $names $groups) | Should -BeExactly 'a+c | b+d'
    }

    It 'orders files of the same weight by ordinal path' {
        (& $names (& $groupsOf @('a', 'B') @{ a = 5; B = 5 } @{ a = 1; B = 1 })) | Should -BeExactly 'B | a'
    }

    It 'never plans more groups than files, and one group for one worker' {
        $groups = & $groupsOf @('a', 'b') @{} @{ a = 2; b = 1 } 8
        (& $names $groups) | Should -BeExactly 'a | b'
        (& $names (& $groupsOf @('a', 'b', 'c') @{} @{ a = 2; b = 1; c = 3 } 1)) | Should -BeExactly 'a+b+c'
    }
}

Describe 'Merge-QuietScriptsCoverageGroupReports' {
    BeforeAll {
        $script:group = { param([string[]]$Files) [pscustomobject]@{ File = $Files[0]; Files = $Files; Part = 1; Parts = 1; Lines = @(); ExcludedLines = @() } }
        $script:measured = { param($Group, $Report, $Coverage) $result = & $shard $Group $Report; $result | Add-Member -NotePropertyName Coverage -NotePropertyValue $Coverage; $result }
        $script:first = & $group @('f1', 'f2')
        $script:second = & $group @('f3')
        $script:mergeGroups = { param($One, $Two, [double]$Target = 80)
            Merge-QuietScriptsCoverageGroupReports -Plan (& $plan @('f1', 'f2', 'f3')) -Seed 7 -Groups @($first, $second) -CoverageTarget $Target -Shards @(
                (& $measured $second (& $report 3 0 0 0 @(@{ Name = 'c'; Result = 'Passed' })) $Two)
                (& $measured $first (& $report 2 0 1 0 @(@{ Name = 'a'; Result = 'Passed' })) $One)) }
    }

    It 'adds intact hits to fresh coverage without counting a carried test as executed' {
        $file=[IO.Path]::Combine($TestDrive,'fresh.Tests.ps1')
        $selection=& $plan @($file)
        $selection.TestsRoot=$TestDrive
        $selection.Partial=$true
        $fresh=& $group @($file)
        $hit=& $measured $fresh (& $report 1 0 0 0 @(@{Name='one';Result='Passed'})) @{Executed=@('a');Missed=@('b')}
        $saved=@{Files=@('fresh.Tests.ps1','other.Tests.ps1');Groups=@(@{Files=@('other.Tests.ps1');Executed=@('a','b')})}
        $measure={Merge-QuietScriptsCoverageGroupReports -Plan $selection -Seed 1 -Groups @($fresh) -Shards @($hit) -CoverageTarget 100 -CoveragePlan $saved}
        $merged=& $measure
        $merged.Passed|Should -Be 1
        $merged.Partial|Should -BeTrue
        $merged.ReusedGroups|Should -Be 1
        $merged.CoverageGroups.Count|Should -Be 2
        $merged.Coverage.Executed|Should -Be 2
        $merged.Coverage.Met|Should -BeTrue
        $saved.Groups[0].Executed=@('a')
        (& $measure).State|Should -BeExactly 'Failed'
        $saved.Groups[0].Executed=@('outside')
        {& $measure}|Should -Throw '*ScriptsCoverageCommandsChanged*'
        $saved.Groups[0].Executed=@()
        $saved.Groups[0].Files=@('fresh.Tests.ps1')
        {& $measure}|Should -Throw '*ScriptsCoverageGroupUnexpected*'
        $saved.Groups=@()
        {& $measure}|Should -Throw '*ScriptsCoverageGroupMissing*'
    }

    It 'counts a command as executed when any group executed it, and lists the others in ordinal order' {
        $merged = & $mergeGroups @{ Executed = @('lib/A:1', 'lib/A:2'); Missed = @('lib/A:3', 'lib/b:1', 'lib/B:1') } @{ Executed = @('lib/A:3'); Missed = @('lib/b:1', 'lib/A:1', 'lib/B:1', 'lib/A:2') }
        ($merged.Coverage.Keys -join ',') | Should -BeExactly 'Percent,Target,Met,Analyzed,Executed,Missed'
        $merged.Coverage.Percent, $merged.Coverage.Target, $merged.Coverage.Analyzed, $merged.Coverage.Executed | Should -Be @(60, 80, 5, 3)
        $merged.Coverage.Missed | Should -BeExactly @('lib/B:1', 'lib/b:1')
        , $merged.Coverage.Missed | Should -BeOfType ([string[]])
        $merged.Coverage.Met | Should -BeFalse
        $merged.State | Should -BeExactly 'Failed' -Because 'the tests passed and the threshold is missed'
        $merged.Incomplete | Should -BeFalse
        $merged.Passed, $merged.Skipped, $merged.Failed, $merged.Seed | Should -Be @(5, 1, 0, 7)
        $merged.Kind | Should -BeExactly 'Unit' -Because 'the report keeps the kind of the run plan'
        $merged.Files | Should -Be @('f1', 'f2', 'f3') -Because 'the report lists every planned file, not one per group'
        @($merged.Cases.Name) | Should -Be @('a', 'c')
    }

    It 'meets a threshold it reaches exactly, compares the unrounded percentage and rounds what it reports' {
        $one = @{ Executed = @('x:1', 'x:2'); Missed = @('x:3') }
        $two = @{ Executed = @(); Missed = @('x:1', 'x:2', 'x:3') }
        $merged = & $mergeGroups $one $two (200.0 / 3)
        $merged.Coverage.Met | Should -BeTrue
        $merged.State | Should -BeExactly 'Success'
        $merged.Coverage.Percent | Should -Be 66.67
        (& $mergeGroups $one $two 66.67).Coverage.Met | Should -BeFalse -Because '66.666 is below 66.67'
    }

    It 'reports full coverage without any missed command' {
        $merged = & $mergeGroups @{ Executed = @('x:1'); Missed = @('x:2') } @{ Executed = @('x:2'); Missed = @('x:1') } 100
        $merged.Coverage.Percent, $merged.Coverage.Met, $merged.Coverage.Missed.Count | Should -Be @(100, $true, 0)
        $merged.State | Should -BeExactly 'Success'
    }

    It 'measures a run that analyzed a single command' {
        $merged = & $mergeGroups @{ Executed = @('x:1'); Missed = @() } @{ Executed = @(); Missed = @('x:1') } 100
        $merged.Coverage.Percent, $merged.Coverage.Analyzed, $merged.Coverage.Executed, $merged.Coverage.Met | Should -Be @(100, 1, 1, $true)
        $merged.Incomplete | Should -BeFalse
        $merged.State | Should -BeExactly 'Success'
    }

    It 'leaves the coverage unknown and the run incomplete when <Case>' -ForEach @(
        @{ Case = 'a group saved no commands'; One = @{ Executed = @('x:1'); Missed = @() }; Two = $null }
        @{ Case = 'the groups analyzed other commands'; One = @{ Executed = @('x:1'); Missed = @() }; Two = @{ Executed = @('x:1'); Missed = @('x:2') } }
        @{ Case = 'no command was analyzed'; One = @{}; Two = @{} }
    ) {
        $merged = & $mergeGroups $One $Two 0
        $merged.Coverage.Percent | Should -BeNullOrEmpty
        $merged.Coverage.Met | Should -BeFalse
        $merged.Coverage.Analyzed, $merged.Coverage.Executed, $merged.Coverage.Missed.Count | Should -Be @(0, 0, 0)
        $merged.Coverage.Target | Should -Be 0
        $merged.Incomplete | Should -BeTrue
        $merged.State | Should -BeExactly 'Failed'
    }

    It 'leaves the coverage unknown when a planned group returned no result' {
        $merged = Merge-QuietScriptsCoverageGroupReports -Plan (& $plan @('f1', 'f2', 'f3')) -Seed 7 -Groups @($first, $second) -CoverageTarget 0 -Shards @(
            (& $measured $first (& $report 2) @{ Executed = @('x:1'); Missed = @() }))
        $merged.Coverage.Percent | Should -BeNullOrEmpty
        $merged.Incomplete | Should -BeTrue
        $merged.Failed | Should -Be 1 -Because 'the group that never ran counts as a failure'
    }
}

Describe 'Format-QuietScriptsCoverageSummary' {
    It 'says <Expected>' -ForEach @(
        @{ Coverage = @{ Percent = 99.5; Target = 100; Analyzed = 200; Missed = @('a', 'b', 'c', 'd', 'e') }; Expected = 'Coverage: 99.5 % of 200 command(s), target 100 %; missed a, b, c and 2 more (report.json)' }
        @{ Coverage = @{ Percent = 98.25; Target = 99.5; Analyzed = 200; Missed = @('a', 'b', 'c') }; Expected = 'Coverage: 98.25 % of 200 command(s), target 99.5 %; missed a, b, c' }
        @{ Coverage = @{ Percent = 98; Target = 99.5; Analyzed = 200; Missed = @('a', 'b', 'c', 'd') }; Expected = 'Coverage: 98 % of 200 command(s), target 99.5 %; missed a, b, c and 1 more (report.json)' }
        @{ Coverage = @{ Percent = 100; Target = 100; Analyzed = 200; Missed = @() }; Expected = 'Coverage: 100 % of 200 command(s), target 100 %' }
        @{ Coverage = @{ Percent = $null; Target = 85; Analyzed = 0; Missed = @() }; Expected = 'Coverage: unknown of 0 command(s), target 85 %' }
    ) {
        $culture = [Globalization.CultureInfo]::CurrentCulture
        try {
            [Globalization.CultureInfo]::CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            Format-QuietScriptsCoverageSummary -Coverage $Coverage | Should -BeExactly $Expected
        } finally { [Globalization.CultureInfo]::CurrentCulture = $culture }
    }
}

Describe 'Merge-QuietScriptsJUnitDocuments' {
    BeforeAll {
        $script:junit = { param([string]$Suites, [string]$Root = 'tests="2" errors="0" failures="1" disabled="0" time="1.5"') [xml]"<testsuites name=`"Pester`" $Root>$Suites</testsuites>" }
    }

    It 'numbers every suite in order under one root that sums them' {
        $first = & $junit '<testsuite name="a" id="0" tests="2" errors="0" failures="1" disabled="0" time="1.5"><testcase name="x"/><testcase name="y"/></testsuite>'
        $second = & $junit '<testsuite name="b" id="0" tests="3" errors="1" failures="0" disabled="1" time="0.25"/><testsuite name="c" id="1" tests="1" errors="0" failures="0" disabled="0" time="2"/>'
        $merged = Merge-QuietScriptsJUnitDocuments -Shards @((& $shard (& $item 'a') @{} $first), (& $shard (& $item 'b') @{} $second))
        $merged | Should -BeOfType System.Xml.XmlDocument
        @($merged.testsuites.testsuite | ForEach-Object { $_.name + '#' + $_.id }) | Should -Be @('a#0', 'b#1', 'c#2')
        $root = $merged.DocumentElement
        $root.name, $root.tests, $root.errors, $root.failures, $root.disabled, $root.time | Should -Be @('Pester', '6', '1', '1', '1', '3.75')
        $merged.FirstChild.Encoding | Should -BeExactly 'utf-8'
    }

    It 'counts only the executed cases of a split part' {
        $part = & $junit '<testsuite name="a" tests="4" errors="0" failures="0" disabled="2" time="1"><testcase name="x"/><testcase name="y"/></testsuite>'
        $suite = (Merge-QuietScriptsJUnitDocuments -Shards @(& $shard (& $item 'a' 1 2) @{} $part)).testsuites.testsuite
        $suite.tests, $suite.disabled | Should -Be @('2', '0')
    }

    It 'adds one failed case for an item without a usable document: <Case>' -ForEach @(
        @{ Case = 'crash'; Document = $null; Problem = "lost `e[31mred`e[0m`a"; Message = 'ScriptsTestShardFailed: lost redU+0007' }
        @{ Case = 'unreadable JUnit'; Document = $null; Problem = $null; Message = 'ScriptsTestShardFailed: results.junit.xml is unreadable' }
        @{ Case = 'foreign root'; Document = [xml]'<other/>'; Problem = $null; Message = 'ScriptsTestShardFailed: results.junit.xml is unreadable' }
        @{ Case = 'root named in another case'; Document = [xml]'<TestSuites/>'; Problem = $null; Message = 'ScriptsTestShardFailed: results.junit.xml is unreadable' }
        @{ Case = 'an object that only looks like a document'; Document = [pscustomobject]@{ DocumentElement = [pscustomobject]@{ LocalName = 'testsuites' } }; Problem = $null; Message = 'ScriptsTestShardFailed: results.junit.xml is unreadable' }
    ) {
        $merged = Merge-QuietScriptsJUnitDocuments -Shards @(& $shard (& $item ([IO.Path]::Combine('dir', 'F.Tests.ps1'))) $null $Document $Problem)
        $suite = $merged.testsuites.testsuite
        $suite.name, $suite.tests, $suite.failures, $suite.id | Should -Be @([IO.Path]::Combine('dir', 'F.Tests.ps1'), '1', '1', '0')
        $suite.errors, $suite.disabled, $suite.skipped, $suite.time | Should -Be @('0', '0', '0', '0')
        $suite.testcase.name, $suite.testcase.status | Should -Be @('F.Tests.ps1', 'Failed')
        $suite.testcase.failure.message | Should -BeExactly $Message
        $merged.DocumentElement.tests, $merged.DocumentElement.failures, $merged.DocumentElement.time | Should -Be @('1', '1', '0')
    }

    It 'ignores counters that are not finite numbers' {
        $odd = & $junit '<testsuite name="a" tests="x" errors="NaN" failures="1" disabled="" time="Infinity"/>'
        $root = (Merge-QuietScriptsJUnitDocuments -Shards @(& $shard (& $item 'a') @{} $odd)).DocumentElement
        $root.tests, $root.errors, $root.failures, $root.disabled, $root.time | Should -Be @('0', '0', '1', '0', '0')
        # Counts are whole numbers and time keeps three decimals.
        $fractional = & $junit '<testsuite name="a" tests="1.6" errors="0" failures="0" disabled="0" time="0.12345"/>'
        $root = (Merge-QuietScriptsJUnitDocuments -Shards @(& $shard (& $item 'a') @{} $fractional)).DocumentElement
        $root.tests, $root.time | Should -Be @('2', '0.123')
    }
}

Describe 'Invoke-QuietScriptsTestShards' {
    BeforeAll {
        # A stand-in worker module: it records its start and end, then saves the report its test file names.
        $script:fakeModule = New-QuietTestFile -Path ([IO.Path]::Combine($TestDrive, 'fake', 'FakeWorker.psm1')) -Text @'
function Add-FakeLog {
    # Workers append to one shared log, each with the file to itself: on Linux two AppendAllText calls can open it
    # together, and one line then overwrites the other. An append that finds the file held is retried.
    param([string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text + "`n")
    for ($attempt = 0; $attempt -lt 200; $attempt++) {
        try { $stream = [IO.FileStream]::new($env:QUIETLY_FAKE_LOG, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::None) } catch [IO.IOException] { Start-Sleep -Milliseconds 5; continue }
        try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        return
    }
    throw 'FakeLogBusy'
}

function Invoke-QuietScriptsTestWorker {
    param([string]$RequestPath)
    $request = Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json -AsHashtable
    $name = [IO.Path]::GetFileName($request.Plan.Files[0]).Split('.')[0]
    Add-FakeLog ('start {0} {1}' -f $name, [DateTime]::UtcNow.Ticks)
    # Paired workers wait, bounded, for each other's start: their overlap then proves concurrency without relying on
    # process start-up being faster than the sleep below. A scheduler that serializes them still yields a peak of 1.
    $pair = @($env:QUIETLY_FAKE_PAIR -split ',' | Where-Object { $_ })
    if ($name -in $pair) {
        $peer = 'start ' + @($pair | Where-Object { $_ -ne $name })[0] + ' '
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        while ([DateTime]::UtcNow -lt $deadline) {
            $lines = try { [IO.File]::ReadAllLines($env:QUIETLY_FAKE_LOG) } catch [IO.IOException] { @() }
            if (@($lines | Where-Object { $_.StartsWith($peer) }).Count) { break }
            Start-Sleep -Milliseconds 20
        }
    }
    if ($name -eq 'slow') {
        $hidden=if($IsWindows){@{WindowStyle='Hidden'}}else{@{}};$child = Start-Process -FilePath ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -ArgumentList '-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 60' -PassThru @hidden
        Add-FakeLog ('child {0} {1}' -f $child.Id, [DateTime]::UtcNow.Ticks)
    }
    Start-Sleep -Milliseconds $(if ($name -eq 'slow') { 30000 } else { 700 })
    if ($name -ne 'crash') { [IO.File]::WriteAllText([IO.Path]::Combine($request.RunDirectory, 'report.json'), ('{"Passed":1,"Lines":' + ($request.Configuration.Filter.ExcludeLine | ConvertTo-Json -Compress -AsArray) + '}')) }
    Add-FakeLog ('end {0} {1}' -f $name, [DateTime]::UtcNow.Ticks)
}
'@
        $script:library = @($shards | Where-Object Name -EQ 'ScriptsTestShards')[0].Path
        # The scheduler runs in its own runspace under a watchdog: a scheduler that never returns fails the test
        # instead of hanging the run. OnShard is source text, run there with the shared list as its fourth argument.
        $script:runShards = { param([object[]]$Items, [int]$Limit, [string]$OnShard, $Seen)
            $run = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
            $env:QUIETLY_FAKE_LOG = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.log')
            $request = @{ RunDirectory = $run; WorkspaceRoot = 'w'; ScriptsRoot = 's'; Seed = 1; PesterModulePath = 'p'; Plan = @{ Kind = 'Unit'; TestsRoot = $root; Files = @(); Partial = $false } }
            $runner = [powershell]::Create()
            $stopped = $true
            try {
                $null = $runner.AddScript({
                        param($Library, $Request, $Items, $Limit, $Worker, $OnShard, $Seen)
                        $ErrorActionPreference = 'Stop'
                        Import-Module $Library -DisableNameChecking -ErrorAction Stop
                        $callback = if ($OnShard) { $user = [scriptblock]::Create($OnShard); { param($result, $done, $total) & $user $result $done $total $Seen }.GetNewClosure() }
                        Invoke-QuietScriptsTestShards -Request $Request -Items $Items -ThrottleLimit $Limit -ModulePath $Worker -OnShard $callback | ForEach-Object { $_ }
                    }).AddArgument($library).AddArgument($request).AddArgument($Items).AddArgument($Limit).AddArgument($fakeModule).AddArgument($OnShard).AddArgument($Seen)
                $async = $runner.BeginInvoke()
                if (!$async.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds(30))) {
                    $stopping = $runner.BeginStop($null, $null)
                    $stopped = $stopping.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds(10))
                    throw 'ScriptsTestShardsHung: the scheduler did not return within 30 seconds'
                }
                $results = @($runner.EndInvoke($async))
                if ($runner.HadErrors) { throw ('ScriptsTestShardsErrors: ' + (@($runner.Streams.Error) -join '; ')) }
            } finally {
                if ($stopped) { $runner.Dispose() }
                $log = if ([IO.File]::Exists($env:QUIETLY_FAKE_LOG)) { [IO.File]::ReadAllLines($env:QUIETLY_FAKE_LOG) } else { @() }
                $env:QUIETLY_FAKE_LOG = $null
            }
            [pscustomobject]@{ Run = $run; Results = $results; Log = $log }
        }
        $script:peak = { param([string[]]$Log)
            $events = @($Log | ForEach-Object { $kind, $name, $ticks = $_ -split ' '; [pscustomobject]@{ Delta = $(if ($kind -eq 'start') { 1 } else { -1 }); Ticks = [long]$ticks } } | Sort-Object Ticks, Delta)
            $current = 0; $max = 0; foreach ($change in $events) { $current += $change.Delta; $max = [Math]::Max($max, $current) }; $max }
    }

    It 'runs every item once in its own directory, no more than the limit at once, and reports each one' {
        $seen = [Collections.Generic.List[string]]::new()
        $items = @(foreach ($name in 'one', 'two', 'three', 'four', 'five') { & $item ([IO.Path]::Combine($root, "$name.Tests.ps1")) })
        $items[4] = & $item $items[4].File 1 2 @('five:3') @('five:7')
        $env:QUIETLY_FAKE_PAIR = 'one,two'
        try { $outcome = & $runShards $items 2 'param($result, $done, $total, $seen) $seen.Add((''{0}/{1} {2}'' -f $done, $total, [IO.Path]::GetFileName($result.File)))' $seen }
        finally { $env:QUIETLY_FAKE_PAIR = $null }
        @($outcome.Results).Count | Should -Be 5
        @($outcome.Results | ForEach-Object { $_.Report.Passed }) | Should -Be @(1, 1, 1, 1, 1)
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($outcome.Run, 'shards')) -Directory | ForEach-Object {$_.Name}) | Should -Be @('0000', '0001', '0002', '0003', '0004')
        ($outcome.Results | Where-Object { $_.File -like '*five*' }).Report.Lines | Should -Be @('five:7')
        & $peak $outcome.Log | Should -Be 2
        # The first two workers start a few milliseconds apart and may log in either order; the next ones wait for a free slot.
        @(@($outcome.Log | Where-Object { $_ -like 'start *' } | ForEach-Object { ($_ -split ' ')[1] })[0..1] | Sort-Object) | Should -Be @('one', 'two') -Because 'items start in plan order'
        $seen.Count | Should -Be 5
        $seen[-1] | Should -BeLike '5/5 *'
        [IO.File]::Exists([IO.Path]::Combine($outcome.Run, 'shards', '0000', 'output.log')) | Should -BeTrue
    }

    It 'returns the error of an item whose worker saved no report' {
        $outcome = & $runShards @(& $item ([IO.Path]::Combine($root, 'crash.Tests.ps1'))) 4
        $outcome.Results[0].Report | Should -BeNullOrEmpty
        $outcome.Results[0].Error | Should -BeExactly 'the worker saved no report'
    }

    It 'stops the running workers and their child processes when the run is interrupted' {
        $items = @(foreach ($name in 'slow', 'fast', 'later') { & $item ([IO.Path]::Combine($root, "$name.Tests.ps1")) })
        $clock = [Diagnostics.Stopwatch]::StartNew()
        # The interruption waits until the slow worker has logged its child: on a loaded host, starting it takes longer
        # than the fast worker.
        $interrupt = '$deadline = [DateTime]::UtcNow.AddSeconds(15); while ([DateTime]::UtcNow -lt $deadline -and !([IO.File]::Exists($env:QUIETLY_FAKE_LOG) -and @($(try { [IO.File]::ReadAllLines($env:QUIETLY_FAKE_LOG) } catch [IO.IOException] { }) | Where-Object { $_ -like ''child *'' }).Count)) { Start-Sleep -Milliseconds 50 }; throw ''interrupted'''
        { & $runShards $items 2 $interrupt } | Should -Throw '*interrupted*'
        $clock.Elapsed.TotalSeconds | Should -BeLessThan 25 -Because 'the slow worker is not awaited'
        Start-Sleep -Milliseconds 1000
        $log = [IO.File]::ReadAllLines(@(Get-ChildItem -LiteralPath $TestDrive -Filter '*.log' | Sort-Object LastWriteTimeUtc)[-1].FullName)
        $childLine = @($log | Where-Object { $_ -like 'child *' })[0]
        $childLine | Should -Not -BeNullOrEmpty -Because 'the slow worker started its child before the interruption'
        $childId = [int]($childLine -split ' ')[1]
        # Never look up process 0: on Linux it stands for the process group, and killing it kills the whole test run.
        $childId | Should -BeGreaterThan 0
        $child = Get-Process -Id $childId -ErrorAction SilentlyContinue
        try { $child | Should -BeNullOrEmpty -Because 'the whole process tree of the slow worker is killed' }
        finally { if ($child) { $child.Kill(); $child.Dispose() } }
        @($log | Where-Object { $_ -like 'start *' } | ForEach-Object { ($_ -split ' ')[1] } | Sort-Object) | Should -Be @('fast', 'slow') -Because 'no item starts after the interruption'
        @($log | Where-Object { $_ -like 'end *' } | ForEach-Object { ($_ -split ' ')[1] }) | Should -Be @('fast') -Because 'the slow worker still running is killed'
    }
}

# The scheduler in process, for coverage of its real adapters: no watchdog bounds it, so it comes after the watchdog
# tests above, which a mutation run (stopping at its first failure) reaches first when a mutant never returns.
Describe 'Invoke-QuietScriptsTestShards' {
    BeforeAll {
        # Real short-lived processes stand in for workers: the scheduler waits on, reads and kills real handles.
        $script:startChild = { param([string]$Command)
            $info = [Diagnostics.ProcessStartInfo]::new([Environment]::ProcessPath)
            foreach ($argument in '-NoProfile', '-NonInteractive', '-Command', $Command) { $info.ArgumentList.Add($argument) }
            $info.UseShellExecute = $false
            $info.CreateNoWindow = $true
            [Diagnostics.Process]::Start($info)
        }
    }

    BeforeEach {
        $script:run = [IO.Path]::Combine($TestDrive, 'run-' + [guid]::NewGuid().ToString('N'))
        $script:started = [Collections.Generic.List[int]]::new()
        $script:runRequest = @{ WorkspaceRoot = 'w'; ScriptsRoot = 's'; RunDirectory = $script:run; Seed = 1; PesterModulePath = 'p'
            Plan = @{ Kind = 'Unit'; TestsRoot = 't'; Files = @('a', 'b'); FullNameFilter = @(); Tag = @(); ExcludeTag = @(); Partial = $false } }
        Mock Start-QuietScriptsWorkerProcess -ModuleName ScriptsTestShards {
            $process = & $script:startChild $script:commands[$script:started.Count]
            $script:started.Add($process.Id)
            $process
        }
    }

    It 'hands each running item, an exited one included, to OnTick before collecting it' {
        $script:commands = @('exit 0', 'exit 0')
        $script:ticks = [Collections.Generic.List[string]]::new()
        $null = Invoke-QuietScriptsTestShards -Request $script:runRequest -Items @((& $item 'a'), (& $item 'b')) -ThrottleLimit 2 -ModulePath 'm.psm1' -OnShard { param($Result, $Done, $Total) $script:ticks.Add("done $($Result.File)") } -OnTick { param([object[]]$Running) foreach ($shard in $Running) { $script:ticks.Add(('{0} {1} {2} {3}' -f $shard.Item.File, $shard.Index, [IO.Path]::GetFileName($shard.Directory), $shard.Process.HasExited)) } }
        foreach ($name in 'a', 'b') {
            $index = [int]($name -eq 'b')
            $last = $script:ticks.LastIndexOf("$name $index 000$index True")
            $last | Should -BeGreaterOrEqual 0 -Because 'the item is handed over once its worker has exited'
            $last | Should -BeLessThan $script:ticks.IndexOf("done $name") -Because 'its last output is read before its result'
            @($script:ticks | Select-Object -Skip ($script:ticks.IndexOf("done $name") + 1) | Where-Object { $_ -like "$name *" }).Count | Should -Be 0 -Because 'a collected item is no longer running'
        }
    }
    It 'runs the items in order within the limit, saves each request and reports each finished item' {
        $script:commands = @('exit 0', 'exit 0')
        $script:seen = [Collections.Generic.List[string]]::new()
        $results = Invoke-QuietScriptsTestShards -Request $script:runRequest -Items @((& $item 'a'), (& $item 'b')) -ThrottleLimit 1 -ModulePath 'm.psm1' -OnShard { param($Result, $Done, $Total) $script:seen.Add("$($Result.File) $Done/$Total") }
        @($results).File | Should -Be @('a', 'b')
        @($results).Error | Should -Be @('the worker saved no report', 'the worker saved no report')
        @($results).Directory | Should -Be @([IO.Path]::Combine($script:run, 'shards', '0000'), [IO.Path]::Combine($script:run, 'shards', '0001'))
        $script:seen | Should -Be @('a 1/2', 'b 2/2')
        [IO.File]::Exists([IO.Path]::Combine($script:run, 'shards', '0001', 'request.json')) | Should -BeTrue
        Should -Invoke Start-QuietScriptsWorkerProcess -ModuleName ScriptsTestShards -Exactly 2 -ParameterFilter { $WorkerFunction -ceq 'Invoke-QuietScriptsTestWorker' -and $ModulePath -ceq 'm.psm1' -and $StandardError.EndsWith('error.log') }
    }

    It 'kills the workers still running when the run stops' {
        $script:commands = @('exit 0', 'Start-Sleep -Seconds 60')
        { Invoke-QuietScriptsTestShards -Request $script:runRequest -Items @((& $item 'a'), (& $item 'b')) -ThrottleLimit 2 -ModulePath 'm.psm1' -OnShard { throw 'stop' } } | Should -Throw -ExpectedMessage 'stop'
        $script:started | Should -HaveCount 2
        Get-Process -Id $script:started[1] -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }
}

Describe 'Wait-QuietScriptsTestShardExit' {
    It 'waits for a running worker instead of returning at once' {
        $running = [Diagnostics.Process]::GetCurrentProcess()
        try {
            $wait = { param($Process) Wait-QuietScriptsTestShardExit -Process $Process }
            # The first call pays for the compilation; the second one is measured.
            & $shards $wait $running
            $clock = [Diagnostics.Stopwatch]::StartNew()
            & $shards $wait $running
            $clock.ElapsedMilliseconds | Should -BeGreaterThan 50
        } finally { $running.Dispose() }
    }
}

Describe 'Add-QuietScriptsTestLiveLine' {
    BeforeEach { $script:state = New-QuietScriptsTestLiveShard -Path 'unused.log' -Label 'G2' }

    It 'starts with no test, no expected count and an unfinished item' {
        $state.Label | Should -BeExactly 'G2'
        $state.Passed, $state.Failed, $state.Skipped, $state.Inconclusive | Should -Be @(0, 0, 0, 0)
        $state.Expected | Should -BeNullOrEmpty
        $state.Finished | Should -BeFalse
    }

    It 'records the announced count and prints it' {
        Add-QuietScriptsTestLiveLine -State $state -Line 'Tests expected: 1234' | Should -BeNullOrEmpty -Because 'only the run total is printed'
        $state.Expected | Should -Be 1234
    }

    It 'names each result after its blocks, with its own duration, and counts it' {
        $lines = @(
            "Running tests from 'C:\t\A.Tests.ps1'", 'Describing Alpha', '  [+] first 190ms', '  Context Inner', '    [-] second 1.65s (1.6s|50ms)', '    [!] third is skipped, because no host 2ms'
            '    [?] fourth is inconclusive 1ms', '  [+] fifth 1m 3s', '      Expected 1, but got 2.', "Running tests from 'C:\t\B.Tests.ps1'", 'Describing Beta', '  [+] sixth 2s', '  [+] seventh 0,5s', '  [+] eighth'
        )
        $events = @(foreach ($line in $lines) { Add-QuietScriptsTestLiveLine -State $state -Line $line })
        $events | Should -BeExactly @("[$($symbols.Passed)][G2][Alpha > first] 190ms", "[$($symbols.Failed)][G2][Alpha > Inner > second] 2s", "[$($symbols.Skipped)][G2][Alpha > Inner > third] 2ms", "[$($symbols.Inconclusive)][G2][Alpha > Inner > fourth] 1ms", "[$($symbols.Passed)][G2][Alpha > fifth] 1m3s", "[$($symbols.Passed)][G2][Beta > sixth] 2s", "[$($symbols.Passed)][G2][Beta > seventh] 500ms", "[$($symbols.Passed)][G2][Beta > eighth]")
        $state.Passed, $state.Failed, $state.Skipped, $state.Inconclusive | Should -Be @(5, 1, 1, 1)
    }

    It 'replaces a block by the next one at its depth' {
        $null = Add-QuietScriptsTestLiveLine -State $state -Line 'Describing One'
        $null = Add-QuietScriptsTestLiveLine -State $state -Line '  Context Deep'
        $null = Add-QuietScriptsTestLiveLine -State $state -Line 'Describing Two'
        Add-QuietScriptsTestLiveLine -State $state -Line '  [+] it 3ms' | Should -BeExactly "[$($symbols.Passed)][G2][Two > it] 3ms"
    }

    It 'follows the indentation of Pester 6, one space a level, into and out of nested contexts' {
        $lines = @(
            'Describing Alpha', '  [+] first 1ms', ' Context Inner', '   [+] second 2ms', '  [+] third 3ms'
            'Describing Beta', ' Context Deep', '  Context Deeper', '    [+] fourth 4ms', ' Context Next', '   [-] fifth 5ms'
        )
        $events = @(foreach ($line in $lines) { Add-QuietScriptsTestLiveLine -State $state -Line $line })
        $events | Should -BeExactly @("[$($symbols.Passed)][G2][Alpha > first] 1ms", "[$($symbols.Passed)][G2][Alpha > Inner > second] 2ms", "[$($symbols.Passed)][G2][Alpha > third] 3ms", "[$($symbols.Passed)][G2][Beta > Deep > Deeper > fourth] 4ms", "[$($symbols.Failed)][G2][Beta > Next > fifth] 5ms")
        $state.Passed, $state.Failed | Should -Be @(4, 1)
        @($state.Blocks) | Should -BeExactly @('Beta', 'Next')
        @($state.Indents) | Should -Be @(0, 1)
        @($state.Tests | ForEach-Object { $_.Blocks -join '/' }) | Should -BeExactly @('Alpha', 'Alpha/Inner', 'Alpha', 'Beta/Deep/Deeper', 'Beta/Next') -Because 'each test keeps its blocks, outermost first, in the order it ran'
        @($state.Tests.Milliseconds) | Should -Be @(1, 2, 3, 4, 5)
    }

    It 'records a test without a duration as zero milliseconds' {
        $null = Add-QuietScriptsTestLiveLine -State $state -Line 'Describing Alpha'
        $null = Add-QuietScriptsTestLiveLine -State $state -Line '  [+] first 1.5s'
        $null = Add-QuietScriptsTestLiveLine -State $state -Line '  [+] second'
        $null = Add-QuietScriptsTestLiveLine -State $state -Line '  [+] third 2m'
        @($state.Tests.Milliseconds) | Should -Be @(1500, 0, 120000)
    }

    It 'takes a block keyword written in another case for an ordinary line' {
        $null = Add-QuietScriptsTestLiveLine -State $state -Line 'Describing Alpha'
        Add-QuietScriptsTestLiveLine -State $state -Line ' context inner' | Should -BeNullOrEmpty
        Add-QuietScriptsTestLiveLine -State $state -Line '   [+] it 3ms' | Should -BeExactly "[$($symbols.Passed)][G2][Alpha > it] 3ms"
        @($state.Blocks) | Should -BeExactly @('Alpha')
    }

    It 'keeps in the name of a test a figure followed by a unit letter in upper case' {
        $null = Add-QuietScriptsTestLiveLine -State $state -Line 'Describing Alpha'
        Add-QuietScriptsTestLiveLine -State $state -Line '  [+] copies 2M 12ms' | Should -BeExactly "[$($symbols.Passed)][G2][Alpha > copies 2M] 12ms"
    }

    It 'labels and counts each result a Quietly launcher relayed, with its blocks kept as they came' {
        $lines = @(
            "[$($symbols.Passed)][Alpha > first]", "[$($symbols.Failed)][Alpha > Inner > second]", "[$($symbols.Skipped)][Alpha > third]"
            "[$($symbols.Inconclusive)][Alpha > fourth]", "[$($symbols.Passed)][Beta > fifth] 1m3s"
        )
        $events = @(foreach ($line in $lines) { Add-QuietScriptsTestLiveLine -State $state -Line $line })
        $events | Should -Be @("[$($symbols.Passed)][G2][Alpha > first]", "[$($symbols.Failed)][G2][Alpha > Inner > second]", "[$($symbols.Skipped)][G2][Alpha > third]", "[$($symbols.Inconclusive)][G2][Alpha > fourth]", "[$($symbols.Passed)][G2][Beta > fifth] 1m3s")
        $state.Passed, $state.Failed, $state.Skipped, $state.Inconclusive | Should -Be @(2, 1, 1, 1)
        $state.Blocks.Count | Should -Be 0 -Because 'a relayed line carries its own blocks'
        $state.Tests.Count | Should -Be 0 -Because 'only the worker''s own output gives the blocks and times of its tests'
    }

    It 'prints nothing for <Case>' -ForEach @(
        @{ Case = 'an empty line'; Line = '' }
        @{ Case = 'a Pester banner'; Line = 'Pester v6.3.0' }
        @{ Case = 'a result mark without indentation'; Line = '[+] loose 1ms' }
        @{ Case = 'an odd announcement'; Line = 'Tests expected: many' }
        @{ Case = 'an indented announcement'; Line = ' Tests expected: 3' }
        @{ Case = 'an announcement in another case'; Line = 'tests expected: 3' }
    ) {
        Add-QuietScriptsTestLiveLine -State $state -Line $Line | Should -BeNullOrEmpty
        $state.Passed + $state.Failed + $state.Skipped | Should -Be 0
        $state.Expected | Should -BeNullOrEmpty
    }
}

Describe 'New-QuietScriptsTestRelayState' {
    BeforeEach { $script:relay = New-QuietScriptsTestRelayState }

    It 'starts as a relay with no label, no block, no test and no expected count' {
        $relay.Relay | Should -BeTrue
        $relay.Label | Should -BeExactly ''
        $relay.Blocks.Count | Should -Be 0
        $relay.Passed, $relay.Failed, $relay.Skipped, $relay.Inconclusive | Should -Be @(0, 0, 0, 0)
        $relay.Expected | Should -BeNullOrEmpty
        $relay.ContainsKey('Finished') | Should -BeFalse -Because 'a relay reads a live process, not a log that ends'
    }

    It 'passes the announced count on and records it' {
        Add-QuietScriptsTestLiveLine -State $relay -Line 'Tests expected: 12' | Should -BeExactly 'Tests expected: 12'
        $relay.Expected | Should -Be 12
    }

    It 'relays each result with its blocks and no label, and counts it' {
        $lines = @('Describing Alpha', '  [+] first 190ms', '  Context Inner', '    [-] second 1.65s (1.6s|50ms)', '    [!] third is skipped, because no host 2ms', '    [?] fourth is inconclusive 1ms')
        $events = @(foreach ($line in $lines) { Add-QuietScriptsTestLiveLine -State $relay -Line $line })
        $events | Should -BeExactly @("[$($symbols.Passed)][Alpha > first] 190ms", "[$($symbols.Failed)][Alpha > Inner > second] 2s", "[$($symbols.Skipped)][Alpha > Inner > third] 2ms", "[$($symbols.Inconclusive)][Alpha > Inner > fourth] 1ms")
        $relay.Passed, $relay.Failed, $relay.Skipped, $relay.Inconclusive | Should -Be @(1, 1, 1, 1)
    }

    It 'neither counts nor repeats a line that is already relayed' {
        Add-QuietScriptsTestLiveLine -State $relay -Line "[$($symbols.Passed)][Alpha > first]" | Should -BeNullOrEmpty
        $relay.Passed + $relay.Failed + $relay.Skipped + $relay.Inconclusive | Should -Be 0
    }

    It 'gives every launcher a state of its own' {
        $other = New-QuietScriptsTestRelayState
        $null = Add-QuietScriptsTestLiveLine -State $relay -Line 'Describing Alpha'
        $null = Add-QuietScriptsTestLiveLine -State $relay -Line '  [+] first 1ms'
        $other.Blocks.Count | Should -Be 0
        $other.Passed | Should -Be 0
    }
}
Describe 'Read-QuietScriptsTestLiveShard' {
    BeforeEach {
        $script:log = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.log')
        $script:state = New-QuietScriptsTestLiveShard -Path $log -Label 'G1'
        $script:append = { param([byte[]]$Bytes) $stream = [IO.File]::Open($log, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite); try { $stream.Write($Bytes, 0, $Bytes.Length) } finally { $stream.Dispose() } }
    }

    It 'reads nothing before the log exists' {
        @(Read-QuietScriptsTestLiveShard -State $state).Count | Should -Be 0
        $state.Position | Should -Be 0
    }

    It 'returns the events of complete lines only, once each, and keeps a partial line and a split character' {
        & $append ([Text.Encoding]::UTF8.GetBytes("Describing Café`r`n  [+] one 1ms`n  [+] tw"))
        @(Read-QuietScriptsTestLiveShard -State $state) | Should -BeExactly @("[$($symbols.Passed)][G1][Café > one] 1ms")
        $euro = [Text.Encoding]::UTF8.GetBytes('€')
        & $append ([Text.Encoding]::UTF8.GetBytes('o ') + $euro[0])
        @(Read-QuietScriptsTestLiveShard -State $state).Count | Should -Be 0
        & $append ($euro[1..2] + [Text.Encoding]::UTF8.GetBytes(" 2ms`n"))
        @(Read-QuietScriptsTestLiveShard -State $state) | Should -BeExactly @("[$($symbols.Passed)][G1][Café > two €] 2ms")
        $state.Passed | Should -Be 2
    }

    It 'reads the log while its writer holds it open' {
        $writer = [IO.File]::Open($log, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes("Describing Open`n  [+] one 1ms`n")
            $writer.Write($bytes, 0, $bytes.Length); $writer.Flush()
            @(Read-QuietScriptsTestLiveShard -State $state) | Should -BeExactly @("[$($symbols.Passed)][G1][Open > one] 1ms")
        } finally { $writer.Dispose() }
    }

    It 'keeps a character of four bytes split after its third byte, which gives two chars at once' {
        $face = [Text.Encoding]::UTF8.GetBytes([char]::ConvertFromUtf32(0x1F600))
        & $append ([Text.Encoding]::UTF8.GetBytes("Describing Wide`n  [+] smile ") + $face[0..2])
        @(Read-QuietScriptsTestLiveShard -State $state).Count | Should -Be 0
        & $append ([byte[]]@($face[3]) + [Text.Encoding]::UTF8.GetBytes(" 1ms`n"))
        @(Read-QuietScriptsTestLiveShard -State $state) | Should -BeExactly @("[$($symbols.Passed)][G1][Wide > smile $([char]::ConvertFromUtf32(0x1F600))] 1ms")
    }

    It 'closes the log after each read, so that the writer could take it exclusively' {
        & $append ([Text.Encoding]::UTF8.GetBytes("Describing Closed`n  [+] one 1ms`n"))
        # No garbage collection between the read and the exclusive open: a finalizer could otherwise close a stream
        # the read left open, and hide it.
        [GC]::TryStartNoGCRegion(64MB) | Should -BeTrue
        try {
            $count = @(Read-QuietScriptsTestLiveShard -State $state).Count
            $exclusive = [IO.File]::Open($log, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            $exclusive.Dispose()
        } finally { if ([Runtime.GCSettings]::LatencyMode -eq [Runtime.GCLatencyMode]::NoGCRegion) { [GC]::EndNoGCRegion() } }
        $count | Should -Be 1
    }

    It 'reads a log longer than one buffer' {
        $text = 'Describing Many' + "`n" + ((1..3000 | ForEach-Object { "  [+] test number $_ 1ms" }) -join "`n") + "`n"
        & $append ([Text.Encoding]::UTF8.GetBytes($text))
        $events = @(Read-QuietScriptsTestLiveShard -State $state)
        $events.Count | Should -Be 3000
        $events[-1] | Should -BeExactly "[$($symbols.Passed)][G1][Many > test number 3000] 1ms"
        $state.Position | Should -Be ([IO.FileInfo]::new($log).Length)
    }
}
