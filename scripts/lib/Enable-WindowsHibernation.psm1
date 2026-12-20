#requires -Version 7.7

function Assert-QuietWindowsHibernationHost {
    if (-not $IsWindows) {
        throw 'WindowsHibernationRequiresWindows: this operation is available only on Windows.'
    }
}

function Invoke-QuietWindowsHibernationCommand {
    param([Parameter(Mandatory)][string[]]$Arguments)
    & powercfg.exe @Arguments
    $LASTEXITCODE # coverage: windows-only
}

function Invoke-QuietScriptEnableWindowsHibernation {
    <#
    .SYNOPSIS
    Enables hibernation with the Windows power configuration utility.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if (-not $PSCmdlet.ShouldProcess('Windows hibernation configuration', 'Enable hibernation')) { return }
    Assert-QuietWindowsHibernationHost

    $exitCode = Invoke-QuietWindowsHibernationCommand -Arguments @('/hibernate', 'on')
    if ($exitCode -ne 0) {
        throw "WindowsHibernationEnableFailed: powercfg.exe exited with code $exitCode. Run PowerShell as an administrator and try again."
    }

    'Windows hibernation is enabled.'
}

Set-StrictMode -Version Latest
Export-ModuleMember -Function 'Invoke-QuietScriptEnableWindowsHibernation'
