#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'AstSearch'
    $script:seed=Get-QuietTestSeed
    $script:parse={param([string]$Text)
        $tokens=$null;$errors=$null
        $ast=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
        $errors.Count|Should -Be 0 -Because $Text
        $ast
    }
    $script:command=[Management.Automation.Language.CommandAst]
    # Statements whose commands sit at the top level, in a nested script block, in a function body and in a subexpression.
    $script:snippets=@('Get-A','Get-B -X 1','{ Get-C }','function F { Get-D }','if($x){ Get-E }','"$(Get-F)"','$x = 1','& { Get-G; { Get-H } }','foreach($i in 1){ Get-I }','# Get-J','''Get-K''')
}

Describe 'Find-QuietAst' {
    It 'returns every node of the type, nested script blocks and function bodies included, in source order' {
        $ast=& $parse "Get-A`n{ Get-B }`nfunction F { Get-C }`nif(`$x){ Get-D }`n# Get-E`n'Get-F'"
        @(Find-QuietAst -Ast $ast -Type $command|ForEach-Object {$_.GetCommandName()}) -join '|'|Should -BeExactly 'Get-A|Get-B|Get-C|Get-D'
    }

    It 'leaves out the nodes inside nested script blocks and function bodies with TopLevel' {
        $ast=& $parse "Get-A`n{ Get-B }`nfunction F { Get-C }`nif(`$x){ Get-D }"
        @(Find-QuietAst -Ast $ast -Type $command -TopLevel|ForEach-Object {$_.GetCommandName()}) -join '|'|Should -BeExactly 'Get-A|Get-D'
    }

    It 'returns the nodes of every type that derives from the one asked' {
        $ast=& $parse "`$a = 1`nGet-A"
        $statements=@(Find-QuietAst -Ast $ast -Type ([Management.Automation.Language.StatementAst]))
        $statements|Should -Not -BeNullOrEmpty
        @($statements|Where-Object {$_ -is [Management.Automation.Language.AssignmentStatementAst]}).Count|Should -Be 1
        @($statements|Where-Object {$_ -is [Management.Automation.Language.PipelineAst]}).Count|Should -Be 1
    }

    It 'searches only the node it is given and its descendants, that node included' {
        $ast=& $parse "Get-A`nfunction F { Get-B; Get-C }"
        $function=@(Find-QuietAst -Ast $ast -Type ([Management.Automation.Language.FunctionDefinitionAst]))[0]
        @(Find-QuietAst -Ast $function -Type $command|ForEach-Object {$_.GetCommandName()}) -join '|'|Should -BeExactly 'Get-B|Get-C'
        @(Find-QuietAst -Ast $function -Type ([Management.Automation.Language.FunctionDefinitionAst]))|Should -HaveCount 1
    }

    It 'returns nothing when no node is of the type' {
        @(Find-QuietAst -Ast (& $parse '$a = 1') -Type $command)|Should -HaveCount 0
        @(Find-QuietAst -Ast (& $parse '') -Type $command)|Should -HaveCount 0
    }

    It 'refuses a type that is not an AST type' {
        {Find-QuietAst -Ast (& $parse 'Get-A') -Type ([string])}|Should -Throw -ExpectedMessage 'AstSearchTypeInvalid: System.String'
    }

    It 'finds the same nodes as Ast.FindAll with a script block, nested or not' {
        $null=Invoke-QuietProperty -Name 'ast-search' -Seed $seed -Count 200 -Generator {param($random)
            [string[]]@(foreach($index in 1..($random.Next(0,9))){Get-QuietRandomItem $random $snippets})
        } -Property {param($statements)
            $ast=& $parse ($statements -join "`n")
            foreach($nested in @($true,$false)){
                $expected=@($ast.FindAll({param($node)$node -is [Management.Automation.Language.CommandAst]},$nested)|ForEach-Object {$_.Extent.StartOffset})
                $actual=@(Find-QuietAst -Ast $ast -Type $command -TopLevel:(!$nested)|ForEach-Object {$_.Extent.StartOffset})
                $actual -join ','|Should -BeExactly ($expected -join ',') -Because ($statements -join ' ; ')
            }
        }
    }
}

Describe 'Get-QuietAstTypePredicate' {
    It 'tells whether a node is of the type' {
        $ast=& $parse 'Get-A'
        $predicate=Get-QuietAstTypePredicate -Type $command
        $predicate.Invoke(@(Find-QuietAst -Ast $ast -Type $command)[0])|Should -BeTrue
        $predicate.Invoke($ast)|Should -BeFalse
    }

    It 'returns the same compiled predicate for a type on every call, and another one for another type' {
        $first=Get-QuietAstTypePredicate -Type $command
        $second=Get-QuietAstTypePredicate -Type $command
        $other=Get-QuietAstTypePredicate -Type ([Management.Automation.Language.FunctionDefinitionAst])
        [object]::ReferenceEquals($first,$second)|Should -BeTrue
        [object]::ReferenceEquals($first,$other)|Should -BeFalse
        $first|Should -BeOfType ([Func[Management.Automation.Language.Ast,bool]])
    }

    It 'refuses <Type>' -ForEach @(
        @{Type=[string];Name='System.String'}
        @{Type=[object];Name='System.Object'}
        @{Type=[Management.Automation.Language.Token];Name='System.Management.Automation.Language.Token'}
    ) {
        {Get-QuietAstTypePredicate -Type $Type}|Should -Throw -ExpectedMessage ('AstSearchTypeInvalid: '+$Name)
    }
}
