#requires -Version 7.7
Set-StrictMode -Version Latest
function Test-QuietRedaction {
    <#
    .SYNOPSIS
    Checks through the public command that a value registered by -Redact reaches no callback, log, diagnostic, delivery or nested call, whatever cuts, frames or ends the lines of the output.
    .PARAMETER Fixture
    Built native-process test fixture.
    .PARAMETER Dotnet
    Runtime executable for the fixture.
    .PARAMETER RunDirectory
    Owned report directory that receives the logs.
    #>
    param([string]$Fixture,[string]$Dotnet,[string]$RunDirectory)

    $utf8=[Text.UTF8Encoding]::new($false)
    $root=[IO.Path]::Combine($RunDirectory,'redaction')
    [void][IO.Directory]::CreateDirectory($root)
    $serial=@{Value=0}
    $newLog={$serial.Value++;[IO.Path]::Combine($root,('log-{0}.log' -f $serial.Value))}
    $collect={param($event,$runtime) $runtime.Data.Add($event.Stream+'='+$event.Text)}
    $problems={param($result) (@($result.Error)|ForEach-Object {$_.Code+':'+$_.Message}) -join '; '}

    # Canary: one planted value, registered on the command line, and every text the call hands out is searched for it.
    $canary='K4nar1-Ünï-🙂-9f'
    $mark='[REDACTED:token]'
    $spoken="user=alice token=$canary`nagain $canary and ${canary}tail`nlast line"
    $masked=$spoken.Replace($canary,$mark)
    $register={param($event,$runtime) if($event.Stream -ceq 'command'){$runtime.Redact($canary,'token')}}
    $hidden={
        param([string]$Where,[string]$Text)
        if($Text.Contains($canary,[StringComparison]::Ordinal)){throw "The redacted value is shown in $Where."}
        if(!$Text.Contains($mark,[StringComparison]::Ordinal)){throw "Nothing was redacted in $Where."}
    }

    # The fixture flushes one to seven bytes at a time, so the value is cut by the native blocks.
    $log=& $newLog
    $seen=[Collections.Generic.List[string]]::new()
    $result=quiet -AsObject -Redact $register -LogFile $log -Data $seen -OnOutput $collect -OnStdOut {param($event,$runtime) $seen.Add('own='+$event.Text)} -OnComplete {param($runtime) $runtime.ArgvString} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','11',$spoken)
    if($result.Outcome -ne 'Success' -or $result.Error.Count -or !$result.Completeness.Analysis){throw ('A redacted call failed: '+$result.Outcome+'; '+(& $problems $result))}
    $lines=$masked -split "`n"
    Assert-QuietEqual ($seen -join [char]0x1F) (@(foreach($line in $lines){"stdout=$line";"own=$line"}) -join [char]0x1F) 'The records of a redacted call'
    Assert-QuietEqual ([IO.File]::ReadAllText($log)) $masked 'The log of a redacted call'
    & $hidden 'the command line of the runtime' ([string]$result.Data)
    & $hidden 'the result' ([pscustomobject]@{Data=$result.Data;Error=$result.Error;Summary=$result.Summary;Redaction=$result.Redaction}|ConvertTo-Json -Depth 6)
    # The command line and three lines were read; three values were replaced in the output, none counted for the command line.
    Assert-QuietEqual $result.Redaction.Records 4 'Records of a redacted call'
    Assert-QuietEqual $result.Redaction.Replacements 3 'Replacements of a redacted call'
    Assert-QuietEqual (@($result.Redaction.Labels.Keys) -join ',') 'token' 'Labels of a redacted call'
    Assert-QuietEqual $result.Redaction.Labels['token'] 3 'Replacements under the label'
    if($null -ne (quiet -AsObject -OnOutput {param($event,$runtime)} -FilePath $Dotnet -ArgumentList @($Fixture,'emit','1')).PSObject.Properties['Redaction']){throw 'A call without -Redact reports a redaction.'}

    # Deliveries carry what the callbacks kept, and the diagnostics of a callback that quotes the value.
    $kept=@('-Redact',$register,'-Data',[Collections.Generic.List[string]]::new(),'-OnOutput',$collect,'-OnComplete',{param($runtime) ,$runtime.Data.ToArray()},'-FilePath',$Dotnet,'-ArgumentList',@($Fixture,'chunks','12',$spoken))
    & $hidden 'the JSON delivery' ((quiet -AsJson @kept) -join "`n")
    $kept[3]=[Collections.Generic.List[string]]::new()
    & $hidden 'the YAML delivery' ((quiet -AsYaml @kept) -join "`n")
    $failed=quiet -AsObject -Redact $register -OnOutput {param($event,$runtime) throw "cannot parse <$($event.Text)> of $canary"} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','13',$spoken)
    Assert-QuietEqual $failed.Outcome Failed
    Assert-QuietEqual (& $problems $failed) "OutputCallbackFailed:cannot parse <$($lines[0])> of $mark" 'The diagnostic of a callback that quotes the value'
    $delivered=try{(quiet -AsJson -Redact $register -OnOutput {param($event,$runtime) throw "cannot parse <$($event.Text)> of $canary"} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','14',$spoken)) -join "`n"}catch{$_.Exception.Message}
    & $hidden 'the delivery of a failed call' $delivered

    # Streams without records, as bytes: the blocks are masked before the callback, on both streams.
    $raw=quiet -AsObject -Redact $register -StdOutEncoding Bytes -StdErrEncoding Bytes -InputBytes $utf8.GetBytes($spoken) -Data ([IO.MemoryStream]::new()) -OnOutput {param($event,$runtime) $runtime.Data.Write($event.Bytes,0,$event.Bytes.Length)} -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -FilePath $Dotnet -ArgumentList @($Fixture,'copy')
    Assert-QuietEqual $raw.Outcome Success
    Assert-QuietEqual $utf8.GetString([byte[]]$raw.Data) $masked 'Byte blocks of a redacted call'
    Assert-QuietEqual $raw.Redaction.Records 1 'A stream without records was read by the callback'

    # Property: values and plain text over separate alphabets, one value the start of another, cut anywhere by the tool.
    # Masking the whole text gives what the callbacks received, and the count of each label.
    $seed=20261229
    $random=[Random]::new($seed)
    $values=[ordered]@{'xyzé'='long';'xyz'='short';'🙂z'='face'}
    $pattern=(@($values.Keys)|ForEach-Object {[regex]::Escape($_)}) -join '|'
    $plain=@('a','bc','漢',' ','c a','-','')
    $registerAll={param($event,$runtime) if($event.Stream -ceq 'command'){foreach($value in $values.Keys){$runtime.Redact($value,$values[$value])}}}
    foreach($round in 1..4){
        $lineCount=1+$random.Next(4)
        $text=(@(for($line=0;$line -lt $lineCount;$line++){
            $tokens=1+$random.Next(8)
            'k'+(-join @(for($token=0;$token -lt $tokens;$token++){if($random.Next(3)){$plain[$random.Next($plain.Count)]}else{@($values.Keys)[$random.Next($values.Count)]}}))
        })) -join "`n"
        $counts=@{long=0;short=0;face=0}
        $expected=[regex]::Replace($text,$pattern,[Text.RegularExpressions.MatchEvaluator]{param($match) $label=$values[$match.Value];$counts[$label]++;"[REDACTED:$label]"})
        $total=$counts.long+$counts.short+$counts.face
        foreach($framed in $false,$true){
            $where="seed $seed, round $round, $(if($framed){'lines'}else{'chunks'}), text <$text>"
            $options=if($framed){@{RecordDelimiter='LF'}}else{@{RecordDelimiter='LF';StdOutEncoding='Bytes'}}
            $log=& $newLog
            # A block of bytes can end inside a character: the blocks are joined before they are read as text.
            $blocks=[IO.MemoryStream]::new()
            $run=quiet -AsObject @options -Redact $registerAll -LogFile $log -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($event,$runtime) if($event.Kind -ceq 'Bytes'){$blocks.Write($event.Bytes,0,$event.Bytes.Length)}else{$runtime.Data.Add($event.Text)}} -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks',[string]($seed+$round),$text)
            if($run.Outcome -ne 'Success'){throw ("A redacted call failed, ${where}: "+(& $problems $run))}
            Assert-QuietEqual $(if($framed){@($run.Data) -join "`n"}else{$utf8.GetString($blocks.ToArray())}) $expected "What the callbacks received, $where"
            Assert-QuietEqual ([IO.File]::ReadAllText($log)) $expected "The log, $where"
            Assert-QuietEqual $run.Redaction.Replacements $total "Replacements, $where"
            foreach($label in $counts.Keys){Assert-QuietEqual $run.Redaction.Labels[$label] $counts[$label] "Replacements under $label, $where"}
            Assert-QuietEqual $run.Redaction.Records $(if($framed){1+$lineCount}else{1}) "Records, $where"
        }
    }

    # Line endings: the same lines ended by LF, by CRLF or by both give the same records, masks and counts.
    # A value of two lines is registered once and masked however its line break is written.
    $pairs=[ordered]@{'xyz'='word';"first`nsecond"='pair'}
    $registerPairs={param($event,$runtime) if($event.Stream -ceq 'command'){foreach($value in $pairs.Keys){$runtime.Redact($value,$pairs[$value])}}}
    $source=@('one xyz','first','second','two','xyz first','second!')
    $variants=[ordered]@{
        Lf=(-join @(foreach($line in $source){$line+"`n"}))
        CrLf=(-join @(foreach($line in $source){$line+"`r`n"}))
        Mixed="one xyz`r`nfirst`nsecond`r`ntwo`nxyz first`r`nsecond!`n"
    }
    foreach($name in $variants.Keys){
        $log=& $newLog
        $ended=quiet -AsObject -Redact $registerPairs -LogFile $log -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($event,$runtime) $runtime.Data.Add($event.Text)} -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks',[string]($seed+10),[string]$variants[$name])
        Assert-QuietEqual $ended.Outcome Success
        Assert-QuietEqual (@($ended.Data) -join [char]0x1F) (@('one [REDACTED:word]','[REDACTED:pair]','two','[REDACTED:word] [REDACTED:pair]!') -join [char]0x1F) "Records of lines ended by $name"
        Assert-QuietEqual ($ended.Redaction.Labels['word'],$ended.Redaction.Labels['pair'] -join ',') '2,2' "Counts of lines ended by $name"
        # The log keeps the line endings the tool wrote, around the masks.
        Assert-QuietEqual ([IO.File]::ReadAllText($log)) ([regex]::Replace([string]$variants[$name],"first\r?\nsecond",'[REDACTED:pair]').Replace('xyz','[REDACTED:word]')) "The log of lines ended by $name"
    }
    # CRLF is strict: a line feed alone is content of the record, masked like the rest.
    $strict=quiet -AsObject -Redact $registerPairs -RecordDelimiter CRLF -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($event,$runtime) $runtime.Data.Add($event.Text)} -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -InputBytes $utf8.GetBytes("a xyz`nb`r`nc") -FilePath $Dotnet -ArgumentList @($Fixture,'copy')
    Assert-QuietEqual (@($strict.Data) -join [char]0x1F) ("a [REDACTED:word]`nb",'c' -join [char]0x1F) 'Records ended by CRLF only'

    # Sticky: a value registered while a record is read is masked in that record and everywhere after it,
    # also in the command line and in a later diagnostic. What was handed out before is not taken back.
    $late='Zq7-late'
    $story="one $late`ntwo`nreveal=$late`nfour $late`nfive"
    $lines=[Collections.Generic.List[string]]::new()
    $sticky=quiet -AsObject -Redact {param($event,$runtime) if($event.Text -match '^reveal=(.+)$'){$runtime.Redact($Matches[1],'late')}} -OnOutput {
        param($event,$runtime)
        $lines.Add($event.Text)
        if($event.Text -ceq 'five'){$lines.Add($runtime.ArgvString);throw "ended with $late"}
    } -FilePath $Dotnet -ArgumentList @($Fixture,'chunks',[string]($seed+20),$story)
    Assert-QuietEqual ($lines[0..4] -join [char]0x1F) ("one $late",'two','reveal=[REDACTED:late]','four [REDACTED:late]','five' -join [char]0x1F) 'Records around a value registered on the third one'
    if($lines[5].Contains($late,[StringComparison]::Ordinal) -or !$lines[5].Contains('[REDACTED:late]',[StringComparison]::Ordinal)){throw 'The command line shows a value registered later.'}
    Assert-QuietEqual (& $problems $sticky) 'OutputCallbackFailed:ended with [REDACTED:late]' 'A diagnostic after a value was registered'

    # Fail closed: a callback that throws or emits stops the analysis; its record reaches nothing and its message is withheld.
    $read={
        param([scriptblock]$Redact)
        quiet -AsObject -Redact $Redact -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -InputBytes $utf8.GetBytes("one`ntwo`nthree`n") -FilePath $Dotnet -ArgumentList @($Fixture,'copy')
    }
    $thrown=& $read {param($event,$runtime) if($event.Text -ceq 'two'){throw "saw $($event.Text)"}}
    if($thrown.Outcome -ne 'Failed' -or $thrown.Completeness.Analysis -or !$thrown.Completeness.Source){throw 'A failed redaction callback was not reported.'}
    Assert-QuietEqual (@($thrown.Data) -join ',') 'stdout=one' 'Records after a failed redaction callback'
    Assert-QuietEqual (@($thrown.Error|ForEach-Object {$_.Code+'/'+$_.Phase}) -join ',') 'RedactCallbackFailed/Redact'
    if($thrown.Error[0].Message -notmatch '^RuntimeException at script line \d+; its message is withheld\.$'){throw "The diagnostic of a failed redaction callback: $($thrown.Error[0].Message)"}
    # On the command line the call stops before the tool starts.
    $early=& $read {param($event,$runtime) throw "no $($event.Text)"}
    if($early.Outcome -ne 'Failed' -or $null -ne $early.ExitCode -or @($early.Data).Count -or $early.Error[0].Code -cne 'RedactCallbackFailed'){throw 'A redaction callback that failed on the command line let the tool run.'}
    Assert-QuietEqual (& $problems (& $read {param($event,$runtime) 'noise'})) 'RedactCallbackFailed:CallbackUnexpectedOutput'
    foreach($refusal in @(
        @{Value='x';Label='bad label';Code='InvalidRedactionLabel: use 1 to 64 letters, digits, underscores, dots or hyphens.'}
        @{Value='x';Label='';Code='InvalidRedactionLabel: use 1 to 64 letters, digits, underscores, dots or hyphens.'}
        @{Value='x';Label=('l'*65);Code='InvalidRedactionLabel: use 1 to 64 letters, digits, underscores, dots or hyphens.'}
        @{Value='';Label='ok';Code='InvalidRedactionValue: an empty value cannot be redacted.'}
        @{Value='REDACTED';Label='ok';Code='InvalidRedactionValue: the value occurs inside a redaction marker.'}
    )){
        $refused=& $read {param($event,$runtime) $runtime.Redact($refusal.Value,$refusal.Label)}
        Assert-QuietEqual (& $problems $refused) ('RedactCallbackFailed:'+$refusal.Code) "Redact('$($refusal.Value)','$($refusal.Label)')"
    }
    $twice=& $read {param($event,$runtime) $runtime.Redact('one','first');$runtime.Redact('one','second')}
    Assert-QuietEqual (& $problems $twice) 'RedactCallbackFailed:InvalidRedactionLabel: the value is already redacted under another label.'
    $crowded=& $read {param($event,$runtime) foreach($index in 0..256){$runtime.Redact("value-$index",'bulk')}}
    Assert-QuietEqual (& $problems $crowded) 'RedactCallbackFailed:RedactionLimitExceeded: a call redacts at most 256 values and 65536 bytes.'
    # Outside a redaction there is nothing to register with.
    $outside=quiet -AsObject -OnOutput {param($event,$runtime) $runtime.Redact('x','y')} -FilePath $Dotnet -ArgumentList @($Fixture,'emit','1')
    if($outside.Error[0].Code -cne 'OutputCallbackFailed' -or !$outside.Error[0].Message.Contains('RedactUnavailable: pass -Redact to the call.',[StringComparison]::Ordinal)){throw "Redact outside a redaction: $(& $problems $outside)"}
    # Refusals of the option itself, before anything runs.
    $ran=@{Count=0}
    $option={
        param([object[]]$Options)
        try{$null=quiet -AsObject @Options -OnComplete {param($runtime) $ran.Count++};'accepted'}catch{$_.Exception.Message}
    }
    $tool=@('-FilePath',$Dotnet,'-ArgumentList',@($Fixture,'emit','1'))
    Assert-QuietEqual (& $option (@('-Redact','text')+$tool)) 'CallbackMustBeScriptBlock: Redact'
    Assert-QuietEqual (& $option @('-RecallId','absent','-Redact',$register)) 'RecallReplayCannotExecute'
    Assert-QuietEqual $ran.Count 0 'A refused redaction still ran the tool'

    # Captures: a redacted call retains the redacted records it handed on, never a native block. The memory capture,
    # the manifest, the journal, the ZIP and an exported copy are searched, and a replay reads the same records again.
    $store=[IO.Path]::Combine($root,'recalls')
    $seen=[Collections.Generic.List[string]]::new()
    $captured=quiet -AsObject -Redact $register -Recall -SaveRecall -RecallRoot $store -Zip -Data $seen -OnOutput $collect -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','15',$spoken)
    if($captured.Outcome -ne 'Success'){throw ('A redacted call with a capture failed: '+(& $problems $captured))}
    $capture=$captured.Recall
    if(!$capture.Redacted -or !$capture.SourceComplete -or !$capture.MemoryCapture.Redacted){throw 'The capture of a redacted call does not say that it is redacted and complete.'}
    Assert-QuietEqual $capture.Redactions 3 'Markers counted by a redacted capture'
    Assert-QuietEqual $capture.MemoryCapture.Redactions 3 'Markers counted by the memory view of a redacted capture'
    & $hidden 'the command line of the capture' $capture.ArgvString
    foreach($view in $capture,$capture.MemoryCapture){
        $content=[IO.MemoryStream]::new()
        foreach($item in $view.Events){$bytes=$item.Bytes;$content.Write($bytes,0,$bytes.Length)}
        Assert-QuietEqual $utf8.GetString($content.ToArray()) $masked 'The events of a redacted capture'
    }
    $export=[IO.Path]::Combine($root,'exported')
    Export-QuietRecall $capture $export
    # Each byte read as one character, so the search is on the bytes of the files.
    $needle=[Text.Encoding]::Latin1.GetString($utf8.GetBytes($canary))
    $files=@([IO.Directory]::GetFiles($store,'*',[IO.SearchOption]::AllDirectories))+@([IO.Directory]::GetFiles($export))
    if(@($files|Where-Object {$_.EndsWith('manifest.json',[StringComparison]::Ordinal)}).Count -ne 2 -or @($files|Where-Object {$_.EndsWith('.zip',[StringComparison]::Ordinal)}).Count -ne 1){throw ('The files of a redacted capture: '+($files -join ', '))}
    foreach($file in $files){
        if($file.EndsWith('.zip',[StringComparison]::Ordinal)){continue}
        if([Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($file)).Contains($needle,[StringComparison]::Ordinal)){throw "The redacted value was written to $file."}
    }
    foreach($manifest in $files|Where-Object {$_.EndsWith('manifest.json',[StringComparison]::Ordinal)}){
        $stated=[IO.File]::ReadAllText($manifest)|ConvertFrom-Json
        if($stated.Version -ne 5 -or $stated.Redacted -ne $true -or $stated.Redactions -ne 3){throw "The manifest $manifest does not state the redaction."}
        & $hidden "the manifest $manifest" $stated.ArgvString
    }
    $imported=Import-QuietRecall ([IO.Path]::Combine($store,$capture.RecallId+'.zip')) -RecallRoot ([IO.Path]::Combine($root,'imported'))
    if(!$imported.Redacted -or $imported.Redactions -ne 3){throw 'A redacted capture lost its flag or its count in a ZIP.'}
    $again=Invoke-QuietRecall $imported -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect
    Assert-QuietEqual ($again.Data -join [char]0x1F) ($seen -join [char]0x1F) 'The replay of a redacted capture'
    # A value registered by the record that shows it is not in the capture either, though its native block was read before.
    $revealed=quiet -AsObject -Redact {param($event,$runtime) if($event.Text -match '^reveal=(.+)$'){$runtime.Redact($Matches[1],'late')}} -Recall -OnOutput {param($event,$runtime)} -InputBytes $utf8.GetBytes("reveal=$late`r`nsaid $late`n") -FilePath $Dotnet -ArgumentList @($Fixture,'copy')
    Assert-QuietEqual ($utf8.GetString([byte[]]@($revealed.Recall.Events|ForEach-Object {$_.Bytes}))) "reveal=[REDACTED:late]`r`nsaid [REDACTED:late]`n" 'The capture of a value registered by its own record'
    Assert-QuietEqual $revealed.Recall.Redactions 2 'Markers of a value registered by its own record'
    # A capture taken without -Redact is raw output and says so.
    $plain=quiet -AsObject -Recall -OnOutput {param($event,$runtime)} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','16',$spoken)
    if($plain.Recall.Redacted -or $null -ne $plain.Recall.Redactions){throw 'A capture of raw output says that it is redacted.'}

    # A reusable script keeps the callback: each run redacts again, and logs beside whoever runs it.
    $place=[IO.Path]::Combine($root,'caller place')
    [void][IO.Directory]::CreateDirectory($place)
    $script=quiet -Script ([IO.Path]::Combine($root,'redacted.ps1')) -AsObject -Redact {param($event,$runtime) if($event.Stream -ceq 'command'){$runtime.Redact('err','stream')}} -LogFile redacted.log -OnOutput {param($event,$runtime)} -FilePath $Dotnet -ArgumentList @($Fixture,'terminal')
    Push-Location -LiteralPath $place
    try{
        foreach($pass in 1,2){
            $scripted=& $script.FullName
            Assert-QuietEqual $scripted.Outcome Success
            Assert-QuietEqual $scripted.Redaction.Replacements 1 "Replacements of run $pass of a reusable script"
        }
    }finally{Pop-Location}
    $written=[IO.File]::ReadAllText([IO.Path]::Combine($place,'redacted.log'))
    if($written.Contains('err',[StringComparison]::Ordinal)){throw 'A reusable script logged a redacted value.'}
    Assert-QuietEqual ([regex]::Matches($written,[regex]::Escape("[REDACTED:stream]`n")).Count) 2 'The log of a reusable script run twice'
    try{$null=quiet -Script ([IO.Path]::Combine($root,'bare.ps1')) -Redact $register -FilePath $Dotnet -ArgumentList @($Fixture,'emit','1');throw 'A script without a reader of the output was written.'}catch{Assert-QuietEqual $_.Exception.Message 'QuietScriptCallbackRequired'}

    # A handler serves the call: the calls it makes are redacted by Core before the handler reads them,
    # in lines, in unframed bytes and in an observation, and the log receives the masked business calls.
    $id='test-redaction'
    Register-QuietHandler -Id $id -Definition @{
        Binary=[IO.Path]::GetFileNameWithoutExtension($Dotnet)
        VersionRange='*'
        Probe={'1.0'}
        TestVersion={param($version) $true}
        Execute={
            param($runtime)
            $tool=$runtime.HandlerArguments.Fixture
            $text=$runtime.HandlerArguments.Spoken
            $heard=[Collections.Generic.List[string]]::new()
            $note={param($event,$inner) $heard.Add($(if($event.Kind -ceq 'Bytes'){[Text.Encoding]::UTF8.GetString($event.Bytes)}else{$event.Text})+'|'+$inner.ArgvString)}
            $null=$runtime.InvokeCompanionCommand(@{Arguments=@($tool,'chunks','21',$text);Options=@{RecordDelimiter='LF';OnOutput=$note}})
            $null=$runtime.InvokeCompanionCommand(@{Arguments=@($tool,'chunks','22',$text);Options=@{StdOutEncoding='Bytes';OnOutput=$note}})
            $null=$runtime.InvokeCompanionCommand(@{Arguments=@($tool,'chunks','23',$text);Options=@{Role='Observation';OnOutput=$note}})
            if($runtime.HandlerArguments.ContainsKey('Quote')){throw "handler stopped on $($runtime.HandlerArguments.Quote)"}
            ,$heard.ToArray()
        }
    }
    try{
        $log=& $newLog
        $served=quiet -AsObject -Redact {param($event,$runtime) if($event.Stream -ceq 'command'){$runtime.Redact($canary,'token')}} -LogFile $log -HandlerId $id -HandlerArguments @{Fixture=$Fixture;Spoken=$spoken} $Dotnet
        if($served.Outcome -ne 'Success' -or $served.Error.Count){throw ('A handler-served redacted call: '+$served.Outcome+'; '+(& $problems $served))}
        & $hidden 'what a handler received' (@($served.Data) -join "`n")
        Assert-QuietEqual ([IO.File]::ReadAllText($log)) ($masked+$masked) 'The log of a handler-served redacted call'
        # The command line of the caller and the three lines of the first call were read; each of the three calls wrote the value three times.
        Assert-QuietEqual $served.Redaction.Records 4 'Records of a handler-served redacted call'
        Assert-QuietEqual $served.Redaction.Replacements 9 'Replacements of a handler-served redacted call'
        # A handler that fails with the value in its message: the diagnostic of the caller's call is masked like any other.
        $stopped=quiet -AsObject -Redact $register -HandlerId $id -HandlerArguments @{Fixture=$Fixture;Spoken=$spoken;Quote=$canary} $Dotnet
        Assert-QuietEqual (& $problems $stopped) "InvocationFailed:handler stopped on $mark" 'The diagnostic of a handler that quotes the value'
    }finally{Unregister-QuietHandler -Id $id}

    # A handler plan can redact with a callback of its own: it runs after the caller's, on the same values. What the
    # handler emits, returns or reports was read masked, and its version probe is redacted like any other output.
    $planId='test-redaction-plan'
    $versions=[Collections.Generic.List[string]]::new()
    $probes=@{Count=0}
    Register-QuietHandler -Id $planId -Definition @{
        Binary=[IO.Path]::GetFileNameWithoutExtension($Dotnet)
        VersionRange='*'
        TestVersion={param($version) $versions.Add([string]$version);$true}
        ProbeFactory={
            param($runtime)
            $probes.Count++
            @{
                Arguments=@($Fixture,'chunks','25',"tool 1.0 of $canary")
                Options=@{Role='Probe';Data=[Text.StringBuilder]::new();OnOutput={param($event,$inner) [void]$inner.Data.Append($event.Text)};OnComplete={param($inner) $inner.Data.ToString()}}
            }
        }
        CallbackFactory={
            param($runtime)
            $caller=$runtime
            @{
                Arguments=@($runtime.HandlerArguments.Fixture,'chunks','24',$runtime.HandlerArguments.Spoken)
                Options=@{
                    Redact={param($event,$inner) if($event.Text -match 'user=(\w+)'){$inner.Redact($Matches[1],'user')}}
                    Data=[Collections.Generic.List[string]]::new()
                    OnOutput={
                        param($event,$inner)
                        $inner.Data.Add($event.Text)
                        $caller.Emit('line',$event.Text)
                        if($caller.HandlerArguments.ContainsKey('Quote') -and $event.Text -ceq 'last line'){throw "plan stopped on $($caller.HandlerArguments.Quote)"}
                    }.GetNewClosure()
                    OnComplete={param($inner) ,$inner.Data.ToArray()}
                }
            }
        }
    }
    try{
        $both=$masked.Replace('alice','[REDACTED:user]')
        $heard=[Collections.Generic.List[string]]::new()
        $planned=quiet -AsObject -CollectEvents -Redact $register -Listeners {param($event,$runtime) $heard.Add([string]$event.Data)} -HandlerId $planId -HandlerArguments @{Fixture=$Fixture;Spoken=$spoken} $Dotnet
        if($planned.Outcome -ne 'Success' -or $planned.Error.Count){throw ('A redacted call served by a plan: '+$planned.Outcome+'; '+(& $problems $planned))}
        Assert-QuietEqual (@($planned.Data) -join "`n") $both 'What a plan that redacts handed to its handler'
        Assert-QuietEqual ($heard -join "`n") $both 'What the listeners of a redacted handler-served call heard'
        Assert-QuietEqual (@($planned.Events|ForEach-Object {[string]$_.Data}) -join "`n") $both 'The events of a redacted handler-served call'
        # The command lines of the caller and of the plan, and the three lines of the plan's call. The probe frames no record.
        Assert-QuietEqual $planned.Redaction.Records 5 'Records of a call served by a plan that redacts'
        Assert-QuietEqual ($planned.Redaction.Labels['token'],$planned.Redaction.Labels['user'] -join ',') '4,1' 'Labels of a call served by a plan that redacts'
        # The probe printed the value: the handler read a masked version, which serves that call only.
        Assert-QuietEqual ($versions -join '|') "tool 1.0 of $mark" 'The version a redacted probe handed on'
        $again=quiet -AsObject -HandlerId $planId -HandlerArguments @{Fixture=$Fixture;Spoken='plain'} $Dotnet
        Assert-QuietEqual $again.Outcome Success
        $null=quiet -AsObject -HandlerId $planId -HandlerArguments @{Fixture=$Fixture;Spoken='plain'} $Dotnet
        Assert-QuietEqual ($versions -join '|') "tool 1.0 of $mark|tool 1.0 of $canary|tool 1.0 of $canary" 'The versions read after a masked probe'
        Assert-QuietEqual $probes.Count 2 'A masked version was kept, or a whole one was not'
        # Without a redaction of the caller the plan redacts its own call, and the caller's call reports none.
        $alone=quiet -AsObject -HandlerId $planId -HandlerArguments @{Fixture=$Fixture;Spoken=$spoken} $Dotnet
        Assert-QuietEqual (@($alone.Data) -join "`n") $spoken.Replace('alice','[REDACTED:user]') 'What a plan that redacts alone handed to its handler'
        if($null -ne $alone.PSObject.Properties['Redaction']){throw 'A call whose handler redacts reports a redaction of its own.'}
        # A parser of the plan that fails with the value in its message: the issue the caller reads is masked.
        $broken=quiet -AsObject -Redact $register -HandlerId $planId -HandlerArguments @{Fixture=$Fixture;Spoken=$spoken;Quote=$canary} $Dotnet
        Assert-QuietEqual $broken.Outcome Failed
        $issues=$broken.Execution.Issues|ConvertTo-Json -Depth 6 -Compress
        if($issues.Contains($canary,[StringComparison]::Ordinal) -or !$issues.Contains("plan stopped on $mark",[StringComparison]::Ordinal)){throw "The issue of a plan that quotes the value: $issues"}
    }finally{Unregister-QuietHandler -Id $planId}
}
