#requires -Version 7.7
Set-StrictMode -Version Latest
function Measure-QuietLocalOverhead {
    <#
    .SYNOPSIS
    Compares the former byte loop with compiled framing, then isolated and direct engine dispatch.
    .DESCRIPTION
    Uses identical synthetic bytes and existing fixture output; stores timing and counts only.
    These local samples establish neither cross-platform qualification nor a general speed claim.
    .PARAMETER Fixture
    Existing independent byte producer assembly.
    .PARAMETER Dotnet
    Explicit runtime executable.
    #>
    param([string]$Fixture,[string]$Dotnet)
    $samples=[Collections.Generic.List[object]]::new()
    # Load and JIT the verified compiled helper before measuring steady-state work.
    $warm=New-QuietByteRecordFramer -Delimiter 0
    $null=@($warm.Push([byte[]]@(1,0)));$warm.Dispose()
    foreach($width in @(64,8192)){
        $block=[byte[]]::new(16384)
        for($i=$width-1;$i -lt $block.Length;$i+=$width){$block[$i]=10}
        foreach($iteration in 1..3){
            foreach($implementation in $(if($iteration%2){@('PowerShell','CSharp')}else{@('CSharp','PowerShell')})){
                $records=0L;$bytes=0L
                $watch=[Diagnostics.Stopwatch]::StartNew()
                if($implementation -eq 'PowerShell'){
                    $pending=[IO.MemoryStream]::new()
                    try{
                        foreach($chunk in 1..64){
                            $start=0
                            for($index=0;$index -lt $block.Length;$index++){
                                if($block[$index] -ne 10){continue}
                                $count=$index-$start
                                if($pending.Length+$count -gt 1048576){throw 'GitRecordTooLarge'}
                                if($count){$pending.Write($block,$start,$count)}
                                $record=$pending.ToArray();$pending.SetLength(0)
                                $records++;$bytes+=$record.Length;$start=$index+1
                            }
                            if($start -lt $block.Length){$pending.Write($block,$start,$block.Length-$start)}
                        }
                    }finally{$pending.Dispose()}
                }else{
                    $framer=New-QuietByteRecordFramer
                    try{foreach($chunk in 1..64){foreach($record in $framer.Push($block)){$records++;$bytes+=$record.Length}}}
                    finally{$framer.Dispose()}
                }
                $watch.Stop()
                if($records -ne 1048576/$width -or $bytes -ne 1048576-$records){throw 'FramingBenchmarkByteMismatch'}
                $samples.Add(@{Kind='RecordFraming';Implementation=$implementation;Iteration=$iteration;InputBytes=1048576;RecordWidth=$width;Records=$records;ElapsedMs=$watch.Elapsed.TotalMilliseconds;Scope='Synthetic delimiter scan and record copies; no parser callback or IPC.'})
            }
        }
    }
    $previousMode=(Get-QuietTestConfiguration).Values['engine.hosting']
    try{
        foreach($mode in @('Process','InProcess')){
            Stop-QuietEngine;(Get-QuietTestConfiguration).Values['engine.hosting']=$mode
            $cold=[Diagnostics.Stopwatch]::StartNew();$identity=Get-QuietEngine;$cold.Stop()
            if($mode -eq 'InProcess' -and $identity.Engine.ProcessId -ne $PID){throw 'DirectEngineStartedAChild'}
            $samples.Add(@{Kind='EngineStartup';Mode=$mode;ElapsedMs=$cold.Elapsed.TotalMilliseconds;Runtime=$identity.Engine.Runtime;Scope='Helper assembly already loaded; includes identity verification and hello.'})
            foreach($iteration in 1..3){
                $before=Get-QuietEngine;$watch=[Diagnostics.Stopwatch]::StartNew()
                $r=quiet -AsObject -Role Infrastructure -ReadBlockBytes 16384 -StdOutEncoding Bytes -OnOutput {param($e,$r)} $Dotnet $Fixture emit 8388608
                $watch.Stop();$after=Get-QuietEngine
                if($r.Outcome -ne 'Success' -or $r.Execution.Native.StdoutBytesRead -ne 8388608){throw 'EngineBenchmarkSourceMismatch'}
                $wire=$after.ProtocolInputBytes+$after.ProtocolOutputBytes-$before.ProtocolInputBytes-$before.ProtocolOutputBytes
                if($mode -eq 'InProcess' -and $wire -ne 0){throw 'DirectEngineReportedPipeTraffic'}
                $samples.Add(@{Kind='EngineTransport';Mode=$mode;Iteration=$iteration;InputBytes=8388608;ElapsedMs=$watch.Elapsed.TotalMilliseconds;NativeMs=$r.Execution.Native.ElapsedMs;CallbackMs=$r.Execution.CallbackMs;Requests=$after.Requests-$before.Requests;ProtocolBytes=$wire;Scope='Includes producer startup, back-pressure, JSON metadata and callback dispatch; not pure IPC latency.'})
            }
            $counter=@{Count=0L}
            $nested=quiet -AsObject -StdOutEncoding Bytes -Data $counter -OnOutput {
                param($event,$runtime)
                $runtime.Data.Count+=$event.ByteCount
                if(!$runtime.State.ContainsKey('Child')){
                    $runtime.State.Child=$true
                    $runtime.State.Result=quiet -AsObject -OnOutput {param($e,$r)} -FilePath $Dotnet -ArgumentList @($Fixture,'emit','3')
                }
            }.GetNewClosure() $Dotnet $Fixture emit 3
            if($nested.Outcome -ne 'Success' -or $counter.Count -ne 3 -or $nested.Execution.Children -ne 1){throw 'DirectCallbackOrNestedInvocationChanged'}
        }
    }finally{Stop-QuietEngine;(Get-QuietTestConfiguration).Values['engine.hosting']=$previousMode}
    return $samples.ToArray()
}

function Measure-QuietRedaction {
    <#
    .SYNOPSIS
    Times a call that reads lines and a call that reads bytes, without -Redact and with 0, 1 and 256 registered values.
    .DESCRIPTION
    The lines come from the fixture copying generated input: every hundredth line holds the first value, so a call that
    registers at least one value must count exactly that many replacements. The bytes are the fixture's own and hold no
    value: that sample times the scan alone. One warm-up call is discarded, then each configuration is sampled once.
    Every sample must read every record and every byte. The samples are reported without a threshold: they compare
    configurations on one machine and support no general speed claim.
    .PARAMETER Fixture
    Existing independent byte producer assembly.
    .PARAMETER Dotnet
    Explicit runtime executable.
    .PARAMETER Records
    Lines read by the record workload.
    .PARAMETER Bytes
    Bytes read by the byte workload.
    #>
    param([string]$Fixture,[string]$Dotnet,[ValidateRange(100,1000000)][int]$Records=10000,[ValidateRange(8192,1073741824)][long]$Bytes=67108864)
    $samples=[Collections.Generic.List[object]]::new()
    $text=[Text.StringBuilder]::new()
    for($i=0;$i -lt $Records;$i++){
        if($i%100){[void]$text.Append('line ').Append($i.ToString('d6')).Append(' ').Append([char]'p',48).Append("`n")}
        else{[void]$text.Append('line ').Append($i.ToString('d6')).Append(' token=secret-000-k7 end').Append("`n")}
    }
    $lines=[Text.UTF8Encoding]::new($false).GetBytes($text.ToString())
    $planted=[int][Math]::Ceiling($Records/100)
    $count={param($event,$runtime) if($event.Stream -ceq 'stdout'){$runtime.Data.Seen+=$(if($null -ne $event.Bytes){$event.ByteCount}else{1})}}
    $measure={param([string]$Workload,[int]$Values)
        # -1 values: a call without -Redact, the reference of the others.
        $registered=$Values
        $register={param($event,$runtime) if($event.Stream -ceq 'command'){for($i=0;$i -lt $registered;$i++){$runtime.Redact(('secret-{0:d3}-k7' -f $i),'value')}}}.GetNewClosure()
        $call=@{AsObject=$true;Role='Infrastructure';ReadBlockBytes=16384;Data=@{Seen=0L};OnOutput=$count;FilePath=$Dotnet}
        if($Workload -ceq 'Lines'){$call.RecordDelimiter='LF';$call.InputBytes=$lines;$call.ArgumentList=@($Fixture,'copy')}
        else{$call.StdOutEncoding='Bytes';$call.ArgumentList=@($Fixture,'emit',[string]$Bytes)}
        if($Values -ge 0){$call.Redact=$register}
        $watch=[Diagnostics.Stopwatch]::StartNew();$result=quiet @call;$watch.Stop()
        if($result.Outcome -ne 'Success' -or @($result.Error).Count){throw "RedactionMeasurementCallFailed: $Workload with $Values values"}
        $expected=if($Workload -ceq 'Lines'){[long]$Records}else{$Bytes}
        if($result.Data.Seen -ne $expected){throw "RedactionMeasurementSourceMismatch: $Workload with $Values values read $($result.Data.Seen) of $expected"}
        $replaced=if($Values -ge 0){[long]$result.Redaction.Replacements}else{$null}
        if($Values -ge 0 -and $replaced -ne $(if($Workload -ceq 'Lines' -and $Values -ge 1){$planted}else{0})){throw "RedactionMeasurementReplacementMismatch: $Workload with $Values values replaced $replaced"}
        [pscustomobject]@{ElapsedMs=$watch.Elapsed.TotalMilliseconds;NativeMs=$result.Execution.Native.ElapsedMs;CallbackMs=$result.Execution.CallbackMs;Replacements=$replaced}
    }
    $null=& $measure Lines 1
    $mode=(Get-QuietEngine).Mode
    foreach($workload in 'Lines','Bytes'){
        foreach($values in -1,0,1,256){
            $timing=& $measure $workload $values
            $samples.Add(@{Kind='Redaction';Workload=$workload;Redact=($values -ge 0);Values=$(if($values -ge 0){$values}else{$null});Records=$(if($workload -ceq 'Lines'){$Records}else{$null});InputBytes=$(if($workload -ceq 'Lines'){[long]$lines.Length}else{$Bytes});Replacements=$timing.Replacements;ElapsedMs=$timing.ElapsedMs;NativeMs=$timing.NativeMs;CallbackMs=$timing.CallbackMs;EngineMode=$mode;Scope='One sample per configuration; includes producer startup and callback dispatch. The byte workload holds no registered value. Not a speed claim.'})
        }
    }
    return $samples.ToArray()
}

function New-QuietCountingListener {
    <#
    .SYNOPSIS
    Creates a listener that only counts events and checks their type and order.
    .PARAMETER Hits
    Box incremented once per delivered event.
    .PARAMETER Faults
    Box incremented when an event has the wrong type or arrives out of order.
    #>
    param([Runtime.CompilerServices.StrongBox[long]]$Hits,[Runtime.CompilerServices.StrongBox[long]]$Faults)
    {param($event,$runtime)
        if($event.Type -cne 'Sample' -or $event.Data.Index -ne $Hits.Value){$Faults.Value++}
        $Hits.Value++
    }.GetNewClosure()
}

function Measure-QuietEventEmission {
    <#
    .SYNOPSIS
    Times Emit alone for 0, 1 and 4 listeners, with and without -CollectEvents.
    .DESCRIPTION
    Each call runs the fixture briefly, then emits the events from -OnComplete with payloads allocated
    before the call, so EmitMs covers Emit, listener dispatch and retention only. One warm-up call is
    discarded. The order of the six configurations changes with each iteration, from a fixed seed.
    Every sample must deliver each event to every listener in order, retain events only when asked
    and report no error.
    .PARAMETER Fixture
    Existing independent byte producer assembly.
    .PARAMETER Dotnet
    Explicit runtime executable.
    .PARAMETER Events
    Events emitted per call.
    .PARAMETER Iterations
    Retained samples per configuration.
    .PARAMETER Seed
    Seed of the configuration order.
    #>
    param([string]$Fixture,[string]$Dotnet,[ValidateRange(1,65536)][int]$Events=512,[ValidateRange(1,64)][int]$Iterations=3,[int]$Seed=73601)
    $samples=[Collections.Generic.List[object]]::new()
    $payloads=[object[]]::new($Events)
    for($i=0;$i -lt $Events;$i++){$payloads[$i]=[pscustomobject]@{Index=$i;Text=('event '+$i)}}
    $grid=@(foreach($listeners in 0,1,4){foreach($collect in $false,$true){[pscustomobject]@{Listeners=$listeners;CollectEvents=$collect}}})
    $random=[Random]::new($Seed)
    $complete={param($runtime)
        $watch=[Diagnostics.Stopwatch]::StartNew()
        foreach($payload in $runtime.Data){$runtime.Emit('Sample',$payload)}
        $watch.Stop()
        [pscustomobject]@{EmitMs=$watch.Elapsed.TotalMilliseconds;Retained=$runtime.Events.Count}
    }
    $measure={param($configuration)
        $hits=@(for($i=0;$i -lt $configuration.Listeners;$i++){[Runtime.CompilerServices.StrongBox[long]]::new(0)})
        $faults=[Runtime.CompilerServices.StrongBox[long]]::new(0)
        $call=@{AsObject=$true;CollectEvents=$configuration.CollectEvents;Data=$payloads;StdOutEncoding='Bytes';OnOutput={param($event,$runtime)};OnComplete=$complete;FilePath=$Dotnet;ArgumentList=@($Fixture,'emit','3')}
        if($hits.Count){$call.Listeners=@(foreach($box in $hits){New-QuietCountingListener -Hits $box -Faults $faults})}
        $watch=[Diagnostics.Stopwatch]::StartNew();$result=quiet @call;$watch.Stop()
        if($result.Outcome -ne 'Success' -or @($result.Error).Count){throw 'EventEmissionCallFailed'}
        if($faults.Value -or @($hits|Where-Object {$_.Value -ne $Events}).Count){throw 'EventEmissionDeliveryLost'}
        if([bool]$result.PSObject.Properties['Events'] -ne $configuration.CollectEvents -or $result.Data.Retained -ne $(if($configuration.CollectEvents){$Events}else{0})){throw 'EventEmissionCollectionNotExplicit'}
        if($configuration.CollectEvents -and ($result.Events.Count -ne $Events -or $result.Events[$Events-1].Data.Index -ne $Events-1 -or $result.Events[0].Type -cne 'Sample')){throw 'EventEmissionRetainedOrderLost'}
        [pscustomobject]@{EmitMs=[double]$result.Data.EmitMs;InvocationMs=$watch.Elapsed.TotalMilliseconds}
    }
    $null=& $measure $grid[$grid.Count-1]
    $mode=(Get-QuietEngine).Mode
    for($iteration=1;$iteration -le $Iterations;$iteration++){
        $order=[object[]]$grid.Clone()
        for($i=$order.Length-1;$i -gt 0;$i--){$j=$random.Next($i+1);$swap=$order[$i];$order[$i]=$order[$j];$order[$j]=$swap}
        foreach($configuration in $order){
            $timing=& $measure $configuration
            $samples.Add(@{Kind='EventEmission';Listeners=$configuration.Listeners;CollectEvents=$configuration.CollectEvents;Events=$Events;Iteration=$iteration;Seed=$Seed;EmitMs=$timing.EmitMs;InvocationMs=$timing.InvocationMs;EngineMode=$mode;Scope='Emit loop inside -OnComplete; counting listeners; payloads allocated before the call.'})
        }
    }
    return $samples.ToArray()
}
