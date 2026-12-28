#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:entryPoint = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'Sync-DevelopmentEditorExtensions.ps1')
    $script:snapshot = [IO.Path]::Combine((Get-QuietTestWorkspaceRoot), 'build', 'vscode-extensions.json')
    # Reports the preview result with the editor environment variables after the run, in one JSON line.
    $script:harness = New-QuietTestFile ([IO.Path]::Combine($TestDrive, 'Invoke-Preview.ps1')) @'
param([string]$EntryPoint,[string]$Mode,[string]$Target)
$ErrorActionPreference = 'Stop'
$env:ELECTRON_RUN_AS_NODE = 'caller-value'; $env:VSCODE_DEV = $null
$result = if ($Mode -ceq 'Update') { & $EntryPoint -Insiders -Update -WhatIf -EditorPath $Target } else { & $EntryPoint -Insiders -Export -WhatIf -Path $Target }
ConvertTo-Json -Compress -InputObject @{ State = $result.State; Count = $result.Count; Electron = $env:ELECTRON_RUN_AS_NODE; Development = $env:VSCODE_DEV }
'@
    function Invoke-Preview([string]$Mode, [string]$Target) {
        $run = Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($entryPoint, $Mode, $Target) -TimeoutSeconds 60
        $run.ExitCode | Should -Be 0 -Because $run.Error
        ConvertFrom-Json (@($run.Output.Trim() -split '\r?\n')[-1])
    }
}

Describe 'Sync-DevelopmentEditorExtensions.ps1 previews' {
    It 'plans an update of the whole saved inventory without an installed editor' {
        $hash = (Get-FileHash -LiteralPath $snapshot -Algorithm SHA256).Hash
        $result = Invoke-Preview 'Update' ([IO.Path]::Combine($TestDrive, 'not-an-installed-editor.exe'))
        $result.State | Should -BeExactly 'Planned'
        $result.Count | Should -Be (Get-Content -LiteralPath $snapshot -Raw -Encoding utf8 | ConvertFrom-Json).Extensions.Count
        $result.Electron | Should -BeExactly 'caller-value'
        $result.Development | Should -BeNullOrEmpty
        (Get-FileHash -LiteralPath $snapshot -Algorithm SHA256).Hash | Should -BeExactly $hash
    }

    It 'plans an export without writing the target' {
        $target = [IO.Path]::Combine($TestDrive, 'export-must-not-exist.json')
        $result = Invoke-Preview 'Export' $target
        $result.State | Should -BeExactly 'Planned'
        $result.Electron | Should -BeExactly 'caller-value'
        Test-Path -LiteralPath $target | Should -BeFalse
    }
}
