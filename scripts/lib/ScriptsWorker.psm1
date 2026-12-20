#Objective: Shared supervised launch of a scripts tool worker: hidden pwsh worker, optional visible monitor, bounded wait.
#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Common.psm1')) -DisableNameChecking -ErrorAction Stop

function Test-QuietScriptsWindowsHost {
    <#
    .SYNOPSIS
    Tells whether this process runs on Windows, where pwsh is pwsh.exe and a worker window can be hidden.
    #>
    $IsWindows
}

function Start-QuietScriptsProcess {
    <#
    .SYNOPSIS
    Starts a process from Start-Process options and returns it.
    .PARAMETER Options
    Start-Process parameters.
    #>
    param([Parameter(Mandatory)][hashtable]$Options)
    Start-Process @Options
}

function Get-QuietScriptsRunnerPath {
    <#
    .SYNOPSIS
    Returns the pwsh of the running PowerShell installation, which runs workers and monitors.
    #>
    [IO.Path]::Combine($PSHOME, $(if (Test-QuietScriptsWindowsHost) { 'pwsh.exe' } else { 'pwsh' }))
}

function Get-QuietScriptsWorkerCommand {
    <#
    .SYNOPSIS
    Returns the command line of a worker, {FilePath, ArgumentList}: pwsh without profile or prompts, writing UTF-8, that imports a module and calls its worker function.
    .PARAMETER ModulePath
    Library that exports the worker function.
    .PARAMETER WorkerFunction
    Worker function name; it receives -RequestPath only.
    .PARAMETER RequestPath
    Request document read by the worker.
    #>
    param([Parameter(Mandatory)][string]$ModulePath,[Parameter(Mandatory)][ValidatePattern('^[A-Za-z][A-Za-z0-9-]*$')][string]$WorkerFunction,[Parameter(Mandatory)][string]$RequestPath)
    # The supervisor decodes worker logs as strict UTF-8, so the worker must not write in the OEM console code page.
    $command='[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); $OutputEncoding=[Console]::OutputEncoding; '+"Import-Module '"+$ModulePath.Replace("'","''")+"' -DisableNameChecking -ErrorAction Stop; $WorkerFunction -RequestPath '"+$RequestPath.Replace("'","''")+"'"
    $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    [pscustomobject]@{FilePath=(Get-QuietScriptsRunnerPath);ArgumentList=[string[]]@('-NoProfile','-NonInteractive','-OutputFormat','Text','-EncodedCommand',$encoded)}
}

function New-QuietScriptsWorkerStartOptions {
    <#
    .SYNOPSIS
    Builds the Start-Process options of a worker: its command line (Get-QuietScriptsWorkerCommand), writing to two log files, hidden on Windows.
    .PARAMETER ModulePath
    Library that exports the worker function.
    .PARAMETER WorkerFunction
    Worker function name; it receives -RequestPath only.
    .PARAMETER RequestPath
    Request document read by the worker.
    .PARAMETER StandardOutput
    Log file receiving the worker's standard output.
    .PARAMETER StandardError
    Log file receiving the worker's standard error.
    #>
    param([Parameter(Mandatory)][string]$ModulePath,[Parameter(Mandatory)][ValidatePattern('^[A-Za-z][A-Za-z0-9-]*$')][string]$WorkerFunction,[Parameter(Mandatory)][string]$RequestPath,[Parameter(Mandatory)][string]$StandardOutput,[Parameter(Mandatory)][string]$StandardError)
    $command=Get-QuietScriptsWorkerCommand -ModulePath $ModulePath -WorkerFunction $WorkerFunction -RequestPath $RequestPath
    $options=@{FilePath=$command.FilePath;ArgumentList=$command.ArgumentList;PassThru=$true;RedirectStandardOutput=$StandardOutput;RedirectStandardError=$StandardError}
    if(Test-QuietScriptsWindowsHost){$options.WindowStyle='Hidden'}
    $options
}

function New-QuietScriptsMonitorStartOptions {
    <#
    .SYNOPSIS
    Builds the Start-Process options of the visible read-only Watch-Tests.ps1 monitor of a run.
    .PARAMETER RunDirectory
    Run directory the monitor follows; it also receives monitor.stderr.log.
    #>
    param([Parameter(Mandatory)][string]$RunDirectory)
    $monitorPath=[IO.Path]::Combine(([IO.Path]::GetDirectoryName($PSScriptRoot)),'Watch-Tests.ps1')
    @{FilePath=(Get-QuietScriptsRunnerPath);WindowStyle='Normal';ArgumentList=@('-NoProfile','-File',(ConvertTo-CiArgument $monitorPath),'-RunDirectory',(ConvertTo-CiArgument $RunDirectory));RedirectStandardError=[IO.Path]::Combine($RunDirectory,'monitor.stderr.log');PassThru=$true}
}

function Start-QuietScriptsMonitor {
    <#
    .SYNOPSIS
    Opens the visible read-only Watch-Tests.ps1 monitor of a run directory and returns its process.
    .PARAMETER RunDirectory
    Run directory the monitor follows: its status.json, summary.json and worker logs.
    #>
    param([Parameter(Mandatory)][string]$RunDirectory)
    Start-QuietScriptsProcess -Options (New-QuietScriptsMonitorStartOptions -RunDirectory $RunDirectory)
}

function Start-QuietScriptsWorkerProcess {
    <#
    .SYNOPSIS
    Starts a module's worker function in a hidden UTF-8 pwsh whose output goes to two log files, and returns the process.
    .PARAMETER ModulePath
    Library that exports the worker function.
    .PARAMETER WorkerFunction
    Worker function name; it receives -RequestPath only.
    .PARAMETER RequestPath
    Request document read by the worker.
    .PARAMETER StandardOutput
    Log file receiving the worker's standard output.
    .PARAMETER StandardError
    Log file receiving the worker's standard error.
    #>
    param([Parameter(Mandatory)][string]$ModulePath,[Parameter(Mandatory)][ValidatePattern('^[A-Za-z][A-Za-z0-9-]*$')][string]$WorkerFunction,[Parameter(Mandatory)][string]$RequestPath,[Parameter(Mandatory)][string]$StandardOutput,[Parameter(Mandatory)][string]$StandardError)
    Start-QuietScriptsProcess -Options (New-QuietScriptsWorkerStartOptions -ModulePath $ModulePath -WorkerFunction $WorkerFunction -RequestPath $RequestPath -StandardOutput $StandardOutput -StandardError $StandardError)
}

function Invoke-QuietScriptsSupervisedWorker {
    <#
    .SYNOPSIS
    Runs a module's worker function in a hidden UTF-8 pwsh, opens the monitor unless headless, and returns the saved summary.
    .DESCRIPTION
    The worker writes status.json and summary.json in RunDirectory. Without Headless the read-only Watch-Tests.ps1 monitor
    opens on the same directory. Wait-WorkspaceWorker enforces the deadline and records Timeout or Crash when the worker
    ends without a summary. Returns the saved summary.
    .PARAMETER ModulePath
    Library that exports the worker function.
    .PARAMETER WorkerFunction
    Worker function name; it receives -RequestPath only.
    .PARAMETER RequestPath
    Request document read by the worker.
    .PARAMETER RunDirectory
    Dedicated run directory (worker logs, status and summary).
    .PARAMETER WorkspaceRoot
    Source workspace recorded in a synthesized terminal status.
    .PARAMETER Headless
    Disables the visible monitor (CI).
    .PARAMETER TimeoutSeconds
    Wall-clock limit before the worker tree is terminated.
    #>
    param([Parameter(Mandatory)][string]$ModulePath,[Parameter(Mandatory)][ValidatePattern('^[A-Za-z][A-Za-z0-9-]*$')][string]$WorkerFunction,[Parameter(Mandatory)][string]$RequestPath,[Parameter(Mandatory)][string]$RunDirectory,[Parameter(Mandatory)][string]$WorkspaceRoot,[switch]$Headless,[Parameter(Mandatory)][int]$TimeoutSeconds)
    $worker=Start-QuietScriptsWorkerProcess -ModulePath $ModulePath -WorkerFunction $WorkerFunction -RequestPath $RequestPath -StandardOutput ([IO.Path]::Combine($RunDirectory,'worker.stdout.log')) -StandardError ([IO.Path]::Combine($RunDirectory,'worker.stderr.log'))
    $monitor=if(!$Headless){Start-QuietScriptsMonitor -RunDirectory $RunDirectory}
    Wait-WorkspaceWorker -Worker $worker -RunDirectory $RunDirectory -WorkspaceRoot $WorkspaceRoot -Runner (Get-QuietScriptsRunnerPath) -Monitor $monitor -TimeoutSeconds $TimeoutSeconds
}

function Remove-QuietScriptsTemporaryDirectory {
    <#
    .SYNOPSIS
    Deletes a run's temporary directory tree, read-only files included (git objects of test fixtures); a missing
    directory is a no-op.
    .PARAMETER Path
    Directory to delete.
    #>
    param([Parameter(Mandatory)][string]$Path)
    if(![IO.Directory]::Exists($Path)){return}
    # A read-only file refuses deletion; every attribute is cleared first.
    foreach($file in [IO.DirectoryInfo]::new($Path).EnumerateFiles('*',[IO.SearchOption]::AllDirectories)){$file.Attributes=[IO.FileAttributes]::Normal} # coverage: windows-only
    [IO.Directory]::Delete($Path,$true)
}

Export-ModuleMember -Function Get-QuietScriptsWorkerCommand,Start-QuietScriptsMonitor,Start-QuietScriptsWorkerProcess,Invoke-QuietScriptsSupervisedWorker,Remove-QuietScriptsTemporaryDirectory