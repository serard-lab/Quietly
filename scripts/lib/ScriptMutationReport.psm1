#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: Judges PSMutant reports against the 100 % gate, renders them as Markdown and checks that CI batches cover every selected module.

function Format-QuietScriptsMutationScore {
    <#
    .SYNOPSIS
    Formats a module score in the invariant culture ('87.5 %'), 'no mutant' for a module without one, or 'partial' for
    the row of a run that stopped before PSMutant's report, which has no score.
    .PARAMETER Score
    Score in percent, or null.
    .PARAMETER Partial
    The row counts the verdicts of a stopped run (Get-QuietScriptsMutationJournalOutcome).
    #>
    [OutputType([string])]
    param([AllowNull()]$Score,[switch]$Partial)
    if($Partial){return 'partial'}
    if($null -eq $Score){return 'no mutant'}
    ([double]$Score).ToString([Globalization.CultureInfo]::InvariantCulture)+' %'
}

function Get-QuietScriptsMutationOutcome {
    <#
    .SYNOPSIS
    Judges a PSMutant report against the selected modules.
    .DESCRIPTION
    Passed only for a full run (not Partial, Recheck or Changed) that reports no file outside the selection, has no stale
    equivalent and no runtime error, and leaves no survivor in any file. PSMutant rounds a score to one decimal, so a
    file with one survivor among thousands of mutants can show 100 %: the survivors decide, not the score. A module
    without any covered mutant passes with no row, and so does a row with no mutant left once the declared equivalents
    are excluded, which PSMutant scores 0. Mutants on lines that the module's tests never run are not scored
    (coveredLinesOnly): they are counted in Uncovered, and the coverage campaign judges those lines. Killed includes
    TimedOut, as in PSMutant. PSMutant gives a declared equivalent the status Survived in its list of mutants, although
    it leaves it out of every count: Survivors leaves it out too (Get-QuietScriptMutationSurvivors), and Equivalent
    counts it. Reasons lists every failed condition. Expected is null: it belongs to a partial outcome
    (Get-QuietScriptsMutationJournalOutcome).
    .PARAMETER Report
    Parsed report.json, or null when PSMutant wrote none.
    .PARAMETER Modules
    Selected modules, from Select-QuietScriptMutationModules: Name, Path and Equivalents.
    .PARAMETER WorkspaceRoot
    Repository root that the module paths are relative to, at the tested revision.
    #>
    param([AllowNull()]$Report,[Parameter(Mandatory)][object[]]$Modules,[Parameter(Mandatory)][string]$WorkspaceRoot)
    $reasons=[Collections.Generic.List[string]]::new()
    if($null -eq $Report){
        $reasons.Add('no report')
        return [pscustomobject][ordered]@{Passed=$false;Reasons=$reasons.ToArray();Score=$null;Total=0;Killed=0;Survived=0;TimedOut=0;Uncovered=0;Equivalent=0;Reused=0;Files=@();Survivors=@();Expected=$null}
    }
    $mode=[string]$Report.PSObject.Properties['mode']?.Value
    if($mode){$reasons.Add("mode $mode")}
    # A Partial report holds counts only: without perFile, @() would hold one null row, which strict mode refuses to read.
    $rows=@($Report.PSObject.Properties['perFile']?.Value|Where-Object {$null -ne $_})
    $files=foreach($module in $Modules){
        $row=$rows|Where-Object {$_.file -ceq $module.Path}|Select-Object -First 1
        # PSMutant scores 0 a file whose every mutant is declared equivalent (total 0): it has no mutant to judge.
        if($null -eq $row -or [int]$row.total -eq 0){
            [pscustomobject][ordered]@{Name=$module.Name;File=$module.Path;Score=$null;Total=0;Killed=0;Survived=0;TimedOut=0}
            continue
        }
        if([int]$row.survived -gt 0 -or [double]$row.score -lt 100){$reasons.Add(('{0} {1}, {2} survived' -f $module.Name,(Format-QuietScriptsMutationScore $row.score),[int]$row.survived))}
        [pscustomobject][ordered]@{Name=$module.Name;File=$module.Path;Score=[double]$row.score;Total=[int]$row.total;Killed=[int]$row.killed;Survived=[int]$row.survived;TimedOut=[int]$row.timedOut}
    }
    foreach($row in $rows){if($null -ne $row -and [string]$row.file -cnotin @($Modules.Path)){$reasons.Add("unselected file $($row.file)")}}
    $stale=@($Report.PSObject.Properties['staleEquivalents']?.Value|Where-Object {$_})
    if($stale.Count){$reasons.Add("$($stale.Count) stale equivalents")}
    $runtime=[int]($Report.PSObject.Properties['runtimeErrors']?.Value)
    if($runtime){$reasons.Add("$runtime runtime errors")}
    $listed=[pscustomobject]@{Survivors=@($Report.PSObject.Properties['mutants']?.Value|Where-Object {$_.Status -ceq 'Survived'})}
    $survivors=@(Get-QuietScriptMutationSurvivors -Modules $Modules -Results @($listed) -WorkspaceRoot $WorkspaceRoot)
    [pscustomobject][ordered]@{
        Passed=$reasons.Count -eq 0;Reasons=$reasons.ToArray();Score=$Report.PSObject.Properties['mutationScore']?.Value
        Total=[int]$Report.PSObject.Properties['total']?.Value;Killed=[int]$Report.PSObject.Properties['killed']?.Value;Survived=[int]$Report.PSObject.Properties['survived']?.Value
        TimedOut=[int]$Report.PSObject.Properties['timedOut']?.Value;Uncovered=[int]$Report.PSObject.Properties['skippedAsUncovered']?.Value
        Equivalent=[int]$Report.PSObject.Properties['declaredEquivalent']?.Value;Reused=[int]$Report.PSObject.Properties['reused']?.Value;Files=@($files);Survivors=$survivors;Expected=$null
    }
}

function Test-QuietScriptsMutationEquivalent {
    <#
    .SYNOPSIS
    Says whether a surviving mutant of a journal is declared equivalent, in the configuration or right above its line.
    .DESCRIPTION
    A configuration key names the file, the function and the description of the mutant. A record that names its
    function, as a batch result does, is declared by that exact key only, in any case, as PSMutant counts it; the journal holds no
    function, so a key of the module that ends with the description declares it. Otherwise the comment and blank lines right above
    the mutated line are read as PSMutant reads them: a PSMutant-Equivalent comment, in any case, whose description is
    the mutant's declares it.
    .PARAMETER Module
    Selected module of the mutant: Path and Equivalents.
    .PARAMETER Record
    Record of the mutant: Line and Description, and Function when it is known.
    .PARAMETER WorkspaceRoot
    Repository root that the module path is relative to.
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)]$Module,[Parameter(Mandatory)]$Record,[Parameter(Mandatory)][string]$WorkspaceRoot)
    # A journal record has no Function member: strict mode refuses the read of an absent one.
    $function=[string]$Record.PSObject.Properties['Function']?.Value
    $suffix=':'+$Record.Description
    $exact=$Module.Path+':'+$function+$suffix
    # PSMutant looks a key up in a PowerShell hashtable, which ignores case: so does this match.
    foreach($key in @($Module.Equivalents.Keys)){if($(if($function){[string]::Equals([string]$key,$exact,[StringComparison]::OrdinalIgnoreCase)}else{([string]$key).EndsWith($suffix,[StringComparison]::OrdinalIgnoreCase)})){return $true}}
    $source=[IO.File]::ReadAllLines([IO.Path]::Combine($WorkspaceRoot,$Module.Path))
    # The source may have been shortened since the run started: a line past its end has no declaration above it.
    if([int]$Record.Line -gt $source.Count){return $false}
    # A declaration applies to the next line of code: only comments and blank lines may stand between them.
    for($index=[int]$Record.Line-2;$index -ge 0 -and $source[$index] -cmatch '\A\s*(#|\z)';$index--){
        # PSMutant reads the marker in any case.
        if($source[$index] -imatch '#[ \t]*PSMutant-Equivalent[ \t]*:\s*(?<description>.+? -> .*?):\s' -and $Matches['description'] -ceq $Record.Description){return $true}
    }
    $false
}

function Get-QuietScriptsMutationJournalOutcome {
    <#
    .SYNOPSIS
    Judges the verdicts a stopped run journaled when PSMutant left no report: a partial outcome, which never passes.
    .DESCRIPTION
    Each journal line is the JSON record of one PSMutant progress line: Index, Total, Verdict (Killed, a timeout
    included, Survived or Error), File (the module's file name), Line and Description. A line that does not parse, as
    the last one of a stopped worker may not, is skipped. A survivor declared equivalent (Test-QuietScriptsMutationEquivalent)
    is counted in Equivalent only, as PSMutant does not score it. Each module row counts the mutants judged before the
    stop, without a score; Expected is the total PSMutant announced. Reasons: no report, the stop, each module with survivors, each
    file outside the selection, and the mutants that did not compile or load.
    .PARAMETER Journal
    Lines of the run's mutants.jsonl.
    .PARAMETER Modules
    Selected modules, from Select-QuietScriptMutationModules: Name, Path and Equivalents.
    .PARAMETER WorkspaceRoot
    Repository root that the module paths are relative to.
    #>
    param([AllowEmptyCollection()][string[]]$Journal=@(),[Parameter(Mandatory)][object[]]$Modules,[Parameter(Mandatory)][string]$WorkspaceRoot)
    # PSMutant names a mutant's file by its name only.
    $rows=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach($module in $Modules){$rows[[IO.Path]::GetFileName($module.Path)]=[pscustomobject]@{Module=$module;Killed=0;Survived=0}}
    $survivors=[Collections.Generic.List[object]]::new()
    $unselected=[Collections.Generic.List[string]]::new()
    $judged=0;$expected=0;$errors=0;$equivalents=0
    foreach($line in $Journal){
        $record=try{ConvertFrom-Json -InputObject $line}catch{$null}
        if($null -eq $record){continue}
        $judged++;$expected=[int]$record.Total
        $row=$null
        if(!$rows.TryGetValue([string]$record.File,[ref]$row)){
            if(!$unselected.Contains([string]$record.File)){$unselected.Add([string]$record.File)}
            continue
        }
        if([string]$record.Verdict -ceq 'Killed'){$row.Killed++;continue}
        if([string]$record.Verdict -cne 'Survived'){$errors++;continue}
        if(Test-QuietScriptsMutationEquivalent -Module $row.Module -Record $record -WorkspaceRoot $WorkspaceRoot){$equivalents++;continue}
        $row.Survived++
        $survivors.Add([pscustomobject][ordered]@{File=$row.Module.Path;Line=[int]$record.Line;Function=$null;Operator=$null;Description=[string]$record.Description})
    }
    $reasons=[Collections.Generic.List[string]]::new()
    $reasons.Add('no report')
    $reasons.Add(('stopped after {0} of {1} mutants: their verdicts come from mutants.jsonl, without a score' -f $judged,$expected))
    $files=foreach($module in $Modules){
        $row=$rows[[IO.Path]::GetFileName($module.Path)]
        if($row.Survived){$reasons.Add(('{0}, {1} survived' -f $module.Name,$row.Survived))}
        [pscustomobject][ordered]@{Name=$module.Name;File=$module.Path;Score=$null;Total=$row.Killed+$row.Survived;Killed=$row.Killed;Survived=$row.Survived;TimedOut=0}
    }
    foreach($file in $unselected){$reasons.Add("unselected file $file")}
    if($errors){$reasons.Add("$errors mutants did not compile or load")}
    $killed=[int](@($files.Killed)|Measure-Object -Sum).Sum
    [pscustomobject][ordered]@{
        Passed=$false;Reasons=$reasons.ToArray();Score=$null;Total=$killed+$survivors.Count;Killed=$killed;Survived=$survivors.Count
        TimedOut=0;Uncovered=0;Equivalent=$equivalents;Reused=0;Files=@($files);Survivors=$survivors.ToArray();Expected=$expected
    }
}

function ConvertTo-QuietScriptsMutationMarkdown {
    <#
    .SYNOPSIS
    Renders an outcome as Markdown: verdict, one row per module, then every survivor. The rows of a partial outcome,
    which has an Expected count, say partial instead of a score; a survivor without a function or an operator, as a
    journal gives it, names its file, line and description only.
    .PARAMETER Outcome
    Result of Get-QuietScriptsMutationOutcome or Get-QuietScriptsMutationJournalOutcome, or the result.json of a campaign.
    .PARAMETER State
    State of the worker: Success, Failed, Timeout or Crash.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)]$Outcome,[Parameter(Mandatory)][string]$State)
    $cell={param($Text) ([string]$Text).Replace('|','\|').Replace("`r",' ').Replace("`n",' ')}
    # The outcome shapes differ and a journal survivor has no Function or Operator: strict mode refuses an absent member, so fields are read by name.
    $field={param($Value,[string]$Name) if($null -ne $Value){$Value.PSObject.Properties[$Name]?.Value}}
    $lines=[Collections.Generic.List[string]]::new()
    $lines.Add('# Script mutation (PSMutant)')
    $lines.Add('')
    $verdict=if((& $field $Outcome 'Passed') -and $State -ceq 'Success'){'Passed'}else{'Failed'}
    $lines.Add(('{0}: state {1}, {2} mutants, {3} killed, {4} timed out, {5} survived, {6} not covered by the tests, {7} declared equivalent, {8} verdicts reused from the previous report.' -f $verdict,$State,[int](& $field $Outcome 'Total'),[int](& $field $Outcome 'Killed'),[int](& $field $Outcome 'TimedOut'),[int](& $field $Outcome 'Survived'),[int](& $field $Outcome 'Uncovered'),[int](& $field $Outcome 'Equivalent'),[int](& $field $Outcome 'Reused')))
    foreach($reason in (& $field $Outcome 'Reasons')){$lines.Add('- '+(& $cell $reason))}
    $lines.Add('')
    $lines.Add('| Module | Score | Mutants | Killed | Timed out | Survived |')
    $lines.Add('| --- | ---: | ---: | ---: | ---: | ---: |')
    $partial=$null -ne (& $field $Outcome 'Expected')
    foreach($file in (& $field $Outcome 'Files')){$lines.Add(('| {0} | {1} | {2} | {3} | {4} | {5} |' -f (& $cell (& $field $file 'Name')),(Format-QuietScriptsMutationScore (& $field $file 'Score') -Partial:$partial),[int](& $field $file 'Total'),[int](& $field $file 'Killed'),[int](& $field $file 'TimedOut'),[int](& $field $file 'Survived')))}
    if(@((& $field $Outcome 'Survivors')).Count){
        $lines.Add('')
        $lines.Add('## Survivors')
        $lines.Add('')
        foreach($survivor in (& $field $Outcome 'Survivors')){
            $label=@(((& $cell (& $field $survivor 'File'))+':'+(& $field $survivor 'Line')),(& $cell (& $field $survivor 'Function')),[string](& $field $survivor 'Operator'))|Where-Object {$_}
            $lines.Add(('- {0}: `{1}`' -f ($label -join ' '),(& $cell (& $field $survivor 'Description')).Replace('`',"'")))
        }
    }
    ($lines -join "`n")+"`n"
}

function Assert-QuietScriptMutationShards {
    <#
    .SYNOPSIS
    Accepts the result.json files of CI batches only when together they cover every required module exactly once, each passing.
    .DESCRIPTION
    Every result must have SchemaVersion 1 and name its Modules. A module missing from every result, named twice,
    unknown to the configuration, reported for another file, or in a batch that did not pass (state other than
    Success, or a failed gate) is an issue. All issues are reported together (ScriptMutationShardReportsMissing,
    ScriptMutationShardReportInvalid, ScriptMutationShardUnknown, ScriptMutationShardDuplicate,
    ScriptMutationShardMissing, ScriptMutationShardStale, ScriptMutationShardFailed). Returns the completion receipt
    {SchemaVersion, Passed, Targets}.
    .PARAMETER Modules
    Required modules, from Read-QuietScriptMutationConfig: Name and Path.
    .PARAMETER Results
    Parsed result.json documents, one per batch.
    #>
    param([Parameter(Mandatory)][object[]]$Modules,[AllowEmptyCollection()][AllowNull()][object[]]$Results=@())
    $issues=[Collections.Generic.List[string]]::new()
    $known=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach($module in $Modules){$known[[string]$module.Name]=$module}
    $seen=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $documents=@($Results|Where-Object {$null -ne $_})
    if(!$documents.Count){$issues.Add('ScriptMutationShardReportsMissing')}
    foreach($result in $documents){
        $names=@($result.PSObject.Properties['Modules']?.Value)
        # PSMutant-Equivalent: -cne -> -ne: the digit 1 has no case.
        if([string]$result.PSObject.Properties['SchemaVersion']?.Value -cne '1' -or !$names.Count){$issues.Add('ScriptMutationShardReportInvalid');continue}
        $passed=$result.PSObject.Properties['Passed']?.Value -is [bool] -and $result.Passed -and [string]$result.PSObject.Properties['State']?.Value -ceq 'Success'
        foreach($name in $names){
            $name=[string]$name
            if(!$known.ContainsKey($name)){$issues.Add('ScriptMutationShardUnknown: '+$name);continue}
            if($seen.ContainsKey($name)){$issues.Add('ScriptMutationShardDuplicate: '+$name);continue}
            $file=@($result.PSObject.Properties['Files']?.Value|Where-Object {$null -ne $_ -and [string]$_.Name -ceq $name})|Select-Object -First 1
            if($null -eq $file -or [string]$file.File -cne [string]$known[$name].Path){$issues.Add('ScriptMutationShardStale: '+$name);continue}
            if(!$passed){$issues.Add('ScriptMutationShardFailed: '+$name);continue}
            $seen.Add($name,$file)
        }
    }
    $rows=foreach($module in $Modules){
        $name=[string]$module.Name
        if(!$seen.ContainsKey($name)){
            if(!@($issues|Where-Object {$_ -cmatch (': '+[regex]::Escape($name)+'$')}).Count){$issues.Add('ScriptMutationShardMissing: '+$name)}
            continue
        }
        $file=$seen[$name]
        [pscustomobject][ordered]@{Name=$name;File=[string]$module.Path;Score=$file.Score;Total=[int]$file.Total;Killed=[int]$file.Killed;Survived=[int]$file.Survived;TimedOut=[int]$file.TimedOut}
    }
    if($issues.Count){throw ($issues -join '; ')}
    [pscustomobject][ordered]@{SchemaVersion=1;Passed=$true;Targets=@($rows)}
}

function Read-QuietScriptMutationResults {
    <#
    .SYNOPSIS
    Reads every result.json below a directory of downloaded CI batch artifacts, sorted by full path.
    .DESCRIPTION
    A missing directory holds none. A result larger than 4 MiB, a link, or a file that is not strict UTF-8 JSON throws
    ScriptMutationShardReportInvalid. Every other file of an artifact, PSMutant's report.json included, is ignored.
    .PARAMETER ReportRoot
    Directory that holds the downloaded batch artifacts.
    #>
    param([Parameter(Mandatory)][string]$ReportRoot)
    if(![IO.Directory]::Exists($ReportRoot)){return}
    foreach($file in @(Get-ChildItem -LiteralPath $ReportRoot -Recurse -File -Filter result.json|Sort-Object FullName)){
        if($file.Length -gt 4194304 -or $file.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'ScriptMutationShardReportInvalid'}
        # PSMutant-Equivalent: $false -> $true: the first argument asks for a byte order mark when encoding; this encoding only decodes, and decoding skips a leading one either way.
        try{[IO.File]::ReadAllText($file.FullName,[Text.UTF8Encoding]::new($false,$true))|ConvertFrom-Json}catch{throw 'ScriptMutationShardReportInvalid'}
    }
}

function Get-QuietScriptMutationSurvivors {
    <#
    .SYNOPSIS
    Lists the surviving mutants that the mutation gate counts: every survivor not declared equivalent.
    .DESCRIPTION
    PSMutant's list of mutants gives a declared equivalent the status Survived, as did the results of earlier batches.
    A survivor of a configured module is left out when Test-QuietScriptsMutationEquivalent declares it, by a
    configuration key or by a PSMutant-Equivalent comment right above its line. Those comments are read from WorkspaceRoot, which must therefore hold the revision the
    batches tested: a later edit that moves a line makes the answer wrong. A survivor of a file outside the configuration
    is kept. Returns {File, Line, Function, Operator, Description}, sorted by file, then line.
    .PARAMETER Modules
    Configured modules, from Read-QuietScriptMutationConfig: Path and Equivalents.
    .PARAMETER Results
    Parsed result.json documents, one per batch.
    .PARAMETER WorkspaceRoot
    Checkout at the tested revision, which the module paths are relative to.
    #>
    param([Parameter(Mandatory)][object[]]$Modules,[AllowEmptyCollection()][AllowNull()][object[]]$Results=@(),[Parameter(Mandatory)][string]$WorkspaceRoot)
    $byPath=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach($module in $Modules){$byPath[[string]$module.Path]=$module}
    $counted=foreach($result in @($Results|Where-Object {$null -ne $_})){
        # A result without survivors may omit the list: strict mode refuses a read of an absent member.
        foreach($survivor in @($result.PSObject.Properties['Survivors']?.Value|Where-Object {$null -ne $_})){
            $record=[pscustomobject][ordered]@{File=[string]$survivor.File;Line=[int]$survivor.Line;Function=[string]$survivor.Function;Operator=[string]$survivor.Operator;Description=[string]$survivor.Description}
            if($byPath.ContainsKey($record.File) -and (Test-QuietScriptsMutationEquivalent -Module $byPath[$record.File] -Record $record -WorkspaceRoot $WorkspaceRoot)){continue}
            $record
        }
    }
    @($counted)|Sort-Object -Property File,Line -CaseSensitive
}

Export-ModuleMember -Function Format-QuietScriptsMutationScore, Get-QuietScriptsMutationOutcome, Get-QuietScriptsMutationJournalOutcome, ConvertTo-QuietScriptsMutationMarkdown, Assert-QuietScriptMutationShards, Read-QuietScriptMutationResults, Get-QuietScriptMutationSurvivors
