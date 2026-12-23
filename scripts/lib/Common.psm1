#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ReportPaths.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'SourceIdentity.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RuntimeTargets.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'EnvFile.psm1')) -DisableNameChecking -ErrorAction Stop
function Resolve-QuietVirtEngine {
    <#
    .SYNOPSIS
    Resolves an explicit engine, checkout dotenv configuration, then Podman before Docker on every host.
    .PARAMETER ContainerRuntime
    Optional explicit engine. Empty reads the checkout dotenv key before discovering applications.
    .PARAMETER Available
    Also requires an explicitly selected engine to exist as an application on PATH.
    .PARAMETER WorkspaceRoot
    Checkout owning .env; its runtime key supplies the default before application discovery. Its container
    configuration names the Podman machine a resolved Podman uses (Use-QuietContainerMachine).
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][ValidateSet('','docker','podman')][string]$ContainerRuntime,[switch]$Available,[string]$WorkspaceRoot=(Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent))
    if(!$ContainerRuntime){
        $configured=Get-QuietEnvValue -Path ([IO.Path]::Combine($WorkspaceRoot,'.env')) -Key QUIET_CONTAINER_RUNTIME
        if($null -ne $configured){
            if($configured -cnotin @('podman','docker')){throw 'QuietVirtEngineConfigurationInvalid: QUIET_CONTAINER_RUNTIME must be podman or docker.'}
            $ContainerRuntime=$configured
        }
    }
    $engine=$null
    if($ContainerRuntime){
        if($Available -and !(Get-Command $ContainerRuntime -CommandType Application -ErrorAction SilentlyContinue)){throw ('QuietVirtEngineUnavailable: '+$ContainerRuntime)}
        $engine=$ContainerRuntime.ToLowerInvariant()
    }else{
        $engine=@('podman','docker')|Where-Object {Get-Command $_ -CommandType Application -ErrorAction SilentlyContinue}|Select-Object -First 1
        if(!$engine){throw 'QuietVirtEngineUnavailable: install Docker or Podman, or select an available engine explicitly.'}
    }
    # Podman runs on the configured machine: every podman child of this process inherits its connection.
    # PSMutant-Equivalent: -ceq -> -eq: Explicit engines are lowercased above, and discovery yields the literal podman or docker.
    if($engine -ceq 'podman'){
        # Imported on first use: ContainerConfiguration imports this module. A copy of this function outside the module
        # has no $PSScriptRoot and relies on the caller having loaded it.
        if(!(Get-Module ContainerConfiguration)){Import-Module ([IO.Path]::Combine($PSScriptRoot,'ContainerConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop}
        $null=Use-QuietContainerMachine -WorkspaceRoot $WorkspaceRoot
    }
    $engine
}
function Invoke-WorkspaceNative {
    <#
.SYNOPSIS
Runs a CI tool directly, independently of the product engine, with bounded failure diagnostics.
    .PARAMETER FilePath
    Native executable.
    .PARAMETER Arguments
    Native argument vector.
    .PARAMETER WorkingDirectory
    Explicit operation directory.
    .PARAMETER TimeoutSeconds
    Bounded deadline for the owned administrative process.
    .PARAMETER LogPath
    Optional UTF-8 file receiving every stdout/stderr line as it is produced, in addition to the
    console. Written whether the call succeeds or fails; a failure's thrown message names this
    file so a concurrent (interleaved-console) run still has a readable, attributable trace.
    #>
    param([string]$FilePath,[string[]]$Arguments,[string]$WorkingDirectory,[ValidateRange(1,3600)][int]$TimeoutSeconds=600,[string]$LogPath)
    Write-Host ('Progress: Execute '+$FilePath+' for the current workspace operation.')
    $state=@{Lines=0;Diagnostics=[Collections.Generic.Queue[string]]::new();Writer=$null}
    if($LogPath){
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($LogPath))
        $state.Writer=[IO.StreamWriter]::new($LogPath,$true,[Text.UTF8Encoding]::new($false))
        $state.Writer.AutoFlush=$true
    }
    try{
        $result=Invoke-CiProcess -FilePath $FilePath -ArgumentList $Arguments -TimeoutSeconds $TimeoutSeconds -WorkingDirectory $WorkingDirectory -State $state -OnOutput {
            param($record,$state)
            $state.Lines++
            if($record.Stream -eq 'stderr'){[void][Console]::Error.WriteLineAsync($record.Text).GetAwaiter().GetResult()}else{[void][Console]::Out.WriteLineAsync($record.Text).GetAwaiter().GetResult()}
            if($state.Writer){$state.Writer.WriteLine('['+$record.Stream+'] '+$record.Text)}
            if($record.Text.Trim()){if($state.Diagnostics.Count -ge 10){$null=$state.Diagnostics.Dequeue()};$line=$record.Text;if($line.Length -gt 1024){$line=$line.Substring(0,1024)+'…'};$state.Diagnostics.Enqueue($line)}
        }
        Write-Host ('Summary: '+$FilePath+' = '+$result.Outcome+'; observed lines='+$state.Lines)
        if($result.Outcome -ne 'Success'){
            foreach($line in $state.Diagnostics){Write-Host $line}
            $suffix=if($LogPath){" - full log: $LogPath"}
            throw "Workspace operation failed: $FilePath ($($result.Outcome))$suffix"
        }
        [pscustomobject]@{Tool=$FilePath;Outcome=$result.Outcome;Lines=$state.Lines;LogPath=$LogPath}
    }finally{if($state.Writer){$state.Writer.Dispose()}}
}
function ConvertTo-QuietByteCount {
    <#
.SYNOPSIS
Parses a human-readable size into a byte count.
    .PARAMETER Size
    A bare non-negative integer (already bytes), or a number immediately or space-separated from a
    decimal unit (`KB`/`MB`/`GB`/`TB`, powers of 1000) or binary unit (`KiB`/`MiB`/`GiB`/`TiB`,
    powers of 1024). Case-insensitive. Examples: `"500KB"`, `"1 MiB"`, `"2GiB"`, `"750"`.
    #>
    param([Parameter(Mandatory)][string]$Size)
    $match = [regex]::Match($Size.Trim(), '^(?<value>\d+(\.\d+)?)\s*(?<unit>[KMGT]i?B)?$', 'IgnoreCase')
    if (!$match.Success) { throw ('QuietByteCountInvalid: ' + $Size) }
    $value = [double]$match.Groups['value'].Value
    # The switch compares case-insensitively, and the pattern admits only the units below.
    $unit = $match.Groups['unit'].Value
    $multiplier = switch ($unit) {
        '' { 1 }
        'KB' { 1000 }; 'KIB' { 1024 }
        'MB' { 1000L * 1000 }; 'MIB' { 1024L * 1024 }
        'GB' { 1000L * 1000 * 1000 }; 'GIB' { 1024L * 1024 * 1024 }
        'TB' { 1000L * 1000 * 1000 * 1000 }; 'TIB' { 1024L * 1024 * 1024 * 1024 }
    }
    [long]($value * $multiplier)
}

function Test-QuietWorkspaceWindowsHost {
    <#
    .SYNOPSIS
    Tells whether this process runs on Windows (adapter replaced by test doubles).
    #>
    $IsWindows
}
# coverage: windows-only begin
function Stop-WorkspaceWorker {
    <#
    .SYNOPSIS
    Cancels an explicitly selected local Windows worker after verifying ownership and saving its terminal report.
    .PARAMETER WorkspaceRoot
    Exact workspace recorded by the worker.
    .PARAMETER RunDirectory
    Owned run directory printed by Invoke-WorkspaceCi.
    .PARAMETER Reason
    Explicit cancellation reason retained with the interrupted evidence.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$RunDirectory,[string]$Reason='Cancelled by user request.')
    if(!(Test-QuietWorkspaceWindowsHost)){throw 'WorkspaceWorkerCancellationRequiresWindows'}
    $statusPath=[IO.Path]::Combine($RunDirectory,'status.json')
    $state=Get-Content -LiteralPath $statusPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable -DateKind String
    if($state.State -in @('Success','Failed','Crash','Timeout','Cancelled')){return [pscustomobject]@{State=$state.State;Stopped=$false;RunDirectory=$RunDirectory}}
    if([IO.Path]::GetFullPath($state.Workspace) -ine [IO.Path]::GetFullPath($WorkspaceRoot)){throw 'WorkspaceWorkerOwnershipMismatch'}
    $worker=Get-Process -Id ([int]$state.ProcessId) -ErrorAction Stop
    $metadata=Get-CimInstance Win32_Process -Filter ('ProcessId='+$worker.Id)
    # Full paths use backslashes on Windows; the recorded command line may use either separator.
    $expectedScript=[IO.Path]::Combine(([IO.Path]::GetFullPath($WorkspaceRoot)),'scripts','Invoke-TestWorker.ps1')
    $commandLine=([string]$metadata.CommandLine).Replace('/','\')
    if($worker.ProcessName -ine 'pwsh' -or !$metadata -or
        !$commandLine.Contains($expectedScript) -or
        !$commandLine.Contains([IO.Path]::GetFullPath($RunDirectory)) -or
        [Math]::Abs(($worker.StartTime.ToUniversalTime()-[DateTimeOffset]::Parse($state.StartedUtc).UtcDateTime).TotalSeconds) -gt 30){throw 'WorkspaceWorkerOwnershipMismatch'}
    if(!$PSCmdlet.ShouldProcess(('PID '+$worker.Id+'; '+$RunDirectory),'Save cancellation and stop the owned worker tree')){return}
    $state.State='Cancelled';$state.FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o');$state.Case='Cancelled by explicit request';$state.Error=$Reason
    $null=Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'summary.json')) @{State=$state;Suites=@();Cancellation=@{Reason=$Reason;Qualified=$false}}
    $null=Write-WorkspaceJson $statusPath $state
    # Kill does nothing for a worker that already exited.
    $worker.Kill($true);[void]$worker.WaitForExitAsync().GetAwaiter().GetResult()
    [pscustomobject]@{State='Cancelled';Stopped=$true;RunDirectory=$RunDirectory}
}
# coverage: windows-only end
function Test-QuietWorkspaceColorOutput {
    <#
    .SYNOPSIS
    Tells whether this process writes to a terminal that shows colors (adapter replaced by test doubles).
    #>
    ![Console]::IsOutputRedirected
}
function Wait-QuietWorkspacePoll {
    <#
    .SYNOPSIS
    Pauses between two supervision polls of Wait-WorkspaceWorker (adapter replaced by test doubles).
    #>
    [void][Threading.Tasks.Task]::Delay(500).GetAwaiter().GetResult()
}
function Get-QuietWorkspacePollTime {
    <#
    .SYNOPSIS
    Reads the UTC clock shared by the worker deadline and the remote job refresh schedule.
    #>
    [CmdletBinding()]
    [OutputType([DateTimeOffset])]
    param()
    [DateTimeOffset]::UtcNow
}
function Wait-WorkspaceWorker {
    <#
    .SYNOPSIS
    Supervises one owned worker, reopens its monitor when needed and saves every terminal outcome.
    .PARAMETER Worker
    Process created by the current launcher.
    .PARAMETER RunDirectory
    Dedicated directory containing this worker's status and reports.
    .PARAMETER WorkspaceRoot
    Absolute source workspace.
    .PARAMETER Runner
    PowerShell executable used to reopen a visible monitor.
    .PARAMETER Monitor
    Optional dedicated visible monitor process; null in headless CI.
    .PARAMETER TimeoutSeconds
    Maximum wall-clock duration before terminating the owned worker tree.
    .PARAMETER ShowRemoteJobs
    Prints a bounded GitHub job summary in the current terminal from saved status.
    #>
    param([Diagnostics.Process]$Worker,[string]$RunDirectory,[string]$WorkspaceRoot,[string]$Runner,[Diagnostics.Process]$Monitor,[int]$TimeoutSeconds,[switch]$ShowRemoteJobs)
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'ReportStreaming.psm1')) -DisableNameChecking -ErrorAction Stop
    $started=Get-QuietWorkspacePollTime;$deadline=$started.AddSeconds($TimeoutSeconds);$timedOut=$false;$monitorRestarts=0;$monitorFailure=$false
    $monitorPath=[IO.Path]::Combine(([IO.Path]::GetDirectoryName($PSScriptRoot)),'Watch-Tests.ps1')
    $streams=@(New-QuietReportStream ([IO.Path]::Combine($RunDirectory,'worker.stdout.log'));New-QuietReportStream ([IO.Path]::Combine($RunDirectory,'worker.stderr.log')))
    $statusPath=[IO.Path]::Combine($RunDirectory,'status.json');$summaryPath=[IO.Path]::Combine($RunDirectory,'summary.json')
    $nextJobs=$started
    # A terminal shows the test marks in color; a redirected output (CI, a pipe) keeps them plain.
    $colored=Test-QuietWorkspaceColorOutput
    while(!$Worker.HasExited){
        foreach($stream in $streams){foreach($line in (Read-QuietReportStream $stream -MaxLines 4)){if($line){Write-Host $(if($colored){Format-QuietReportMarks $line}else{$line})}}}
        if($ShowRemoteJobs -and $nextJobs -le (Get-QuietWorkspacePollTime)){
            # A status that is missing, or that the worker is rewriting, reads as nothing and prints nothing.
            $progress=Get-Content -LiteralPath $statusPath -Raw -Encoding utf8 -ErrorAction SilentlyContinue | ConvertFrom-Json -ErrorAction SilentlyContinue
            # Strict mode refuses an absent member, so the fields of a partial status are read by name.
            $progressField={param([string]$Name) if($null -ne $progress){$progress.PSObject.Properties[$Name]?.Value}}
            $caseName=& $progressField 'Case'
            if($caseName){Write-Host $caseName}
            @(& $progressField 'Runs') | Where-Object {$null -ne $_} | Group-Object State | Sort-Object Name | ForEach-Object {Write-Host ('[jobs] '+$_.Name+': '+$_.Count)}
            $nextJobs=(Get-QuietWorkspacePollTime).AddSeconds(10)
        }
        if($Monitor -and $Monitor.HasExited){
            # A monitor that closed after the terminal report is not reopened.
            $terminal=$false
            if(Test-Path -LiteralPath $statusPath){try{$current=Get-Content -LiteralPath $statusPath -Raw -Encoding utf8 -ErrorAction Stop|ConvertFrom-Json;$terminal=$current.State -in @('Success','Failed','Crash','Timeout','Cancelled') -and (Test-Path -LiteralPath $summaryPath)}catch{Write-Verbose ('Unreadable status while checking the monitor: '+$_.Exception.Message)}}
            if(!$terminal){
                if($monitorRestarts -ge 3){$monitorFailure=$true;break}
                $monitorRestarts++
                $Monitor=Start-Process -FilePath $Runner -WindowStyle Normal -ArgumentList @('-NoProfile','-File',(ConvertTo-CiArgument ($monitorPath)),'-RunDirectory',(ConvertTo-CiArgument ($RunDirectory))) -RedirectStandardError ([IO.Path]::Combine($RunDirectory,"monitor-restart-$monitorRestarts.stderr.log")) -PassThru
            }
        }
        if((Get-QuietWorkspacePollTime) -gt $deadline){$timedOut=$true;break}
        Wait-QuietWorkspacePoll
    }
    # Both early exits stop the whole owned worker tree and wait for it before saving the report; Kill does nothing
    # for a worker that already exited.
    $Worker.Kill($true);$Worker.WaitForExit()
    if($timedOut -or $monitorFailure -or !(Test-Path -LiteralPath $summaryPath)){
        $state=if(Test-Path -LiteralPath $statusPath){Get-Content -LiteralPath $statusPath -Encoding utf8 -Raw|ConvertFrom-Json -AsHashtable}else{@{Passed=0;Failed=0}}
        $state.State=if($timedOut){'Timeout'}else{'Crash'};$state.FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o');$state.Failed=[int]$state['Failed']+1
        # Preserve valid monitor identity even if a faulty worker replaced its status with a progress DTO.
        foreach($field in @{Project='Quietly.Tests';Task='Companion tests';Workspace=$WorkspaceRoot;ProjectDirectory=$WorkspaceRoot;Platform=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier;StartedUtc=$started.ToString('o');ProcessId=$Worker.Id}.GetEnumerator()){if(!$state[$field.Key]){$state[$field.Key]=$field.Value}}
        $state.Case='Worker terminated without a complete report';$state.Error='See worker.stderr.log; owned native processes may need explicit cleanup.'
        if($monitorFailure){$state.Case='Visible monitor failed after three bounded restarts';$state.Error='See monitor*.stderr.log. The owned worker was stopped to prevent repeated windows.'}
        if($state.ContainsKey('ContainerId')){$state.Cleanup='Unconfirmed: worker terminated before cleanup receipt'}
        Write-WorkspaceJson $summaryPath @{State=$state};Write-WorkspaceJson $statusPath $state
    }
    foreach($stream in $streams){foreach($line in (Read-QuietReportStream $stream -MaxLines 6)){if($line){Write-Host $line}}}
    $saved=Get-Content -LiteralPath $summaryPath -Encoding utf8 -Raw|ConvertFrom-Json
    Write-Host ('Summary: '+($saved.State|Select-Object Project,Task,State,Passed,Failed,Error|ConvertTo-Json -Compress))
    return $saved
}function Write-WorkspaceFailureDiagnostics {
    <#
    .SYNOPSIS
    Prints bounded saved failure details without asking a CI operator to open a desktop monitor.
    .PARAMETER Summary
    Terminal worker summary containing state and optional companion suite reports.
    .PARAMETER RunDirectory
    Directory retaining the full diagnostic files.
    #>
    param([Parameter(Mandatory)]$Summary,[Parameter(Mandatory)][string]$RunDirectory)
    Write-Host ('CI terminal state: '+($Summary.State|Select-Object Project,Platform,State,Passed,Failed,Error|ConvertTo-Json -Compress))
    # A summary without Suites, or a suite without Cases, pipes a null that is not a failed case; strict mode refuses the absent member.
    $failures=@($Summary.PSObject.Properties['Suites']?.Value|Where-Object {$null -ne $_}|ForEach-Object {$_.PSObject.Properties['Cases']?.Value}|Where-Object {$null -ne $_ -and $_.State -ne 'Passed'})
    foreach($case in $failures|Select-Object -First 8){
        $message=($case|Select-Object Name,State,Error|ConvertTo-Json -Compress)
        if($message.Length -gt 2048){$message=$message.Substring(0,2048)+'…'}
        Write-Host ('CI failed case: '+$message)
    }
    Write-Host ("CI reports: $RunDirectory | failed cases shown: $([Math]::Min(8,$failures.Count))/$($failures.Count)")
}

Export-ModuleMember -Function 'Assert-QuietPtyPublications','Assert-QuietRuntimePublication','ConvertFrom-QuietEnvLiteral','ConvertTo-CiArgument','ConvertTo-QuietByteCount','Get-QuietBinaryInputs','Get-QuietElfHeader','Get-QuietEnvValue','Get-QuietManifestDigest','Get-QuietPeMachine','Get-QuietProjectAssembly','Get-QuietReadyToRunTargets','Get-QuietReportRoot','Get-QuietRuntimeTargets','Get-QuietListedSourcePaths','Get-QuietSourceFiles','Get-QuietWorkspaceBuildProjects','Get-QuietWorkspaceBuildSelection','Get-QuietWorkspaceDotNetHost','Get-QuietWorkspaceIdentity','Get-QuietWorkspacePackages','Get-QuietWorkspaceProjects','Get-QuietWorkspaceSuiteNames','Get-QuietWorkspaceSuiteSelection','Get-QuietWorkspaceTestSuites','Invoke-CiProcess','Invoke-WorkspaceNative','New-QuietWorkspaceSuiteParameter','Read-QuietEnvText','Read-QuietRepositoryValue','Resolve-QuietVirtEngine','Set-QuietEnvValue','Start-CiProcess','Stop-WorkspaceWorker','Test-QuietBuildManifest','Test-QuietReadyToRunImage','Wait-WorkspaceWorker','Write-QuietBuildManifest','Write-WorkspaceFailureDiagnostics','Write-WorkspaceJson'
