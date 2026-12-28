#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $scriptsRoot = Get-QuietTestScriptsRoot
    $harness = New-QuietTestFile ([IO.Path]::Combine($TestDrive, 'Invoke-Preview.ps1')) @'
param([string]$EntryPoint)
$ErrorActionPreference = 'Stop'
function global:New-ItemProperty { throw 'UnexpectedRegistryWrite' }
function global:Get-ItemPropertyValue { throw 'UnexpectedRegistryRead' }
function global:Get-ItemProperty { throw 'UnexpectedRegistryRead' }
function global:Start-Process { throw 'UnexpectedElevation' }
function global:New-Item { throw 'UnexpectedLink' }
function global:Add-MpPreference { throw 'UnexpectedDefenderWrite' }
function global:Get-MpPreference { throw 'UnexpectedDefenderRead' }
function global:powercfg.exe { throw 'UnexpectedPowerConfigurationWrite' }
& $EntryPoint -WhatIf
'@
}

Describe 'Windows settings entry-point previews' {
    It 'describes the registry change without touching the registry' {
        $entryPoint = [IO.Path]::Combine($scriptsRoot, 'Enable-WindowsLongPaths.ps1')

        $result = Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($entryPoint) -TimeoutSeconds 20

        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'LongPathsEnabled'
    }

    It 'describes the Developer Mode change without reading the registry, elevating or creating a link' {
        $entryPoint = [IO.Path]::Combine($scriptsRoot, 'Enable-WindowsSymbolicLinks.ps1')

        $result = Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($entryPoint) -TimeoutSeconds 20

        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'AllowDevelopmentWithoutDevLicense'
    }

    It 'describes the Defender change without touching preferences' {
        $entryPoint = [IO.Path]::Combine($scriptsRoot, 'Fix-WindowsDefender.ps1')

        $result = Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($entryPoint) -TimeoutSeconds 20

        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'Microsoft Defender Antivirus'
    }

    It 'describes the hibernation change without invoking powercfg' {
        $entryPoint = [IO.Path]::Combine($scriptsRoot, 'Enable-WindowsHibernation.ps1')

        $result = Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($entryPoint) -TimeoutSeconds 20

        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'Windows hibernation configuration'
        $result.Output | Should -Not -Match 'UnexpectedPowerConfigurationWrite'
    }

    It 'describes the performance plan change without invoking powercfg' {
        $entryPoint = [IO.Path]::Combine($scriptsRoot, 'Enable-WindowsPerformanceMode.ps1')

        $result = Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($entryPoint) -TimeoutSeconds 20

        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'Windows power plan'
        $result.Output | Should -Not -Match 'UnexpectedPowerConfigurationWrite'
    }
}
