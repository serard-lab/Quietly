#requires -Version 7.7
Set-StrictMode -Version Latest
function Test-QuietRedactionHosts {
    <#
    .SYNOPSIS
    Checks in both engine hosts that a redacted value reaches no callback, diagnostic, delivery or telemetry database.
    .DESCRIPTION
    Each host runs with a telemetry database of its own. After the calls the engine is stopped, and every file of
    that database is searched for the value as UTF-8 and as UTF-16. The context of the calls is searched the same way
    as a control: a search that cannot find a text the database holds proves nothing.
    .PARAMETER Fixture
    Built native-process test fixture.
    .PARAMETER Dotnet
    Runtime executable for the fixture.
    .PARAMETER RunDirectory
    Owned report directory that receives the databases.
    #>
    param([string]$Fixture,[string]$Dotnet,[string]$RunDirectory)

    $root=[IO.Path]::Combine($RunDirectory,'redaction-hosts')
    [void][IO.Directory]::CreateDirectory($root)
    $canary='K4nar1-h0st-Ünï-7c'
    $mark='[REDACTED:token]'
    $context='rdx-control-7q'
    $spoken="user=alice token=$canary`nagain $canary"
    $lines=$spoken.Replace($canary,$mark) -split "`n"
    $register={param($event,$runtime) if($event.Stream -ceq 'command'){$runtime.Redact($canary,'token')}}
    $hidden={
        param([string]$Where,[string]$Text)
        if($Text.Contains($canary,[StringComparison]::Ordinal)){throw "The redacted value is shown in $Where."}
        if(!$Text.Contains($mark,[StringComparison]::Ordinal)){throw "Nothing was redacted in $Where."}
    }
    # Bytes read as Latin-1 keep one character per byte, so a text search is a byte search.
    $latin=[Text.Encoding]::Latin1
    $holds={
        param([byte[]]$Bytes,[string]$Text)
        $content=$latin.GetString($Bytes)
        foreach($encoding in [Text.UTF8Encoding]::new($false),[Text.UnicodeEncoding]::new($false,$false)){
            if($content.Contains($latin.GetString($encoding.GetBytes($Text)),[StringComparison]::Ordinal)){return $true}
        }
        $false
    }
    $values=(Get-QuietTestConfiguration).Values
    $previous=@{Mode=$values['engine.hosting'];Enabled=$values['telemetry.enabled'];Database=$values['telemetry.database']}
    try{
        foreach($mode in @('InProcess','Process')){
            Stop-QuietEngine
            $database=[IO.Path]::Combine($root,($mode+'.sqlite'))
            $values['engine.hosting']=$mode;$values['telemetry.database']=$database;$values['telemetry.enabled']=$true
            Assert-QuietEqual (Get-QuietEngine).Mode $mode 'The engine host of the redacted calls'

            $seen=[Collections.Generic.List[string]]::new()
            $result=quiet -AsObject -Context $context -Redact $register -Data $seen -OnOutput {param($event,$runtime) $runtime.Data.Add($event.Text)} -OnComplete {param($runtime) $runtime.ArgvString} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','21',$spoken)
            Assert-QuietEqual $result.Outcome Success "A redacted call in $mode"
            Assert-QuietEqual ($seen -join '|') ($lines -join '|') "The records of a redacted call in $mode"
            & $hidden "the command line of the runtime in $mode" ([string]$result.Data)
            Assert-QuietEqual $result.Redaction.Replacements 2 "Replacements in $mode"

            # A callback that quotes the value in its failure: the diagnostic is stored with the measurement.
            $failed=quiet -AsObject -Context $context -Redact $register -OnOutput {param($event,$runtime) throw "cannot parse <$($event.Text)> of $canary"} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','22',$spoken)
            Assert-QuietEqual $failed.Outcome Failed "A failing redacted call in $mode"
            Assert-QuietEqual ((@($failed.Error)|ForEach-Object {$_.Code+':'+$_.Message}) -join '; ') "OutputCallbackFailed:cannot parse <$($lines[0])> of $mark" "The diagnostic of a failing redacted call in $mode"
            & $hidden "the JSON delivery in $mode" ((quiet -AsJson -Context $context -Redact $register -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($event,$runtime) $runtime.Data.Add($event.Text)} -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','23',$spoken)) -join "`n")
            if((Get-QuietlyGain).Invocations -lt 3){throw "The redacted calls in $mode were not measured: the database search would prove nothing."}

            # Stopping the engine closes the database: its files then hold everything the calls stored.
            Stop-QuietEngine
            $files=@([IO.Directory]::GetFiles($root,($mode+'.sqlite*')))
            if(!$files.Count){throw "The telemetry database of $mode was not written."}
            $control=$false
            foreach($file in $files){
                $bytes=[IO.File]::ReadAllBytes($file)
                if(& $holds $bytes $canary){throw "The redacted value is stored in the telemetry database of $mode ($([IO.Path]::GetFileName($file)))."}
                if(& $holds $bytes $context){$control=$true}
            }
            if(!$control){throw "The telemetry database of $mode does not hold the context of the calls: the search for the value proves nothing."}
        }
    }finally{
        Stop-QuietEngine
        $values['engine.hosting']=$previous.Mode;$values['telemetry.enabled']=$previous.Enabled;$values['telemetry.database']=$previous.Database
    }
}
function Test-QuietRedactionTerminal {
    <#
    .SYNOPSIS
    Checks once over a pseudo-terminal that a redacted value reaches no callback, log or command line.
    .DESCRIPTION
    Core matches the bytes the terminal layer produced. The value here is ASCII and shorter than a terminal line, so the
    layer has no reason to break it; a value the terminal breaks is the documented limit, which this case does not cover.
    .PARAMETER Fixture
    Built native-process test fixture.
    .PARAMETER Dotnet
    Runtime executable for the fixture.
    .PARAMETER RunDirectory
    Owned report directory that receives the log.
    #>
    param([string]$Fixture,[string]$Dotnet,[string]$RunDirectory)

    $root=[IO.Path]::Combine($RunDirectory,'redaction-terminal')
    [void][IO.Directory]::CreateDirectory($root)
    $canary='K4nar1-pty-4d'
    $mark='[REDACTED:token]'
    $log=[IO.Path]::Combine($root,'terminal.log')
    $register={param($event,$runtime) if($event.Stream -ceq 'command'){$runtime.Redact($canary,'token')}}
    $seen=[Collections.Generic.List[string]]::new()
    $result=quiet -AsObject -Transport Pty -TimeoutSeconds 30 -Redact $register -LogFile $log -Data $seen -OnOutput {param($event,$runtime) $runtime.Data.Add($event.Stream+'='+$event.Text)} -OnComplete {param($runtime) $runtime.ArgvString} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks','24',"token=$canary`nagain $canary`n")
    Assert-QuietEqual $result.Outcome Success ((@($result.Error)|ForEach-Object {$_.Code+':'+$_.Message}) -join '; ')
    $heard=$seen -join "`n"
    if(@($seen|Where-Object {!$_.StartsWith('terminal=',[StringComparison]::Ordinal)}).Count){throw "A pseudo-terminal handed a record of another stream: $heard"}
    foreach($text in @{Where='the records of the terminal';Text=$heard},@{Where='the log of the terminal';Text=[IO.File]::ReadAllText($log)},@{Where='the command line of the runtime';Text=[string]$result.Data}){
        if($text.Text.Contains($canary,[StringComparison]::Ordinal)){throw "The redacted value is shown in $($text.Where)."}
        if(!$text.Text.Contains($mark,[StringComparison]::Ordinal)){throw "Nothing was redacted in $($text.Where)."}
    }
    Assert-QuietEqual $result.Redaction.Replacements 2 'Replacements over a pseudo-terminal'
}
