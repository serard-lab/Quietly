#requires -Version 7.7
Set-StrictMode -Version Latest
function New-QuietReportStream {
    <#
    .SYNOPSIS
    Creates caller-owned incremental UTF-8 tail state.
    .PARAMETER Path
    Explicit run-owned diagnostic file to observe.
    #>
    param([string]$Path)
    return @{Path=$Path;Position=0L;Decoder=[Text.UTF8Encoding]::new($false,$true).GetDecoder();Pending='';Lines=[Collections.Generic.Queue[string]]::new();TotalLines=0L;TotalBytes=0L}
}
function Read-QuietReportStream {
    <#
    .SYNOPSIS
    Reads newly appended bytes once, preserving incomplete UTF-8 and keeping only a bounded tail.
    .PARAMETER State
    State returned by New-QuietReportStream.
    .PARAMETER MaxLines
    Maximum retained/newly delivered tail lines.
    #>
    param([hashtable]$State,[ValidateRange(1,100)][int]$MaxLines=8)
    $new=[Collections.Generic.Queue[string]]::new()
    if(!(Test-Path -LiteralPath $State.Path -PathType Leaf)){return ,@()}
    $stream=[IO.FileStream]::new($State.Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try{
        if($stream.Length -lt $State.Position){$State.Position=0L;$State.Decoder.Reset();$State.Pending=''}
        $stream.Position=$State.Position
        $bytes=[byte[]]::new(65536);$chars=[char[]]::new(65540)
        $count=$stream.ReadAsync($bytes,0,$bytes.Length).GetAwaiter().GetResult()
        if($count){
            $State.Position=$stream.Position;$State.TotalBytes+=$count
            $length=$State.Decoder.GetChars($bytes,0,$count,$chars,0,$false)
            $text=$State.Pending+[string]::new($chars,0,$length)
            $parts=$text.Split("`n")
            for($index=0;$index -lt $parts.Length-1;$index++){
                $line=$parts[$index].TrimEnd("`r")
                if($line.Length -gt 2048){$line=$line.Substring(0,2048)+'…'}
                $State.TotalLines++
                while($State.Lines.Count -ge $MaxLines){$null=$State.Lines.Dequeue()}
                while($new.Count -ge $MaxLines){$null=$new.Dequeue()}
                $State.Lines.Enqueue($line);$new.Enqueue($line)
            }
            $rest=$parts[-1]
            $State.Pending=$rest.Substring([Math]::Max(0,$rest.Length-2048))
        }
    }finally{$stream.Dispose()}
    return ,@($new)
}

function Format-QuietReportMarks {
    <#
    .SYNOPSIS
    Colors the test marks of a relayed line for a terminal: U+2713 green, U+2717 red, U+221E gray.
    .DESCRIPTION
    Only a terminal gets the colors: a log, a redirected console or a CI artifact keeps the plain line. Each mark is
    reset right after itself, so a line clipped later keeps its other text uncolored.
    .PARAMETER Line
    Relayed line.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Line)
    $escape=[string][char]27
    foreach($mark in @(@([char]0x2713,'32'),@([char]0x2717,'31'),@([char]0x221E,'90'))){
        $Line=$Line.Replace([string]$mark[0],$escape+'['+$mark[1]+'m'+$mark[0]+$escape+'[0m')
    }
    $Line
}

function Format-QuietTestCaseFailure {
    <#
    .SYNOPSIS
    Describes one failed test case on a single bounded line: U+2717, the case name, then its message.
    .PARAMETER Name
    Displayed case name.
    .PARAMETER Message
    Failure message; its line breaks and other control characters become one space each run.
    #>
    param([Parameter(Mandatory)][string]$Name,[AllowNull()][AllowEmptyString()][string]$Message)
    $text=[regex]::Replace([string]$Message,'[\s\p{Cc}]+',' ').Trim()
    if(!$text){$text='no message'}
    if($text.Length -gt 1000){$text=$text.Substring(0,1000)+'…'}
    [string][char]0x2717+' '+$Name+': '+$text
}

Export-ModuleMember -Function 'New-QuietReportStream','Read-QuietReportStream','Format-QuietReportMarks','Format-QuietTestCaseFailure'
