#requires -Version 7.7
Set-StrictMode -Version Latest

function ConvertTo-QuietDevWorkflowArgument {
    <#
    .SYNOPSIS
    Reads the Name=Value words of the development flow entry point into the parameters of a task.
    .DESCRIPTION
    A word is a parameter name, an equals sign and a value; the value is everything after the first equals
    sign, kept as it is. A name given several times becomes a list, in the order given; names compare
    without case and keep their first spelling. Anything else is refused with DevWorkflowArgumentInvalid.
    .PARAMETER Argument
    Words as the entry point received them.
    #>
    [CmdletBinding()]
    [OutputType([Collections.Specialized.OrderedDictionary])]
    param([AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Argument=@()) $values=[ordered]@{}
    foreach($word in $Argument){
        if($null -eq $word -or $word -cnotmatch '(?s)\A([A-Za-z][A-Za-z0-9]*)=(.*)\z'){
            $shown=[string]$word
            if($shown.Length -gt 60){$shown=$shown.Substring(0,60)+'...'}
            throw ('DevWorkflowArgumentInvalid: <{0}> is not Name=Value.' -f $shown)
        }
        $name=$Matches[1]
        $value=$Matches[2]
        # Assigning under another spelling would rename the entry: the first spelling is looked up and kept.
        $known=$values.Keys|Where-Object {$_ -eq $name}
        if($null -ne $known){$values[$known]=@($values[$known])+$value}else{$values[$name]=$value}
    }
    $values
}

function Assert-QuietDevWorkflowRun {
    <#
    .SYNOPSIS
    Stops with a coded error unless the task of a development flow result succeeded or was only previewed.
    .DESCRIPTION
    A result without a run, such as a status, passes. A run passes when its state is Succeeded or Planned.
    A declined run stops with DevWorkflowTaskDeclined; any other state stops with DevWorkflowTaskFailed and
    names the first step that did not succeed. A state that is absent is a failure, never a success.
    .PARAMETER Result
    Result of Invoke-QuietDevWorkflow: Task and Run, whose State and Steps are read.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Result) $run=$Result.PSObject.Properties['Run']?.Value
    if($null -eq $run){return}
    $state=[string]$run.PSObject.Properties['State']?.Value
    if($state -cin @('Succeeded','Planned')){return}
    $task=[string]$Result.PSObject.Properties['Task']?.Value
    if($state -ceq 'Declined'){throw ('DevWorkflowTaskDeclined: '+$task)}
    $stopped=@($run.PSObject.Properties['Steps']?.Value)|Where-Object {$null -ne $_ -and $_.State -cne 'Succeeded'}|Select-Object -First 1
    if($null -ne $stopped){throw ('DevWorkflowTaskFailed: {0}: step {1}, {2}, is {3}.' -f $task,$stopped.Index,$stopped.Target,$stopped.State)}
    throw ('DevWorkflowTaskFailed: {0}: state <{1}>.' -f $task,$state)
}

function Resolve-QuietDevWorkflowConsole {
    <#
    .SYNOPSIS
    Chooses the console of the development flow entry point, and whether it opens the board.
    .DESCRIPTION
    Auto is Host when a person is at the keyboard, and Plain otherwise; Host, Spectre and Plain are taken
    as asked. The board opens only on a console that asks, and only when no task was named: a named task,
    status included, is one call and one answer.
    .PARAMETER Console
    Auto, Host, Spectre or Plain.
    .PARAMETER Interactive
    A person is at the keyboard: the host is a console whose input and output are not redirected.
    .PARAMETER TaskGiven
    The caller named a task.
    #>
    [CmdletBinding()]
    param([ValidateSet('Auto','Host','Spectre','Plain')][string]$Console='Auto',[bool]$Interactive,[bool]$TaskGiven) $name='Plain'
    if($Console -eq 'Host' -or ($Console -eq 'Auto' -and $Interactive)){$name='Host'}
    if($Console -eq 'Spectre'){$name='Spectre'}
    # PSMutant-Equivalent: -cne -> -ne: the name is one of the exact literals Host, Spectre and Plain set above, which differ by more than case.
    [pscustomobject]@{Name=$name;Board=($name -cne 'Plain' -and !$TaskGiven)}
}

Export-ModuleMember -Function ConvertTo-QuietDevWorkflowArgument,Assert-QuietDevWorkflowRun,Resolve-QuietDevWorkflowConsole
