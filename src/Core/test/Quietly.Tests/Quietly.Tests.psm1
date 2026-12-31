#requires -Version 7.7
Set-StrictMode -Version Latest

function Get-QuietTestSourceWorkspace {
    <#
    .SYNOPSIS
    Resolves workspace helpers only for the actual grouped source test module.
    .PARAMETER ModuleRoot
    Physical directory of the test module, including source-free package locations.
    #>
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ModuleRoot)
    $module=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($ModuleRoot))
    $workspace=[IO.Path]::GetFullPath('../../../..',$module)
    $expected=[IO.Path]::GetFullPath([IO.Path]::Combine($workspace,'src/Core/test/Quietly.Tests'))
    $comparison=if($IsWindows){[StringComparison]::OrdinalIgnoreCase}else{[StringComparison]::Ordinal}
    if(![string]::Equals($module,$expected,$comparison)){return $null}
    if(Test-Path -LiteralPath ([IO.Path]::Combine($workspace,'scripts/lib/Common.psm1')) -PathType Leaf){return $workspace}
    return $null
}
$sourceWorkspace=Get-QuietTestSourceWorkspace -ModuleRoot $PSScriptRoot
if($sourceWorkspace){Import-Module ([IO.Path]::Combine($sourceWorkspace,'scripts/lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop}
. ([IO.Path]::Combine($PSScriptRoot,'Script.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Configuration.TestSupport.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Recall.Large.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Recall.Rtk.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Recall.Tools.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Recall.Tests.ps1'))
if($sourceWorkspace){
    Import-Module ([IO.Path]::Combine($sourceWorkspace,'scripts/lib/TestCaseMetadata.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($sourceWorkspace,'scripts/lib/TestCaseScheduling.psm1')) -DisableNameChecking -ErrorAction Stop
}
. ([IO.Path]::Combine($PSScriptRoot,'ReadyToRun.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Emit.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Framing.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'LogFile.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Redaction.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'HandlerOptions.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'OutputHandlers.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'RedactionHosts.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Performance.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Import.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Status.Aggregation.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Status.Controlled.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'SecondPass.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Control.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Timer.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'Watch.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'CoreMigration.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'ConfigurationDelivery.Tests.ps1'))
. ([IO.Path]::Combine($PSScriptRoot,'AgentInstructions.Tests.ps1'))
function Assert-QuietEqual {
    <#
.SYNOPSIS
Asserts an independently known expected value with an actionable failure.
    .PARAMETER Actual
    Observed value.
    .PARAMETER Expected
    Independent expectation.
    .PARAMETER Because
    Invariant being checked.
    #>
    param([AllowNull()]$Actual,[AllowNull()]$Expected,[string]$Because='Values must match')
    if($Actual -cne $Expected){throw "$Because : expected <$Expected>, observed <$Actual>"}
}
function Invoke-QuietConformance {
    <#
.SYNOPSIS
Checks the shared envelope invariants without serializing business values.
    .PARAMETER Result
    Result returned by a candidate handler.
    #>
    [CmdletBinding()]param([Parameter(Mandatory)]$Result)
    Assert-QuietEqual $Result.PSObject.TypeNames[0] 'Quietly.Result'
    Assert-QuietEqual $Result.Execution.State 'Finalized'
    Assert-QuietEqual $Result.Measurement.OutputBytes $null 'AsObject must not invent a serialized size'
    Assert-QuietEqual $Result.Deliveries.Count 0 'AsObject must not serialize a delivery'
    foreach($source in $Result.Internal.Sources.Values){if($source.Contains('Capture') -or $source.Contains('Stdout') -or $source.Contains('Stderr')){throw 'Raw native output retained in source metadata'}}
}
function Invoke-QuietCoreTests {
    <#
.SYNOPSIS
Executes independent native byte and object invariants in a companion module.
    .PARAMETER OnProgress
    Callback receiving name, state, passed and failed counters.
    .PARAMETER WorkspaceRoot
    Workspace containing the engine and independent fixture.
    .PARAMETER RunDirectory
    Existing shared report directory, including mandatory controlled fixture evidence.
    #>
    [CmdletBinding()]param([Parameter(Mandatory)][string]$WorkspaceRoot,[scriptblock]$OnProgress,[string]$RunDirectory)
    if(!$RunDirectory){
        Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/ReportPaths.psm1')) -DisableNameChecking -ErrorAction Stop
        $RunDirectory=[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'integration'),[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($RunDirectory)
    }
    $integration=[Collections.Generic.List[object]]::new()
    $fixture=[IO.Path]::Combine($PSScriptRoot,'lib/fixture/Quietly.Fixture.dll')
    if(!(Test-Path -LiteralPath $fixture)){throw 'Build the independent C# fixture first.'}
    $dotnet=(Get-Command dotnet -CommandType Application|Select-Object -First 1).Source
    $performance=[Collections.Generic.List[object]]::new()
    $galleryEvidence=[Collections.Generic.List[object]]::new()
    $testScope=@{TtyExcluded=0}
    $cases=[ordered]@{}

    $cases['native Emit listeners preserve Unicode order and bounded JSON/YAML deliveries']={Test-QuietEmitListeners -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory}
    $cases['HandlerArguments preserve caller values across handlers, callbacks and listeners']={Test-QuietHandlerArguments -Fixture $fixture -Dotnet $dotnet}
    $cases['records keep the same lines for LF, CRLF and mixed endings and framing options refuse anything else']={Test-QuietRecordFraming -Fixture $fixture -Dotnet $dotnet}
    $cases['a log file keeps the bytes a tool wrote for every framing, appends, and refuses a destination it cannot use']={Test-QuietLogFile -Fixture $fixture -Dotnet $dotnet -RunDirectory $RunDirectory}
    $cases['a redacted value reaches no callback, log, diagnostic, delivery or nested call, whatever cuts or frames the output']={Test-QuietRedaction -Fixture $fixture -Dotnet $dotnet -RunDirectory $RunDirectory}
    $cases['a handler-served call applies, hands on or leaves to its handler each option of its caller, and captures nothing']={Test-QuietHandlerOptions -Fixture $fixture -Dotnet $dotnet -RunDirectory $RunDirectory}
    $cases['output handlers rewrite each record of their binary before the redaction, the log, the capture, the callbacks and the call of a handler read it']={Test-QuietOutputHandlers -Fixture $fixture -Dotnet $dotnet -RunDirectory $RunDirectory}
    $cases['a redacted value reaches no callback, diagnostic, delivery or telemetry database in either engine host']={Test-QuietRedactionHosts -Fixture $fixture -Dotnet $dotnet -RunDirectory $RunDirectory}
    $cases['PTY hands a redacted value to no record, log or command line']={Test-QuietRedactionTerminal -Fixture $fixture -Dotnet $dotnet -RunDirectory $RunDirectory}
    $cases['Timer streams independent native results with bounded delivery and cancellation']={Test-QuietTimer -Fixture $fixture -Dotnet $dotnet}
    $cases['Watch runs a native command again when a watched file changes and tells what changed']={Test-QuietWatch -Fixture $fixture -Dotnet $dotnet -RunDirectory $RunDirectory}

    $cases['configuration and unique tokenized deliveries preserve their contracts']={
        $configuration=Invoke-QuietConfigurationDeliveryTests -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory
        if($configuration.Failed){throw ($configuration.Cases|Where-Object State -EQ Failed|ConvertTo-Json -Depth 8 -Compress)}
    }
    $cases['reusable scripts, factories and literal property regressions']={
        $scriptTests=Invoke-QuietScriptTests -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory
        if($scriptTests.Failed){throw ($scriptTests.Cases|Where-Object State -EQ Failed|ConvertTo-Json -Depth 8 -Compress)}
    }
    $cases['Recall capture and offline analysis regressions']={
        $recall=Invoke-QuietRecallTests -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory
        $testScope.TtyExcluded+=$recall.TtyExcluded
        if($recall.Failed){throw ($recall.Cases|Where-Object State -EQ Failed|ConvertTo-Json -Depth 12 -Compress)}
    }
    $cases['protocol configuration preserves bounds using host .NET APIs']={
        $performance.Add((& (Get-Module Quietly) {
            param($tests,$workspace)
            . $tests
            Test-QuietProtocolSpecification -WorkspaceRoot $workspace
        } ([IO.Path]::Combine($PSScriptRoot,'ProtocolSpecification.Tests.ps1')) $WorkspaceRoot))
    }
    $cases['direct status callbacks preserve generated Unicode record digests']={$performance.Add((Test-QuietStatusAggregation))}
    $cases['fresh sessions measure inert Core import against a paired baseline']={
        $performance.Add((Invoke-QuietImportIntegration -WorkspaceRoot $WorkspaceRoot))
        $performance.Add((Invoke-QuietStartupIntegration -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory))
    }

    $cases['import diagnostics retain independent first-use controls']={$performance.Add((Invoke-QuietImportDiagnostics -WorkspaceRoot $WorkspaceRoot))}
    $cases['owned complex repositories use only Core callbacks and exact state oracles']={$integration.Add((Invoke-QuietControlledStatusIntegration -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory))}

    $cases['Core migration preserves metadata and compares local helper costs']={foreach($sample in Measure-QuietCoreMigration -Dotnet $dotnet){$performance.Add($sample)}}
    $cases['typed controls preserve duplex bytes and request rejection in both hosts']={Test-QuietTypedControls -Fixture $fixture -Dotnet $dotnet}
    $cases['typed controls measure local JSON avoidance with identical stdin']={foreach($sample in Measure-QuietTypedControls -Fixture $fixture -Dotnet $dotnet){$performance.Add($sample)}}
    $cases['compiled text framing and gain reports preserve their contracts']={foreach($sample in Invoke-QuietSecondPassChecks -WorkspaceRoot $WorkspaceRoot){$performance.Add($sample)}}

    $cases['managed target follows the actual CLR including preview and future hosts']={
        $core=Get-Module Quietly
        & $core {
            # A build that lists a ReadyToRun slot for this host, as CI builds do, selects lib/engine/<rid>; a platform
            # without a slot always gets the portable lib/engine.
            $rid=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
            $manifestPath=[IO.Path]::Combine($script:QuietRoot,'lib/engine/build-manifest.json')
            $slots=if([IO.File]::Exists($manifestPath)){@((Get-Content -LiteralPath $manifestPath -Raw -Encoding utf8|ConvertFrom-Json).PSObject.Properties['ReadyToRunTargets']?.Value)}else{@()}
            $expected=if($rid -cin $slots){'lib/engine/'+$rid}else{'lib/engine'}
            foreach($major in @(11,12)){
                $target=Resolve-QuietManagedTarget -RuntimeMajor $major
                if($target.Framework -cne 'net11.0' -or $target.Directory -cne $expected){throw ('ManagedRuntimeSelectionMismatch: '+$target.Directory+' instead of '+$expected)}
                $portable=Resolve-QuietManagedTarget -RuntimeMajor $major -RuntimeIdentifier 'linux-unslotted'
                if($portable.Framework -cne 'net11.0' -or $portable.Directory -cne 'lib/engine'){throw 'ManagedRuntimeSelectionMismatch'}
            }
            foreach($major in @(9,10)){
                $refusal=$null;try{$null=Resolve-QuietManagedTarget -RuntimeMajor $major}catch{$refusal=$_.Exception.Message}
                if($refusal -cne 'ManagedEngineRequiresNet11OrLater'){throw ('IncompatibleHostAccepted: CLR '+$major)}
            }
        }
        $identity=Get-QuietEngine
        if($identity.Mode -eq 'InProcess'){
            Assert-QuietEqual $identity.Engine.TargetFramework '.NETCoreApp,Version=v11.0'
            Assert-QuietEqual $identity.Engine.ProcessId $PID
        }
    }
    $cases['ReadyToRun routes each RID and CLR to its precompiled slot or the portable fallback']={Test-QuietReadyToRunRouting -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory}
    $cases['native mutation refuses a mismatched guest before invoking a compiler']={
        $directory=[IO.Path]::Combine($RunDirectory,'native-mutation-guest-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($directory)
        $actual=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        $wrong=if($actual -ceq 'linux-arm64'){'linux-x64'}else{'linux-arm64'}
        $script=[IO.Path]::Combine($WorkspaceRoot,'src/Core/test/Quietly.Tests/native-tests/Invoke-PtyMutation.ps1')
        Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
        $r=Invoke-CiProcess -FilePath pwsh -ArgumentList @('-NoProfile','-File',$script,'-WorkspaceRoot',$WorkspaceRoot,'-RunDirectory',$directory,'-CompilerPath','missing-compiler-must-not-run','-ExpectedRuntimeIdentifier',$wrong,'-Worker') -TimeoutSeconds 60 -OnOutput {param($e,$s)}
        Assert-QuietEqual $r.Outcome Failed
        $summary=Get-Content ([IO.Path]::Combine($directory,'summary.json')) -Raw -Encoding utf8|ConvertFrom-Json
        if($summary.State.Error -notlike '*NativeMutationRuntimeMismatch*'){throw 'Wrong guest was not rejected before compiler discovery'}
        Assert-QuietEqual $summary.Mutation.Selected 0
        Assert-QuietEqual (Test-Path ([IO.Path]::Combine($directory,'inputs.json'))) $false
    }
    $cases['compiled framing and direct engine measure local overhead independently']={
        foreach($sample in Measure-QuietLocalOverhead -Fixture $fixture -Dotnet $dotnet){$performance.Add($sample)}
    }
    $cases['redaction measures ten thousand lines and 64 MiB of bytes with 0, 1 and 256 values']={
        foreach($sample in Measure-QuietRedaction -Fixture $fixture -Dotnet $dotnet){$performance.Add($sample)}
    }
    $cases['business events measure Emit with listeners and explicit collection']={
        foreach($sample in Measure-QuietEventEmission -Fixture $fixture -Dotnet $dotnet){$performance.Add($sample)}
    }

    $cases['explicit event collection compiled properties and targeted mutations']={
        . ([IO.Path]::Combine($PSScriptRoot,'ConfigurationDelivery.Mutation.ps1'))
        $result=Invoke-QuietConfigurationDeliveryEngine -WorkspaceRoot $WorkspaceRoot -RunDirectory ([IO.Path]::Combine($RunDirectory,'event-collection')) -Mutation -MutationName @('emit-events-not-recorded','emit-unrequested-recording','emit-type-lost','emit-data-lost') -OnProgress {param($name,$state,$passed,$failed)Write-Host ('Mutation: '+$name+'; state='+$state+'; assertions='+$passed+'; failures='+$failed)}
        Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'event-collection/campaign.json')) $result
        if($result.Failed){throw 'ExplicitEventCollectionMutationFailed'}
    }
    $cases['test source workspace resolves only the checkout module, never a source lookalike']={
        $shadow=[IO.Path]::Combine($RunDirectory,'source-lookalike-'+[guid]::NewGuid().ToString('N')+'-é漢')
        $helpers=[IO.Path]::Combine($shadow,'scripts/lib')
        [void][IO.Directory]::CreateDirectory($helpers)
        foreach($name in @('Common','TestCaseMetadata','TestCaseScheduling')){
            [IO.File]::WriteAllText([IO.Path]::Combine($helpers,($name+'.psm1')),"throw 'PackagedRecallImportedSourceHelpers'`n",[Text.UTF8Encoding]::new($false))
        }
        # The hosted artifact depth, where four parents once selected the real checkout.
        $packages=[IO.Path]::Combine($shadow,'artifacts/component/recall-packages')
        $moduleName='Quietly.Tests'
        foreach($index in 0..31){
            $module=if($index -eq 0){[IO.Path]::Combine($packages,$moduleName)}else{[IO.Path]::Combine($shadow,('nested-'+$index),$moduleName)}
            Assert-QuietEqual (Get-QuietTestSourceWorkspace -ModuleRoot $module) $null
        }
        Assert-QuietEqual (Get-QuietTestSourceWorkspace -ModuleRoot (Resolve-QuietWorkspacePath $WorkspaceRoot $moduleName)) ([IO.Path]::GetFullPath($WorkspaceRoot))
        foreach($index in 0..31){
            $resolved=$null
            try{$resolved=Get-QuietTestSourceWorkspace -ModuleRoot ($shadow+[char]0+$index)}catch{$null=$_}
            if($null -ne $resolved){throw 'MalformedRecallWorkspaceAccepted'}
        }
        $guard='if(![string]::Equals($module,$expected,$comparison)){return $null}'
        $source=(Get-Command Get-QuietTestSourceWorkspace).ScriptBlock.Ast.Extent.Text
        if(([regex]::Matches($source,[regex]::Escape($guard))).Count -ne 1){throw 'RecallWorkspaceGuardMutationAnchorInvalid'}
        $mutant=New-Module -ScriptBlock ([scriptblock]::Create($source.Replace($guard,'')))
        $observed=& $mutant {param($root) Get-QuietTestSourceWorkspace -ModuleRoot $root} ([IO.Path]::Combine($packages,$moduleName))
        if($null -eq $observed){throw 'RecallWorkspaceGuardMutantSurvived'}
    }
    $cases['compiled module identity mutations are detected without changing source projects']={
        . ([IO.Path]::Combine($PSScriptRoot,'ConfigurationDelivery.Mutation.ps1'))
        $directory=[IO.Path]::Combine($RunDirectory,'compiled-identity')
        $result=Invoke-QuietConfigurationDeliveryEngine -WorkspaceRoot $WorkspaceRoot -RunDirectory $directory -Mutation -MutationName @('module-session-identity','module-session-validation','script-module-identity','scaffold-module-identity')
        Write-WorkspaceJson ([IO.Path]::Combine($directory,'campaign.json')) $result
        if($result.Failed -or $result.Mutations.Count -ne 4 -or @($result.Mutations|Where-Object State -CNE Killed).Count){throw 'CompiledModuleIdentityMutationFailed'}
    }
    $cases['invocation modes, stream routing and Recall argv detect targeted mutations']={
        . ([IO.Path]::Combine($PSScriptRoot,'ConfigurationDelivery.Mutation.ps1'))
        . ([IO.Path]::Combine($PSScriptRoot,'Recall.Mutation.ps1'))
        $mutationRoot=[IO.Path]::Combine($RunDirectory,'invocation-mutations')
        $progress={param($name,$state,$passed,$failed) Write-Host ('Mutation: '+$name+'; state='+$state+'; passed='+$passed+'; failed='+$failed)}
        $policy=Invoke-QuietConfigurationDeliveryEngine -WorkspaceRoot $WorkspaceRoot -RunDirectory $mutationRoot -Mutation -MutationName @(
            'maxlines-requires-ui-guard-removed','maxlines-nonpositive-silently-coerced','mode-ui-override-ignored',
            'mode-agent-object-allowed','stream-callback-runs-before-output'
        ) -OnProgress $progress
        $recall=Invoke-QuietRecallMutation -WorkspaceRoot $WorkspaceRoot -RunDirectory ([IO.Path]::Combine($mutationRoot,'recall')) -MutationName 'lose-durable-argv' -OnProgress $progress
        Write-WorkspaceJson ([IO.Path]::Combine($mutationRoot,'campaign.json')) @{Policy=$policy;Recall=$recall}
        if($policy.Failed -or $recall.Failed){
            $failures=@($policy.Mutations|Where-Object State -CNE Killed|ForEach-Object {$_.Name+'='+$_.State})+@($recall.Cases|Where-Object Outcome -CNotIn @('Passed','Killed')|ForEach-Object {$_.Name+'='+$_.Outcome+$(if($_.Error){' ('+$_.Error+')'})})
            throw ('InvocationMutationFailed: '+($failures -join '; '))
        }
    }

    $cases['cold engine and warm block-size measurements retain no business output']={
        Stop-QuietEngine
        $cold=[Diagnostics.Stopwatch]::StartNew();$identity=Get-QuietEngine;$cold.Stop()
        $performance.Add(@{Kind='ColdEngine';Milliseconds=$cold.Elapsed.TotalMilliseconds;Runtime=$identity.Engine.Runtime})
        foreach($size in @(4096,16384)){
            $before=Get-QuietEngine;$watch=[Diagnostics.Stopwatch]::StartNew()
            $r=quiet -AsObject -Role Infrastructure -ReadBlockBytes $size -StdOutEncoding Bytes -OnOutput {param($e,$r)} $dotnet $fixture emit 8388608
            $elapsed=$watch.Elapsed.TotalMilliseconds;$after=Get-QuietEngine
            Assert-QuietEqual $r.Outcome Success
            Assert-QuietEqual $r.Execution.Native.StdoutBytesRead 8388608
            $performance.Add(@{Kind='WarmStream';ReadBlockBytes=$size;Bytes=8388608;ElapsedMs=$elapsed;NativeMs=$r.Execution.Native.ElapsedMs;CallbackMs=$r.Execution.CallbackMs;ProtocolBytes=($after.ProtocolInputBytes+$after.ProtocolOutputBytes-$before.ProtocolInputBytes-$before.ProtocolOutputBytes);ProtocolRequests=$after.Requests-$before.Requests;Interpretation='One fixture sample, not a general speed claim.'})
        }
    }

    $cases['C# protocol and concurrent SQLite assertions']={
        $assembly=[IO.Path]::Combine($PSScriptRoot,'lib/engine-tests/Quietly.Engine.Tests.dll')
        $nativeDirectory=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/resources/runtime/runtimes/'+[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier+'/native')
        $r=quiet -AsObject -Data ([Text.StringBuilder]::new()) -OnOutput {param($e,$r)if($e.Stream -eq 'stdout'){[void]$r.Data.Append($e.Text)}} -OnComplete {param($r)$r.Data.ToString()|ConvertFrom-Json} $dotnet $assembly $nativeDirectory
        # The runner's report names the failed C# cases: keep it as evidence and name them, since a bare outcome is not diagnosable.
        $report=if($r.Data -isnot [Text.StringBuilder] -and $null -ne $r.Data -and $r.Data.PSObject.Properties['Cases']){$r.Data}else{$null}
        if($report){Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'engine-cases.json')) $report}
        $failedCases=@(if($report){@($report.Cases)|Where-Object {$_.State -ceq 'Failed'}})
        if($failedCases.Count){
            $named=@($failedCases|Select-Object -First 5|ForEach-Object {$text=$_.Name+': '+$_.Error;$text.Substring(0,[Math]::Min(300,$text.Length))})
            throw ('EngineCasesFailed: '+$failedCases.Count+' failed; '+($named -join ' | '))
        }
        Assert-QuietEqual $r.Outcome Success
        # The count differs by platform (some cases are Windows-only): the run must be complete, not a fixed number.
        Assert-QuietEqual $r.Data.Failed 0
        Assert-QuietEqual $r.Data.Partial $false
        Assert-QuietEqual $r.Data.Incomplete $false
        Assert-QuietEqual $r.Data.Skipped 0
        Assert-QuietEqual $r.Data.Passed @($r.Data.Cases).Count
        if($r.Data.Passed -lt 1){throw 'EngineCasesMissing: the C# runner passed no case'}
    }
    $cases['SQLite preparation overlaps native execution and preserves telemetry policy']={
        . ([IO.Path]::Combine($PSScriptRoot,'Telemetry.Tests.ps1'))
        Test-QuietSqlitePreparation -WorkspaceRoot $WorkspaceRoot -RunDirectory ([IO.Path]::Combine($RunDirectory,'sqlite-preparation'))
    }
    $cases['SQLite persistence compiled properties and targeted mutations']={
        . ([IO.Path]::Combine($PSScriptRoot,'ConfigurationDelivery.Mutation.ps1'))
        $result=Invoke-QuietConfigurationDeliveryEngine -WorkspaceRoot $WorkspaceRoot -RunDirectory ([IO.Path]::Combine($RunDirectory,'sqlite-persistence')) -Mutation -MutationName @('sqlite-writer-reuse','sqlite-prepare-queue','sqlite-initialization-retry','sqlite-worker-disposal','sqlite-cache-bound','sqlite-start-policy','sqlite-write-gate-exclusion','sqlite-write-gate-path','sqlite-write-gate-cleanup','sqlite-store-write-gate') -OnProgress {param($name,$state,$passed,$failed) Write-Host ('SQLite mutation: '+$name+'; state='+$state+'; assertions='+$passed+'; failures='+$failed)}
        Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'sqlite-persistence','campaign.json')) $result
        if($result.Failed){throw 'SqlitePersistenceMutationFailed'}
    }
    $cases['PTY reports a merged terminal counter without fake stderr separation']={
        $r=quiet -AsObject -Transport Pty -Data @{Seen=0L;Text=[Text.StringBuilder]::new()} -OnOutput {param($e,$r)$r.Data.Seen+=$e.ByteCount;[void]$r.Data.Text.Append($e.Text)} $dotnet $fixture terminal
        Assert-QuietEqual $r.Outcome Success
        Assert-QuietEqual $r.Execution.Native.StdoutBytesRead $null
        Assert-QuietEqual $r.Execution.Native.StderrBytesRead $null
        Assert-QuietEqual $r.Execution.Native.TerminalBytesRead $r.Data.Seen
        if(!$r.Data.Text.ToString().Contains('out') -or !$r.Data.Text.ToString().Contains('err')){throw 'PTY lost stdout or stderr'}
    }
    $cases['exact stdout/stderr counters with no capture']={
        $r=quiet -AsObject -StdOutEncoding Bytes -StdErrEncoding Bytes -Data @{Seen=0L} -OnOutput {param($e,$r)$r.Data.Seen+=$e.Bytes.Length} $dotnet $fixture mixed 123456 234567
        Assert-QuietEqual $r.Outcome Success
        Assert-QuietEqual $r.Execution.Native.StdoutBytesRead 123456
        Assert-QuietEqual $r.Execution.Native.StderrBytesRead 234567
        Assert-QuietEqual $r.Data.Seen 358023
        Invoke-QuietConformance $r
    }
    $cases['AsObject does not enumerate or serialize business getters']={
        $business=[pscustomobject]@{Marker='local'}
        $business|Add-Member ScriptProperty Forbidden {throw 'Business object was enumerated for measurements'}
        $r=quiet -AsObject -Data $business -OnOutput {param($e,$r)} $dotnet $fixture emit 10
        Assert-QuietEqual $r.Outcome Success
        Assert-QuietEqual ([object]::ReferenceEquals($r.Data,$business)) $true
        $chained = $r.Success({ param($result) Assert-QuietEqual $result.Data.Marker 'local'; 'ignored output' }).
            Failure({ throw 'Successful result ran its failure action' })
        Assert-QuietEqual ([object]::ReferenceEquals($r, $chained)) $true 'Actions must return the same envelope'
        Invoke-QuietConformance $r
    }
    $cases['fluent result defaults classify native failures, listener errors and recall']={
        $failed = quiet -AsObject -OnOutput {} $dotnet $fixture fail
        Assert-QuietEqual $failed.Outcome Failed
        Assert-QuietEqual $failed.Completeness.Source $true
        Assert-QuietEqual $failed.Completeness.Analysis $true
        Assert-QuietEqual $failed.Error.Count 0

        $listenerError = quiet -AsObject -CollectEvents -Listeners { throw 'Expected listener error' } -OnComplete {
            param($runtime)
            $runtime.Emit('Fixture', 'record')
        } $dotnet $fixture emit 1
        Assert-QuietEqual $listenerError.Outcome Success
        Assert-QuietEqual $listenerError.Completeness.Source $true
        Assert-QuietEqual $listenerError.Completeness.Analysis $true
        Assert-QuietEqual $listenerError.Error.Count 1
        Assert-QuietEqual $listenerError.Error[0].Code ListenerFailed

        $stopped = quiet -AsObject -TimeoutSeconds 3 -Interaction { param($runtime) $runtime.Exit(0) } -OnOutput {} $dotnet $fixture hang
        Assert-QuietEqual $stopped.Outcome Success
        Assert-QuietEqual $stopped.Completeness.Source $false
        Assert-QuietEqual $stopped.Completeness.Analysis $true
        Assert-QuietEqual $stopped.Error.Count 0

        $capture = quiet -AsObject -Recall -OnOutput {} $dotnet $fixture emit 1
        $replay = Invoke-QuietRecall $capture -OnComplete { param($runtime) 'offline' }
        $seen = [Collections.Generic.List[string]]::new()
        foreach ($item in @($failed, $listenerError, $stopped)) {
            $returned = $item.OnSuccess({ throw 'Failed result ran its success action' }).
                OnFailure({ param($result) $seen.Add($result.InvocationId) })
            Assert-QuietEqual ([object]::ReferenceEquals($item, $returned)) $true
        }
        $null = $replay.Succes({ param($result) $seen.Add($result.Data) }).
            OnFailure({ throw 'Complete replay ran its failure action' })
        Assert-QuietEqual ($seen -join ',') "$($failed.InvocationId),$($listenerError.InvocationId),$($stopped.InvocationId),offline"
    }
    $cases['fluent result predicates compose lazily and keep one decision per result']={
        $result = quiet -AsObject -Data @{ Score = 3 } -OnOutput {} $dotnet $fixture emit 1
        $other = quiet -AsObject -Data @{ Score = 3 } -OnOutput {} $dotnet $fixture emit 1
        $trace = [Collections.Generic.List[string]]::new()
        $threshold = 2
        $fields = $result.PSObject.Properties.Name -join ','
        $configured = $result.AsSuccessWhen({
            param($r)
            $trace.Add('success rule')
            $r.Data.Score -ge $threshold
        }).AsFailureWhen({
            param($r)
            $trace.Add('failure rule')
            $r.Data.Score -eq 3
        })
        Assert-QuietEqual ([object]::ReferenceEquals($result, $configured)) $true
        Assert-QuietEqual $trace.Count 0
        $null = $configured.OnFailure({ param($r) $trace.Add('failure action'); $r.Data.Score = 5 }).
            OnSuccess({ throw 'Failure veto did not stay in effect' })
        Assert-QuietEqual ($trace -join ',') 'failure rule,failure action'
        Assert-QuietEqual $result.Outcome Success 'The fluent decision must leave the recorded outcome intact'

        $null = $result.AsFailureWhen({ $false }).
            OnSuccess({ param($r) $trace.Add('success action'); $r.Data.Score = 0 }).
            OnFailure({ throw 'The success decision was recomputed after the action' })
        Assert-QuietEqual ($trace -join ',') 'failure rule,failure action,success rule,success action'
        $null = $other.OnFailure({ throw 'Rules leaked to another result' })
        $null = $other.AsSuccessWhen({ $false }).OnFailure({ $trace.Add('negative success rule') })
        $null = $result.AsFailureWhen({ $false }).AsSuccessWhen({ $true }).OnSuccess({ $trace.Add('replacement rule') })
        Assert-QuietEqual ($trace[-2..-1] -join ',') 'negative success rule,replacement rule'
        Assert-QuietEqual ($result.PSObject.Properties.Name -join ',') $fields 'Rules must stay outside the envelope properties'
        Assert-QuietEqual $result.Deliveries.Count 0
        Assert-QuietEqual $result.Measurement.OutputBytes $null
    }
    $cases['fluent result predicates validate Boolean output and propagate caller errors']={
        $result = quiet -AsObject -OnOutput {} $dotnet $fixture fail
        foreach ($rule in @({}, { 'true' }, { $true; $false })) {
            $message = ''
            try { $null = $result.AsFailureWhen($rule).OnFailure({ throw 'Invalid rule reached its action' }) }
            catch { $message = $_.Exception.Message }
            Assert-QuietEqual ($message -like '*QuietResultPredicateMustReturnBoolean: AsFailureWhen*') $true $message
        }
        $message = ''
        try { $null = $result.AsFailureWhen({ throw 'Expected predicate error' }).OnFailure({}) }
        catch { $message = $_.Exception.Message }
        Assert-QuietEqual ($message -like '*Expected predicate error*') $true $message
        $message = ''
        try {
            $null = $result.AsFailureWhen({ $false }).
                OnFailure({ throw 'Failure-only rule did not override the default' }).
                OnSuccess({ throw 'Expected action error' })
        } catch { $message = $_.Exception.Message }
        Assert-QuietEqual ($message -like '*Expected action error*') $true $message
        Assert-QuietEqual $result.Outcome Failed
        Assert-QuietEqual $result.Error.Count 0
    }
    $cases['large output retains only bounded transport blocks']={
        $before=[GC]::GetTotalMemory($true)
        $r=quiet -AsObject -StdOutEncoding Bytes -OnOutput {param($e,$r)} $dotnet $fixture emit 67108864
        $after=[GC]::GetTotalMemory($true)
        Assert-QuietEqual $r.Outcome Success
        Assert-QuietEqual $r.Execution.Native.StdoutBytesRead 67108864
        if($after-$before -gt 33554432){throw 'Managed memory grew proportionally to discarded output'}
        Invoke-QuietConformance $r
    }
    $cases['nested callback inherits context without serializing child objects']={
        $r=quiet -AsObject -C nested -Data @{Child=$null} -OnOutput {param($e,$r)if(!$r.Data.Child){$r.Data.Child=quiet -AsObject -Data @{Bytes=0L} -StdOutEncoding Bytes -OnOutput {param($e,$r)$r.Data.Bytes+=$e.Bytes.Length} $dotnet $fixture emit 29}} $dotnet $fixture emit 17
        Assert-QuietEqual $r.Outcome Success
        Assert-QuietEqual $r.Data.Child.Context nested
        Assert-QuietEqual $r.Data.Child.Data.Bytes 29
        Assert-QuietEqual $r.Execution.Children 1
        Assert-QuietEqual $r.Internal.Sources.Count 2
        Invoke-QuietConformance $r.Data.Child
    }
    $cases['assigned child failure remains visible']={
        $r=quiet -AsObject -OnOutput {param($e,$r)$child=quiet -AsObject -OnOutput {param($e,$r)} $dotnet $fixture fail} $dotnet $fixture emit 1
        Assert-QuietEqual $r.Outcome Failed
        Assert-QuietEqual $r.Execution.Issues.Count 1
    }
    $cases['context is not sticky across independent invocations']={
        $named=quiet -AsObject -C named -OnOutput {param($e,$r)} $dotnet $fixture emit 1
        $generic=quiet -AsObject -OnOutput {param($e,$r)} $dotnet $fixture emit 1
        Assert-QuietEqual $named.Context named
        Assert-QuietEqual $generic.Context $null
    }
    $cases['stdin bytes are exact and output is drained while feeding']={
        $bytes=[byte[]]::new(1048576);[Random]::new(42).NextBytes($bytes)
        $r=quiet -AsObject -InputBytes $bytes -Data @{Hash=[Text.StringBuilder]::new()} -OnOutput {param($e,$r)if($e.Stream -eq 'stdout'){[void]$r.Data.Hash.Append($e.Text)}} -OnComplete {param($r) @{Hash=$r.Data.Hash.ToString()}} $dotnet $fixture hash
        Assert-QuietEqual $r.Outcome Success
        Assert-QuietEqual $r.Execution.Native.StdinBytesWritten $bytes.Length
        Assert-QuietEqual $r.Data.Hash ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)))
    }
    $cases['UTF8 and NUL framing preserve split Unicode characters']={
        $r=quiet -AsObject -RecordByte 0 -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($e,$r)$r.Data.Add($e.Text)} $dotnet $fixture unicode
        Assert-QuietEqual $r.Outcome Success
        Assert-QuietEqual $r.Data.Count 2
        Assert-QuietEqual $r.Data[0] 'é漢🙂'
        Assert-QuietEqual $r.Data[1] 'fin'
    }
    $cases['a call configured over several statements returns what the one-line call returns']={
        $read={param($line,$runtime)$runtime.Data.Records.Add($line.Kind+':'+$line.Text)}
        $first={param($runtime)$runtime.Data.Command=$runtime.ArgvString}
        $second={param($runtime)[pscustomobject]@{Records=$runtime.Data.Records.ToArray();Command=$runtime.Data.Command}}
        $line=quiet -AsObject -RecordByte 0 -Data @{Records=[Collections.Generic.List[string]]::new()} -OnStdOut $read -OnComplete $first,$second $dotnet $fixture unicode
        $q=New-QuietCall
        $q.FilePath=$dotnet
        $q.ArgumentList=@($fixture,'unicode')
        $q.RecordByte=0
        $q.DataFactory={@{Records=[Collections.Generic.List[string]]::new()}}
        $q.OnStdOut=$read
        $q.OnComplete.Add($first)
        $q.OnComplete.Add($second)
        $q.AsObject=$true
        foreach($attempt in 1,2){
            $r=$q.Start()
            Assert-QuietEqual $r.Outcome $line.Outcome
            Assert-QuietEqual ($r.Data.Records -join '|') 'Text:é漢🙂|Text:fin'
            Assert-QuietEqual ($line.Data.Records -join '|') 'Text:é漢🙂|Text:fin'
            Assert-QuietEqual $r.Data.Command $line.Data.Command
            Assert-QuietEqual ($r.PSObject.TypeNames -contains 'Quietly.Result') $true
        }
        $q.Encoding='Text'
        $refusal='';try{$null=$q.Start()}catch{$refusal=$_.Exception.GetBaseException().Message}
        Assert-QuietEqual $refusal InvalidTransportOrStreamMode
        $unknown=$false;try{$q.StdOut={}}catch{$unknown=$true}
        Assert-QuietEqual $unknown $true
    }
    $cases['truncated UTF8 fails analysis rather than dropping bytes']={
        $r=quiet -AsObject -OnOutput {param($e,$r)} $dotnet $fixture invalid
        Assert-QuietEqual $r.Outcome Failed
        Assert-QuietEqual $r.Completeness.Analysis $false
        Assert-QuietEqual $r.Execution.Native.StdoutBytesRead 1
    }
    $cases['Complete runs once after Output failure and native drain']={
        $state=@{Calls=0}
        $r=quiet -AsObject -State $state -OnOutput {param($e,$r)throw 'expected parser failure'} -OnComplete {param($r)$r.State.Calls++} $dotnet $fixture emit 131072
        Assert-QuietEqual $r.Outcome Failed
        Assert-QuietEqual $state.Calls 1
        Assert-QuietEqual $r.Execution.Native.StdoutBytesRead 131072
    }
    $cases['accidental Output emission never becomes business Data']={
        $r=quiet -AsObject -Data @{Kept=$true} -OnOutput {param($e,$r)'accidental'} $dotnet $fixture emit 1
        Assert-QuietEqual $r.Outcome Failed
        Assert-QuietEqual $r.Data.Kept $true
    }
    $cases['timeout preserves partial native state']={
        $r=quiet -AsObject -TimeoutSeconds 0.3 -OnOutput {param($e,$r)} $dotnet $fixture hang
        Assert-QuietEqual $r.Outcome Timeout
        Assert-QuietEqual $r.Completeness.Source $false
    }
    $cases['interactive cancellation affects only the owned child']={
        $r=quiet -AsObject -Interaction {param($r)$r.Cancel()} -OnOutput {param($e,$r)} $dotnet $fixture hang
        Assert-QuietEqual $r.Outcome Cancelled
        Assert-QuietEqual $r.Completeness.Source $false
    }
    $cases['delimiter overflow fails analysis and still drains bytes']={
        $r=quiet -AsObject -RecordDelimiter LF -MaxRecordBytes 64 -OnOutput {param($e,$r)} $dotnet $fixture emit 20000
        Assert-QuietEqual $r.Outcome Failed
        Assert-QuietEqual $r.Completeness.Analysis $false
        Assert-QuietEqual $r.Execution.Native.StdoutBytesRead 20000
    }
    $cases['native arguments preserve empty strings spaces and Unicode']={
        $r=quiet -AsObject -Data ([Text.StringBuilder]::new()) -OnOutput {param($e,$r)[void]$r.Data.Append($e.Text)} -OnComplete {param($r),@($r.Data.ToString()|ConvertFrom-Json)} $dotnet $fixture args '' 'a b' 'é🙂' '--native'
        Assert-QuietEqual $r.Outcome Success
        Assert-QuietEqual $r.Data.Count 4
        Assert-QuietEqual $r.Data[0] ''
        Assert-QuietEqual $r.Data[2] 'é🙂'
    }
    $cases['delivery is bounded and AsObject remains unserialized until requested']={
        $r=quiet -AsObject -Data @{Values=@(1..100)} -OnOutput {param($e,$r)} $dotnet $fixture emit 2000
        Assert-QuietEqual $r.Deliveries.Count 0
        $json=$r|ConvertTo-QuietJson -MaxItems 5 -MaxOutputBytes 1024
        $doc=$json|ConvertFrom-Json
        Assert-QuietEqual $doc.Data.Values.Count 5
        Assert-QuietEqual $doc.Truncation.Applied $true
        Assert-QuietEqual $r.Data.Values.Count 100
        Assert-QuietEqual $r.Measurement.OutputBytes ([Text.Encoding]::UTF8.GetByteCount($json))
        Assert-QuietEqual $r.Deliveries[0].Text $json
    }
    $cases['empty singleton and nested arrays preserve JSON shape']={
        $r=quiet -AsObject -Data @{Empty=@();One=@(7);Nested=@(@(1,2),@(3,4));Nothing=$null;Object=@{}} -OnOutput {param($e,$r)} $dotnet $fixture emit 1
        $json=$r|ConvertTo-QuietJson
        $doc=$json|ConvertFrom-Json -AsHashtable
        Assert-QuietEqual ($doc.Data.Empty -is [array]) $true
        Assert-QuietEqual $doc.Data.Empty.Count 0
        Assert-QuietEqual $doc.Data.One.Count 1
        Assert-QuietEqual $doc.Data.Nested[0].Count 2
        Assert-QuietEqual $doc.Data.Nothing $null
    }
    $cases['bounded delivery preserves failure identity without serializing omitted business data']={
        $r=quiet -AsObject -Data @{Large=('é'*5000)} -OnOutput {param($e,$r)throw ('diagnostic '*1000)} $dotnet $fixture emit 10
        $json=$r|ConvertTo-QuietJson -MaxOutputBytes 300
        $document=$json|ConvertFrom-Json
        Assert-QuietEqual $document.Outcome Failed
        Assert-QuietEqual $document.Error.Code OutputCallbackFailed
        Assert-QuietEqual $document.Truncation.Applied $true
        if([Text.Encoding]::UTF8.GetByteCount($json) -gt 300){throw 'Failure envelope exceeded the final budget'}
    }
    $cases['generic and named gain filters are independent']={
        $named=Get-QuietlyGain -C named -AsObject
        $generic=Get-QuietlyGain -Generic -AsObject
        if($named.Invocations -lt 1 -or $generic.Invocations -lt 1){throw 'Expected persisted named and generic invocations'}
        Assert-QuietEqual $named.RootDeliveryBytes $null
    }
    $cases['delivery token count observes produced text only']={
        $r=quiet -AsObject -Data @{Message='évidence'} -OnOutput {param($e,$r)} $dotnet $fixture emit 1
        Assert-QuietEqual $r.Measurement.OutputTokens $null
        $text=Out-QuietResult -InputObject $r -Tokenizer o200k_base
        if($r.Measurement.OutputTokens -le 0){throw 'Exact delivery tokenizer was not applied'}
        Assert-QuietEqual $r.Measurement.NativeTokens $null
        Assert-QuietEqual $r.Measurement.OutputBytes ([Text.Encoding]::UTF8.GetByteCount($text))
    }
    $cases['production agent instructions preserve project rules and installed resources']={
        $agentReport=Invoke-QuietAgentInstructionTests -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory
        $integration.Add($agentReport)
        if($agentReport.Failed){throw ('AgentInstructionQualificationFailed: '+($agentReport.Cases|Where-Object State -EQ Failed|ConvertTo-Json -Compress))}
    }
    $cases['module scaffolding creates inert handlers and independent failing test companions']={
        $parent=[IO.Path]::Combine($WorkspaceRoot,'artifacts/scaffold-tests/'+[guid]::NewGuid().ToString('N'))
        $name='Sample.QuietTool.PoSh'
        $generated=New-QuietModule -Name $name -Binary quietfixture -OutputPath $parent
        $manifest=Import-PowerShellDataFile ([IO.Path]::Combine($generated.Module,$name+'.psd1'))
        Assert-QuietEqual $manifest.RequiredModules.Count 1
        Assert-QuietEqual $manifest.RequiredModules[0].ModuleName Quietly
        $testName='Sample.QuietTool.Tests.PoSh'
        $testManifest=Import-PowerShellDataFile ([IO.Path]::Combine($generated.Tests,$testName+'.psd1'))
        Assert-QuietEqual $testManifest.RequiredModules.Count 2
        $module=Import-Module ([IO.Path]::Combine($generated.Module,$name+'.psd1')) -PassThru
        try{
            $catalogue=@(Get-QuietHandler -Binary quietfixture)
            Assert-QuietEqual $catalogue.Count 1
            Assert-QuietEqual $catalogue[0].Qualification NotImplemented
            $errors=$null;$tokens=$null
            $ast=[Management.Automation.Language.Parser]::ParseFile([IO.Path]::Combine($generated.Tests,$testName+'.psm1'),[ref]$tokens,[ref]$errors)
            Assert-QuietEqual $errors.Count 0
            $function=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)
            if(!$function.GetHelpContent()){throw 'Generated test entry point has no readable help'}
            $rejected=$false
            try{$null=New-QuietModule -Name $name -Binary quietfixture -OutputPath $parent}catch{$rejected=$_.Exception.Message -eq 'ModuleDestinationExists'}
            Assert-QuietEqual $rejected $true
        }finally{Remove-Module $module}
        Assert-QuietEqual @(Get-QuietHandler -Binary quietfixture).Count 0
        if(Get-Module Quietly.Git){throw 'CoreScaffoldMustNotLoadGitCompanion'}
        $statusName='Sample.QuietStatus.PoSh'
        $statusModule=New-QuietModule -Name $statusName -Binary git -OutputPath $parent
        $handler=@'
Register-QuietHandler -Id 'Sample.QuietStatus.PoSh' -Definition @{
    Binary='git';ModuleVersion='0.1.0';VersionRange='fixture';Qualification='Synthetic'
    Probe={
        param($runtime)
        $r=quiet -AsObject -Role Probe -Data @{Version=''} -OnOutput {param($e,$r)if($e.Stream -eq 'stdout'){$r.Data.Version+=$e.Text}} -OnComplete {param($r)$r.Data.Version} -FilePath $runtime.Request.FilePath -ArgumentList @('--version')
        if($r.Outcome -ne 'Success'){throw 'FixtureVersionProbeFailed'}
        $r.Data.Trim()
    }
    TestVersion={param($version)$version -match '^git version [0-9]+\.'}
    Match={param($request,$version)($request.ArgumentList -join '|') -ceq 'status|--porcelain=v1|-z'}
    Execute={
        param($runtime)
        $rows=[Collections.Generic.List[string]]::new()
        $r=quiet -AsObject -WorkingDirectory $runtime.Request.WorkingDirectory -Environment $runtime.Request.Environment -RecordByte 0 -Data $rows -OnOutput {
            param($e,$r)
            if($e.Stream -eq 'stdout' -and $e.Text.Length){$r.Data.Add($e.Text)}
        } -OnComplete {param($r)[pscustomobject]@{Entries=$r.Data.ToArray();Count=$r.Data.Count}} -FilePath $runtime.Request.FilePath -ArgumentList $runtime.Request.ArgumentList
        if($r.Outcome -ne 'Success' -or !$r.Completeness.Source -or !$r.Completeness.Analysis){throw 'FixtureStatusIncomplete'}
        $r.Data
    }
}
'@
        [IO.File]::WriteAllText([IO.Path]::Combine($statusModule.Module,'src/Handler.ps1'),$handler,[Text.UTF8Encoding]::new($false))
        $repo=[IO.Path]::Combine($parent,'status-repository');[void][IO.Directory]::CreateDirectory($repo)
        $gitEnvironment=@{GIT_CONFIG_NOSYSTEM='1';GIT_CONFIG_GLOBAL=[IO.Path]::Combine($parent,'empty.gitconfig');GIT_CONFIG_COUNT='0'}
        $init=quiet -AsObject -WorkingDirectory $repo -Environment $gitEnvironment -OnOutput {param($e,$r)} git init
        Assert-QuietEqual $init.Outcome Success
        $module=Import-Module ([IO.Path]::Combine($statusModule.Module,$statusName+'.psd1')) -PassThru
        try{
            $clean=quiet -AsObject -WorkingDirectory $repo -Environment $gitEnvironment git status --porcelain=v1 -z
            Invoke-QuietConformance $clean
            Assert-QuietEqual $clean.Outcome Success
            Assert-QuietEqual $clean.Data.Count 0
            [IO.File]::WriteAllText([IO.Path]::Combine($repo,'é file 漢.txt'),'synthetic',[Text.UTF8Encoding]::new($false))
            $dirty=quiet -AsObject -WorkingDirectory $repo -Environment $gitEnvironment git status --porcelain=v1 -z
            Invoke-QuietConformance $dirty
            Assert-QuietEqual $dirty.Outcome Success
            Assert-QuietEqual $dirty.Completeness.Source $true
            Assert-QuietEqual $dirty.Completeness.Analysis $true
            Assert-QuietEqual $dirty.Data.Count 1
            Assert-QuietEqual $dirty.Data.Entries[0] '?? é file 漢.txt'
            if(Get-Module Quietly.Git){throw 'CoreScaffoldImportedRealGitCompanion'}
        }finally{Remove-Module $module}
        Assert-QuietEqual @(Get-QuietHandler -Binary git).Count 0
    }

    $cases['security audit counterexamples are closed with independent evidence']={
        $run=[IO.Path]::Combine($WorkspaceRoot,'artifacts/security-regressions/'+[guid]::NewGuid().ToString('N'))
        $worker=[IO.Path]::Combine($PSScriptRoot,'audit/Invoke-AuditWorker.ps1')
        $r=quiet -AsObject -Role Infrastructure -TimeoutSeconds 120 -Data ([Text.StringBuilder]::new()) -OnOutput {param($e,$r)if($e.Stream -eq 'stdout'){[void]$r.Data.Append($e.Text)}} -OnComplete {param($r)$r.Data.ToString()|ConvertFrom-Json} pwsh -NoProfile -File $worker -WorkspaceRoot $WorkspaceRoot -RunDirectory $run
        # The failure bundle keeps no audit summary: the message names each unresolved check and its evidence.
        $detail=''
        $summaryPath=[IO.Path]::Combine($run,'summary.json')
        if($r.Outcome -ne 'Success' -and [IO.File]::Exists($summaryPath)){
            $summary=[IO.File]::ReadAllText($summaryPath,[Text.Encoding]::UTF8)|ConvertFrom-Json
            $unresolved=@($summary.Checks|Where-Object {!$_.Resolved}|ForEach-Object {$_.Id+'='+($_.Evidence|ConvertTo-Json -Compress -Depth 4)})
            $detail=' | unresolved: '+($unresolved -join '; ')+' | error: '+$summary.State.Error
        }
        Assert-QuietEqual $r.Outcome Success ('Audit regression failed: '+$run+$detail)
        Assert-QuietEqual $r.Data.State Success
        Assert-QuietEqual $r.Data.Failed 0
    }

    $caseMetadata=@{
        'native Emit listeners preserve Unicode order and bounded JSON/YAML deliveries'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess')}
        'HandlerArguments preserve caller values across handlers, callbacks and listeners'=@{TestKind='Integration';Dependencies=@('NativeProcess','EngineState')}
        'records keep the same lines for LF, CRLF and mixed endings and framing options refuse anything else'=@{TestKind='Integration';Dependencies=@('NativeProcess','EngineState')}
        'a log file keeps the bytes a tool wrote for every framing, appends, and refuses a destination it cannot use'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'a redacted value reaches no callback, log, diagnostic, delivery or nested call, whatever cuts or frames the output'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'a handler-served call applies, hands on or leaves to its handler each option of its caller, and captures nothing'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'output handlers rewrite each record of their binary before the redaction, the log, the capture, the callbacks and the call of a handler read it'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'a redacted value reaches no callback, diagnostic, delivery or telemetry database in either engine host'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'PTY hands a redacted value to no record, log or command line'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'redaction measures ten thousand lines and 64 MiB of bytes with 0, 1 and 256 values'=@{TestKind='Integration';Dependencies=@('NativeProcess','EngineState')}
        'Timer streams independent native results with bounded delivery and cancellation'=@{TestKind='Integration';Dependencies=@('NativeProcess','EngineState')}
        'Watch runs a native command again when a watched file changes and tells what changed'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'configuration and unique tokenized deliveries preserve their contracts'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'reusable scripts, factories and literal property regressions'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'Recall capture and offline analysis regressions'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'protocol configuration preserves bounds using host .NET APIs'=@{TestKind='Integration';Dependencies=@('FileSystem','EngineState')}
        'direct status callbacks preserve generated Unicode record digests'=@{TestKind='Unit';Dependencies=@()}
        'fresh sessions measure inert Core import against a paired baseline'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'import diagnostics retain independent first-use controls'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'owned complex repositories use only Core callbacks and exact state oracles'=@{TestKind='Integration';Dependencies=@('FileSystem','GitProcess','NativeProcess','EngineState')}
        'Core migration preserves metadata and compares local helper costs'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'typed controls preserve duplex bytes and request rejection in both hosts'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'typed controls measure local JSON avoidance with identical stdin'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'compiled text framing and gain reports preserve their contracts'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'managed target follows the actual CLR including preview and future hosts'=@{TestKind='Integration';Dependencies=@('FileSystem','EngineState')}
        'native mutation refuses a mismatched guest before invoking a compiler'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess')}
        'ReadyToRun routes each RID and CLR to its precompiled slot or the portable fallback'=@{TestKind='Integration';Dependencies=@('FileSystem')}
        'compiled framing and direct engine measure local overhead independently'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'business events measure Emit with listeners and explicit collection'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'explicit event collection compiled properties and targeted mutations'=@{TestKind='Integration';Dependencies=@('FileSystem','DotNetBuild','NativeProcess')}
        'compiled module identity mutations are detected without changing source projects'=@{TestKind='Integration';Dependencies=@('FileSystem','DotNetBuild','NativeProcess')}
        'test source workspace resolves only the checkout module, never a source lookalike'=@{TestKind='Integration';Dependencies=@('FileSystem')}
        'invocation modes, stream routing and Recall argv detect targeted mutations'=@{TestKind='Integration';Dependencies=@('FileSystem','DotNetBuild','NativeProcess')}
        'cold engine and warm block-size measurements retain no business output'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'C# protocol and concurrent SQLite assertions'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'SQLite preparation overlaps native execution and preserves telemetry policy'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'SQLite persistence compiled properties and targeted mutations'=@{TestKind='Integration';Dependencies=@('FileSystem','DotNetBuild','NativeProcess')}
        'PTY reports a merged terminal counter without fake stderr separation'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'exact stdout/stderr counters with no capture'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'AsObject does not enumerate or serialize business getters'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'fluent result defaults classify native failures, listener errors and recall'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'fluent result predicates compose lazily and keep one decision per result'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'fluent result predicates validate Boolean output and propagate caller errors'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'large output retains only bounded transport blocks'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'nested callback inherits context without serializing child objects'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'assigned child failure remains visible'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'context is not sticky across independent invocations'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'stdin bytes are exact and output is drained while feeding'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'UTF8 and NUL framing preserve split Unicode characters'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'a call configured over several statements returns what the one-line call returns'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'truncated UTF8 fails analysis rather than dropping bytes'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'Complete runs once after Output failure and native drain'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'accidental Output emission never becomes business Data'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'timeout preserves partial native state'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'interactive cancellation affects only the owned child'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'delimiter overflow fails analysis and still drains bytes'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'native arguments preserve empty strings spaces and Unicode'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'delivery is bounded and AsObject remains unserialized until requested'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'empty singleton and nested arrays preserve JSON shape'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'bounded delivery preserves failure identity without serializing omitted business data'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'generic and named gain filters are independent'=@{TestKind='Integration';Dependencies=@('FileSystem','EngineState')}
        'delivery token count observes produced text only'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
        'production agent instructions preserve project rules and installed resources'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess')}
        'module scaffolding creates inert handlers and independent failing test companions'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess')}
        'security audit counterexamples are closed with independent evidence'=@{TestKind='Integration';Dependencies=@('FileSystem','NativeProcess','EngineState')}
    }
    Assert-QuietTestCaseMetadata -CaseNames @($cases.Keys) -Metadata $caseMetadata
    $passed=0;$failed=0;$results=[Collections.Generic.List[object]]::new()
    # Development-only selection (QUIETLY_TEST_CASE wildcard, QUIETLY_TEST_STOP_ON_FIRST_FAILURE=1); the default run executes every case.
    $casePattern=$env:QUIETLY_TEST_CASE;$stopOnFirst=$env:QUIETLY_TEST_STOP_ON_FIRST_FAILURE -ceq '1'
    $stoppedAt=$null;$skipped=0;$ttyExcluded=0
    $selected=[Collections.Generic.List[string]]::new()
    foreach($entry in $cases.GetEnumerator()){
        if($env:QUIETLY_TEST_SKIP_TTY -ceq '1' -and $entry.Key -clike 'PTY *'){$ttyExcluded++;continue}
        if($casePattern -and $entry.Key -notlike $casePattern){$skipped++;continue}
        $selected.Add($entry.Key)
    }
    $policy=Get-QuietTestExecutionPolicy -ManifestPath ([IO.Path]::Combine($PSScriptRoot,'Quietly.Tests.psd1')) -CaseNames @($cases.Keys)
    $budget=1
    if($env:QUIETLY_TEST_MAX_CONCURRENCY -and (![int]::TryParse($env:QUIETLY_TEST_MAX_CONCURRENCY,[ref]$budget) -or $budget -lt 1 -or $budget -gt 32)){throw 'TestMaxConcurrencyInvalid'}
    $caseWorker=$env:QUIETLY_TEST_CASE_WORKER -ceq '1'
    $plan=Get-QuietTestExecutionPlan -CaseNames $selected.ToArray() -Policy $policy -MaxConcurrency $budget
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'core-execution-plan.json')) $plan
    $batches=[Collections.Generic.List[object]]::new()
    foreach($stage in $plan.Stages){
        if($stoppedAt){$skipped+=$stage.Cases.Count;continue}
        if($stage.Mode -ceq 'IsolatedProcess' -and !$caseWorker){
            $counts=@{Passed=$passed;Failed=$failed}
            $batch=Invoke-QuietTestCaseWorkers -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -Cases $stage.Cases.ToArray() -MaxConcurrency $plan.MaxConcurrency -StopOnFirstFailure:$stopOnFirst -SkipTty:($env:QUIETLY_TEST_SKIP_TTY -ceq '1') -ExpectedRuntimeIdentifier $env:QUIETLY_TEST_EXPECT_RID -OnCase {
                param($name,$caseState,$caseResult)
                if($caseState -ceq 'Passed'){$counts.Passed++}elseif($caseState -ceq 'Failed'){$counts.Failed++}
                if($OnProgress){& $OnProgress ('['+$caseMetadata[$name].TestKind+'] '+$name) $caseState $counts.Passed $counts.Failed $caseResult.PSObject.Properties['Error']?.Value}
            }
            $passed=$counts.Passed;$failed=$counts.Failed
            foreach($item in $batch.Cases){
                $item|Add-Member NoteProperty TestKind $caseMetadata[$item.Name].TestKind
                $item|Add-Member NoteProperty Dependencies @($caseMetadata[$item.Name].Dependencies)
                $results.Add($item)
            }
            $skipped+=$batch.NotStarted.Count;$batches.Add($batch)
            if($stopOnFirst -and @($batch.Cases|Where-Object State -CEQ Failed).Count){$stoppedAt="stopped at case $($passed+$failed) of $($cases.Count)"}
            continue
        }
        foreach($plannedCase in $stage.Cases){
            if($stoppedAt){$skipped++;continue}
            $name=$plannedCase.Name;$metadata=$caseMetadata[$name]
            $progressName='['+$metadata.TestKind+'] '+$name
            if($OnProgress){& $OnProgress $progressName 'Running' $passed $failed}
            $failure=$null
            try{$null=& $cases[$name];$passed++;$state='Passed'}catch{$failed++;$state='Failed';$failure=$_.Exception.Message}
            $results.Add([pscustomobject]@{Name=$name;State=$state;Error=$failure;TestKind=$metadata.TestKind;Dependencies=@($metadata.Dependencies);ExecutionMode=if($caseWorker){'CaseWorker'}else{$plannedCase.Mode}})
            if($OnProgress){& $OnProgress $progressName $state $passed $failed $failure}
            if($state -eq 'Failed' -and $stopOnFirst){$stoppedAt="stopped at case $($passed+$failed) of $($cases.Count)"}
        }
    }
    [pscustomobject]@{Project='Quietly';Passed=$passed;Failed=$failed;Partial=[bool]$casePattern;Incomplete=[bool]$stoppedAt;StoppedAt=$stoppedAt;Skipped=$skipped;TtyExcluded=($ttyExcluded+$testScope.TtyExcluded);Cases=$results.ToArray();Performance=$performance.ToArray();Gallery=$galleryEvidence.ToArray();Integration=$integration.ToArray();ExecutionPlan=$plan;ParallelBatches=$batches.ToArray()}
}
Export-ModuleMember -Function Invoke-QuietCoreTests,Assert-QuietEqual,Invoke-QuietConformance

Export-ModuleMember -Function Compare-QuietRecallAnalysis,Export-QuietRecallFixture,Reduce-QuietRecall,Invoke-QuietRecallTests

Export-ModuleMember -Function Invoke-QuietRecallRtkComparison

Export-ModuleMember -Function Invoke-QuietRecallLargeTests
