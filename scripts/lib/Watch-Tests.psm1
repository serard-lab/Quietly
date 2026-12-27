#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietScriptWatchTests {
<#
.SYNOPSIS
Read-only resizing monitor; closes automatically after a saved terminal result.
.PARAMETER RunDirectory
Directory containing status.json and summary.json.
#>
[CmdletBinding()]param([Parameter(Mandatory)][string]$RunDirectory)
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Monitor.Time.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ReportStreaming.psm1')) -DisableNameChecking -ErrorAction Stop
function Read-RunState {
    <#
    .SYNOPSIS
    Reads only this run's status while allowing the writer to atomically replace the file on Windows.
    .PARAMETER Path
    Owned run status path.
    #>
    param([string]$Path)
    $stream=[IO.FileStream]::new($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    $reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8)
    try{return $reader.ReadToEnd()|ConvertFrom-Json}finally{$reader.Dispose();$stream.Dispose()}
}
function Get-DisplayWidth {
    <#
.SYNOPSIS
Measures visible Unicode width, excluding ANSI sequences.
    .PARAMETER Text
    Visible cell text.
    #>
    param([string]$Text)
    $clean=[regex]::Replace($Text,'\x1B\[[0-?]*[ -/]*[@-~]','');$width=0
    foreach($rune in $clean.EnumerateRunes()){
        $category=[Text.Rune]::GetUnicodeCategory($rune)
        if($category -in @([Globalization.UnicodeCategory]::NonSpacingMark,[Globalization.UnicodeCategory]::EnclosingMark,[Globalization.UnicodeCategory]::Format)){continue}
        $value=$rune.Value
        $width+=if($value -ge 0x1100 -and ($value -le 0x115f -or $value -ge 0x2e80 -and $value -le 0xa4cf -or $value -ge 0xac00 -and $value -le 0xd7a3 -or $value -ge 0xf900 -and $value -le 0xfaff -or $value -ge 0x1f300)){2}else{1}
    }
    return $width
}
function Format-Cell {
    <#
.SYNOPSIS
Clips and pads a cell without splitting a Unicode text element.
    .PARAMETER Text
    Cell text.
    .PARAMETER Width
    Available display columns.
    .PARAMETER Right
    Right-aligns numeric values.
    #>
    param([string]$Text,[int]$Width,[switch]$Right)
    $Text=$Text -replace '[\r\n]',' '
    if((Get-DisplayWidth $Text) -le $Width){$padding=' '*($Width-(Get-DisplayWidth $Text));if($Right){return $padding+$Text};return $Text+$padding}
    $enumerator=[Globalization.StringInfo]::GetTextElementEnumerator($Text);$result=''
    while($enumerator.MoveNext()){if((Get-DisplayWidth ($result+$enumerator.Current)) -gt $Width-1){break};$result+=$enumerator.Current}
    return $result+'…'+(' '*($Width-1-(Get-DisplayWidth $result)))
}
$interactive=Test-QuietWatchInteractive
$previousCursor=$true
$streams=@(New-QuietReportStream ([IO.Path]::Combine($RunDirectory,'worker.stdout.log'));New-QuietReportStream ([IO.Path]::Combine($RunDirectory,'worker.stderr.log')))
try{
    if($interactive){$previousCursor=Set-QuietWatchCursorVisible $false}
    do{
        foreach($stream in $streams){$null=Read-QuietReportStream $stream}
        $path=[IO.Path]::Combine($RunDirectory,'status.json')
        $state=try{Read-RunState $path}catch{$null}
        $size=if($interactive){Get-QuietWatchConsoleSize}else{[pscustomobject]@{Width=110;Height=20}}
        $width=$size.Width;$height=$size.Height
        if($state){
            # A status names only the fields its writer knows yet: strict mode refuses an absent member, so fields are read by name.
            $field={param($Value,[string]$Name) if($null -ne $Value){$Value.PSObject.Properties[$Name]?.Value}}
            $duration=Get-QuietMonitorDuration -StartedUtc (& $field $state 'StartedUtc') -FinishedUtc (& $field $state 'FinishedUtc')
            $title="Project: $((& $field $state 'Project')) | Task: $((& $field $state 'Task'))"
            if($interactive){Set-QuietWatchTitle $title}
            $lines=[Collections.Generic.List[string]]::new()
            $heading=if($width -lt 75){'P:'+(& $field $state 'Project')+' | T:Tests'}else{$title}
            $lines.Add((Format-Cell $heading $width));$lines.Add((Format-Cell (& $field $state 'Workspace') $width));$lines.Add((Format-Cell (& $field $state 'ProjectDirectory') $width))
            # The expected total, with a + while some work items have not announced their count yet.
            $expected=& $field $state 'Expected'
            $total=if($null -eq $expected){'-'}else{[string]$expected+$(if((& $field $state 'ExpectedPartial')){'+'})}
            # A status may name its own counters (a mutation campaign: Killed, Survived...); they replace Passed and Failed.
            $counters=[ordered]@{}
            $declared=& $field $state 'Counters'
            if($null -ne $declared){foreach($counter in $declared.PSObject.Properties){$counters[$counter.Name]=[string]$counter.Value}}
            else{$counters['Passed']=if($null -eq (& $field $state 'Passed')){'-'}else{[string](& $field $state 'Passed')};$counters['Failed']=if($null -eq (& $field $state 'Failed')){'-'}else{[string](& $field $state 'Failed')}}
            $names=[string[]]@($counters.Keys)
            if($width -ge 75){
                # Two counters keep their historic width of 8; more get 9, so a long name such as Survived fits.
                $counterWidth=if($names.Count -gt 2){9}else{8}
                $fixed=12+10+12+$names.Count*$counterWidth+9
                $columns=@(@([Math]::Max(12,$width-$fixed-$names.Count-8),12,10,12)+@($names|ForEach-Object{$counterWidth})+@(9))
                $border='┌'+(($columns|ForEach-Object{'─'*$_}) -join '┬')+'┐'
                $lines.Add((Format-Cell $border $width))
                $identity=if($state.PSObject.Properties['ContainerId']){(& $field $state 'ContainerId')}else{[string](& $field $state 'ProcessId')}
                # An empty or absent Runs yields nothing; a present one keeps one row per run.
                $runs=& $field $state 'Runs'
                $hasRuns=$null -ne $runs
                $rows=[Collections.Generic.List[object]]::new();$rows.Add(@(@('Platform','State','Duration',$(if($hasRuns){'Job'}else{'Process'}))+$names+@('Total')))
                if($hasRuns){
                    foreach($run in $runs){$elapsed=if((& $field $run 'StartedUtc')){Get-QuietMonitorDuration -StartedUtc (& $field $run 'StartedUtc') -FinishedUtc (& $field $run 'FinishedUtc')}else{'-'};$rows.Add(@(@((& $field $run 'Platform'),(& $field $run 'State'),$elapsed,(& $field $run 'Identity'))+@($names|ForEach-Object{'-'})+@('-')))}
                }else{$rows.Add(@(@((& $field $state 'Platform'),(& $field $state 'State'),$duration,$identity)+@($names|ForEach-Object{$counters[$_]})+@($total)))}
                $rowNumber=0
                foreach($row in $rows){$cells=for($i=0;$i -lt $columns.Count;$i++){Format-Cell ([string]$row[$i]) $columns[$i] -Right:($rowNumber -gt 0 -and $i -ge 2)};$rowNumber++;$lines.Add((Format-Cell ('|'+($cells -join '|')+'|') $width))}
                $lines.Add((Format-Cell ('└'+(($columns|ForEach-Object{'─'*$_}) -join '┴')+'┘') $width))
            }else{$lines.Add((Format-Cell "$((& $field $state 'Platform')) | $((& $field $state 'State')) | $duration | PID $((& $field $state 'ProcessId'))" $width));$lines.Add((Format-Cell ((@($names|ForEach-Object{"$_ $($counters[$_])"})+@("Total $total")) -join ' | ') $width))}
            $lines.Add((Format-Cell (& $field $state 'Case') $width));$lines.Add((Format-Cell "Report: $RunDirectory" $width))
            if((& $field $state 'Error')){$lines.Add((Format-Cell (& $field $state 'Error') $width))}
            $lines.Add((Format-Cell ('Report activity | bytes='+(($streams|ForEach-Object {$_.TotalBytes}|Measure-Object -Sum).Sum)+' | lines='+(($streams|ForEach-Object {$_.TotalLines}|Measure-Object -Sum).Sum)+' (not test counts)') $width))
            $room=$height-$lines.Count-1
            foreach($stream in $streams){
                foreach($line in @($stream.Lines)|Select-Object -Last ([Math]::Max(1,[int]($room/2)))){
                    # Colored after the clipping, so the marks' escape sequences never count as width.
                    if($lines.Count -lt $height){$cell=Format-Cell $line $width;$lines.Add($(if($interactive){Format-QuietReportMarks $cell}else{$cell}))}
                }
                if($stream.Pending -and $lines.Count -lt $height){$cell=Format-Cell $stream.Pending $width;$lines.Add($(if($interactive){Format-QuietReportMarks $cell}else{$cell}))}
            }
            if($interactive){Write-QuietWatchFrame -Lines $lines -Width $width -Height $height}else{$lines|ForEach-Object{[Console]::WriteLine($_)}}
            $terminal=(& $field $state 'State') -in @('Success','Failed','Crash','Timeout','Cancelled')
            if($terminal -and (Test-Path -LiteralPath ([IO.Path]::Combine($RunDirectory,'summary.json')))){break}
        }
        if(!$interactive){break}
        Wait-QuietWatchInterval -Milliseconds 400
    }while($true)
}finally{if($interactive){$null=Set-QuietWatchCursorVisible $previousCursor}}

}

# The interactive monitor's console operations. They fail on a redirected console, so a test replaces them there.
function Test-QuietWatchInteractive {
    <#
    .SYNOPSIS
    Tells whether the monitor owns an interactive console: redirected output gets one frame per call.
    #>
    ![Console]::IsOutputRedirected
}

function Set-QuietWatchCursorVisible {
    <#
    .SYNOPSIS
    Shows or hides the console cursor and returns its previous visibility.
    .PARAMETER Visible
    Requested visibility.
    .PARAMETER Console
    Console type; tests pass a fake one, since a redirected console refuses these calls.
    #>
    param([bool]$Visible,[type]$Console=[Console])
    $previous=$Console::CursorVisible
    $Console::CursorVisible=$Visible
    $previous
}

function Set-QuietWatchTitle {
    <#
    .SYNOPSIS
    Sets the title of the console window.
    .PARAMETER Title
    Window title.
    .PARAMETER Console
    Console type; tests pass a fake one, so that they leave the title of their own window alone.
    #>
    param([string]$Title,[type]$Console=[Console])
    $Console::Title=$Title
}

function Wait-QuietWatchInterval {
    <#
    .SYNOPSIS
    Waits before the monitor reads the run again.
    .PARAMETER Milliseconds
    Time to wait.
    #>
    param([int]$Milliseconds)
    [void][Threading.Tasks.Task]::Delay($Milliseconds).GetAwaiter().GetResult()
}

function Get-QuietWatchConsoleSize {
    <#
    .SYNOPSIS
    Returns the usable frame size: one column and one row less than the window, at least 20 by 5.
    .PARAMETER Console
    Console type; tests pass a fake one, since a redirected console refuses these calls.
    #>
    param([type]$Console=[Console])
    [pscustomobject]@{Width=[Math]::Max(20,$Console::WindowWidth-1);Height=[Math]::Max(5,$Console::WindowHeight-1)}
}

function Write-QuietWatchFrame {
    <#
    .SYNOPSIS
    Redraws the whole frame from the top-left corner, blanking the rows below the last line.
    .PARAMETER Lines
    Formatted frame lines.
    .PARAMETER Width
    Frame width.
    .PARAMETER Height
    Frame height.
    .PARAMETER Console
    Console type; tests pass a fake one, since a redirected console refuses these calls.
    #>
    param([string[]]$Lines,[int]$Width,[int]$Height,[type]$Console=[Console])
    $Console::SetCursorPosition(0,0)
    for($row=0;$row -lt $Height;$row++){$Console::WriteLine($(if($row -lt $Lines.Count){$Lines[$row]}else{' '*$Width}))}
}
Export-ModuleMember -Function 'Invoke-QuietScriptWatchTests'
