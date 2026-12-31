#requires -Version 7.7
Set-StrictMode -Version Latest
function Test-QuietHandlerOptions {
    <#
    .SYNOPSIS
    Checks through the public command what an option of the caller does when a handler serves the call: Core applies it, hands it to the handler's calls, leaves it to the handler, takes the direct path, or serves nothing.
    .DESCRIPTION
    The table "Caller options on a handler-served call" of docs/README-streaming.md states these outcomes. A row that this case contradicts is a defect of the table or of Core.
    .PARAMETER Fixture
    Built native-process test fixture.
    .PARAMETER Dotnet
    Runtime executable for the fixture.
    .PARAMETER RunDirectory
    Owned report directory that receives the captures.
    #>
    param([string]$Fixture,[string]$Dotnet,[string]$RunDirectory)

    # Normalized: a run directory may mix separators, and the paths Core hands over do not.
    $root=[IO.Path]::GetFullPath([IO.Path]::Combine($RunDirectory,'handler-options'))
    [void][IO.Directory]::CreateDirectory($root)
    $id='test-handler-options'
    # What the handler saw: the caller's runtime, and the runtime of the call it made.
    $seen=@{Served=0;Caller=$null;Inner=$null}
    Register-QuietHandler -Id $id -Definition @{
        Binary=[IO.Path]::GetFileNameWithoutExtension($Dotnet)
        VersionRange='*'
        Probe={'1.0'}
        TestVersion={param($version) $true}
        CallbackFactory={
            param($runtime)
            $trace=$seen
            $caller=$runtime
            $trace.Served++
            $trace.Caller=$runtime
            $options=@{
                RecordDelimiter='LF'
                Data=[Collections.Generic.List[string]]::new()
                OnOutput={param($event,$inner) $inner.Data.Add($event.Kind+':'+$event.Text);$caller.Emit('caller',$event.Text);$inner.Emit('inner',$event.Text)}.GetNewClosure()
                OnComplete={param($inner) $trace.Inner=$inner;,$inner.Data.ToArray()}.GetNewClosure()
            }
            # A handler passes on what it chooses to: here, the options the test names.
            foreach($name in $runtime.HandlerArguments.Forward){$options[$name]=$runtime.Request[$name]}
            @{Arguments=$runtime.HandlerArguments.Arguments;Options=$options}
        }
    }
    $serve={
        param([string[]]$Arguments,[string[]]$Forward,[object[]]$Options)
        quiet -AsObject @Options -HandlerId $id -HandlerArguments @{Arguments=$Arguments;Forward=$Forward} $Dotnet
    }
    $lines=@($Fixture,'chunks','41',"alpha`nbeta")
    $read='Text:alpha|Text:beta'
    try{
        # Applied by Core to the caller's call: its context, its listeners, its collected events and its delivery.
        # The call the handler makes inherits the context, and no listener: what it emits itself is heard by nobody.
        $heard=[Collections.Generic.List[string]]::new()
        $applied=& $serve $lines @() @('-Context','ctx','-CollectEvents','-Listeners',{param($event,$runtime) $heard.Add($event.Type+'='+$event.Data)})
        Assert-QuietEqual $applied.Outcome Success
        Assert-QuietEqual (@($applied.Data) -join '|') $read 'What the handler returned'
        Assert-QuietEqual $applied.Context ctx 'The context of a handler-served call'
        Assert-QuietEqual $seen.Inner.Context ctx 'The context of a call the handler made'
        Assert-QuietEqual ($heard -join '|') 'caller=alpha|caller=beta' 'What the listeners of a handler-served call heard'
        Assert-QuietEqual (@($applied.Events|ForEach-Object {$_.Type+'='+$_.Data}) -join '|') 'caller=alpha|caller=beta' 'The events of a handler-served call'
        $json=(quiet -AsJson -HandlerId $id -HandlerArguments @{Arguments=$lines;Forward=@()} $Dotnet) -join "`n"
        if(!$json.Contains('Text:alpha',[StringComparison]::Ordinal)){throw "The JSON delivery of a handler-served call: $json"}

        # Lifted by the caller and applied by Core: the output budgets. The handler and the call it makes read the choice,
        # and the delivery hands over every item and every character of what the handler returned.
        Assert-QuietEqual ([string]$seen.Caller.NoBudget+'|'+[string]$seen.Inner.NoBudget) 'False|False' 'A call that lifts no budget told its handler that it does'
        $long='w'*3000
        $many=(-join @(1..600|ForEach-Object {'line-{0:d4}{1}' -f $_,"`n"}))+$long+"`n"
        $fed=@{Arguments=@($Fixture,'copy');Forward=@('InputText')}
        $whole=& $serve $fed.Arguments $fed.Forward @('-InputText',$many,'-NoBudget')
        Assert-QuietEqual $whole.Outcome Success
        Assert-QuietEqual ([string]$seen.Caller.NoBudget+'|'+[string]$seen.Inner.NoBudget) 'True|True' 'What a handler and its call read of -NoBudget'
        Assert-QuietEqual @($whole.Data).Count 601 'What the handler read of 601 lines'
        foreach($format in 'AsJson','AsYaml'){
            $delivery=@(('-'+$format),'-HandlerId',$id,'-HandlerArguments',$fed,'-InputText',$many)
            $cut=(quiet @delivery $Dotnet) -join "`n"
            if(!$cut.Contains('line-0001',[StringComparison]::Ordinal) -or $cut.Contains('line-0600',[StringComparison]::Ordinal) -or $cut.Contains($long,[StringComparison]::Ordinal)){throw "A -$format delivery under its budgets handed over what they bound: $($cut.Length) characters."}
            $all=(quiet @delivery -NoBudget $Dotnet) -join "`n"
            $missing=@(1..600|Where-Object {!$all.Contains(('Text:line-{0:d4}' -f $_),[StringComparison]::Ordinal)})
            if($missing.Count -or !$all.Contains('Text:'+$long,[StringComparison]::Ordinal)){throw "A -$format delivery without a budget lost $($missing.Count) of 600 lines, or cut the long one."}
            # A budget is set or lifted, never both.
            foreach($budget in 'MaxItems','MaxOutputBytes'){
                $refused=try{$null=quiet @delivery ('-'+$budget) 64 -NoBudget $Dotnet;'accepted'}catch{$_.Exception.Message}
                Assert-QuietEqual $refused 'NoBudgetConflict: -NoBudget lifts -MaxItems and -MaxOutputBytes. Set the budgets or lift them, not both.' "-NoBudget with -$budget"
            }
        }
        # The same choice exists after the call, on the result a caller kept.
        $later=ConvertTo-QuietJson $whole -NoBudget
        if(!$later.Contains('Text:line-0600',[StringComparison]::Ordinal) -or !$later.Contains('Text:'+$long,[StringComparison]::Ordinal)){throw 'ConvertTo-QuietJson -NoBudget cut a result.'}
        if((ConvertTo-QuietJson $whole).Contains('Text:line-0600',[StringComparison]::Ordinal)){throw 'ConvertTo-QuietJson handed over an item beyond its budget.'}

        # Handed by Core to every call of the handler: the executable, the environment and, unless the handler names another, the working directory.
        $place=[IO.Path]::Combine($root,'place')
        [void][IO.Directory]::CreateDirectory($place)
        $handed=& $serve $lines @() @('-WorkingDirectory',$place,'-Environment',@{QUIET_HANDLER_OPTION='set'})
        Assert-QuietEqual $handed.Outcome Success
        Assert-QuietEqual $seen.Caller.Request.WorkingDirectory $place 'The working directory the handler reads'
        Assert-QuietEqual $seen.Inner.Request.WorkingDirectory $place 'The working directory of a call the handler made'
        Assert-QuietEqual $seen.Inner.Request.Environment['QUIET_HANDLER_OPTION'] set 'The environment of a call the handler made'
        Assert-QuietEqual $seen.Inner.Request.FilePath $seen.Caller.Request.FilePath 'The executable of a call the handler made'

        # Left to the handler: it reads the caller's value in the request, and its call has it only when the handler passes it on.
        $left=[ordered]@{TimeoutSeconds=77;DrainTimeoutSeconds=9;MaxRecordBytes=2048;StdOutEncoding='Bytes';SuccessExitCodes=@(0,3)}
        foreach($name in $left.Keys){
            $option=@(('-'+$name),$left[$name])
            $expected=@($left[$name]) -join ','
            $ignored=& $serve $lines @() $option
            Assert-QuietEqual $ignored.Outcome Success "A handler-served call with -$name"
            Assert-QuietEqual (@($seen.Caller.Request[$name]) -join ',') $expected "What the handler reads of -$name"
            if((@($seen.Inner.Request[$name]) -join ',') -ceq $expected){throw "-$name reached a call of a handler that did not pass it on."}
            $passed=& $serve $lines @($name) $option
            Assert-QuietEqual $passed.Outcome Success "A handler-served call whose handler passes -$name on"
            Assert-QuietEqual (@($seen.Inner.Request[$name]) -join ',') $expected "-$name passed on by the handler"
        }
        # The same for input and for framing: a tool that copies its input reads none the handler did not pass on,
        # and the handler's call is framed as the handler asked.
        $copy=@($Fixture,'copy')
        $unfed=& $serve $copy @() @('-InputText',"typed`n")
        Assert-QuietEqual (@($unfed.Data) -join '|') '' 'Input the handler did not pass on'
        $fed=& $serve $copy @('InputText') @('-InputText',"typed`n")
        Assert-QuietEqual (@($fed.Data) -join '|') 'Text:typed' 'Input the handler passed on'
        $framed=& $serve $lines @() @('-RecordDelimiter','CRLF')
        Assert-QuietEqual (@($framed.Data) -join '|') $read 'The framing of a call the handler made'

        # An analysis callback of the caller takes the direct path: the handler is not asked.
        $served=$seen.Served
        $direct=quiet -AsObject -HandlerId $id -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($event,$runtime) $runtime.Data.Add($event.Text)} -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -FilePath $Dotnet -ArgumentList $lines
        Assert-QuietEqual (-join @($direct.Data)) "alpha`nbeta" 'What a direct call read'
        Assert-QuietEqual $direct.Summary 'Native command processed.'
        Assert-QuietEqual $seen.Served $served 'A call with a callback of its own asked the handler'

        # Not served: a capture. The call succeeds, and its capture holds nothing of what the handler's calls read.
        $kept=& $serve $lines @() @('-Recall')
        Assert-QuietEqual $kept.Outcome Success
        Assert-QuietEqual (@($kept.Data) -join '|') $read
        if(@($kept.Recall.Events).Count -ne 0 -or $kept.Recall.SourceComplete){throw 'A handler-served call captured output in memory: the option table of docs/README-streaming.md says that it does not.'}
        $saved=& $serve $lines @() @('-SaveRecall','-RecallRoot',[IO.Path]::Combine($root,'recalls'))
        Assert-QuietEqual $saved.Outcome Success
        if(@($saved.Recall.Events).Count -ne 0 -or $saved.Recall.SourceComplete){throw 'A handler-served call recorded output: the option table of docs/README-streaming.md says that it does not.'}

        # Refused: a reusable script, which runs a callback of the caller.
        $refusal=try{$null=quiet -Script ([IO.Path]::Combine($root,'served.ps1')) -AsObject -HandlerId $id $Dotnet;'accepted'}catch{$_.Exception.Message}
        Assert-QuietEqual $refusal 'QuietScriptCallbackRequired'
    }finally{Unregister-QuietHandler -Id $id}
}
