#requires -Version 7.7
Set-StrictMode -Version Latest

function Assert-QuietWindowsPerformanceModeHost {
    if (-not $IsWindows) {
        throw 'WindowsPerformanceModeRequiresWindows: this operation is available only on Windows.'
    }
}

function Invoke-QuietWindowsPerformanceModeCommand {
    param([Parameter(Mandatory)][string[]]$Arguments)
    & powercfg.exe @Arguments
    $LASTEXITCODE # coverage: windows-only
}

function Invoke-QuietScriptEnableWindowsPerformanceMode {
    <#
    .SYNOPSIS
    Activates the Windows High performance power plan.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if (-not $PSCmdlet.ShouldProcess('Windows power plan', 'Activate High performance (SCHEME_MIN)')) { return }
    Assert-QuietWindowsPerformanceModeHost

    $exitCode = Invoke-QuietWindowsPerformanceModeCommand -Arguments @('/setactive', 'SCHEME_MIN')
    if ($exitCode -ne 0) {
        throw "WindowsPerformanceModeEnableFailed: powercfg.exe exited with code $exitCode."
    }

    'Windows High performance power plan is active.'
}

Export-ModuleMember -Function 'Invoke-QuietScriptEnableWindowsPerformanceMode'
