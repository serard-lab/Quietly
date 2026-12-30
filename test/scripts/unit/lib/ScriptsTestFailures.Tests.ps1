#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:runnerModule = Import-QuietTestLibrary -Name 'ScriptsTestFailures'
}

Describe 'Write-QuietScriptsTestFailures' {
    BeforeAll {
        $script:lines = [Collections.Generic.List[string]]::new()
        $script:printFailures = { param($Report, [string]$Run = [IO.Path]::Combine($TestDrive, 'unused'))
            $lines.Clear()
            Mock Write-Host -ModuleName 'ScriptsTestFailures' { $script:lines.Add([string]$Object) }
            & $runnerModule { param($report, $run) Write-QuietScriptsTestFailures -Report $report -RunDirectory $run } $Report $Run
            , @($lines)
        }
    }

    It 'prints nothing for a run without failures' {
        (& $printFailures @{ Failed = 0; Failures = @(@{ Name = 'x' }) }).Count | Should -Be 0
    }

    It 'points at the full report when no failure record is available' {
        $printed = & $printFailures @{ Failed = 2; Failures = @() } ([IO.Path]::Combine($TestDrive, 'run'))
        $printed | Should -Be @('Failed test details (0 failure(s)):', ('No per-test error records were available. Full report: {0}' -f [IO.Path]::Combine($TestDrive, 'run', 'report.json')))
    }

    It 'prints the name, file and message of each failure and keeps the stack traces in failures.log' {
        $run = [IO.Path]::Combine($TestDrive, 'failures-' + [guid]::NewGuid().ToString('N'))
        $printed = & $printFailures @{ Failed = 2; Failures = @(@{ Name = 'a.one'; File = 'A.Tests.ps1'; Message = 'boom'; StackTrace = "at line 3`r`nat line 9`r`n" }, @{ Name = 'a.two'; File = 'A.Tests.ps1'; Message = 'bang'; StackTrace = "at line 4`t" }) } $run
        $log = [IO.Path]::Combine($run, 'failures.log')
        $printed | Should -Be @('Failed test details (2 failure(s)):', '[FAILED] a.one', '  File: A.Tests.ps1', '  Message: boom', '[FAILED] a.two', '  File: A.Tests.ps1', '  Message: bang', "Failure details: $log")
        # Only the trailing line breaks go: the rest of a stack trace, trailing white space included, is kept as written.
        [IO.File]::ReadAllText($log) | Should -BeExactly "[FAILED] a.one`n  File: A.Tests.ps1`n  Message: boom`n  Stack trace:`nat line 3`nat line 9`n[FAILED] a.two`n  File: A.Tests.ps1`n  Message: bang`n  Stack trace:`nat line 4`t`n"
        [IO.File]::ReadAllBytes($log)[0] | Should -Be ([byte][char]'[') -Because 'the log has no byte order mark'
    }

    It 'prints only the name of a failure whose details are blank' {
        $run = [IO.Path]::Combine($TestDrive, 'bare-' + [guid]::NewGuid().ToString('N'))
        $printed = & $printFailures @{ Failed = 1; Failures = @{ Name = 'a.bare'; File = ' '; Message = ''; StackTrace = $null } } $run
        $printed | Should -Be @('Failed test details (1 failure(s)):', '[FAILED] a.bare', "Failure details: $([IO.Path]::Combine($run, 'failures.log'))")
        [IO.File]::ReadAllText([IO.Path]::Combine($run, 'failures.log')) | Should -BeExactly "[FAILED] a.bare`n"
    }
}

Describe 'Write-QuietScriptsTestFailureSummary' {
    BeforeAll {
        $script:summaryLines = [Collections.Generic.List[string]]::new()
        $script:printSummary = { param($Report, [int]$Limit = 20)
            $summaryLines.Clear()
            Mock Write-Host -ModuleName 'ScriptsTestFailures' { $script:summaryLines.Add([string]$Object) }
            & $runnerModule { param($report, $limit) Write-QuietScriptsTestFailureSummary -Report $report -FailuresLog 'run/failures.log' -Limit $limit } $Report $Limit
            , @($summaryLines)
        }
        # A report as the launcher reads it back from report.json.
        $script:readBack = { param([object[]]$Failures) ([ordered]@{ Failed = $Failures.Count; Failures = $Failures } | ConvertTo-Json -Depth 4 | ConvertFrom-Json) }
    }

    It 'prints nothing for <Case>' -ForEach @(
        @{ Case = 'no report'; Report = $null }
        @{ Case = 'a report without failures'; Report = [pscustomobject]@{ Failed = 0 } }
        @{ Case = 'an empty failure list'; Report = [pscustomobject]@{ Failed = 1; Failures = @() } }
        @{ Case = 'a list of null entries'; Report = [pscustomobject]@{ Failed = 1; Failures = @($null) } }
    ) {
        (& $printSummary $Report).Count | Should -Be 0
    }

    It 'lists each failure with its file name and the first line of its message, then the log' {
        $report = & $readBack @(
            [ordered]@{ Name = 'a.one'; File = '/workspace/test/scripts/unit/A.Tests.ps1'; Message = "Expected 2, but got 1.`r`nat line 3"; StackTrace = 'stack' }
            [ordered]@{ Name = 'b'; File = ' '; Message = "  `n"; StackTrace = '' }
        )
        $printed = & $printSummary $report
        $printed | Should -Be @('Failures (2):', '[FAILED] a.one (A.Tests.ps1)', '  Expected 2, but got 1.', '[FAILED] b', 'Failure details: run/failures.log')
    }

    It 'reads a report that is a dictionary' {
        $printed = & $printSummary @{ Failures = @(@{ Name = 'd.one'; File = 'D.Tests.ps1'; Message = 'boom' }) }
        $printed | Should -Be @('Failures (1):', '[FAILED] d.one (D.Tests.ps1)', '  boom', 'Failure details: run/failures.log')
    }

    It 'prints at most <Limit> failures and says how many more the log holds' -ForEach @(
        @{ Limit = 1; Count = 3; More = '… and 2 more' }
        @{ Limit = 2; Count = 3; More = '… and 1 more' }
        @{ Limit = 3; Count = 3; More = $null }
    ) {
        $report = & $readBack @(foreach ($index in 1..$Count) { [ordered]@{ Name = "t.$index"; File = ''; Message = '' } })
        $printed = & $printSummary $report $Limit
        $printed[0] | Should -BeExactly "Failures ($Count):"
        @($printed | Where-Object { $_ -clike '`[FAILED`]*' }) | Should -Be @(foreach ($index in 1..$Limit) { "[FAILED] t.$index" })
        (@($printed | Where-Object { $_ -clike '…*' }) -join '|') | Should -BeExactly ([string]$More)
        $printed[-1] | Should -BeExactly 'Failure details: run/failures.log'
    }

    It 'takes a limit from 1 to 1000: <Limit>' -ForEach @(
        @{ Limit = 0; Accepted = $false }
        @{ Limit = 1000; Accepted = $true }
        @{ Limit = 1001; Accepted = $false }
    ) {
        $report = & $readBack @([ordered]@{ Name = 't.1'; File = ''; Message = '' })
        if ($Accepted) { $printed = & $printSummary $report $Limit; $printed | Should -Be @('Failures (1):', '[FAILED] t.1', 'Failure details: run/failures.log') }
        else { { & $printSummary $report $Limit } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Write-QuietScriptsTestFailureSummary' }
    }

    It 'cuts a message line longer than 200 characters' {
        $printed = & $printSummary (& $readBack @([ordered]@{ Name = 'long'; File = ''; Message = ('x' * 200) + 'y' }))
        $printed[2] | Should -BeExactly ('  ' + ('x' * 200) + '…')
        (& $printSummary (& $readBack @([ordered]@{ Name = 'fits'; File = ''; Message = ('x' * 200) })))[2] | Should -BeExactly ('  ' + ('x' * 200))
    }

    It 'defaults to twenty failures' {
        $report = & $readBack @(foreach ($index in 1..21) { [ordered]@{ Name = "t.$index"; File = ''; Message = '' } })
        $summaryLines.Clear()
        Mock Write-Host -ModuleName 'ScriptsTestFailures' { $script:summaryLines.Add([string]$Object) }
        & $runnerModule { param($report) Write-QuietScriptsTestFailureSummary -Report $report -FailuresLog 'log' } $report
        @($summaryLines | Where-Object { $_ -clike '`[FAILED`]*' }).Count | Should -Be 20
        $summaryLines | Should -Contain '… and 1 more'
    }
}
