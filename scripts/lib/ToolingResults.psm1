#requires -Version 7.7
function Get-QuietToolingResults {
    <#
    .SYNOPSIS
    Separates authoritative functional, mutation and completeness job results without accepting missing evidence.
    .DESCRIPTION
    Functional aggregates script-tests and script-tests-alpine; mutation is script-mutation;
    completion is script-mutation-complete. Each aggregate is the worst
    member result (failure, then cancelled, then skipped, then success); a missing or malformed member is a failure.
    .PARAMETER NeedsJson
    Bounded GitHub needs object for the tooling prerequisites.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$NeedsJson)
    if($NeedsJson.Length -gt 65536){throw 'ToolingNeedsTooLarge'}
    $needs=ConvertFrom-Json -InputObject $NeedsJson -AsHashtable -Depth 16 -ErrorAction Stop
    if($needs -isnot [Collections.IDictionary]){throw 'ToolingNeedsInvalid'}
    $results=@{}
    foreach($name in @('script-tests','script-tests-alpine','script-mutation','script-mutation-complete')){
        $entry=$needs[$name]
        $value=if($entry -is [Collections.IDictionary]){$entry['result']}
        $results[$name]=if($value -is [string] -and $value -cin @('success','failure','cancelled','skipped')){$value}else{'failure'}
    }
    $worst={param([string[]]$Members)
        $aggregate='success'
        foreach($state in @('skipped','cancelled','failure')){foreach($member in $Members){if($results[$member] -ceq $state){$aggregate=$state}}}
        $aggregate
    }
    [pscustomobject]@{
        FunctionalResult=(& $worst @('script-tests','script-tests-alpine'))
        MutationResult=(& $worst @('script-mutation'))
        CompletionResult=(& $worst @('script-mutation-complete'))
    }
}
Set-StrictMode -Version Latest
Export-ModuleMember -Function Get-QuietToolingResults
