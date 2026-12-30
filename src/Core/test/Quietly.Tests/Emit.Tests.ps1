#requires -Version 7.7
Set-StrictMode -Version Latest
function Test-QuietHandlerArguments {
    <#
    .SYNOPSIS
    Checks that callbacks share a caller-supplied value without adding it to the native arguments.
    .PARAMETER Fixture
    Built argument-reporting fixture.
    .PARAMETER Dotnet
    Host executable for the fixture.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Fixture,[Parameter(Mandatory)][string]$Dotnet)

    $dictionary=[Collections.Generic.Dictionary[string,int]]::new()
    $dictionary.Add('limit',3)
    foreach($value in @($dictionary,@{limit=3},'literal',@('first','argument'),@(),$null)){
        $seen=[Collections.Generic.List[object]]::new()
        $result=quiet -AsObject -HandlerArguments $value -RecordDelimiter "`n" -Listeners {
            param($event,$runtime)
            $seen.Add($runtime.HandlerArguments)
        } -OnOutput {
            param($event,$runtime)
            $seen.Add($runtime.HandlerArguments)
            $runtime.Data=$event.Text
            $runtime.Emit('Record',$null)
        } -OnStdOut {
            param($event,$runtime)
            $seen.Add($runtime.HandlerArguments)
        } -OnComplete {
            param($runtime)
            $seen.Add($runtime.HandlerArguments)
            $runtime.Data
        } $Dotnet $Fixture args 'native only'
        if($result.Outcome -cne 'Success' -or $result.Error.Count -or $result.Data -cne '["native only"]' -or $seen.Count -ne 4){throw 'HandlerArgumentsDispatchFailed'}
        foreach($actual in $seen){
            if(![object]::ReferenceEquals($value,$actual)){throw 'HandlerArgumentsIdentityLost'}
        }
        if($result.Internal.Request.ContainsKey('HandlerArguments')){throw 'HandlerArgumentsRetained'}
    }

    $definition=@{
        Binary=[IO.Path]::GetFileNameWithoutExtension($Dotnet)
        VersionRange='*'
        Probe={param($runtime) if($null -ne $runtime.HandlerArguments){throw 'HandlerArgumentsReachedProbe'}; '1.0'}
        TestVersion={param($version) $true}
        Match={param($request,$version) !$request.ContainsKey('HandlerArguments')}
        CallbackFactory={param($runtime)
            if($runtime.HandlerArguments['limit'] -ne 3){throw 'HandlerArgumentsMissingInFactory'}
            @{Arguments=$runtime.Request.ArgumentList;Options=@{
                OnOutput={param($event,$runtime) $runtime.Data=$runtime.HandlerArguments}
                OnComplete={param($runtime) [object]::ReferenceEquals($runtime.Data,$runtime.HandlerArguments) -and $runtime.HandlerArguments['limit'] -eq 3}
            }}
        }
    }
    $id='test-handler-arguments'
    Register-QuietHandler -Id $id -Definition $definition
    try {
        $result=quiet -AsObject -HandlerId $id -HandlerArguments $dictionary -FilePath $Dotnet -ArgumentList @($Fixture,'args')
        if($result.Outcome -cne 'Success' -or $result.Data -ne $true){throw 'HandlerArgumentsMissingInPlan'}
    } finally {Unregister-QuietHandler -Id $id}
    $definition.Remove('CallbackFactory')
    $definition.Execute={param($runtime) $runtime.HandlerArguments}
    Register-QuietHandler -Id $id -Definition $definition
    try {
        $result=quiet -AsObject -HandlerId $id -HandlerArguments $dictionary $Dotnet
        if($result.Outcome -cne 'Success' -or ![object]::ReferenceEquals($dictionary,$result.Data)){throw 'HandlerArgumentsMissingInExecute'}
    } finally {Unregister-QuietHandler -Id $id}
}

function Test-QuietEmitListeners {
    <#
    .SYNOPSIS
    Verifies live observers, native fragmentation and bounded JSON/YAML event delivery.
    .PARAMETER WorkspaceRoot
    Built workspace containing the independent native fixture.
    .PARAMETER RunDirectory
    Owned directory for reusable call regressions.
    #>
    param([string]$WorkspaceRoot,[string]$RunDirectory)
    $fixture=[IO.Path]::Combine($WorkspaceRoot,'src/Core/test/Quietly.Tests/lib/fixture/Quietly.Fixture.dll')
    $dotnet=(Get-Command dotnet -CommandType Application | Select-Object -First 1).Source
    $seen=[Collections.Generic.List[string]]::new()
    $text="été`n漢字`n🙂`nlast"
    $options=@{
        AsObject=$true; CollectEvents=$true; RecordDelimiter="`n"; Data=[Collections.Generic.List[string]]::new()
        Listeners=@(
            {param($event,$runtime) [void]$seen.Add($event.Data.Text)},
            {param($event,$runtime) throw 'ObserverFixtureFailure'}
        )
        OnOutput={param($event,$runtime)
            if($event.Stream -eq 'stdout'){
                $line=$event.Text.TrimEnd("`r","`n")
                [void]$runtime.Data.Add($line)
                $runtime.Emit('Line',[pscustomobject]@{Text=$line})
            }
        }
        OnComplete={param($runtime) $runtime.Emit('Completed',[pscustomobject]@{Text='completed'}); [pscustomobject]@{Lines=$runtime.Data.Count}}
        FilePath=$dotnet; ArgumentList=@($fixture,'chunks','20261108',$text)
    }
    $result=quiet @options
    if($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis){throw 'EmitNativeAnalysisIncomplete'}
    if($result.Data.Lines -ne 4 -or $result.Events.Count -ne 5 -or ($seen -join '|') -cne 'été|漢字|🙂|last|completed'){throw 'EmitNativeEventOrderLost'}
    if($result.Error.Count -ne 1 -or $result.Error[0].Code -cne 'ListenerFailed'){throw 'EmitObserverWasRetriedOrFailureLost'}
    foreach($format in @('AsJson','AsYaml')){
        $delivery=@{};foreach($key in $options.Keys){$delivery[$key]=$options[$key]}
        $delivery.Remove('AsObject');$delivery[$format]=$true;$delivery.MaxItems=2;$delivery.MaxOutputBytes=16384;$delivery.Tokenizer='off'
        $delivery.Data=[Collections.Generic.List[string]]::new()
        $serialized=quiet @delivery
        if($format -eq 'AsJson'){$decoded=$serialized | ConvertFrom-Json}
        else{
            # Use the shipped YAML codec, independent from the projection being asserted.
            [void][Reflection.Assembly]::LoadFrom([IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/resources/yaml/YamlDotNet.dll'))
            $reader=[IO.StringReader]::new($serialized)
            try{$decoded=[YamlDotNet.Serialization.DeserializerBuilder]::new().Build().Deserialize[object]($reader)}finally{$reader.Dispose()}
        }
        if($format -eq 'AsJson'){
            $events=$decoded.Events;$first=$events[0].Data.Text;$second=$events[1].Data.Text;$truncated=$decoded.Truncation.Applied
        }else{
            # YamlDotNet's untyped dictionary has object keys, which require explicit indexers in PowerShell.
            $events=$decoded['Events'];$first=$events[0]['Data']['Text'];$second=$events[1]['Data']['Text'];$truncated=[bool]::Parse($decoded['Truncation']['Applied'])
        }
        if($events.Count -ne 2 -or $first -cne 'été' -or $second -cne '漢字' -or !$truncated){throw "EmitDeliveryBudgetLost: $format"}
    }
    if($result.Events.Count -ne 5){throw 'EmitDeliveryMutatedLocalEvents'}
    foreach($mode in @('omitted','false','true')){
        $enabled=$mode -ceq 'true'
        $run=@{};foreach($key in $options.Keys){$run[$key]=$options[$key]}
        $run.CollectEvents=$enabled;$run.Data=[Collections.Generic.List[string]]::new()
        if($mode -ceq 'omitted'){$run.Remove('CollectEvents')}
        $run.OnComplete={param($runtime)$runtime.Emit('Completed',[pscustomobject]@{Text='last'});[pscustomobject]@{Retained=$runtime.Events.Count}}
        $before=$seen.Count
        $observed=quiet @run
        if($seen.Count-$before -ne 5){throw 'UncollectedEventsNotDeliveredToListeners'}
        if([bool]$observed.PSObject.Properties['Events'] -ne $enabled -or $observed.Data.Retained -ne $(if($enabled){5}else{0})){throw 'EmitCollectionNotExplicit'}
        $json=ConvertTo-QuietJson $observed -MaxOutputBytes 16384 -MaxItems 20 -Tokenizer off|ConvertFrom-Json
        if([bool]$json.PSObject.Properties['Events'] -ne $enabled){throw 'EmitDeliveryExposedUnrequestedEvents'}
        $yaml=ConvertTo-QuietYaml $observed -MaxOutputBytes 16384 -MaxItems 20 -Tokenizer off
        $reader=[IO.StringReader]::new($yaml)
        try{$decoded=[YamlDotNet.Serialization.DeserializerBuilder]::new().Build().Deserialize[object]($reader)}finally{$reader.Dispose()}
        if($decoded.ContainsKey('Events') -ne $enabled){throw 'EmitYamlExposedUnrequestedEvents'}
    }
    $nested=@{};foreach($key in $options.Keys){$nested[$key]=$options[$key]}
    $nested.Remove('Listeners');$nested.Data=[Collections.Generic.List[string]]::new()
    $nested.OnComplete={param($runtime)
        $inner=quiet -AsObject -FilePath $dotnet -ArgumentList @($fixture,'chunks','20261108','inner') -OnOutput {param($event,$runtime)} -OnComplete {param($runtime)$runtime.Emit('Line','inner');$runtime.Events.Count}
        [pscustomobject]@{OuterRetained=$runtime.Events.Count;InnerRetained=$inner.Data;InnerHasEvents=[bool]$inner.PSObject.Properties['Events'];InnerOutcome=$inner.Outcome}
    }
    $result=quiet @nested
    if($result.Outcome -ne 'Success' -or $result.Data.OuterRetained -ne 4 -or $result.Data.InnerOutcome -ne 'Success' -or $result.Data.InnerRetained -ne 0 -or $result.Data.InnerHasEvents){throw 'EmitCollectionInheritedByNestedInvocation'}
    foreach($enabled in @($false,$true)){
        $call=@{AsObject=$true;CollectEvents=$enabled;RecordDelimiter="`n";FilePath=$dotnet;ArgumentList=@($fixture,'chunks','20261108','saved');Script=[IO.Path]::Combine($RunDirectory,'saved-events-'+$enabled+'.ps1');OnOutput={param($event,$runtime)if($event.Stream -eq 'stdout'){$runtime.Emit('Line',$event.Text)}};OnComplete={param($runtime)$runtime.Events.Count}}
        $definition=quiet @call
        if((Get-Content $definition.FullName -Encoding utf8 -TotalCount 1) -like '#Objective: *'){throw 'SavedCallUnexpectedObjectiveHeader'}
        $saved=& $definition.FullName
        if($saved.Outcome -ne 'Success' -or $saved.Data -ne $(if($enabled){1}else{0}) -or [bool]$saved.PSObject.Properties['Events'] -ne $enabled){throw 'SavedCallEventCollectionNotPreserved'}
    }
}
