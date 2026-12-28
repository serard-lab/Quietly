#requires -Version 7.7
Set-StrictMode -Version Latest

function Get-QuietAgentInstructionLimits {
    <#
    .SYNOPSIS
    Returns the size limits of one repository agent instruction file; a larger file holds too many concepts.
    .DESCRIPTION
    MaxLineLength bounds one line, in characters: a longer bullet packs several rules into one.
    #>
    [CmdletBinding()]
    param()
    [pscustomobject]@{MaxLines=120;MaxTokens=1500;MaxLineLength=400}
}

function Get-QuietAgentInstructionFiles {
    <#
    .SYNOPSIS
    Reads AGENTS.md and the flat .agents directory as inert text and returns one measured record per file.
    .DESCRIPTION
    Tokens is an estimate (one token per four characters), not the count of a model tokenizer. Links are the
    workspace-relative targets of the relative Markdown links. Steps counts the numbered list lines and DoneWhen
    tells whether a "## Done when" heading exists, as a procedure requires. LongestLine is the length of the longest
    line, in characters. Routes lists the links found under a "## Scopes", "## Facets" or "## Procedures" heading,
    each with its heading, its target and the patterns its text holds between backticks. Citations lists the
    .ps1, .psm1 and .yml paths named in the text; a name with a placeholder such as <Name>.ps1 or *.ps1 is not one.
    Problems lists the defects of the file itself.
    .PARAMETER WorkspaceRoot
    Checkout or exported staged snapshot holding AGENTS.md.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    $agents=[IO.Path]::Combine($root,'AGENTS.md')
    if(![IO.File]::Exists($agents)){throw 'AgentInstructionsRootMissing'}
    $paths=@($agents)
    $directory=[IO.Path]::Combine($root,'.agents')
    if([IO.Directory]::Exists($directory)){
        $entries=[string[]]@([IO.Directory]::EnumerateFileSystemEntries($directory))
        [Array]::Sort($entries,[StringComparer]::Ordinal)
        $paths+=$entries
    }
    foreach($path in $paths){
        $relative=[IO.Path]::GetRelativePath($root,$path).Split([IO.Path]::DirectorySeparatorChar) -join '/'
        $name=[IO.Path]::GetFileNameWithoutExtension($path)
        $isRoot=$relative -ceq 'AGENTS.md'
        if(!$isRoot -and ($relative -cnotmatch '\A\.agents/[a-z][a-z0-9-]*\.md\z' -or ![IO.File]::Exists($path))){
            [pscustomobject][ordered]@{Path=$relative;Name=$name;Kind='';Scopes=@();Facets=@();Lines=0;Bytes=0;Tokens=0;LongestLine=0;Steps=0;DoneWhen=$false;Links=@();Routes=@();Citations=@();Requirements=@();Explains=@();Problems=@('only flat lower-kebab-case Markdown files are allowed')}
            continue
        }
        $text=[IO.File]::ReadAllText($path)
        $problems=[Collections.Generic.List[string]]::new()
        if($text.Contains("`r")){$problems.Add('CR characters are not allowed; use LF line endings')}
        # PSMutant-Equivalent: -cmatch -> -match: the pattern holds no letter, and \w matches both cases either way.
        if($text -cmatch '(?m)^@[\w.~/]'){$problems.Add('@ imports are not allowed; use a Markdown link')}
        $meta=@{}
        $front=[regex]::Match($text,'\A---\n(?<body>(?:[^\n]*\n)*?)---\n').Groups['body'].Value
        foreach($line in $front.Split("`n",[StringSplitOptions]::RemoveEmptyEntries)){
            $pair=[regex]::Match($line,'\A(?<key>kind|scopes|facets): *(?<value>.*)\z')
            $key=$pair.Groups['key'].Value
            if($pair.Success -and !$meta.ContainsKey($key)){$meta[$key]=$pair.Groups['value'].Value.Split(',').Trim()}
            else{$problems.Add('front matter line is invalid: '+$line)}
        }
        if(!$isRoot){
            foreach($key in 'kind','scopes','facets'){
                if(!$meta.ContainsKey($key)){$problems.Add('front matter key is missing: '+$key)}
            }
        }
        $parent=[IO.Path]::GetDirectoryName($path)
        # The text is cut before each level-two heading, so that a link knows the heading it stands under.
        $found=@(foreach($part in [regex]::Split($text,'(?m)^(?=## )')){
            $section=[regex]::Match($part,'\A## (?<name>Scopes|Facets|Procedures)\b').Groups['name'].Value
            foreach($link in [regex]::Matches($part,'(?:\[(?<label>[^\[\]\n]*))?\]\((?!#|[a-z][a-z0-9+.-]*:)(?<target>[^)#\s\p{Cc}]+)')){
                [pscustomobject]@{
                    Section=$section
                    Target=[IO.Path]::GetRelativePath($root,[IO.Path]::GetFullPath([IO.Path]::Combine($parent,$link.Groups['target'].Value))).Split([IO.Path]::DirectorySeparatorChar) -join '/'
                    Patterns=@([regex]::Matches($link.Groups['label'].Value,'`(?<pattern>[^`]+)`').ForEach({$_.Groups['pattern'].Value}))
                }
            }
        })
        # A character before the name that belongs to a path, a placeholder or a variable means that the name is not a whole path.
        $citations=[string[]]@([regex]::Matches($text,'(?<![\w<>*$./\\-])(?:[\w.-]+/)*[\w.-]+\.(?:ps1|psm1|yml)(?![\w*-]|\.\w)').ForEach({$_.Value}))
        # An absent key pipes $null: the script-block filter drops it with the empty values, where a property filter fails under strict mode.
        [pscustomobject][ordered]@{
            Path=$relative
            Name=$name
            Kind=$isRoot ? 'root' : (@($meta['kind']|Where-Object {$_}) -join ',')
            Scopes=@($meta['scopes']|Where-Object {$_})
            Facets=@($meta['facets']|Where-Object {$_})
            Lines=[regex]::Matches($text,'[^\n]*\n|[^\n]+\z').Count
            Bytes=[IO.FileInfo]::new($path).Length
            Tokens=[int][Math]::Ceiling($text.Length/4)
            # Split always returns one item at least, so Measure-Object always has input.
            LongestLine=[int]($text.Split("`n")|ForEach-Object {$_.Length}|Measure-Object -Maximum).Maximum
            Steps=[regex]::Matches($text,'(?m)^\d+\. ').Count
            DoneWhen=$text -cmatch '(?m)^## Done when$'
            Links=@($found|ForEach-Object {$_.Target})
            Routes=@($found|Where-Object {$_.Section})
            Citations=@([Collections.Generic.SortedSet[string]]::new($citations,[StringComparer]::Ordinal))
            Requirements=@([regex]::Matches($text,'RAC-[A-Z]+-\d{3}')|ForEach-Object {$_.Value}|Sort-Object -Unique)
            Explains=@([regex]::Matches($text,'(?m)^\| (?<id>RAC-[A-Z]+-\d{3}) \|').ForEach({$_.Groups['id'].Value}))
            Problems=$problems.ToArray()
        }
    }
}

function Test-QuietAgentInstructionFiles {
    <#
    .SYNOPSIS
    Validates the decomposition and the size limits of AGENTS.md and .agents/*.md; reports every violation at once.
    .DESCRIPTION
    A workspace without AGENTS.md, .agents and src (an isolated commit fixture) is not applicable. A grouped
    workspace must ship AGENTS.md, so deleting it never turns the check off. When both .agents/workflows.md and
    .github/workflows exist, that file names every workflow file between backticks.
    AGENTS.md routes each file under the heading of its kind, and a route under "## Scopes" names, between
    backticks, scopes that the front matter of its file declares. A cited .ps1, .psm1 or .yml file exists: at that
    path from the root, or under scripts, test/scripts or .github when the citation is the end of its path. A path
    under .claude_tmp/ or .tmp/ names a scratch file and is not checked.
    .PARAMETER WorkspaceRoot
    Checkout or exported staged snapshot to inspect. No file is written.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    if(![IO.File]::Exists([IO.Path]::Combine($root,'AGENTS.md')) -and ![IO.Directory]::Exists([IO.Path]::Combine($root,'.agents')) -and ![IO.Directory]::Exists([IO.Path]::Combine($root,'src'))){
        return [pscustomobject]@{Check='AgentInstructions';Files=0;Tokens=0;State='NotApplicable'}
    }
    $limits=Get-QuietAgentInstructionLimits
    $files=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)
    $facets=@($files|Where-Object Kind -ceq 'facet'|ForEach-Object {$_.Name})
    $explained=@($files|Where-Object Path -ceq '.agents/rac.md'|ForEach-Object {$_.Explains})
    $cited=@($files|Where-Object Path -cne '.agents/rac.md'|ForEach-Object {$_.Requirements})
    # One line per file of the trees where a script or a workflow is cited by the end of its path.
    $lines=[Text.StringBuilder]::new()
    foreach($tree in 'scripts','test/scripts','.github'){
        $directory=[IO.Path]::Combine($root,$tree)
        if(![IO.Directory]::Exists($directory)){continue}
        foreach($path in [IO.Directory]::EnumerateFiles($directory,'*',[IO.SearchOption]::AllDirectories)){
            $null=$lines.Append(([IO.Path]::GetRelativePath($root,$path).Split([IO.Path]::DirectorySeparatorChar) -join '/')).Append("`n")
        }
    }
    $catalog=$lines.ToString()
    $violations=[Collections.Generic.List[string]]::new()
    foreach($file in $files){
        if($file.Lines -gt $limits.MaxLines){$violations.Add($file.Path+': '+$file.Lines+' lines exceed '+$limits.MaxLines+'; split it into smaller concepts')}
        if($file.Tokens -gt $limits.MaxTokens){$violations.Add($file.Path+': about '+$file.Tokens+' tokens exceed '+$limits.MaxTokens+'; split it into smaller concepts')}
        if($file.LongestLine -gt $limits.MaxLineLength){$violations.Add($file.Path+': a line of '+$file.LongestLine+' characters exceeds '+$limits.MaxLineLength+'; give each rule its own bullet')}
        foreach($problem in $file.Problems){$violations.Add($file.Path+': '+$problem)}
        if($file.Problems.Count){continue}
        foreach($link in $file.Links){
            $target=[IO.Path]::Combine($root,$link)
            if(![IO.File]::Exists($target) -and ![IO.Directory]::Exists($target)){$violations.Add($file.Path+': broken link '+$link)}
        }
        foreach($id in $file.Requirements){
            # PSMutant-Equivalent: -cnotin -> -notin: both lists come from case-sensitive matches of RAC-[A-Z]+-\d{3}, so no identifier holds a lowercase letter.
            if($id -cnotin $explained){$violations.Add($file.Path+': '+$id+' is not explained in .agents/rac.md')}
        }
        foreach($citation in $file.Citations){
            if($citation -cnotmatch '\A\.(?:claude_tmp|tmp)/' -and !$catalog.Contains('/'+$citation+"`n",[StringComparison]::Ordinal) -and ![IO.File]::Exists([IO.Path]::Combine($root,$citation))){$violations.Add($file.Path+': cited file '+$citation+' does not exist')}
        }
        # PSMutant-Equivalent: -ceq -> -eq: every other path starts with .agents/, so none is AGENTS.md in another case.
        if($file.Path -ceq 'AGENTS.md'){
            foreach($route in $file.Routes){
                # PSMutant-Equivalent: -cne -> -ne: a heading is one of three names that the reader matches case-sensitively.
                if($route.Section -cne 'Scopes'){continue}
                if(!$route.Patterns.Count){$violations.Add('AGENTS.md: the Scopes route to '+$route.Target+' names no scope between backticks')}
                $declared=@($files|Where-Object {$_.Path -ceq $route.Target}|ForEach-Object {$_.Scopes})
                foreach($pattern in $route.Patterns){
                    if($pattern -cnotin $declared){$violations.Add('AGENTS.md: the Scopes route to '+$route.Target+' names '+$pattern+', which is not a scope of that file')}
                }
            }
            continue
        }
        if($file.Kind -cnotin @('scope','facet','procedure')){$violations.Add($file.Path+': kind must be scope, facet or procedure')}
        if($file.Kind -ceq 'procedure' -and !$file.Steps){$violations.Add($file.Path+': a procedure needs numbered steps')}
        if($file.Kind -ceq 'procedure' -and !$file.DoneWhen){$violations.Add($file.Path+': a procedure needs a "## Done when" section')}
        $heading=switch -CaseSensitive ($file.Kind){'scope'{'Scopes'}'facet'{'Facets'}'procedure'{'Procedures'}}
        $routed=@($files[0].Routes|Where-Object {$_.Target -ceq $file.Path}|ForEach-Object {$_.Section}|Select-Object -Unique)
        if($file.Path -cnotin $files[0].Links){$violations.Add($file.Path+': AGENTS.md does not link to it')}
        elseif($heading){
            # PSMutant-Equivalent: -cnotin -> -notin: both names come from the same three case-exact headings.
            if($heading -cnotin $routed){$violations.Add($file.Path+': AGENTS.md does not route it under its '+$heading+' heading')}
            foreach($other in $routed){
                # PSMutant-Equivalent: -cne -> -ne: both names come from the same three case-exact headings.
                if($other -cne $heading){$violations.Add($file.Path+': AGENTS.md routes it under '+$other+', but its kind is '+$file.Kind)}
            }
        }
        if($file.Kind -ceq 'facet' -and $file.Name -cnotin $file.Facets){$violations.Add($file.Path+': a facet file lists its own name in facets')}
        # PSMutant-Equivalent: -cne -> -ne: the expected value is two asterisks, which have no case variant.
        if($file.Kind -ceq 'facet' -and ($file.Scopes -join ',') -cne '**'){$violations.Add($file.Path+': a facet applies to every path: its scopes is **')}
        foreach($facet in $file.Facets){
            if($facet -cnotin $facets){$violations.Add($file.Path+': unknown facet '+$facet)}
        }
        if(!$file.Scopes.Count){$violations.Add($file.Path+': scopes is empty; use ** for everywhere')}
        foreach($scope in $file.Scopes){
            $base=[regex]::Match($scope,'\A(?:[^*/]+(?:/|\z))*').Value
            $target=[IO.Path]::Combine($root,$base)
            if($scope -cmatch '(\A/|\\|:|(\A|/)\.\.(/|\z))' -or (![IO.File]::Exists($target) -and ![IO.Directory]::Exists($target))){$violations.Add($file.Path+': scope matches nothing in the workspace: '+$scope)}
        }
    }
    $index=[IO.Path]::Combine($root,'.agents','workflows.md')
    $workflows=[IO.Path]::Combine($root,'.github','workflows')
    if([IO.File]::Exists($index) -and [IO.Directory]::Exists($workflows)){
        $listed=[IO.File]::ReadAllText($index)
        $names=[string[]]@([IO.Directory]::EnumerateFiles($workflows)|ForEach-Object {[IO.Path]::GetFileName($_)})
        [Array]::Sort($names,[StringComparer]::Ordinal)
        foreach($name in $names){
            if(!$listed.Contains('`'+$name+'`',[StringComparison]::Ordinal)){$violations.Add('.agents/workflows.md: workflow '+$name+' is not listed')}
        }
    }
    foreach($group in $explained|Group-Object -CaseSensitive){
        if($group.Count -gt 1){$violations.Add('.agents/rac.md: '+$group.Name+' is explained more than once')}
        # PSMutant-Equivalent: -cnotin -> -notin: both lists come from case-sensitive matches of RAC-[A-Z]+-\d{3}, so no identifier holds a lowercase letter.
        if($group.Name -cnotin $cited){$violations.Add('.agents/rac.md: '+$group.Name+' is cited by no other file')}
    }
    if($violations.Count){throw ('AgentInstructionsInvalid: '+($violations -join '; '))}
    [pscustomobject]@{Check='AgentInstructions';Files=$files.Count;Tokens=[int]($files|Measure-Object Tokens -Sum).Sum;State='Success'}
}

function Format-QuietAgentInstructionTable {
    <#
    .SYNOPSIS
    Formats measured records as an aligned Markdown table: file, kind, scopes, facets, lines, bytes, tokens, budget.
    .DESCRIPTION
    Budget is the share of the token limit used by the file. The last row totals lines, bytes and tokens.
    .PARAMETER File
    Records returned by Get-QuietAgentInstructionFiles.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$File)
    $limits=Get-QuietAgentInstructionLimits
    $rows=[Collections.Generic.List[string[]]]::new()
    $rows.Add([string[]]@('File','Kind','Scopes','Facets','Lines','Bytes','Tokens','Budget'))
    foreach($item in $File){
        $rows.Add([string[]]@($item.Path,$item.Kind,(@($item.Scopes|ForEach-Object {'`'+$_+'`'}) -join ', '),($item.Facets -join ', '),$item.Lines,$item.Bytes,$item.Tokens,([string][Math]::Ceiling(100*$item.Tokens/$limits.MaxTokens)+'%')))
    }
    $rows.Add([string[]]@('Total','','','',($File|Measure-Object Lines -Sum).Sum,($File|Measure-Object Bytes -Sum).Sum,($File|Measure-Object Tokens -Sum).Sum,''))
    $columns=0..7
    $widths=@($columns|ForEach-Object {$column=$_;[int]($rows|ForEach-Object {$_[$column].Length}|Measure-Object -Maximum).Maximum})
    $rows.Insert(1,[string[]]@($columns|ForEach-Object {$_ -lt 4 ? '-'*$widths[$_] : '-'*($widths[$_]-1)+':'}))
    foreach($row in $rows){
        '| '+(@($columns|ForEach-Object {$_ -lt 4 ? $row[$_].PadRight($widths[$_]) : $row[$_].PadLeft($widths[$_])}) -join ' | ')+' |'
    }
}

Export-ModuleMember -Function Get-QuietAgentInstructionLimits,Get-QuietAgentInstructionFiles,Test-QuietAgentInstructionFiles,Format-QuietAgentInstructionTable
