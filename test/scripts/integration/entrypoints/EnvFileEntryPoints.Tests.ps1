#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:scriptsRoot = Get-QuietTestScriptsRoot
    $script:initializer = [IO.Path]::Combine($scriptsRoot, 'Initialize-CiEnvironment.ps1')
    $script:editor = [IO.Path]::Combine($scriptsRoot, 'Update-EnvFile.ps1')
    # Runs one entry point in a child pwsh and returns its JSON-serialized pipeline output.
    $script:harness = New-QuietTestFile ([IO.Path]::Combine($TestDrive, 'Invoke-EntryPoint.ps1')) @'
param([string]$EntryPoint,[string]$ArgumentsJson)
$ErrorActionPreference = 'Stop'
$arguments = @{}
foreach ($property in (ConvertFrom-Json $ArgumentsJson).PSObject.Properties) { $arguments[$property.Name] = $property.Value }
$result = & $EntryPoint @arguments
ConvertTo-Json -InputObject @($result) -Compress -Depth 4
'@
    function Invoke-EntryPoint([string]$Path, [hashtable]$Arguments) {
        $run = Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($Path, (ConvertTo-Json $Arguments -Compress)) -TimeoutSeconds 60
        $run.ExitCode | Should -Be 0 -Because $run.Error
        # ShouldProcess previews precede the JSON line on the host stream.
        ,@(ConvertFrom-Json (@($run.Output.Trim() -split '\r?\n')[-1]))
    }
}

Describe 'Initialize-CiEnvironment.ps1 -Target <Target>' -ForEach @(
    @{ Target = 'Local'; Expected = 'podman' }
    @{ Target = 'GitHub'; Expected = 'docker' }
) {
    It 'previews without writing, writes the preset once, then is idempotent' {
        $workspace = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = Invoke-EntryPoint $initializer @{ WorkspaceRoot = $workspace; Target = $Target; WhatIf = $true }
        Test-Path -LiteralPath $workspace | Should -BeFalse
        $result = (Invoke-EntryPoint $initializer @{ WorkspaceRoot = $workspace; Target = $Target; Confirm = $false })[0]
        $result.ContainerRuntime | Should -BeExactly $Expected
        $result.Changed | Should -BeTrue
        [IO.File]::ReadAllText([IO.Path]::Combine($workspace, '.env')) | Should -BeExactly "QUIET_CONTAINER_RUNTIME=`"$Expected`"`n"
        (Invoke-EntryPoint $initializer @{ WorkspaceRoot = $workspace; Target = $Target; Confirm = $false })[0].Changed | Should -BeFalse
    }
}

Describe 'Update-EnvFile.ps1' {
    It 'writes a Unicode literal and reads it back' {
        $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.env')
        $null = Invoke-EntryPoint $editor @{ Path = $path; Key = 'KEY'; Value = 'quoted-é漢'; Confirm = $false }
        (Invoke-EntryPoint $editor @{ Path = $path; Key = 'KEY'; Read = $true })[0] | Should -BeExactly 'quoted-é漢'
    }
}
