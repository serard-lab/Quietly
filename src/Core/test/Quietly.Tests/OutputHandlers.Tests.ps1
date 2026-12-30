#requires -Version 7.7
Set-StrictMode -Version Latest
function Test-QuietOutputHandlers {
    <#
    .SYNOPSIS
    Checks through the public commands that the output handlers registered for a binary rewrite each record before the redaction, the log, the capture, the callbacks of the caller and the call of a handler read it.
    .DESCRIPTION
    The section "Decode output before it is read" of docs/README-streaming.md states these outcomes.
    .PARAMETER Fixture
    Built native-process test fixture.
    .PARAMETER Dotnet
    Runtime executable for the fixture.
    .PARAMETER RunDirectory
    Owned report directory that receives the log.
    #>
    param([string]$Fixture,[string]$Dotnet,[string]$RunDirectory)

    $root=[IO.Path]::Combine($RunDirectory,'output-handlers')
    [void][IO.Directory]::CreateDirectory($root)
    $utf8=[Text.UTF8Encoding]::new($false)
    $binary=[IO.Path]::GetFileNameWithoutExtension($Dotnet)
    $suffix=[guid]::NewGuid().ToString('N').Substring(0,8)
    $decode="test-decode-$suffix";$mark="test-mark-$suffix";$served="test-served-$suffix"
    # What the second handler read: the record the first one produced, and the record as the tool wrote it.
    $seen=[Collections.Generic.List[string]]::new()
    $collect={param($event,$runtime) $runtime.Data.Add($event.Stream+'='+$event.Text)}
    $report={param($runtime) ,@($runtime.Data.ToArray()+('handlers='+($runtime.OutputHandlers -join ',')))}
    # The tool writes a name percent-encoded, as another tool quotes or escapes one.
    $text="name=St%C3%A9phane`nplain`n"
    try{
        Register-QuietOutputHandler -Handler $decode -Binary $binary -VersionRange 'any' -StdOut {param($event,$runtime) [uri]::UnescapeDataString($event.Text)}
        Register-QuietOutputHandler -Handler $mark -Binary $binary -Match {param($request,$runtime) $request.ArgumentList -ccontains 'chunks'} -StdOut {param($event,$runtime) $seen.Add($event.Text+'<'+$event.Original.Text)}.GetNewClosure()
        $listed=@(Get-QuietOutputHandler $binary|Where-Object Id -In $decode,$mark|ForEach-Object {$_.Id+':'+($_.Streams -join '+')+':'+$_.VersionRange})
        Assert-QuietEqual ($listed -join '|') "${decode}:StdOut:any|${mark}:StdOut:" 'The registered output handlers'

        # In order, each on what the one before produced: the caller reads the decoded record.
        $plain=quiet -AsObject -RecordDelimiter LF -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect -OnComplete $report -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','41',$text)
        Assert-QuietEqual $plain.Outcome Success
        Assert-QuietEqual (@($plain.Data) -join '|') "stdout=name=Stéphane|stdout=plain|handlers=$decode,$mark" 'What a call read through its output handlers'
        Assert-QuietEqual ($seen -join '|') 'name=Stéphane<name=St%C3%A9phane|plain<plain' 'What the second output handler read'

        # Under a redaction the decoded record is masked before anything else reads it: the next handler, the callback, the log and the capture.
        $seen.Clear()
        $log=[IO.Path]::Combine($root,'redacted.log')
        $register={param($event,$runtime) if($event.Stream -ceq 'command'){$runtime.Redact('Stéphane','name')}}
        $redacted=quiet -AsObject -Redact $register -Recall -LogFile $log -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect -OnComplete $report -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','42',$text)
        Assert-QuietEqual $redacted.Outcome Success
        Assert-QuietEqual (@($redacted.Data) -join '|') "stdout=name=[REDACTED:name]|stdout=plain|handlers=$decode,$mark" 'What a redacted call read through its output handlers'
        Assert-QuietEqual ($seen -join '|') 'name=[REDACTED:name]<name=St%C3%A9phane|plain<plain' 'What the second output handler read under a redaction'
        Assert-QuietEqual ([IO.File]::ReadAllText($log,$utf8)) "name=[REDACTED:name]`nplain`n" 'The log of decoded records'
        Assert-QuietEqual ($utf8.GetString([byte[]]@($redacted.Recall.Events|ForEach-Object {$_.Bytes}))) "name=[REDACTED:name]`nplain`n" 'The capture of decoded records'
        Assert-QuietEqual $redacted.Redaction.Labels['name'] 1 'Markers written in decoded records'
        $json=(quiet -AsJson -Redact $register -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect -OnComplete $report -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','43',$text)) -join "`n"
        if($json -cmatch 'St(é|\\u00e9)phane' -or !$json.Contains('[REDACTED:name]',[StringComparison]::Ordinal)){throw "The delivery of decoded records: $json"}

        # A capture of raw output keeps what the tool wrote, and its replay runs no output handler: the tool is not there to be probed or matched.
        $seen.Clear()
        $raw=quiet -AsObject -Recall -RecordDelimiter LF -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect -OnComplete $report -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','44',$text)
        Assert-QuietEqual ($utf8.GetString([byte[]]@($raw.Recall.Events|ForEach-Object {$_.Bytes}))) $text 'The capture of raw output'
        $seen.Clear()
        $again=Invoke-QuietRecall $raw.Recall -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect -OnComplete $report
        Assert-QuietEqual (@($again.Data) -join '|') 'stdout=name=St%C3%A9phane|stdout=plain|handlers=' 'What a replay read'
        Assert-QuietEqual $seen.Count 0 'Output handlers run by a replay'

        # Without framing there is no record to hand over: the caller reads the blocks as the tool wrote them.
        $blocks=quiet -AsObject -Data ([Text.StringBuilder]::new()) -OnOutput {param($event,$runtime) [void]$runtime.Data.Append($event.Text)} -OnComplete {param($runtime) $runtime.Data.ToString()} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','45',$text)
        Assert-QuietEqual $blocks.Data $text 'What an unframed call read'
        Assert-QuietEqual $seen.Count 0 'Output handlers run on an unframed stream'

        # A handler serves the call: the call it makes for it runs the tool, and that is the one the output handlers read.
        Register-QuietHandler -Id $served -Definition @{
            Binary=$binary;VersionRange='*';Probe={'1.0'};TestVersion={param($version) $true}
            CallbackFactory={param($runtime) @{Arguments=$runtime.HandlerArguments;Options=@{RecordDelimiter='LF';Data=[Collections.Generic.List[string]]::new();OnOutput={param($event,$inner) $inner.Data.Add($event.Text)};OnComplete={param($inner) ,@($inner.Data.ToArray()+('handlers='+($inner.OutputHandlers -join ',')))}}}}
        }
        $through=quiet -AsObject -HandlerId $served -HandlerArguments @($Fixture,'chunks','46',$text) $Dotnet
        Assert-QuietEqual $through.Outcome Success
        Assert-QuietEqual (@($through.Data) -join '|') "name=Stéphane|plain|handlers=$decode,$mark" 'What the call of a handler read through the output handlers'

        # A handler that fails stops the analysis: its record reaches neither the callback nor the log, and the outcome says so.
        Unregister-QuietOutputHandler -Handler $mark
        Register-QuietOutputHandler -Handler $mark -Binary $binary -StdOut {param($event,$runtime) if($event.Text -ceq 'plain'){throw 'no plain record'}}
        $failed=quiet -AsObject -RecordDelimiter LF -LogFile ([IO.Path]::Combine($root,'failed.log')) -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','47',$text)
        Assert-QuietEqual $failed.Outcome Failed
        Assert-QuietEqual $failed.Completeness.Analysis $false
        Assert-QuietEqual (@($failed.Error|ForEach-Object {$_.Code+':'+$_.Message}) -join '; ') "OutputHandlerFailed:${mark}: no plain record" 'The diagnostic of a failed output handler'
        Assert-QuietEqual ([IO.File]::ReadAllText([IO.Path]::Combine($root,'failed.log'),$utf8)) "name=Stéphane`n" 'The log after an output handler failed'
    }finally{
        Unregister-QuietOutputHandler -Handler $decode
        Unregister-QuietOutputHandler -Handler $mark
        Unregister-QuietHandler -Id $served
    }
    $left=@(Get-QuietOutputHandler $binary|Where-Object Id -In $decode,$mark)
    Assert-QuietEqual $left.Count 0 'Output handlers left after they were removed'
}
