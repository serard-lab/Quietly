#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietRecallTests {
    <#
    .SYNOPSIS
    Runs independent Recall regressions and records performance without claiming release qualification.
    .PARAMETER WorkspaceRoot
    Quietly source root.
    .PARAMETER RunDirectory
    Shared monitored report directory.
    .PARAMETER OnProgress
    Existing visible monitor callback.
    #>
    [CmdletBinding()]param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$RunDirectory,[scriptblock]$OnProgress)
    $fixture=[IO.Path]::Combine($PSScriptRoot,'lib/fixture/Quietly.Fixture.dll')
    $engineTests=[IO.Path]::Combine($PSScriptRoot,'lib/engine-tests/Quietly.Engine.Tests.dll')
    $cases=[ordered]@{};$metrics=[Collections.Generic.List[object]]::new()
    $cases['Recall compiled unit properties and malformed archive fuzz']={
        $r=quiet -AsObject -Role Infrastructure -Data ([Text.StringBuilder]::new()) -OnOutput {param($e,$r) if($e.Stream -eq 'stdout'){[void]$r.Data.Append($e.Text)}} -OnComplete {param($r) $r.Data.ToString()|ConvertFrom-Json} dotnet $engineTests --recall-only
        Assert-QuietEqual $r.Outcome Success (($r.Data|ConvertTo-Json -Depth 8 -Compress))
        Assert-QuietEqual $r.Data.Failed 0
        Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'recall-csharp.json')) $r.Data
    }
    $cases['Recall rejects invalid capture options before native execution']={
        foreach($options in @(@('-Recall'),@('-AsObject','-RecallMaxBytes','1KiB'),@('-Recall','-AsObject','-RecallMaxBytes','0'),@('-Recall','-AsObject','-RecallMaxBytes','All','-RecallPolicy','Tail'))){
            $rejected=$false
            try{$null=quiet @options -OnOutput {} dotnet $fixture emit 1}catch{$rejected=$true}
            Assert-QuietEqual $rejected $true
        }
    }
    $cases['Recall generated PowerShell bindings preserve byte counts and reject malformed sizes seed 11606']={
        $random=[Random]::new(11606)
        foreach($iteration in 1..50){
            $size=$random.Next(1,200);$bytes=[byte[]]::new($size);$random.NextBytes($bytes)
            $collector=[Quietly.RecallCollector]::new([Quietly.RecallOptions]::new('All','Head'))
            $collector.Append('stdout',$bytes)
            $settings=[Quietly.RecallAnalysisSettings]::new('Bytes','Bytes',[NullString]::Value,1024)
            $capture=$collector.Snapshot($true,$settings)
            $a=Invoke-QuietRecall $capture -Data @{Count=0L} -OnOutput {param($e,$r)$r.Data.Count+=$e.ByteCount}
            Assert-QuietEqual $a.Data.Count $size
            $bad=([string]$size)+'KiB-invalid-'+$iteration
            $rejected=$false;try{$null=quiet -AsObject -Recall -RecallMaxBytes $bad -OnOutput {} dotnet $fixture emit 1}catch{$rejected=$true}
            Assert-QuietEqual $rejected $true
        }
    }
    $cases['Recall captures mixed streams and reanalyzes without a new native request in both hosts']={
        $oldMode=(Get-QuietTestConfiguration).Values['engine.hosting']
        try{
            foreach($mode in @('InProcess','Process')){
                Stop-QuietEngine;(Get-QuietTestConfiguration).Values['engine.hosting']=$mode
                $r=quiet -AsObject -Recall -RecallMaxBytes All -StdOutEncoding Bytes -StdErrEncoding Bytes -OnOutput {} dotnet $fixture mixed 92161 11000
                Assert-QuietEqual $r.Outcome Success
                Assert-QuietEqual $r.Recall.ReceivedBytes 103161
                Assert-QuietEqual $r.Recall.CaptureComplete $true
                $before=Get-QuietEngine
                foreach($iteration in 1..2){
                    $a=Invoke-QuietRecall $r -Data @{stdout=0L;stderr=0L} -OnOutput {param($e,$r) $r.Data[$e.Stream]+=$e.ByteCount}
                    Assert-QuietEqual $a.Data.stdout 92161;Assert-QuietEqual $a.Data.stderr 11000
                    Assert-QuietEqual $a.Completeness.Analysis $true
                    $null=Out-QuietResult $a
                }
                $after=Get-QuietEngine
                Assert-QuietEqual $after.Requests $before.Requests 'Offline analysis and delivery must not contact the engine'
                Assert-QuietEqual $r.Data $null
                $ref=New-QuietRecallReference $r -Stream stderr -Offset 2 -ByteCount 7
                $events=Get-QuietRecall $r -Reference $ref
                Assert-QuietEqual (($events|ForEach-Object {$_.ByteCount}|Measure-Object -Sum).Sum) 7
            }
        }finally{Stop-QuietEngine;(Get-QuietTestConfiguration).Values['engine.hosting']=$oldMode}
    }
    $cases['Recall survives callback failures and preserves invalid UTF8 for byte reanalysis']={
        $r=quiet -AsObject -Recall -OnOutput {throw 'independent parser defect'} dotnet $fixture emit 18000
        Assert-QuietEqual $r.Outcome Failed;Assert-QuietEqual $r.Recall.RetainedBytes 18000
        $a=Invoke-QuietRecall $r -StdOutEncoding Bytes -Data @{Count=0L} -OnOutput {param($e,$r) $r.Data.Count+=$e.ByteCount}
        Assert-QuietEqual $a.Data.Count 18000
        $bad=quiet -AsObject -Recall -OnOutput {} dotnet $fixture invalid
        Assert-QuietEqual $bad.Outcome Failed
        $fixed=Invoke-QuietRecall $bad -StdOutEncoding Bytes -Data @{Count=0L} -OnOutput {param($e,$r) $r.Data.Count+=$e.ByteCount}
        Assert-QuietEqual $fixed.Data.Count 1
    }
    $cases['Recall policies expose gaps and partial analysis never claims completeness']={
        foreach($policy in @('Head','Tail','HeadAndTail')){
            $r=quiet -AsObject -Recall -RecallMaxBytes 9 -RecallPolicy $policy -StdOutEncoding Bytes -OnOutput {} dotnet $fixture emit 100
            Assert-QuietEqual $r.Recall.RetainedBytes 9
            Assert-QuietEqual $r.Recall.OmittedBytes 91
            $rejected=$false;try{$null=Invoke-QuietRecall $r -OnOutput {}}catch{$rejected=$true}
            Assert-QuietEqual $rejected $true
            $a=Invoke-QuietRecall $r -AllowPartial -OnOutput {} -OnComplete {param($r) 99}
            Assert-QuietEqual $a.Data 99;Assert-QuietEqual $a.Completeness.Analysis $false
        }
    }
    $cases['Recall completion framing and native controls remain distinct']={
        $checkRuntime={
            param($e,$r)
            if ($r.IsRecall -isnot [bool] -or $r.IsRecall -ne $r.Data.Expected -or $r.PSObject.Properties['IsRecall'].IsSettable) {
                throw 'IsRecallCallbackContractChanged'
            }
            try { $r.IsRecall = !$r.IsRecall } catch { $r.Data.WriteRejected = $true }
            $r.Data.Records.Add($e.Text)
        }
        $live=@{Expected=$false;WriteRejected=$false;Records=[Collections.Generic.List[string]]::new()}
        $r=quiet -AsObject -Recall -RecordDelimiter ([string][char]0) -Data $live -OnOutput $checkRuntime dotnet $fixture unicode
        Assert-QuietEqual $r.Outcome Success
        Assert-QuietEqual $live.WriteRejected $true
        Assert-QuietEqual ($live.Records -join '|') 'é漢🙂|fin'
        $offline=@{Expected=$true;WriteRejected=$false;Records=[Collections.Generic.List[string]]::new()}
        $a=Invoke-QuietRecall $r -Data $offline -OnOutput $checkRuntime -OnComplete {param($r) $r.IsRecall}
        Assert-QuietEqual $a.Outcome Success
        Assert-QuietEqual $a.Data $true
        Assert-QuietEqual $offline.WriteRejected $true
        Assert-QuietEqual ($offline.Records -join '|') 'é漢🙂|fin'
        $blocked=Invoke-QuietRecall $r -OnOutput {param($e,$r) $r.WriteText('must not execute')}
        Assert-QuietEqual $blocked.Outcome Failed
        $blockedExit=Invoke-QuietRecall $r -OnOutput {param($e,$r) $r.Exit(0)}
        Assert-QuietEqual $blockedExit.Outcome Failed
        Assert-QuietEqual ($blockedExit.Error[0].Message -match 'ProcessControlUnavailableDuringRecall') $true
        $nested=Invoke-QuietRecall $r -OnOutput {$null=quiet -AsObject -OnOutput {} dotnet --version}
        Assert-QuietEqual $nested.Outcome Failed
        $ignored=Invoke-QuietRecall $r -StdOutEncoding Bytes -RecordDelimiter $null -OnOutput {param($e,$r) $r.MarkIgnored()}
        Assert-QuietEqual ($ignored.Cursor.DeclaredIgnoredSequences.Count -gt 0) $true
    }
    $cases['Recall native failure empty timeout and cancellation retain their actual source status']={
        $r=quiet -AsObject -Recall -OnOutput {} dotnet $fixture fail
        Assert-QuietEqual $r.Outcome Failed;Assert-QuietEqual $r.Recall.RetainedBytes 17
        $replayed=Invoke-QuietRecall $r -OnOutput {}
        Assert-QuietEqual $replayed.ExitCode 7
        Assert-QuietEqual $replayed.RequestedExitCode $null
        $empty=quiet -AsObject -Recall -OnOutput {} dotnet $fixture emit 0
        Assert-QuietEqual $empty.Recall.Events.Count 0;Assert-QuietEqual $empty.Recall.CaptureComplete $true
        $timeout=quiet -AsObject -Recall -TimeoutSeconds 0.2 -OnOutput {} dotnet $fixture hang
        Assert-QuietEqual $timeout.Outcome Timeout
        Assert-QuietEqual $timeout.Recall.SourceComplete $false
        $cancel=quiet -AsObject -Recall -Interaction {param($r)$r.Cancel()} -OnOutput {} dotnet $fixture hang
        Assert-QuietEqual $cancel.Outcome Cancelled;Assert-QuietEqual $cancel.Recall.SourceComplete $false
    }
    $cases['PTY Recall retains merged terminal source status']={
        $pty=quiet -AsObject -Recall -Transport Pty -Data @{Terminal=0} -OnOutput {
            param($e,$r)
            if($e.Stream -ceq 'terminal'){$r.Data.Terminal++}
        } -OnStdOut {throw 'TerminalRoutedToStdOut'} -OnStdErr {throw 'TerminalRoutedToStdErr'} dotnet $fixture terminal
        Assert-QuietEqual $pty.Outcome Success
        Assert-QuietEqual ($pty.Data.Terminal -gt 0) $true
        Assert-QuietEqual @($pty.Recall.Events|Where-Object Stream -NE terminal).Count 0
    }
    $cases['PTY direct PowerShell prompt selects User mode and enables the dashboard']={
        $module=(Get-Module Quietly).Path
        $manifest=[IO.Path]::ChangeExtension($module,'.psd1')
        $manifestLiteral="'"+[Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($manifest)+"'"
        $command='Import-Module '+$manifestLiteral+' -ErrorAction Stop; '+
            '$probe=quiet -AsObject -OnComplete {param($r) $r.Mode+"|"+($null -ne $r.Ui)} dotnet --version; '+
            '[Console]::WriteLine("quiet-prompt="+$probe.Data); exit'
        $pty=quiet -AsObject -Transport Pty -TimeoutSeconds 20 -Data ([Text.StringBuilder]::new()) -Interaction {
            param($r)
            $r.WriteText($command+"`r")
        } -OnOutput {param($e,$r) [void]$r.Data.Append($e.Text)} -FilePath ([Environment]::ProcessPath) -ArgumentList @('-NoProfile','-NoLogo')
        Assert-QuietEqual $pty.Outcome Success
        Assert-QuietEqual ($pty.Data.ToString() -cmatch 'quiet-prompt=User\|True') $true
    }
    $cases['Recall export import comparison fixture and reducer are independent offline tools']={
        $r=quiet -AsObject -Recall -StdOutEncoding Bytes -OnOutput {} dotnet $fixture emit 30
        $path=[IO.Path]::Combine($RunDirectory,'roundtrip.qrecall');Export-QuietRecall $r $path
        $imported=Import-QuietRecall $path -MaxBytes 30
        Assert-QuietEqual $imported.CaptureId $r.Recall.CaptureId
        $comparison=Compare-QuietRecallAnalysis $imported -First @{OnOutput={param($e,$r) $r.Data.Count+=$e.ByteCount}} -Second @{OnOutput={param($e,$r) $r.Data.Count+=$e.ByteCount}} -DataFactory {@{Count=0L}}
        Assert-QuietEqual $comparison.Equal $true
        $different=Compare-QuietRecallAnalysis $imported -First @{OnComplete={1}} -Second @{OnComplete={2}}
        Assert-QuietEqual $different.Equal $false
        $destination=Export-QuietRecallFixture $r ([IO.Path]::Combine($RunDirectory,'fixture'))
        $rejected=$false;try{& ([IO.Path]::Combine($destination,'Regression.Tests.ps1'))}catch{$rejected=$true};Assert-QuietEqual $rejected $true
        $reduced=Reduce-QuietRecall $imported -FailurePredicate {param($c) $c.RetainedBytes -gt 0} -MaxAttempts 8
        Assert-QuietEqual ($reduced.Capture.RetainedBytes -gt 0) $true
        Assert-QuietEqual $reduced.ProvenMinimal $false
    }
    $cases['Recall performance reports capture and reanalysis separately']={
        foreach($variant in @('Disabled','Bounded','All')){
            foreach($iteration in 1..3){
                $options=@();if($variant -ne 'Disabled'){$options=@('-Recall','-RecallMaxBytes',$(if($variant -eq 'All'){'All'}else{'64KiB'}))}
                $watch=[Diagnostics.Stopwatch]::StartNew()
                $r=quiet -AsObject @options -StdOutEncoding Bytes -OnOutput {} dotnet $fixture emit 1048576
                Assert-QuietEqual $r.Outcome Success
                $metrics.Add(@{Variant=$variant;Iteration=$iteration;ElapsedMs=$watch.Elapsed.TotalMilliseconds;Allocation=$r.Measurement.Allocation;Received=1048576;Retained=$(if($variant -eq 'Disabled'){0}else{$r.Recall.RetainedBytes});DeliveryBytes=$null})
                if($variant -eq 'All'){
                    $a=Invoke-QuietRecall $r -OnOutput {}
                    $metrics.Add(@{Variant='Reanalysis';Iteration=$iteration;ElapsedMs=$a.Execution.ElapsedMs;Allocation=$a.Measurement.Allocation;Received=0;Retained=$r.Recall.RetainedBytes;DeliveryBytes=$null})
                }
            }
        }
        Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'recall-performance.json')) $metrics.ToArray()
        $rtk=Invoke-QuietRecallRtkComparison -RunDirectory $RunDirectory
        Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'recall-rtk.json')) $rtk
    }
    $cases['SaveRecall persists all disk bytes independently of bounded memory and replays by id']={
        $root=[IO.Path]::Combine($RunDirectory,'durable-store')
        $saved=quiet -AsObject -SaveRecall -Recall -RecallMaxBytes 1024 -RecallName 'build-é' -RecallRoot $root -StdOutEncoding Bytes -StdErrEncoding Bytes -OnOutput {} dotnet $fixture mixed 16384 2048
        Assert-QuietEqual $saved.Outcome Success
        Assert-QuietEqual $saved.Recall.IsSaved $true
        Assert-QuietEqual $saved.Recall.RetainedBytes 18432
        Assert-QuietEqual $saved.Recall.MemoryCapture.RetainedBytes 1024
        Assert-QuietEqual $saved.Recall.CaptureId $saved.Recall.RecallId
        $id=$saved.Recall.RecallId
        $listed=@(Get-QuietSavedRecall -RecallRoot $root -RecallName 'build-*')
        Assert-QuietEqual $listed.Count 1;Assert-QuietEqual $listed[0].RecallId $id
        $before=Get-QuietEngine
        $analysis=quiet -AsObject -RecallId $id -RecallRoot $root -Data @{N=0L;Argv=$null} -OnStdOut {
            param($e,$r)
            if (!$r.IsRecall) { throw 'RecallIdRuntimeFlagMissing' }
            $r.Data.N+=$e.ByteCount
            $r.Data.Argv=$r.ArgvString
        } -OnStdErr {param($e,$r)$r.Data.N+=$e.ByteCount} -OnComplete {
            param($r)
            if($r.Data.Argv -cne $r.ArgvString){throw 'ReplayCommandChanged'}
            @{Bytes=$r.Data.N;Argv=$r.ArgvString;Mode=$r.Mode}
        } -Projection {param($data,$budget)@{Final=$data.Bytes}}
        Assert-QuietEqual $analysis.Data.Bytes 18432
        Assert-QuietEqual $analysis.Data.Mode Script
        Assert-QuietEqual $analysis.Data.Argv $saved.Recall.ArgvString
        Assert-QuietEqual $saved.Recall.MemoryCapture.ArgvString $saved.Recall.ArgvString
        Assert-QuietEqual ($saved.Recall.ArgvString -cmatch '^dotnet .* mixed 16384 2048$') $true
        $delivery=Out-QuietResult $analysis|ConvertFrom-Json
        Assert-QuietEqual $delivery.Data.Final 18432
        $after=Get-QuietEngine;Assert-QuietEqual $after.Requests $before.Requests
        $rejected=$false;try{$null=quiet -AsObject -RecallId $id -RecallRoot $root -OnOutput {} dotnet $fixture emit 1}catch{$rejected=$true};Assert-QuietEqual $rejected $true
        $manifest=[IO.File]::ReadAllTextAsync([IO.Path]::Combine($saved.Recall.StoragePath,'manifest.json')).GetAwaiter().GetResult()
        Assert-QuietEqual $manifest.Contains('FilePath') $false
        $worker=[IO.Path]::Combine($RunDirectory,'restart-recall.ps1')
        $code=@'
<#
.SYNOPSIS
Reanalyzes a saved identity in a fresh process without executable metadata.
.PARAMETER ModulePath
Selected Core manifest.
.PARAMETER Root
Durable test store.
.PARAMETER Id
Saved identity.
#>
param([string]$ModulePath,[string]$Root,[string]$Id)
$ErrorActionPreference='Stop'
Import-Module $ModulePath
$r=quiet -AsObject -RecallId $Id -RecallRoot $Root -Data @{N=0L} -OnOutput {param($e,$r)$r.Data.N+=$e.ByteCount} -OnComplete {param($r)$r.Data.N+7}
if($r.Outcome -ne 'Success' -or $null -ne $r.Execution.Native){throw 'RestartReplayFailed'}
$r.Data|ConvertTo-Json -Compress
'@
        [void][IO.File]::WriteAllTextAsync($worker,$code.Replace("`r`n","`n")+"`n",[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
        $module=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/Quietly.psd1')
        $r=quiet -AsObject -Role Infrastructure -Data ([Text.StringBuilder]::new()) -OnOutput {param($e,$r)if($e.Stream -eq 'stdout'){[void]$r.Data.Append($e.Text)}} -OnComplete {param($r)$r.Data.ToString()|ConvertFrom-Json} pwsh -NoProfile -File $worker -ModulePath $module -Root $root -Id $id
        Assert-QuietEqual $r.Outcome Success;Assert-QuietEqual $r.Data 18439
    }
    $cases['SaveRecall host crash recovers complete records in a fresh session']={
        $root=[IO.Path]::Combine($RunDirectory,'crash-store');$worker=[IO.Path]::Combine($RunDirectory,'crash-recall.ps1')
        $code=@'
<#
.SYNOPSIS
Exits the recording host deliberately after a complete journal append.
.PARAMETER ModulePath
Selected Core manifest.
.PARAMETER Root
Owned crash-test store.
.PARAMETER Fixture
Independent finite native producer.
#>
param([string]$ModulePath,[string]$Root,[string]$Fixture)
Import-Module $ModulePath
$null=quiet -AsObject -SaveRecall -RecallName crash -RecallRoot $Root -StdOutEncoding Bytes -OnOutput {[Environment]::Exit(83)} dotnet $Fixture emit 32768
throw 'CrashCallbackNotExecuted'
'@
        [void][IO.File]::WriteAllTextAsync($worker,$code.Replace("`r`n","`n")+"`n",[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
        $module=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/Quietly.psd1')
        $crash=quiet -AsObject -Role Infrastructure -TimeoutSeconds 20 -OnOutput {} pwsh -NoProfile -File $worker -ModulePath $module -Root $root -Fixture $fixture
        Assert-QuietEqual $crash.Outcome Failed
        Assert-QuietEqual $crash.Execution.Native.ExitCode 83
        $entries=@(Get-QuietSavedRecall -RecallRoot $root -RecallName crash)
        Assert-QuietEqual $entries.Count 1;Assert-QuietEqual $entries[0].State Interrupted
        $replay=quiet -AsObject -RecallId $entries[0].RecallId -RecallRoot $root -Data @{N=0L} -OnOutput {param($e,$r)$r.Data.N+=$e.ByteCount}
        Assert-QuietEqual ($replay.Data.N -gt 0 -and $replay.Data.N -le 32768) $true
        Assert-QuietEqual $replay.Recall.Recovered $true
        Assert-QuietEqual $replay.Completeness.Source $false
    }
    $cases['durable transport ZIP compression reports measurements and imports by stable id']={
        $root=[IO.Path]::Combine($RunDirectory,'zip-store')
        $r=quiet -AsObject -SaveRecall -RecallRoot $root -RecallName zipped -Zip -Compress 9 -StdOutEncoding Bytes -OnOutput {} dotnet $fixture emit 65536
        Assert-QuietEqual $r.Outcome Success
        Assert-QuietEqual $r.Recall.Transport.CompressionLevel 9
        Assert-QuietEqual ($r.Recall.Transport.Ratio -gt 0 -and $r.Recall.Transport.Ratio -lt 1) $true
        $importRoot=[IO.Path]::Combine($RunDirectory,'zip-imports')
        $imported=Import-QuietRecall $r.Recall.Transport.Path -MaxBytes All -RecallRoot $importRoot
        Assert-QuietEqual $imported.RecallId $r.Recall.RecallId
        $analysis=Invoke-QuietRecall -RecallId $imported.RecallId -RecallRoot $importRoot -Data @{N=0L;Argv=$null} -OnStdOut {
            param($e,$r)
            $r.Data.N+=$e.ByteCount
            $r.Data.Argv=$r.ArgvString
        }
        Assert-QuietEqual $analysis.Data.N 65536
        Assert-QuietEqual $analysis.Data.Argv $r.Recall.ArgvString
        $copy=Export-QuietRecall $r -Path ([IO.Path]::Combine($RunDirectory,'transport-copy.zip')) -Zip -Compress 0 -PassThru
        Assert-QuietEqual $copy.CompressionLevel 0
        $duplicate=quiet -AsObject -SaveRecall -RecallRoot $root -RecallName zipped -OnOutput {} dotnet $fixture emit 1
        Assert-QuietEqual (@(Get-QuietSavedRecall -RecallRoot $root -RecallName zipped).Count) 2
        Assert-QuietEqual ($duplicate.Recall.RecallId -ne $r.Recall.RecallId) $true
    }
    $cases['disk failure remains visible while the finite native source is fully drained']={
        $r=quiet -AsObject -SaveRecall -RecallRoot ([IO.Path]::Combine($RunDirectory,'failed-store')) -ReadBlockBytes 1024 -StdOutEncoding Bytes -Data @{N=0L;Calls=0} -OnOutput {
            param($e,$r)
            $r.Data.N+=$e.ByteCount
            if($r.Data.N -eq $e.ByteCount){[void]$r.RecallWriter.DisposeAsync().GetAwaiter().GetResult()}
        } -OnComplete {param($r)$r.Data.Calls++} dotnet $fixture emit 32768
        Assert-QuietEqual $r.Outcome Failed
        Assert-QuietEqual $r.Execution.Native.ExitCode 0
        Assert-QuietEqual $r.Data.N 32768;Assert-QuietEqual $r.Data.Calls 1
        Assert-QuietEqual $r.Recall.State Failed
        Assert-QuietEqual ($r.Recall.RecallId.Length -eq 32) $true
    }
    $passed=0;$failed=0;$ttyExcluded=0;$results=[Collections.Generic.List[object]]::new()
    foreach($case in $cases.GetEnumerator()){
        if($env:QUIETLY_TEST_SKIP_TTY -ceq '1' -and $case.Key -clike 'PTY *'){$ttyExcluded++;continue}
        $errorText=$null
        try{& $case.Value;$passed++;$state='Passed'}catch{$failed++;$state='Failed';$errorText=$_.ToString()+"`n"+$_.ScriptStackTrace}
        $results.Add(@{Name=$case.Key;State=$state;Error=$errorText})
        if($OnProgress){& $OnProgress $case.Key $state $passed $failed}
    }
    [pscustomobject]@{Project='Quietly';Passed=$passed;Failed=$failed;TtyExcluded=$ttyExcluded;Cases=$results.ToArray();Performance=$metrics.ToArray()}
}
