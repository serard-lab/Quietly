#requires -Version 7.7
Set-StrictMode -Version Latest

function Get-QuietAstTypePredicate {
    <#
    .SYNOPSIS
    Returns the compiled predicate that tells whether an AST node is of one type, built once per type and process.
    .DESCRIPTION
    Ast.FindAll calls its predicate once per node of the tree. A script block costs a PowerShell invocation per node,
    seconds for a workspace; this predicate is a delegate compiled from an expression tree, so only the matching nodes
    reach PowerShell. Error: AstSearchTypeInvalid: <type>, for a type that does not derive from
    System.Management.Automation.Language.Ast.
    .PARAMETER Type
    AST type, such as [System.Management.Automation.Language.CommandAst].
    #>
    [CmdletBinding()]
    [OutputType([Func[Management.Automation.Language.Ast,bool]])]
    param([Parameter(Mandatory)][type]$Type)
    if(![Management.Automation.Language.Ast].IsAssignableFrom($Type)){throw ('AstSearchTypeInvalid: '+$Type.FullName)}
    # One compiled type test per AST type, shared by every search of the process.
    if($null -eq (Get-Variable -Name AstTypePredicates -Scope Script -ValueOnly -ErrorAction Ignore)){$script:AstTypePredicates=[Collections.Generic.Dictionary[type,Func[Management.Automation.Language.Ast,bool]]]::new()}
    $predicate=$null
    if(!$script:AstTypePredicates.TryGetValue($Type,[ref]$predicate)){
        $node=[Linq.Expressions.Expression]::Parameter([Management.Automation.Language.Ast])
        $predicate=[Linq.Expressions.Expression]::Lambda[Func[Management.Automation.Language.Ast,bool]]([Linq.Expressions.Expression]::TypeIs($node,$Type),$node).Compile()
        $script:AstTypePredicates[$Type]=$predicate
    }
    ,$predicate
}

function Find-QuietAst {
    <#
    .SYNOPSIS
    Returns every node of one type in a parsed source, nested script blocks and function bodies included, in source order.
    .DESCRIPTION
    The AST equivalent of a text search, without its false matches in comments or longer strings, and without a
    PowerShell call per node: see Get-QuietAstTypePredicate. Filter the returned nodes, which are few, in PowerShell.
    Error: AstSearchTypeInvalid: <type>.
    .PARAMETER Ast
    Parsed source, or any node of it: the search covers that node and its descendants.
    .PARAMETER Type
    AST type to return.
    .PARAMETER TopLevel
    Leaves out the nodes inside nested script blocks and function bodies, as Ast.FindAll does when its second argument
    is false.
    #>
    [CmdletBinding()]
    [OutputType([Management.Automation.Language.Ast])]
    param([Parameter(Mandatory)][Management.Automation.Language.Ast]$Ast,[Parameter(Mandatory)][type]$Type,[switch]$TopLevel)
    $Ast.FindAll((Get-QuietAstTypePredicate -Type $Type),!$TopLevel)
}

Export-ModuleMember -Function Find-QuietAst,Get-QuietAstTypePredicate
