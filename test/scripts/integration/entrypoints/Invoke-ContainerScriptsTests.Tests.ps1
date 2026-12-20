#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:entry = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'Invoke-ContainerScriptsTests.ps1')
}

Describe 'Invoke-ContainerScriptsTests.ps1' {
    It 'previews without creating its run directory or touching a container engine' {
        $run = [IO.Path]::Combine($TestDrive, 'preview-run')
        $result = Invoke-QuietTestScript -ScriptPath $script:entry -ArgumentList @('-RunDirectory', $run, '-Coverage', '-WhatIf') -TimeoutSeconds 120
        $result.ExitCode | Should -Be 0 -Because ($result.Output + $result.Error)
        $result.Output | Should -BeLike '*What if*Invoke-ContainerScriptsTests*'
        Test-Path -LiteralPath $run | Should -BeFalse
    }

    It 'fails on a selection outside test/scripts before creating anything' {
        $run = [IO.Path]::Combine($TestDrive, 'invalid-run')
        $result = Invoke-QuietTestScript -ScriptPath $script:entry -ArgumentList @('-RunDirectory', $run, '-Path', '../outside') -TimeoutSeconds 120
        $result.ExitCode | Should -Not -Be 0
        $result.Error | Should -BeLike '*ContainerScriptsTestsPathInvalid*'
        Test-Path -LiteralPath $run | Should -BeFalse
    }
}
