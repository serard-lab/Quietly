#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeDiscovery {
    # The routing part of AGENTS.md for the valid decomposition; an extra link goes under the heading of its kind.
    $agents={param([string]$Scope='',[string]$Facet='',[string]$Procedure='')"## Scopes`n[``scripts/**``](.agents/scripts.md) $Scope`n## Facets`n[t](.agents/testing.md) [r](.agents/rac.md) $Facet`n## Procedures`n$Procedure`n"}
    $routes=& $agents
    $otherScope=& $agents '[`**`](.agents/other.md)'
    $otherFacet=& $agents '' '[o](.agents/other.md)'
    $otherProcedure=& $agents '' '' '[o](.agents/other.md)'
    $scopeHead="---`nkind: scope`nscopes: scripts/**`nfacets:`n---`n"
    $racHead="---`nkind: facet`nscopes: **`nfacets: rac`n---`n| ID | Rule |`n| --- | --- |`n"
}

BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'AgentInstructions'
    $write={param([string]$Root,[string]$Path,[string]$Text)$null=New-QuietTestFile ([IO.Path]::Combine($Root,$Path)) $Text}
    $front={param([string]$Kind,[string]$Scopes,[string]$Facets,[string]$Body='')"---`nkind: $Kind`nscopes: $Scopes`nfacets: $Facets`n---`n$Body"}
    $newRoot={[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))}
    # The same builder as in BeforeDiscovery, whose variables do not reach a test body.
    $agents={param([string]$Scope='',[string]$Facet='',[string]$Procedure='')"## Scopes`n[``scripts/**``](.agents/scripts.md) $Scope`n## Facets`n[t](.agents/testing.md) [r](.agents/rac.md) $Facet`n## Procedures`n$Procedure`n"}
    # A valid decomposition: one scope, two facets (one is the requirement index) and the paths they name.
    $newWorkspace={
        $root=& $newRoot
        & $write $root 'AGENTS.md' ("# Root`n`nMail a@b.`n"+(& $agents))
        & $write $root '.agents/scripts.md' (& $front 'scope' 'scripts/**, global.json' 'testing' "# Scripts`n`nRAC-PS-001 applies. See [testing](testing.md).`n")
        & $write $root '.agents/testing.md' (& $front 'facet' '**' 'testing' "# Testing`n")
        & $write $root '.agents/rac.md' (& $front 'facet' '**' 'rac' "| ID | Rule |`n| --- | --- |`n| RAC-PS-001 | Preview. |`n")
        & $write $root 'scripts/lib/Thing.psm1' '1'
        & $write $root 'global.json' '{}'
        & $write $root 'docs/guide.md' '# Guide'
        & $write $root 'src/Core/Core.csproj' '<Project />'
        $root
    }
    # Stop turns a non-terminating error of a provider cmdlet, such as Test-Path on Linux, into the untyped failure it is.
    $failure={param([string]$Root)try{$null=Test-QuietAgentInstructionFiles -WorkspaceRoot $Root -ErrorAction Stop;'no error'}catch{$_.Exception.Message}}
}

Describe 'Get-QuietAgentInstructionLimits' {
    It 'limits one file to 120 lines and about 1500 tokens, and one line to 400 characters' {
        $limits=Get-QuietAgentInstructionLimits
        $limits.MaxLines|Should -Be 120
        $limits.MaxTokens|Should -Be 1500
        $limits.MaxLineLength|Should -Be 400
    }
}

Describe 'Get-QuietAgentInstructionFiles' {
    It 'returns AGENTS.md first, then the .agents files in ordinal order' {
        $files=@(Get-QuietAgentInstructionFiles -WorkspaceRoot (& $newWorkspace))
        $files.Path|Should -Be @('AGENTS.md','.agents/rac.md','.agents/scripts.md','.agents/testing.md')
        $files.Name|Should -Be @('AGENTS','rac','scripts','testing')
        $files.Kind|Should -Be @('root','facet','scope','facet')
        @($files|Where-Object {$_.Problems.Count}).Count|Should -Be 0
    }

    It 'parses the front matter lists of a file' {
        $file=@(Get-QuietAgentInstructionFiles -WorkspaceRoot (& $newWorkspace))[2]
        $file.Scopes|Should -Be @('scripts/**','global.json')
        $file.Facets|Should -Be @('testing')
        $file.Lines|Should -Be 8
    }

    It 'counts <Lines> lines, <Bytes> bytes and <Tokens> tokens for <Label>' -ForEach @(
        @{Label='an empty file';Text='';Lines=0;Bytes=0;Tokens=0}
        @{Label='four characters';Text="abc`n";Lines=1;Bytes=4;Tokens=1}
        @{Label='five characters without a final newline';Text="ab`ncd";Lines=2;Bytes=5;Tokens=2}
        @{Label='a two-byte character';Text=([string][char]0xE9+"`n`n");Lines=2;Bytes=4;Tokens=1}
        @{Label='nine characters';Text="abcdefgh`n";Lines=1;Bytes=9;Tokens=3}
    ) {
        $root=& $newRoot
        & $write $root 'AGENTS.md' $Text
        $file=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0]
        $file.Lines|Should -Be $Lines
        $file.Bytes|Should -Be $Bytes
        $file.Tokens|Should -Be $Tokens
    }

    It 'measures a longest line of <Longest> characters for <Label>' -ForEach @(
        @{Label='an empty file';Text='';Longest=0}
        @{Label='one line with its newline';Text="abc`n";Longest=3}
        @{Label='a longer last line without a newline';Text="ab`ncdef";Longest=4}
        @{Label='a longer first line';Text="abcde`nxy`n";Longest=5}
        @{Label='a longer middle line';Text="a`nbcdefg`nhi`n";Longest=6}
        @{Label='empty lines only';Text="`n`n";Longest=0}
        @{Label='a two-byte character';Text=([string][char]0xE9+[char]0xE9+"`n");Longest=2}
    ) {
        $root=& $newRoot
        & $write $root 'AGENTS.md' $Text
        @(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0].LongestLine|Should -Be $Longest
    }

    It 'counts <Steps> numbered steps and reads the Done when heading as <Done> for <Label>' -ForEach @(
        @{Label='three steps and the section';Text="# P`n`n1. a`n2. b`n10. c`n`n## Done when`n`n- ok`n";Steps=3;Done=$true}
        @{Label='lookalikes only';Text="1.x`n 1. y`na1. z`n1) w`n. v`n### Done when`n## Done whenever`n## done when`n ## Done when`n";Steps=0;Done=$false}
        @{Label='a heading on the last line';Text="x`n## Done when";Steps=0;Done=$true}
        @{Label='a step on the last line';Text="## Done when`n7. z";Steps=1;Done=$true}
        @{Label='an empty file';Text='';Steps=0;Done=$false}
    ) {
        $root=& $newRoot
        & $write $root 'AGENTS.md' $Text
        $file=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0]
        $file.Steps|Should -Be $Steps
        $file.DoneWhen|Should -Be $Done
    }

    It 'resolves relative links from the file directory and ignores URLs, anchors and titles' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' "[a](docs/guide.md#top) [b](https://example.invalid/x.md) [c](#always) [d](mailto:x@example.invalid) [e](.agents/scripts.md `"title`")`n"
        & $write $root '.agents/scripts.md' (& $front 'scope' '**' '' "[t](testing.md) [g](../docs/guide.md) [o](../../outside.md)`n")
        $files=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)
        $files[0].Links|Should -Be @('docs/guide.md','.agents/scripts.md')
        $files[1].Links|Should -Be @('.agents/testing.md','docs/guide.md','../outside.md')
    }

    It 'ends a link target at a control character (fuzz seed 1735397169, case 14)' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' ('[a](x'+[char]0+'y) [b](docs'+[char]7+')')
        @(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0].Links|Should -Be @('x','docs')
    }

    It 'lists each cited requirement once, sorted, and every row that explains one' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' "RAC-PS-002 then RAC-PS-001 and RAC-PS-002.`n| RAC-PS-001 | a |`n| RAC-PS-001 | b |`n| RAC-NET-009 | c |`nx | RAC-PS-003 | not a row start`n"
        $file=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0]
        $file.Requirements|Should -Be @('RAC-NET-009','RAC-PS-001','RAC-PS-002','RAC-PS-003')
        $file.Explains|Should -Be @('RAC-PS-001','RAC-PS-001','RAC-NET-009')
    }

    It 'returns empty lists for a file without links, requirements or front matter' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' "# Plain`n"
        $file=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0]
        $file.Kind|Should -BeExactly 'root'
        foreach($name in 'Scopes','Facets','Links','Routes','Citations','Requirements','Explains','Problems'){$file.$name.Count|Should -Be 0 -Because $name}
    }

    It 'lists the links under the Scopes, Facets and Procedures headings as routes, with the patterns of their text' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' (@(
            '[intro](.agents/a.md)'
            '## Always'
            '[always](.agents/b.md)'
            '## Scopes: paths'
            '- [`x/**`, `*.y`: two patterns](.agents/c.md)'
            '### Sub heading'
            '- [no pattern, `unclosed](docs/d.md#top)'
            '## Facets'
            '[`f`](.agents/e.md) [g](https://example.invalid/) ](.agents/h.md)'
            '## Procedures'
            '[p](.agents/i.md)'
            '## Other'
            '[`o`](.agents/j.md)'
        ) -join "`n")
        $file=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0]
        $file.Links|Should -Be @('.agents/a.md','.agents/b.md','.agents/c.md','docs/d.md','.agents/e.md','.agents/h.md','.agents/i.md','.agents/j.md')
        @($file.Routes|ForEach-Object {$_.Section+'|'+$_.Target+'|'+($_.Patterns -join '+')})|Should -BeExactly @(
            'Scopes|.agents/c.md|x/**+*.y'
            'Scopes|docs/d.md|'
            'Facets|.agents/e.md|f'
            'Facets|.agents/h.md|'
            'Procedures|.agents/i.md|'
        )
    }

    It 'reads <Heading> as the heading of <Section> routes' -ForEach @(
        @{Heading='## Scopes';Section='Scopes'}
        @{Heading='## Scopes: read the file';Section='Scopes'}
        @{Heading="text`n## Facets-x";Section='Facets'}
        @{Heading="## Other`n## Procedures";Section='Procedures'}
    ) {
        $root=& $newRoot
        & $write $root 'AGENTS.md' ($Heading+"`n[a](x.md)")
        $routes=@(@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0].Routes)
        $routes.Count|Should -Be 1
        $routes[0].Section|Should -BeExactly $Section
        $routes[0].Target|Should -BeExactly 'x.md'
    }

    It 'reads no route under <Heading>' -ForEach @(
        @{Heading='### Scopes'},@{Heading='## scopes'},@{Heading=' ## Scopes'},@{Heading='## Scopesx'},@{Heading='##Scopes'}
        @{Heading='Scopes'},@{Heading='# Scopes'},@{Heading='## My Scopes'},@{Heading="## Scopes`n## Other"}
    ) {
        $root=& $newRoot
        & $write $root 'AGENTS.md' ($Heading+"`n[a](x.md)`n")
        $file=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0]
        $file.Routes.Count|Should -Be 0
        $file.Links|Should -Be @('x.md')
    }

    It 'lists <Label> as citations' -ForEach @(
        @{Label='each cited path once, in ordinal order';Text='Run `scripts/Get-Thing.ps1`, then lib/Thing.psm1 and ci.yml. Again ci.yml, b.ps1, B.ps1.';Citations=@('B.ps1','b.ps1','ci.yml','lib/Thing.psm1','scripts/Get-Thing.ps1')}
        @{Label='a path after a quote, a parenthesis, a backtick or a line start, and before a full stop';Text="end.ps1.`n'lib/x.psm1' (y.ps1) ``z.yml``. ./scripts/w.ps1, A-b_c.D9.Tests.ps1.";Citations=@('./scripts/w.ps1','A-b_c.D9.Tests.ps1','end.ps1','lib/x.psm1','y.ps1','z.yml')}
        @{Label='a scratch path';Text='.claude_tmp/list.ps1 and .tmp/x/y.psm1';Citations=@('.claude_tmp/list.ps1','.tmp/x/y.psm1')}
    ) {
        $root=& $newRoot
        & $write $root 'AGENTS.md' $Text
        @(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0].Citations|Should -BeExactly $Citations
    }

    It 'does not read <Text> as a citation' -ForEach @(
        @{Text='<Script>.ps1'},@{Text='scripts/<Name>.Tests.ps1'},@{Text='*.ps1'},@{Text='**/*.psm1'},@{Text='scripts/Test-*.ps1'},@{Text='scripts/*-Machine.ps1'}
        @{Text='$name.ps1'},@{Text='$PSScriptRoot/lib/x.psm1'},@{Text='.ps1'},@{Text='x.ps1xml'},@{Text='x.yml.bak'},@{Text='x.ps1-old'},@{Text='x.ps1*'}
        @{Text='C:\scripts\x.ps1'},@{Text='https://example.invalid/a/b.yml'},@{Text='x.psd1'},@{Text='x.yaml'},@{Text='x.PS1'},@{Text='a ps1 file'}
    ) {
        $root=& $newRoot
        & $write $root 'AGENTS.md' ('See '+$Text+' here.')
        @(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0].Citations.Count|Should -Be 0
    }

    It 'accepts a line that starts with a hashtable, an array or a here-string' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' "# Root`n@{Name='x'}`n@(1)`n@'`ntext`n'@`n@ alone`n"
        @(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0].Problems.Count|Should -Be 0
    }

    It 'reports an @ import of <Target>' -ForEach @(@{Target='other.md'},@{Target='./other.md'},@{Target='~/notes.md'},@{Target='/abs.md'},@{Target='_x.md'},@{Target='9.md'}) {
        $root=& $newRoot
        & $write $root 'AGENTS.md' ("# Root`n@"+$Target+"`n")
        @(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0].Problems|Should -Be @('@ imports are not allowed; use a Markdown link')
    }

    It 'keeps AGENTS.md as the root whatever its own front matter says' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' (& $front 'scope' 'docs/**' 'testing' "# Root`n")
        $file=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[0]
        $file.Kind|Should -BeExactly 'root'
        $file.Scopes|Should -Be @('docs/**')
        $file.Problems.Count|Should -Be 0
    }

    It 'joins several kind values so that the check can reject them' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' '# Root'
        & $write $root '.agents/x.md' (& $front 'scope, facet' '**' '')
        @(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[1].Kind|Should -BeExactly 'scope,facet'
    }

    It 'reports <Label>' -ForEach @(
        @{Label='a CR character';Text="---`nkind: scope`nscopes: **`nfacets:`n---`na`rb`n";Kind='scope';Problems=@('CR characters are not allowed; use LF line endings')}
        @{Label='an @ import line';Text="---`nkind: scope`nscopes: **`nfacets:`n---`n# T`n@other.md`n";Kind='scope';Problems=@('@ imports are not allowed; use a Markdown link')}
        @{Label='an unknown front matter key';Text="---`nKind: scope`nscopes: **`nfacets: x`n---`n";Kind='';Problems=@('front matter line is invalid: Kind: scope','front matter key is missing: kind')}
        @{Label='a duplicate front matter key, keeping the first value';Text="---`nkind: scope`nkind: facet`nscopes: **`nfacets: x`n---`n";Kind='scope';Problems=@('front matter line is invalid: kind: facet')}
        @{Label='a missing front matter';Text="# No front matter`n";Kind='';Problems=@('front matter key is missing: kind','front matter key is missing: scopes','front matter key is missing: facets')}
        @{Label='missing front matter keys';Text="---`nkind: scope`n---`n";Kind='scope';Problems=@('front matter key is missing: scopes','front matter key is missing: facets')}
        @{Label='an unterminated front matter';Text="---`nkind: scope`nscopes: **`nfacets: x`n";Kind='';Problems=@('front matter key is missing: kind','front matter key is missing: scopes','front matter key is missing: facets')}
    ) {
        $root=& $newRoot
        & $write $root 'AGENTS.md' '# Root'
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'.agents'))
        [IO.File]::WriteAllText([IO.Path]::Combine($root,'.agents','x.md'),$Text)
        $file=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[1]
        $file.Problems|Should -Be $Problems
        $file.Kind|Should -BeExactly $Kind
    }

    It 'flags <Entry> as a misplaced entry without reading it' -ForEach @(
        @{Entry='Upper.md';Directory=$false}
        @{Entry='notes.txt';Directory=$false}
        @{Entry='under_score.md';Directory=$false}
        @{Entry='sub';Directory=$true}
        @{Entry='folder.md';Directory=$true}
    ) {
        $root=& $newRoot
        & $write $root 'AGENTS.md' '# Root'
        if($Directory){$null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'.agents',$Entry))}
        else{& $write $root ('.agents/'+$Entry) "RAC-PS-001 [l](x.md)`n1. Step.`n## Done when`n"}
        $files=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)
        $files.Count|Should -Be 2
        $files[1].Path|Should -BeExactly ('.agents/'+$Entry)
        $files[1].Name|Should -BeExactly ([IO.Path]::GetFileNameWithoutExtension($Entry))
        $files[1].Kind|Should -BeExactly ''
        $files[1].Problems|Should -Be @('only flat lower-kebab-case Markdown files are allowed')
        $files[1].DoneWhen|Should -BeFalse
        foreach($name in 'Lines','Bytes','Tokens','LongestLine','Steps'){$files[1].$name|Should -Be 0 -Because $name}
        foreach($name in 'Scopes','Facets','Links','Routes','Citations','Requirements','Explains'){$files[1].$name.Count|Should -Be 0 -Because $name}
    }

    It 'requires AGENTS.md even when .agents exists' {
        $root=& $newRoot
        & $write $root '.agents/x.md' (& $front 'scope' '**' '')
        {Get-QuietAgentInstructionFiles -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'AgentInstructionsRootMissing'
    }

    It 'reads a workspace without an .agents directory' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' '# Root'
        @(Get-QuietAgentInstructionFiles -WorkspaceRoot $root).Path|Should -Be @('AGENTS.md')
    }
}

Describe 'Test-QuietAgentInstructionFiles' {
    It 'accepts a valid decomposition and totals its tokens' {
        $root=& $newWorkspace
        $result=Test-QuietAgentInstructionFiles -WorkspaceRoot $root
        $result.Check|Should -BeExactly 'AgentInstructions'
        $result.State|Should -BeExactly 'Success'
        $result.Files|Should -Be 4
        $expected=0
        foreach($path in 'AGENTS.md','.agents/rac.md','.agents/scripts.md','.agents/testing.md'){
            $length=[IO.File]::ReadAllText([IO.Path]::Combine($root,$path)).Length
            $expected+=[int](($length+3-(($length+3)%4))/4)
        }
        $result.Tokens|Should -Be $expected
        $result.Tokens|Should -BeOfType ([int])
    }

    It 'is not applicable to a workspace without AGENTS.md, .agents and src' {
        $root=& $newRoot
        & $write $root 'scripts/Get-Thing.ps1' '1'
        $result=Test-QuietAgentInstructionFiles -WorkspaceRoot $root
        $result.Check|Should -BeExactly 'AgentInstructions'
        $result.State|Should -BeExactly 'NotApplicable'
        $result.Files|Should -Be 0
        $result.Tokens|Should -Be 0
    }

    It 'requires AGENTS.md as soon as <Present> exists' -ForEach @(@{Present='.agents'},@{Present='src'}) {
        $root=& $newRoot
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($root,$Present))
        {Test-QuietAgentInstructionFiles -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'AgentInstructionsRootMissing'
    }

    It 'checks a workspace that only ships AGENTS.md' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' "# Root`n"
        $result=Test-QuietAgentInstructionFiles -WorkspaceRoot $root
        $result.State|Should -BeExactly 'Success'
        $result.Files|Should -Be 1
        $result.Tokens|Should -Be 2
    }

    It 'accepts a file at the line limit and rejects one more line' {
        $root=& $newWorkspace
        $limits=Get-QuietAgentInstructionLimits
        & $write $root '.agents/testing.md' (& $front 'facet' '**' 'testing' ("x`n"*($limits.MaxLines-5)))
        (& $failure $root)|Should -BeExactly 'no error'
        & $write $root '.agents/testing.md' (& $front 'facet' '**' 'testing' ("x`n"*($limits.MaxLines-4)))
        (& $failure $root)|Should -BeExactly 'AgentInstructionsInvalid: .agents/testing.md: 121 lines exceed 120; split it into smaller concepts'
    }

    It 'accepts AGENTS.md at the token limit and rejects one more token' {
        $root=& $newWorkspace
        $limits=Get-QuietAgentInstructionLimits
        $links=& $agents
        # Lines of 100 characters, so that only the token limit is reached.
        $fill={param([int]$Length)(('x'*99+"`n")*[Math]::Floor($Length/100))+('x'*($Length%100))}
        & $write $root 'AGENTS.md' ($links+(& $fill (4*$limits.MaxTokens-$links.Length)))
        (& $failure $root)|Should -BeExactly 'no error'
        & $write $root 'AGENTS.md' ($links+(& $fill (4*$limits.MaxTokens-$links.Length+1)))
        (& $failure $root)|Should -BeExactly 'AgentInstructionsInvalid: AGENTS.md: about 1501 tokens exceed 1500; split it into smaller concepts'
    }

    It 'accepts a line at the length limit and rejects one more character in <Path>' -ForEach @(
        @{Path='AGENTS.md';Head=$routes}
        @{Path='.agents/testing.md';Head="---`nkind: facet`nscopes: **`nfacets: testing`n---`n"}
    ) {
        $root=& $newWorkspace
        $limits=Get-QuietAgentInstructionLimits
        & $write $root $Path ($Head+('x'*$limits.MaxLineLength)+"`nshort`n")
        (& $failure $root)|Should -BeExactly 'no error'
        & $write $root $Path ($Head+"short`n"+('x'*($limits.MaxLineLength+1)))
        (& $failure $root)|Should -BeExactly ('AgentInstructionsInvalid: '+$Path+': a line of 401 characters exceeds 400; give each rule its own bullet')
    }

    It 'requires .agents/workflows.md to name every workflow file between backticks, in ordinal order' {
        $root=& $newWorkspace
        & $write $root 'AGENTS.md' (& $agents '[`.github/workflows/**`](.agents/workflows.md)')
        foreach($name in 'b.yml','a.yml','CI.yml','deep.yaml'){& $write $root ('.github/workflows/'+$name) 'on: push'}
        & $write $root '.github/workflows/nested/inner.yml' 'on: push'
        & $write $root '.agents/workflows.md' (& $front 'scope' '.github/workflows/**' 'testing' ('| `a.yml` | x |'+"`n"+'| `b.yml` | y |'+"`n"+'`CI.yml` and `deep.yaml`'+"`n"))
        (& $failure $root)|Should -BeExactly 'no error'
        & $write $root '.agents/workflows.md' (& $front 'scope' '.github/workflows/**' 'testing' ('a.yml `xa.yml` `a.ymlx` `ci.yml` `deep.yaml`'+"`n"))
        (& $failure $root)|Should -BeExactly 'AgentInstructionsInvalid: .agents/workflows.md: cited file ci.yml does not exist; .agents/workflows.md: cited file xa.yml does not exist; .agents/workflows.md: workflow CI.yml is not listed; .agents/workflows.md: workflow a.yml is not listed; .agents/workflows.md: workflow b.yml is not listed'
    }

    It 'skips the workflow rule without <Missing>' -ForEach @(@{Missing='.agents/workflows.md'},@{Missing='.github/workflows'}) {
        $root=& $newWorkspace
        if($Missing -cne '.agents/workflows.md'){
            & $write $root 'AGENTS.md' (& $agents '[`**`](.agents/workflows.md)')
            & $write $root '.agents/workflows.md' (& $front 'scope' '**' 'testing' "No workflow here.`n")
            & $write $root '.github/other/a.yml' 'on: push'
        }
        if($Missing -cne '.github/workflows'){& $write $root '.github/workflows/a.yml' 'on: push'}
        (& $failure $root)|Should -BeExactly 'no error'
    }

    It 'reports the file violations first, then the unlisted workflows, then the requirement index' {
        $root=& $newWorkspace
        & $write $root 'AGENTS.md' (& $agents '[`missing/**`](.agents/workflows.md)')
        & $write $root '.github/workflows/a.yml' 'on: push'
        & $write $root '.agents/workflows.md' (& $front 'scope' 'missing/**' 'testing' "None.`n")
        & $write $root '.agents/rac.md' (& $front 'facet' '**' 'rac' "| ID | Rule |`n| --- | --- |`n| RAC-PS-001 | a |`n| RAC-PS-009 | b |`n")
        (& $failure $root)|Should -BeExactly 'AgentInstructionsInvalid: .agents/workflows.md: scope matches nothing in the workspace: missing/**; .agents/workflows.md: workflow a.yml is not listed; .agents/rac.md: RAC-PS-009 is cited by no other file'
    }

    It 'reports the problems of a file and skips its other rules' {
        $root=& $newWorkspace
        & $write $root '.agents/extra.md' "# No front matter, not linked`n"
        (& $failure $root)|Should -BeExactly 'AgentInstructionsInvalid: .agents/extra.md: front matter key is missing: kind; .agents/extra.md: front matter key is missing: scopes; .agents/extra.md: front matter key is missing: facets'
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='a broken link in AGENTS.md';Files=@{'AGENTS.md'=$routes+" [m](docs/missing.md)`n"};Expected='AGENTS.md: broken link docs/missing.md'}
        @{Label='a link with a component too long for the file system (fuzz seed 1001502919, case 25)';Files=@{'AGENTS.md'=$routes+" [m]($('z'*300).md)`n"};Expected="AGENTS.md: broken link $('z'*300).md"}
        @{Label='a broken link in a scope file';Files=@{'.agents/scripts.md'=$scopeHead+"RAC-PS-001 [m](missing.md)`n"};Expected='.agents/scripts.md: broken link .agents/missing.md'}
        @{Label='a requirement cited by AGENTS.md without explanation';Files=@{'AGENTS.md'=$routes+" RAC-XX-001`n";'.agents/scripts.md'=$scopeHead+"RAC-PS-001`n"};Expected='AGENTS.md: RAC-XX-001 is not explained in .agents/rac.md'}
        @{Label='a requirement cited by a scope file without explanation';Files=@{'.agents/scripts.md'=$scopeHead+"RAC-PS-001 RAC-PS-002`n"};Expected='.agents/scripts.md: RAC-PS-002 is not explained in .agents/rac.md'}
        @{Label='an unknown kind';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: thing`nscopes: **`nfacets:`n---`n"};Expected='.agents/other.md: kind must be scope, facet or procedure'}
        @{Label='the root kind outside AGENTS.md';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: root`nscopes: **`nfacets:`n---`n"};Expected='.agents/other.md: kind must be scope, facet or procedure'}
        @{Label='several kinds';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope, facet`nscopes: **`nfacets:`n---`n"};Expected='.agents/other.md: kind must be scope, facet or procedure'}
        @{Label='a kind in another case, without the routing rule';Files=@{'AGENTS.md'=$otherFacet;'.agents/other.md'="---`nkind: Scope`nscopes: **`nfacets:`n---`n"};Expected='.agents/other.md: kind must be scope, facet or procedure'}
        @{Label='a procedure kind in another case, without the procedure rules';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: Procedure`nscopes: **`nfacets:`n---`nText.`n"};Expected='.agents/other.md: kind must be scope, facet or procedure'}
        @{Label='a facet kind in another case, without the facet rules';Files=@{'AGENTS.md'=$otherFacet;'.agents/other.md'="---`nkind: Facet`nscopes: scripts/**`nfacets: testing`n---`n"};Expected='.agents/other.md: kind must be scope, facet or procedure'}
        @{Label='a facet file that lists its own name in another case';Files=@{'AGENTS.md'=$otherFacet;'.agents/other.md'="---`nkind: facet`nscopes: **`nfacets: Other`n---`n"};Expected='.agents/other.md: a facet file lists its own name in facets; .agents/other.md: unknown facet Other'}
        @{Label='a facet in another case';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets: Testing`n---`n"};Expected='.agents/other.md: unknown facet Testing'}
        @{Label='a procedure without numbered steps';Files=@{'AGENTS.md'=$otherProcedure;'.agents/other.md'="---`nkind: procedure`nscopes: **`nfacets:`n---`n1.x`n## Done when`n"};Expected='.agents/other.md: a procedure needs numbered steps'}
        @{Label='a procedure without a Done when section';Files=@{'AGENTS.md'=$otherProcedure;'.agents/other.md'="---`nkind: procedure`nscopes: **`nfacets:`n---`n1. Do it.`n## Done whenever`n"};Expected='.agents/other.md: a procedure needs a "## Done when" section'}
        @{Label='a procedure without steps and section';Files=@{'AGENTS.md'=$otherProcedure;'.agents/other.md'="---`nkind: procedure`nscopes: **`nfacets:`n---`nText.`n"};Expected='.agents/other.md: a procedure needs numbered steps; .agents/other.md: a procedure needs a "## Done when" section'}
        @{Label='a procedure named as a facet';Files=@{'AGENTS.md'=$otherProcedure;'.agents/other.md'="---`nkind: procedure`nscopes: **`nfacets: other`n---`n1. Do it.`n## Done when`n"};Expected='.agents/other.md: unknown facet other'}
        @{Label='a file that only another .agents file links to';Files=@{'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets:`n---`n";'.agents/testing.md'="---`nkind: facet`nscopes: **`nfacets: testing`n---`n[o](other.md)`n"};Expected='.agents/other.md: AGENTS.md does not link to it'}
        @{Label='a facet file that omits its own name';Files=@{'AGENTS.md'=$otherFacet;'.agents/other.md'="---`nkind: facet`nscopes: **`nfacets: testing`n---`n"};Expected='.agents/other.md: a facet file lists its own name in facets'}
        @{Label='an unknown facet';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets: testing, nope`n---`n"};Expected='.agents/other.md: unknown facet nope'}
        @{Label='a scope file named as a facet';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets: scripts`n---`n"};Expected='.agents/other.md: unknown facet scripts'}
        @{Label='empty scopes';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: ,`nfacets:`n---`n"};Expected='AGENTS.md: the Scopes route to .agents/other.md names **, which is not a scope of that file; .agents/other.md: scopes is empty; use ** for everywhere'}
        @{Label='a scope directory that does not exist';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: **, missing/**`nfacets:`n---`n"};Expected='.agents/other.md: scope matches nothing in the workspace: missing/**'}
        @{Label='a scope with a component too long for the file system';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: **, $('z'*300)/**`nfacets:`n---`n"};Expected=".agents/other.md: scope matches nothing in the workspace: $('z'*300)/**"}
        @{Label='a scope file that does not exist';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: **, nofile.json`nfacets:`n---`n"};Expected='.agents/other.md: scope matches nothing in the workspace: nofile.json'}
        @{Label='a scope above the workspace';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: **, ..`nfacets:`n---`n"};Expected='.agents/other.md: scope matches nothing in the workspace: ..'}
        @{Label='a scope with a parent segment';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: **, scripts/../scripts/**`nfacets:`n---`n"};Expected='.agents/other.md: scope matches nothing in the workspace: scripts/../scripts/**'}
        @{Label='a rooted scope';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: **, /`nfacets:`n---`n"};Expected='.agents/other.md: scope matches nothing in the workspace: /'}
        @{Label='a scope with a backslash';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: scope`nscopes: **, scripts\lib`nfacets:`n---`n"};Expected='.agents/other.md: scope matches nothing in the workspace: scripts\lib'}
        @{Label='a requirement explained twice';Files=@{'.agents/rac.md'=$racHead+"| RAC-PS-001 | a |`n| RAC-PS-001 | b |`n"};Expected='.agents/rac.md: RAC-PS-001 is explained more than once'}
        @{Label='a requirement that only the index cites';Files=@{'.agents/rac.md'=$racHead+"| RAC-PS-001 | a |`n| RAC-PS-009 | b |`n"};Expected='.agents/rac.md: RAC-PS-009 is cited by no other file'}
        @{Label='every violation at once, in file order';Files=@{'AGENTS.md'=$routes+" [o](.agents/other.md) [m](docs/missing.md)`n";'.agents/other.md'="---`nkind: thing`nscopes: missing/**`nfacets: nope`n---`n"};Expected='AGENTS.md: broken link docs/missing.md; .agents/other.md: kind must be scope, facet or procedure; .agents/other.md: unknown facet nope; .agents/other.md: scope matches nothing in the workspace: missing/**'}
        @{Label='a scope file routed under Facets';Files=@{'AGENTS.md'=$otherFacet;'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets:`n---`n"};Expected='.agents/other.md: AGENTS.md does not route it under its Scopes heading; .agents/other.md: AGENTS.md routes it under Facets, but its kind is scope'}
        @{Label='a facet file routed under Scopes';Files=@{'AGENTS.md'=$otherScope;'.agents/other.md'="---`nkind: facet`nscopes: **`nfacets: other`n---`n"};Expected='.agents/other.md: AGENTS.md does not route it under its Facets heading; .agents/other.md: AGENTS.md routes it under Scopes, but its kind is facet'}
        @{Label='a procedure routed under Facets';Files=@{'AGENTS.md'=$otherFacet;'.agents/other.md'="---`nkind: procedure`nscopes: **`nfacets:`n---`n1. Do it.`n## Done when`n"};Expected='.agents/other.md: AGENTS.md does not route it under its Procedures heading; .agents/other.md: AGENTS.md routes it under Facets, but its kind is procedure'}
        @{Label='a scope file routed under Procedures';Files=@{'AGENTS.md'=$otherProcedure;'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets:`n---`n"};Expected='.agents/other.md: AGENTS.md does not route it under its Scopes heading; .agents/other.md: AGENTS.md routes it under Procedures, but its kind is scope'}
        @{Label='a file linked only outside the routing headings';Files=@{'AGENTS.md'="[o](.agents/other.md)`n"+$routes;'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets:`n---`n"};Expected='.agents/other.md: AGENTS.md does not route it under its Scopes heading'}
        @{Label='a file routed under its heading and under another one';Files=@{'AGENTS.md'=(& $agents '[`**`](.agents/other.md)' '[o](.agents/other.md)');'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets:`n---`n"};Expected='.agents/other.md: AGENTS.md routes it under Facets, but its kind is scope'}
        @{Label='a file routed twice under each wrong heading, once per heading';Files=@{'AGENTS.md'=(& $agents '' '[o](.agents/other.md) [o](.agents/other.md)' '[o](.agents/other.md) [o](.agents/other.md)');'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets:`n---`n"};Expected='.agents/other.md: AGENTS.md does not route it under its Scopes heading; .agents/other.md: AGENTS.md routes it under Facets, but its kind is scope; .agents/other.md: AGENTS.md routes it under Procedures, but its kind is scope'}
        @{Label='a Scopes route without a pattern';Files=@{'AGENTS.md'=(& $agents '[other paths](.agents/other.md)');'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets:`n---`n"};Expected='AGENTS.md: the Scopes route to .agents/other.md names no scope between backticks'}
        @{Label='a Scopes route that names a scope in another case';Files=@{'AGENTS.md'=(& $agents '[`Docs/**`](.agents/other.md)');'.agents/other.md'="---`nkind: scope`nscopes: docs/**`nfacets:`n---`n"};Expected='AGENTS.md: the Scopes route to .agents/other.md names Docs/**, which is not a scope of that file'}
        @{Label='a Scopes route that names a scope of another file';Files=@{'AGENTS.md'=(& $agents '[`global.json`](.agents/other.md)');'.agents/other.md'="---`nkind: scope`nscopes: docs/**`nfacets:`n---`n"};Expected='AGENTS.md: the Scopes route to .agents/other.md names global.json, which is not a scope of that file'}
        @{Label='the one unknown pattern of a Scopes route that also names two scopes';Files=@{'AGENTS.md'=(& $agents '[`src/**`, `docs/**` and `scripts/**`: three](.agents/other.md)');'.agents/other.md'="---`nkind: scope`nscopes: scripts/**, docs/**`nfacets:`n---`n"};Expected='AGENTS.md: the Scopes route to .agents/other.md names src/**, which is not a scope of that file'}
        @{Label='two unknown patterns of a Scopes route';Files=@{'AGENTS.md'=(& $agents '[`b/**`, `**`, `a/**`](.agents/other.md)');'.agents/other.md'="---`nkind: scope`nscopes: **`nfacets:`n---`n"};Expected='AGENTS.md: the Scopes route to .agents/other.md names b/**, which is not a scope of that file; AGENTS.md: the Scopes route to .agents/other.md names a/**, which is not a scope of that file'}
        @{Label='a Scopes route to a file that is not an instruction file';Files=@{'AGENTS.md'=(& $agents '[`docs/**`](docs/guide.md) [guide](docs/guide.md)')};Expected='AGENTS.md: the Scopes route to docs/guide.md names docs/**, which is not a scope of that file; AGENTS.md: the Scopes route to docs/guide.md names no scope between backticks'}
        @{Label='a facet whose scopes is a path';Files=@{'AGENTS.md'=$otherFacet;'.agents/other.md'="---`nkind: facet`nscopes: scripts/**`nfacets: other`n---`n"};Expected='.agents/other.md: a facet applies to every path: its scopes is **'}
        @{Label='a facet whose scopes adds a path to **';Files=@{'AGENTS.md'=$otherFacet;'.agents/other.md'="---`nkind: facet`nscopes: **, scripts/**`nfacets: other`n---`n"};Expected='.agents/other.md: a facet applies to every path: its scopes is **'}
        @{Label='a facet whose two scopes only read as ** side by side';Files=@{'AGENTS.md'=$otherFacet;'.agents/other.md'="---`nkind: facet`nscopes: *, *`nfacets: other`n---`n"};Expected='.agents/other.md: a facet applies to every path: its scopes is **'}
        @{Label='a facet without scopes';Files=@{'AGENTS.md'=$otherFacet;'.agents/other.md'="---`nkind: facet`nscopes:`nfacets: other`n---`n"};Expected='.agents/other.md: a facet applies to every path: its scopes is **; .agents/other.md: scopes is empty; use ** for everywhere'}
        @{Label='a cited script that does not exist, in a scope file';Files=@{'.agents/scripts.md'=$scopeHead+"RAC-PS-001. Run ``Missing-Thing.ps1``.`n"};Expected='.agents/scripts.md: cited file Missing-Thing.ps1 does not exist'}
        @{Label='a cited library that does not exist, in AGENTS.md';Files=@{'AGENTS.md'=$routes+"Import zz/Gone.psm1.`n"};Expected='AGENTS.md: cited file zz/Gone.psm1 does not exist'}
        @{Label='each missing cited file once, in ordinal order, after the links and the requirements';Files=@{'AGENTS.md'=(& $agents '[x](docs/missing.md)')+"b.ps1 RAC-XX-001 a.yml b.ps1 B.ps1`n"};Expected='AGENTS.md: broken link docs/missing.md; AGENTS.md: RAC-XX-001 is not explained in .agents/rac.md; AGENTS.md: cited file B.ps1 does not exist; AGENTS.md: cited file a.yml does not exist; AGENTS.md: cited file b.ps1 does not exist; AGENTS.md: the Scopes route to docs/missing.md names no scope between backticks'}
    ) {
        $root=& $newWorkspace
        foreach($entry in $Files.GetEnumerator()){& $write $root $entry.Key $entry.Value}
        (& $failure $root)|Should -BeExactly ('AgentInstructionsInvalid: '+$Expected)
    }

    It 'accepts <Cited> as a cited file' -ForEach @(
        @{Cited='Thing.psm1'},@{Cited='lib/Thing.psm1'},@{Cited='scripts/lib/Thing.psm1'},@{Cited='./scripts/lib/Thing.psm1'}
        @{Cited='Thing.Tests.ps1'},@{Cited='unit/Thing.Tests.ps1'},@{Cited='scripts/unit/Thing.Tests.ps1'},@{Cited='test/scripts/unit/Thing.Tests.ps1'}
        @{Cited='ci.yml'},@{Cited='workflows/ci.yml'},@{Cited='setup/action.yml'},@{Cited='.github/workflows/ci.yml'}
        @{Cited='src/Core/tool.ps1'},@{Cited='.claude_tmp/any.ps1'},@{Cited='.tmp/deep/any.psm1'}
    ) {
        $root=& $newWorkspace
        foreach($path in 'test/scripts/unit/Thing.Tests.ps1','.github/workflows/ci.yml','.github/actions/setup/action.yml','src/Core/tool.ps1'){& $write $root $path '1'}
        & $write $root '.agents/testing.md' (& $front 'facet' '**' 'testing' ('Run `'+$Cited+'`.'+"`n"))
        (& $failure $root)|Should -BeExactly 'no error'
    }

    It 'reports <Cited> as a cited file that does not exist: <Why>' -ForEach @(
        @{Cited='hing.psm1';Why='the end of a name, not of a path'}
        @{Cited='ib/Thing.psm1';Why='the end of a directory name'}
        @{Cited='thing.psm1';Why='another case'}
        @{Cited='Lib/Thing.psm1';Why='a directory in another case'}
        @{Cited='scripts/Thing.psm1';Why='another directory'}
        @{Cited='Other.psm1';Why='the start of a longer file name'}
        @{Cited='tool.ps1';Why='a bare name outside scripts, test/scripts and .github'}
        @{Cited='Only.ps1';Why='a bare name under test but outside test/scripts'}
        @{Cited='Core/tool.ps1';Why='the end of a path outside the three trees'}
        @{Cited='.TMP/x.ps1';Why='a scratch directory in another case'}
        @{Cited='x/.tmp/y.ps1';Why='a scratch directory that is not at the root'}
        @{Cited='.tmpx/y.ps1';Why='a directory that only starts like a scratch directory'}
    ) {
        $root=& $newWorkspace
        foreach($path in 'scripts/lib/Other.psm1.bak','src/Core/tool.ps1','test/other/Only.ps1'){& $write $root $path '1'}
        & $write $root '.agents/testing.md' (& $front 'facet' '**' 'testing' ('Run `'+$Cited+'`.'+"`n"))
        (& $failure $root)|Should -BeExactly ('AgentInstructionsInvalid: .agents/testing.md: cited file '+$Cited+' does not exist')
    }

    It 'reports a cited file in a workspace that has none of the three trees' {
        $root=& $newRoot
        & $write $root 'AGENTS.md' "Run x.ps1.`n"
        (& $failure $root)|Should -BeExactly 'AgentInstructionsInvalid: AGENTS.md: cited file x.ps1 does not exist'
    }

    It 'requires the AGENTS.md link to name the file in its exact case' {
        $root=& $newWorkspace
        & $write $root 'AGENTS.md' ("## Scopes`n[``scripts/**``](.agents/SCRIPTS.md)`n## Facets`n[t](.agents/testing.md) [r](.agents/rac.md)`n")
        $message=& $failure $root
        $message|Should -MatchExactly '\.agents/scripts\.md: AGENTS\.md does not link to it'
        $message|Should -MatchExactly 'AGENTS\.md: the Scopes route to \.agents/SCRIPTS\.md names scripts/\*\*, which is not a scope of that file'
        & $write $root 'AGENTS.md' ("[s](.agents/scripts.md)`n## Scopes`n[``scripts/**``](.agents/SCRIPTS.md)`n## Facets`n[t](.agents/testing.md) [r](.agents/rac.md)`n")
        (& $failure $root)|Should -MatchExactly '\.agents/scripts\.md: AGENTS\.md does not route it under its Scopes heading'
    }

    It 'accepts <Scope> as a scope' -ForEach @(
        @{Scope='**'},@{Scope='scripts/**'},@{Scope='scripts/lib/*.psm1'},@{Scope='global.json'},@{Scope='glob*.json'}
        @{Scope='docs'},@{Scope='docs/'},@{Scope='src/**/*.csproj'},@{Scope='*.md'},@{Scope='scripts/**, docs/guide.md'}
    ) {
        $root=& $newWorkspace
        & $write $root 'AGENTS.md' ("## Scopes`n[``"+$Scope.Split(',')[0]+"``](.agents/scripts.md)`n## Facets`n[t](.agents/testing.md) [r](.agents/rac.md)`n")
        & $write $root '.agents/scripts.md' (& $front 'scope' $Scope 'testing' "RAC-PS-001`n")
        (& $failure $root)|Should -BeExactly 'no error'
    }

    It 'accepts a link to a directory, a scope without facets and a facet that names another facet' {
        $root=& $newWorkspace
        & $write $root '.agents/scripts.md' (& $front 'scope' 'scripts/**' '' "RAC-PS-001 [d](../docs/) [d2](../docs)`n")
        & $write $root '.agents/testing.md' (& $front 'facet' '**' 'rac, testing')
        (& $failure $root)|Should -BeExactly 'no error'
    }

    It 'accepts a procedure with numbered steps and a Done when section, without its own name in facets' {
        $root=& $newWorkspace
        & $write $root 'AGENTS.md' (& $agents '' '' '[o](.agents/other.md)')
        & $write $root '.agents/other.md' (& $front 'procedure' 'scripts/**' 'testing' "# Add a thing`n`n1. Write it.`n2. Test it.`n`n## Done when`n`n- The check passes.`n")
        (& $failure $root)|Should -BeExactly 'no error'
        @(Get-QuietAgentInstructionFiles -WorkspaceRoot $root)[1].Kind|Should -BeExactly 'procedure'
    }

    It 'rejects every cited requirement when the index is missing' {
        $root=& $newWorkspace
        & $write $root 'AGENTS.md' "## Scopes`n[``**``](.agents/scripts.md)`n## Facets`n[t](.agents/testing.md)`n"
        [IO.File]::Delete([IO.Path]::Combine($root,'.agents','rac.md'))
        & $write $root '.agents/scripts.md' (& $front 'scope' '**' 'testing' "RAC-PS-001`n")
        (& $failure $root)|Should -BeExactly 'AgentInstructionsInvalid: .agents/scripts.md: RAC-PS-001 is not explained in .agents/rac.md'
    }

    It 'holds for generated decompositions and reports one injected defect' {
        $defects=@{
            none=''
            unrouted='AGENTS.md does not link to it'
            unknownFacet='unknown facet zz-unknown'
            missingScope='scope matches nothing in the workspace: zz-missing/**'
            brokenLink='broken link .agents/zz-missing.md'
            import='@ imports are not allowed; use a Markdown link'
            oversized='lines exceed 120; split it into smaller concepts'
            unexplained='RAC-ZZ-999 is not explained in .agents/rac.md'
        }
        $null=Invoke-QuietProperty -Name 'agent instruction decomposition' -Seed (Get-QuietTestSeed) -Count 24 -Generator {
            param($random)
            $facets=@(1..$random.Next(1,4)|ForEach-Object {'f'+$_+(New-QuietRandomString $random -Alphabet 'abc0-' -MinLength 0 -MaxLength 5)})
            $scopes=@(0..$random.Next(0,3)|Select-Object -Skip 1|ForEach-Object {'s'+$_+(New-QuietRandomString $random -Alphabet 'xyz9-' -MinLength 0 -MaxLength 5)})
            @{
                Facets=$facets
                Procedures=@(0..$random.Next(0,2)|Select-Object -Skip 1|ForEach-Object {'p'+$_+(New-QuietRandomString $random -Alphabet 'klm7-' -MinLength 0 -MaxLength 5)})
                Scopes=@(foreach($scope in $scopes){@{Name=$scope;Facets=[string[]](Get-QuietRandomSubset $random $facets);Paths=@(Get-QuietRandomItem $random @('**','scripts/**','global.json','docs/**, scripts/lib/*.psm1'))}})
                Body=New-QuietRandomString $random -Alphabet "abc `n#-*" -MinLength 0 -MaxLength 200
                Defect=Get-QuietRandomItem $random @('none','unrouted','unknownFacet','missingScope','brokenLink','import','oversized','unexplained')
                Target=$random.Next(0,100)
            }
        } -Property {
            param($case)
            $root=& $newWorkspace
            $names=@($case.Facets)+@($case.Scopes|ForEach-Object {$_.Name})+@($case.Procedures)
            $victim=$names[$case.Target%$names.Count]
            foreach($name in $names){
                $scope=$case.Scopes|Where-Object {$_.Name -ceq $name}
                $procedure=$name -cin $case.Procedures
                $kind=$scope ? 'scope' : $procedure ? 'procedure' : 'facet'
                $paths=$scope ? $scope.Paths : '**'
                $list=@($scope ? $scope.Facets : $procedure ? $case.Facets[0] : $name)
                $body=$case.Body+($procedure ? "`n1. Step.`n`n## Done when`n" : '')
                if($name -ceq $victim){
                    if($case.Defect -ceq 'unknownFacet'){$list+='zz-unknown'}
                    if($case.Defect -ceq 'missingScope'){$paths='zz-missing/**'}
                    if($case.Defect -ceq 'brokenLink'){$body+="`n[x](zz-missing.md)"}
                    if($case.Defect -ceq 'import'){$body+="`n@zz-import.md"}
                    if($case.Defect -ceq 'oversized'){$body+="`n"*130}
                    if($case.Defect -ceq 'unexplained'){$body+="`nRAC-ZZ-999"}
                }
                & $write $root ('.agents/'+$name+'.md') (& $front $kind $paths ($list -join ', ') $body)
            }
            # Each file is routed under the heading of its kind; a scope route names the first scope of its file.
            $routed=@{Scopes=@();Facets=@();Procedures=@()}
            foreach($name in $names|Where-Object {$case.Defect -cne 'unrouted' -or $_ -cne $victim}){
                $scope=$case.Scopes|Where-Object {$_.Name -ceq $name}
                if($scope){
                    $pattern=($name -ceq $victim -and $case.Defect -ceq 'missingScope') ? 'zz-missing/**' : ([string]$scope.Paths).Split(',')[0]
                    $routed.Scopes+='[`'+$pattern+'`](.agents/'+$name+'.md)'
                }
                elseif($name -cin $case.Procedures){$routed.Procedures+="[$name](.agents/$name.md)"}
                else{$routed.Facets+="[$name](.agents/$name.md)"}
            }
            & $write $root 'AGENTS.md' (& $agents ($routed.Scopes -join ' ') ($routed.Facets -join ' ') ($routed.Procedures -join ' '))
            $message=& $failure $root
            # A facet whose scopes change also breaks the rule that a facet applies to every path, so the victim may report more than its defect.
            $own='\.agents/'+[regex]::Escape($victim)+'\.md: [^;]*'
            $expected=$case.Defect -ceq 'none' ? '\Ano error\z' : '\AAgentInstructionsInvalid: (?:'+$own+'; )*'+$own+[regex]::Escape($defects[$case.Defect])+'\z'
            if($message -cnotmatch $expected){throw ('unexpected outcome: '+$message)}
        }
    }

    It 'answers hostile content with a result or the typed error only' {
        $fragments=@("---`n","kind: scope`n","kind: facet`n",'kind:',"scopes: ../, /, \\, C:, **`n","scopes: **`n","facets: ,,,`n","facets: testing`n",'](','[a](',')','#',
            'RAC-PS-001','| RAC-A-000 |',"`n## Scopes`n","`n## Facets`n","`n## Procedures`n",'`','[`','.agents/scripts.md','Thing.psm1','zz.ps1','x.yml',"`n@","`r","`n",[string][char]0,[string][char]9,[string][char]0xE9,'(?<','*','[','\','Q:x','..','%20',' ')
        $null=Invoke-QuietProperty -Name 'agent instruction fuzz' -Seed (Get-QuietTestSeed) -Count 60 -Generator {
            param($random)
            $text={param($random)(@(1..$random.Next(1,25)|ForEach-Object {
                switch($random.Next(0,4)){0{New-QuietFuzzPath $random}1{New-QuietRandomString $random -Alphabet "ab ](`n" -MinLength 0 -MaxLength 30}default{Get-QuietRandomItem $random $fragments}}
            }) -join '')}
            @{
                Root=& $text $random
                Files=@(1..$random.Next(1,4)|ForEach-Object {@{Name=(Get-QuietRandomItem $random @('scripts.md','testing.md','rac.md','Upper.md','a b.md','x.txt','zz.md'));Text=(& $text $random)}})
            }
        } -Property {
            param($case)
            $root=& $newWorkspace
            [IO.File]::WriteAllText([IO.Path]::Combine($root,'AGENTS.md'),$case.Root)
            foreach($file in $case.Files){[IO.File]::WriteAllText([IO.Path]::Combine($root,'.agents',$file.Name),$file.Text)}
            $message=& $failure $root
            if($message -cne 'no error' -and !$message.StartsWith('AgentInstructionsInvalid: ',[StringComparison]::Ordinal)){throw ('untyped error: '+$message)}
        }
    }
}

Describe 'Format-QuietAgentInstructionTable' {
    It 'aligns text to the left, numbers to the right and totals the sizes' {
        $files=@(
            [pscustomobject]@{Path='AGENTS.md';Kind='root';Scopes=@();Facets=@();Lines=40;Bytes=2000;Tokens=500}
            [pscustomobject]@{Path='.agents/scripts.md';Kind='scope';Scopes=@('scripts/**','global.json');Facets=@('testing','rac');Lines=7;Bytes=123;Tokens=31}
        )
        $expected=@(
            '| File               | Kind  | Scopes                      | Facets       | Lines | Bytes | Tokens | Budget |'
            '| ------------------ | ----- | --------------------------- | ------------ | ----: | ----: | -----: | -----: |'
            '| AGENTS.md          | root  |                             |              |    40 |  2000 |    500 |    34% |'
            '| .agents/scripts.md | scope | `scripts/**`, `global.json` | testing, rac |     7 |   123 |     31 |     3% |'
            '| Total              |       |                             |              |    47 |  2123 |    531 |        |'
        )
        $lines=@(Format-QuietAgentInstructionTable -File $files)
        $lines.Count|Should -Be 5
        for($index=0;$index -lt 5;$index++){$lines[$index]|Should -BeExactly $expected[$index]}
    }

    It 'widens a numeric column for a value longer than its header and shows a full budget' {
        $lines=@(Format-QuietAgentInstructionTable -File @([pscustomobject]@{Path='AGENTS.md';Kind='root';Scopes=@();Facets=@();Lines=1234567;Bytes=1;Tokens=1500}))
        $lines|Should -Be @(
            '| File      | Kind | Scopes | Facets |   Lines | Bytes | Tokens | Budget |'
            '| --------- | ---- | ------ | ------ | ------: | ----: | -----: | -----: |'
            '| AGENTS.md | root |        |        | 1234567 |     1 |   1500 |   100% |'
            '| Total     |      |        |        | 1234567 |     1 |   1500 |        |'
        )
    }

    It 'formats the records of a real workspace' {
        $files=@(Get-QuietAgentInstructionFiles -WorkspaceRoot (& $newWorkspace))
        $lines=@(Format-QuietAgentInstructionTable -File $files)
        $lines.Count|Should -Be 7
        $lines[3].Contains('| facet | `**`')|Should -BeTrue
        @($lines|ForEach-Object {$_.Length}|Sort-Object -Unique).Count|Should -Be 1
    }
}
