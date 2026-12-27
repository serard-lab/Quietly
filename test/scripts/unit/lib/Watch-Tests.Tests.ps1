#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null = Import-QuietTestLibrary -Name 'Watch-Tests'
    $library = (Get-Module 'Watch-Tests').Path
    # The monitor writes straight to the console and loops while the console is interactive. A child pwsh with
    # redirected output takes the non-interactive path: one 110x20 frame per call, then return.
    function New-WatchRun {
        param([string]$Name, [object]$Status, [string]$Stdout, [string]$Stderr)
        $directory = [IO.Path]::Combine($TestDrive, $Name)
        $null = New-Item -ItemType Directory -Path $directory
        if ($Status -is [string]) { [IO.File]::WriteAllText([IO.Path]::Combine($directory, 'status.json'), $Status) }
        elseif ($null -ne $Status) { [IO.File]::WriteAllText([IO.Path]::Combine($directory, 'status.json'), ($Status | ConvertTo-Json -Depth 6)) }
        if ($null -ne $Stdout) { [IO.File]::WriteAllText([IO.Path]::Combine($directory, 'worker.stdout.log'), $Stdout) }
        if ($null -ne $Stderr) { [IO.File]::WriteAllText([IO.Path]::Combine($directory, 'worker.stderr.log'), $Stderr) }
        $directory
    }
    $started = '2026-12-12T10:00:00.0000000+00:00'
    $finished = '2026-12-12T10:01:05.0000000+00:00'
    $script:dirs = [ordered]@{
        Missing = New-WatchRun 'missing' $null
        Malformed = New-WatchRun 'malformed' '{ not json'
        Single = New-WatchRun 'single' ([ordered]@{
                Project = 'Quietly.Tests'; Task = 'Core tests'; Workspace = 'C:/ws'; ProjectDirectory = 'C:/ws/core'
                Platform = 'win-x64'; State = 'Running'; StartedUtc = $started; FinishedUtc = $finished; ProcessId = 4242
                Passed = 3; Failed = $null; Expected = 40; ExpectedPartial = $true; Case = 'case-one'; Error = "`e[31mred`e[0m"
            }) (((1..10) | ForEach-Object { "out-$_" }) -join "`n") "err-1`nerr-2`npartial"
        Runs = New-WatchRun 'runs' ([ordered]@{
                Project = 'P'; Task = 'T'; Workspace = 'W'; ProjectDirectory = 'D'; Platform = 'linux'; State = 'Success'
                StartedUtc = $started; FinishedUtc = $finished; ContainerId = 'abc123'; Passed = 1; Failed = 0; Case = 'c'
                Runs = @(
                    [ordered]@{ Platform = 'linux-x64'; State = 'Success'; StartedUtc = $started; FinishedUtc = $finished; Identity = 'job-1' }
                    [ordered]@{ Platform = 'linux-arm64'; State = 'Pending'; StartedUtc = $null; Identity = 'job-2' }
                )
            })
        Container = New-WatchRun 'container' ([ordered]@{
                Project = 'P'; Task = 'T'; Workspace = 'W'; ProjectDirectory = 'D'; Platform = 'linux-musl-x64'; State = 'Failed'
                StartedUtc = $started; FinishedUtc = $finished; ContainerId = 'c0ffee'; ProcessId = 1; Passed = $null; Failed = 2
                Case = ('x' * 200); Runs = @()
            })
        Mutation = New-WatchRun 'mutation' ([ordered]@{
                Project = 'P'; Task = 'T'; Workspace = 'W'; ProjectDirectory = 'D'; Platform = 'win-x64'; State = 'Running'
                StartedUtc = $started; FinishedUtc = $finished; ProcessId = 516; Passed = 12; Failed = 1; Expected = 40; ExpectedPartial = $false; Case = 'Sign 13/40'
                Counters = [ordered]@{ Killed = 11; Survived = 1; Timeout = 1; Cached = 3 }
            })
        Wide = New-WatchRun 'wide' ([ordered]@{
                Project = 'P'; Task = 'T'; Workspace = ('漢' * 60); ProjectDirectory = ('e' + [char]0x301) * 3; Platform = 'p'; State = 'Running'
                StartedUtc = $started; FinishedUtc = $finished; ProcessId = 7; Passed = 0; Failed = 0; Case = "two`nlines"
            })
    }
    $driver = [IO.Path]::Combine($TestDrive, 'drive-watch.ps1')
    [IO.File]::WriteAllText($driver, @'
param([string]$Library, [string]$Directories)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Import-Module $Library -DisableNameChecking -ErrorAction Stop
foreach ($directory in $Directories.Split('|')) {
    [Console]::WriteLine('=== ' + [IO.Path]::GetFileName($directory))
    Invoke-QuietScriptWatchTests -RunDirectory $directory
}
[Console]::WriteLine('=== end')
'@)
    $start = [Diagnostics.ProcessStartInfo]::new([IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })))
    foreach ($argument in @('-NoProfile', '-NonInteractive', '-File', $driver, '-Library', $library, '-Directories', ($dirs.Values -join '|'))) { $start.ArgumentList.Add($argument) }
    $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true; $start.UseShellExecute = $false
    $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $process = [Diagnostics.Process]::Start($start)
    $errorTask = $process.StandardError.ReadToEndAsync()
    $outputTask = $process.StandardOutput.ReadToEndAsync()
    if (!$process.WaitForExit(60000)) { $process.Kill($true); throw 'WatchDriverTimeout' }
    $text = $outputTask.GetAwaiter().GetResult()
    $script:driverError = $errorTask.GetAwaiter().GetResult()
    $script:frames = @{}
    $current = $null
    foreach ($line in ($text -split '\r?\n')) {
        if ($line -cmatch '\A=== (?<name>\S+)\z') { $current = $Matches['name']; $frames[$current] = [Collections.Generic.List[string]]::new(); continue }
        if ($null -ne $current) { $frames[$current].Add($line) }
    }
    function Get-Frame([string]$Name) { @($frames[$Name] | Where-Object { $_ -ne '' }) }
    # A line longer than the frame (a deep TestDrive path) is clipped to one column less, followed by an ellipsis.
    function Format-Padded([string]$Text, [int]$Width = 110) { if ($Text.Length -gt $Width) { $Text.Substring(0, $Width - 1) + '…' } else { $Text + (' ' * ($Width - $Text.Length)) } }
    function Format-Row([string[]]$Cells, [switch]$Data, [int[]]$Widths = @(41, 12, 10, 12, 8, 8, 9), [int]$Width = 110) {
        $widths = $Widths
        $formatted = for ($i = 0; $i -lt $widths.Count; $i++) { if ($Data -and $i -ge 2) { $Cells[$i].PadLeft($widths[$i]) } else { $Cells[$i].PadRight($widths[$i]) } }
        Format-Padded ('|' + ($formatted -join '|') + '|') $Width
    }
    function Format-Border([int[]]$Widths, [string]$Left, [string]$Middle, [string]$Right, [int]$Width = 110) {
        Format-Padded ($Left + (($Widths | ForEach-Object { '─' * $_ }) -join $Middle) + $Right) $Width
    }
}

Describe 'Invoke-QuietScriptWatchTests' {
    It 'renders every scenario without error' {
        $driverError | Should -BeNullOrEmpty
        $frames.Keys | Sort-Object | Should -BeExactly @('container', 'end', 'malformed', 'missing', 'mutation', 'runs', 'single', 'wide')
    }

    It 'renders nothing until a readable status exists' {
        Get-Frame 'missing' | Should -BeNullOrEmpty
        Get-Frame 'malformed' | Should -BeNullOrEmpty
    }

    It 'renders a single run with its identity, counts, error and report activity' {
        $frame = Get-Frame 'single'
        $border = '─' * 41 + '┬' + '─' * 12 + '┬' + '─' * 10 + '┬' + '─' * 12 + '┬' + '─' * 8 + '┬' + '─' * 8 + '┬' + '─' * 9
        $frame[0..10] | Should -BeExactly @(
            Format-Padded 'Project: Quietly.Tests | Task: Core tests'
            Format-Padded 'C:/ws'
            Format-Padded 'C:/ws/core'
            Format-Padded ('┌' + $border + '┐')
            Format-Row @('Platform', 'State', 'Duration', 'Process', 'Passed', 'Failed', 'Total')
            Format-Row @('win-x64', 'Running', '1m5s', '4242', '3', '-', '40+') -Data
            Format-Padded ('└' + $border.Replace('┬', '┴') + '┘')
            Format-Padded 'case-one'
            Format-Padded "Report: $($dirs.Single)"
            ("`e[31mred`e[0m" + ' ' * 107)
            Format-Padded 'Report activity | bytes=79 | lines=11 (not test counts)'
        )
    }

    It 'fills the remaining height with the tail of each worker log and its pending line' {
        $frame = Get-Frame 'single'
        $frame.Count | Should -Be 19
        $frame[11..18] | Should -BeExactly @(
            (6..10 | ForEach-Object { Format-Padded "out-$_" })
            Format-Padded 'err-1'
            Format-Padded 'err-2'
            Format-Padded 'partial'
        )
    }

    It 'shows the counters a status names in place of Passed and Failed' {
        $frame = Get-Frame 'mutation'
        $widths = @(19, 12, 10, 12, 9, 9, 9, 9, 9)
        $frame[3..6] | Should -BeExactly @(
            Format-Padded ('┌' + (($widths | ForEach-Object { '─' * $_ }) -join '┬') + '┐')
            Format-Row @('Platform', 'State', 'Duration', 'Process', 'Killed', 'Survived', 'Timeout', 'Cached', 'Total') -Widths $widths
            Format-Row @('win-x64', 'Running', '1m5s', '516', '11', '1', '1', '3', '40') -Data -Widths $widths
            Format-Padded ('└' + (($widths | ForEach-Object { '─' * $_ }) -join '┴') + '┘')
        )
        $frame[7] | Should -BeExactly (Format-Padded 'Sign 13/40')
    }

    It 'lists the jobs of a multi-run status' {
        $frame = Get-Frame 'runs'
        $frame[4..7] | Should -BeExactly @(
            Format-Row @('Platform', 'State', 'Duration', 'Job', 'Passed', 'Failed', 'Total')
            Format-Row @('linux-x64', 'Success', '1m5s', 'job-1', '-', '-', '-') -Data
            Format-Row @('linux-arm64', 'Pending', '-', 'job-2', '-', '-', '-') -Data
            Format-Padded ('└' + ('─' * 41) + '┴' + ('─' * 12) + '┴' + ('─' * 10) + '┴' + ('─' * 12) + '┴' + ('─' * 8) + '┴' + ('─' * 8) + '┴' + ('─' * 9) + '┘')
        )
        $frame[10] | Should -BeExactly (Format-Padded 'Report activity | bytes=0 | lines=0 (not test counts)')
        $frame.Count | Should -Be 11
    }

    It 'identifies a container run and clips an overlong case' {
        $frame = Get-Frame 'container'
        $frame[5] | Should -BeExactly (Format-Row @('linux-musl-x64', 'Failed', '1m5s', 'c0ffee', '-', '2', '-') -Data)
        $frame[7] | Should -BeExactly (('x' * 109) + '…')
    }

    It 'measures wide characters and combining marks and flattens line breaks' {
        $frame = Get-Frame 'wide'
        $frame[1] | Should -BeExactly (('漢' * 54) + '…' + ' ')
        $frame[2] | Should -BeExactly ((('e' + [char]0x301) * 3) + (' ' * 107))
        $frame[7] | Should -BeExactly (Format-Padded 'two lines')
    }
}

Describe 'Invoke-QuietScriptWatchTests in process' {
    BeforeAll {
        $script:watch = (Get-Command Invoke-QuietScriptWatchTests -CommandType Function).Module
        # Captures what the monitor writes to the console; the doubles replace its console operations.
        # A monitor without a console draws one frame: it must reach none of the operations of an interactive one.
        function Invoke-WatchInProcess([string]$Directory, [hashtable]$Doubles = @{}) {
            $all = @{
                'Test-QuietWatchInteractive' = { $false }
                'Set-QuietWatchCursorVisible' = { throw 'UnexpectedWatchCursor' }
                'Get-QuietWatchConsoleSize' = { throw 'UnexpectedWatchSize' }
                'Set-QuietWatchTitle' = { throw 'UnexpectedWatchTitle' }
                'Write-QuietWatchFrame' = { throw 'UnexpectedWatchFrame' }
                'Wait-QuietWatchInterval' = { throw 'UnexpectedWatchWait' }
            }
            foreach ($key in $Doubles.Keys) { $all[$key] = $Doubles[$key] }
            $writer = [IO.StringWriter]::new()
            $saved = [Console]::Out
            [Console]::SetOut($writer)
            try {
                Use-QuietTestFunctionDouble -Module $script:watch -Doubles $all -Action { Invoke-QuietScriptWatchTests -RunDirectory $Directory }
            } finally { [Console]::SetOut($saved) }
            @($writer.ToString() -split '\r?\n' | Where-Object { $_ -ne '' })
        }
        # Drives the interactive loop: the frames, titles, cursor changes and waits are recorded, and a monitor that
        # waits a third time is still running.
        function Invoke-WatchInteractive([string]$Directory, [int]$Width, [int]$Height) {
            $script:watchSize = [pscustomobject]@{ Width = $Width; Height = $Height }
            $script:drawn = [Collections.Generic.List[object]]::new()
            $script:titles = [Collections.Generic.List[string]]::new()
            $script:waits = [Collections.Generic.List[int]]::new()
            $null = Invoke-WatchInProcess $Directory @{
                'Test-QuietWatchInteractive' = { $true }
                'Set-QuietWatchCursorVisible' = { $true }
                'Get-QuietWatchConsoleSize' = { $script:watchSize }
                'Set-QuietWatchTitle' = { param($Title) $script:titles.Add($Title) }
                'Write-QuietWatchFrame' = { param($Lines, $Width, $Height) $script:drawn.Add([pscustomobject]@{ Lines = @($Lines); Width = $Width; Height = $Height }) }
                'Wait-QuietWatchInterval' = { param($Milliseconds) $script:waits.Add($Milliseconds); if ($script:waits.Count -ge 3) { throw 'WatchStillRunning' } }
            }
        }
        function New-WatchStatus([hashtable]$Fields = @{}) {
            $status = [ordered]@{
                Project = 'P'; Task = 'T'; Workspace = 'W'; ProjectDirectory = 'D'; Platform = 'win-x64'; State = 'Success'
                StartedUtc = $started; FinishedUtc = $finished; ProcessId = 9; Passed = 3; Failed = 0; Case = 'case'
            }
            foreach ($key in $Fields.Keys) { $status[$key] = $Fields[$key] }
            $status
        }
        function New-WatchDirectory([hashtable]$Fields = @{}, [string]$Stdout, [string]$Stderr, [switch]$Saved) {
            $directory = New-WatchRun ('case-' + [guid]::NewGuid().ToString('N')) (New-WatchStatus $Fields) $Stdout $Stderr
            if ($Saved) { [IO.File]::WriteAllText([IO.Path]::Combine($directory, 'summary.json'), '{}') }
            $directory
        }
        $script:longOut = (1..12 | ForEach-Object { "o-$_" }) -join "`n"
        $script:longError = (1..12 | ForEach-Object { "e-$_" }) -join "`n"
    }

    It 'reads a status that its writer still holds open' {
        $directory = New-WatchDirectory
        $writer = [IO.FileStream]::new([IO.Path]::Combine($directory, 'status.json'), [IO.FileMode]::Open, [IO.FileAccess]::Write, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try { $frame = Invoke-WatchInProcess $directory } finally { $writer.Dispose() }
        $frame[0] | Should -BeExactly (Format-Padded 'Project: P | Task: T')
    }

    It 'measures U+<Hex> as <Columns> column(s)' -ForEach @(
        @{ Hex = '10FF'; Columns = 1 }, @{ Hex = '1100'; Columns = 2 }, @{ Hex = '115F'; Columns = 2 }, @{ Hex = '1160'; Columns = 1 }
        @{ Hex = '2E7F'; Columns = 1 }, @{ Hex = '2E80'; Columns = 2 }, @{ Hex = 'A4CF'; Columns = 2 }, @{ Hex = 'A4D0'; Columns = 1 }
        @{ Hex = 'ABFF'; Columns = 1 }, @{ Hex = 'AC00'; Columns = 2 }, @{ Hex = 'D7A3'; Columns = 2 }, @{ Hex = 'D7A4'; Columns = 1 }
        @{ Hex = 'F8FF'; Columns = 1 }, @{ Hex = 'F900'; Columns = 2 }, @{ Hex = 'FAFF'; Columns = 2 }, @{ Hex = 'FB00'; Columns = 1 }
        @{ Hex = '1F2FF'; Columns = 1 }, @{ Hex = '1F300'; Columns = 2 }
    ) {
        $text = [char]::ConvertFromUtf32([Convert]::ToInt32($Hex, 16))
        (Invoke-WatchInProcess (New-WatchDirectory @{ Case = $text }))[7] | Should -BeExactly ($text + ' ' * (110 - $Columns))
    }

    It 'keeps a text that fills the frame exactly' {
        (Invoke-WatchInProcess (New-WatchDirectory @{ Case = 'x' * 110 }))[7] | Should -BeExactly ('x' * 110)
    }

    It 'gives nine columns to each of three counters' {
        $widths = @(29, 12, 10, 12, 9, 9, 9, 9)
        (Invoke-WatchInProcess (New-WatchDirectory @{ Counters = [ordered]@{ Killed = 1; Survived = 2; Cached = 3 } }))[3..6] | Should -BeExactly @(
            Format-Border $widths '┌' '┬' '┐'
            Format-Row @('Platform', 'State', 'Duration', 'Process', 'Killed', 'Survived', 'Cached', 'Total') -Widths $widths
            Format-Row @('win-x64', 'Success', '1m5s', '9', '1', '2', '3', '-') -Data -Widths $widths
            Format-Border $widths '└' '┴' '┘'
        )
    }

    It 'keeps a row for a job that has no status yet' {
        $jobs = @($null, [ordered]@{ Platform = 'linux-x64'; State = 'Pending'; Identity = 'job-2' })
        (Invoke-WatchInProcess (New-WatchDirectory @{ Runs = $jobs }))[4..6] | Should -BeExactly @(
            Format-Row @('Platform', 'State', 'Duration', 'Job', 'Passed', 'Failed', 'Total')
            Format-Row @('', '', '-', '', '-', '-', '-') -Data
            Format-Row @('linux-x64', 'Pending', '-', 'job-2', '-', '-', '-') -Data
        )
    }

    It 'stops at the height of the frame when both logs are longer' {
        $frame = Invoke-WatchInProcess (New-WatchDirectory @{} $longOut $longError)
        $frame.Count | Should -Be 20
        $frame[10..19] | Should -BeExactly @((@(8..12 | ForEach-Object { "o-$_" }) + @(8..12 | ForEach-Object { "e-$_" })) | ForEach-Object { Format-Padded $_ })
    }

    It 'leaves the marks of a redirected frame without color' {
        $tail = @(('[a][' + [char]0x2713 + '][t]'), ('[b][' + [char]0x2717 + '][u]'))
        $frame = Invoke-WatchInProcess (New-WatchDirectory @{} ($tail -join "`n"))
        $frame.Count | Should -Be 12
        $frame[10..11] | Should -BeExactly @($tail | ForEach-Object { Format-Padded $_ })
    }

    It 'shares <Height> rows between the two logs' -ForEach @(
        @{ Height = 15; Tail = @('o-9', 'o-10', 'o-11', 'o-12', 'e-9', 'e-10', 'e-11') }
        @{ Height = 12; Tail = @('o-10', 'o-11', 'o-12', 'e-10') }
        @{ Height = 9; Tail = @('o-11') }
    ) {
        Invoke-WatchInteractive (New-WatchDirectory @{} $longOut $longError -Saved) 60 $Height
        $drawn.Count | Should -Be 1
        $drawn[0].Lines.Count | Should -Be $Height
        $drawn[0].Lines[8..($Height - 1)] | Should -BeExactly @($Tail | ForEach-Object { Format-Padded $_ 60 })
    }

    It 'draws the narrow layout below 75 columns' {
        Invoke-WatchInteractive (New-WatchDirectory -Saved) 74 20
        $drawn[0].Lines[0..5] | Should -BeExactly @('P:P | T:Tests', 'W', 'D', 'win-x64 | Success | 1m5s | PID 9', 'Passed 3 | Failed 0 | Total -', 'case' | ForEach-Object { Format-Padded $_ 74 })
        $titles | Should -BeExactly @('Project: P | Task: T')
    }

    It 'draws the table from 75 columns, with a first column of 12 at least' {
        Invoke-WatchInteractive (New-WatchDirectory -Saved) 75 20
        $widths = @(12, 12, 10, 12, 8, 8, 9)
        $drawn[0].Lines[0..7] | Should -BeExactly @(
            Format-Padded 'Project: P | Task: T' 75
            Format-Padded 'W' 75
            Format-Padded 'D' 75
            Format-Border $widths '┌' '┬' '┐' -Width 75
            Format-Row @('Platform', 'State', 'Duration', 'Process', 'Passed', 'Failed', 'Total') -Widths $widths -Width 75
            Format-Row @('win-x64', 'Success', '1m5s', '9', '3', '0', '-') -Data -Widths $widths -Width 75
            Format-Border $widths '└' '┴' '┘' -Width 75
            Format-Padded 'case' 75
        )
    }

    It 'closes on the saved result of a run in the state <_>' -ForEach @('Success', 'Failed', 'Crash', 'Timeout', 'Cancelled') {
        Invoke-WatchInteractive (New-WatchDirectory @{ State = $_ } -Saved) 60 20
        $drawn.Count | Should -Be 1
        $waits.Count | Should -Be 0
    }

    It 'goes on while <Label>' -ForEach @(
        @{ Label = 'the result of a finished run is not saved'; State = 'Success'; Saved = $false }
        @{ Label = 'a run is still active beside an older result'; State = 'Running'; Saved = $true }
    ) {
        { Invoke-WatchInteractive (New-WatchDirectory @{ State = $State } -Saved:$Saved) 60 20 } | Should -Throw -ExpectedMessage 'WatchStillRunning'
        $drawn.Count | Should -Be 3
        $waits | Should -Be @(400, 400, 400)
    }

    It 'shows the cursor again when hiding it fails' {
        $script:cursor = [Collections.Generic.List[bool]]::new()
        $directory = New-WatchDirectory
        { Invoke-WatchInProcess $directory @{
                'Test-QuietWatchInteractive' = { $true }
                'Set-QuietWatchCursorVisible' = { param($Visible) $script:cursor.Add($Visible); if (!$Visible) { throw 'WatchCursorUnavailable' } }
            } } | Should -Throw -ExpectedMessage 'WatchCursorUnavailable'
        $script:cursor | Should -Be @($false, $true)
    }

    It 'renders the same <Name> frame as the monitor process' -ForEach @(
        @{ Name = 'single' }, @{ Name = 'runs' }, @{ Name = 'container' }, @{ Name = 'mutation' }, @{ Name = 'wide' }, @{ Name = 'missing' }, @{ Name = 'malformed' }
    ) {
        $frame = Invoke-WatchInProcess ([IO.Path]::Combine($TestDrive, $Name))
        $frame | Should -BeExactly (Get-Frame $Name)
    }

    It 'redraws a narrow interactive frame until the run saves its result, then restores the cursor' {
        $directory = New-WatchRun ('interactive-' + [guid]::NewGuid().ToString('N')) ([ordered]@{
                Project = 'Quietly.Tests'; Task = 'Core tests'; Workspace = 'W'; ProjectDirectory = 'D'; Platform = 'win-x64'; State = 'Running'
                StartedUtc = $started; FinishedUtc = $null; ProcessId = 9; Passed = 3; Failed = 0; Case = 'case'
            }) ('[a][' + [char]0x2713 + "][t]`n[b][" + [char]0x2717 + '][u]')
        $script:interactiveRun = $directory
        $script:cursor = [Collections.Generic.List[bool]]::new()
        $script:drawn = [Collections.Generic.List[object]]::new()
        $doubles = @{
            'Test-QuietWatchInteractive' = { $true }
            'Set-QuietWatchCursorVisible' = { param($Visible) $script:cursor.Add($Visible); $true }
            'Get-QuietWatchConsoleSize' = { [pscustomobject]@{ Width = 60; Height = 12 } }
            'Set-QuietWatchTitle' = {}
            'Wait-QuietWatchInterval' = { if ($script:drawn.Count -ne 1) { throw 'WatchStillRunning' } }
            'Write-QuietWatchFrame' = { param($Lines, $Width, $Height)
                $script:drawn.Add([pscustomobject]@{ Lines = @($Lines); Width = $Width; Height = $Height })
                if ($script:drawn.Count -eq 1) {
                    $status = Get-Content -LiteralPath ([IO.Path]::Combine($script:interactiveRun, 'status.json')) -Raw | ConvertFrom-Json
                    $status.State = 'Success'
                    [IO.File]::WriteAllText([IO.Path]::Combine($script:interactiveRun, 'status.json'), ($status | ConvertTo-Json))
                    [IO.File]::WriteAllText([IO.Path]::Combine($script:interactiveRun, 'summary.json'), '{}')
                }
            }
        }
        Invoke-WatchInProcess $directory $doubles | Should -BeNullOrEmpty
        $script:drawn.Count | Should -Be 2
        $script:drawn[0].Lines.Count | Should -Be 10
        $script:drawn[0].Width, $script:drawn[0].Height | Should -Be @(60, 12)
        $script:drawn[0].Lines[0] | Should -BeExactly 'P:Quietly.Tests | T:Tests'.PadRight(60)
        $script:drawn[0].Lines[3] | Should -Match '^win-x64 \| Running \| .* \| PID 9 +$'
        $script:drawn[0].Lines[4] | Should -BeExactly 'Passed 3 | Failed 0 | Total -'.PadRight(60)
        $escape = [string][char]27
        $script:drawn[0].Lines | Should -Contain ('[a][' + $escape + '[32m' + [char]0x2713 + $escape + '[0m][t]' + ' ' * 51) -Because 'a terminal shows the mark in color, padded by its display width'
        $script:drawn[0].Lines | Should -Contain ('[b][' + $escape + '[31m' + [char]0x2717 + $escape + '[0m][u]' + ' ' * 51) -Because 'the pending line too'
        $script:drawn[1].Lines[3] | Should -Match '^win-x64 \| Success '
        $script:cursor | Should -Be @($false, $true)
    }

    It 'reaches the real console in each console operation, which a redirected Windows console refuses' {
        & $script:watch { Test-QuietWatchInteractive } | Should -Be (![Console]::IsOutputRedirected)
        $writer = [IO.StringWriter]::new()
        $saved = [Console]::Out
        [Console]::SetOut($writer)
        try {
            foreach ($operation in @({ $null = Set-QuietWatchCursorVisible $true }, { Write-QuietWatchFrame -Lines @('x') -Width 3 -Height 2 })) {
                $failure = $null
                try { & $script:watch $operation } catch { $failure = $_ }
                if ($IsWindows -and [Console]::IsOutputRedirected) { $failure | Should -Not -BeNullOrEmpty }
            }
        } finally { [Console]::SetOut($saved) }
        $size = & $script:watch { Get-QuietWatchConsoleSize }
        $size.Width | Should -BeGreaterOrEqual 20 -Because 'a console without a size gives the smallest frame'
        $size.Height | Should -BeGreaterOrEqual 5
    }
}

Describe 'Watch-Tests console helpers on a console type' {
    BeforeAll {
        $script:watch = (Get-Command Invoke-QuietScriptWatchTests -CommandType Function).Module
        if (-not ('QuietTestWatchConsole' -as [type])) {
            Add-Type -TypeDefinition @'
using System.Collections.Generic;
public static class QuietTestWatchConsole {
    public static bool CursorVisible { get; set; }
    public static string Title { get; set; }
    public static int WindowWidth { get; set; }
    public static int WindowHeight { get; set; }
    public static readonly List<string> Calls = new List<string>();
    public static void SetCursorPosition(int left, int top) { Calls.Add("at " + left + "," + top); }
    public static void WriteLine(string text) { Calls.Add(text); }
}
'@
        }
    }

    It 'swaps the cursor visibility and returns the previous one' {
        [QuietTestWatchConsole]::CursorVisible = $true
        & $script:watch { Set-QuietWatchCursorVisible $false -Console ([QuietTestWatchConsole]) } | Should -BeTrue
        [QuietTestWatchConsole]::CursorVisible | Should -BeFalse
    }

    It 'sets the title of the window' {
        & $script:watch { Set-QuietWatchTitle 'Project: P' -Console ([QuietTestWatchConsole]) }
        [QuietTestWatchConsole]::Title | Should -BeExactly 'Project: P'
    }

    It 'waits without output' {
        & $script:watch { Wait-QuietWatchInterval -Milliseconds 1 } | Should -BeNullOrEmpty
    }

    It 'uses a <WindowWidth> by <WindowHeight> window as <Width> by <Height>' -ForEach @(
        @{ WindowWidth = 10; WindowHeight = 3; Width = 20; Height = 5 }
        @{ WindowWidth = 22; WindowHeight = 7; Width = 21; Height = 6 }
        @{ WindowWidth = 100; WindowHeight = 40; Width = 99; Height = 39 }
    ) {
        [QuietTestWatchConsole]::WindowWidth = $WindowWidth
        [QuietTestWatchConsole]::WindowHeight = $WindowHeight
        $size = & $script:watch { Get-QuietWatchConsoleSize -Console ([QuietTestWatchConsole]) }
        $size.Width, $size.Height | Should -Be @($Width, $Height)
    }

    It 'redraws from the top-left corner and blanks the rows below the last line' {
        [QuietTestWatchConsole]::Calls.Clear()
        & $script:watch { Write-QuietWatchFrame -Lines @('one', 'two') -Width 3 -Height 3 -Console ([QuietTestWatchConsole]) }
        @([QuietTestWatchConsole]::Calls) | Should -Be @('at 0,0', 'one', 'two', '   ')
    }
}
