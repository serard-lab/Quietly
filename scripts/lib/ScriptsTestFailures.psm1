#requires -Version 7.7
Set-StrictMode -Version Latest

# A param() that holds a default or a validation shares its line with the first statement of the body. Pester counts no
# command on a param() line alone, so PSMutant would set every mutant of that line aside as not covered.
function Write-QuietScriptsTestFailures {
    <#
    .SYNOPSIS
    Prints the name, file and message of each failure of a saved report, and saves them with their stack traces in failures.log.
    .DESCRIPTION
    The worker log is the primary CI log, and a stack trace would flood it: the console line points at failures.log, a
    UTF-8 text file in the run directory that keeps every detail.
    .PARAMETER Report
    Saved run report.
    .PARAMETER RunDirectory
    Run directory holding report.json.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Report,[Parameter(Mandatory)][string]$RunDirectory)
    if([int]$Report.Failed -le 0){return}
    Write-Host ("Failed test details ({0} failure(s)):" -f @($Report.Failures).Count)
    if(@($Report.Failures).Count -eq 0){
        Write-Host ("No per-test error records were available. Full report: {0}" -f ([IO.Path]::Combine($RunDirectory,'report.json')))
    }
    $details=[Collections.Generic.List[string]]::new()
    foreach($failure in @($Report.Failures)){
        $lines=[Collections.Generic.List[string]]::new()
        $lines.Add(("[FAILED] {0}" -f $failure.Name))
        if(![string]::IsNullOrWhiteSpace([string]$failure.File)){$lines.Add(("  File: {0}" -f $failure.File))}
        if(![string]::IsNullOrWhiteSpace([string]$failure.Message)){$lines.Add(("  Message: {0}" -f $failure.Message))}
        foreach($line in $lines){Write-Host $line;$details.Add($line)}
        if(![string]::IsNullOrWhiteSpace([string]$failure.StackTrace)){$details.Add('  Stack trace:');$details.Add(([string]$failure.StackTrace).Replace("`r`n","`n").TrimEnd("`n"))}
    }
    if($details.Count){
        $path=[IO.Path]::Combine($RunDirectory,'failures.log')
        [void][IO.Directory]::CreateDirectory($RunDirectory)
        [IO.File]::WriteAllText($path,(($details -join "`n")+"`n"),[Text.UTF8Encoding]::new($false))
        Write-Host ("Failure details: {0}" -f $path)
    }
}

function Write-QuietScriptsTestFailureSummary {
    <#
    .SYNOPSIS
    Prints the failures of a saved report, at most Limit of them with the first line of each message, then where failures.log is.
    .DESCRIPTION
    The supervisor forwards only the last lines of a burst of worker output, so the list the worker printed can reach
    the console cut to its last failure. The launcher prints this bounded list from report.json once its worker has
    ended; failures.log keeps every failure with its whole message and stack trace.
    .PARAMETER Report
    report.json read back, or $null when the worker saved none.
    .PARAMETER FailuresLog
    Path of the run's failures.log.
    .PARAMETER Limit
    Most failures printed.
    #>
    param($Report,[Parameter(Mandatory)][string]$FailuresLog,[ValidateRange(1,1000)][int]$Limit=20) $field={param($Value,[string]$Name)
        # A report read back names only the fields its worker wrote: strict mode refuses an absent member.
        if($Value -is [Collections.IDictionary]){$Value[$Name]}elseif($null -ne $Value){$Value.PSObject.Properties[$Name]?.Value}}
    $failures=@(& $field $Report 'Failures'|Where-Object {$null -ne $_})
    if(!$failures.Count){return}
    Write-Host ('Failures ({0}):' -f $failures.Count)
    foreach($failure in ($failures|Select-Object -First $Limit)){
        $file=[string](& $field $failure 'File')
        Write-Host ('[FAILED] {0}{1}' -f (& $field $failure 'Name'),$(if(![string]::IsNullOrWhiteSpace($file)){' ('+[IO.Path]::GetFileName($file)+')'}))
        $message=(([string](& $field $failure 'Message')) -split '\r?\n')[0].Trim()
        if($message.Length -gt 200){$message=$message.Substring(0,200)+'…'}
        if($message){Write-Host ('  '+$message)}
    }
    if($failures.Count -gt $Limit){Write-Host ('… and {0} more' -f ($failures.Count-$Limit))}
    Write-Host ('Failure details: '+$FailuresLog)
}

Export-ModuleMember -Function Write-QuietScriptsTestFailures,Write-QuietScriptsTestFailureSummary
