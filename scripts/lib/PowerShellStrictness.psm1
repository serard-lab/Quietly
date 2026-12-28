#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'AstSearch.psm1')) -DisableNameChecking -ErrorAction Stop

function Test-QuietPowerShellStrictness {
    <#
    .SYNOPSIS
    Requires strict mode first, the latest stable PowerShell, Stop in entry points, no member name passed to ForEach-Object and no code in the script blocks that PowerShell calls, in every script and module.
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
    LatestVersion is accepted), on its first line and alone there, and declares Set-StrictMode -Version Latest on its
    second line, starting at its first column, as its first statement: no function definition, comment or blank line
    before it. A param block, a using statement or a named block (begin, process, end, clean, dynamicparam) must come
    before any statement, so a source that has one declares it as its first statement after them instead. An entry
    point that declares a param block also assigns 'Stop' to $ErrorActionPreference in a top-level statement. No source
    passes a member name to ForEach-Object: under -WhatIf, ForEach-Object Name outputs nothing. A block that PowerShell
    calls itself (dynamicparam, ArgumentCompleter, ValidateScript, Register-ArgumentCompleter) is one call to a named
    function, after the import of its library in an entry point: no test can call such a block alone. Returns the violations
    in this order, or an empty array: SyntaxInvalid, alone, when the text does not parse; RequiresVersionMissing,
    RequiresVersionOutdated <declared> < <expected> or RequiresVersionAhead <declared> > <latest>; RequiresLineMisplaced
    when a requirement exists but the first line is not exactly #requires -Version <version>; StrictModeMissing or
    StrictModeLate; then StrictModeOverridden line <n> for every other Set-StrictMode command, at any depth, since it
    may lower or turn off strict mode; then ErrorActionNotStopped; then MemberForEach line <n> for every
    ForEach-Object, % or foreach command, at any depth, that binds MemberName; then InlineBlock line <n> for every block
    called by PowerShell, at any depth, that holds code: see Test-QuietDelegatingBlock.
    .PARAMETER Text
    Source text of a .ps1 or .psm1 file.
    .PARAMETER LatestVersion
    Latest stable PowerShell version, as Get-QuietPowerShellLatestVersion returns it.
    .PARAMETER EntryPoint
    The text is a script that runs on its own: a .ps1 file other than a Pester file. Without a param block it is a part
    that another source dot-sources, where an error preference would leak into the caller, and the rule does not apply.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][version]$LatestVersion,[switch]$EntryPoint)
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    if($errors.Count){return ,[string[]]@('SyntaxInvalid')}
    $violations=[Collections.Generic.List[string]]::new()
    $minimum=[version]::new($LatestVersion.Major,$LatestVersion.Minor)
    $required=$ast.ScriptRequirements?.RequiredPSVersion
    if($null -eq $required){$violations.Add('RequiresVersionMissing')}
    elseif($required -lt $minimum){$violations.Add('RequiresVersionOutdated '+$required+' < '+$minimum)}
    elseif($required -gt $LatestVersion){$violations.Add('RequiresVersionAhead '+$required+' > '+$LatestVersion)}
    if($null -ne $required -and !(Test-QuietRequiresFirstLine -Tokens $tokens)){$violations.Add('RequiresLineMisplaced')}
    $statements=@(Get-QuietTopLevelStatement -Ast $ast)
    if(!@($statements|Where-Object {$_.Extent.Text -ceq 'Set-StrictMode -Version Latest'}).Count){$violations.Add('StrictModeMissing')}
    elseif(!(Test-QuietStrictModePlaced -Ast $ast)){$violations.Add('StrictModeLate')}
    foreach($command in Find-QuietAst -Ast $ast -Type ([Management.Automation.Language.CommandAst])){
        if($command.GetCommandName() -match '(?:\A|\\)Set-StrictMode\z' -and $command.Extent.Text -cnotmatch '\ASet-StrictMode -Version Latest\z'){$violations.Add('StrictModeOverridden line '+$command.Extent.StartLineNumber)}
    }
    if($EntryPoint -and $ast.ParamBlock -and !@($statements|Where-Object {Test-QuietErrorActionStop $_}).Count){$violations.Add('ErrorActionNotStopped')}
    foreach($member in @(Get-QuietMemberForEach $ast)){$violations.Add('MemberForEach line '+$member.Command.Extent.StartLineNumber)}
    foreach($block in @(Get-QuietHostBlock $ast)){
        # A function reaches the others of its source; an entry point holds none, so its blocks import a library.
        $import=$EntryPoint -and $ast.ParamBlock -and !$block.InFunction
        if(!(Test-QuietDelegatingBlock -Block $block -Import:$import)){$violations.Add('InlineBlock line '+$block.Block.Extent.StartLineNumber)}
    }
    ,[string[]]$violations.ToArray()
}

function Get-QuietTopLevelStatement {
    <#
    .SYNOPSIS
    Returns the top-level statements of a parsed source in block order (begin, process, end), without the param block
    and the using statements.
    .PARAMETER Ast
    Parsed source.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Management.Automation.Language.ScriptBlockAst]$Ast)
    foreach($block in @($Ast.BeginBlock,$Ast.ProcessBlock,$Ast.EndBlock)){if($block){$block.Statements}}
}

function Test-QuietStrictModeOnSecondLine {
    <#
    .SYNOPSIS
    Tells whether a parsed source declares strict mode on its second line: it has no param block, using statement or
    named block, which PowerShell requires before any statement.
    .PARAMETER Ast
    Parsed source.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][Management.Automation.Language.ScriptBlockAst]$Ast)
    $null -eq $Ast.ParamBlock -and !$Ast.UsingStatements.Count -and $null -eq $Ast.DynamicParamBlock -and
        $null -eq $Ast.BeginBlock -and $null -eq $Ast.ProcessBlock -and $null -eq $Ast.CleanBlock -and
        ($null -eq $Ast.EndBlock -or $Ast.EndBlock.Unnamed)
}

function Test-QuietStrictModePlaced {
    <#
    .SYNOPSIS
    Tells whether the first top-level statement of a parsed source is Set-StrictMode -Version Latest, at the start of
    its second line unless a param block, a using statement or a named block comes first.
    .PARAMETER Ast
    Parsed source.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][Management.Automation.Language.ScriptBlockAst]$Ast)
    $first=Get-QuietTopLevelStatement -Ast $Ast|Select-Object -First 1
    if($null -eq $first -or $first.Extent.Text -cne 'Set-StrictMode -Version Latest'){return $false}
    !(Test-QuietStrictModeOnSecondLine -Ast $Ast) -or ($first.Extent.StartLineNumber -eq 2 -and $first.Extent.StartColumnNumber -eq 1)
}

function Test-QuietRequiresFirstLine {
    <#
    .SYNOPSIS
    Tells whether the first line of a parsed source is one comment, exactly #requires -Version Major.Minor or
    Major.Minor.Patch.
    .PARAMETER Tokens
    Tokens of the source, as the parser returns them; the last one ends the input.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][Management.Automation.Language.Token[]]$Tokens)
    # Only a comment starts with #, and a # comment runs to the end of its line.
    $Tokens[0].Extent.StartOffset -eq 0 -and $Tokens[0].Text -cmatch '\A#requires -Version \d+\.\d+(?:\.\d+)?\z'
}

function Test-QuietErrorActionStop {
    <#
    .SYNOPSIS
    Tells whether one statement assigns 'Stop' to $ErrorActionPreference, as a string or as the ActionPreference value.
    .PARAMETER Statement
    Parsed statement.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][Management.Automation.Language.Ast]$Statement)
    $Statement.Extent.Text -match '\A\$ErrorActionPreference\s*=\s*(?:''Stop''|"Stop"|\[(?:System\.)?Management\.Automation\.ActionPreference\]::Stop)\z'
}

function Get-QuietMemberForEach {
    <#
    .SYNOPSIS
    Finds every ForEach-Object command of a parsed source that binds MemberName or cannot be bound, at any depth, in source order.
    .DESCRIPTION
    Matches ForEach-Object, a module-qualified ForEach-Object and the % and foreach aliases, binds each one statically,
    without running anything, and returns {Command, Binding} for those that bind MemberName. The static binder throws on
    some calls, such as an unknown parameter written twice: Binding is then null. Such a call either passes a member name,
    whose method gets the other words as text, or is refused when it runs.
    .PARAMETER Ast
    Parsed source.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Management.Automation.Language.Ast]$Ast)
    foreach($command in Find-QuietAst -Ast $Ast -Type ([Management.Automation.Language.CommandAst])){
        if($command.GetCommandName() -notmatch '(?:\A|\\)(?:ForEach-Object|%|foreach)\z'){continue}
        $binding=try{[Management.Automation.Language.StaticParameterBinder]::BindCommand($command,$true)}catch{$null}
        if(!$binding -or $binding.BoundParameters.ContainsKey('MemberName')){[pscustomobject]@{Command=$command;Binding=$binding}}
    }
}

function Get-QuietHostBlock {
    <#
    .SYNOPSIS
    Finds every script block of a parsed source that PowerShell itself calls, at any depth, in source order.
    .DESCRIPTION
    Those are the dynamicparam blocks and the script blocks written in an ArgumentCompleter or ValidateScript attribute or
    in a Register-ArgumentCompleter command. Returns {Block, Statements, InFunction}: InFunction tells whether a function
    holds the block. A block that such a command takes from a variable is not found.
    .PARAMETER Ast
    Parsed source.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Management.Automation.Language.Ast]$Ast)
    # Loops, not pipelines: a workspace holds tens of thousands of commands.
    $holders=@(
        foreach($attribute in Find-QuietAst -Ast $Ast -Type ([Management.Automation.Language.AttributeAst])){if($attribute.TypeName.FullName -match '(?:\A|\.)(?:ArgumentCompleter|ValidateScript)(?:Attribute)?\z'){$attribute}}
        foreach($command in Find-QuietAst -Ast $Ast -Type ([Management.Automation.Language.CommandAst])){if($command.GetCommandName() -match '(?:\A|\\)Register-ArgumentCompleter\z'){$command}}
    )
    $blocks=@(
        # PSMutant-Equivalent: $script.DynamicParamBlock -> $true: a script block without a dynamicparam block would add a null, and Sort-Object, which alone reads this list, drops every null.
        foreach($script in Find-QuietAst -Ast $Ast -Type ([Management.Automation.Language.ScriptBlockAst])){if($script.DynamicParamBlock){$script.DynamicParamBlock}}
        foreach($holder in $holders){foreach($expression in Find-QuietAst -Ast $holder -Type ([Management.Automation.Language.ScriptBlockExpressionAst]) -TopLevel){$expression.ScriptBlock}}
    )
    foreach($block in @($blocks|Sort-Object -Property {$_.Extent.StartOffset})){
        $owner=$block.Parent
        while($owner -and $owner -isnot [Management.Automation.Language.FunctionDefinitionAst]){$owner=$owner.Parent}
        $statements=if($block -is [Management.Automation.Language.NamedBlockAst]){$block.Statements}else{Get-QuietTopLevelStatement -Ast $block}
        [pscustomobject]@{Block=$block;Statements=@($statements);InFunction=$null -ne $owner}
    }
}

function Test-QuietDelegatingBlock {
    <#
    .SYNOPSIS
    Tells whether a block that Get-QuietHostBlock returns is one call to a named function, and nothing else.
    .DESCRIPTION
    The function has a Verb-Noun name, module-qualified or not; the block of an entry point imports its library first, with
    Import-Module. An argument passes a value on: a variable, a constant, a list of them or a path computed with a member of
    [IO.Path]. Anything else that computes or decides is code: another command or statement, a member or index access, an
    operator, a condition, a cast, a nested script block, an expandable string or a redirection.
    .PARAMETER Block
    {Block, Statements, InFunction} to inspect.
    .PARAMETER Import
    The block must import the library of its function first; without this switch it must not.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)]$Block,[switch]$Import)
    $commands=@(Find-QuietAst -Ast $Block.Block -Type ([Management.Automation.Language.CommandAst]))
    $names=@($commands|ForEach-Object {$_.GetCommandName()})
    $expected=if($Import){2}else{1}
    $plain=@(
        [Management.Automation.Language.ScriptBlockAst],[Management.Automation.Language.NamedBlockAst]
        [Management.Automation.Language.ParamBlockAst],[Management.Automation.Language.ParameterAst],[Management.Automation.Language.TypeConstraintAst]
        [Management.Automation.Language.PipelineAst],[Management.Automation.Language.CommandAst],[Management.Automation.Language.CommandParameterAst]
        [Management.Automation.Language.CommandExpressionAst],[Management.Automation.Language.ParenExpressionAst],[Management.Automation.Language.ArrayLiteralAst]
        [Management.Automation.Language.VariableExpressionAst],[Management.Automation.Language.ConstantExpressionAst],[Management.Automation.Language.StringConstantExpressionAst]
        [Management.Automation.Language.TypeExpressionAst]
    )
    $code=@(foreach($node in Find-QuietAst -Ast $Block.Block -Type ([Management.Automation.Language.Ast])){
        $path=$node -is [Management.Automation.Language.MemberExpressionAst] -and $node.Expression.Extent.Text -match '\A\[(?:System\.)?IO\.Path\]\z'
        if(!$path -and $node.GetType() -notin $plain){$node}
    })
    # Each statement is exactly one command, and no argument holds another one.
    $written=[string[]]@($Block.Statements|ForEach-Object {$_.Extent.Text})
    $called=[string[]]@($commands|ForEach-Object {$_.Extent.Text})
    [Linq.Enumerable]::SequenceEqual($written,$called) -and $names.Count -eq $expected -and
        (!$Import -or $names[0] -match '\A(?:[\w.]+\\)?Import-Module\z') -and
        $names[-1] -match '\A(?:[\w.]+\\)?(?!Import-Module\z)[a-z]+-\w+\z' -and !$code.Count
}

function Get-QuietPowerShellStrictness {
    <#
    .SYNOPSIS
    Inspects every PowerShell script and module of a workspace, without executing any, and returns one result per file.
    .DESCRIPTION
    Returns {Path, Violations} for each .ps1 and .psm1 file, whatever the case of its extension, in ordinal order of
    Path, which is relative with forward slashes. Violations come from Get-QuietPowerShellSourceStrictness, or are one
    of LinkRejected (a linked file or directory, never followed), SourceTooLarge (over MaxBytes) and EncodingInvalid
    (not UTF-8). The walk skips what Git ignores or does not own: the directories .git, .cache, .claude_tmp, .tmp, .dotnet,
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
    $pruned=@('.git','.cache','.claude_tmp','.tmp','.dotnet','.vs','.vagrant','.artifacts','artifacts','shards','bin','obj','node_modules','third_party')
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
                try{Get-QuietPowerShellSourceStrictness -Text ([IO.File]::ReadAllText($item.FullName,$encoding)) -LatestVersion (Get-QuietPowerShellSourceVersion -Path $relative -LatestVersion $LatestVersion) -EntryPoint:(Test-QuietPowerShellEntryPoint $relative)}
                catch [Text.DecoderFallbackException]{'EncodingInvalid'}
            }
            $results[$relative]=[pscustomobject]@{Path=$relative;Violations=[string[]]@($violations)}
        }
    }
    $results.Values
}

function Test-QuietPowerShellEntryPoint {
    <#
    .SYNOPSIS
    Tells whether a workspace source runs on its own: a .ps1 file, whatever the case of its extension, but not a Pester file.
    .PARAMETER Path
    Workspace-relative path, with forward slashes.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path)
    $Path -match '\.ps1\z' -and $Path -notmatch '\.Tests\.ps1\z'
}

function ConvertTo-QuietStrictPowerShellSource {
    <#
    .SYNOPSIS
    Rewrites one PowerShell source text so that it requires the latest stable PowerShell on its first line and sets strict mode on its second.
    .DESCRIPTION
    Returns {Text, Changes}. Changes holds, in this order, RequiresVersionAdded or RequiresVersionRaised, then
    RequiresLineRewritten, then StrictModeAdded or StrictModeMoved, then ErrorActionAdded, then MemberForEachReplaced;
    when it is empty, Text is the input. Four passes, each on the text the previous one returned, parsed again:
    1. Requirement. A missing one becomes the first line, #requires -Version Major.Minor. A requirement comment that
       holds only the version, alone on its line, becomes exactly #requires -Version <version> on the first line, moved
       there if it was elsewhere (RequiresLineRewritten), raised to Major.Minor if older (RequiresVersionRaised). An
       older requirement among other ones, or repeated, is raised in place; its line is left to a person.
    2. Strict mode. Set-StrictMode -Version Latest goes on the second line, when the first line is blank or one comment,
       or, in a source with a param block, a using statement or a named block, before its first statement, with that
       statement's indentation, or at the end when there is none and no named block. A canonical declaration elsewhere,
       alone on its line, is removed (StrictModeMoved).
    3. Error preference. An entry point with a param block and no top-level $ErrorActionPreference='Stop' gets that
       assignment on the line after the declaration.
    4. ForEach-Object. Each one that binds MemberName alone, to one name without wildcards, becomes
       ForEach-Object {$_.Name}, the name quoted unless it is an identifier; a public method of System.Object (ToString,
       GetType, GetHashCode, Equals, in any case) becomes a call, ForEach-Object {$_.ToString()}. Any other name is read
       as a property: review the rewrite of a method that only some types have.
    Inserted line breaks follow the source: CRLF when it holds one, LF otherwise.
    Left unchanged: a text that does not parse, a text that starts with #! (its first line cannot hold the
    requirement), code in a block that PowerShell calls, which a person moves into a function, the strict mode of a source whose named blocks (dynamicparam, begin, process, end, clean) hold no
    statement, a requirement newer than LatestVersion, an older one whose number is quoted or followed by a
    semicolon, every other Set-StrictMode command, and a ForEach-Object with an ArgumentList, a wildcard or a name that
    is not a constant. Edits fall on line, statement and argument boundaries and inside #requires comments only, so a
    parsed source still parses.
    .PARAMETER Text
    Source text of a .ps1 or .psm1 file.
    .PARAMETER LatestVersion
    Latest stable PowerShell version, as Get-QuietPowerShellLatestVersion returns it.
    .PARAMETER EntryPoint
    The text is a script that runs on its own, as Get-QuietPowerShellSourceStrictness defines it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][version]$LatestVersion,[switch]$EntryPoint)
    $tokens=$null;$errors=$null
    $null=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    if($errors.Count -or $Text.StartsWith('#!')){return [pscustomobject]@{Text=$Text;Changes=[string[]]@()}}
    $newline=if($Text.Contains("`r`n")){"`r`n"}else{"`n"}
    $changes=[Collections.Generic.List[string]]::new()
    $rewritten=Edit-QuietRequiresLine -Text $Text -LatestVersion $LatestVersion -Newline $newline -Changes $changes
    $rewritten=Edit-QuietStrictModeLine -Text $rewritten -Newline $newline -Changes $changes
    if($EntryPoint){$rewritten=Edit-QuietErrorActionLine -Text $rewritten -Newline $newline -Changes $changes}
    $rewritten=Edit-QuietMemberForEach -Text $rewritten -Changes $changes
    [pscustomobject]@{Text=$rewritten;Changes=[string[]]$changes.ToArray()}
}

function Edit-QuietSourceText {
    <#
    .SYNOPSIS
    Applies edits to a text and returns the result.
    .PARAMETER Text
    Text to edit.
    .PARAMETER Edits
    {Offset, Length, Text} edits that never overlap. Edits that share an offset are insertions, written in the order
    of the list, except that a removal at that offset comes after them.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Edits)
    $builder=[Text.StringBuilder]::new()
    $cursor=0
    foreach($edit in @($Edits|Sort-Object -Property Offset -Stable)){
        [void]$builder.Append($Text,$cursor,$edit.Offset-$cursor).Append($edit.Text)
        $cursor=$edit.Offset+$edit.Length
    }
    [void]$builder.Append($Text,$cursor,$Text.Length-$cursor)
    $builder.ToString()
}

function Edit-QuietRequiresLine {
    <#
    .SYNOPSIS
    First pass of ConvertTo-QuietStrictPowerShellSource: puts #requires -Version <version> alone on the first line.
    .PARAMETER Text
    Source text that parses.
    .PARAMETER LatestVersion
    Version that the source must require.
    .PARAMETER Newline
    Line break of the source.
    .PARAMETER Changes
    Changes of the rewrite, to which this pass adds its own.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][version]$LatestVersion,[Parameter(Mandatory)][string]$Newline,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Changes)
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    $minimum=[version]::new($LatestVersion.Major,$LatestVersion.Minor)
    $required=$ast.ScriptRequirements?.RequiredPSVersion
    if($null -eq $required){
        $Changes.Add('RequiresVersionAdded')
        return '#requires -Version '+$minimum+$Newline+$Text
    }
    if($required -gt $LatestVersion){return $Text}
    $raised=$required -lt $minimum
    # The parser takes any prefix of -Version and a colon; a quoted number or one followed by a ; is left as is.
    # Only a comment starts with #.
    $found=@(foreach($token in $tokens){
        $match=[regex]::Match($token.Text,'\A#requires\b.*?\s-v[a-z]*(?::\s*|\s+)(\d+(?:\.\d+){0,3})(?!\S)',[Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if($match.Success){[pscustomobject]@{Token=$token;Version=$match.Groups[1]}}
    })
    # PSMutant-Equivalent: 0 -> (-1): the list holds exactly one requirement here, so its last item is its first.
    $item=if($found.Count -eq 1){$found[0]}
    $lone=$null -ne $item -and $item.Token.Text -match '\A#requires\s+-v[a-z]*(?::\s*|\s+)\d+(?:\.\d+){0,3}\s*\z'
    if($lone){
        $start=$item.Token.Extent.StartOffset
        # The comment starts with #, so the search for the line break before it may start on its first character.
        $lineStart=$Text.LastIndexOf([char]10,$start)+1
        $lone=!$Text.Substring($lineStart,$start-$lineStart).Trim().Length
    }
    if(!$lone){
        if(!$raised){return $Text}
        $edits=@(foreach($item in $found){[pscustomobject]@{Offset=$item.Token.Extent.StartOffset+$item.Version.Index;Length=$item.Version.Length;Text=[string]$minimum}})
        if($edits.Count){$Changes.Add('RequiresVersionRaised')}
        return Edit-QuietSourceText -Text $Text -Edits $edits
    }
    $token=$item.Token
    $declared=$item.Version.Value
    # A current version of two or three numbers is kept as written.
    # PSMutant-Equivalent: -cmatch -> -match: the pattern holds digits and dots only, which have no case.
    $kept=!$raised -and $declared -cmatch '\A\d+\.\d+(?:\.\d+)?\z'
    $version=if($kept){$declared}else{[string]$minimum}
    $line='#requires -Version '+$version
    if($raised){$Changes.Add('RequiresVersionRaised')}
    # A raise alone keeps the first line and its spelling; anything else rewrites the line. An exact first line
    # comes back unchanged, with no change named.
    if($token.Extent.StartOffset -ne 0 -or $token.Text -cne ('#requires -Version '+$declared) -or (!$raised -and !$kept)){$Changes.Add('RequiresLineRewritten')}
    # The requirement's line is replaced by the new one; a requirement that ends the text gains a line break, which the
    # strict mode line that always follows it needs.
    $lineEnd=$Text.IndexOf([char]10,$token.Extent.EndOffset)+1
    if(!$lineEnd){$lineEnd=$Text.Length}
    $line+$Newline+$Text.Remove($lineStart,$lineEnd-$lineStart)
}

function Edit-QuietStrictModeLine {
    <#
    .SYNOPSIS
    Second pass of ConvertTo-QuietStrictPowerShellSource: declares Set-StrictMode -Version Latest where Test-QuietStrictModePlaced expects it.
    .DESCRIPTION
    On the second line when the first line is blank or one comment; a source whose first line holds anything else is
    left as it is. Before the first statement, with its indentation, or at the end, in a source with a param block, a
    using statement or a named block; a source whose named blocks hold no statement is left as it is.
    .PARAMETER Text
    Source text that parses.
    .PARAMETER Newline
    Line break of the source.
    .PARAMETER Changes
    Changes of the rewrite, to which this pass adds its own.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][string]$Newline,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Changes)
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    if(Test-QuietStrictModePlaced -Ast $ast){return $Text}
    $canonical='Set-StrictMode -Version Latest'
    $statements=@(Get-QuietTopLevelStatement -Ast $ast)
    $edits=[Collections.Generic.List[object]]::new()
    if(Test-QuietStrictModeOnSecondLine -Ast $ast){
        $kind=[Management.Automation.Language.TokenKind]
        $first=$tokens[0]
        $single=$first.Kind -eq $kind::NewLine -or ($first.Kind -eq $kind::Comment -and $first.Extent.StartOffset -eq 0 -and $tokens[1].Kind -in @($kind::NewLine,$kind::EndOfInput))
        if(!$single){return $Text}
        $break=$Text.IndexOf([char]10)
        $edits.Add($(if($break -lt 0){[pscustomobject]@{Offset=$Text.Length;Length=0;Text=$Newline+$canonical+$Newline}}else{[pscustomobject]@{Offset=$break+1;Length=0;Text=$canonical+$Newline}}))
    }elseif($statements.Count){
        $start=$statements[0].Extent.StartOffset
        # A statement never starts with a line break, so the search may start on its first character.
        $lineStart=$Text.LastIndexOf([char]10,$start)+1
        $prefix=$Text.Substring($lineStart,$start-$lineStart)
        $indent=if($prefix.Trim().Length){''}else{$prefix}
        $edits.Add([pscustomobject]@{Offset=$start;Length=0;Text=$canonical+$Newline+$indent})
    }else{
        # Statements after a named block do not parse: a source whose named blocks hold no statement is left to a person.
        if(@($ast.DynamicParamBlock,$ast.BeginBlock,$ast.ProcessBlock,$ast.EndBlock,$ast.CleanBlock).Where({$_ -and !$_.Unnamed}).Count){return $Text}
        # The last line has no line break yet.
        $tail=if($Text.Length -and !$Text.EndsWith("`n")){$Newline}else{''}
        $edits.Add([pscustomobject]@{Offset=$Text.Length;Length=0;Text=$tail+$canonical+$Newline})
    }
    $moved=$false
    foreach($statement in @($statements|Where-Object {$_.Extent.Text -ceq $canonical})){
        $start=$statement.Extent.StartOffset
        $lineStart=$Text.LastIndexOf([char]10,$start)+1
        $lineEnd=$Text.IndexOf([char]10,$start)+1
        if(!$lineEnd){$lineEnd=$Text.Length}
        # The line holds this exact declaration, so only its other characters can differ.
        if($Text.Substring($lineStart,$lineEnd-$lineStart).Trim() -ne $canonical){continue}
        $edits.Add([pscustomobject]@{Offset=$lineStart;Length=$lineEnd-$lineStart;Text=''})
        $moved=$true
    }
    $Changes.Add($(if($moved){'StrictModeMoved'}else{'StrictModeAdded'}))
    Edit-QuietSourceText -Text $Text -Edits $edits.ToArray()
}

function Edit-QuietErrorActionLine {
    <#
    .SYNOPSIS
    Third pass of ConvertTo-QuietStrictPowerShellSource: makes an entry point with a param block stop on errors, on the line after its strict mode declaration.
    .PARAMETER Text
    Source text of an entry point, which parses.
    .PARAMETER Newline
    Line break of the source.
    .PARAMETER Changes
    Changes of the rewrite, to which this pass adds its own.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][string]$Newline,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Changes)
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    $statements=@(Get-QuietTopLevelStatement -Ast $ast)
    if(!$ast.ParamBlock -or @($statements|Where-Object {Test-QuietErrorActionStop $_}).Count){return $Text}
    # With a param block, the second pass declared strict mode first, unless it left a source without statements alone.
    if(!$statements.Count){return $Text}
    $start=$statements[0].Extent.StartOffset
    $lineStart=$Text.LastIndexOf([char]10,$start)+1
    $prefix=$Text.Substring($lineStart,$start-$lineStart)
    $indent=if($prefix.Trim().Length){''}else{$prefix}
    $Changes.Add('ErrorActionAdded')
    $Text.Insert($statements[0].Extent.EndOffset,$Newline+$indent+'$ErrorActionPreference=''Stop''')
}

function Edit-QuietMemberForEach {
    <#
    .SYNOPSIS
    Fourth pass of ConvertTo-QuietStrictPowerShellSource: replaces each member name passed to ForEach-Object with a script block.
    .PARAMETER Text
    Source text that parses.
    .PARAMETER Changes
    Changes of the rewrite, to which this pass adds its own.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Changes)
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    $edits=[Collections.Generic.List[object]]::new()
    foreach($member in @(Get-QuietMemberForEach $ast)){
        if(!$member.Binding){continue}
        $bound=$member.Binding.BoundParameters
        $value=$bound['MemberName'].Value
        if($bound.ContainsKey('ArgumentList') -or $value -isnot [Management.Automation.Language.StringConstantExpressionAst] -or [WildcardPattern]::ContainsWildcardCharacters($value.Value)){continue}
        # PSMutant-Equivalent: -cmatch -> -match: the classes list both cases of every letter, so ignoring case accepts the same names.
        $access=if($value.Value -cmatch '\A[A-Za-z_][A-Za-z0-9_]*\z'){$value.Value}else{"'"+$value.Value.Replace("'","''")+"'"}
        # ForEach-Object calls a method of that name; every object has the public methods of System.Object.
        if($value.Value -in @('ToString','GetType','GetHashCode','Equals')){$access+='()'}
        # An explicit -MemberName goes away with its value, which a colon may join to it.
        $start=$value.Extent.StartOffset
        $elements=@($member.Command.CommandElements)
        # PSMutant-Equivalent: 1 -> 0: the first element names the command and is never a parameter, so the loop skips it either way.
        for($index=1;$index -lt $elements.Count;$index++){
            $element=$elements[$index]
            if($element -isnot [Management.Automation.Language.CommandParameterAst] -or !$element.ParameterName -or !'MemberName'.StartsWith($element.ParameterName,[StringComparison]::OrdinalIgnoreCase)){continue}
            $next=if($index+1 -lt $elements.Count){$elements[$index+1]}else{$null}
            if([object]::ReferenceEquals($element.Argument,$value) -or [object]::ReferenceEquals($next,$value)){$start=$element.Extent.StartOffset}
        }
        $edits.Add([pscustomobject]@{Offset=$start;Length=$value.Extent.EndOffset-$start;Text='{$_.'+$access+'}'})
    }
    if(!$edits.Count){return $Text}
    $Changes.Add('MemberForEachReplaced')
    Edit-QuietSourceText -Text $Text -Edits $edits.ToArray()
}

function Invoke-QuietScriptSyncPowerShellStrictness {
    <#
    .SYNOPSIS
    Makes every PowerShell script and module of a workspace require the latest stable PowerShell, set strict mode first, stop on errors when it is an entry point and use script blocks with ForEach-Object.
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
            $entryPoint=Test-QuietPowerShellEntryPoint $file.Path
            $rewrite=ConvertTo-QuietStrictPowerShellSource -Text $encoding.GetString($bytes,$skip,$bytes.Length-$skip) -LatestVersion $version -EntryPoint:$entryPoint
            $violations=Get-QuietPowerShellSourceStrictness -Text $rewrite.Text -LatestVersion $version -EntryPoint:$entryPoint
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
