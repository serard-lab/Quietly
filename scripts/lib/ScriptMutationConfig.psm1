#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: Reads the PSMutant configuration of the scripts/lib modules, derives the configuration of one run and fingerprints the files their tests read.
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptReferences.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietScriptMutationOperators {
    <#
    .SYNOPSIS
    Returns the 14 PSMutant operators that every mutation run of this repository applies, in ordinal order.
    #>
    [OutputType([string[]])]
    param()
    [string[]]@('ArithmeticOperator','BinaryOperator','BitwiseOperator','BooleanLiteral','CaseSensitivity','ComparisonOperator','ConditionalBoundary','ConditionForcing','NegationRemoval','NumberBoundary','NumberLiteral','ReturnValue','StringLiteral','StringOperatorRemoval')
}

function Test-QuietScriptMutationInputPattern {
    <#
    .SYNOPSIS
    Tells whether an _inputs pattern is a repository-relative glob: '/'-separated segments, no '.' or '..' segment.
    .PARAMETER Pattern
    Candidate pattern.
    #>
    [OutputType([bool])]
    param([AllowNull()][object]$Pattern)
    # PSMutant-Equivalent: -cmatch -> -match: the classes list both cases of every letter, so ignoring case accepts the same patterns.
    # PSMutant-Equivalent: -cnotmatch -> -notmatch: the pattern holds dots and slashes only, which have no case.
    $Pattern -is [string] -and $Pattern -cmatch '^[A-Za-z0-9._*-]+(/[A-Za-z0-9._*-]+)*$' -and $Pattern -cnotmatch '(^|/)\.\.?(/|$)'
}

function Read-QuietScriptMutationConfig {
    <#
    .SYNOPSIS
    Validates the PSMutant configuration against the repository policy and returns its modules.
    .DESCRIPTION
    PSMutant checks its own keys when it runs; this adds the policy of the repository, so a wrong configuration fails
    before any tool starts. mutate lists distinct scripts/lib/<Name>.psm1 files that exist. tests has one entry per
    mutate file and no other, each a non-empty list of existing test/scripts/unit/**/*.Tests.ps1 files. operators is
    the 14 of Get-QuietScriptMutationOperators, coveredLinesOnly is true, sandboxSubtrees is scripts, test/scripts and .wsl,
    and thresholds.break is 100. Each equivalents key starts with a mutate file and a colon, and its reason has at least
    20 characters. The keys PSMutant ignores carry the repository metadata: _minutes (whole minutes, 1 to 999, that
    balance the CI batches; 1 when absent) and _inputs (globs of the files outside scripts and test/scripts that the tests read; '*'
    within a segment, '**' across segments), whose keys are mutate files, and _windows, the distinct mutate files that CI
    also mutates on a Windows runner. Errors: ScriptMutationConfigMissing and
    ScriptMutationConfigInvalid: syntax|mutate|tests|operators|coverage|sandbox|threshold|equivalents|minutes|inputs|windows.
    .PARAMETER Path
    Configuration file.
    .PARAMETER WorkspaceRoot
    Repository root that the paths of the configuration are relative to.
    .OUTPUTS
    Path, Document (the parsed JSON as ordered dictionaries) and Modules: one object per mutate file, in its order, with
    Name (file base name), Path (as in mutate), Module (relative to scripts/), ModulePath, UnitTestFiles (relative to
    test/scripts), Minutes, Inputs, Windows (whether _windows lists it) and Equivalents (its keys of equivalents, with
    their reasons).
    #>
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$WorkspaceRoot)
    $WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot)
    # JSON integers parse as Int64; -and and -or share one precedence, so each test is its own block.
    $integer={param($Value,[int]$Minimum,[int]$Maximum) ($Value -is [long] -or $Value -is [int]) -and $Value -ge $Minimum -and $Value -le $Maximum}
    if(![IO.File]::Exists($Path)){throw "ScriptMutationConfigMissing: $Path"}
    try{$document=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path)) -AsHashtable -Depth 10 -ErrorAction Stop}catch{throw 'ScriptMutationConfigInvalid: syntax'}
    if($document -isnot [Collections.IDictionary]){throw 'ScriptMutationConfigInvalid: syntax'}
    $mutate=@($document['mutate'])
    if($mutate.Count -eq 0 -or @($mutate|Where-Object {$_ -isnot [string] -or $_ -cnotmatch '^scripts/lib/[A-Za-z0-9][A-Za-z0-9.-]*\.psm1$' -or ![IO.File]::Exists([IO.Path]::Combine($WorkspaceRoot,$_))}).Count -or
        [Collections.Generic.HashSet[string]]::new([string[]]$mutate,[StringComparer]::OrdinalIgnoreCase).Count -ne $mutate.Count){throw 'ScriptMutationConfigInvalid: mutate'}
    $tests=$document['tests']
    if($tests -isnot [Collections.IDictionary] -or $tests.Count -ne $mutate.Count){throw 'ScriptMutationConfigInvalid: tests'}
    $operators=@($document['operators'])
    if((@($operators|Sort-Object -CaseSensitive -Unique) -join ',') -cne ((Get-QuietScriptMutationOperators) -join ',') -or $operators.Count -ne 14){throw 'ScriptMutationConfigInvalid: operators'}
    if($document['coveredLinesOnly'] -isnot [bool] -or !$document['coveredLinesOnly']){throw 'ScriptMutationConfigInvalid: coverage'}
    if((@($document['sandboxSubtrees']) -join ',') -cne 'scripts,test/scripts,.wsl'){throw 'ScriptMutationConfigInvalid: sandbox'}
    $thresholds=$document['thresholds']
    if($thresholds -isnot [Collections.IDictionary] -or !(& $integer $thresholds['break'] 100 100)){throw 'ScriptMutationConfigInvalid: threshold'}
    $equivalents=if($document.Contains('equivalents')){$document['equivalents']}else{[ordered]@{}}
    if($equivalents -isnot [Collections.IDictionary]){throw 'ScriptMutationConfigInvalid: equivalents'}
    foreach($key in $equivalents.Keys){
        $file=([string]$key).Split(':')[0]
        if($file -cnotin $mutate -or ([string]$key).Split(':').Count -lt 3 -or $equivalents[$key] -isnot [string] -or $equivalents[$key].Trim().Length -lt 20){throw 'ScriptMutationConfigInvalid: equivalents'}
    }
    $minutes=if($document.Contains('_minutes')){$document['_minutes']}else{[ordered]@{}}
    if($minutes -isnot [Collections.IDictionary] -or @($minutes.Keys|Where-Object {$_ -cnotin $mutate -or !(& $integer $minutes[$_] 1 999)}).Count){throw 'ScriptMutationConfigInvalid: minutes'}
    $inputs=if($document.Contains('_inputs')){$document['_inputs']}else{[ordered]@{}}
    if($inputs -isnot [Collections.IDictionary]){throw 'ScriptMutationConfigInvalid: inputs'}
    foreach($key in $inputs.Keys){
        $patterns=@($inputs[$key])
        if($key -cnotin $mutate -or $patterns.Count -eq 0 -or @($patterns|Where-Object {!(Test-QuietScriptMutationInputPattern $_)}).Count -or @($patterns|Sort-Object -Unique -CaseSensitive).Count -ne $patterns.Count){throw 'ScriptMutationConfigInvalid: inputs'}
    }
    $windows=@(if($document.Contains('_windows')){$document['_windows']})
    if(@($windows|Where-Object {$_ -cnotin $mutate}).Count -or @($windows|Select-Object -Unique).Count -ne $windows.Count){throw 'ScriptMutationConfigInvalid: windows'}
    $modules=foreach($file in $mutate){
        $files=@($tests[$file])
        if(!$tests.Contains($file) -or $files.Count -eq 0 -or @($files|Where-Object {$_ -isnot [string] -or $_ -cnotmatch '^test/scripts/unit/([A-Za-z0-9][A-Za-z0-9.-]*/)*[A-Za-z0-9][A-Za-z0-9.-]*\.Tests\.ps1$' -or ![IO.File]::Exists([IO.Path]::Combine($WorkspaceRoot,$_))}).Count){throw 'ScriptMutationConfigInvalid: tests'}
        $declared=[ordered]@{}
        foreach($key in $equivalents.Keys){if(([string]$key).StartsWith($file+':',[StringComparison]::Ordinal)){$declared[$key]=$equivalents[$key]}}
        [pscustomobject][ordered]@{
            Name=[IO.Path]::GetFileNameWithoutExtension($file)
            Path=$file
            Module=$file.Substring('scripts/'.Length)
            ModulePath=[IO.Path]::GetFullPath([IO.Path]::Combine($WorkspaceRoot,$file))
            UnitTestFiles=[string[]]@($files|ForEach-Object {$_.Substring('test/scripts/'.Length)})
            Minutes=[int]$(if($minutes.Contains($file)){$minutes[$file]}else{1})
            Inputs=[string[]]@(if($inputs.Contains($file)){$inputs[$file]})
            Windows=$windows.Contains($file)
            Equivalents=$declared
        }
    }
    [pscustomobject][ordered]@{Path=[IO.Path]::GetFullPath($Path);Document=$document;Modules=@($modules)}
}

function Select-QuietScriptMutationModules {
    <#
    .SYNOPSIS
    Returns the modules of a configuration named by Name, in configuration order; all of them when Name is empty.
    .PARAMETER Config
    Result of Read-QuietScriptMutationConfig.
    .PARAMETER Name
    Module base names, such as RunLog. Errors: ScriptMutationTargetUnknown: <name>.
    #>
    param([Parameter(Mandatory)]$Config,[AllowEmptyCollection()][string[]]$Name=@())
    $wanted=@($Name|Where-Object {![string]::IsNullOrWhiteSpace($_)})
    foreach($entry in $wanted){if(@($Config.Modules|Where-Object Name -CEQ $entry).Count -eq 0){throw "ScriptMutationTargetUnknown: $entry"}}
    if($wanted.Count -eq 0){return $Config.Modules}
    $Config.Modules|Where-Object {$_.Name -cin $wanted}
}

function New-QuietScriptMutationRunConfig {
    <#
    .SYNOPSIS
    Derives the PSMutant configuration of one run: the selected modules, their tests and equivalents, and the run settings.
    .DESCRIPTION
    The repository metadata (keys that start with an underscore) is left out. An equivalent of a module the run does not
    mutate is left out too, since PSMutant fails a run on a declaration that matches nothing.
    .PARAMETER Config
    Result of Read-QuietScriptMutationConfig.
    .PARAMETER Modules
    Selected modules, from Select-QuietScriptMutationModules.
    .PARAMETER ReportPath
    Full path of the report PSMutant writes, and reads back for an incremental run.
    .PARAMETER Workers
    PSMutant workers: 0 means the processors less one.
    .PARAMETER TimeoutSeconds
    Wall-clock limit of the mutant loop (runTimeoutSeconds).
    #>
    [OutputType([Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)]$Config,[Parameter(Mandatory)][object[]]$Modules,[Parameter(Mandatory)][string]$ReportPath,[ValidateRange(0,64)][int]$Workers=0,[ValidateRange(1,86400)][int]$TimeoutSeconds=3600)
    $run=[ordered]@{}
    foreach($key in $Config.Document.Keys){if(!([string]$key).StartsWith('_',[StringComparison]::Ordinal)){$run[$key]=$Config.Document[$key]}}
    $run['mutate']=[string[]]@($Modules.Path)
    $tests=[ordered]@{};foreach($module in $Modules){$tests[$module.Path]=[string[]]@($module.UnitTestFiles|ForEach-Object {'test/scripts/'+$_})}
    $run['tests']=$tests
    $equivalents=[ordered]@{};foreach($module in $Modules){foreach($key in $module.Equivalents.Keys){$equivalents[$key]=$module.Equivalents[$key]}}
    if($equivalents.Count){$run['equivalents']=$equivalents}else{$run.Remove('equivalents')}
    $run['workers']=$Workers
    $run['reportPath']=$ReportPath
    $run['runTimeoutSeconds']=$TimeoutSeconds
    $run
}

function Get-QuietScriptMutationSha256 {
    <#
    .SYNOPSIS
    Lowercase hex SHA-256 of a UTF-8 string.
    .PARAMETER Text
    Text to hash.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))).ToLowerInvariant()
}

function ConvertTo-QuietScriptMutationInputRegex {
    <#
    .SYNOPSIS
    Converts one _inputs glob to an anchored, case-sensitive regex over '/'-separated repository-relative paths.
    .PARAMETER Glob
    Validated pattern: '*' matches within one path segment and '**' across segments.
    #>
    param([Parameter(Mandatory)][string]$Glob)
    $segments=$Glob.Split('/')
    $builder=[Text.StringBuilder]::new('^')
    for($index=0;$index -lt $segments.Count;$index++){
        $last=$index -eq $segments.Count-1
        # PSMutant-Equivalent: -ceq -> -eq: two asterisks have no case.
        if($segments[$index] -ceq '**'){[void]$builder.Append($(if($last){'.*'}else{'(?:[^/]+/)*'}))}
        else{[void]$builder.Append([regex]::Escape($segments[$index]).Replace('\*','[^/]*'));if(!$last){[void]$builder.Append('/')}}
    }
    [void]$builder.Append('$')
    [regex]::new($builder.ToString())
}

function Test-QuietScriptMutationInputMatch {
    <#
    .SYNOPSIS
    Tells whether a repository-relative path matches one of a module's _inputs globs, without walking any directory.
    .DESCRIPTION
    The match Get-QuietScriptMutationInputFiles applies to the files it walks, on a path given directly, so a caller
    that already knows the changed files avoids listing whole trees. Unlike the walk, it does not skip links.
    .PARAMETER Inputs
    Validated patterns.
    .PARAMETER RelativePath
    Repository-relative path, '/'-separated.
    #>
    param([AllowEmptyCollection()][string[]]$Inputs=@(),[Parameter(Mandatory)][string]$RelativePath)
    foreach($glob in $Inputs){if((ConvertTo-QuietScriptMutationInputRegex $glob).IsMatch($RelativePath)){return $true}}
    $false
}

function Get-QuietScriptMutationInputFiles {
    <#
    .SYNOPSIS
    Returns the full paths of the repository files that _inputs globs name.
    .DESCRIPTION
    '*' matches within one path segment and '**' across segments. Each pattern only walks the directory before its
    first wildcard. Links are skipped.
    .PARAMETER WorkspaceRoot
    Repository root the patterns are relative to.
    .PARAMETER Inputs
    Validated patterns.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[AllowEmptyCollection()][string[]]$Inputs=@())
    $WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot)
    $files=[Collections.Generic.List[string]]::new()
    foreach($glob in $Inputs){
        $segments=$glob.Split('/')
        $fixed=[Collections.Generic.List[string]]::new()
        foreach($segment in $segments){if($segment.Contains('*')){break};$fixed.Add($segment)}
        # [string[]]: an object[] argument would bind Combine(string) and stringify the array.
        $base=[IO.Path]::Combine([string[]](@($WorkspaceRoot)+$fixed.ToArray()))
        $regex=ConvertTo-QuietScriptMutationInputRegex $glob
        $candidates=if($fixed.Count -eq $segments.Count){if([IO.File]::Exists($base)){$base}}else{Get-QuietScriptTreeFiles $base}
        foreach($path in $candidates){if($regex.IsMatch([IO.Path]::GetRelativePath($WorkspaceRoot,$path).Replace([IO.Path]::DirectorySeparatorChar,[char]'/'))){$files.Add($path)}}
    }
    $files.ToArray()
}

function Get-QuietScriptMutationInputsFingerprint {
    <#
    .SYNOPSIS
    Hashes the repository files that _inputs globs name: their relative paths and the SHA-256 of their bytes.
    .DESCRIPTION
    PSMutant keys a reused verdict on the mutated file, its tests and the scripts they run, not on the other files the
    tests read; this fingerprint covers those. A pattern without a match still contributes its text, so adding the
    first matching file changes the fingerprint.
    .PARAMETER WorkspaceRoot
    Repository root the patterns are relative to.
    .PARAMETER Inputs
    Validated patterns.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[AllowEmptyCollection()][string[]]$Inputs=@())
    $WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot)
    $lines=[Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    foreach($path in (Get-QuietScriptMutationInputFiles -WorkspaceRoot $WorkspaceRoot -Inputs $Inputs)){
        [void]$lines.Add([IO.Path]::GetRelativePath($WorkspaceRoot,$path).Replace([IO.Path]::DirectorySeparatorChar,[char]'/')+[char]0x1F+(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash)
    }
    Get-QuietScriptMutationSha256 ((@($Inputs|Sort-Object -CaseSensitive) -join "`n")+[char]0x1E+(@($lines) -join "`n"))
}

Export-ModuleMember -Function Get-QuietScriptMutationOperators, Read-QuietScriptMutationConfig, Select-QuietScriptMutationModules, New-QuietScriptMutationRunConfig, Test-QuietScriptMutationInputMatch, Get-QuietScriptMutationInputFiles, Get-QuietScriptMutationInputsFingerprint
