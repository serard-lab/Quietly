#requires -Version 7.7
Set-StrictMode -Version Latest
function Test-QuietWatch {
    <#
    .SYNOPSIS
    Checks the file-system repetition through the public command: a watched change runs the native command again, and the batch tells what changed.
    .PARAMETER Fixture
    Built native-process test fixture.
    .PARAMETER Dotnet
    Runtime executable for the fixture.
    .PARAMETER RunDirectory
    Directory of the run, where the watched tree is created.
    #>
    param([string]$Fixture,[string]$Dotnet,[string]$RunDirectory)

    # A change names its full path, with the separators of the host.
    $tree = [IO.Path]::GetFullPath([IO.Path]::Combine($RunDirectory,'watch-tree'))
    $null = [IO.Directory]::CreateDirectory([IO.Path]::Combine($tree,'skipped'))
    $rules = [IO.Path]::Combine($tree,'watch.rules')
    [IO.File]::WriteAllText($rules,"# read like a .gitignore, from its own folder`nskipped/`n")
    $note = [IO.Path]::Combine($tree,'note.txt')
    $batches = [Collections.Generic.List[object]]::new()
    $told = [Collections.Generic.List[object]]::new()
    $calls = @{
        FilePath = $Dotnet
        ArgumentList = @($Fixture,'args','watch')
        TimeoutSeconds = 5
        DataFactory = { @{ Iteration = $batches.Count + 1 } }.GetNewClosure()
        OnComplete = {
            param($runtime)
            $batches.Add($runtime.Watch)
            if($batches.Count -eq 1){
                # Three changes after the first execution; only the last one is watched.
                [IO.File]::WriteAllText([IO.Path]::Combine($tree,'skipped','inner.txt'),'skipped by the pattern file')
                [IO.File]::WriteAllText([IO.Path]::Combine($tree,'other.log'),'outside the only pattern')
                [IO.File]::WriteAllText($note,'watched')
            }
            $runtime.Data
        }.GetNewClosure()
    }
    $onWatch = {param($watch) $told.Add($watch)}.GetNewClosure()
    $cancel = [Threading.CancellationTokenSource]::new()
    try {
        $cancel.CancelAfter(60000)
        $results = [Collections.Generic.List[object]]::new()
        $null = quiet -Watch $tree -WatchSkipFromFile $rules -WatchOnly '*.txt' -WatchSettle 50ms -OnWatch $onWatch -AsObject -CancellationToken $cancel.Token @calls |
            ForEach-Object { $results.Add($_); $results.Count } | Select-Object -First 2
        if($results.Count -ne 2 -or $batches.Count -ne 2){throw "A watched change did not run the command a second time: $($results.Count) results, $($batches.Count) batches."}
        for($i = 0; $i -lt 2; $i++){
            Invoke-QuietConformance $results[$i]
            Assert-QuietEqual $results[$i].Outcome Success
            Assert-QuietEqual $results[$i].Data.Iteration ($i+1)
        }
        if($results[0].InvocationId -eq $results[1].InvocationId){throw 'Watch reused an invocation identity.'}
        Assert-QuietEqual $batches[0].Trigger Start
        Assert-QuietEqual $batches[0].Changes.Count 0
        Assert-QuietEqual $batches[1].Trigger FileSystem
        Assert-QuietEqual $batches[1].Overflow $false
        $paths = @($batches[1].Changes | ForEach-Object { $_.Path } | Sort-Object -Unique)
        if($paths.Count -ne 1 -or $paths[0] -ne $note -or 'Created' -notin @($batches[1].Changes | ForEach-Object { $_.Kind })){
            throw "The batch did not hold the creation of the watched file alone: $(@($batches[1].Changes | ForEach-Object { "$($_.Kind) $($_.Path)" }) -join ', ')"
        }
        # OnWatch is told once, of the batch that started the second execution; the first execution has nothing to tell.
        if($told.Count -ne 1 -or ![object]::ReferenceEquals($told[0],$batches[1])){throw "OnWatch did not receive the batch of the second execution: $($told.Count) calls."}
    } finally { $cancel.Dispose() }

    $refusals = [ordered]@{
        'WatchRequired: OnWatch' = { quiet -OnWatch {} @calls }
        'WatchRequired: WatchSkip' = { quiet -WatchSkip '*.log' @calls }
        'WatchPathNotFound: *missing' = { quiet -Watch ([IO.Path]::Combine($tree,'missing')) @calls }
        # The former interval form now names a path.
        'WatchPathNotFound: *200ms' = { quiet -Watch 200ms @calls }
        'UnknownQuietOption: -WatchOnKeypress' = { quiet -WatchOnKeypress @calls }
        'InvalidWatchSettle*' = { quiet -Watch $tree -WatchSettle 0ms @calls }
        'InvalidWatchPattern: !' = { quiet -Watch $tree -WatchSkip '!' @calls }
        'WatchPatternFileNotFound: *missing' = { quiet -Watch $tree -WatchOnlyFromFile ([IO.Path]::Combine($tree,'missing')) @calls }
        'WatchCannotCaptureRecall*' = { quiet -Watch $tree -SaveRecall @calls }
    }
    foreach($expected in $refusals.Keys){
        $code = $null
        try { $null = & $refusals[$expected] } catch { $code = $_.Exception.Message }
        if($code -notlike $expected){throw "A Watch call was not refused with '$expected': '$code'"}
    }
    if($batches.Count -ne 2){throw 'A refused Watch call ran its command.'}
}
