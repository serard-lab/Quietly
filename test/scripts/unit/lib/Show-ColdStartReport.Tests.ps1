#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:reportModule = Import-QuietTestLibrary -Name 'Show-ColdStartReport'
    # The command imports its formatter lazily; loading it first lets the table double capture the rendered data.
    & $reportModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        Import-Module ([IO.Path]::Combine($library, 'RunFormat.psm1')) -DisableNameChecking -ErrorAction Stop
    }
    $script:checkout = & $reportModule { Split-Path (Split-Path (Split-Path $ExecutionContext.SessionState.Module.Path -Parent) -Parent) -Parent }

    function Format-Duration($value) { & $reportModule { param($v) Format-RunDuration $v } $value }
    function Format-Size($value, [switch]$Signed) { & $reportModule { param($v, $s) Format-RunDataSize $v -Signed:$s } $value $Signed }

    function New-ColdStartReport {
        param([string]$Path, [switch]$Legacy)
        $footprint = [ordered]@{
            BaselineBytes = 1048576; CandidateBytes = 3145728; DifferenceBytes = 2097152
            BaselineHostedBytes = 524288; CandidateHostedBytes = 786432; HostedDifferenceBytes = 262144
            BaselinePackageBytes = 2048; CandidatePackageBytes = 1024; PackageDifferenceBytes = -1024
        }
        if ($Legacy) { foreach ($key in @($footprint.Keys)) { if ($key -match 'Hosted|Package') { $footprint[$key] = $null } } }
        $report = [ordered]@{
            Parameters = [ordered]@{ BaselineLabel = 'jit'; CandidateLabel = 'readytorun' }
            Environment = [ordered]@{ MachineName = 'bench-01'; PowerShell = '7.7.1'; Clr = '11.0.1'; RuntimeIdentifier = 'win-x64' }
            Summary = [ordered]@{
                Import = [ordered]@{ Baseline = @{ Median = 150.5 }; Candidate = @{ Median = 90.25 }; Difference = @{ Median = -60.25; Low = -70; High = -50 }; Verdict = 'Faster' }
                FirstCommand = [ordered]@{ Baseline = @{ Median = 40 }; Candidate = @{ Median = 41 }; Difference = @{ Median = 1; Low = -2; High = 3 }; Verdict = 'NoChange' }
            }
            Footprint = $footprint
        }
        [IO.File]::WriteAllText($Path, ($report | ConvertTo-Json -Depth 8))
        $Path
    }
}

Describe 'Invoke-QuietScriptShowColdStartReport' {
    BeforeEach {
        $script:tables = [Collections.Generic.List[object]]::new()
        Mock Format-RunTable -ModuleName 'Show-ColdStartReport' {
            $script:tables.Add([pscustomobject]@{ Headers = @($Headers); Rows = @($Rows); RightAligned = @($RightAligned) })
            "TABLE$($script:tables.Count)"
        }
        $script:directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $directory
    }

    It 'renders the identity lines and both tables of an explicit report' {
        $path = New-ColdStartReport ([IO.Path]::Combine($directory, 'ab-explicit.json'))
        $output = @(Invoke-QuietScriptShowColdStartReport -Path $path)
        $output[0..4] | Should -BeExactly @(
            ''
            'Project: Quietly | Task: cold-start report (jit vs. readytorun)'
            "Report: $path"
            'Machine: bench-01 | PowerShell 7.7.1 | CLR 11.0.1 | RID win-x64'
            ''
        )
        $output[5] | Should -BeExactly 'TABLE1'
        $output[6] | Should -BeExactly ''
        $output[7] | Should -BeLike "Module footprint: 'On disk' is every file under the module root*"
        $output[8] | Should -BeExactly 'TABLE2'
        $output[9] | Should -BeExactly ''
        $output.Count | Should -Be 10
    }

    It 'stops at a failed read instead of rendering an empty report' {
        $path = New-ColdStartReport ([IO.Path]::Combine($directory, 'ab-unread.json'))
        {
            Use-QuietTestNonTerminatingError -Module $reportModule -Command 'Read-RunTextFile' -Action { Invoke-QuietScriptShowColdStartReport -Path $path }
        } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
        $tables.Count | Should -Be 0
    }

    It 'lists every phase with its medians, interval and verdict' {
        $path = New-ColdStartReport ([IO.Path]::Combine($directory, 'ab-phases.json'))
        $null = Invoke-QuietScriptShowColdStartReport -Path $path
        $summary = $tables[0]
        $summary.Headers | Should -BeExactly @('Phase', 'Baseline (jit)', 'Candidate (readytorun)', 'Difference (95% CI)', 'Verdict')
        $summary.RightAligned | Should -BeExactly @(1, 2)
        $summary.Rows.Count | Should -Be 2
        $summary.Rows[0] | Should -BeExactly @('Import', (Format-Duration 150.5), (Format-Duration 90.25), "$(Format-Duration -60.25) [$(Format-Duration -70), $(Format-Duration -50)]", 'Faster')
        $summary.Rows[1] | Should -BeExactly @('FirstCommand', (Format-Duration 40), (Format-Duration 41), "$(Format-Duration 1) [$(Format-Duration -2), $(Format-Duration 3)]", 'NoChange')
    }

    It 'reports the footprint of both variants and their signed difference' {
        $path = New-ColdStartReport ([IO.Path]::Combine($directory, 'ab-footprint.json'))
        $output = @(Invoke-QuietScriptShowColdStartReport -Path $path)
        $footprint = $tables[1]
        $footprint.Headers | Should -BeExactly @('Variant', 'On disk', 'Hosted path', 'Package (.nupkg)')
        $footprint.RightAligned | Should -BeExactly @(1, 2, 3)
        $footprint.Rows[0] | Should -BeExactly @('jit', (Format-Size 1048576), (Format-Size 524288), (Format-Size 2048))
        $footprint.Rows[1] | Should -BeExactly @('readytorun', (Format-Size 3145728), (Format-Size 786432), (Format-Size 1024))
        $footprint.Rows[2] | Should -BeExactly @('Difference (candidate - baseline)', (Format-Size 2097152 -Signed), (Format-Size 262144 -Signed), (Format-Size -1024 -Signed))
        $output[7] | Should -Not -Match 'predating|not measured'
        $output[7] | Should -BeLike "*'Package' is the .nupkg size Compress-PSResource would publish."
    }

    It 'explains the dashes of a report predating hosted and package measurements' {
        $path = New-ColdStartReport ([IO.Path]::Combine($directory, 'ab-legacy.json')) -Legacy
        $output = @(Invoke-QuietScriptShowColdStartReport -Path $path)
        $output[7] | Should -BeLike "*(Auto hosting), shown as - for reports predating this measurement; 'Package'*"
        $output[7] | Should -BeLike '*Compress-PSResource (not measured for this report; rerun with -MeasurePackageSize to fill it) would publish.'
        $tables[1].Rows[0][2] | Should -BeExactly '-'
        $tables[1].Rows[2][3] | Should -BeExactly '-'
    }

    It 'resolves a relative report path against the current location' {
        $path = New-ColdStartReport ([IO.Path]::Combine($directory, 'ab-relative.json'))
        Push-Location -LiteralPath $directory
        try { $output = @(Invoke-QuietScriptShowColdStartReport -Path 'ab-relative.json') }
        finally { Pop-Location }
        $output[2] | Should -BeExactly "Report: $path"
    }

    It 'renders the newest report matching the pattern when no path is given' {
        $old = New-ColdStartReport ([IO.Path]::Combine($directory, 'ab-old.json'))
        $new = New-ColdStartReport ([IO.Path]::Combine($directory, 'ab-new.json'))
        $control = New-ColdStartReport ([IO.Path]::Combine($directory, 'aa-control.json'))
        [IO.File]::SetLastWriteTimeUtc($old, [DateTime]::UtcNow.AddHours(-2))
        [IO.File]::SetLastWriteTimeUtc($new, [DateTime]::UtcNow.AddHours(-1))
        [IO.File]::SetLastWriteTimeUtc($control, [DateTime]::UtcNow)
        (@(Invoke-QuietScriptShowColdStartReport -ArtifactsDirectory $directory))[2] | Should -BeExactly "Report: $new"
        (@(Invoke-QuietScriptShowColdStartReport -ArtifactsDirectory $directory -Pattern 'aa-*.json'))[2] | Should -BeExactly "Report: $control"
    }

    It 'ignores directories and nested reports when searching' {
        $null = New-Item -ItemType Directory -Path ([IO.Path]::Combine($directory, 'ab-folder.json'))
        $nested = [IO.Path]::Combine($directory, 'nested')
        $null = New-Item -ItemType Directory -Path $nested
        $null = New-ColdStartReport ([IO.Path]::Combine($nested, 'ab-nested.json'))
        { Invoke-QuietScriptShowColdStartReport -ArtifactsDirectory $directory } | Should -Throw -ExpectedMessage "ColdStartReportNotFound: no file matching 'ab-*.json' under $directory"
    }

    It 'names the default artifacts directory when no report exists there' {
        $expected = [IO.Path]::Combine($checkout, 'artifacts/coldstart')
        { Invoke-QuietScriptShowColdStartReport -Pattern 'zz-never-*.json' } | Should -Throw -ExpectedMessage "ColdStartReportNotFound: no file matching 'zz-never-*.json' under $expected"
    }

    It 'reports a missing artifacts directory as no report' {
        $missing = [IO.Path]::Combine($directory, 'missing')
        { Invoke-QuietScriptShowColdStartReport -ArtifactsDirectory $missing } | Should -Throw -ExpectedMessage "ColdStartReportNotFound: no file matching 'ab-*.json' under $missing"
    }

    It 'rejects an empty pattern' {
        { Invoke-QuietScriptShowColdStartReport -ArtifactsDirectory $directory -Pattern '' } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptShowColdStartReport'
    }
}
