#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'CiImpact.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsImpact.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-CiResultKindSet {
    <#
    .SYNOPSIS
    Returns the kinds of job result the cache knows.
    #>
    [CmdletBinding()]
    param()
    ,[string[]]@('product','core-independence','script-tests','script-mutation','engine-coverage')
}

function Get-QuietCiResultCoverageSubject {
    <#
    .SYNOPSIS
    Returns the subject that records the coverage of a run of every script test, beside its test files.
    .DESCRIPTION
    A test file is a path that ends with .Tests.ps1, so this name is never one of them.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    'coverage'
}

function Get-CiResultBaselinePattern {
    <#
    .SYNOPSIS
    Matches the files Get-QuietCiImpact compares by content, kept with every tree so a later run can read their baseline.
    #>
    [CmdletBinding()]
    param()
    '\.(props|targets|csproj)\z|\Atest/scripts/psmutant\.config\.json\z'
}

function Get-QuietCiResultContext {
    <#
    .SYNOPSIS
    Returns the canonical identity of one job context and the cache key prefix of its results.
    .DESCRIPTION
    The context names everything a job result depends on besides the source tree: the matrix row, the runner image and
    the job inputs. Names are sorted ordinally; values are strings, Booleans (lowercase) or integers (invariant).
    Two contexts share results only when their canonical JSON is identical.
    .PARAMETER Kind
    product, core-independence, engine-coverage, script-tests or script-mutation.
    .PARAMETER Context
    Flat name-value pairs; a name is a letter followed by up to 63 letters, digits or underscores.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Kind,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.IDictionary]$Context)
    if($Kind -cnotin (Get-CiResultKindSet)){throw ('CiResultKindInvalid: '+$Kind)}
    $names=[string[]]@($Context.Keys|ForEach-Object {[string]$_})
    [Array]::Sort($names,[StringComparer]::Ordinal)
    # Names keep their case: an ordinal dictionary, where [ordered] would merge two names that differ only by case.
    $canonical=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $canonical['kind']=$Kind
    foreach($name in $names){
        if($name -cnotmatch '\A[A-Za-z][A-Za-z0-9_]{0,63}\z' -or $name -ceq 'kind'){throw ('CiResultContextInvalid: '+$name)}
        $value=$Context[$name]
        if($value -is [bool]){$value=$value.ToString().ToLowerInvariant()}
        elseif($value -is [int] -or $value -is [long]){$value=$value.ToString([Globalization.CultureInfo]::InvariantCulture)}
        if($value -isnot [string]){throw ('CiResultContextInvalid: '+$name)}
        $canonical[$name]=$value
    }
    $json=ConvertTo-Json -InputObject $canonical -Compress
    $digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json))).ToLowerInvariant().Substring(0,32)
    [pscustomobject]@{Kind=$Kind;Context=$canonical;Digest=$digest;Prefix=('serard-lab-quietly-results-v1-'+$Kind+'-'+$digest+'-')}
}

function ConvertFrom-QuietCiTreeListing {
    <#
    .SYNOPSIS
    Reads git ls-tree -r lines into an ordinal path-to-object dictionary.
    .DESCRIPTION
    Each line is '<mode> <type> <object>' and a tab before the path. A quoted path (one git had to escape), a malformed
    line or a repeated path throws CiResultTreeInvalid: such a tree is never compared.
    .PARAMETER Entry
    The lines of the listing.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Entry)
    $tree=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach($line in $Entry){
        if($line -cnotmatch '\A([0-7]{6}) (?:blob|commit|tree) ([0-9a-f]{40}|[0-9a-f]{64})\t([^"\t][^\t]*)\z'){throw 'CiResultTreeInvalid'}
        if(!$tree.TryAdd($Matches[3],$Matches[1]+' '+$Matches[2])){throw 'CiResultTreeInvalid'}
    }
    ,$tree
}

function Get-QuietCiTreeListing {
    <#
    .SYNOPSIS
    Lists every path of the checked-out commit with its mode and object, as git ls-tree -r prints them.
    .PARAMETER WorkspaceRoot
    Git checkout.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $state=@{Lines=[Collections.Generic.List[string]]::new()}
    $result=Invoke-CiProcess -FilePath git -ArgumentList @('-c','core.quotePath=false','ls-tree','-r','--full-tree','HEAD') -WorkingDirectory $WorkspaceRoot -State $state -OnOutput {param($e,$s)if($e.Stream -eq 'stdout'){$s.Lines.Add($e.Text)}}
    if($result.Outcome -ne 'Success'){throw 'CiResultTreeUnavailable'}
    $lines=$state.Lines.ToArray()
    $null=ConvertFrom-QuietCiTreeListing -Entry $lines
    ,$lines
}

function Compare-QuietCiTreeListing {
    <#
    .SYNOPSIS
    Returns, in ordinal order, every path added, removed or changed (object or mode) between two trees.
    .PARAMETER Previous
    Tree of the earlier result, from ConvertFrom-QuietCiTreeListing.
    .PARAMETER Current
    Tree of this checkout, from ConvertFrom-QuietCiTreeListing.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.Generic.Dictionary[string,string]]$Previous,[Parameter(Mandatory)][Collections.Generic.Dictionary[string,string]]$Current)
    $changed=[Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    foreach($entry in $Previous.GetEnumerator()){
        $object=$null
        if(!$Current.TryGetValue($entry.Key,[ref]$object) -or $object -cne $entry.Value){[void]$changed.Add($entry.Key)}
    }
    foreach($path in $Current.Keys){if(!$Previous.ContainsKey($path)){[void]$changed.Add($path)}}
    ,[string[]]@($changed)
}

function Get-QuietCiResultImpact {
    <#
    .SYNOPSIS
    Reads what a change between two trees reaches, with the pull request selection rules.
    .DESCRIPTION
    Get-QuietCiImpact selects the companion suites (full, selected and smoke); when it does not run the full tooling,
    Get-QuietScriptsImpact selects the script tests and the script mutation targets that the changed scripts and script
    inputs reach, as New-CiImpactPlan.ps1 does. ScriptsChanged says whether the change holds any script, script test or
    script input, or runs the full tooling: the coverage of the scripts depends on each of them, even on one that
    reaches no test. An empty change reaches nothing. A path that no rule names throws CiImpactPathUnclassified, as it
    does in the plan.
    .PARAMETER WorkspaceRoot
    Checkout of the current tree.
    .PARAMETER ChangedPaths
    Paths that differ between the two trees.
    .PARAMETER PreviousFiles
    Baseline text of the changed central build files and script mutation configuration, by path.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][AllowEmptyCollection()][string[]]$ChangedPaths,[hashtable]$PreviousFiles=@{})
    $suites=[string[]]@();$scope='none';$tests=[string[]]@();$targets=[string[]]@();$scriptsChanged=$false
    if($ChangedPaths.Count){
        $plan=Get-QuietCiImpact -WorkspaceRoot $WorkspaceRoot -ChangedPaths $ChangedPaths -PreviousFiles $PreviousFiles
        $suites=[string[]]@(@($plan.FullSuites)+@($plan.SelectedSuites)+@($plan.SmokeSuites)|Where-Object {$_}|Sort-Object -Unique -CaseSensitive)
        $scriptPaths=@($plan.ScriptPaths).Count -or @($plan.ScriptInputPaths).Count
        $scriptsChanged=$plan.RunTooling -or $scriptPaths
        if($plan.RunTooling){$scope='full'}
        elseif($scriptPaths){
            $scripts=Get-QuietScriptsImpact -WorkspaceRoot $WorkspaceRoot -ChangedPaths @($plan.ScriptPaths) -InputPaths @($plan.ScriptInputPaths) -PreviousMutationConfig $PreviousFiles['test/scripts/psmutant.config.json']
            $tests=[string[]]@($scripts.TestFiles)
            $targets=[string[]]@($scripts.MutationTargets)
            if($tests.Count -or $targets.Count){$scope='scripts'}
        }
    }
    [pscustomobject]@{Suites=$suites;ToolingScope=$scope;TestFiles=$tests;MutationTargets=$targets;ScriptsChanged=$scriptsChanged}
}

function Test-QuietCiResultEntry {
    <#
    .SYNOPSIS
    Accepts a saved results entry only for this kind and context, with a tree for every result.
    .PARAMETER Entry
    Parsed entry.json.
    .PARAMETER Kind
    Expected kind.
    .PARAMETER Digest
    Expected context digest.
    #>
    [CmdletBinding()]
    param($Entry,[Parameter(Mandatory)][string]$Kind,[Parameter(Mandatory)][string]$Digest)
    if($null -eq $Entry -or $Entry.SchemaVersion -isnot [long] -or $Entry.SchemaVersion -ne 1 -or $Entry.Kind -cne $Kind -or $Entry.Digest -cne $Digest){return $false}
    $trees=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach($tree in @($Entry.Trees)){
        if([string]$tree.Revision -cnotmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z' -or $tree.Entries -isnot [object[]] -or !$trees.Add($tree.Revision)){return $false}
    }
    foreach($file in @($Entry.Files)){
        if($file.Revision -cnotin $trees -or $file.Path -isnot [string] -or $file.Text -isnot [string]){return $false}
    }
    $subjects=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach($result in @($Entry.Results)){
        if($result.Subject -isnot [string] -or !$result.Subject -or !$subjects.Add($result.Subject) -or $result.Revision -cnotin $trees -or
            # Digits have no case, so the run numbers need no case-sensitive match.
            [string]$result.RunId -notmatch '\A[1-9][0-9]*\z' -or [string]$result.RunAttempt -notmatch '\A[1-9][0-9]*\z'){return $false}
    }
    return $true
}

function Get-QuietCiResultReuse {
    <#
    .SYNOPSIS
    Splits the subjects of a job into those a green earlier result covers and those that must run.
    .DESCRIPTION
    A result is reused when the change from its tree to the current tree selects nothing it depends on, by the pull
    request selection rules (Get-QuietCiResultImpact): for a product, its suite; for core-independence, Core or the full
    tooling; for a script test file, that file or the full tooling; for the coverage of the script tests, any script,
    script test or script input; for a script mutation target, that target or the full tooling. A missing or invalid
    entry, or a change that cannot be read, reuses nothing. With Whole, the subjects are reused together or not at all
    (RunsWhole): every one of them must be reusable, from an entry that holds no other result.
    .PARAMETER WorkspaceRoot
    Checkout of the current tree.
    .PARAMETER Entry
    Parsed entry.json, or nothing.
    .PARAMETER Kind
    product, core-independence, engine-coverage, script-tests or script-mutation.
    .PARAMETER Digest
    Context digest of this job.
    .PARAMETER Subject
    Suite, core-independence, the script test files relative to test/scripts with or without the coverage subject, or
    the script mutation targets of a batch.
    .PARAMETER CurrentTree
    git ls-tree -r lines of the current tree.
    .PARAMETER Whole
    The subjects only make sense together: a run that measures the coverage, or a mutation batch and its one report.
    .PARAMETER ImpactByRevision
    Empty memo shared only by the rows of one matrix against the same checkout.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,$Entry,[Parameter(Mandatory)][string]$Kind,[Parameter(Mandatory)][string]$Digest,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Subject,[Parameter(Mandatory)][AllowEmptyCollection()][string[]]$CurrentTree,[switch]$Whole,[hashtable]$ImpactByRevision=@{})
    $reused=[Collections.Generic.List[object]]::new()
    $reason=if($null -eq $Entry){'NoPreviousResult'}elseif(!(Test-QuietCiResultEntry $Entry $Kind $Digest)){'PreviousResultInvalid'}else{''}
    if(!$reason){
        try{
            $current=ConvertFrom-QuietCiTreeListing -Entry $CurrentTree
            # Test-QuietCiResultEntry made every tree revision unique and every result revision one of them.
            $listings=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            foreach($tree in @($Entry.Trees)){$listings[$tree.Revision]=$tree.Entries}
            $impacts=$ImpactByRevision
            foreach($result in @($Entry.Results|Where-Object {$_.Subject -cin $Subject})){
                if(!$impacts.ContainsKey($result.Revision)){
                    $changed=Compare-QuietCiTreeListing -Previous (ConvertFrom-QuietCiTreeListing -Entry ([string[]]$listings[$result.Revision])) -Current $current
                    $baseline=@{}
                    foreach($file in @($Entry.Files|Where-Object Revision -CEQ $result.Revision)){$baseline[$file.Path]=$file.Text}
                    $impacts[$result.Revision]=Get-QuietCiResultImpact -WorkspaceRoot $WorkspaceRoot -ChangedPaths $changed -PreviousFiles $baseline
                }
                $impact=$impacts[$result.Revision]
                $affected=switch($Kind){
                    'product'{$result.Subject -cin $impact.Suites}
                    'core-independence'{$impact.ToolingScope -ceq 'full' -or 'Core' -cin $impact.Suites}
                    'engine-coverage'{'Core' -cin $impact.Suites}
                    'script-mutation'{$impact.ToolingScope -ceq 'full' -or $result.Subject -cin $impact.MutationTargets}
                    default{
                        if($result.Subject -ceq (Get-QuietCiResultCoverageSubject)){$impact.ScriptsChanged}
                        else{$impact.ToolingScope -ceq 'full' -or $result.Subject -cin $impact.TestFiles}
                    }
                }
                if(!$affected){$reused.Add($result)}
            }
            $reason='Affected'
            if($reused.Count){
                $reason='Reused'
                # The evidence of such a job covers every result of its entry, and a part of it proves nothing.
                if($Whole -and ($reused.Count -ne $Subject.Count -or @($Entry.Results).Count -ne $Subject.Count)){$reused.Clear();$reason='RunsWhole'}
            }
        }catch{$reused.Clear();$reason='ImpactUnavailable: '+$_.Exception.Message}
    }
    $covered=[string[]]@($reused|ForEach-Object {$_.Subject})
    [pscustomobject]@{Reason=$reason;Reused=$reused.ToArray();Run=[string[]]@($Subject|Where-Object {$_ -cnotin $covered})}
}

function New-QuietCiResultEntry {
    <#
    .SYNOPSIS
    Builds the entry a job saves after it ran: its fresh green results and the reused ones it carries on.
    .DESCRIPTION
    Fresh results are bound to Revision and to the current tree, whose central build files and script mutation
    configuration are kept as baselines. Carried results keep their own revision, tree and baselines from the earlier
    entry. Trees and baselines no result refers to are dropped.
    .PARAMETER Kind
    product, core-independence, engine-coverage, script-tests or script-mutation.
    .PARAMETER Digest
    Context digest of this job.
    .PARAMETER Context
    Canonical context, kept for the reader.
    .PARAMETER Previous
    Earlier entry the carried results come from, or nothing.
    .PARAMETER Carried
    Results reused by this run, from Get-QuietCiResultReuse.
    .PARAMETER Fresh
    Subjects that ran green in this run.
    .PARAMETER Revision
    Commit this run tested.
    .PARAMETER RunId
    This workflow run.
    .PARAMETER RunAttempt
    This workflow attempt.
    .PARAMETER CurrentTree
    git ls-tree -r lines of the current tree.
    .PARAMETER WorkspaceRoot
    Checkout of the current tree, read for the baselines.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Kind,[Parameter(Mandatory)][string]$Digest,$Context,$Previous,[AllowEmptyCollection()][object[]]$Carried=@(),
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Fresh,[Parameter(Mandatory)][ValidatePattern('(?-i)\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z')][string]$Revision,
        [Parameter(Mandatory)][ValidatePattern('\A[1-9][0-9]*\z')][string]$RunId,[Parameter(Mandatory)][ValidatePattern('\A[1-9][0-9]*\z')][string]$RunAttempt,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$CurrentTree,[Parameter(Mandatory)][string]$WorkspaceRoot)
    $ErrorActionPreference='Stop'
    if($Kind -cnotin (Get-CiResultKindSet)){throw ('CiResultKindInvalid: '+$Kind)}
    if($Carried.Count -and !(Test-QuietCiResultEntry $Previous $Kind $Digest)){throw 'CiResultCarriedWithoutEntry'}
    # Each revision keeps one tree and its baselines, written in ordinal order of revision.
    $selected=[Collections.Generic.SortedDictionary[string,object]]::new([StringComparer]::Ordinal)
    $previousTrees=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $previousFiles=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    if($Carried.Count){
        foreach($previousTree in @($Previous.Trees)){$previousTrees[$previousTree.Revision]=$previousTree;$previousFiles[$previousTree.Revision]=[Collections.Generic.List[object]]::new()}
        foreach($file in @($Previous.Files)){$previousFiles[$file.Revision].Add($file)}
    }
    $results=[Collections.Generic.List[object]]::new()
    $subjects=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach($subject in $Fresh){
        if(!$subject -or !$subjects.Add($subject)){throw ('CiResultSubjectInvalid: '+$subject)}
        $results.Add([ordered]@{Subject=$subject;Revision=$Revision;RunId=$RunId;RunAttempt=$RunAttempt})
    }
    foreach($result in $Carried){
        if(!$subjects.Add($result.Subject)){throw ('CiResultSubjectInvalid: '+$result.Subject)}
        if(!$previousTrees.ContainsKey([string]$result.Revision)){throw 'CiResultCarriedWithoutEntry'}
        $results.Add([ordered]@{Subject=$result.Subject;Revision=$result.Revision;RunId=[string]$result.RunId;RunAttempt=[string]$result.RunAttempt})
        $selected[$result.Revision]=[pscustomobject]@{Tree=$previousTrees[$result.Revision];Files=$previousFiles[$result.Revision].ToArray()}
    }
    $tree=ConvertFrom-QuietCiTreeListing -Entry $CurrentTree
    if($Fresh.Count){
        # A carried result of this same commit shares its tree: the fresh listing and baselines stand for both.
        $baselines=foreach($path in @($tree.Keys|Where-Object {$_ -cmatch (Get-CiResultBaselinePattern)}|Sort-Object -CaseSensitive)){
            [ordered]@{Revision=$Revision;Path=$path;Text=[IO.File]::ReadAllText([IO.Path]::Combine($WorkspaceRoot,$path),[Text.Encoding]::UTF8)}
        }
        $selected[$Revision]=[pscustomobject]@{Tree=[ordered]@{Revision=$Revision;Entries=$CurrentTree};Files=@($baselines)}
    }
    $trees=[object[]]@($selected.Values|ForEach-Object {$_.Tree})
    $files=[object[]]@($selected.Values|ForEach-Object {$_.Files})
    [ordered]@{SchemaVersion=1;Kind=$Kind;Digest=$Digest;Context=$Context;Results=$results.ToArray();Trees=$trees;Files=$files}
}

function Get-QuietScriptTestGreenFiles {
    <#
    .SYNOPSIS
    Returns the script test files, relative to test/scripts, whose every case passed or was skipped in a complete run.
    .DESCRIPTION
    An incomplete report gives nothing. A file is green when it has at least one case, every case of it is Passed or
    Skipped, and no failure names it. Case paths are read after their last test/scripts/ segment, so host and container
    reports give the same names.
    .PARAMETER Report
    Parsed report.json of Invoke-ScriptsTests.ps1.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Report)
    if($Report.Incomplete -isnot [bool] -or $Report.Incomplete){return ,[string[]]@()}
    $relative={param([string]$Path)
        $normalized=$Path.Replace('\','/')
        $index=$normalized.LastIndexOf('/test/scripts/',[StringComparison]::Ordinal)
        if($index -lt 0){return $null}
        $normalized.Substring($index+14)
    }
    $failed=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    # A failure outside any case (a file that could not run) names the file in Name and leaves File empty.
    foreach($failure in @($Report.Failures)){[void]$failed.Add([string](& $relative $(if($failure.File){[string]$failure.File}else{[string]$failure.Name})))}
    $states=[Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::Ordinal)
    foreach($case in @($Report.Cases)){
        $file=& $relative ([string]$case.File)
        if(!$file){continue}
        $states[$file]=$case.Result -cin @('Passed','Skipped') -and (!$states.ContainsKey($file) -or $states[$file])
    }
    $files=[string[]]@($states.Keys|Where-Object {$states[$_] -and !$failed.Contains($_)})
    [Array]::Sort($files,[StringComparer]::Ordinal)
    ,$files
}

function Test-QuietScriptTestCoverageGreen {
    <#
    .SYNOPSIS
    Says whether a report is a successful run of every script test that met its coverage target.
    .DESCRIPTION
    Invoke-ScriptsTests.ps1 gives the state Success only to a complete run without a failure that met the target it
    measured. A partial run measures no coverage, and a run without a target has none to meet: neither is green.
    .PARAMETER Report
    Parsed report.json of Invoke-ScriptsTests.ps1.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)]$Report)
    $partial=$Report.PSObject.Properties['Partial']?.Value
    $coverage=$Report.PSObject.Properties['Coverage']?.Value
    $met=if($null -ne $coverage){$coverage.PSObject.Properties['Met']?.Value}
    [string]$Report.PSObject.Properties['State']?.Value -ceq 'Success' -and $partial -is [bool] -and !$partial -and $met -is [bool] -and $met
}

function Read-QuietCiResultReuseReceipts {
    <#
    .SYNOPSIS
    Reads the reuse receipts that jobs of this run published, failing closed on any malformed one.
    .PARAMETER Directory
    Directory of downloaded receipts (*.json); a missing directory holds none.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Directory)
    $receipts=[Collections.Generic.List[object]]::new()
    if([IO.Directory]::Exists($Directory)){
        # A directory that cannot be listed stops the read: a receipt left out would qualify a reused revision.
        foreach($file in @(Get-ChildItem -LiteralPath $Directory -Filter *.json -File -Recurse -ErrorAction Stop|Sort-Object FullName)){
            if($file.Length -gt 1048576){throw ('CiResultReuseReceiptInvalid: '+$file.Name)}
            # Read strictly: a byte that is no UTF-8 fails the read instead of becoming a replacement character.
            $strict=[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback)
            try{$receipt=[IO.File]::ReadAllText($file.FullName,$strict)|ConvertFrom-Json}catch{throw ('CiResultReuseReceiptInvalid: '+$file.Name)}
            if($receipt.SchemaVersion -ne 1 -or $receipt.Kind -cnotin (Get-CiResultKindSet) -or $receipt.Job -isnot [string] -or !$receipt.Job -or @($receipt.Results).Count -eq 0){throw ('CiResultReuseReceiptInvalid: '+$file.Name)}
            foreach($result in @($receipt.Results)){
                if($result.Subject -isnot [string] -or [string]$result.Revision -cnotmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z' -or [string]$result.RunId -notmatch '\A[1-9][0-9]*\z'){throw ('CiResultReuseReceiptInvalid: '+$file.Name)}
            }
            $receipts.Add($receipt)
        }
    }
    ,$receipts.ToArray()
}

Export-ModuleMember -Function Get-QuietCiResultContext,Get-QuietCiResultCoverageSubject,ConvertFrom-QuietCiTreeListing,Get-QuietCiTreeListing,Compare-QuietCiTreeListing,Get-QuietCiResultImpact,Test-QuietCiResultEntry,Get-QuietCiResultReuse,New-QuietCiResultEntry,Get-QuietScriptTestGreenFiles,Test-QuietScriptTestCoverageGreen,Read-QuietCiResultReuseReceipts
