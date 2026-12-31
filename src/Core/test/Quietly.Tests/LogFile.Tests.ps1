#requires -Version 7.7
Set-StrictMode -Version Latest
function Test-QuietLogFile {
    <#
    .SYNOPSIS
    Checks through the public command that -LogFile keeps the bytes a tool wrote whatever frames them, changes nothing else of the call, and refuses a destination it cannot use.
    .PARAMETER Fixture
    Built native-process test fixture.
    .PARAMETER Dotnet
    Runtime executable for the fixture.
    .PARAMETER RunDirectory
    Owned report directory that receives the logs.
    #>
    param([string]$Fixture,[string]$Dotnet,[string]$RunDirectory)

    $utf8=[Text.UTF8Encoding]::new($false)
    $root=[IO.Path]::Combine($RunDirectory,'logfile')
    [void][IO.Directory]::CreateDirectory($root)
    $serial=@{Value=0}
    $newLog={$serial.Value++;[IO.Path]::Combine($root,('log-{0}.log' -f $serial.Value))}
    $logged={param([string]$Path)[Convert]::ToHexString([IO.File]::ReadAllBytes($Path))}
    $collect={
        param($event,$runtime)
        if($event.Stream -ne 'stdout'){return}
        $runtime.Data.Add($(if($event.Kind -ceq 'Bytes'){[Convert]::ToHexString($event.Bytes)}else{$event.Text}))
    }
    # The fixture copies its standard input, so the tool's output is exactly the given bytes.
    $read={
        param([byte[]]$Bytes,[hashtable]$Options)
        $result=quiet -AsObject @Options -InputBytes $Bytes -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -FilePath $Dotnet -ArgumentList @($Fixture,'copy')
        if($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis -or $result.Error.Count){throw ('LogFixtureFailed: '+$result.Outcome+'; '+(($result.Error|ForEach-Object {$_.Message}) -join '; '))}
        ,[string[]]$result.Data
    }
    $bytesMode=@{StdOutEncoding='Bytes';StdErrEncoding='Bytes'}
    $framings=@(
        @{Name='text chunks';Options=@{};Framed=$false}
        @{Name='LF records';Options=@{RecordDelimiter='LF'};Framed=$true}
        @{Name='CRLF records';Options=@{RecordDelimiter='CRLF'};Framed=$true}
        @{Name='text records on a byte';Options=@{RecordByte=48};Framed=$true}
        @{Name='byte blocks';Options=$bytesMode;Framed=$false}
        @{Name='byte records';Options=$bytesMode+@{RecordByte=10};Framed=$true}
    )

    # Property: whatever ends the lines and whatever frames them, the log holds the bytes the tool wrote.
    $seed=20261230
    $random=[Random]::new($seed)
    $alphabet=@('a','B','é','漢','🙂',' ',"`t",'0')
    foreach($round in 1..3){
        $lineCount=1+$random.Next(8)
        $lines=[string[]]@(for($index=0;$index -lt $lineCount;$index++){
            $length=$random.Next(0,7)
            -join @(for($position=0;$position -lt $length;$position++){$alphabet[$random.Next($alphabet.Count)]})
        })
        $endings=[string[]]@(foreach($line in $lines){if($random.Next(2)){"`n"}else{"`r`n"}})
        $variants=[ordered]@{
            Lf=-join @(foreach($line in $lines){$line+"`n"})
            CrLf=-join @(foreach($line in $lines){$line+"`r`n"})
            # The last line has no ending: the log must not invent one.
            Mixed=(-join @(for($index=0;$index -lt $lines.Count;$index++){$lines[$index]+$endings[$index]}))+'end'
        }
        foreach($name in $variants.Keys){
            $bytes=$utf8.GetBytes([string]$variants[$name])
            foreach($framing in $framings){
                $where="seed $seed, round $round, $name endings, $($framing.Name)"
                $log=& $newLog
                $records=& $read $bytes ($framing.Options+@{LogFile=$log})
                Assert-QuietEqual (& $logged $log) ([Convert]::ToHexString($bytes)) "The log differs from the tool's output, $where"
                if($round -ne 1){continue}
                # The log changes nothing of what the callbacks receive. Unframed blocks are cut by the pipe, so only their sum is comparable.
                $plain=& $read $bytes $framing.Options
                $separator=if($framing.Framed){[string][char]0x1F}else{''}
                Assert-QuietEqual ($records -join $separator) ($plain -join $separator) "The log changed the records, $where"
            }
        }
    }
    # The writes of a tool cut characters and line endings anywhere: the fixture flushes one to seven bytes at a time.
    $fragmentedText="one`r`ntwo`n`r`né漢🙂`r"
    foreach($writes in 1..4){
        foreach($options in @{},@{RecordDelimiter='LF'}){
            $log=& $newLog
            $fragmented=quiet -AsObject @options -LogFile $log -OnOutput {param($event,$runtime)} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks',[string]($seed+$writes),$fragmentedText)
            Assert-QuietEqual $fragmented.Outcome Success
            Assert-QuietEqual (& $logged $log) ([Convert]::ToHexString($utf8.GetBytes($fragmentedText))) "Fragmented writes changed the log, chunk seed $($seed+$writes), $($options.Count) framing option"
        }
    }

    # Both streams reach the log; nothing but -LogFile is needed to run the tool, and nothing else of the call changes.
    $log=& $newLog
    $alone=quiet -AsObject -LogFile $log -FilePath $Dotnet -ArgumentList @($Fixture,'mixed','5000','3000')
    $content=[IO.File]::ReadAllBytes($log)
    if($alone.Outcome -ne 'Success' -or $alone.Error.Count -or $null -ne $alone.Data -or !$alone.Completeness.Analysis){throw ('A call with a log alone: '+$alone.Outcome+'; '+(($alone.Error|ForEach-Object {$_.Code}) -join ','))}
    Assert-QuietEqual (@($content|Where-Object {$_ -eq 0x61}).Count) 5000 'Standard output in the log'
    Assert-QuietEqual (@($content|Where-Object {$_ -eq 0x62}).Count) 3000 'Standard error in the log'
    Assert-QuietEqual $content.Count 8000 'The log holds something the tool did not write'

    # A second call appends, and a relative path starts from the caller's location, not from the tool's working directory.
    $place=[IO.Path]::Combine($root,'caller place')
    $elsewhere=[IO.Path]::Combine($root,'tool place')
    foreach($directory in $place,$elsewhere){[void][IO.Directory]::CreateDirectory($directory)}
    Push-Location -LiteralPath $place
    try{
        foreach($count in '2','3'){
            $relative=quiet -AsObject -LogFile ./relative.log -WorkingDirectory $elsewhere -OnOutput {param($event,$runtime)} -FilePath $Dotnet -ArgumentList @($Fixture,'emit',$count)
            Assert-QuietEqual $relative.Outcome Success
        }
    }finally{Pop-Location}
    Assert-QuietEqual ([IO.File]::ReadAllText([IO.Path]::Combine($place,'relative.log'))) 'xxxxx' 'Two calls did not append to the log beside the caller'
    Assert-QuietEqual (@([IO.Directory]::EnumerateFileSystemEntries($elsewhere)).Count) 0 'The log followed the working directory of the tool'

    # The log receives a record before the callbacks do, and nothing once the analysis has failed.
    $log=& $newLog
    $stopped=quiet -AsObject -LogFile $log -RecordDelimiter LF -InputBytes $utf8.GetBytes("a`nb`nc`nd`n") -OnOutput {param($event,$runtime) if($event.Text -ceq 'b'){throw 'stop'}} -FilePath $Dotnet -ArgumentList @($Fixture,'copy')
    if($stopped.Outcome -ne 'Failed' -or $stopped.Completeness.Analysis -or !$stopped.Completeness.Source){throw 'A failed analysis was not reported with its log.'}
    Assert-QuietEqual ([IO.File]::ReadAllText($log)) "a`nb`n" 'The log went on after the analysis failed'

    # A reusable script keeps the path as written: it is read from the location of whoever runs the script.
    $script=quiet -Script ([IO.Path]::Combine($root,'logged.ps1')) -AsObject -LogFile from-script.log -RecordDelimiter LF -OnOutput {param($event,$runtime)} -FilePath $Dotnet -ArgumentList @($Fixture,'terminal')
    Push-Location -LiteralPath $place
    try{foreach($run in 1,2){Assert-QuietEqual (& $script.FullName).Outcome Success}}finally{Pop-Location}
    $scripted=[IO.File]::ReadAllText([IO.Path]::Combine($place,'from-script.log'))
    Assert-QuietEqual $scripted.Length 16 'The log of a reusable script run twice'
    Assert-QuietEqual ([regex]::Matches($scripted,"out`n").Count+[regex]::Matches($scripted,"err`n").Count) 4 'The lines of a reusable script run twice'
    if(Test-Path -LiteralPath ([IO.Path]::Combine($root,'from-script.log'))){throw 'A reusable script logged where it was generated.'}

    # A handler serves the call: its business calls are logged in their order, its other calls are not.
    $id='test-log-file'
    Register-QuietHandler -Id $id -Definition @{
        Binary=[IO.Path]::GetFileNameWithoutExtension($Dotnet)
        VersionRange='*'
        Probe={'1.0'}
        TestVersion={param($version) $true}
        Execute={
            param($runtime)
            $tool=$runtime.HandlerArguments.Fixture
            $silent={param($event,$runtime)}
            $null=$runtime.InvokeCompanionCommand(@{Arguments=@($tool,'mixed','3','0');Options=@{OnOutput=$silent}})
            $null=$runtime.InvokeCompanionCommand(@{Arguments=@($tool,'fail');Options=@{Role='Observation';SuccessExitCodes=@(7);OnOutput=$silent}})
            $null=$runtime.InvokeCompanionCommand(@{Arguments=@($tool,'mixed','0','2');Options=@{Role='Business';OnOutput=$silent}})
            'served'
        }
    }
    try{
        $log=& $newLog
        $served=quiet -AsObject -LogFile $log -HandlerId $id -HandlerArguments @{Fixture=$Fixture} $Dotnet
        if($served.Outcome -ne 'Success' -or $served.Data -cne 'served' -or $served.Error.Count){throw ('A handler-served call with a log: '+$served.Outcome+'; '+(($served.Error|ForEach-Object {$_.Message}) -join '; '))}
        Assert-QuietEqual ([IO.File]::ReadAllText($log)) 'aaabb' 'The log of a handler-served call'
    }finally{Unregister-QuietHandler -Id $id}

    # Refusals: a destination that cannot be used stops the call before the tool starts, with a stable code.
    $ran=@{Count=0}
    $refusal={
        param([hashtable]$Options)
        try{$null=quiet -AsObject @Options -OnComplete {param($runtime) $ran.Count++} -FilePath $Dotnet -ArgumentList @($Fixture,'emit','1');'accepted'}catch{$_.Exception.Message}
    }
    foreach($value in @('',' ',"`t",$null,$root,($root+'/'),'logs/')){
        Assert-QuietEqual (& $refusal @{LogFile=$value}) 'InvalidLogFile: name a file.' "The log file <$value>"
    }
    Assert-QuietEqual (& $refusal @{LogFile=[IO.Path]::Combine($root,'absent','my.log')}) 'LogFileParentMissing'
    if(Test-Path -LiteralPath ([IO.Path]::Combine($root,'absent'))){throw 'A refused log created its directory.'}
    $log=& $newLog
    $holder=[IO.FileStream]::new($log,[IO.FileMode]::Create,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try{
        $held=& $refusal @{LogFile=$log}
        if(!$held.StartsWith('LogFileWriteFailed: ',[StringComparison]::Ordinal)){throw "A log file another writer holds: $held"}
    }finally{$holder.Dispose()}
    Assert-QuietEqual $ran.Count 0 'A refused log file still ran the tool'
    Assert-QuietEqual (& $refusal @{LogFile=$log}) 'accepted' 'A released log file was refused'
    Assert-QuietEqual $ran.Count 1 'An accepted log file did not run the tool'
    # A replay runs no tool, so it has nothing to log; a reusable script still needs a callback of its own.
    try{$null=quiet -RecallId absent -OnOutput {param($event,$runtime)} -LogFile $log;throw 'A replay accepted a log file.'}catch{Assert-QuietEqual $_.Exception.Message 'RecallReplayCannotExecute'}
    try{$null=quiet -Script ([IO.Path]::Combine($root,'bare.ps1')) -LogFile $log -FilePath $Dotnet -ArgumentList @($Fixture,'emit','1');throw 'A script without a callback was written.'}catch{Assert-QuietEqual $_.Exception.Message 'QuietScriptCallbackRequired'}
}
