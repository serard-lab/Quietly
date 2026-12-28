#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsTests.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsWorker.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunFormat.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietScriptsTestWorkerCount {
    <#
    .SYNOPSIS
    Number of worker processes run at once: every processor but two unless limited, never more than the files.
    .DESCRIPTION
    Two processors are left to the supervisor, the monitor and the system. Each worker starts more processes of its own
    (child pwsh, git, quiet): measured on 12 processors with one worker each, a file ran seven times slower in a full
    run than alone. ThrottleLimit lowers the count on a machine that must stay responsive.
    .PARAMETER ThrottleLimit
    Requested limit; 0 selects the processor count minus two, at least one.
    .PARAMETER FileCount
    Number of planned test files.
    .PARAMETER ProcessorCount
    Logical processors available.
    #>
    param([ValidateRange(0,64)][int]$ThrottleLimit=0,[Parameter(Mandatory)][ValidateRange(1,2147483647)][int]$FileCount,[ValidateRange(1,4096)][int]$ProcessorCount=[Environment]::ProcessorCount)
    $limit=if($ThrottleLimit -eq 0){[Math]::Max(1,$ProcessorCount-2)}else{$ThrottleLimit}
    [Math]::Min($limit,$FileCount)
}

function ConvertTo-QuietScriptsTestKey {
    <#
    .SYNOPSIS
    Names a test file by its path relative to the tests root, with forward slashes, so durations survive another checkout.
    .PARAMETER Path
    Full test file path.
    .PARAMETER TestsRoot
    Full tests root.
    #>
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$TestsRoot)
    [IO.Path]::GetRelativePath($TestsRoot,$Path).Replace([string][IO.Path]::DirectorySeparatorChar,'/')
}

function Read-QuietScriptsTestDurations {
    <#
    .SYNOPSIS
    Reads the per-file durations saved by the newest earlier runs: relative test path to seconds, the newest value winning.
    .DESCRIPTION
    Run directories are named by their UTC start time, so their ordinal order is their age. An unreadable, oversized
    or malformed durations.json, and any entry without a path or a finite non-negative duration, is skipped.
    .PARAMETER ReportRoot
    Directory holding earlier run directories.
    .PARAMETER Limit
    Most durations.json files read.
    #>
    param([Parameter(Mandatory)][string]$ReportRoot,[ValidateRange(1,1000)][int]$Limit=20)
    $durations=[Collections.Generic.Dictionary[string,double]]::new([StringComparer]::OrdinalIgnoreCase)
    if(![IO.Directory]::Exists($ReportRoot)){return ,$durations}
    $runs=[string[]][IO.Directory]::GetDirectories($ReportRoot)
    [Array]::Sort($runs,[StringComparer]::Ordinal);[Array]::Reverse($runs)
    $read=0
    foreach($run in $runs){
        $path=[IO.Path]::Combine($run,'durations.json')
        if(![IO.File]::Exists($path) -or [IO.FileInfo]::new($path).Length -gt 1MB){continue}
        # PSMutant-Equivalent: $false -> $true: the first argument only makes a writer emit a byte order mark, and this encoding only reads.
        try{$data=[IO.File]::ReadAllText($path,[Text.UTF8Encoding]::new($false,$true))|ConvertFrom-Json -AsHashtable}catch{continue}
        $read++
        # Anything but a dictionary (an array, a number, null) has no Files: null, whose single entry is then skipped. Strict mode refuses to index it.
        $files=if($data -is [Collections.IDictionary]){$data['Files']}
        foreach($entry in @($files)){
            if($entry -isnot [Collections.IDictionary] -or $entry['Path'] -isnot [string]){continue}
            # TryParse sets the value in every case.
            $seconds=[double]::NaN
            if(![double]::TryParse([string]$entry['Seconds'],[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$seconds) -or ![double]::IsFinite($seconds) -or $seconds -lt 0){continue}
            if(!$durations.ContainsKey($entry['Path'])){$durations[$entry['Path']]=$seconds}
        }
        if($read -ge $Limit){break}
    }
    ,$durations
}

function Get-QuietScriptsTestLines {
    <#
    .SYNOPSIS
    Returns the start line of each It command of a test file, read from its syntax tree without running it, or none if one has no literal body.
    .DESCRIPTION
    Pester selects a test by the line its It command starts on (Filter.Line matches $MyInvocation.ScriptLineNumber), even
    when -ForEach data or a line continuation moves its script block to a later line. A syntax error or an It whose body is
    not a literal script block returns no line, so the file is never split.
    .PARAMETER Path
    Full test file path.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile($Path,[ref]$tokens,[ref]$errors)
    if($errors.Count){return ,[int[]]@()}
    $lines=[Collections.Generic.SortedSet[int]]::new()
    foreach($command in $ast.FindAll({param($node)$node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ieq 'It'},$true)){
        $body=@($command.CommandElements|Where-Object {$_ -is [Management.Automation.Language.ScriptBlockExpressionAst]})
        if(!$body.Count){return ,[int[]]@()}
        [void]$lines.Add($command.Extent.StartLineNumber)
    }
    ,[int[]]@($lines)
}

function Get-QuietScriptsTestShardPlan {
    <#
    .SYNOPSIS
    Plans the work items of a parallel run, longest first: one per test file, or several for a file too long for one worker.
    .DESCRIPTION
    A file whose recorded duration exceeds the target (the recorded total over twice the workers, at least MinimumSeconds)
    is split into that many parts, its It bodies dealt round-robin so neighbouring slow tests land in different parts.
    Each part runs the file excluding the lines of the other parts: a Pester line filter would include its tests explicitly,
    which runs them despite their -Skip condition. Files without a recorded duration lead, largest first, and are
    never split. Ties keep ordinal path order, then part order.
    .PARAMETER Files
    Full test file paths.
    .PARAMETER TestsRoot
    Full tests root, against which recorded durations are keyed.
    .PARAMETER Durations
    Relative test path to recorded seconds (Read-QuietScriptsTestDurations).
    .PARAMETER Sizes
    Full test file path to its size in bytes.
    .PARAMETER TestLines
    Full test file path to its It command lines (Get-QuietScriptsTestLines); a file absent or with fewer than two is not split.
    .PARAMETER Workers
    Simultaneous worker processes.
    .PARAMETER NoSplit
    Keeps every file whole, as a run with name or tag filters must: its excluded tests would hide a part's missing ones.
    .PARAMETER MinimumSeconds
    Shortest part worth its own process.
    #>
    param([Parameter(Mandatory)][string[]]$Files,[Parameter(Mandatory)][string]$TestsRoot,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.IDictionary]$Durations,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.IDictionary]$Sizes,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.IDictionary]$TestLines,[Parameter(Mandatory)][ValidateRange(1,64)][int]$Workers,[switch]$NoSplit,[ValidateRange(1,86400)][double]$MinimumSeconds=20)
    $known=@{}
    foreach($file in $Files){
        $key=ConvertTo-QuietScriptsTestKey -Path $file -TestsRoot $TestsRoot
        # The interface cast reaches Contains on dictionaries that implement it explicitly (Dictionary<TKey,TValue>).
        if(([Collections.IDictionary]$Durations).Contains($key)){$known[$file]=[double]$Durations[$key]}
    }
    $total=0.0;foreach($seconds in $known.Values){$total+=$seconds}
    $target=[Math]::Max($MinimumSeconds,$total/(2*$Workers))
    $items=[Collections.Generic.List[object]]::new()
    foreach($file in $Files){
        $isKnown=$known.ContainsKey($file)
        # A file absent from TestLines reads one line 0, and a file without a duration reads 0 seconds: neither is split.
        $lines=[int[]]@($TestLines[$file])
        # At least one part, at most one per test line: a file with fewer than two lines stays whole.
        $parts=if($NoSplit){1}else{[int][Math]::Max(1,[Math]::Min($lines.Count,[Math]::Ceiling([double]$known[$file]/$target)))}
        for($part=0;$part -lt $parts;$part++){
            $selected=[string[]]@(if($parts -gt 1){for($index=$part;$index -lt $lines.Count;$index+=$parts){$file+':'+$lines[$index]}})
            # One part excludes nothing: every index modulo 1 is its own part.
            $excluded=[string[]]@(for($index=0;$index -lt $lines.Count;$index++){if($index % $parts -ne $part){$file+':'+$lines[$index]}})
            $items.Add([pscustomobject]@{File=$file;Part=$part+1;Parts=$parts;Lines=$selected;ExcludedLines=$excluded;Known=$isKnown;Weight=$(if($isKnown){$known[$file]/$parts}else{[double]$Sizes[$file]})})
        }
    }
    $items.Sort([Comparison[object]]{param($left,$right)
        # False sorts before true: files without a recorded duration lead.
        $byKnown=$left.Known.CompareTo($right.Known)
        if($byKnown){return $byKnown}
        $byWeight=$right.Weight.CompareTo($left.Weight)
        if($byWeight){return $byWeight}
        $byFile=[string]::CompareOrdinal($left.File,$right.File)
        if($byFile){return $byFile}
        $left.Part.CompareTo($right.Part)
    })
    Write-Output -NoEnumerate -InputObject $items.ToArray()
}

function Get-QuietScriptsCoverageGroups {
    <#
    .SYNOPSIS
    Deals the test files of a coverage run into groups: heaviest file first, into the lightest group.
    .DESCRIPTION
    Measuring coverage costs a process a fixed time whatever it runs, so a coverage run starts one process per group
    of files, never one per file, and each runs its group once. The caller chooses how many groups: one per worker, or
    more of them, smaller, when a later run may reuse the groups that no change reaches
    (Invoke-QuietScriptsParallelTestWorker). A file weighs its recorded duration; without one, its size at the recorded
    seconds per byte, or its size alone when no file has a duration. Of two groups as light, the one with fewer files
    takes the file, so no group stays empty. Each group is a work item of Invoke-QuietScriptsTestShards: File names it
    by its first file, Files lists its files in plan order.
    .PARAMETER Files
    Full test file paths, in plan order.
    .PARAMETER TestsRoot
    Full tests root, against which recorded durations are keyed.
    .PARAMETER Durations
    Relative test path to recorded seconds (Read-QuietScriptsTestDurations).
    .PARAMETER Sizes
    Full test file path to its size in bytes.
    .PARAMETER Workers
    Number of groups: the worker processes of the run, or more for smaller groups; never more groups than files.
    #>
    param([Parameter(Mandatory)][string[]]$Files,[Parameter(Mandatory)][string]$TestsRoot,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.IDictionary]$Durations,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.IDictionary]$Sizes,[Parameter(Mandatory)][ValidateRange(1,64)][int]$Workers)
    $known=@{};$seconds=0.0;$bytes=0.0
    foreach($file in $Files){
        $key=ConvertTo-QuietScriptsTestKey -Path $file -TestsRoot $TestsRoot
        if(([Collections.IDictionary]$Durations).Contains($key)){$known[$file]=[double]$Durations[$key];$seconds+=$known[$file];$bytes+=[double]$Sizes[$file]}
    }
    # Without a usable rate a byte weighs one: only the order of the sizes matters then.
    $rate=if($seconds -gt 0 -and $bytes -gt 0){$seconds/$bytes}else{1.0}
    $weights=@{}
    foreach($file in $Files){$weights[$file]=if($known.ContainsKey($file)){$known[$file]}else{[double]$Sizes[$file]*$rate}}
    $order=[Collections.Generic.List[string]]::new([string[]]$Files)
    $order.Sort([Comparison[string]]{param($left,$right)
        $byWeight=$weights[$right].CompareTo($weights[$left])
        if($byWeight){return $byWeight}
        [string]::CompareOrdinal($left,$right)
    })
    $count=[Math]::Min($Workers,$Files.Count)
    $loads=[double[]]::new($count)
    $indexes=[int[]]@(for($index=0;$index -lt $count;$index++){$index})
    $members=@(foreach($index in $indexes){,[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)})
    foreach($file in $order){
        # Sort-Object is stable: of the groups as light and as small, the first one takes the file.
        $lightest=@($indexes|Sort-Object @{Expression={$loads[$_]}},@{Expression={$members[$_].Count}})[0]
        $loads[$lightest]+=$weights[$file];[void]$members[$lightest].Add($file)
    }
    $groups=@(for($index=0;$index -lt $count;$index++){
        $own=[string[]]@($Files|Where-Object {$members[$index].Contains($_)})
        [pscustomobject]@{File=$own[0];Files=$own;Part=1;Parts=1;Lines=[string[]]@();ExcludedLines=[string[]]@();Weight=$loads[$index]}
    })
    Write-Output -NoEnumerate -InputObject $groups
}

function New-QuietScriptsTestShardRequest {
    <#
    .SYNOPSIS
    Derives the request of one work item's worker from the run request: same tools, seed and roots, its own files.
    .DESCRIPTION
    A file or a part of one runs without coverage. A coverage group (Get-QuietScriptsCoverageGroups) measures the
    targets of the run and saves its commands; the threshold applies to the merged groups only, never to one of them.
    .PARAMETER Request
    Run request (request.json read as a hashtable).
    .PARAMETER Item
    Work item (Get-QuietScriptsTestShardPlan or Get-QuietScriptsCoverageGroups); its ExcludedLines become a Pester exclude-line filter.
    .PARAMETER Directory
    The item's own run directory.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Request,[Parameter(Mandatory)]$Item,[Parameter(Mandatory)][string]$Directory)
    $plan=[ordered]@{}
    foreach($entry in $Request['Plan'].GetEnumerator()){$plan[$entry.Key]=$entry.Value}
    $group=$Item.PSObject.Properties['Files']
    $plan['Files']=[string[]]@(if($group){$group.Value}else{$Item.File})
    $targets=if($group){[pscustomobject]@{Paths=[string[]]@($Request['Configuration']['CodeCoverage']['Path']);Threshold=[double]$Request['CoverageTarget']}}
    $configuration=New-QuietScriptsPesterConfiguration -Plan $plan -RunDirectory $Directory -CoverageTargets $targets
    if(@($Item.ExcludedLines).Count){$configuration.Filter['ExcludeLine']=[string[]]@($Item.ExcludedLines)}
    [ordered]@{
        WorkspaceRoot=$Request['WorkspaceRoot'];ScriptsRoot=$Request['ScriptsRoot'];RunDirectory=$Directory;Seed=$Request['Seed'];PesterModulePath=$Request['PesterModulePath']
        Plan=$plan;CoverageTarget=$null;CoverageCommands=[bool]$group;Configuration=$configuration;Announce=$true
        # Read by a Quietly launcher only: the engine it imports and the run's own time limit.
        EngineManifest=$Request['EngineManifest'];TimeoutSeconds=$Request['TimeoutSeconds']
    }
}

function Read-QuietScriptsTestShard {
    <#
    .SYNOPSIS
    Collects what one finished work item's worker saved: its report, its JUnit document, its coverage commands, or why none can be used.
    .PARAMETER Item
    Work item (Get-QuietScriptsTestShardPlan).
    .PARAMETER Directory
    The item's run directory.
    .PARAMETER Seconds
    Wall-clock duration of the worker.
    #>
    param([Parameter(Mandatory)]$Item,[Parameter(Mandatory)][string]$Directory,[double]$Seconds)
    $report=$null;$junit=$null;$problem=$null
    $reportPath=[IO.Path]::Combine($Directory,'report.json')
    if([IO.File]::Exists($reportPath)){
        # -ErrorAction Stop makes a missing or locked file an exception that the catch handles, not an error record on the error stream.
        try{$report=Get-Content -LiteralPath $reportPath -Raw -Encoding utf8 -ErrorAction Stop|ConvertFrom-Json -AsHashtable}catch{$problem='report.json is unreadable'}
        try{$junit=[xml](Get-Content -LiteralPath ([IO.Path]::Combine($Directory,'results.junit.xml')) -Raw -Encoding utf8 -ErrorAction Stop)}catch{$junit=$null}
    }else{
        $statusPath=[IO.Path]::Combine($Directory,'status.json')
        $saved=try{(Get-Content -LiteralPath $statusPath -Raw -Encoding utf8 -ErrorAction Stop|ConvertFrom-Json -AsHashtable)['Error']}catch{$null}
        $problem=if([string]::IsNullOrWhiteSpace([string]$saved)){'the worker saved no report'}else{[string]$saved}
    }
    # Only a coverage group saves its commands; any other item, and an unreadable document, reads null.
    $commands=try{[IO.File]::ReadAllText([IO.Path]::Combine($Directory,'coverage.commands.json'),[Text.Encoding]::UTF8)|ConvertFrom-Json -AsHashtable}catch{$null}
    [pscustomobject]@{Item=$Item;File=$Item.File;Directory=$Directory;Seconds=$Seconds;Report=$report;JUnit=$junit;Coverage=$commands;Error=$problem}
}

function Merge-QuietScriptsCoverageGroupReports {
    <#
    .SYNOPSIS
    Combines the coverage groups of a run into one report, whose coverage counts every command that any group executed.
    .DESCRIPTION
    The tests merge as work items do (Merge-QuietScriptsTestShardReports), each group under the name of its first file.
    Every group analyzes the same libraries, so each must list the same commands, executed or missed: the percentage is
    the commands executed by at least one group over the commands analyzed. A group without commands, with other
    commands than the first group, or a run that analyzed none, leaves the coverage unknown and the run incomplete.
    Coverage lists the commands no group executed (library:start line:start column:end line:end column).
    .PARAMETER Plan
    Run plan (Kind, Files, Partial).
    .PARAMETER Seed
    Seed of the run.
    .PARAMETER Groups
    Planned groups (Get-QuietScriptsCoverageGroups).
    .PARAMETER Shards
    Results of Read-QuietScriptsTestShard, in any order.
    .PARAMETER CoverageTarget
    Minimum percentage of the run.
    .PARAMETER CoveragePlan
    Optional PR partition of test files and measured commands from intact groups.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Plan,[int]$Seed,[Parameter(Mandatory)][object[]]$Groups,[Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Shards,[Parameter(Mandatory)][double]$CoverageTarget,[Collections.IDictionary]$CoveragePlan)
    $named=[ordered]@{}
    foreach($entry in $Plan.GetEnumerator()){$named[$entry.Key]=$entry.Value}
    $named['Files']=[string[]]@(foreach($group in $Groups){$group.File})
    $report=Merge-QuietScriptsTestShardReports -Plan $named -Seed $Seed -Shards $Shards
    $report['Files']=[string[]]@($Plan['Files'])
    $analyzed=$null
    $executed=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $comparable=$Shards.Count -eq $Groups.Count
    foreach($shard in $Shards){
        if($shard.Coverage -isnot [Collections.IDictionary]){$comparable=$false;continue}
        # A list that is absent reads as nothing, not as one unnamed command.
        $hit=[string[]]@($shard.Coverage['Executed']|Where-Object {$_})
        $own=[Collections.Generic.HashSet[string]]::new([string[]]@($hit+@($shard.Coverage['Missed']|Where-Object {$_})),[StringComparer]::Ordinal)
        if($null -eq $analyzed){$analyzed=$own}elseif(!$analyzed.SetEquals($own)){$comparable=$false}
        $executed.UnionWith($hit)
    }
    if($comparable -and $analyzed.Count -gt 0){
        if($CoveragePlan){
            # Only fresh processes define the denominator. An old hit cannot introduce a command or hide its removal.
            $remaining=[Collections.Generic.HashSet[string]]::new([string[]]$CoveragePlan.Files,[StringComparer]::Ordinal)
            $measurements=[Collections.Generic.List[object]]::new()
            foreach($shard in $Shards){
                $files=[string[]]@(foreach($file in $shard.Item.Files){ConvertTo-QuietScriptsTestKey -Path $file -TestsRoot $Plan.TestsRoot})
                $measurements.Add([ordered]@{Files=$files;Executed=$shard.Coverage.Executed})
            }
            foreach($prior in $CoveragePlan.Groups){
                if(!$analyzed.IsSupersetOf([string[]]$prior.Executed)){throw 'ScriptsCoverageCommandsChanged'}
                $executed.UnionWith([string[]]$prior.Executed)
                $measurements.Add($prior)
            }
            foreach($measurement in $measurements){
                foreach($file in $measurement.Files){
                    if(!$remaining.Remove($file)){throw 'ScriptsCoverageGroupUnexpected'}
                }
            }
            if($remaining.Count){throw 'ScriptsCoverageGroupMissing'}
            $report['CoverageGroups']=$measurements.ToArray()
            $report['ReusedGroups']=$CoveragePlan.Groups.Count
        }
        $percent=100.0*$executed.Count/$analyzed.Count
        $missed=[string[]]@($analyzed|Where-Object {!$executed.Contains($_)})
        [Array]::Sort($missed,[StringComparer]::Ordinal)
        $report['Coverage']=[ordered]@{Percent=[Math]::Round($percent,2);Target=$CoverageTarget;Met=[bool]($percent -ge $CoverageTarget);Analyzed=$analyzed.Count;Executed=$executed.Count;Missed=$missed}
    }else{
        $report['Incomplete']=$true
        $report['Coverage']=[ordered]@{Percent=$null;Target=$CoverageTarget;Met=$false;Analyzed=0;Executed=0;Missed=[string[]]@()}
    }
    if(!$report['Coverage'].Met){$report['State']='Failed'}
    $report
}

function Merge-QuietScriptsTestShardReports {
    <#
    .SYNOPSIS
    Combines the work items' reports, in plan file order, into one report of the shape ConvertTo-QuietScriptsTestReport returns.
    .DESCRIPTION
    An item without a usable report (crashed, unreadable, malformed counts or never run) counts as one failure and makes
    the run incomplete. The parts of a split file each discover every test and run only their own, the rest counted as
    NotRun: the merge keeps only the executed cases and, when no part failed, requires every part to discover the same
    tests and the parts together to run each of them once. A run without any executed test is incomplete. Coverage is
    never measured across processes.
    .PARAMETER Plan
    Run plan (Kind, Files, Partial).
    .PARAMETER Seed
    Seed of the run.
    .PARAMETER Shards
    Results of Read-QuietScriptsTestShard, in any order.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Plan,[int]$Seed,[Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Shards)
    $byFile=[Collections.Generic.Dictionary[string,Collections.Generic.List[object]]]::new([StringComparer]::Ordinal)
    foreach($shard in $Shards){
        if(!$byFile.ContainsKey($shard.File)){$byFile[$shard.File]=[Collections.Generic.List[object]]::new()}
        $byFile[$shard.File].Add($shard)
    }
    $totals=[ordered]@{Passed=0;Failed=0;Skipped=0;NotRun=0}
    $incomplete=$false
    $cases=[Collections.Generic.List[object]]::new();$failures=[Collections.Generic.List[object]]::new()
    $fail={param([string]$File,[string]$Problem)
        $failures.Add([ordered]@{Name=[IO.Path]::GetFileName($File);File=$File;Message=('ScriptsTestShardFailed: '+$Problem);StackTrace=''})
        $totals.Failed++
    }
    foreach($file in [string[]]@($Plan['Files'])){
        # A file without any result reads null, which sorts to no shard.
        $group=@($byFile[$file]|Sort-Object {$_.Item.Part})
        # PSMutant-Equivalent: 0 -> (-1): the parts of one file come from one plan, so the first and the last carry the same count.
        $parts=if($group.Count){[int]$group[0].Item.Parts}else{1}
        $split=$parts -gt 1
        $verifiable=$group.Count -eq $parts;$discovered=[Collections.Generic.HashSet[long]]::new();$executed=0L
        if($group.Count -lt $parts){$incomplete=$true;& $fail $file ('{0} of {1} part(s) never run' -f ($parts-$group.Count),$parts)}
        foreach($shard in $group){
            $report=$shard.Report
            # A report that is not a dictionary has no counts, which the count check rejects; strict mode refuses to index it.
            $problem=$shard.Error
            if(!$problem -and $report -isnot [Collections.IDictionary]){$problem='malformed report counts'}
            if(!$problem){foreach($name in $totals.Keys){if($report[$name] -isnot [long] -and $report[$name] -isnot [int] -or $report[$name] -lt 0){$problem='malformed report counts'}}}
            if($problem){$incomplete=$true;$verifiable=$false;& $fail $file $problem;continue}
            $totals.Passed+=[int]$report['Passed'];$totals.Failed+=[int]$report['Failed'];$totals.Skipped+=[int]$report['Skipped']
            if($split){
                # A failed part may leave its tests unrun: the failure already fails the run, so the split is not checked.
                if($report['Failed'] -gt 0){$verifiable=$false}
                else{$run=[long]$report['Passed']+[long]$report['Skipped'];[void]$discovered.Add($run+[long]$report['NotRun']);$executed+=$run}
            }
            else{$totals.NotRun+=[int]$report['NotRun']}
            if($report['Incomplete'] -ne $false){$incomplete=$true}
            foreach($case in @($report['Cases'])){if($null -ne $case -and (!$split -or [string]$case['Result'] -cne 'NotRun')){$cases.Add($case)}}
            foreach($failure in @($report['Failures'])){if($null -ne $failure){$failures.Add($failure)}}
        }
        # Every part discovered the same count, which is the count the parts ran together.
        if($split -and $verifiable -and !$discovered.SetEquals([long[]]@($executed))){
            $incomplete=$true;& $fail $file ('its {0} parts did not run each discovered test exactly once' -f $parts)
        }
    }
    if($totals.Passed+$totals.Failed+$totals.Skipped -eq 0){$incomplete=$true}
    [ordered]@{
        Project='Scripts.Tests';Kind=[string]$Plan['Kind'];State=$(if(!$incomplete -and $totals.Failed -eq 0){'Success'}else{'Failed'})
        Passed=$totals.Passed;Failed=$totals.Failed;Skipped=$totals.Skipped;NotRun=$totals.NotRun;Total=$totals.Passed+$totals.Failed+$totals.Skipped
        Partial=[bool]$Plan['Partial'];Incomplete=$incomplete;Seed=$Seed
        Files=[string[]]@($Plan['Files']);Coverage=$null;Cases=$cases.ToArray();Failures=$failures.ToArray()
    }
}

function Format-QuietScriptsCoverageSummary {
    <#
    .SYNOPSIS
    Says on one line what a merged coverage run measured, and names the first commands no group executed.
    .PARAMETER Coverage
    Coverage of Merge-QuietScriptsCoverageGroupReports.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Coverage)
    $invariant=[Globalization.CultureInfo]::InvariantCulture
    # The percentage is already rounded to two decimals; only the decimal separator must not follow the culture.
    $percent=if($null -eq $Coverage['Percent']){'unknown'}else{([double]$Coverage['Percent']).ToString($invariant)+' %'}
    $line='Coverage: {0} of {1} command(s), target {2} %' -f $percent,$Coverage['Analyzed'],([double]$Coverage['Target']).ToString($invariant)
    $missed=[string[]]@($Coverage['Missed'])
    if($missed.Count){$line+='; missed '+(($missed|Select-Object -First 3) -join ', ')+$(if($missed.Count -gt 3){' and {0} more (report.json)' -f ($missed.Count-3)})}
    $line
}

function Merge-QuietScriptsJUnitDocuments {
    <#
    .SYNOPSIS
    Puts the test suites of every work item's JUnit document under one testsuites root, numbered in order, with summed counters.
    .DESCRIPTION
    A part of a split file lists only its executed test cases, so its suite counts them and none as disabled. An item
    without a JUnit document gets a suite holding one failed test case, so the failure stays visible to JUnit readers.
    The root sums its suites; its time is the total worker time, not the wall-clock duration of the run.
    .PARAMETER Shards
    Results of Read-QuietScriptsTestShard, in report order.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Shards)
    $merged=[xml]::new()
    [void]$merged.AppendChild($merged.CreateXmlDeclaration('1.0','utf-8',$null))
    $root=$merged.AppendChild($merged.CreateElement('testsuites'))
    $root.SetAttribute('name','Pester')
    $counters=[ordered]@{tests=0.0;errors=0.0;failures=0.0;disabled=0.0;time=0.0}
    $id=0
    foreach($shard in $Shards){
        if($shard.JUnit -isnot [xml] -or $null -eq $shard.JUnit.DocumentElement -or $shard.JUnit.DocumentElement.LocalName -cne 'testsuites'){
            $suite=$merged.CreateElement('testsuite')
            foreach($pair in @(@('name',$shard.File),@('tests','1'),@('errors','0'),@('failures','1'),@('disabled','0'),@('skipped','0'),@('time','0'))){$suite.SetAttribute($pair[0],$pair[1])}
            $case=$suite.AppendChild($merged.CreateElement('testcase'))
            $case.SetAttribute('name',[IO.Path]::GetFileName($shard.File));$case.SetAttribute('status','Failed');$case.SetAttribute('classname',[IO.Path]::GetFileName($shard.File))
            $failure=$case.AppendChild($merged.CreateElement('failure'))
            $failure.SetAttribute('message',(ConvertTo-QuietScriptsXmlText -Text ('ScriptsTestShardFailed: '+$(if($shard.Error){$shard.Error}else{'results.junit.xml is unreadable'}))))
            $suites=@($suite)
        }else{
            $suites=@(foreach($node in $shard.JUnit.DocumentElement.SelectNodes('testsuite')){$merged.ImportNode($node,$true)})
            if([int]$shard.Item.Parts -gt 1){foreach($suite in $suites){$suite.SetAttribute('tests',[string]$suite.SelectNodes('testcase').Count);$suite.SetAttribute('disabled','0')}}
        }
        foreach($suite in $suites){
            foreach($name in @($counters.Keys)){
                # TryParse sets the value in every case.
                $value=[double]::NaN
                if([double]::TryParse($suite.GetAttribute($name),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$value) -and [double]::IsFinite($value)){$counters[$name]+=$value}
            }
            $suite.SetAttribute('id',[string]$id);$id++;[void]$root.AppendChild($suite)
        }
    }
    # PSMutant-Equivalent: -ceq -> -eq: the names are the five lower-case keys of the counters above.
    foreach($name in $counters.Keys){$root.SetAttribute($name,$counters[$name].ToString($(if($name -ceq 'time'){'0.###'}else{'0'}),[Globalization.CultureInfo]::InvariantCulture))}
    Write-Output -NoEnumerate -InputObject $merged
}

function Wait-QuietScriptsTestShardExit {
    <#
    .SYNOPSIS
    Waits at most 100 ms for a running worker to exit, so the scheduler polls without spinning.
    .PARAMETER Process
    Oldest running worker.
    #>
    param([Parameter(Mandatory)][Diagnostics.Process]$Process)
    # PSMutant-Equivalent: 100 -> 99: one millisecond less between two polls changes no result of the run.
    # PSMutant-Equivalent: 100 -> 101: one millisecond more between two polls changes no result of the run.
    $null=$Process.WaitForExit(100)
}

function Stop-QuietScriptsTestShardWorker {
    <#
    .SYNOPSIS
    Kills a worker with its whole process tree, waits for it and releases its handle. An exited worker is only released.
    .PARAMETER Process
    Worker process.
    #>
    param([Parameter(Mandatory)][Diagnostics.Process]$Process)
    try{$Process.Kill($true);$Process.WaitForExit()}finally{$Process.Dispose()}
}

function New-QuietScriptsTestLiveShard {
    <#
    .SYNOPSIS
    Creates the live reading state of one running work item: its output log, its label, its counts so far and, in
    Tests, each test it read from the worker's own output, {Blocks, Milliseconds}, in order.
    .PARAMETER Path
    The item's output log (output.log).
    .PARAMETER Label
    Name printed in front of each of its tests.
    #>
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Label)
    @{Path=$Path;Label=$Label;Relay=$false;Position=0L;Decoder=[Text.Encoding]::UTF8.GetDecoder();Pending='';Blocks=[Collections.Generic.List[string]]::new();Indents=[Collections.Generic.List[int]]::new();Tests=[Collections.Generic.List[object]]::new();Passed=0;Failed=0;Skipped=0;Inconclusive=0;Expected=$null;Finished=$false}
}

function New-QuietScriptsTestRelayState {
    <#
    .SYNOPSIS
    Creates the parsing state of a launcher that relays one work item's tests to the run: its open blocks and its counts.
    .DESCRIPTION
    Add-QuietScriptsTestLiveLine then returns '[<mark>][<blocks> > <test>]' for a test and passes 'Tests expected: <n>'
    on; the run's live state of the item adds the item's label to each relayed test and counts it.
    #>
    @{Relay=$true;Label='';Blocks=[Collections.Generic.List[string]]::new();Indents=[Collections.Generic.List[int]]::new();Passed=0;Failed=0;Skipped=0;Inconclusive=0;Expected=$null}
}

function Add-QuietScriptsTestLiveLine {
    <#
    .SYNOPSIS
    Applies one line of a worker's detailed Pester output to its live state, and returns the event to print, if any.
    .DESCRIPTION
    'Tests expected: <n>' sets the item's expected count and prints nothing. 'Describing <name>' and 'Context <name>' open a block at their
    indentation and close the blocks indented as much or more, so a file's first Describe replaces the previous file's
    blocks. A result line belongs to the open blocks indented at least two spaces less than itself, which holds for
    Pester 6 (one space a level, a test one space past its block's children) and for two spaces a level. A result line '[+]', '[-]', '[!]' or '[?]' counts a passed, failed, skipped or inconclusive test and returns
    '[<symbol>][<label>][<blocks> > <test>] <duration>', where the symbol is a check mark (U+2713)
    for a passed test, a ballot X (U+2717) for a failed one, an infinity sign (U+221E) for a skipped one and '?' for an
    inconclusive one, and the duration is the one Pester printed for the test, without its test and setup split, in
    the Format-RunDuration format (190ms, 2s, 1m3s); a result line without a duration gets none. A line a launcher
    relayed, '[<symbol>][<blocks> > <test>]' with or without its duration, counts the same way and gets the label.
    Every other line returns nothing.
    A relay state (New-QuietScriptsTestRelayState) returns '[<symbol>][<blocks> > <test>] <duration>' for a result line instead,
    returns the 'Tests expected: <n>' line itself, and reads relayed lines as any other line.
    .PARAMETER State
    Result of New-QuietScriptsTestLiveShard or New-QuietScriptsTestRelayState.
    .PARAMETER Line
    One complete output line.
    #>
    param([Parameter(Mandatory)][hashtable]$State,[AllowEmptyString()][Parameter(Mandatory)][string]$Line)
    if($Line -cmatch '\ATests expected: (?<count>\d+)\z'){
        $State.Expected=[int]$Matches['count']
        # A relay passes it on to the run. The run prints only its discovered total; an item's count feeds the total
        # until that one is known.
        if($State.Relay){return $Line}
        return
    }
    # The mark of each result: U+2713 check mark, U+2717 ballot X, U+221E infinity, '?'.
    $marks=[ordered]@{Passed=[string][char]0x2713;Failed=[string][char]0x2717;Skipped=[string][char]0x221E;Inconclusive='?'}
    # PSMutant-Equivalent: -cmatch -> -match: the pattern holds marks and punctuation only, no letter whose case could differ.
    if(!$State.Relay -and $Line -cmatch ('\A\[(?<symbol>['+(-join $marks.Values)+'])\]\[(?<path>.+)\](?<time> \S+)?\z')){
        $symbol=$Matches['symbol']
        # The result at the place of the mark, which is told from the others ordinally.
        $State[@($marks.Keys)[[Array]::IndexOf(@($marks.Values),$symbol)]]++
        return '[{0}][{1}][{2}]{3}' -f $symbol,$State.Label,$Matches['path'],$Matches['time']
    }
    # The open blocks are indented less and less down to the Describe of the file: the first one indented past a
    # bound starts the blocks a line leaves out. No loop, so a mutated bound cannot spin.
    # The predicate reads the bound through a variable of this block: the analyzer does not follow it into the predicate.
    $outside={param([int]$Bound) $limit=$Bound;$index=$State.Indents.FindIndex([Predicate[int]]{param($indent) $indent -gt $limit});if($index -lt 0){$State.Indents.Count}else{$index}}
    if($Line -cmatch '\A(?<indent> *)(?:Describing|Context) (?<name>.+)\z'){
        # The blocks indented as much as this one or more end here.
        $keep=& $outside ($Matches['indent'].Length-1)
        $State.Blocks.RemoveRange($keep,$State.Blocks.Count-$keep);$State.Indents.RemoveRange($keep,$State.Indents.Count-$keep)
        $State.Blocks.Add($Matches['name']);$State.Indents.Add($Matches['indent'].Length)
        return
    }
    # PSMutant-Equivalent: -cnotmatch -> -notmatch: the pattern holds marks and punctuation only, no letter whose case could differ.
    if($Line -cnotmatch '\A(?<indent> +)\[(?<mark>[-+!?])\] (?<name>.+)\z'){return}
    $depth=& $outside ($Matches['indent'].Length-2);$mark=$Matches['mark'];$text=$Matches['name']
    $result=switch -CaseSensitive ($mark){'+'{'Passed'}'-'{'Failed'}'!'{'Skipped'}default{'Inconclusive'}}
    $State[$result]++
    # Pester appends the duration, and for a failure the split of test and setup time: '12ms (10ms|2ms)'.
    $name=$text -creplace '(?: is (?:skipped|inconclusive)\b.*)?(?:\s+\d[\d.,]*(?:ms|s|m))*(?:\s+\([^()]*\))?\z',''
    $path=(@($State.Blocks|Select-Object -First $depth)+@($name)) -join ' > '
    # The test's own duration, the units Pester printed before the split, in the run's format: ' 190ms', ' 2s', ' 1m3s'.
    $time='';$milliseconds=0.0
    # PSMutant-Equivalent: -creplace -> -replace: the pattern holds parentheses and spaces only, no letter whose case could differ.
    $units=[regex]::Match(($text.Substring($name.Length) -creplace '\s+\([^()]*\)\z',''),'(?:\s+\d[\d.,]*(?:ms|s|m))+\z')
    if($units.Success){
        foreach($unit in [regex]::Matches($units.Value,'(?<value>\d[\d.,]*)(?<unit>ms|s|m)')){
            $milliseconds+=[double]::Parse($unit.Groups['value'].Value.Replace(',','.'),[Globalization.CultureInfo]::InvariantCulture)*@{ms=1;s=1000;m=60000}[$unit.Groups['unit'].Value]
        }
        $time=' '+(Format-RunDuration $milliseconds)
    }
    # The mark first, so the eye finds a failure down the left edge. A relay leaves the label to the run.
    if($State.Relay){return '[{0}][{1}]{2}' -f $marks[$result],$path,$time}
    # The order and the time of each test, for a caller that weighs where a block's tests start.
    $State.Tests.Add([pscustomobject]@{Blocks=[string[]]@($State.Blocks|Select-Object -First $depth);Milliseconds=$milliseconds})
    '[{0}][{1}][{2}]{3}' -f $marks[$result],$State.Label,$path,$time
}

function Read-QuietScriptsTestLiveShard {
    <#
    .SYNOPSIS
    Reads what a running worker appended to its output log since the last call and returns the events of its lines.
    .DESCRIPTION
    Keeps an incomplete last line, and an incomplete UTF-8 sequence, for the next call. A log that does not exist yet
    reads as empty. Each complete line goes through Add-QuietScriptsTestLiveLine; the events are returned one by one.
    .PARAMETER State
    Result of New-QuietScriptsTestLiveShard.
    #>
    param([Parameter(Mandatory)][hashtable]$State)
    $events=[Collections.Generic.List[string]]::new()
    if(![IO.File]::Exists($State.Path)){return}
    $stream=[IO.FileStream]::new($State.Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try{
        $stream.Position=$State.Position
        # One read of what the log holds now; what the worker appends meanwhile waits for the next call.
        $bytes=[byte[]]::new($stream.Length-$State.Position)
        $stream.ReadExactly($bytes,0,$bytes.Length)
        # The decoder counts the chars of these bytes together with the incomplete sequence it holds.
        $chars=[char[]]::new($State.Decoder.GetCharCount($bytes,0,$bytes.Length))
        $length=$State.Decoder.GetChars($bytes,0,$bytes.Length,$chars,0,$false)
        $parts=($State.Pending+[string]::new($chars,0,$length)).Split("`n")
        for($index=0;$index -lt $parts.Length-1;$index++){
            $found=Add-QuietScriptsTestLiveLine -State $State -Line $parts[$index].TrimEnd()
            if($null -ne $found){$events.Add($found)}
        }
        $State.Pending=$parts[-1]
        $State.Position=$stream.Position
    }finally{$stream.Dispose()}
    $events.ToArray()
}
function Invoke-QuietScriptsTestShards {
    <#
    .SYNOPSIS
    Runs each work item in its own worker process, at most ThrottleLimit at once and in the given order, and returns their results.
    .DESCRIPTION
    Each item gets a directory under <run>/shards holding its request, report, JUnit, status and output logs. An item
    whose worker cannot be read is returned with its Error. Workers still running when the call ends (failure or
    interruption) are killed with their process tree.
    .PARAMETER Request
    Run request (request.json read as a hashtable).
    .PARAMETER Items
    Work items (Get-QuietScriptsTestShardPlan), in start order.
    .PARAMETER ThrottleLimit
    Maximum simultaneous workers.
    .PARAMETER ModulePath
    Library exporting the worker function.
    .PARAMETER WorkerFunction
    Function each item's process runs with its -RequestPath: Invoke-QuietScriptsTestWorker by default, or a launcher
    that runs that worker itself.
    .PARAMETER OnShard
    Called with each finished result, the finished count and the total.
    .PARAMETER OnTick
    Called at every poll, at most every 100 ms, with the running workers {Item, Index, Directory, Process, Clock},
    including those that just exited and are not collected yet.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Request,[Parameter(Mandatory)][object[]]$Items,[Parameter(Mandatory)][ValidateRange(1,64)][int]$ThrottleLimit,[Parameter(Mandatory)][string]$ModulePath,[ValidatePattern('^[A-Za-z][A-Za-z0-9-]*$')][string]$WorkerFunction='Invoke-QuietScriptsTestWorker',[scriptblock]$OnShard,[scriptblock]$OnTick)
    $pending=[Collections.Generic.Queue[object]]::new($Items)
    $active=[Collections.Generic.List[object]]::new()
    $results=[Collections.Generic.List[object]]::new()
    $index=0
    try{
        while($pending.Count -or $active.Count){
            while($pending.Count -and $active.Count -lt $ThrottleLimit){
                $item=$pending.Dequeue()
                $directory=[IO.Path]::Combine([string]$Request['RunDirectory'],'shards',$index.ToString('D4',[Globalization.CultureInfo]::InvariantCulture))
                $index++
                [void][IO.Directory]::CreateDirectory($directory)
                $requestPath=[IO.Path]::Combine($directory,'request.json')
                Write-WorkspaceJson $requestPath (New-QuietScriptsTestShardRequest -Request $Request -Item $item -Directory $directory)
                $process=Start-QuietScriptsWorkerProcess -ModulePath $ModulePath -WorkerFunction $WorkerFunction -RequestPath $requestPath -StandardOutput ([IO.Path]::Combine($directory,'output.log')) -StandardError ([IO.Path]::Combine($directory,'error.log'))
                $active.Add([pscustomobject]@{Item=$item;Index=$index-1;Directory=$directory;Process=$process;Clock=[Diagnostics.Stopwatch]::StartNew()})
            }
            # Every pass has started at least one worker that has not been collected yet.
            # PSMutant-Equivalent: 0 -> (-1): the wait only paces the poll, and every running worker bounds it alike.
            Wait-QuietScriptsTestShardExit -Process $active[0].Process
            # The workers that have exited are noted before OnTick, so that OnTick has read all their output when
            # they are collected; one exiting meanwhile waits for the next pass.
            $exited=@($active|Where-Object {$_.Process.HasExited})
            if($OnTick){$null=& $OnTick $active.ToArray()}
            foreach($shard in $exited){
                $result=Read-QuietScriptsTestShard -Item $shard.Item -Directory $shard.Directory -Seconds $shard.Clock.Elapsed.TotalSeconds
                $shard.Process.Dispose();[void]$active.Remove($shard);$results.Add($result)
                if($OnShard){$null=& $OnShard $result $results.Count $Items.Count}
            }
        }
    }finally{
        foreach($shard in $active){Stop-QuietScriptsTestShardWorker -Process $shard.Process}
    }
    Write-Output -NoEnumerate -InputObject $results.ToArray()
}

Export-ModuleMember -Function New-QuietScriptsTestLiveShard,New-QuietScriptsTestRelayState,Add-QuietScriptsTestLiveLine,Read-QuietScriptsTestLiveShard,Get-QuietScriptsTestWorkerCount,ConvertTo-QuietScriptsTestKey,Read-QuietScriptsTestDurations,Get-QuietScriptsTestLines,Get-QuietScriptsTestShardPlan,Get-QuietScriptsCoverageGroups,New-QuietScriptsTestShardRequest,Read-QuietScriptsTestShard,Merge-QuietScriptsTestShardReports,Merge-QuietScriptsCoverageGroupReports,Format-QuietScriptsCoverageSummary,Merge-QuietScriptsJUnitDocuments,Invoke-QuietScriptsTestShards
