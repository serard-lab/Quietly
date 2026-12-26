#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:entryPoint = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'Remove-DuplicateClaudeProjects.ps1')
    $script:original = "{`n  `"projects`": {`n    `"c:/a`": {},`n    `"C:/a`": {}`n  }`n}"
    # The tests may run on a workstation where Claude runs: each child sees the process list of its fixture instead.
    function New-Fixture([string]$Text = $original, [string]$Processes = '') {
        $directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $path = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'home', '.claude.json')) -Text $Text
        $driver = New-QuietTestFile -Path ([IO.Path]::Combine($directory, 'driver.ps1')) -Text (@(
                "function global:Get-Process { $Processes }"
                '$entry, $rest = $args'
                '$named = @{}; foreach ($argument in $rest) { $name, $value = $argument -split ''='', 2; $named[$name] = $value ?? $true }'
                '& $entry @named | ConvertTo-Json -Compress'
            ) -join "`n")
        [pscustomobject]@{ Path = $path; Driver = $driver }
    }
    function Invoke-EntryPoint($Fixture, [string[]]$Arguments = @()) {
        Invoke-QuietTestScript -ScriptPath $Fixture.Driver -ArgumentList (@($entryPoint, "Path=$($Fixture.Path)") + $Arguments) -TimeoutSeconds 60
    }
    function Get-FileCount($Fixture) { @([IO.Directory]::GetFileSystemEntries([IO.Path]::GetDirectoryName($Fixture.Path))).Count }
}

Describe 'Remove-DuplicateClaudeProjects.ps1' {
    It 'removes the duplicate, then restores the original with -Undo' {
        $fixture = New-Fixture
        $removal = Invoke-EntryPoint $fixture
        $removal.ExitCode | Should -Be 0 -Because $removal.Error
        $report = $removal.Output | ConvertFrom-Json
        $report.Outcome | Should -BeExactly 'Updated'
        $report.Removed | Should -BeExactly @('C:/a')
        [IO.File]::ReadAllText($fixture.Path) | Should -BeExactly "{`n  `"projects`": {`n    `"c:/a`": {}`n  }`n}"
        [IO.File]::ReadAllText($report.Saved) | Should -BeExactly $original

        $undo = Invoke-EntryPoint $fixture @('Undo')
        $undo.ExitCode | Should -Be 0 -Because $undo.Error
        ($undo.Output | ConvertFrom-Json).Outcome | Should -BeExactly 'Restored'
        [IO.File]::ReadAllText($fixture.Path) | Should -BeExactly $original
    }

    It 'passes -Keep on' {
        $fixture = New-Fixture
        ((Invoke-EntryPoint $fixture @('Keep=Upper')).Output | ConvertFrom-Json).Removed | Should -BeExactly @('c:/a')
    }

    It 'previews with -WhatIf and writes nothing' {
        $fixture = New-Fixture
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-Path', $fixture.Path, '-WhatIf') -TimeoutSeconds 60
        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'What if: .*Remove C:/a after a backup'
        [IO.File]::ReadAllText($fixture.Path) | Should -BeExactly $original
        Get-FileCount $fixture | Should -Be 1
    }

    It 'previews -Undo with -WhatIf and writes nothing' {
        $fixture = New-Fixture
        [IO.File]::WriteAllText($fixture.Path + '.20260101T000000000Z.bak', '{}')
        $result = Invoke-QuietTestScript -ScriptPath $entryPoint -ArgumentList @('-Path', $fixture.Path, '-Undo', '-WhatIf') -TimeoutSeconds 60
        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'What if: .*Restore '
        [IO.File]::ReadAllText($fixture.Path) | Should -BeExactly $original
        Get-FileCount $fixture | Should -Be 2
    }

    It 'fails <Case> and writes nothing' -ForEach @(
        @{ Case = 'while Claude runs'; Processes = '[pscustomobject]@{Id=1}'; Arguments = @(); Code = 'ClaudeStillRunning' }
        @{ Case = 'with -Undo and no backup'; Processes = ''; Arguments = @('Undo'); Code = 'ClaudeBackupMissing' }
    ) {
        $fixture = New-Fixture -Processes $Processes
        $result = Invoke-EntryPoint $fixture $Arguments
        $result.ExitCode | Should -Not -Be 0
        ($result.Output + $result.Error) | Should -Match $Code
        [IO.File]::ReadAllText($fixture.Path) | Should -BeExactly $original
        Get-FileCount $fixture | Should -Be 1
    }
}
