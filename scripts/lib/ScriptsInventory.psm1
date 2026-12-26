#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: Inventories scripts/lib exports against the script tests that reference them and enforces a shrink-only list of untested exports.
Import-Module ([IO.Path]::Combine($PSScriptRoot,'AstSearch.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietScriptsLibraryExports {
    <#
    .SYNOPSIS
    Returns {Key, Library, Name} for every function a scripts/lib module exports through its single literal Export-ModuleMember.
    .PARAMETER ScriptsRoot
    Scripts directory whose lib/*.psm1 files are read.
    #>
    param([Parameter(Mandatory)][string]$ScriptsRoot)
    $lib=[IO.Path]::Combine([IO.Path]::GetFullPath($ScriptsRoot),'lib')
    if(![IO.Directory]::Exists($lib)){throw 'ScriptsInventoryPathInvalid: scripts-root'}
    foreach($file in @(Get-ChildItem -LiteralPath $lib -Filter '*.psm1' -File|Sort-Object Name)){
        $library='lib/'+$file.Name
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)
        if($errors.Count){throw ('ScriptsInventoryExportsInvalid: '+$library+' does not parse')}
        $exports=@(foreach($command in Find-QuietAst -Ast $ast -Type ([Management.Automation.Language.CommandAst])){if($command.GetCommandName() -ceq 'Export-ModuleMember'){$command}})
        if($exports.Count -ne 1){throw ('ScriptsInventoryExportsInvalid: '+$library+' has '+$exports.Count+' Export-ModuleMember')}
        $elements=$exports.CommandElements
        # The last -Function parameter wins, as in the binder; its list is the next element (absent when it ends the command).
        $index=0
        foreach($element in $elements){if($element -is [Management.Automation.Language.CommandParameterAst] -and $element.ParameterName -ieq 'Function'){$index=$elements.IndexOf($element)+1}}
        if(!$index -or $index -ge $elements.Count){throw ('ScriptsInventoryExportsInvalid: '+$library+' exports no -Function list')}
        $value=$elements[$index]
        $names=if($value -is [Management.Automation.Language.ArrayLiteralAst]){@($value.Elements)}else{@($value)}
        foreach($name in $names){
            if($name -isnot [Management.Automation.Language.StringConstantExpressionAst] -or $name.Value -cnotmatch '\A[A-Za-z][A-Za-z0-9]*-[A-Za-z0-9]+\z'){throw ('ScriptsInventoryExportsInvalid: '+$library+' exports '+$name.Extent.Text)}
            [pscustomobject]@{Key=$library+'::'+$name.Value;Library=$library;Name=$name.Value}
        }
    }
}

function Get-QuietScriptsTestInventory {
    <#
    .SYNOPSIS
    Returns {Key, Library, Name, Tests} for every export; Tests lists the *.Tests.ps1 files (relative to TestsRoot) that name it.
    .DESCRIPTION
    A test names an export when its parsed source holds the name, case ignored, as a string constant at any depth:
    a command or a bare argument such as Mock Get-Foo, or a whole quoted string such as -CommandName 'Get-Foo'. A
    comment, a longer string such as an It title, or a longer word does not count. Each file is parsed once, and a
    file that does not parse is read from the partial tree the parser returns.
    .PARAMETER ScriptsRoot
    Scripts directory under inventory.
    .PARAMETER TestsRoot
    test/scripts directory searched recursively.
    #>
    param([Parameter(Mandatory)][string]$ScriptsRoot,[Parameter(Mandatory)][string]$TestsRoot)
    $TestsRoot=[IO.Path]::GetFullPath($TestsRoot)
    if(![IO.Directory]::Exists($TestsRoot)){throw 'ScriptsInventoryPathInvalid: tests-root'}
    $exports=@(Get-QuietScriptsLibraryExports -ScriptsRoot $ScriptsRoot)
    $names=[Collections.Generic.HashSet[string]]::new([string[]]@($exports|ForEach-Object {$_.Name}),[StringComparer]::OrdinalIgnoreCase)
    $constant=Get-QuietAstTypePredicate -Type ([Management.Automation.Language.StringConstantExpressionAst])
    # Every export that a test names, case ignored, maps to the test files that name it, in path order.
    $index=[Collections.Generic.Dictionary[string,Collections.Generic.List[string]]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($file in @(Get-ChildItem -LiteralPath $TestsRoot -Filter '*.Tests.ps1' -File -Recurse|Sort-Object FullName)){
        $path=[IO.Path]::GetRelativePath($TestsRoot,$file.FullName).Replace([IO.Path]::DirectorySeparatorChar,[char]'/')
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)
        # A test file holds about a thousand constants: the set operations keep them out of a PowerShell loop.
        $constants=[Collections.Generic.List[Management.Automation.Language.Ast]]::new($ast.FindAll($constant,$true))
        if(!$constants.Count){continue}
        $words=[Collections.Generic.HashSet[string]]::new([string[]]$constants.Value,[StringComparer]::OrdinalIgnoreCase)
        $words.IntersectWith($names)
        foreach($word in $words){
            $paths=$null
            if(!$index.TryGetValue($word,[ref]$paths)){$paths=[Collections.Generic.List[string]]::new();$index.Add($word,$paths)}
            $paths.Add($path)
        }
    }
    foreach($export in $exports){
        $paths=$null
        [void]$index.TryGetValue($export.Name,[ref]$paths)
        [pscustomobject]@{Key=$export.Key;Library=$export.Library;Name=$export.Name;Tests=[string[]]@(if($null -ne $paths){$paths})}
    }
}

function Read-QuietScriptsTestInventoryBaseline {
    <#
    .SYNOPSIS
    Reads {SchemaVersion=1, Untested=[sorted unique 'lib/<File>.psm1::<Function>' keys]} and rejects any other shape.
    .PARAMETER Path
    coverage.inventory.json.
    #>
    param([Parameter(Mandatory)][string]$Path)
    if(![IO.File]::Exists($Path)){throw 'ScriptsInventoryBaselineMissing'}
    try{$document=[IO.File]::ReadAllText($Path,[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback))|ConvertFrom-Json -AsHashtable}catch{throw 'ScriptsInventoryBaselineInvalid: syntax'}
    if($document -isnot [Collections.IDictionary] -or $document.Count -ne 2 -or !$document.ContainsKey('SchemaVersion') -or $document['SchemaVersion'] -isnot [long] -or $document['SchemaVersion'] -ne 1 -or !$document.ContainsKey('Untested')){throw 'ScriptsInventoryBaselineInvalid: shape'}
    $untested=@($document['Untested'])
    foreach($key in $untested){if($key -isnot [string] -or $key -cnotmatch '\Alib/[A-Za-z0-9][A-Za-z0-9.-]*\.psm1::[A-Za-z][A-Za-z0-9]*-[A-Za-z0-9]+\z'){throw 'ScriptsInventoryBaselineInvalid: key'}}
    $sorted=[string[]]@($untested|Sort-Object -Unique -CaseSensitive)
    if(($sorted -join "`n") -cne ($untested -join "`n")){throw 'ScriptsInventoryBaselineInvalid: order'}
    [pscustomobject]@{SchemaVersion=1;Untested=$sorted}
}

function Compare-QuietScriptsTestInventory {
    <#
    .SYNOPSIS
    Returns {Passed, Exports, Tested, Baselined, New, Stale, Pruned}: New are untested exports missing from the baseline, Stale are baseline keys now tested or no longer exported.
    .PARAMETER Inventory
    Get-QuietScriptsTestInventory rows.
    .PARAMETER Baseline
    Read-QuietScriptsTestInventoryBaseline result.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Inventory,[Parameter(Mandatory)]$Baseline)
    $listed=[Collections.Generic.HashSet[string]]::new([string[]]@($Baseline.Untested),[StringComparer]::Ordinal)
    $untested=@($Inventory|Where-Object {@($_.Tests).Count -eq 0}|ForEach-Object {$_.Key})
    $current=[Collections.Generic.HashSet[string]]::new([string[]]$untested,[StringComparer]::Ordinal)
    $new=[string[]]@($untested|Where-Object {!$listed.Contains($_)}|Sort-Object -CaseSensitive)
    $stale=[string[]]@($Baseline.Untested|Where-Object {!$current.Contains($_)})
    $kept=[string[]]@($Baseline.Untested|Where-Object {$current.Contains($_)})
    [pscustomobject][ordered]@{
        Passed=($new.Count -eq 0 -and $stale.Count -eq 0);Exports=$Inventory.Count;Tested=$Inventory.Count-$untested.Count;Baselined=$kept.Count
        New=$new;Stale=$stale;Pruned=[pscustomobject][ordered]@{SchemaVersion=1;Untested=$kept}
    }
}

Export-ModuleMember -Function Get-QuietScriptsLibraryExports,Get-QuietScriptsTestInventory,Read-QuietScriptsTestInventoryBaseline,Compare-QuietScriptsTestInventory
