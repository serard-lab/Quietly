#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $scriptPath = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'First-WindowsBootstrap.ps1')
}

Describe 'First-WindowsBootstrap.ps1' {
    It 'does not execute any bootstrap step in preview mode' {
        $fixture = [IO.Path]::Combine($TestDrive, 'bootstrap')
        $stubDirectory = [IO.Path]::Combine($fixture, 'scripts')
        $marker = [IO.Path]::Combine($fixture, 'effects.log')
        $null = [IO.Directory]::CreateDirectory($stubDirectory)
        $stepNames = @(
            'Install-DevelopmentWorkstation.ps1',
            'Fix-WindowsDefender.ps1',
            'Enable-WindowsLongPaths.ps1',
            'Install-DotNet.ps1',
            'Test-DotNetReadiness.ps1',
            'Initialize-Workspace.ps1',
            'Build-Workspace.ps1',
            'Invoke-Quiet.ps1'
        )
        foreach ($name in $stepNames) {
            $stub = "[IO.File]::AppendAllText(`$env:QUIET_BOOTSTRAP_PROBE, '$name' + [Environment]::NewLine)"
            $null = New-QuietTestFile ([IO.Path]::Combine($stubDirectory, $name)) $stub
        }

        $scriptLiteral = $scriptPath.Replace("'", "''")
        $fixtureLiteral = $fixture.Replace("'", "''")
        $wrapper = @"
Set-Location '$fixtureLiteral'
function Test-Path { return `$true }
function winget { [IO.File]::AppendAllText(`$env:QUIET_BOOTSTRAP_PROBE, 'winget' + [Environment]::NewLine) }
& '$scriptLiteral' -WhatIf
"@
        $wrapperPath = New-QuietTestFile ([IO.Path]::Combine($fixture, 'preview.ps1')) $wrapper

        $run = Invoke-QuietTestScript -ScriptPath $wrapperPath -Environment @{ QUIET_BOOTSTRAP_PROBE = $marker }
        $run.ExitCode | Should -Be 0 -Because $run.Error
        $run.TimedOut | Should -BeFalse
        $run.Output | Should -Match '(?i)what if'
        [IO.File]::Exists($marker) | Should -BeFalse
    }
}
