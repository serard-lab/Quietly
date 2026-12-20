#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
function Assert-QuietDiagnosisRuntimeRoots {
    <#
    .SYNOPSIS
    Accepts only absolute Linux paths of letters, digits, '_', '.', '/' and '-', without '..'; throws DiagnosticRuntimeRootInvalid otherwise.
    .PARAMETER RuntimeRoots
    Runtime roots requested by the caller or read back from the run request.
    #>
    param([AllowEmptyCollection()][string[]]$RuntimeRoots)
    foreach($runtimeRoot in $RuntimeRoots){if($runtimeRoot -cnotmatch '\A/[A-Za-z0-9_./-]+\z' -or $runtimeRoot.Contains('..')){throw 'DiagnosticRuntimeRootInvalid'}}
}
function Start-QuietDiagnosisMonitor {
    <#
    .SYNOPSIS
    Opens the visible Watch-Tests monitor on a run directory; returns its process and the command that reopens it.
    .PARAMETER Runner
    PowerShell executable that hosts the monitor.
    .PARAMETER ScriptsRoot
    Scripts directory holding Watch-Tests.ps1.
    .PARAMETER RunDirectory
    Absolute run directory the monitor follows; its monitor.stderr.log receives the monitor's errors.
    #>
    param([string]$Runner,[string]$ScriptsRoot,[string]$RunDirectory)
    $monitorPath=[IO.Path]::Combine($ScriptsRoot,'Watch-Tests.ps1')
    $process=Start-Process $Runner -WindowStyle Normal -PassThru -ArgumentList @('-NoProfile','-File',(ConvertTo-CiArgument $monitorPath),'-RunDirectory',(ConvertTo-CiArgument $RunDirectory)) -RedirectStandardError ([IO.Path]::Combine($RunDirectory,'monitor.stderr.log'))
    [pscustomobject]@{Process=$process;Command=('Monitor: pwsh -NoProfile -File '+(ConvertTo-CiArgument $monitorPath)+' -RunDirectory '+(ConvertTo-CiArgument $RunDirectory))}
}
function Invoke-QuietScriptInvokeContainerRuntimeDiagnosis {
<#
.SYNOPSIS
Diagnoses a prepared Linux image without pulling, rebuilding, installing or changing RID guards.
.DESCRIPTION
Runs default and explicit runtime-root controls in one uniquely labelled, networkless disposable container.
Only allowlisted identity/configuration fields and bounded failure diagnostics are saved. The immutable
image ID, source hashes, native asset hashes and cleanup result remain in the report. Success means
the diagnostic completed; inspect Diagnosis.Decision, which is never product qualification.
.PARAMETER Image
Existing local image reference; resolved once to its immutable ID.
.PARAMETER ExpectedRuntimeIdentifier
Portable Linux target from the workspace catalogue.
.PARAMETER RuntimeRoots
Explicit Linux .NET roots compared with the unchanged image default.
.PARAMETER ExpectedRuntimeMajor
Required CLR major for the selected PowerShell host: 11 by default, the CLR of stable PowerShell 7.7.
.PARAMETER WorkspaceRoot
Workspace supplying diagnostic scripts and verified native resources.
.PARAMETER RunDirectory
New report directory, generated under the shared temporary report root when omitted.
.PARAMETER Headless
CI-only launch without the local Windows monitoring window.
.PARAMETER Worker
Internal background entry point; use the normal launcher locally.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Image,
    [Parameter(Mandatory)][ValidatePattern('\Alinux-(musl-)?(x64|arm64)\z')][string]$ExpectedRuntimeIdentifier,
    [string[]]$RuntimeRoots=@('/usr/lib/dotnet','/usr/share/dotnet'),[ValidateRange(10,99)][int]$ExpectedRuntimeMajor=11,
    [string]$WorkspaceRoot=(Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent),[string]$RunDirectory,[switch]$Headless,[switch]$Worker)
if(!$PSCmdlet.ShouldProcess(([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'../Invoke-ContainerRuntimeDiagnosis.ps1'))),'Execute automation: Invoke-ContainerRuntimeDiagnosis')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Common.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RuntimeDiagnosis.psm1')) -DisableNameChecking -ErrorAction Stop
if($ExpectedRuntimeIdentifier -cnotin @(Get-QuietRuntimeTargets $WorkspaceRoot).Rid){throw 'DiagnosticTargetNotDistributed'}
Assert-QuietDiagnosisRuntimeRoots $RuntimeRoots
if(!$Worker){
    if(!$Headless -and !$IsWindows){throw 'Launch locally from Windows for the visible diagnostic monitor.'}
    if(!$RunDirectory){$RunDirectory=[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'runtime-diagnosis'),([guid]::NewGuid().ToString('N')))}
    # Test-Path resolves against the PowerShell location and .NET against the process directory: use one absolute path.
    $RunDirectory=[IO.Path]::GetFullPath($RunDirectory,$PWD.Path)
    if(Test-Path -LiteralPath $RunDirectory){throw 'RuntimeDiagnosisRunExists'}
    [void][IO.Directory]::CreateDirectory($RunDirectory)
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'request.json')) @{Image=$Image;ExpectedRuntimeIdentifier=$ExpectedRuntimeIdentifier;RuntimeRoots=$RuntimeRoots;ExpectedRuntimeMajor=$ExpectedRuntimeMajor}
    $runner=[IO.Path]::Combine($PSHOME,$(if($IsWindows){'pwsh.exe'}else{'pwsh'})) # coverage: windows-only
    $arguments=@('-NoProfile','-File',(ConvertTo-CiArgument ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'../Invoke-ContainerRuntimeDiagnosis.ps1')))),'-WorkspaceRoot',(ConvertTo-CiArgument $WorkspaceRoot),'-RunDirectory',(ConvertTo-CiArgument $RunDirectory),'-Image',(ConvertTo-CiArgument $Image),'-ExpectedRuntimeIdentifier',$ExpectedRuntimeIdentifier,'-Worker')
    $options=@{FilePath=$runner;ArgumentList=$arguments;PassThru=$true;RedirectStandardOutput=([IO.Path]::Combine($RunDirectory,'worker.stdout.log'));RedirectStandardError=([IO.Path]::Combine($RunDirectory,'worker.stderr.log'))}
    if($IsWindows){$options.WindowStyle='Hidden'} # coverage: windows-only
    $process=Start-Process @options
    $monitor=$null
    if(!$Headless){$opened=Start-QuietDiagnosisMonitor $runner ([IO.Path]::GetDirectoryName($PSScriptRoot)) $RunDirectory;$monitor=$opened.Process;$opened.Command} # coverage: windows-only
    $summary=Wait-WorkspaceWorker -Worker $process -Monitor $monitor -Runner $runner -RunDirectory $RunDirectory -WorkspaceRoot $WorkspaceRoot -TimeoutSeconds 600
    [pscustomobject]@{State=$summary.State.State;Decision=$summary.Diagnosis.Decision;RunDirectory=$RunDirectory;Cleanup=$summary.State.Cleanup}
    if($summary.State.State -ne 'Success'){throw "Runtime diagnosis incomplete: $RunDirectory"};return
}
$request=Get-Content -LiteralPath ([IO.Path]::Combine($RunDirectory,'request.json')) -Raw -Encoding utf8|ConvertFrom-Json
$RuntimeRoots=@($request.RuntimeRoots);$ExpectedRuntimeMajor=$request.ExpectedRuntimeMajor
# The request file is outside the parent's validated parameters, so its roots are checked again before reaching podman.
Assert-QuietDiagnosisRuntimeRoots $RuntimeRoots
$owner=[guid]::NewGuid().ToString('N');$name='quietcli-runtime-'+$owner.Substring(0,12)
$state=@{Project='Quietly';Task='Container runtime and RID diagnosis';Workspace=$WorkspaceRoot;ProjectDirectory=((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath 'Quietly'));Platform=$ExpectedRuntimeIdentifier;State='Running';StartedUtc=[DateTimeOffset]::UtcNow.ToString('o');FinishedUtc=$null;ProcessId=$PID;ContainerId=$name;Passed=$null;Failed=$null;Case='Inspect immutable image';Error=$null;Cleanup='NotCreated';Runs=@()}
$status=[IO.Path]::Combine($RunDirectory,'status.json')
$commands=[Collections.Generic.List[object]]::new();$observations=[Collections.Generic.List[object]]::new()
$created=$false;$imageIdentity=$null;$diagnosis=$null
Write-WorkspaceJson $status $state
function Invoke-DiagnosisProcess {
    <# .SYNOPSIS
    Runs one administrative command with explicit bounded diagnostics and preserves its exit state.
    .PARAMETER Arguments
    Exact Podman argument vector; never a string-built host shell command.
    #>
    param([string[]]$Arguments)
    $buffer=@{Lines=[Collections.Generic.List[string]]::new()}
    $result=Invoke-CiProcess -FilePath podman -ArgumentList $Arguments -TimeoutSeconds 60 -State $buffer -OnOutput {param($processEvent,$data)if($data.Lines.Count -lt 20){$data.Lines.Add($processEvent.Text.Substring(0,[Math]::Min(2000,$processEvent.Text.Length)))}}
    $record=[pscustomobject]@{Arguments=$Arguments;Outcome=$result.Outcome;ExitCode=$result.ExitCode;ElapsedMs=$result.ElapsedMs;Diagnostics=$buffer.Lines.ToArray()}
    $commands.Add($record)
    return $record
}
try{
    $imageIdentity=[ordered]@{}
    foreach($field in 'Id','Architecture','Os'){
        $reference=if($field -eq 'Id'){$Image}else{$imageIdentity['Id']}
        $inspection=Invoke-DiagnosisProcess @('image','inspect','--format',('{{.'+$field+'}}'),$reference)
        if($inspection.Outcome -ne 'Success'){throw 'DiagnosticImageUnavailable'}
        $imageIdentity[$field]=($inspection.Diagnostics -join "`n").Trim()
        if($field -eq 'Id' -and $imageIdentity[$field] -cnotmatch '\A(sha256:)?[a-f0-9]{64}\z'){throw 'DiagnosticImageIdentityInvalid'}
    }
    if($imageIdentity.Os -cne 'linux'){throw 'DiagnosticImageIdentityInvalid'}
    $stage=[IO.Path]::Combine($RunDirectory,'inputs')
    $null=Copy-QuietRuntimeProbeInputs -ScriptsRoot ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Destination $stage -Confirm:$false
    Import-Module ([IO.Path]::Combine($stage,'lib/RuntimeDiagnosis.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $assets=[IO.Path]::Combine($stage,'assets');[void][IO.Directory]::CreateDirectory($assets)
    $inventory=@(foreach($target in Get-QuietRuntimeTargets $WorkspaceRoot|Where-Object Rid -Like 'linux-*'){
        $source=[IO.Path]::Combine($WorkspaceRoot,("src/Core/src/Quietly/resources/runtime/runtimes/$($target.Rid)/native/libe_sqlite3.so"))
        if(Test-Path -LiteralPath $source){$destination=[IO.Path]::Combine($assets,$target.Rid);[void][IO.Directory]::CreateDirectory($destination);Copy-Item -LiteralPath $source -Destination $destination;@{Rid=$target.Rid;SHA256=(Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash}}
    })
    Write-WorkspaceJson ([IO.Path]::Combine($assets,'assets.json')) $inventory
    $bindings=@(foreach($relative in 'src/Core/src/Quietly/engine/EngineSession.cs','src/Core/src/Quietly/engine/TerminalBridge.cs','scripts/Invoke-TestWorker.ps1'){
        $path=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $relative)
        @{Path=$relative;SHA256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash;RelevantLines=@(Select-String -LiteralPath $path -Pattern 'RuntimeInformation.RuntimeIdentifier|HostRuntimeMismatch'|ForEach-Object {@{Line=$_.LineNumber;Text=$_.Line.Trim()}})}
    })
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'inputs.json')) @{Image=$imageIdentity;Assets=$inventory;SourceBindings=$bindings;Scripts=@(Get-ChildItem -LiteralPath $stage -File|ForEach-Object {@{Path=$_.Name;SHA256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash}})}
    $creation=Invoke-DiagnosisProcess @('create','--pull=never','--network=none','--name',$name,'--label',('org.frenchexdev.quietcli2.owner='+$owner),'--entrypoint','/bin/sh',$imageIdentity.Id,'-c','sleep 540')
    if($creation.Outcome -ne 'Success'){throw 'DiagnosticContainerCreateFailed'};$created=$true
    if((Invoke-DiagnosisProcess @('cp',($stage.Replace([string][IO.Path]::DirectorySeparatorChar,'/')+'/.'),($name+':/diagnostic'))).Outcome -ne 'Success'){throw 'DiagnosticStagingFailed'}
    if((Invoke-DiagnosisProcess @('start',$name)).Outcome -ne 'Success'){throw 'DiagnosticContainerStartFailed'}
    $variants=@(@{Name='Default';Root=$null})+@(for($index=0;$index -lt $RuntimeRoots.Count;$index++){@{Name=('Root'+$index);Root=$RuntimeRoots[$index]}})
    foreach($variant in $variants){
        $row=@{Platform='-';State='Running';Identity=($name+'/'+$variant.Name);StartedUtc=[DateTimeOffset]::UtcNow.ToString('o');FinishedUtc=$null};$state.Runs+=,$row
        $state.Case='Probe '+$variant.Name+' '+$variant.Root;Write-WorkspaceJson $status $state
        $environment=if($variant.Root){@('--env',('DOTNET_ROOT='+$variant.Root),'--env',('DOTNET_ROOT_'+$(if($imageIdentity.Architecture -eq 'arm64'){'ARM64'}else{'X64'})+'='+$variant.Root))}
        $guestPath='/diagnostic/'+$variant.Name+'.json'
        $execution=Invoke-DiagnosisProcess (@('exec')+$environment+@($name,'pwsh','-NoProfile','-File','/diagnostic/Probe-ContainerRuntime.ps1','-OutputPath',$guestPath,'-AssetsRoot','/diagnostic/assets','-ExpectedRuntimeIdentifier',$ExpectedRuntimeIdentifier))
        $probe=$null
        $copy=Invoke-DiagnosisProcess @('cp',($name+':'+$guestPath),([IO.Path]::Combine($RunDirectory,($variant.Name+'.json'))))
        if($copy.Outcome -eq 'Success'){$probe=Get-Content -LiteralPath ([IO.Path]::Combine($RunDirectory,($variant.Name+'.json'))) -Raw -Encoding utf8|ConvertFrom-Json}
        # An incomplete probe may lack any field: strict mode refuses an absent member, so the fields are read by name.
        $reported=if($probe){$probe.PSObject.Properties['RuntimeIdentifier']?.Value}
        if($reported){$row.Platform=$reported;$state.Platform=$reported}
        $complete=$execution.Outcome -eq 'Success' -and $probe -and $probe.PSObject.Properties['Phase']?.Value -eq 'Complete'
        $observations.Add([pscustomobject]@{Name=$variant.Name;RuntimeRoot=$variant.Root;Outcome=if($complete){'Success'}else{'Failed'};Execution=$execution;Probe=$probe})
        $row.State=if($complete){'Success'}else{'Failed'};$row.FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o');Write-WorkspaceJson $status $state
    }
    $diagnosis=Get-QuietRuntimeDiagnosis -Image $imageIdentity -Observations $observations.ToArray() -ExpectedRuntimeIdentifier $ExpectedRuntimeIdentifier -ExpectedRuntimeMajor $ExpectedRuntimeMajor
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'diagnosis.json')) $diagnosis
    $state.State='Success';$state.Case=$diagnosis.Decision
}catch{$state.State='Crash';$state.Error=$_.ToString()}
finally{
    if($created){try{$removed=Invoke-DiagnosisProcess @('rm','--force',$name);$state.Cleanup=if($removed.Outcome -eq 'Success'){'RemovedOwnedContainer'}else{'Unconfirmed'};if($state.Cleanup -eq 'Unconfirmed'){$state.State='Failed';$state.Error='Owned diagnostic container cleanup failed'}}catch{$state.State='Failed';$state.Cleanup='Unconfirmed';$state.Error=$_.ToString()}}
    $state.FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o')
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'commands.json')) $commands.ToArray()
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'summary.json')) @{State=$state;Diagnosis=$diagnosis;Image=$imageIdentity;Observations=$observations.ToArray();Qualification='DiagnosticOnly'}
    Write-WorkspaceJson $status $state
}
# A terminating error, rather than exit, ends the -File worker with exit code 1 without closing a caller's host.
if($state.State -ne 'Success'){throw ('RuntimeDiagnosisWorkerFailed: '+$state.State+'; '+$RunDirectory)}

}
Export-ModuleMember -Function 'Invoke-QuietScriptInvokeContainerRuntimeDiagnosis'
