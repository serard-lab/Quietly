#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:matrixModule = Import-QuietTestLibrary -Name 'Show-ColdStartMatrixReport'
    # The command imports its formatter lazily; loading it first lets the table double capture the rendered data.
    & $matrixModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        Import-Module ([IO.Path]::Combine($library, 'RunFormat.psm1')) -DisableNameChecking -ErrorAction Stop
    }
    $script:checkout = & $matrixModule { Split-Path (Split-Path (Split-Path $ExecutionContext.SessionState.Module.Path -Parent) -Parent) -Parent }

    function Format-Duration($value) { & $matrixModule { param($v) Format-RunDuration $v } $value }
    function Format-Size($value) { & $matrixModule { param($v) Format-RunDataSize $v -Signed } $value }

    function New-MatrixReport {
        param([string]$Path, [DateTime]$WrittenUtc, [string]$Rid = 'linux-x64', [hashtable]$Phases, [object]$Footprint)
        $null = New-Item -ItemType Directory -Force -Path ([IO.Path]::GetDirectoryName($Path))
        $summary = [ordered]@{}
        foreach ($name in $Phases.Keys) { $summary[$name] = @{ Verdict = $Phases[$name][0]; Difference = @{ Median = $Phases[$name][1] } } }
        if ($null -eq $Footprint) { $Footprint = @{ DifferenceBytes = 4096; HostedDifferenceBytes = -2048; PackageDifferenceBytes = $null } }
        $report = [ordered]@{
            Parameters = @{ BaselineLabel = 'jit'; CandidateLabel = 'r2r' }
            Environment = @{ RuntimeIdentifier = $Rid }
            Summary = $summary
            Footprint = $Footprint
        }
        [IO.File]::WriteAllText($Path, ($report | ConvertTo-Json -Depth 8))
        [IO.File]::SetLastWriteTimeUtc($Path, $WrittenUtc)
        $Path
    }
}

Describe 'Invoke-QuietScriptShowColdStartMatrixReport' {
    BeforeEach {
        $script:tables = [Collections.Generic.List[object]]::new()
        Mock Format-RunTable -ModuleName 'Show-ColdStartMatrixReport' {
            $script:tables.Add([pscustomobject]@{ Headers = @($Headers); Rows = @($Rows); RightAligned = $(if ($null -ne $RightAligned) { , @($RightAligned) } else { 'unset' }) })
            "TABLE$($script:tables.Count)"
        }
        $script:root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $script:local = [IO.Path]::Combine($root, 'coldstart')
        $script:containers = [IO.Path]::Combine($root, 'coldstart-containers')
        $null = New-Item -ItemType Directory -Path $local, $containers
        $script:t1 = [DateTime]::new(2026, 11, 8, 9, 52, 30, [DateTimeKind]::Utc)
        $script:t2 = $t1.AddHours(1)
        $script:t3 = $t1.AddHours(2)
    }

    It 'stops on a nonterminating error while checking the report directory' {
        { Use-QuietTestNonTerminatingError -Module $matrixModule -Command Test-Path -Action {
            Invoke-QuietScriptShowColdStartMatrixReport -ArtifactsDirectory $local -ContainersDirectory $containers
        } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
    }

    It 'reports when neither location holds a matching report' {
        $output = @(Invoke-QuietScriptShowColdStartMatrixReport -ArtifactsDirectory $local -ContainersDirectory $containers)
        $output | Should -BeExactly @(
            ''
            'Project: Quietly | Task: cold-start matrix report (every run on disk)'
            "Local reports: $local"
            "Container reports: $containers"
            ''
            "No report matching 'ab-*.json' found under either location."
        )
        $tables.Count | Should -Be 0
    }

    It 'tolerates missing locations' {
        $missing = [IO.Path]::Combine($root, 'missing')
        $output = @(Invoke-QuietScriptShowColdStartMatrixReport -ArtifactsDirectory $missing -ContainersDirectory $missing -Pattern 'aa-*.json')
        $output[-1] | Should -BeExactly "No report matching 'aa-*.json' found under either location."
    }

    It 'names the default report locations of the checkout' {
        $output = @(Invoke-QuietScriptShowColdStartMatrixReport -Pattern 'zz-never-*.json')
        $output[2] | Should -BeExactly ('Local reports: ' + [IO.Path]::Combine($checkout, 'artifacts/coldstart'))
        $output[3] | Should -BeExactly ('Container reports: ' + [IO.Path]::Combine($checkout, 'artifacts/coldstart-containers'))
    }

    It 'renders local and container reports newest first with their verdict cells' {
        $null = New-MatrixReport ([IO.Path]::Combine($local, 'ab-win.json')) $t1 'win-x64' @{ Import = @('Faster', -12.5); 'First call' = @('NoChange', 0); 'Second call' = @('Slower', 3) }
        $null = New-MatrixReport ([IO.Path]::Combine($containers, 'debian-x64', 'guest', 'ab-debian.json')) $t3 '' @{ Import = @('Faster', -1) }
        $null = New-MatrixReport ([IO.Path]::Combine($containers, 'alpine-x64', 'guest', 'ab-alpine.json')) $t2 'linux-musl-x64' @{ 'Second call' = @('Faster', -0.5) } @{ DifferenceBytes = 0; HostedDifferenceBytes = $null; PackageDifferenceBytes = 10 }
        $output = @(Invoke-QuietScriptShowColdStartMatrixReport -ArtifactsDirectory $local -ContainersDirectory $containers)
        $output[5..10] | Should -BeExactly @(
            'TABLE1'
            ''
            'Footprint differences (candidate - baseline): on-disk, hosted path only, and .nupkg when measured.'
            'TABLE2'
            ''
            '3 report(s) found.'
        )
        $summary = $tables[0]
        $summary.Headers | Should -BeExactly @('Run', 'Target', 'Baseline vs. candidate', 'RID', 'Import', 'First call', 'Second call')
        $summary.RightAligned | Should -BeExactly 'unset'
        $summary.Rows.Count | Should -Be 3
        $summary.Rows[0] | Should -BeExactly @('2026-11-08 11:52', 'debian-x64', 'jit vs. r2r', '-', "Faster ($(Format-Duration -1))", '-', '-')
        $summary.Rows[1] | Should -BeExactly @('2026-11-08 10:52', 'alpine-x64', 'jit vs. r2r', 'linux-musl-x64', '-', '-', "Faster ($(Format-Duration -0.5))")
        $summary.Rows[2] | Should -BeExactly @('2026-11-08 09:52', 'windows (local)', 'jit vs. r2r', 'win-x64', "Faster ($(Format-Duration -12.5))", "NoChange (+$(Format-Duration 0))", "Slower (+$(Format-Duration 3))")
        $footprint = $tables[1]
        $footprint.Headers | Should -BeExactly @('Target', 'On disk Δ', 'Hosted path Δ', 'Package Δ')
        $footprint.RightAligned | Should -BeExactly @(1, 2, 3)
        $footprint.Rows[0] | Should -BeExactly @('debian-x64', (Format-Size 4096), (Format-Size -2048), '-')
        $footprint.Rows[1] | Should -BeExactly @('alpine-x64', (Format-Size 0), '-', (Format-Size 10))
    }

    It 'renders a report without any section as dashes, not as unreadable' {
        $empty = [IO.Path]::Combine($local, 'ab-empty.json')
        [IO.File]::WriteAllText($empty, '{}')
        [IO.File]::SetLastWriteTimeUtc($empty, $t1)
        $output = @(Invoke-QuietScriptShowColdStartMatrixReport -ArtifactsDirectory $local -ContainersDirectory $containers)
        $output[-1] | Should -BeExactly '1 report(s) found.'
        $tables[0].Rows[0] | Should -BeExactly @('2026-11-08 09:52', 'windows (local)', ' vs. ', '-', '-', '-', '-')
        $tables[1].Rows[0] | Should -BeExactly @('windows (local)', '-', '-', '-')
    }

    It 'keeps an unreadable report as a row-level error' {
        $null = New-MatrixReport ([IO.Path]::Combine($local, 'ab-good.json')) $t1 'win-x64' @{ Import = @('Faster', -2) }
        $broken = [IO.Path]::Combine($local, 'ab-broken.json')
        [IO.File]::WriteAllText($broken, '{ not json')
        [IO.File]::SetLastWriteTimeUtc($broken, $t2)
        $output = @(Invoke-QuietScriptShowColdStartMatrixReport -ArtifactsDirectory $local -ContainersDirectory $containers)
        $output[-1] | Should -BeExactly '2 report(s) found.'
        $row = $tables[0].Rows[0]
        $row[0..1] | Should -BeExactly @('2026-11-08 10:52', 'windows (local)')
        $row[2] | Should -BeLike 'unreadable: *'
        $row[3..6] | Should -BeExactly @('-', '-', '-', '-')
        $tables[0].Rows[1][4] | Should -BeExactly "Faster ($(Format-Duration -2))"
        $tables[1].Rows.Count | Should -Be 1
        $tables[1].Rows[0][0] | Should -BeExactly 'windows (local)'
    }

    It 'reads only flat local reports and container guest reports matching the pattern' {
        $null = New-MatrixReport ([IO.Path]::Combine($local, 'nested', 'ab-nested.json')) $t1 'x' @{}
        $null = New-MatrixReport ([IO.Path]::Combine($local, 'aa-control.json')) $t1 'x' @{}
        $null = New-Item -ItemType Directory -Path ([IO.Path]::Combine($local, 'ab-folder.json'))
        $null = New-MatrixReport ([IO.Path]::Combine($containers, 'run-a', 'ab-root.json')) $t1 'x' @{}
        $null = New-MatrixReport ([IO.Path]::Combine($containers, 'run-a', 'guest', 'deeper', 'ab-deep.json')) $t1 'x' @{}
        $null = New-MatrixReport ([IO.Path]::Combine($containers, 'run-b', 'guest', 'aa-control.json')) $t1 'x' @{}
        [IO.File]::WriteAllText([IO.Path]::Combine($containers, 'ab-top.json'), '{}')
        [IO.File]::WriteAllText([IO.Path]::Combine($containers, 'run-c'), '')
        $null = New-Item -ItemType Directory -Path ([IO.Path]::Combine($containers, 'run-d'))
        [IO.File]::WriteAllText([IO.Path]::Combine($containers, 'run-d', 'guest'), '')
        $output = @(Invoke-QuietScriptShowColdStartMatrixReport -ArtifactsDirectory $local -ContainersDirectory $containers)
        $output[-1] | Should -BeExactly "No report matching 'ab-*.json' found under either location."
        $output = @(Invoke-QuietScriptShowColdStartMatrixReport -ArtifactsDirectory $local -ContainersDirectory $containers -Pattern 'aa-*.json')
        $output[-1] | Should -BeExactly '2 report(s) found.'
        @($tables[0].Rows | ForEach-Object { $_[1] }) | Sort-Object | Should -BeExactly @('run-b', 'windows (local)')
    }

    It 'ignores an artifacts path that is a report file itself' {
        $file = New-MatrixReport ([IO.Path]::Combine($root, 'ab-file.json')) $t1 'x' @{}
        $output = @(Invoke-QuietScriptShowColdStartMatrixReport -ArtifactsDirectory $file -ContainersDirectory $file)
        $output[-1] | Should -BeExactly "No report matching 'ab-*.json' found under either location."
    }

    It 'rejects an empty pattern' {
        { Invoke-QuietScriptShowColdStartMatrixReport -ArtifactsDirectory $local -Pattern '' } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptShowColdStartMatrixReport'
    }
}
