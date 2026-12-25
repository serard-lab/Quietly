#requires -Version 7.7
Set-StrictMode -Version Latest

function Invoke-QuietScriptEnableWindowsSymbolicLinks {
    <#
    .SYNOPSIS
    Turns on Windows Developer Mode when it is off, then proves that this process can create a symbolic link.
    .DESCRIPTION
    Elevates reg.exe alone, so the link is created with the rights of the caller. Throws DeveloperModeNotEnabled when
    the elevation is declined or the value stays unchanged, and SymbolicLinkRefused when the link still fails.
    .OUTPUTS
    An object with Changed, which tells whether the value was written, and SymbolicLinks, which is true.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $key = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock'
    $name = 'AllowDevelopmentWithoutDevLicense'
    if (!$PSCmdlet.ShouldProcess("$key\$name", 'Set DWORD to 1 through a Windows elevation prompt')) { return }

    $changed = !(Test-QuietDeveloperMode)
    if ($changed) {
        # reg.exe creates a missing key and keeps the other values of an existing one.
        $registry = [IO.Path]::Combine([Environment]::SystemDirectory, 'reg.exe')
        try {
            $process = Start-Process -FilePath $registry -ArgumentList @('add', $key, '/v', $name, '/t', 'REG_DWORD', '/d', '1', '/f') -Verb RunAs -WindowStyle Hidden -Wait -PassThru -Confirm:$false -ErrorAction Stop
        } catch {
            throw "DeveloperModeNotEnabled: $($_.Exception.Message)"
        }
        if ($process.ExitCode -ne 0) { throw "DeveloperModeNotEnabled: reg.exe returned $($process.ExitCode)" }
        if (!(Test-QuietDeveloperMode)) { throw 'DeveloperModeNotEnabled: the registry value did not change' }
    }
    Assert-QuietSymbolicLinkCreation
    [pscustomobject]@{ Changed = $changed; SymbolicLinks = $true }
}

function Test-QuietDeveloperMode {
    <#
    .SYNOPSIS
    Tells whether the machine-wide AllowDevelopmentWithoutDevLicense value is 1.
    #>
    $value = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' -Name 'AllowDevelopmentWithoutDevLicense' -ErrorAction SilentlyContinue
    $null -ne $value -and $value.AllowDevelopmentWithoutDevLicense -eq 1
}

function Assert-QuietSymbolicLinkCreation {
    <#
    .SYNOPSIS
    Creates a symbolic link in a new temporary directory, then deletes both; throws when Windows refuses the link.
    #>
    $directory = [IO.Directory]::CreateTempSubdirectory()
    try {
        $null = New-Item -ItemType SymbolicLink -Path ([IO.Path]::Combine($directory.FullName, 'link')) -Target $directory.FullName -Confirm:$false -ErrorAction Stop
    } catch {
        throw "SymbolicLinkRefused: $($_.Exception.Message)"
    } finally {
        $directory.Delete($true)
    }
}

Export-ModuleMember -Function 'Invoke-QuietScriptEnableWindowsSymbolicLinks'
