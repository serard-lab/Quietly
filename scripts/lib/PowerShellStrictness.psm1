#requires -Version 7.7
Set-StrictMode -Version Latest

function Test-QuietPowerShellStrictness {
    <#
    .SYNOPSIS
    Requires every PowerShell script and module of a workspace to set strict mode first and to require the latest stable PowerShell.
    .DESCRIPTION
    Reads the latest stable version from build/powershell-hosts.lock.json and inspects the sources with
    Get-QuietPowerShellStrictness. Returns {Check, Files, LatestVersion, State='Success'}, or throws one
    PowerShellStrictnessInvalid: <path>: <violation>; ... error that lists every violation in path order.
    A workspace without src and without the lock (an isolated commit fixture) is NotApplicable; a workspace with src
    but no lock fails with PowerShellStrictnessLockMissing, so deleting the lock never turns the check off.
    .PARAMETER WorkspaceRoot
    Checkout or exported staged snapshot. Nothing is written or executed.
    .PARAMETER MaxBytes
    Largest source read; a larger file is a violation.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[ValidateRange(1,[int]::MaxValue)][int]$MaxBytes=8MB)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    if(![IO.Directory]::Exists($root)){throw ('PowerShellStrictnessRootMissing: '+$root)}
    if(![IO.Directory]::Exists([IO.Path]::Combine($root,'src')) -and ![IO.File]::Exists([IO.Path]::Combine($root,'build','powershell-hosts.lock.json'))){
        return [pscustomobject]@{Check='PowerShellStrictness';Files=0;LatestVersion='';State='NotApplicable'}
    }
    $latest=Get-QuietPowerShellLatestVersion -WorkspaceRoot $root
    $files=@(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest -MaxBytes $MaxBytes)
    $violations=@(foreach($file in $files){foreach($violation in $file.Violations){$file.Path+': '+$violation}})
    if($violations.Count){throw ('PowerShellStrictnessInvalid: '+($violations -join '; '))}
    [pscustomobject]@{Check='PowerShellStrictness';Files=$files.Count;LatestVersion=$latest.ToString(2);State='Success'}
}

function Get-QuietPowerShellLatestVersion {
    <#
    .SYNOPSIS
    Returns the latest stable PowerShell version, as build/powershell-hosts.lock.json pins it.
    .DESCRIPTION
    Reads the lock as inert JSON: SchemaVersion must be the number 1 and StableVersion a Major.Minor.Patch string.
    Errors: PowerShellStrictnessLockMissing, and PowerShellStrictnessLockInvalid: <content|SchemaVersion|StableVersion>.
    .PARAMETER WorkspaceRoot
    Checkout or exported staged snapshot holding the lock.
    #>
    [CmdletBinding()]
    [OutputType([version])]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $path=[IO.Path]::Combine([IO.Path]::GetFullPath($WorkspaceRoot),'build','powershell-hosts.lock.json')
    if(![IO.File]::Exists($path)){throw 'PowerShellStrictnessLockMissing'}
    $encoding=[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback)
    try{$lock=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path,$encoding)) -AsHashtable}
    catch{throw 'PowerShellStrictnessLockInvalid: content'}
    if($lock -isnot [Collections.IDictionary]){throw 'PowerShellStrictnessLockInvalid: content'}
    if($lock['SchemaVersion'] -isnot [long] -or $lock['SchemaVersion'] -ne 1){throw 'PowerShellStrictnessLockInvalid: SchemaVersion'}
    $stable=$lock['StableVersion']
    if($stable -isnot [string] -or $stable -notmatch '\A\d{1,4}\.\d{1,4}\.\d{1,4}\z'){throw 'PowerShellStrictnessLockInvalid: StableVersion'}
    [version]$stable
}

function Get-QuietPowerShellSourceVersion {
    <#
    .SYNOPSIS
    Returns the PowerShell version that one workspace source must require.
    .DESCRIPTION
    scripts/Initialize-PowerShellHost.ps1 is the only exception: it runs on the preinstalled pwsh of a runner to fetch
    the locked one, so it requires 7.6.0, the oldest PowerShell on .NET 10, whose APIs it calls. Every other source
    requires LatestVersion.
    .PARAMETER Path
    Workspace-relative path, with forward slashes.
    .PARAMETER LatestVersion
    Latest stable PowerShell version, as Get-QuietPowerShellLatestVersion returns it.
    #>
    [CmdletBinding()]
    [OutputType([version])]
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][version]$LatestVersion)
    if($Path -ceq 'scripts/Initialize-PowerShellHost.ps1'){return [version]'7.6.0'}
    $LatestVersion
}

function Get-QuietPowerShellSourceStrictness {
    <#
    .SYNOPSIS
    Lists the strictness violations of one PowerShell source text, without executing it.
    .DESCRIPTION
    A strict source requires the latest stable PowerShell with #requires -Version Major.Minor (Major.Minor.Patch up to
    LatestVersion is accepted), and its first top-level statement, function definitions aside, is exactly
    Set-StrictMode -Version Latest. Returns the violations in this order, or an empty array:
    SyntaxInvalid, alone, when the text does not parse; RequiresVersionMissing, RequiresVersionOutdated <declared> < <expected>
    or RequiresVersionAhead <declared> > <latest>; StrictModeMissing or StrictModeLate; then StrictModeOverridden line <n>
    for every other Set-StrictMode command, at any depth, since it may lower or turn off strict mode.
    .PARAMETER Text
    Source text of a .ps1 or .psm1 file.
    .PARAMETER LatestVersion
    Latest stable PowerShell version, as Get-QuietPowerShellLatestVersion returns it.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][version]$LatestVersion)
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    if($errors.Count){return ,[string[]]@('SyntaxInvalid')}
    $violations=[Collections.Generic.List[string]]::new()
    $minimum=[version]::new($LatestVersion.Major,$LatestVersion.Minor)
    $required=$ast.ScriptRequirements?.RequiredPSVersion
    if($null -eq $required){$violations.Add('RequiresVersionMissing')}
    elseif($required -lt $minimum){$violations.Add('RequiresVersionOutdated '+$required+' < '+$minimum)}
    elseif($required -gt $LatestVersion){$violations.Add('RequiresVersionAhead '+$required+' > '+$LatestVersion)}
    $statements=@(foreach($block in @($ast.BeginBlock,$ast.ProcessBlock,$ast.EndBlock)){if($block){$block.Statements}})
    $declarations=@($statements|Where-Object {$_.Extent.Text -cmatch '\ASet-StrictMode -Version Latest\z'})
    $executable=@($statements|Where-Object {$_ -isnot [Management.Automation.Language.FunctionDefinitionAst]})
    if(!$declarations.Count){$violations.Add('StrictModeMissing')}
    elseif(![object]::ReferenceEquals($executable[0],$declarations[0])){$violations.Add('StrictModeLate')}
    $commands=$ast.FindAll({param($node)$node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -match '(?:\A|\\)Set-StrictMode\z'},$true)
    foreach($command in $commands){
        if($command.Extent.Text -cnotmatch '\ASet-StrictMode -Version Latest\z'){$violations.Add('StrictModeOverridden line '+$command.Extent.StartLineNumber)}
    }
    ,[string[]]$violations.ToArray()
}

function Get-QuietPowerShellStrictness {
    <#
    .SYNOPSIS
    Inspects every PowerShell script and module of a workspace, without executing any, and returns one result per file.
    .DESCRIPTION
    Returns {Path, Violations} for each .ps1 and .psm1 file, whatever the case of its extension, in ordinal order of
    Path, which is relative with forward slashes. Violations come from Get-QuietPowerShellSourceStrictness, or are one
    of LinkRejected (a linked file or directory, never followed), SourceTooLarge (over MaxBytes) and EncodingInvalid
    (not UTF-8). The walk skips what Git ignores or does not own: the directories .git, .cache, .claude_tmp, .dotnet,
    .vs, .vagrant, .artifacts, artifacts, shards, bin, obj, node_modules and third_party, and every lib directory but
    the versioned scripts/lib, src/<name>/scripts/lib, test/scripts/unit/lib and test/scripts/integration/lib.
    Error: PowerShellStrictnessRootMissing: <root>.
    .PARAMETER WorkspaceRoot
    Checkout or exported staged snapshot.
    .PARAMETER LatestVersion
    Latest stable PowerShell version that every source must require.
    .PARAMETER MaxBytes
    Largest source read; a larger file is reported, not read.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][version]$LatestVersion,[ValidateRange(1,[int]::MaxValue)][int]$MaxBytes=8MB)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    if(![IO.Directory]::Exists($root)){throw ('PowerShellStrictnessRootMissing: '+$root)}
    $encoding=[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback)
    $pruned=@('.git','.cache','.claude_tmp','.dotnet','.vs','.vagrant','.artifacts','artifacts','shards','bin','obj','node_modules','third_party')
    $results=[Collections.Generic.SortedDictionary[string,object]]::new([StringComparer]::Ordinal)
    $pending=[Collections.Generic.Stack[string]]::new();$pending.Push($root)
    while($pending.Count){
        foreach($item in [IO.DirectoryInfo]::new($pending.Pop()).EnumerateFileSystemInfos()){
            $relative=[IO.Path]::GetRelativePath($root,$item.FullName).Replace([IO.Path]::DirectorySeparatorChar,'/')
            $directory=$item -is [IO.DirectoryInfo]
            if($directory -and ($item.Name -cin $pruned -or ($item.Name -ceq 'lib' -and $relative -cnotmatch '\A(?:scripts|src/[^/]+/scripts|test/scripts/unit|test/scripts/integration)/lib\z'))){continue}
            if(!$directory -and $item.Extension -notin @('.ps1','.psm1')){continue}
            # One test of a linked directory, a junction on Windows, proves the rejection of linked files too.
            $violations=if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){'LinkRejected'}
            elseif($directory){$pending.Push($item.FullName);continue}
            elseif($item.Length -gt $MaxBytes){'SourceTooLarge'}
            else{
                try{Get-QuietPowerShellSourceStrictness -Text ([IO.File]::ReadAllText($item.FullName,$encoding)) -LatestVersion (Get-QuietPowerShellSourceVersion -Path $relative -LatestVersion $LatestVersion)}
                catch [Text.DecoderFallbackException]{'EncodingInvalid'}
            }
            $results[$relative]=[pscustomobject]@{Path=$relative;Violations=[string[]]@($violations)}
        }
    }
    $results.Values
}

function ConvertTo-QuietStrictPowerShellSource {
    <#
    .SYNOPSIS
    Rewrites one PowerShell source text so that it requires the latest stable PowerShell and sets strict mode first.
    .DESCRIPTION
    Returns {Text, Changes}. Changes holds, in this order, RequiresVersionAdded or RequiresVersionRaised, then
    StrictModeAdded or StrictModeMoved; when it is empty, Text is the input. A missing requirement becomes the first
    line, after a #! line; an older one is raised to Major.Minor inside its #requires comment. Set-StrictMode -Version
    Latest goes on a line of its own before the first top-level statement other than a function definition, with that
    statement's indentation, or at the end when there is none; a canonical declaration that came later, alone on its
    line, is removed. Inserted line breaks follow the source: CRLF when it holds one, LF otherwise.
    Left unchanged: a text that does not parse, a requirement newer than LatestVersion, an older one whose number is
    quoted or followed by a semicolon, and every other Set-StrictMode command. Edits fall on statement boundaries and
    inside #requires comments only, so a parsed source still parses.
    .PARAMETER Text
    Source text of a .ps1 or .psm1 file.
    .PARAMETER LatestVersion
    Latest stable PowerShell version, as Get-QuietPowerShellLatestVersion returns it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][version]$LatestVersion)
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    if($errors.Count){return [pscustomobject]@{Text=$Text;Changes=[string[]]@()}}
    $newline=if($Text.Contains("`r`n")){"`r`n"}else{"`n"}
    # The last line has no line break yet.
    $open=$Text.Length -and !$Text.EndsWith("`n")
    $minimum=[version]::new($LatestVersion.Major,$LatestVersion.Minor)
    $canonical='Set-StrictMode -Version Latest'
    $changes=[Collections.Generic.List[string]]::new()
    # Each edit replaces Length characters at Offset. Edits never overlap, and the ones that share an offset are
    # insertions written in the order they were added: the requirement before the declaration.
    $edits=[Collections.Generic.List[object]]::new()
    $required=$ast.ScriptRequirements?.RequiredPSVersion
    if($null -eq $required){
        $offset=0;$requires='#requires -Version '+$minimum+$newline
        if($Text.StartsWith('#!')){
            $offset=$Text.IndexOf([char]10)+1
            # A #! line without a line break is the whole text: the requirement closes it.
            if(!$offset){$offset=$Text.Length;$requires=$newline+$requires;$open=$false}
        }
        $edits.Add([pscustomobject]@{Offset=$offset;Length=0;Text=$requires})
        $changes.Add('RequiresVersionAdded')
    }elseif($required -lt $minimum){
        foreach($token in $tokens){
            # Only a comment token starts with #requires. The parser takes any prefix of -Version and a colon; a quoted
            # number or one followed by a ; is left as is.
            $match=[regex]::Match($token.Text,'\A#requires\b.*?\s-v[a-z]*(?::\s*|\s+)(\d+(?:\.\d+){0,3})(?!\S)',[Text.RegularExpressions.RegexOptions]::IgnoreCase)
            if($match.Success){$edits.Add([pscustomobject]@{Offset=$token.Extent.StartOffset+$match.Groups[1].Index;Length=$match.Groups[1].Length;Text=[string]$minimum})}
        }
        if($edits.Count){$changes.Add('RequiresVersionRaised')}
    }
    $statements=@(foreach($block in @($ast.BeginBlock,$ast.ProcessBlock,$ast.EndBlock)){if($block){$block.Statements}})
    $executable=@($statements|Where-Object {$_ -isnot [Management.Automation.Language.FunctionDefinitionAst]})
    if(!$executable.Count -or $executable[0].Extent.Text -cne $canonical){
        if($executable.Count){
            $start=$executable[0].Extent.StartOffset
            # A statement never starts with a line break, so the search may start on its first character.
            $lineStart=$Text.LastIndexOf([char]10,$start)+1
            $prefix=$Text.Substring($lineStart,$start-$lineStart)
            $indent=if($prefix.Trim().Length){''}else{$prefix}
            $edits.Add([pscustomobject]@{Offset=$start;Length=0;Text=$canonical+$newline+$indent})
        }else{
            $tail=if($open){$newline}else{''}
            $edits.Add([pscustomobject]@{Offset=$Text.Length;Length=0;Text=$tail+$canonical+$newline})
        }
        $moved=$false
        foreach($statement in @($executable|Where-Object {$_.Extent.Text -ceq $canonical})){
            $start=$statement.Extent.StartOffset
            $lineStart=$Text.LastIndexOf([char]10,$start)+1
            $lineEnd=$Text.IndexOf([char]10,$start)+1
            if(!$lineEnd){$lineEnd=$Text.Length}
            # The line holds this exact declaration, so only its other characters can differ.
            if($Text.Substring($lineStart,$lineEnd-$lineStart).Trim() -ne $canonical){continue}
            $edits.Add([pscustomobject]@{Offset=$lineStart;Length=$lineEnd-$lineStart;Text=''})
            $moved=$true
        }
        $changes.Add($(if($moved){'StrictModeMoved'}else{'StrictModeAdded'}))
    }
    $builder=[Text.StringBuilder]::new()
    $cursor=0
    foreach($edit in @($edits|Sort-Object -Property Offset -Stable)){
        [void]$builder.Append($Text,$cursor,$edit.Offset-$cursor).Append($edit.Text)
        $cursor=$edit.Offset+$edit.Length
    }
    [void]$builder.Append($Text,$cursor,$Text.Length-$cursor)
    [pscustomobject]@{Text=$builder.ToString();Changes=[string[]]$changes.ToArray()}
}

function Invoke-QuietScriptSyncPowerShellStrictness {
    <#
    .SYNOPSIS
    Makes every PowerShell script and module of a workspace require the latest stable PowerShell and set strict mode first.
    .DESCRIPTION
    Rewrites each non-compliant source with ConvertTo-QuietStrictPowerShellSource, keeping its byte order mark and its
    line breaks. Without Apply it writes nothing and throws PowerShellStrictnessNonCompliant: <path>; ... when a source
    would change. With Apply each write goes through ShouldProcess, so -WhatIf previews every file. Never rewritten:
    an excluded path, a link, a source over MaxBytes, one that is not UTF-8 or does not parse. Returns
    {Check, Files, Updated, Pending, Excluded, Remaining, State}: Updated holds the written paths, Pending the paths a
    preview or a refusal left unwritten, Remaining every violation that stays once the rewrites are made, State is
    Updated, Preview or UpToDate. Error: PowerShellStrictnessExcludeUnknown: <path> for an excluded path that is no
    inspected source.
    .PARAMETER WorkspaceRoot
    Checkout to rewrite; defaults to the repository that holds this library.
    .PARAMETER Apply
    Writes the rewritten sources.
    .PARAMETER Exclude
    Workspace-relative paths, with forward slashes, never rewritten.
    .PARAMETER MaxBytes
    Largest source read.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$WorkspaceRoot=[IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..','..')),[switch]$Apply,[string[]]$Exclude=@(),[ValidateRange(1,[int]::MaxValue)][int]$MaxBytes=8MB)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    $latest=Get-QuietPowerShellLatestVersion -WorkspaceRoot $root
    $files=@(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest -MaxBytes $MaxBytes)
    $known=[Collections.Generic.HashSet[string]]::new([string[]]@($files|ForEach-Object {$_.Path}),[StringComparer]::Ordinal)
    $unknown=@($Exclude|Where-Object {!$known.Contains($_)})
    $skipped=[Collections.Generic.HashSet[string]]::new($Exclude,[StringComparer]::Ordinal)
    if($unknown.Count){throw ('PowerShellStrictnessExcludeUnknown: '+($unknown -join '; '))}
    $encoding=[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback)
    $updated=[Collections.Generic.List[string]]::new();$pending=[Collections.Generic.List[string]]::new()
    $excluded=[Collections.Generic.List[string]]::new();$remaining=[Collections.Generic.List[string]]::new()
    foreach($file in $files){
        if(!$file.Violations.Count){continue}
        $violations=$file.Violations
        if($skipped.Contains($file.Path)){$excluded.Add($file.Path)}
        # A source that does not parse is read too: the rewrite returns it unchanged.
        elseif(!@($violations|Where-Object {$_ -in @('LinkRejected','SourceTooLarge','EncodingInvalid')}).Count){
            $path=[IO.Path]::Combine($root,$file.Path)
            $bytes=[IO.File]::ReadAllBytes($path)
            $bom=[BitConverter]::ToString($bytes,0,[Math]::Min(3,$bytes.Length)) -eq 'EF-BB-BF'
            $skip=if($bom){3}else{0}
            $version=Get-QuietPowerShellSourceVersion -Path $file.Path -LatestVersion $latest
            $rewrite=ConvertTo-QuietStrictPowerShellSource -Text $encoding.GetString($bytes,$skip,$bytes.Length-$skip) -LatestVersion $version
            $violations=Get-QuietPowerShellSourceStrictness -Text $rewrite.Text -LatestVersion $version
            if($rewrite.Changes.Count){
                if($Apply -and $PSCmdlet.ShouldProcess($path,'Rewrite the PowerShell source: '+($rewrite.Changes -join ', '))){
                    [IO.File]::WriteAllText($path,$rewrite.Text,[Text.UTF8Encoding]::new($bom))
                    $updated.Add($file.Path)
                }else{$pending.Add($file.Path)}
            }
        }
        foreach($violation in $violations){$remaining.Add($file.Path+': '+$violation)}
    }
    if(!$Apply -and $pending.Count){throw ('PowerShellStrictnessNonCompliant: '+($pending -join '; '))}
    $state=if($updated.Count){'Updated'}elseif($pending.Count){'Preview'}else{'UpToDate'}
    [pscustomobject]@{Check='PowerShellStrictness';Files=$files.Count;Updated=[string[]]$updated.ToArray();Pending=[string[]]$pending.ToArray();Excluded=[string[]]$excluded.ToArray();Remaining=[string[]]$remaining.ToArray();State=$state}
}

Export-ModuleMember -Function ConvertTo-QuietStrictPowerShellSource,Get-QuietPowerShellLatestVersion,Get-QuietPowerShellSourceStrictness,Get-QuietPowerShellSourceVersion,Get-QuietPowerShellStrictness,Invoke-QuietScriptSyncPowerShellStrictness,Test-QuietPowerShellStrictness
