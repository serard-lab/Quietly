#requires -Version 7.7
Set-StrictMode -Version Latest

function Invoke-QuietScriptFixWindowsDefender {
    <#
    .SYNOPSIS
    Adds the development path, process and extension exclusions and returns the active lists.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if (!$PSCmdlet.ShouldProcess('Microsoft Defender Antivirus', 'Add development path, process and VHDX exclusions')) { return }

    $paths = @(
        'C:\code'
        if ($env:USERPROFILE) {
            [IO.Path]::Combine($env:USERPROFILE, 'source', 'repos')
            [IO.Path]::Combine($env:USERPROFILE, '.nuget', 'packages')
            [IO.Path]::Combine($env:USERPROFILE, '.vscode-insiders')
        }
        if ($env:LOCALAPPDATA) {
            [IO.Path]::Combine($env:LOCALAPPDATA, 'npm-cache')
            [IO.Path]::Combine($env:LOCALAPPDATA, 'Programs', 'Microsoft VS Code Insiders')
        }
        if ($env:APPDATA) {
            [IO.Path]::Combine($env:APPDATA, 'Code - Insiders')
        }
        # Every local scripts-tests and mutation run directory, logs and shards included (ReportPaths.psm1).
        [IO.Path]::Combine([IO.Path]::GetTempPath(), 'QuietCli2')
        'C:\Program Files\dotnet'
    )
    $existingPaths = @(foreach ($path in $paths) {
        if (Test-Path -LiteralPath $path -ErrorAction Stop) { $path }
    })

    $exclusions = @{
        ExclusionProcess = @('dotnet.exe', 'MSBuild.exe', 'VBCSCompiler.exe', 'node.exe', 'code.exe', 'Code - Insiders.exe', 'git.exe', 'codex.exe', 'claude.exe')
        ExclusionExtension = 'vhdx'
    }
    if ($existingPaths.Count -gt 0) { $exclusions.ExclusionPath = $existingPaths }

    Add-MpPreference @exclusions -ErrorAction Stop
    Get-MpPreference -ErrorAction Stop | Select-Object ExclusionPath, ExclusionProcess, ExclusionExtension
}

# coverage: windows-only begin
function Test-QuietProcessElevated {
    <#
    .SYNOPSIS
    Tells whether this Windows process runs with administrator rights; Defender preferences require them.
    #>
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-QuietWindowsPlatform {
    <#
    .SYNOPSIS
    Tells whether this process runs on Windows, the only platform with Microsoft Defender Antivirus preferences.
    #>
    $IsWindows
}

function Start-QuietElevatedProcess {
    <#
    .SYNOPSIS
    Starts a hidden pwsh with administrator rights through the Windows elevation prompt and returns its process.
    .DESCRIPTION
    Throws when the person declines the prompt. Standard output cannot be redirected through an elevation request, so
    the command reports through files and named events.
    .PARAMETER Command
    PowerShell command run by the elevated process.
    #>
    param([Parameter(Mandatory)][string]$Command)
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    Start-Process -FilePath ([IO.Path]::Combine($PSHOME, 'pwsh.exe')) -Verb RunAs -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded)
}

function Start-QuietDetachedProcess {
    <#
    .SYNOPSIS
    Starts a hidden pwsh outside this process tree, with this process's rights, and returns its process.
    .DESCRIPTION
    Win32_Process.Create makes the WMI provider host its parent, so killing the caller's process tree leaves it running.
    It starts in the person's default environment, not in a copy of this process's one.
    .PARAMETER Command
    PowerShell command run by the detached process.
    #>
    param([Parameter(Mandatory)][string]$Command)
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    $startup = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]0 }
    $line = '"{0}" -NoProfile -NonInteractive -EncodedCommand {1}' -f [IO.Path]::Combine($PSHOME, 'pwsh.exe'), $encoded
    $result = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $line; ProcessStartupInformation = $startup } -ErrorAction Stop
    if ($result.ReturnValue -ne 0) { throw "DetachedProcessFailed: Win32_Process.Create returned $($result.ReturnValue)" }
    # pwsh needs far longer to start than this lookup, so the process is still there to be opened.
    Get-Process -Id $result.ProcessId -ErrorAction Stop
}

function New-QuietProcessWaitHandle {
    <#
    .SYNOPSIS
    Wraps a process handle as a wait handle, signaled when the process exits, without taking ownership of the handle.
    .PARAMETER Process
    Running process.
    #>
    param([Parameter(Mandatory)][Diagnostics.Process]$Process)
    # PSMutant-Equivalent: $false -> $true: the next line replaces the event's handle with the process handle, so nothing ever waits on the initial state of the event created here.
    $wait = [Threading.ManualResetEvent]::new($false)
    $wait.SafeWaitHandle = [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new($Process.Handle, $false)
    $wait
}

function Close-QuietHandles {
    <#
    .SYNOPSIS
    Releases every handle of a list, newest first, even when one fails.
    .PARAMETER Handles
    Handles owned by the caller.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[IDisposable]]$Handles)
    for ($index = $Handles.Count - 1; $index -ge 0; $index--) { try { $Handles[$index].Dispose() } catch { Write-Verbose ('Ignored handle release error: ' + $_.Exception.Message) } }
}

function Add-QuietDefenderRunExclusion {
    <#
    .SYNOPSIS
    Removes the <StaleRoot>/<run>/tmp exclusions an interrupted run left behind, then excludes Path.
    .PARAMETER Path
    Run temporary directory.
    .PARAMETER StaleRoot
    Directory holding the run directories.
    #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$StaleRoot)
    $root = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($StaleRoot))
    foreach ($stale in @((Get-MpPreference -ErrorAction Stop).ExclusionPath)) {
        if ([string]::IsNullOrWhiteSpace($stale) -or [IO.Path]::GetFileName($stale) -cne 'tmp') { continue }
        $owner = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($stale))
        if ([string]::Equals($owner, $root, [StringComparison]::OrdinalIgnoreCase)) { Remove-MpPreference -ExclusionPath $stale -ErrorAction Stop }
    }
    Add-MpPreference -ExclusionPath $Path -ErrorAction Stop
}

function Test-QuietDefenderExclusionSupported {
    <#
    .SYNOPSIS
    Tells whether Defender exclusions exist here: Windows with the Defender cmdlets. Changing them also needs administrator rights.
    #>
    if (!(Test-QuietWindowsPlatform)) { return $false }
    [bool](Get-Command -Name Add-MpPreference -ErrorAction SilentlyContinue)
}

function Enter-QuietDefenderTemporaryExclusion {
    <#
    .SYNOPSIS
    Excludes one run's temporary directory from Defender scanning until the run ends, or returns nothing where that is not possible.
    .DESCRIPTION
    A hidden elevated guardian, started outside this process tree, first removes the exclusions an interrupted run left
    behind (any <StaleRoot>/<run>/tmp path), excludes Path, reports through <Path parent>/defender-exclusion.ready, then
    removes the exclusion when Exit-QuietDefenderTemporaryExclusion asks or when this process ends, even killed with its
    whole tree. An elevated process starts it directly; otherwise, with AllowElevationPrompt, one Windows elevation
    prompt starts an elevated starter that starts it and ends with it. Off Windows, without the
    Defender cmdlets, or without administrator rights and AllowElevationPrompt, changes nothing and returns nothing.
    A declined prompt, a guardian failure or no answer within ElevationTimeoutSeconds throws.
    Two runs sharing StaleRoot at the same time remove each other's exclusion: only their scanning speed changes.
    .PARAMETER Path
    Run temporary directory, <StaleRoot>/<run>/tmp.
    .PARAMETER StaleRoot
    Directory holding the run directories.
    .PARAMETER AllowElevationPrompt
    Asks for administrator rights when this process lacks them. Only interactive runs pass it.
    .PARAMETER ElevationTimeoutSeconds
    Longest wait for the prompt to be answered and the guardian to report.
    .OUTPUTS
    The exclusion to pass to Exit-QuietDefenderTemporaryExclusion: Path, the guardian's process (or its starter's), its
    release event and the signal directory.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$StaleRoot, [switch]$AllowElevationPrompt, [ValidateRange(1, 3600)][int]$ElevationTimeoutSeconds = 120)
    if (!(Test-QuietDefenderExclusionSupported)) { return }
    $elevated = [bool](Test-QuietProcessElevated)
    if (!$elevated -and !$AllowElevationPrompt) { return }
    if (!$PSCmdlet.ShouldProcess($Path, 'Exclude from Microsoft Defender Antivirus scanning until the run ends')) { return }
    $signals = [IO.Path]::GetDirectoryName($Path)
    # The events are created here, possibly unelevated, so the elevated guardian can open them; a Local name stays in this session.
    $name = 'Local\QuietCliDefender-' + [guid]::NewGuid().ToString('N')
    $owned = [Collections.Generic.List[IDisposable]]::new()
    $ready = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::ManualReset, $name + '-ready'); $owned.Add($ready)
    $release = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::ManualReset, $name + '-release')
    $quote = { param([string]$Text) "'" + $Text.Replace("'", "''") + "'" }
    $module = & $quote ([IO.Path]::Combine($PSScriptRoot, 'Fix-WindowsDefender.psm1'))
    try {
        $command = 'Import-Module {0} -DisableNameChecking -ErrorAction Stop; Invoke-QuietDefenderExclusionGuardian -Path {1} -StaleRoot {2} -OwnerProcessId {3} -SignalDirectory {4} -EventName {5}' -f $module, (& $quote $Path), (& $quote $StaleRoot), $PID, (& $quote $signals), (& $quote $name)
        # The guardian runs outside this process tree, so it still removes the exclusion when the run's whole tree is killed.
        # Unelevated, the elevated starter that starts it stands for it here and ends with it.
        $guardian = if ($elevated) { Start-QuietDetachedProcess -Command $command }
        else { Start-QuietElevatedProcess -Command ('Import-Module {0} -DisableNameChecking -ErrorAction Stop; Invoke-QuietDefenderGuardianStarter -EncodedCommand {1}' -f $module, [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))) }
        $owned.Add($guardian)
        # The wait handle borrows the process handle and owns nothing to release.
        $exited = New-QuietProcessWaitHandle -Process $guardian
        $signal = [Threading.WaitHandle]::WaitAny([Threading.WaitHandle[]]@($ready, $exited), [TimeSpan]::FromSeconds($ElevationTimeoutSeconds))
        $state = switch ($signal) {
            0 { [IO.File]::ReadAllText([IO.Path]::Combine($signals, 'defender-exclusion.ready')) }
            1 { 'the elevated guardian ended before excluding the directory' }
            default { "no elevated answer within $ElevationTimeoutSeconds seconds" }
        }
        if ($state -cne 'ok') { throw "DefenderExclusionGuardianFailed: $state" }
        $exclusion = [pscustomobject]@{ Path = $Path; Guardian = $guardian; Release = $release; SignalDirectory = $signals }
        # The caller now owns the guardian and the release event.
        [void]$owned.Remove($guardian); $release = $null
        $exclusion
    } catch {
        # A guardian that starts later finds no event and changes nothing; one already waiting is released at once.
        [void]$release.Set(); $release.Dispose()
        throw
    } finally {
        Close-QuietHandles -Handles $owned
    }
}

function Invoke-QuietDefenderExclusionGuardian {
    <#
    .SYNOPSIS
    Runs elevated for an unelevated run: excludes its temporary directory, then removes the exclusion when released or when the run's process ends.
    .DESCRIPTION
    Writes the outcome to <SignalDirectory>/defender-exclusion.ready ("ok" or the error) and sets <EventName>-ready, then
    waits for <EventName>-release or the owner's exit, removes the exclusion and writes <SignalDirectory>/defender-exclusion.released
    ("removed" or the error). Started by Enter-QuietDefenderTemporaryExclusion; does nothing if its events are gone.
    .PARAMETER Path
    Run temporary directory.
    .PARAMETER StaleRoot
    Directory holding the run directories.
    .PARAMETER OwnerProcessId
    Process of the run.
    .PARAMETER SignalDirectory
    Directory receiving the outcome files.
    .PARAMETER EventName
    Prefix of the run's named events.
    #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$StaleRoot, [Parameter(Mandatory)][int]$OwnerProcessId, [Parameter(Mandatory)][string]$SignalDirectory, [Parameter(Mandatory)][string]$EventName)
    $owned = [Collections.Generic.List[IDisposable]]::new()
    try {
        $ready = [Threading.EventWaitHandle]::OpenExisting($EventName + '-ready'); $owned.Add($ready)
        $release = [Threading.EventWaitHandle]::OpenExisting($EventName + '-release'); $owned.Add($release)
        $owner = Get-Process -Id $OwnerProcessId -ErrorAction Stop; $owned.Add($owner)
        $exited = New-QuietProcessWaitHandle -Process $owner
        $state = try { Add-QuietDefenderRunExclusion -Path $Path -StaleRoot $StaleRoot; 'ok' } catch { $_.Exception.Message }
        [IO.File]::WriteAllText([IO.Path]::Combine($SignalDirectory, 'defender-exclusion.ready'), $state)
        [void]$ready.Set()
        if ($state -cne 'ok') { return }
        [void][Threading.WaitHandle]::WaitAny([Threading.WaitHandle[]]@($release, $exited))
        $state = try { Remove-MpPreference -ExclusionPath $Path -ErrorAction Stop; 'removed' } catch { $_.Exception.Message }
        [IO.File]::WriteAllText([IO.Path]::Combine($SignalDirectory, 'defender-exclusion.released'), $state)
    } finally {
        Close-QuietHandles -Handles $owned
    }
}

function Invoke-QuietDefenderGuardianStarter {
    <#
    .SYNOPSIS
    Runs elevated for an unelevated run: starts the guardian outside the run's process tree, then waits for it to end.
    .DESCRIPTION
    An elevation prompt starts its process inside the caller's process tree; this starter lets the guardian outlive a
    killed tree while the run still watches one process that ends with the guardian.
    .PARAMETER EncodedCommand
    Guardian command, as UTF-16 Base64.
    #>
    param([Parameter(Mandatory)][string]$EncodedCommand)
    $guardian = Start-QuietDetachedProcess -Command ([Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($EncodedCommand)))
    try { $guardian.WaitForExit() } finally { $guardian.Dispose() }
}

function Exit-QuietDefenderTemporaryExclusion {
    <#
    .SYNOPSIS
    Removes the exclusion Enter-QuietDefenderTemporaryExclusion added, through its elevated guardian.
    .PARAMETER Exclusion
    Exclusion returned by Enter-QuietDefenderTemporaryExclusion.
    .PARAMETER TimeoutSeconds
    Longest wait for the guardian to remove the exclusion and end.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Exclusion, [ValidateRange(1, 3600)][int]$TimeoutSeconds = 60)
    if (!$PSCmdlet.ShouldProcess($Exclusion.Path, 'Remove the Microsoft Defender Antivirus exclusion of the run')) { return }
    try {
        [void]$Exclusion.Release.Set()
        if (!$Exclusion.Guardian.WaitForExit([TimeSpan]::FromSeconds($TimeoutSeconds))) { throw "DefenderExclusionGuardianTimeout: the elevated guardian did not end within $TimeoutSeconds seconds" }
        $state = try { [IO.File]::ReadAllText([IO.Path]::Combine($Exclusion.SignalDirectory, 'defender-exclusion.released')) } catch { 'the elevated guardian reported nothing' }
        if ($state -cne 'removed') { throw "DefenderExclusionRemovalFailed: $state" }
    } finally {
        $Exclusion.Release.Dispose()
        $Exclusion.Guardian.Dispose()
    }
}
# coverage: windows-only end

Export-ModuleMember -Function 'Invoke-QuietScriptFixWindowsDefender', 'Test-QuietDefenderExclusionSupported', 'Enter-QuietDefenderTemporaryExclusion', 'Invoke-QuietDefenderExclusionGuardian', 'Invoke-QuietDefenderGuardianStarter', 'Exit-QuietDefenderTemporaryExclusion'