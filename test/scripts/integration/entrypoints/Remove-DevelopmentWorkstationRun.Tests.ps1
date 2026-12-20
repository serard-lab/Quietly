#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null = Import-QuietTestLibrary -Name 'WorkstationResources'
    $null = Import-QuietTestLibrary -Name 'ReportPaths'
    $script:entryPoint = [IO.Path]::Combine((Get-QuietTestScriptsRoot), 'Remove-DevelopmentWorkstationRun.ps1')
    # A disposable workspace: its local report root is a hash directory owned by this test only.
    $script:workspace = [IO.Path]::Combine($TestDrive, 'cleanup-workspace-' + [guid]::NewGuid().ToString('N'))
    $script:reportRoot = Get-QuietReportRoot $workspace workstation -ContinuousIntegration $false
    $script:run = [IO.Path]::Combine($reportRoot, 'owned-cleanup-fixture')
    $null = [IO.Directory]::CreateDirectory($run)
    $receipt = Register-WorkstationRun $run $workspace
    $receipt.Owner.ProcessId = [int]::MaxValue; $receipt.State = 'Success'; $receipt.FinishedUtc = [DateTimeOffset]::UtcNow.AddDays(-30).ToString('o')
    [IO.File]::WriteAllText([IO.Path]::Combine($run, 'ownership.json'), ($receipt | ConvertTo-Json -Depth 10) + "`n", [Text.UTF8Encoding]::new($false))
    $script:harness = New-QuietTestFile ([IO.Path]::Combine($TestDrive, 'Invoke-Cleanup.ps1')) @'
param([string]$EntryPoint,[string]$Workspace,[string]$Mode)
$ErrorActionPreference = 'Stop'
$common = @{ WorkspaceRoot = $Workspace; RetentionDays = 0; KeepLatest = 0; ActiveGraceMinutes = 0 }
$results = if ($Mode -ceq 'WhatIf') { & $EntryPoint @common -WhatIf } else { & $EntryPoint @common -Confirm:$false }
ConvertTo-Json -Compress -InputObject @(@($results) | ForEach-Object { @{ State = $_.State; Reason = $_.Reason } })
'@
    function Invoke-Cleanup([string]$Mode) {
        $result = Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($entryPoint, $workspace, $Mode) -TimeoutSeconds 60
        $result.ExitCode | Should -Be 0 -Because $result.Error
        ,@(ConvertFrom-Json (@($result.Output.Trim() -split '\r?\n')[-1]))
    }
}

AfterAll {
    if ($reportRoot -and [IO.Directory]::Exists($reportRoot)) { Remove-Item -LiteralPath ([IO.Path]::GetDirectoryName($reportRoot)) -Recurse -Force }
}

Describe 'Remove-DevelopmentWorkstationRun.ps1 on an inactive owned run' {
    It 'protects the run while another process holds its lease' {
        $ready = [IO.Path]::Combine($TestDrive, 'lease-ready.txt'); $release = [IO.Path]::Combine($TestDrive, 'lease-release.txt')
        $worker = New-QuietTestFile ([IO.Path]::Combine($TestDrive, 'lease-worker.ps1')) @'
param($Path,$Ready,$Release)
$lease = [IO.FileStream]::new($Path,[IO.FileMode]::CreateNew,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
try {
    $lease.Lock(0,1); [IO.File]::WriteAllText($Ready,'ready')
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds(30)
    while (![IO.File]::Exists($Release) -and [DateTimeOffset]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
} finally { $lease.Dispose() }
'@
        $info = [Diagnostics.ProcessStartInfo]::new([IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })))
        foreach ($argument in @('-NoProfile', '-File', $worker, [IO.Path]::Combine($run, 'run.lease'), $ready, $release)) { $info.ArgumentList.Add($argument) }
        $info.UseShellExecute = $false
        $holder = [Diagnostics.Process]::Start($info)
        try {
            $deadline = [DateTimeOffset]::UtcNow.AddSeconds(15)
            while (![IO.File]::Exists($ready)) {
                if ($holder.HasExited -or [DateTimeOffset]::UtcNow -gt $deadline) { throw 'LeaseHolderDidNotStart' }
                Start-Sleep -Milliseconds 100
            }
            (Invoke-Cleanup 'Confirm')[0].State | Should -BeExactly 'Protected'
            Test-Path -LiteralPath $run | Should -BeTrue
        } finally {
            [IO.File]::WriteAllText($release, 'release')
            if (!$holder.WaitForExit(5000)) { $holder.Kill($true) }
            $holder.Dispose()
        }
    }

    It 'previews the removal under WhatIf without touching the run' {
        (Invoke-Cleanup 'WhatIf')[0].State | Should -BeExactly 'Eligible'
        Test-Path -LiteralPath $run | Should -BeTrue
    }

    It 'removes the run once the lease is released' {
        (Invoke-Cleanup 'Confirm')[0].State | Should -BeExactly 'Removed'
        Test-Path -LiteralPath $run | Should -BeFalse
    }
}
