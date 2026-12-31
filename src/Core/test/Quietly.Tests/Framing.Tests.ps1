#requires -Version 7.7
Set-StrictMode -Version Latest
function Test-QuietRecordFraming {
    <#
    .SYNOPSIS
    Checks through the public command that records do not depend on the line ending a tool writes, and that the framing options accept only their documented values.
    .PARAMETER Fixture
    Built native-process test fixture.
    .PARAMETER Dotnet
    Runtime executable for the fixture.
    #>
    param([string]$Fixture,[string]$Dotnet)

    $utf8=[Text.UTF8Encoding]::new($false)
    $collect={
        param($event,$runtime)
        if($event.Stream -ne 'stdout'){return}
        $runtime.Data.Add($(if($event.Kind -ceq 'Bytes'){[Convert]::ToHexString($event.Bytes)}else{$event.Text}))
    }
    # The fixture copies its standard input, so the tool's output is exactly the given bytes.
    $read={
        param([byte[]]$Bytes,[hashtable]$Options)
        $result=quiet -AsObject @Options -InputBytes $Bytes -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -FilePath $Dotnet -ArgumentList @($Fixture,'copy')
        if($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis -or $result.Error.Count){throw ('FramingFixtureFailed: '+$result.Outcome+'; '+(($result.Error|ForEach-Object {$_.Message}) -join '; '))}
        $result.Data
    }
    $same={
        param([string[]]$Actual,[string[]]$Expected,[string]$Because)
        $shown={param([string[]]$Values)(@($Values|ForEach-Object {[Convert]::ToHexString($utf8.GetBytes($_))}) -join ',')}
        if($Actual.Count -ne $Expected.Count -or @(for($index=0;$index -lt $Expected.Count;$index++){if($Actual[$index] -cne $Expected[$index]){$index}}).Count){
            throw ($Because+': expected <'+(& $shown $Expected)+'>, observed <'+(& $shown $Actual)+'>')
        }
    }

    # Property: the same lines give the same records whatever ends them.
    $seed=20261229
    $random=[Random]::new($seed)
    $alphabet=@('a','B','é','漢','🙂',' ',"`t",'0')
    foreach($round in 1..8){
        $lineCount=1+$random.Next(10)
        $lines=[string[]]@(for($index=0;$index -lt $lineCount;$index++){
            $length=$random.Next(0,7)
            -join @(for($position=0;$position -lt $length;$position++){$alphabet[$random.Next($alphabet.Count)]})
        })
        $endings=[string[]]@(foreach($line in $lines){if($random.Next(2)){"`n"}else{"`r`n"}})
        $variants=[ordered]@{
            Lf=-join @(foreach($line in $lines){$line+"`n"})
            CrLf=-join @(foreach($line in $lines){$line+"`r`n"})
            Mixed=-join @(for($index=0;$index -lt $lines.Count;$index++){$lines[$index]+$endings[$index]})
        }
        foreach($name in $variants.Keys){
            $where="seed $seed, round $round, $name endings"
            $text=[string]$variants[$name]
            $records=@(& $read $utf8.GetBytes($text) @{RecordDelimiter=@('LF','lf','Lf')[$round%3]})
            & $same $records $lines "LF records differ, $where"
            # Independent oracle for the strict pair: cut the text on it and drop the empty rest after a final pair.
            $pieces=[Collections.Generic.List[string]]::new([string[]]($text -split "`r`n"))
            if($pieces[$pieces.Count-1].Length -eq 0){$pieces.RemoveAt($pieces.Count-1)}
            $strict=@(& $read $utf8.GetBytes($text) @{RecordDelimiter=@('CRLF','crlf')[$round%2]})
            & $same $strict $pieces.ToArray() "CRLF records differ, $where"
        }
    }

    # Examples: what is no line ending stays content.
    & $same @(& $read $utf8.GetBytes("a`r`nb") @{RecordDelimiter='LF'}) @('a','b') 'A last line without ending was lost'
    & $same @(& $read $utf8.GetBytes("a`rb`nc`r") @{RecordDelimiter='LF'}) @("a`rb","c`r") 'A carriage return that no line feed follows is content'
    & $same @(& $read $utf8.GetBytes("a`r`r`n`n") @{RecordDelimiter='LF'}) @("a`r",'') 'Only the carriage return directly before the line feed belongs to the ending'
    & $same @(& $read $utf8.GetBytes("a`nb`r`nc`r") @{RecordDelimiter='CRLF'}) @("a`nb","c`r") 'CRLF ended a record somewhere else than at the pair'
    # A carriage return is not counted in the size of the record it ends.
    $wide='x'*64
    & $same @(& $read $utf8.GetBytes(($wide+"`r`n")*3) @{RecordDelimiter='LF';MaxRecordBytes=64}) @($wide,$wide,$wide) 'A record at the limit was refused for its line ending'
    $over=quiet -AsObject -RecordDelimiter LF -MaxRecordBytes 64 -InputBytes $utf8.GetBytes($wide+"x`r`n") -OnOutput {param($event,$runtime)} -FilePath $Dotnet -ArgumentList @($Fixture,'copy')
    if($over.Outcome -ne 'Failed' -or $over.Completeness.Analysis -or $over.Execution.Native.StdoutBytesRead -ne 67){throw 'A record over the limit was accepted or its output was not drained.'}
    # That limit was the caller's guard. There is none by default: a record is read whole, as text or as bytes, well over the megabyte.
    foreach($framing in @{RecordDelimiter='LF'},@{RecordByte=0;StdOutEncoding='Bytes';StdErrEncoding='Bytes'}){
        $whole=quiet -AsObject @framing -Data ([Collections.Generic.List[long]]::new()) -OnOutput {
            param($event,$runtime)
            if($event.Stream -ceq 'stdout'){$runtime.Data.Add($(if($event.Kind -ceq 'Bytes'){$event.Bytes.LongLength}else{$event.Text.Length}))}
        } -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -FilePath $Dotnet -ArgumentList @($Fixture,'emit','3000000')
        Assert-QuietEqual $whole.Outcome Success ('A long record without a guard: '+(($whole.Error|ForEach-Object {$_.Message}) -join '; '))
        Assert-QuietEqual (@($whole.Data) -join ',') '3000000' 'A record of 3 MB was cut or refused without a guard'
    }
    # The writes of a tool cut a line ending anywhere: the fixture flushes one to seven bytes at a time.
    foreach($writes in 1..6){
        $fragmented=quiet -AsObject -RecordDelimiter LF -Data ([Collections.Generic.List[string]]::new()) -OnOutput $collect -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -FilePath $Dotnet -ArgumentList @($Fixture,'chunks',[string]($seed+$writes),"one`r`ntwo`r`n`r`nthree`r`n")
        Assert-QuietEqual $fragmented.Outcome Success
        & $same @($fragmented.Data) @('one','two','','three') "Fragmented writes changed the records, chunk seed $($seed+$writes)"
    }

    # One byte splits text or bytes; a line ending frames text only.
    & $same @(& $read $utf8.GetBytes("é`0`0fin") @{RecordByte=0}) @('é','','fin') 'NUL records differ'
    & $same @(& $read $utf8.GetBytes('a;b;') @{RecordByte=59}) @('a','b') 'Semicolon records differ'
    $bytesMode=@{StdOutEncoding='Bytes';StdErrEncoding='Bytes'}
    & $same @(& $read ([byte[]]@(1,255,255,2,3)) ($bytesMode+@{RecordByte=255})) @('01','','0203') 'Byte records differ'
    & $same @(& $read $utf8.GetBytes("a`r`nb`n") ($bytesMode+@{RecordByte=10})) @('610D','62') 'A byte record lost a carriage return, which only a line ending owns'
    $unframed=-join @(& $read $utf8.GetBytes("a`r`nb`n") ($bytesMode+@{RecordDelimiter='LF'}))
    Assert-QuietEqual $unframed '610D0A620A' 'A line ending framed a byte stream'

    # Fuzz: the framing options take their documented values and nothing else, and no refusal echoes the value.
    $refusal={
        param([hashtable]$Options)
        try{$null=quiet -AsObject @Options -OnOutput {param($event,$runtime)} -FilePath $Dotnet -ArgumentList @($Fixture,'emit','1');'accepted'}catch{$_.Exception.Message}
    }
    foreach($name in 'LF','lf','Lf','CRLF','crlf','CrLf'){Assert-QuietEqual (& $refusal @{RecordDelimiter=$name}) 'accepted' "The name $name was refused"}
    $delimiters=[Collections.Generic.List[string]]::new([string[]]@("`n","`r`n","`r",'\n','\r\n','`n',';',' LF','LF ','L F','LFLF','CRLFLF','CR','NL','0','10',[string][char]0,"LF`n",'ＬＦ'))
    $letters='LFCRlfcr ;0'+"`r`n"
    foreach($index in 1..60){
        $candidate=-join @(for($position=0;$position -lt 1+$random.Next(6);$position++){$letters[$random.Next($letters.Length)]})
        if($candidate -notin 'LF','CRLF'){$delimiters.Add($candidate)}
    }
    foreach($delimiter in $delimiters){
        Assert-QuietEqual (& $refusal @{RecordDelimiter=$delimiter}) 'InvalidRecordDelimiter: use LF or CRLF. Split on another byte with -RecordByte.' ('A delimiter that is no name, UTF-8 '+[Convert]::ToHexString($utf8.GetBytes($delimiter))+", seed $seed")
    }
    Assert-QuietEqual (& $refusal @{RecordDelimiter=''}) 'EmptyRecordDelimiter'
    foreach($value in @(-1,256,1000000000000,1.5,'x','','0x10',' 1','1 ','+1','１',$null)){
        Assert-QuietEqual (& $refusal @{RecordByte=$value}) 'InvalidRecordByte: use a whole number from 0 to 255.' "The record byte <$value>"
    }
    foreach($value in @(0,'10',127)){Assert-QuietEqual (& $refusal @{RecordByte=$value}) 'accepted' "The record byte <$value> was refused"}
    Assert-QuietEqual (& $refusal @{RecordDelimiter='LF';RecordByte=0}) 'RecordFramingConflict: use -RecordDelimiter or -RecordByte, not both.'
    foreach($modes in @{},@{StdOutEncoding='Bytes'},@{StdErrEncoding='Bytes'}){
        Assert-QuietEqual (& $refusal ($modes+@{RecordByte=128})) 'RecordByteRequiresBytesMode: a byte above 127 needs -StdOutEncoding Bytes and -StdErrEncoding Bytes.'
    }
    Assert-QuietEqual (& $refusal ($bytesMode+@{RecordByte=128})) 'accepted' 'A byte above 127 was refused on byte streams'
}
