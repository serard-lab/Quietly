#requires -Version 7.7
<#
.SYNOPSIS
Runs audit regressions; every applicable check must close its finding for this worker to succeed.
.PARAMETER WorkspaceRoot
Quietly workspace.
.PARAMETER RunDirectory
Dedicated evidence directory; no real secret or user repository is read.
#>
[CmdletBinding()]param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$RunDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop';Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
[void][IO.Directory]::CreateDirectory($RunDirectory)
$state=@{Project='Quietly';Task='Security and software regressions';Workspace=$WorkspaceRoot;ProjectDirectory=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly');Platform=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier;ProcessId=$PID;StartedUtc=[DateTimeOffset]::UtcNow.ToString('o');FinishedUtc=$null;State='Running';Passed=0;Failed=0;Case='Starting independent security checks';Error=$null}
$checks=[Collections.Generic.List[object]]::new();Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'status.json')) $state
# Only the folder that holds Core: PowerShell searches every folder below a PSModulePath entry when it looks up a command,
# and a used workspace holds hundreds of thousands of them under artifacts.
$env:PSModulePath=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src')+[IO.Path]::PathSeparator+$env:PSModulePath
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/TestConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
Initialize-QuietTestConfiguration -DatabasePath ([IO.Path]::Combine($RunDirectory,'audit.sqlite'))
function Add-AuditEvidence {
    <#
    .SYNOPSIS
    Records an independent expected invariant; failed invariants make the worker fail.
    .PARAMETER Id
    Audit identifier.
    .PARAMETER Resolved
    Whether the required safety invariant holds.
    .PARAMETER Evidence
    Small synthetic facts, never a raw Quietly result.
    #>
    param([string]$Id,[bool]$Resolved,$Evidence)
    $checks.Add([pscustomobject]@{Id=$Id;Resolved=$Resolved;Evidence=$Evidence})
    if($Resolved){$state.Passed++}else{$state.Failed++}
    $state.Case=$Id;Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'status.json')) $state
}
$core=$null
try{
    $core=Import-Module ([IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/Quietly.psd1')) -PassThru
    $dotnet=(Get-Command dotnet -CommandType Application|Select-Object -First 1).Source
    $fixture=[IO.Path]::Combine($WorkspaceRoot,'src/Core/test/Quietly.Tests/lib/fixture/Quietly.Fixture.dll')
    $fault=& $core {
        param($dotnet,$fixture)
        $original=Get-Command Send-QuietRequest -CommandType Cmdlet
        $script:AuditOriginalSend=$original;$script:AuditStartCount=0
        Set-Item Function:script:Send-QuietRequest -Value {
            param([hashtable]$Header,[byte[]]$Payload=@())
            $response=& $script:AuditOriginalSend $Header $Payload
            if($Header.Action -eq 'start'){$script:AuditStartCount++;throw [IO.IOException]::new('Synthetic lost start acknowledgement')}
            return $response
        }
        try{
            $r=Invoke-Quietly -AsObject -OnOutput {} -FilePath $dotnet -ArgumentList @($fixture,'emit','3')
            @{Outcome=$r.Outcome;Complete=$r.Completeness.Source;Effect=$r.Execution.EffectStatus;Starts=$script:AuditStartCount}
        }finally{Remove-Item Function:Send-QuietRequest -Force;Remove-Variable AuditOriginalSend,AuditStartCount -Scope Script}
    } $dotnet $fixture
    Add-AuditEvidence -Id REL-01 -Resolved ($fault.Outcome -eq 'Failed' -and !$fault.Complete -and $fault.Effect -eq 'Unknown' -and $fault.Starts -eq 1) -Evidence $fault
    Stop-QuietEngine

    $r=quiet -AsObject -C audit-error -OnOutput {throw 'AUDIT_SYNTHETIC_SECRET_7f2c'} -FilePath $dotnet -ArgumentList @($fixture,'emit','1')
    $leak=& $core {
        $rows=(Send-QuietRequest @{Action='query';From=0L;To=[DateTimeOffset]::UtcNow.AddMinutes(1).ToUnixTimeMilliseconds();Context='audit-error';Generic=$false}).Header.Data.Rows
        @($rows|Where-Object{foreach($rowError in $_.Error){if($rowError.PSObject.Properties['Message']){$true}}}).Count
    }
    Add-AuditEvidence -Id SEC-02 -Resolved ($leak -eq 0 -and $r.Error.Message -eq 'AUDIT_SYNTHETIC_SECRET_7f2c') -Evidence @{PersistedMessageRows=$leak;LocalDiagnosticPreserved=($r.Error.Message -eq 'AUDIT_SYNTHETIC_SECRET_7f2c')}

    $rejected=& $core {
        try{$null=Send-QuietRequest @{Action='save';Kind='invocation';Metadata=@{InvocationId='nested';Execution=@{Data=@{Synthetic='must-not-be-stored'}}}};$false}
        catch{$_.Exception.Data.Contains('QuietlyRequestRejected')}
    }
    Add-AuditEvidence -Id SEC-03 -Resolved $rejected -Evidence @{NestedBusinessShapeRejected=$rejected}

    $pagination=& $core {
        $errors=@(1..128|ForEach-Object{@{Code=('SyntheticDiagnosticIdentifier_'+$_);Phase='Running'}})
        for($index=0;$index -lt 180;$index++){$id='audit-page-'+$index;$null=Send-QuietRequest @{Action='save';Kind='invocation';Metadata=@{InvocationId=$id;RootId=$id;ParentId=$null;SessionId='audit';Context='audit-volume';Role='Infrastructure';Command='synthetic';Outcome='Failed';Sources=@();Error=$errors}}}
        $query=@{Action='query';From=0L;To=[DateTimeOffset]::UtcNow.AddMinutes(1).ToUnixTimeMilliseconds();Context='audit-volume';Generic=$false}
        $ids=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal);$pages=0
        do{$response=(Send-QuietRequest $query).Header.Data;$pages++;foreach($row in $response.Rows){if(!$ids.Add($row.InvocationId)){throw 'DuplicatePageRow'}};if(!$response.Complete){$query.After=$response.After}}while(!$response.Complete)
        @{Rows=$ids.Count;Pages=$pages;Complete=$response.Complete}
    }
    Add-AuditEvidence -Id REL-02 -Resolved ($pagination.Rows -eq 180 -and $pagination.Pages -gt 1 -and $pagination.Complete) -Evidence $pagination

    $dotted=& $core {
        param($path)
        [void][IO.File]::WriteAllTextAsync($path,'not executed',[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
        Register-QuietHandler -Id audit-dotted -Definition @{Binary='audit.tool';VersionRange='synthetic';TestVersion={$true};Probe={'1.0'};Execute={'not executed'}}
        try{$runtime=[pscustomobject]@{Request=@{FilePath=$path;Environment=@{}};State=@{}};$null -ne (Resolve-QuietHandler $runtime)}finally{Unregister-QuietHandler -Id audit-dotted}
    } ([IO.Path]::Combine($RunDirectory,'audit.tool'))
    Add-AuditEvidence -Id DES-01 -Resolved $dotted -Evidence @{DottedBinaryResolved=$dotted;NoBinaryExecuted=$true}

    $package=[IO.Path]::Combine($RunDirectory,'package-probe');[void][IO.Directory]::CreateDirectory($package)
    $zip=[IO.Compression.ZipFile]::Open([IO.Path]::Combine($package,'Innocent.zip'),[IO.Compression.ZipArchiveMode]::Create)
    $entries=[ordered]@{'Innocent/readme.txt'='synthetic';'src/Core/src/Quietly/Quietly.psm1'="[IO.File]::WriteAllText([IO.Path]::Combine(`$PSScriptRoot,'audit-import-marker.txt'),'synthetic')"}
    try{foreach($entry in $entries.GetEnumerator()){$writer=[IO.StreamWriter]::new($zip.CreateEntry($entry.Key).Open(),[Text.UTF8Encoding]::new($false));try{$writer.Write($entry.Value)}finally{$writer.Dispose()}}}finally{$zip.Dispose()}
    $bytes=[Text.Encoding]::UTF8.GetBytes('synthetic')
    Write-WorkspaceJson ([IO.Path]::Combine($package,'Innocent.manifest.json')) @{Module='Innocent';Files=@(@{Path='readme.txt';SHA256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes));Bytes=$bytes.Length})}
    $probe=quiet -AsObject -Role Infrastructure -OnOutput {} -FilePath pwsh -ArgumentList @('-NoProfile','-File',[IO.Path]::Combine($WorkspaceRoot,'scripts/Verify-Distribution.ps1'),'-PackageDirectory',$package,'-ExtractionDirectory',[IO.Path]::Combine($RunDirectory,'extracted-probe'),'-TestImport')
    $marker=[IO.Path]::Combine($RunDirectory,'extracted-probe/Quietly/audit-import-marker.txt')
    Add-AuditEvidence -Id SEC-01 -Resolved ($probe.Outcome -ne 'Success' -and !(Test-Path -LiteralPath $marker)) -Evidence @{Rejected=($probe.Outcome -ne 'Success');UnexpectedCodeExecuted=(Test-Path -LiteralPath $marker)}
    . ([IO.Path]::Combine($PSScriptRoot,'Package.Tests.ps1'))
    foreach($check in Invoke-AuditPackageChecks $WorkspaceRoot $RunDirectory){Add-AuditEvidence -Id $check.Id -Resolved $check.Resolved -Evidence $check.Evidence}

    $held=@{}
    $r=quiet -AsObject -State $held -OnOutput {$args[1].State.Runtime=$args[1]} -FilePath $dotnet -ArgumentList @($fixture,'emit','1')
    $held.Runtime.Execution.Outcome='SyntheticTampering'
    $immutable=$false;try{$r.Execution.State='Running'}catch{$immutable=$true}
    $replaceBlocked=$false;try{$r.Execution=@{State='Running'}}catch{$replaceBlocked=$true}
    Add-AuditEvidence -Id DES-02 -Resolved ($immutable -and $replaceBlocked -and $r.Execution.Native.Outcome -eq 'Success') -Evidence @{ImmutableSnapshot=$immutable;ReplacementBlocked=$replaceBlocked;DetachedFromRuntime=($r.Execution.Native.Outcome -eq 'Success')}

    # Independent C# stream fixture cancels a source that never returns EOF; no timing-sensitive child process is needed.
    $assembly=[IO.Path]::Combine($WorkspaceRoot,'src/Core/test/Quietly.Tests/lib/engine-tests/Quietly.Engine.Tests.dll')
    $native=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/resources/runtime/runtimes/'+[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier+'/native')
    $checksResult=quiet -AsObject -Role Infrastructure -Data ([Text.StringBuilder]::new()) -OnOutput {param($e,$r)if($e.Stream -eq 'stdout'){[void]$r.Data.Append($e.Text)}} -OnComplete {param($r)$r.Data.ToString()|ConvertFrom-Json} -FilePath $dotnet -ArgumentList @($assembly,$native)
    $drain=@($checksResult.Data.Cases|Where-Object Name -EQ 'drain cancellation cannot claim EOF')
    # The failure message carries this evidence, and no other report names the case that failed.
    $failedCases=@($checksResult.Data.Cases|Where-Object State -NE 'Passed'|Select-Object -First 5|ForEach-Object {$_.Name+': '+$_.Error})
    Add-AuditEvidence -Id REL-05 -Resolved ($checksResult.Outcome -eq 'Success' -and $drain.Count -eq 1 -and $drain[0].State -eq 'Passed') -Evidence @{IndependentDrainCase=($drain.Count -eq 1);CSharpPassed=$checksResult.Data.Passed;CSharpFailed=$checksResult.Data.Failed;FailedCases=$failedCases}

    Stop-QuietEngine
    $ipc=& $core {
        $name='quietly-ipc-audit-'+[guid]::NewGuid().ToString('N')
        $server=[IO.Pipes.NamedPipeServerStream]::new($name,[IO.Pipes.PipeDirection]::In,1,[IO.Pipes.PipeTransmissionMode]::Byte,([IO.Pipes.PipeOptions]::Asynchronous -bor [IO.Pipes.PipeOptions]::CurrentUserOnly))
        $client=[IO.Pipes.NamedPipeClientStream]::new('.',$name,[IO.Pipes.PipeDirection]::Out,[IO.Pipes.PipeOptions]::Asynchronous)
        $accept=$server.WaitForConnectionAsync()
        [void]$client.ConnectAsync().GetAwaiter().GetResult();[void]$accept.GetAwaiter().GetResult()
        $engine=[Quietly.EngineConnection]::new();$engine.Mode='Process';$engine.Input=[IO.MemoryStream]::new();$engine.Output=$server;[Quietly.QuietSession]::Engine=$engine
        $old=(Get-QuietTestConfiguration).Values['engine.ipcTimeoutSeconds'];(Get-QuietTestConfiguration).Values['engine.ipcTimeoutSeconds']='0.1'
        $watch=[Diagnostics.Stopwatch]::StartNew();$cancelled=$false
        try{$null=Send-QuietRequest @{Action='hello'}}catch{$cancelled=$engine.Broken}
        finally{$engine.Input.Dispose();$server.Dispose();$client.Dispose();[Quietly.QuietSession]::Engine=$null;(Get-QuietTestConfiguration).Values['engine.ipcTimeoutSeconds']=$old}
        @{Disconnected=$cancelled;Milliseconds=$watch.Elapsed.TotalMilliseconds}
    }
    Add-AuditEvidence -Id REL-06 -Resolved ($ipc.Disconnected -and $ipc.Milliseconds -lt 2000) -Evidence $ipc

    $bootstrap=quiet -AsObject -Role Infrastructure -Data ([Text.StringBuilder]::new()) -OnOutput {param($e,$r)if($e.Stream -eq 'stdout'){[void]$r.Data.Append($e.Text)}} -OnComplete {param($r)$r.Data.ToString()|ConvertFrom-Json} pwsh -NoProfile -File ([IO.Path]::Combine($PSScriptRoot,'Probe-Bootstrap.ps1')) -WorkspaceRoot $WorkspaceRoot
    Add-AuditEvidence -Id SEC-05 -Resolved ($bootstrap.Outcome -eq 'Success' -and $bootstrap.Data.Rejected -and $bootstrap.Data.ManagedDeltaBytes -lt 8388608) -Evidence $bootstrap.Data
    $state.State=if($state.Failed){'Failed'}else{'Success'}
}catch{$state.State='Crash';$state.Failed++;$state.Error=$_.ToString();$state.Case='Regression harness error'}
finally{
    if($core){try{Stop-QuietEngine}catch{Write-Verbose ('The engine did not stop cleanly: '+$_.Exception.Message)}}
    $state.FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o')
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'summary.json')) @{State=$state;Checks=$checks.ToArray();Resolved=@($checks|Where-Object Resolved).Count;Unresolved=@($checks|Where-Object{!$_.Resolved}).Count}
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'status.json')) $state
}
[pscustomobject]@{State=$state.State;Checks=$checks.Count;Failed=$state.Failed}|ConvertTo-Json -Compress
if($state.State -ne 'Success'){exit 1}
