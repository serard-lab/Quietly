#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: Selects the script test files and PSMutant mutation targets that a change under scripts/ or test/scripts/ can affect.
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptReferences.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptMutationConfig.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietScriptsTestFiles {
    <#
    .SYNOPSIS
    Lists the *.Tests.ps1 files under unit/ and integration/ of a tests root, relative to it with '/', in ordinal order.
    .PARAMETER TestsRoot
    Tests root.
    #>
    param([Parameter(Mandatory)][string]$TestsRoot)
    $TestsRoot=[IO.Path]::GetFullPath($TestsRoot)
    $files=[string[]]@(foreach($kind in 'unit','integration'){
        foreach($path in @(Get-QuietScriptTreeFiles ([IO.Path]::Combine($TestsRoot,$kind)))){
            if($path.EndsWith('.Tests.ps1',[StringComparison]::Ordinal)){[IO.Path]::GetRelativePath($TestsRoot,$path).Replace([IO.Path]::DirectorySeparatorChar,[char]'/')}
        }
    })
    [Array]::Sort($files,[StringComparer]::Ordinal)
    $files
}

function Compare-QuietScriptMutationConfig {
    <#
    .SYNOPSIS
    Finds the added or edited modules of the PSMutant configuration, from its baseline text and its validated current state.
    .DESCRIPTION
    A module is edited when its tests, _minutes, _inputs, equivalents or place in _windows differ. Nothing is returned, so
    every target runs, when the baseline is missing or unreadable, drops a module, or differs in a key that is not one module's: operators,
    thresholds, coveredLinesOnly or any other.
    .PARAMETER Previous
    The configuration text read from the baseline commit.
    .PARAMETER Current
    The current configuration, from Read-QuietScriptMutationConfig.
    #>
    param([string]$Previous,[Parameter(Mandatory)]$Current)
    # A missing baseline is an empty text, which parses to nothing: no document.
    try{$before=ConvertFrom-Json -InputObject $Previous -AsHashtable -Depth 10 -ErrorAction Stop}catch{return}
    if($before -isnot [Collections.IDictionary]){return}
    $after=$Current.Document
    # A value under the root of a document read with 10 nested containers at most holds 9 of them at most.
    # PSMutant-Equivalent: 10 -> 9: the compared values hold 9 nested containers at most, which a depth of 9 still writes whole.
    # PSMutant-Equivalent: 10 -> 11: the compared values hold 9 nested containers at most, so a greater depth writes the same text.
    $json={param($Value) ConvertTo-Json -InputObject $Value -Depth 10 -Compress}
    $perModule=@('_comment','mutate','tests','equivalents','_minutes','_inputs','_windows')
    foreach($key in @(@($before.Keys)+@($after.Keys)|Select-Object -Unique)){
        if($key -cin $perModule){continue}
        if((& $json $before[$key]) -cne (& $json $after[$key])){return}
    }
    $previousFiles=[string[]]@($before['mutate']|ForEach-Object {[string]$_})
    if(@($previousFiles|Where-Object {$_ -cnotin @($Current.Modules.Path)}).Count){return}
    # Everything that the configuration says about one module.
    $slice={param($Document,[string]$File)
        $section={param([string]$Name) $value=$Document[$Name];if($value -is [Collections.IDictionary] -and $value.Contains($File)){$value[$File]}}
        $equivalents=[ordered]@{}
        if($Document['equivalents'] -is [Collections.IDictionary]){foreach($entry in $Document['equivalents'].GetEnumerator()){if(([string]$entry.Key).StartsWith($File+':',[StringComparison]::Ordinal)){$equivalents[$entry.Key]=$entry.Value}}}
        & $json ([ordered]@{tests=(& $section 'tests');minutes=(& $section '_minutes');inputs=(& $section '_inputs');windows=@($Document['_windows']).Contains($File);equivalents=$equivalents})
    }
    $changed=@(foreach($module in $Current.Modules){if($module.Path -cnotin $previousFiles -or (& $slice $before $module.Path) -cne (& $slice $after $module.Path)){$module.Name}})
    [pscustomobject]@{ChangedNames=[string[]]$changed}
}

function Get-QuietScriptsImpact {
    <#
    .SYNOPSIS
    Selects the script test files and mutation targets that changed scripts or script tests can affect.
    .DESCRIPTION
    A test file is selected when it changed, when the scripts closure of its references (the scripts files that
    Get-QuietScriptReferences finds from the file and from the support modules that it reaches, followed transitively)
    contains a changed script, or, for any script change, when it declares '#ScriptsImpact: AllScripts' on a line of its
    own because it reads every script (inventories, analyzers). A test file or a support module reaches the support
    modules whose file name, without the extension, its text holds. A mutation target, one module of test/scripts/psmutant.config.json, is
    selected when a changed path is in its module closure, is one of its unit test files or matches its _inputs. A
    comparable change of that configuration (Compare-QuietScriptMutationConfig) selects the added or edited modules and
    their unit tests. Every test and every target is selected, with the reason, when a changed path is deleted, is a
    script data file (not .ps1 or .psm1), is a test-root file other than a unit or integration *.Tests.ps1 (support,
    analyzer, settings, configuration, inventories), or lies in the closure of Invoke-ScriptsTests.ps1; every target,
    when it lies in the closure of Invoke-ScriptsMutation.ps1. Markdown paths select nothing. An input path, a file
    outside both trees that scripts or their tests read without the references naming it (a workflow, a lock, a
    setting), selects every test, and the targets whose _inputs match it. Errors:
    ScriptsImpactPathInvalid for an unsafe path, ScriptsImpactPathOutsideScripts for a changed path outside scripts/ and
    test/scripts/, and ScriptsImpactEntryPointMissing when Invoke-ScriptsTests.ps1 or Invoke-ScriptsMutation.ps1 is missing.
    .PARAMETER WorkspaceRoot
    Checkout whose scripts/ and test/scripts/ are inspected.
    .PARAMETER ChangedPaths
    Repository-relative changed paths, '/'-separated, under scripts/ or test/scripts/.
    .PARAMETER InputPaths
    Repository-relative changed paths, '/'-separated, outside both trees, that scripts or their tests read.
    .PARAMETER PreviousMutationConfig
    Text of test/scripts/psmutant.config.json at the baseline. A missing or uncomparable baseline keeps the shared-input
    fallback.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$ChangedPaths,[AllowEmptyCollection()][AllowEmptyString()][string[]]$InputPaths=@(),[string]$PreviousMutationConfig)
    $ErrorActionPreference='Stop'
    foreach($path in @($ChangedPaths)+@($InputPaths)){if(!$path -or $path.Contains([char]0) -or $path.Contains('\') -or $path.StartsWith('/') -or $path.Split('/') -contains '..'){throw 'ScriptsImpactPathInvalid'}}
    foreach($path in $ChangedPaths){if(!$path.StartsWith('scripts/',[StringComparison]::Ordinal) -and !$path.StartsWith('test/scripts/',[StringComparison]::Ordinal)){throw ('ScriptsImpactPathOutsideScripts: '+$path)}}
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    $scriptsRoot=[IO.Path]::Combine($root,'scripts');$testsRoot=[IO.Path]::Combine($root,'test','scripts')
    $cataloguePath='test/scripts/psmutant.config.json'
    $config=Read-QuietScriptMutationConfig -Path ([IO.Path]::Combine($root,$cataloguePath)) -WorkspaceRoot $root
    $targets=@($config.Modules)
    $testFiles=@(Get-QuietScriptsTestFiles $testsRoot)
    $reasons=[Collections.Generic.List[object]]::new()
    $changed=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $allTests=$null;$allTargets=$null
    $catalogueTests=@()
    $catalogueTargets=@()
    foreach($path in $ChangedPaths){
        if($path.EndsWith('.md',[StringComparison]::Ordinal)){continue}
        if($path -ceq $cataloguePath){
            $comparison=Compare-QuietScriptMutationConfig -Previous $PreviousMutationConfig -Current $config
            if($comparison){
                $catalogueTargets=$comparison.ChangedNames
                $catalogueTests=@($targets | Where-Object {$_.Name -cin $catalogueTargets} | ForEach-Object {$_.UnitTestFiles})
                continue
            }
        }
        $full=[IO.Path]::GetFullPath([IO.Path]::Combine($root,$path))
        $reason=if(![IO.File]::Exists($full)){'DeletedScriptInput'}
            elseif($path.StartsWith('test/',[StringComparison]::Ordinal)){if($path -cnotmatch '^test/scripts/(unit|integration)/.+\.Tests\.ps1$'){'SharedTestInput'}}
            elseif($path -cnotmatch '\.(ps1|psm1)$'){'ScriptData'}
        if($reason){
            if(!$allTests){$allTests=$path+': '+$reason}
            if(!$allTargets){$allTargets=$path+': '+$reason}
        }else{$changed[$full]=$path}
    }
    # No reference names an input path, so any test may read it. A target declares the ones it reads in its _inputs.
    if($InputPaths.Count -and !$allTests){$allTests=$InputPaths[0]+': ScriptInputChanged'}
    # A start reaches a changed script when the scripts closure of the start holds it. That is computed backwards, once:
    # from each changed file to every scanned file that names it, directly or through other scripts, instead of one
    # closure per test file and per target.
    $references=[Collections.Generic.Dictionary[string,string[]]]::new([StringComparer]::Ordinal)
    $support=[string[]]@(Get-QuietScriptTreeFiles ([IO.Path]::Combine($testsRoot,'support')))
    $runnerPath=[IO.Path]::GetFullPath([IO.Path]::Combine($scriptsRoot,'Invoke-ScriptsTests.ps1'))
    $enginePath=[IO.Path]::GetFullPath([IO.Path]::Combine($scriptsRoot,'Invoke-ScriptsMutation.ps1'))
    $order=[string[]]@($changed.Keys);[Array]::Sort($order,[StringComparer]::Ordinal)
    $reachers=[Collections.Generic.Dictionary[string,Collections.Generic.HashSet[string]]]::new([StringComparer]::Ordinal)
    if($changed.Count){
        foreach($path in $runnerPath,$enginePath){if(![IO.File]::Exists($path)){throw ('ScriptsImpactEntryPointMissing: '+[IO.Path]::GetFileName($path))}}
        # Every closure starts from a test, a support module, a target module, the runner or the engine: those files and
        # everything they reach are scanned once, and each reference is recorded backwards.
        $namedBy=[Collections.Generic.Dictionary[string,Collections.Generic.List[string]]]::new([StringComparer]::Ordinal)
        $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $pending=[Collections.Generic.Queue[string]]::new()
        $testPaths=@(foreach($file in $testFiles){[IO.Path]::GetFullPath([IO.Path]::Combine($testsRoot,$file))})
        # A test loads a support module from the tests root, where the scan resolves no name, and at times under a name
        # that it builds: the test files and the support modules that hold the name of a support module, without its
        # extension, are those that reach what it names.
        foreach($module in $support){$namedBy[$module]=[Collections.Generic.List[string]]::new()}
        foreach($holder in @($support)+$testPaths){
            $text=[IO.File]::ReadAllText($holder)
            foreach($module in $support){if($text.Contains([IO.Path]::GetFileNameWithoutExtension($module),[StringComparison]::Ordinal)){$namedBy[$module].Add($holder)}}
        }
        $starts=@($support)+$testPaths+@(foreach($target in $targets){[IO.Path]::GetFullPath([IO.Path]::Combine($scriptsRoot,[string]$target.Module))})+@($runnerPath,$enginePath)
        foreach($start in $starts){if($seen.Add($start)){$pending.Enqueue($start)}}
        [string]$node=$null
        while($pending.TryDequeue([ref]$node)){
            foreach($reference in (Get-QuietScriptReferences -ScriptsRoot $scriptsRoot -Path $node -ReferenceCache $references)){
                $list=$null
                if(!$namedBy.TryGetValue($reference,[ref]$list)){$list=[Collections.Generic.List[string]]::new();$namedBy[$reference]=$list}
                $list.Add($node)
                if($seen.Add($reference)){$pending.Enqueue($reference)}
            }
        }
        foreach($target in $order){
            $found=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $pending.Enqueue($target)
            while($pending.TryDequeue([ref]$node)){
                $list=$null
                if($namedBy.TryGetValue($node,[ref]$list)){foreach($name in $list){if($found.Add($name)){$pending.Enqueue($name)}}}
            }
            $reachers[$target]=$found
        }
    }
    # The changed path, in ordinal order of the full paths, that the closure of Starts and of ModulePath (itself
    # included) holds.
    $closureHit={param([string[]]$Starts,[string]$ModulePath)
        foreach($target in $order){
            $found=$reachers[$target]
            if($ModulePath -ceq $target -or $found.Contains($ModulePath)){return $changed[$target]}
            foreach($start in $Starts){if($found.Contains($start)){return $changed[$target]}}
        }
    }
    $hit={param([string[]]$Paths)foreach($candidate in $Paths){if($changed.ContainsKey($candidate)){return $changed[$candidate]}}}
    $runner=& $closureHit @() $runnerPath
    if($runner){
        if(!$allTests){$allTests=$runner+': TestRunnerChanged'}
        if(!$allTargets){$allTargets=$runner+': TestRunnerChanged'}
    }
    $engine=& $closureHit @() $enginePath
    if($engine -and !$allTargets){$allTargets=$engine+': MutationEngineChanged'}
    $selectedTests=[Collections.Generic.List[string]]::new()
    foreach($file in $testFiles){
        $full=[IO.Path]::GetFullPath([IO.Path]::Combine($testsRoot,$file))
        $why=if($allTests){$allTests}
            elseif($changed.ContainsKey($full)){$changed[$full]+': TestChanged'}
            elseif($file -cin $catalogueTests){$cataloguePath+': MutationTargetChanged'}
            elseif($changed.Count){
                $reached=& $closureHit @($full)
                if($reached){$reached+': ReachesScript'}
                elseif([IO.File]::ReadAllText($full) -cmatch '(?m)^#ScriptsImpact: AllScripts\s*$'){@($changed.Values)[0]+': ReadsEveryScript'}
            }
        if($why){$selectedTests.Add($file);$reasons.Add([pscustomobject]@{Selection='script-test';Name=$file;Reason=$why})}
    }
    $selectedTargets=[Collections.Generic.List[string]]::new()
    foreach($target in $targets){
        $why=if($allTargets){$allTargets}
            elseif($target.Name -cin $catalogueTargets){$cataloguePath+': MutationTargetChanged'}
            else{
                $unitTests=[string[]]@(foreach($file in @($target.UnitTestFiles)){[IO.Path]::GetFullPath([IO.Path]::Combine($testsRoot,$file))})
                $reached=& $closureHit $unitTests ([IO.Path]::GetFullPath([IO.Path]::Combine($scriptsRoot,[string]$target.Module)))
                if(!$reached){$reached=& $hit $unitTests}
                # The Inputs globs are matched against the changed paths themselves: walking their trees costs seconds.
                if(!$reached){$inputs=@($target.Inputs|Where-Object {$_});$reached=foreach($path in @($changed.Values)+@($InputPaths)){if(Test-QuietScriptMutationInputMatch -Inputs $inputs -RelativePath $path){$path;break}}}
                if($reached){$reached+': ReachesTarget'}
            }
        if($why){$selectedTargets.Add([string]$target.Name);$reasons.Add([pscustomobject]@{Selection='script-mutation';Name=[string]$target.Name;Reason=$why})}
    }
    [pscustomobject]@{SchemaVersion=1;AllTests=[bool]$allTests;AllTargets=[bool]$allTargets;TestFiles=[string[]]$selectedTests.ToArray();MutationTargets=[string[]]$selectedTargets.ToArray();Reasons=$reasons.ToArray()}
}
function Get-QuietScriptMutationBatches {
    <#
    .SYNOPSIS
    Deals the mutation targets of the configuration into a fixed number of batches and returns the selected targets of each.
    .DESCRIPTION
    One batch is one CI job, one PSMutant run with its own incremental cache, so a target must keep its batch from one
    run to the next: the batch of a target depends on the configuration alone, never on the selection. The targets are
    dealt from the longest to the shortest by their _minutes, in configuration order when equal, each into the batch with
    the fewest minutes so far, the first one when equal. Appending a target with the shortest duration, 1 minute,
    therefore moves no other target. Batches are named batch-01, batch-02 and so on, or after another Prefix; a batch
    without a selected target is left out. Errors: ScriptMutationBatchTargetDuplicate for a name given twice and ScriptMutationBatchTargetUnknown for a
    Selected name outside the configuration.
    .PARAMETER Catalogue
    Every target, in configuration order: the Name and Minutes of the modules of Read-QuietScriptMutationConfig.
    .PARAMETER Selected
    Target names to run.
    .PARAMETER Count
    Number of batches of the whole catalogue.
    .PARAMETER Prefix
    Lower-case word before the number in the name of a batch.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Catalogue,[Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Selected,[ValidateRange(1,99)][int]$Count=16,[ValidatePattern('(?-i)\A[a-z]+\z')][string]$Prefix='batch')
    $known=[string[]]@($Catalogue.Name)
    foreach($names in @(,$known)+@(,$Selected)){
        if([Collections.Generic.HashSet[string]]::new([string[]]$names,[StringComparer]::Ordinal).Count -ne $names.Count){throw 'ScriptMutationBatchTargetDuplicate'}
    }
    foreach($name in $Selected){if($name -cnotin $known){throw ('ScriptMutationBatchTargetUnknown: '+$name)}}
    $batchOf=[Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    $load=[int[]]::new($Count)
    foreach($target in $Catalogue|Sort-Object -Property Minutes -Descending -Stable){
        $lightest=[Array]::IndexOf($load,[Linq.Enumerable]::Min($load))
        $batchOf[$target.Name]=$lightest
        $load[$lightest]+=$target.Minutes
    }
    foreach($number in 1..$Count){
        $targets=[string[]]@($known|Where-Object {$batchOf[$_] -eq $number-1 -and $_ -cin $Selected})
        if($targets.Count){[pscustomobject]@{Name='{0}-{1:00}' -f $Prefix,$number;Targets=$targets}}
    }
}

function Test-QuietScriptsTestFileRequiresBuild {
    <#
    .SYNOPSIS
    Tells whether one test file declares '#ScriptsImpact: RequiresBuild' on a line of its own: it drives the built engine.
    .PARAMETER Path
    Test file.
    #>
    param([Parameter(Mandatory)][string]$Path)
    [IO.File]::ReadAllText($Path) -cmatch '(?m)^#ScriptsImpact: RequiresBuild\s*$'
}

function Test-QuietScriptsTestsRequireBuild {
    <#
    .SYNOPSIS
    Tells whether a scripts test selection holds a test file that declares '#ScriptsImpact: RequiresBuild'.
    .DESCRIPTION
    The selection is every test file of the kind (unit/, integration/ or both), narrowed to Path when it is given: a
    test file, or a directory and the files below it. A Path entry that names no test file selects nothing.
    .PARAMETER TestsRoot
    Tests root.
    .PARAMETER Kind
    Unit, Integration or All.
    .PARAMETER Path
    Test files or directories relative to TestsRoot, with '/' or '\'.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TestsRoot,[ValidateSet('Unit','Integration','All')][string]$Kind='All',[AllowEmptyCollection()][string[]]$Path=@())
    $TestsRoot=[IO.Path]::GetFullPath($TestsRoot)
    $selected=[string[]]@($Path|ForEach-Object {$_.Replace('\','/').Trim('/')})
    foreach($file in @(Get-QuietScriptsTestFiles $TestsRoot)){
        # The first segment of a listed file is its kind: unit or integration.
        if($Kind -ine 'All' -and $file.Split('/')[0] -ine $Kind){continue}
        if($selected.Count -and !@($selected|Where-Object {$file -ceq $_ -or $file.StartsWith($_+'/',[StringComparison]::Ordinal)}).Count){continue}
        if(Test-QuietScriptsTestFileRequiresBuild ([IO.Path]::Combine($TestsRoot,$file))){return $true}
    }
    $false
}

function Resolve-QuietScriptsCiSelection {
    <#
    .SYNOPSIS
    Expands and validates the script-test and mutation selections a caller hands to the tooling workflow.
    .DESCRIPTION
    Scope full runs every campaign and accepts only 'all' selections; scope scripts runs only the selected ones. Each
    selection is 'all' or a JSON array of names. Tests stay 'all' (one qualifying run with coverage) or become the
    validated test files; targets always become the validated module names of test/scripts/psmutant.config.json, 'all'
    expanding to every module in configuration order. MutationBatches deals the selected targets into the CI jobs of Get-QuietScriptMutationBatches, whose
    errors pass through. A Linux runner sees no line that only Windows executes, so the modules that _windows lists are
    mutated on Windows as well: WindowsMutationTargets names the selected ones and WindowsMutationBatches deals them into
    batches named windows-01 and so on. RequiresBuild is true when the tests include one declaring '#ScriptsImpact: RequiresBuild' on a line of
    its own (an entry point that drives the built quiet engine). TestWorkers lists the worker counts the tests run with,
    one CI run each; 0 alone, the default of the test runner, unless requested otherwise. Errors: ToolingScopeInvalid, ToolingFullScopeSelectsAll,
    ScriptsCiSelectionInvalid for a value that is neither, ScriptsCiTestUnknown and ScriptsCiTargetUnknown for a name
    outside the catalogue, ScriptsCiWorkersInvalid for anything but distinct counts from 1 to 64.
    .PARAMETER WorkspaceRoot
    Checkout whose test/scripts/ supplies the test files and the PSMutant configuration.
    .PARAMETER Scope
    full or scripts.
    .PARAMETER Tests
    'all' or a JSON array of test files relative to test/scripts.
    .PARAMETER Targets
    'all' or a JSON array of mutation target names.
    .PARAMETER MutationBatchCount
    Number of mutation batches of the whole catalogue.
    .PARAMETER WindowsMutationBatchCount
    Number of mutation batches of the modules that _windows lists.
    .PARAMETER Workers
    JSON array of worker counts; an empty one leaves the count to the test runner.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$Scope,[Parameter(Mandatory)][string]$Tests,[Parameter(Mandatory)][string]$Targets,[ValidateRange(1,99)][int]$MutationBatchCount=16,[ValidateRange(1,99)][int]$WindowsMutationBatchCount=2,[string]$Workers='[]')
    $ErrorActionPreference='Stop'
    if($Scope -cnotin @('full','scripts')){throw 'ToolingScopeInvalid'}
    # PSMutant-Equivalent: -ceq -> -eq: the check above admits the two lower-case scopes only.
    if($Scope -ceq 'full' -and ($Tests -cne 'all' -or $Targets -cne 'all')){throw 'ToolingFullScopeSelectsAll'}
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    $testsRoot=[IO.Path]::Combine($root,'test','scripts')
    $read={param([string]$Value)
        if($Value -ceq 'all'){return}
        if(!(Test-Json -Json $Value -ErrorAction Ignore)){throw 'ScriptsCiSelectionInvalid'}
        $items=ConvertFrom-Json -InputObject $Value -NoEnumerate
        if($items -isnot [array] -or @($items|Where-Object {$_ -isnot [string] -or !$_}).Count){throw 'ScriptsCiSelectionInvalid'}
        ,[string[]]@($items)
    }
    if(!(Test-Json -Json $Workers -ErrorAction Ignore)){throw 'ScriptsCiWorkersInvalid'}
    $counts=ConvertFrom-Json -InputObject $Workers -NoEnumerate
    if($counts -isnot [array] -or @($counts|Where-Object {$_ -isnot [long] -or $_ -lt 1 -or $_ -gt 64}).Count -or @($counts|Select-Object -Unique).Count -ne $counts.Count){throw 'ScriptsCiWorkersInvalid'}
    $testNames=& $read $Tests
    $targetNames=& $read $Targets
    $knownTests=@(Get-QuietScriptsTestFiles $testsRoot)
    foreach($name in $testNames){if($name -cnotin $knownTests){throw ('ScriptsCiTestUnknown: '+$name)}}
    $declared=@((Read-QuietScriptMutationConfig -Path ([IO.Path]::Combine($testsRoot,'psmutant.config.json')) -WorkspaceRoot $root).Modules)
    $catalogue=[string[]]@($declared.Name)
    foreach($name in $targetNames){if($name -cnotin $catalogue){throw ('ScriptsCiTargetUnknown: '+$name)}}
    $selectedTests=if($null -eq $testNames){$knownTests}else{@($knownTests|Where-Object {$_ -cin $testNames})}
    $selectedTargets=if($null -eq $targetNames){$catalogue}else{@($catalogue|Where-Object {$_ -cin $targetNames})}
    $windows=@($declared|Where-Object {$_.Windows})
    $windowsTargets=[string[]]@($windows|ForEach-Object {$_.Name}|Where-Object {@($selectedTargets).Contains($_)})
    $build=@($selectedTests|Where-Object {Test-QuietScriptsTestFileRequiresBuild ([IO.Path]::Combine($testsRoot,$_))}).Count -gt 0
    [pscustomobject]@{
        AllTests=$null -eq $testNames
        TestFiles=[string[]]@($selectedTests)
        MutationTargets=[string[]]@($selectedTargets)
        MutationBatches=@(Get-QuietScriptMutationBatches -Catalogue $declared -Selected @($selectedTargets) -Count $MutationBatchCount)
        WindowsMutationTargets=$windowsTargets
        WindowsMutationBatches=@(if($windowsTargets.Count){Get-QuietScriptMutationBatches -Catalogue $windows -Selected $windowsTargets -Count $WindowsMutationBatchCount -Prefix windows})
        RequiresBuild=$build
        TestWorkers=[int[]]$(if($counts.Count){$counts}else{0})
    }
}
Export-ModuleMember -Function Get-QuietScriptsTestFiles,Get-QuietScriptsImpact,Get-QuietScriptMutationBatches,Test-QuietScriptsTestsRequireBuild,Resolve-QuietScriptsCiSelection
