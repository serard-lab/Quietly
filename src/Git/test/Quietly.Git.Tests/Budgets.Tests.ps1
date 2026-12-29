#requires -Version 7.7
Set-StrictMode -Version Latest
function Get-QuietGitBudgetCases {
    <#
    .SYNOPSIS
    Creates workflows that tell what the module reads from what it hands back: what Git writes is read whole, and only the answer has a budget.
    .PARAMETER RootDirectory
    Owned disposable fixture root.
    .PARAMETER Environment
    Isolated Git configuration.
    #>
    param([string]$RootDirectory,[hashtable]$Environment)
    $factory=Get-Command New-QuietGitRepositoryFixture;$prepare=Get-Command Invoke-GitFixture
    $success=Get-Command Assert-QuietGitSuccess;$assert=Get-Command Assert-QuietEqual
    $utf8=[Text.UTF8Encoding]::new($false)
    $cases=[ordered]@{}
    $cases['a Git record over 1 MiB is read whole and only the guard of the caller refuses one']={
        $path=& $factory $RootDirectory $Environment
        # The body of a commit is one NUL-delimited field of the history: one record, here of 1.2 MB.
        $body='b'*1200000
        $message=[IO.Path]::Combine($RootDirectory,'long-message-'+[guid]::NewGuid().ToString('N').Substring(0,8)+'.txt')
        [IO.File]::WriteAllText($message,"long body`n`n$body`n",$utf8)
        [IO.File]::WriteAllText([IO.Path]::Combine($path,'long.txt'),"x`n",$utf8)
        & $prepare $path @('add','--','long.txt') $Environment;& $prepare $path @('commit','-F',$message) $Environment
        $history=quiet -AsObject -WorkingDirectory $path -Environment $Environment git log -n 1
        & $success $history
        & $assert $history.Data.Commits[0].Subject 'long body'
        & $assert ([string]$history.Data.Commits[0].Body).TrimEnd("`n") $body
        # A caller that wants a guard on the memory of one record sets it, and it holds for the command it asked for.
        $guarded=quiet -AsObject -MaxRecordBytes 65536 -WorkingDirectory $path -Environment $Environment git log -n 1
        & $assert $guarded.Outcome Failed;& $assert $guarded.Completeness.Analysis $false
        $told=[pscustomobject]@{Error=$guarded.Error;Issues=$guarded.Execution.Issues}|ConvertTo-Json -Depth 6 -Compress
        if(!$told.Contains('GitRecordTooLarge',[StringComparison]::Ordinal)){throw "The guard of the caller refused nothing: $told"}
        # A guard that no record of the answer reaches changes nothing.
        $small=quiet -AsObject -MaxRecordBytes 4096 -WorkingDirectory $path -Environment $Environment git status
        & $success $small;& $assert $small.Data.Clean $true
    }.GetNewClosure()
    $cases['a status of many changes is summarized under the output budgets and listed whole when the caller lifts them']={
        $path=& $factory $RootDirectory $Environment
        $names=[string[]]@(1..300|ForEach-Object {'budget-{0:d3}.txt' -f $_})
        foreach($name in $names){[IO.File]::WriteAllText([IO.Path]::Combine($path,$name),"x`n",$utf8)}
        # Read whole either way: every change is in the entries. Only the digest, which is what the module projects, differs.
        $bounded=quiet -AsObject -WorkingDirectory $path -Environment $Environment git status
        & $success $bounded
        & $assert @($bounded.Data.Entries).Count 300;& $assert $bounded.Data.Digest.Mode 'HotPaths';& $assert $bounded.Data.Digest.Omitted 300
        $lifted=quiet -AsObject -NoBudget -WorkingDirectory $path -Environment $Environment git status
        & $success $lifted
        & $assert @($lifted.Data.Entries).Count 300;& $assert $lifted.Data.Digest.Mode 'List';& $assert $lifted.Data.Digest.Omitted 0
        & $assert ((@($lifted.Data.Digest.Listed|ForEach-Object {[string]$_.Path})) -join '|') ($names -join '|')
        & $assert @($lifted.Data.Digest.HotPaths).Count 0
        # No delivery is made here: the gain case of this suite requires that no Git result was serialized, and the
        # delivery without a budget is Core's, checked by HandlerOptions.Tests.ps1 and the C# delivery cases.
    }.GetNewClosure()
    $cases
}
