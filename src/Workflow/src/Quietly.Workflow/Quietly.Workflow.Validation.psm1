#requires -Version 7.7
Set-StrictMode -Version Latest

function Get-QuietWorkflowCommandShape {
    <#
    .SYNOPSIS
    Splits one command of a description into its name, positional arguments and named arguments.
    .PARAMETER Command
    Command of the syntax tree.
    .PARAMETER Switch
    Named arguments that never take a value.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Management.Automation.Language.CommandAst]$Command, [string[]]$Switch = @())
    $positional = [Collections.Generic.List[Management.Automation.Language.Ast]]::new()
    $named = [ordered]@{}
    $elements = $Command.CommandElements
    for ($index = 1; $index -lt $elements.Count; $index++) {
        $element = $elements[$index]
        if ($element -isnot [Management.Automation.Language.CommandParameterAst]) { $positional.Add($element); continue }
        $name = $element.ParameterName
        if ($element.Argument) { $named[$name] = $element.Argument; continue }
        $next = if ($index + 1 -lt $elements.Count) { $elements[$index + 1] } else { $null }
        if ($name -in $Switch -or $null -eq $next -or $next -is [Management.Automation.Language.CommandParameterAst]) {
            $named[$name] = $true
            continue
        }
        $named[$name] = $next
        $index++
    }
    [pscustomobject]@{ Name = $Command.GetCommandName(); Positional = $positional; Named = $named; Ast = $Command }
}

function Get-QuietWorkflowConstant {
    <#
    .SYNOPSIS
    Returns the literal words of an argument, or nothing when the argument is not made of literal words.
    .PARAMETER Ast
    One word, or a comma-separated list of words.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Ast)
    if ($Ast -is [Management.Automation.Language.StringConstantExpressionAst]) { return $Ast.Value }
    if ($Ast -is [Management.Automation.Language.ArrayLiteralAst]) {
        $values = @($Ast.Elements | Where-Object { $_ -is [Management.Automation.Language.StringConstantExpressionAst] } | ForEach-Object { $_.Value })
        if ($values.Count -eq $Ast.Elements.Count) { return $values }
    }
}

function Get-QuietWorkflowStatementCommand {
    <#
    .SYNOPSIS
    Returns the single plain command of a statement, or nothing when the statement is anything else.
    .PARAMETER Statement
    Statement of the syntax tree.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Management.Automation.Language.Ast]$Statement)
    if ($Statement -isnot [Management.Automation.Language.PipelineAst] -or $Statement.PipelineElements.Count -ne 1) { return $null }
    $command = $Statement.PipelineElements[0]
    if ($command -isnot [Management.Automation.Language.CommandAst]) { return $null }
    if ($command.InvocationOperator -ne [Management.Automation.Language.TokenKind]::Unknown -or $command.Redirections.Count) { return $null }
    if (!$command.GetCommandName()) { return $null }
    $command
}

function Get-QuietWorkflowScriptParameter {
    <#
    .SYNOPSIS
    Reads the parameter names of one script without running it.
    .PARAMETER Path
    Script file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (![IO.File]::Exists($Path)) { return $null }
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    $names = [Collections.Generic.List[string]]::new()
    if ($ast.ParamBlock) {
        foreach ($parameter in $ast.ParamBlock.Parameters) { $names.Add($parameter.Name.VariablePath.UserPath) }
        $preview = @($ast.ParamBlock.Attributes | Where-Object { $_.TypeName.Name -eq 'CmdletBinding' } | ForEach-Object { $_.NamedArguments } |
            Where-Object { $_.ArgumentName -eq 'SupportsShouldProcess' })
        if ($preview.Count) { $names.Add('WhatIf'); $names.Add('Confirm') }
    }
    [pscustomobject]@{ Names = $names.ToArray(); Dynamic = $null -ne $ast.DynamicParamBlock }
}

function Add-QuietWorkflowViolation {
    <#
    .SYNOPSIS
    Records one violation of a description, with its code and position.
    .PARAMETER State
    Analysis state.
    .PARAMETER Code
    Violation code.
    .PARAMETER Ast
    Element at fault; absent for the file as a whole.
    .PARAMETER Message
    What is wrong, in one sentence.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][string]$Code, [AllowNull()][object]$Ast, [Parameter(Mandatory)][string]$Message)
    $State.Violations.Add([pscustomobject]@{
        Code = $Code
        Line = $(if ($Ast) { $Ast.Extent.StartLineNumber } else { 1 })
        Column = $(if ($Ast) { $Ast.Extent.StartColumnNumber } else { 1 })
        Message = $Message
    })
}

function Test-QuietWorkflowTaskBody {
    <#
    .SYNOPSIS
    Checks the steps of a task body, or of one variant block inside it.
    .PARAMETER State
    Analysis state.
    .PARAMETER Body
    Script block holding the steps.
    .PARAMETER Parameter
    Parameters that the task declares.
    .PARAMETER InVariant
    Set inside a variant block, where another variant block is refused.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][Management.Automation.Language.ScriptBlockAst]$Body,
        [AllowEmptyCollection()][string[]]$Parameter = @(),
        [switch]$InVariant
    )
    $statements = @()
    if ($Body.EndBlock) { $statements = @($Body.EndBlock.Statements) }
    foreach ($statement in $statements) {
        $command = Get-QuietWorkflowStatementCommand -Statement $statement
        if (!$command) { Add-QuietWorkflowViolation $State 'WorkflowStatementNotAllowed' $statement 'A task holds steps only: Run, Exec, Ask, Show, In, or a dialect keyword.'; continue }
        $name = $command.GetCommandName()
        $dialect = $State.TaskDialect -contains $name
        if ($name -notin @('Run', 'Exec', 'Ask', 'Show', 'In') -and !$dialect) {
            Add-QuietWorkflowViolation $State 'WorkflowKeywordUnknown' $command "'$name' is not a step keyword."
            continue
        }
        $null = $State.Accepted.Add($command)
        if ($dialect -or $name -eq 'Exec') {
            if ($command.CommandElements.Count -lt 2) { Add-QuietWorkflowViolation $State 'WorkflowStepInvalid' $command "'$name' needs at least one argument." }
            continue
        }
        $shape = Get-QuietWorkflowCommandShape -Command $command -Switch @('Optional')
        $first = @(if ($shape.Positional.Count) { Get-QuietWorkflowConstant $shape.Positional[0] })
        switch ($name) {
            'In' {
                $block = if ($shape.Positional.Count -eq 2) { $shape.Positional[1] } else { $null }
                if ($first.Count -ne 1 -or $block -isnot [Management.Automation.Language.ScriptBlockExpressionAst] -or $shape.Named.Count) {
                    Add-QuietWorkflowViolation $State 'WorkflowStepInvalid' $command 'In takes one variant and one block.'
                    break
                }
                if ($InVariant) { Add-QuietWorkflowViolation $State 'WorkflowVariantNested' $command 'A variant block holds no other variant block.'; break }
                if ($State.Variants.Count -and $first[0] -cnotin $State.Variants) {
                    Add-QuietWorkflowViolation $State 'WorkflowVariantUnknown' $shape.Positional[0] "'$($first[0])' is not a declared variant."
                }
                Test-QuietWorkflowTaskBody -State $State -Body $block.ScriptBlock -Parameter $Parameter -InVariant
            }
            'Run' {
                if ($first.Count -ne 1 -or $first[0] -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9-]*\.ps1\z') {
                    Add-QuietWorkflowViolation $State 'WorkflowScriptUnknown' $command 'Run takes the file name of one script.'
                    break
                }
                if (!$State.ScriptRoot) { break }
                if (!$State.Scripts.ContainsKey($first[0])) {
                    $State.Scripts[$first[0]] = Get-QuietWorkflowScriptParameter -Path ([IO.Path]::Combine($State.ScriptRoot, $first[0]))
                }
                $script = $State.Scripts[$first[0]]
                if (!$script) { Add-QuietWorkflowViolation $State 'WorkflowScriptUnknown' $shape.Positional[0] "'$($first[0])' is not a script of the flow."; break }
                if ($script.Dynamic) { break }
                foreach ($element in $command.CommandElements) {
                    if ($element -is [Management.Automation.Language.CommandParameterAst] -and $element.ParameterName -notin $script.Names) {
                        Add-QuietWorkflowViolation $State 'WorkflowScriptParameterUnknown' $element "'$($first[0])' has no parameter '$($element.ParameterName)'."
                    }
                }
            }
            'Ask' {
                $kinds = @($shape.Named.Keys | Where-Object { $_ -in @('Choose', 'ChooseMany', 'Text', 'File') })
                $unknown = @($shape.Named.Keys | Where-Object { $_ -notin @('Choose', 'ChooseMany', 'Text', 'File', 'Title', 'Default', 'Example', 'Optional') })
                if ($first.Count -ne 1 -or $shape.Positional.Count -ne 1 -or $kinds.Count -ne 1 -or $unknown.Count) {
                    Add-QuietWorkflowViolation $State 'WorkflowAskInvalid' $command 'Ask takes one parameter name and exactly one of -Choose, -ChooseMany, -Text, -File.'
                    break
                }
                if ($first[0] -notin $Parameter -and $first[0] -ne $State.VariantName) {
                    Add-QuietWorkflowViolation $State 'WorkflowAskParameterUnknown' $shape.Positional[0] "The task declares no parameter '$($first[0])'."
                }
            }
            'Show' {
                if ($first.Count -ne 1 -or $shape.Positional.Count -ne 1 -or $shape.Named.Count) {
                    Add-QuietWorkflowViolation $State 'WorkflowStepInvalid' $command 'Show takes the name of one view.'
                    break
                }
                if ($State.Views.Count -and $first[0] -cnotin $State.Views) {
                    Add-QuietWorkflowViolation $State 'WorkflowViewUnknown' $shape.Positional[0] "'$($first[0])' is not a declared view."
                }
            }
        }
    }
}

function Test-QuietWorkflowReference {
    <#
    .SYNOPSIS
    Checks the variables and the facts that one declaration reads.
    .PARAMETER State
    Analysis state.
    .PARAMETER Ast
    Declaration to scan.
    .PARAMETER Parameter
    Parameters that the declaration may read besides Fact, Flow and Route.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][Management.Automation.Language.Ast]$Ast, [AllowEmptyCollection()][string[]]$Parameter = @())
    $allowed = @('Fact', 'Flow', 'Route', 'true', 'false', 'null') + $Parameter
    foreach ($variable in $Ast.FindAll({ param($node) $node -is [Management.Automation.Language.VariableExpressionAst] }, $true)) {
        $name = $variable.VariablePath.UserPath
        if ($name -notin $allowed) {
            Add-QuietWorkflowViolation $State 'WorkflowVariableUnknown' $variable "A description reads `$Fact, `$Flow, `$Route and declared parameters, not `$$name."
            continue
        }
        if ($name -ne 'Fact' -or !$State.Facts.Count) { continue }
        $member = $variable.Parent
        if ($member -isnot [Management.Automation.Language.MemberExpressionAst] -or $member.Expression -ne $variable) {
            Add-QuietWorkflowViolation $State 'WorkflowFactUnknown' $variable 'Read one named fact: $Fact.<Name>.'
            continue
        }
        $fact = @(Get-QuietWorkflowConstant $member.Member)
        if ($fact.Count -ne 1 -or $fact[0] -cnotin $State.Facts) {
            Add-QuietWorkflowViolation $State 'WorkflowFactUnknown' $member "'$($member.Member.Extent.Text)' is not a declared fact."
        }
    }
}

function Test-QuietWorkflowLiteralArgument {
    <#
    .SYNOPSIS
    Checks that a declaration is written with literal words, lists of words, blocks and literal tables only.
    .DESCRIPTION
    The arguments of a declaration are evaluated when the description loads. Literal ones make the load free
    of effects; a block is kept and evaluated later, under the rules of its own content.
    .PARAMETER State
    Analysis state.
    .PARAMETER Command
    Declaration to check.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][Management.Automation.Language.CommandAst]$Command)
    for ($index = 1; $index -lt $Command.CommandElements.Count; $index++) {
        $element = $Command.CommandElements[$index]
        if ($element -is [Management.Automation.Language.CommandParameterAst]) {
            if (!$element.Argument) { continue }
            $element = $element.Argument
        }
        if ($element -is [Management.Automation.Language.ScriptBlockExpressionAst]) { continue }
        if ($element.GetType() -eq [Management.Automation.Language.ConstantExpressionAst] -or $element.GetType() -eq [Management.Automation.Language.StringConstantExpressionAst]) { continue }
        if ($element -is [Management.Automation.Language.ArrayLiteralAst] -and
            !@($element.Elements | Where-Object { $_.GetType() -ne [Management.Automation.Language.StringConstantExpressionAst] }).Count) { continue }
        if ($element -is [Management.Automation.Language.HashtableAst]) {
            try { $null = $element.SafeGetValue(); continue } catch { $null = $_ }
        }
        Add-QuietWorkflowViolation $State 'WorkflowArgumentNotLiteral' $element 'A declaration takes literal words, lists of words, blocks and literal tables.'
    }
}

function Get-QuietWorkflowAnalysis {
    <#
    .SYNOPSIS
    Reads a description as a syntax tree and lists what it declares wrongly, without executing it.
    .PARAMETER Path
    Description file.
    .PARAMETER Definition
    What the consumer declares: Dialect, Fact, View, Authorization, ScriptRoot, VariantName, Variant.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][hashtable]$Definition)
    $state = @{
        Violations = [Collections.Generic.List[object]]::new()
        Accepted = [Collections.Generic.HashSet[Management.Automation.Language.Ast]]::new()
        Scripts = @{}
        ScriptRoot = [string]$Definition['ScriptRoot']
        Facts = @($Definition['Fact'] | Where-Object { $_ })
        Views = @($Definition['View'] | Where-Object { $_ })
        Authorizations = @($Definition['Authorization'] | Where-Object { $_ })
        Variants = @($Definition['Variant'] | Where-Object { $_ })
        VariantName = [string]$Definition['VariantName']
        NamePattern = '\A[A-Za-z][A-Za-z0-9-]*\z'
        TaskDialect = @()
        FlowDialect = @()
    }
    $dialect = $Definition['Dialect']
    if ($null -eq $dialect) { $dialect = @{} }
    foreach ($keyword in @($dialect.Keys)) {
        $entry = $dialect[$keyword]
        if ($keyword -in @('Flow', 'Task', 'Line', 'Route', 'Run', 'Exec', 'Ask', 'Show', 'In') -or $keyword -cnotmatch '\A[A-Za-z][A-Za-z0-9]*\z' -or
            $entry -isnot [hashtable] -or $entry['Level'] -cnotin @('Flow', 'Task') -or $entry['Expand'] -isnot [scriptblock]) {
            throw ('WorkflowDialectInvalid: ' + $keyword)
        }
        if ($entry['Level'] -ceq 'Task') { $state.TaskDialect += $keyword } else { $state.FlowDialect += $keyword }
    }
    if (![IO.File]::Exists($Path)) { throw ('WorkflowDescriptionMissing: ' + $Path) }
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    foreach ($problem in @($errors)) {
        $state.Violations.Add([pscustomobject]@{ Code = 'WorkflowParseError'; Line = $problem.Extent.StartLineNumber; Column = $problem.Extent.StartColumnNumber; Message = $problem.Message })
    }
    if ($state.Violations.Count) { return [pscustomobject]@{ Ast = $ast; Violations = $state.Violations.ToArray() } }

    foreach ($node in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        Add-QuietWorkflowViolation $state 'WorkflowFunctionNotAllowed' $node 'A description declares no function.'
    }
    foreach ($node in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.AssignmentStatementAst] }, $true)) {
        Add-QuietWorkflowViolation $state 'WorkflowAssignmentNotAllowed' $node 'A description assigns nothing.'
    }
    foreach ($node in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -or
            $node -is [Management.Automation.Language.TypeExpressionAst] -or $node -is [Management.Automation.Language.RedirectionAst] }, $true)) {
        Add-QuietWorkflowViolation $state 'WorkflowExpressionNotAllowed' $node 'A description calls no method, reads no type and redirects nothing.'
    }
    if ($ast.ParamBlock -or $ast.BeginBlock -or $ast.ProcessBlock -or $ast.DynamicParamBlock -or $ast.UsingStatements.Count) {
        Add-QuietWorkflowViolation $state 'WorkflowStatementNotAllowed' $null 'A description holds one Flow declaration and nothing else.'
    }
    $flows = [Collections.Generic.List[Management.Automation.Language.CommandAst]]::new()
    $top = @()
    if ($ast.EndBlock) { $top = @($ast.EndBlock.Statements) }
    foreach ($statement in $top) {
        $command = Get-QuietWorkflowStatementCommand -Statement $statement
        $name = if ($command) { $command.GetCommandName() } else { $null }
        if ($name -eq 'Flow') { $flows.Add($command); $null = $state.Accepted.Add($command); continue }
        if ($name -eq 'Set-StrictMode' -and $command.Extent.Text -cmatch '\ASet-StrictMode\s+-Version\s+Latest\z') { $null = $state.Accepted.Add($command); continue }
        Add-QuietWorkflowViolation $state 'WorkflowStatementNotAllowed' $statement 'A description holds one Flow declaration and nothing else.'
    }
    if ($flows.Count -ne 1) {
        Add-QuietWorkflowViolation $state 'WorkflowFlowCount' $(if ($flows.Count) { $flows[1] } else { $null }) "A description declares exactly one Flow, not $($flows.Count)."
    }

    $tasks = [ordered]@{}
    $lines = [ordered]@{}
    $lineUses = [Collections.Generic.List[object]]::new()
    foreach ($flow in $flows) {
        $shape = Get-QuietWorkflowCommandShape -Command $flow
        Test-QuietWorkflowLiteralArgument -State $state -Command $flow
        $body = if ($shape.Positional.Count -eq 2) { $shape.Positional[1] } else { $null }
        $settings = @($shape.Named.Keys | Where-Object { $shape.Named[$_] -isnot [Management.Automation.Language.Ast] })
        if ($shape.Positional.Count -ne 2 -or @(Get-QuietWorkflowConstant $shape.Positional[0] | Where-Object { $_ -cmatch $state.NamePattern }).Count -ne 1 -or
            $body -isnot [Management.Automation.Language.ScriptBlockExpressionAst] -or $settings.Count) {
            Add-QuietWorkflowViolation $state 'WorkflowFlowInvalid' $flow 'Flow takes a name, settings as -Name value pairs, and one block.'
            continue
        }
        $statements = @()
        if ($body.ScriptBlock.EndBlock) { $statements = @($body.ScriptBlock.EndBlock.Statements) }
        foreach ($statement in $statements) {
            $command = Get-QuietWorkflowStatementCommand -Statement $statement
            if (!$command) { Add-QuietWorkflowViolation $state 'WorkflowStatementNotAllowed' $statement 'A flow holds declarations only: Task, Line, Route, or a dialect keyword.'; continue }
            $name = $command.GetCommandName()
            if ($name -notin @('Task', 'Line', 'Route') -and $state.FlowDialect -notcontains $name) {
                Add-QuietWorkflowViolation $state 'WorkflowKeywordUnknown' $command "'$name' is not a declaration keyword."
                continue
            }
            $null = $state.Accepted.Add($command)
            $declaration = Get-QuietWorkflowCommandShape -Command $command
            Test-QuietWorkflowLiteralArgument -State $state -Command $command
            $first = @(if ($declaration.Positional.Count) { Get-QuietWorkflowConstant $declaration.Positional[0] })
            if ($name -eq 'Task') {
                $taskBody = if ($declaration.Positional.Count -eq 2) { $declaration.Positional[1] } else { $null }
                $unknown = @($declaration.Named.Keys | Where-Object { $_ -notin @('When', 'Authorize', 'Typed', 'From', 'Help') -or $declaration.Named[$_] -isnot [Management.Automation.Language.Ast] })
                $blocks = @('When', 'Typed' | Where-Object { $declaration.Named.Contains($_) -and $declaration.Named[$_] -isnot [Management.Automation.Language.ScriptBlockExpressionAst] })
                if ($first.Count -ne 1 -or $first[0] -cnotmatch $state.NamePattern -or $taskBody -isnot [Management.Automation.Language.ScriptBlockExpressionAst] -or $unknown.Count -or $blocks.Count) {
                    Add-QuietWorkflowViolation $state 'WorkflowTaskInvalid' $command 'Task takes a name, -When, -Authorize, -Typed, -From, -Help, and one block.'
                    continue
                }
                if ($tasks.Contains($first[0])) { Add-QuietWorkflowViolation $state 'WorkflowTaskDuplicate' $declaration.Positional[0] "Task '$($first[0])' is declared twice."; continue }
                $tasks[$first[0]] = $command
                if ($declaration.Named.Contains('Authorize')) {
                    $authorization = @(Get-QuietWorkflowConstant $declaration.Named['Authorize'])
                    if ($authorization.Count -ne 1 -or ($state.Authorizations.Count -and $authorization[0] -cnotin $state.Authorizations)) {
                        Add-QuietWorkflowViolation $state 'WorkflowAuthorizationUnknown' $declaration.Named['Authorize'] "'$($declaration.Named['Authorize'].Extent.Text)' is not a declared authorization."
                    }
                }
                $parameters = @()
                if ($taskBody.ScriptBlock.ParamBlock) { $parameters = @($taskBody.ScriptBlock.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) }
                Test-QuietWorkflowTaskBody -State $state -Body $taskBody.ScriptBlock -Parameter $parameters
                Test-QuietWorkflowReference -State $state -Ast $command -Parameter $parameters
                continue
            }
            Test-QuietWorkflowReference -State $state -Ast $command
            if ($name -eq 'Line') {
                $members = @(if ($declaration.Positional.Count -eq 2) { Get-QuietWorkflowConstant $declaration.Positional[1] })
                if ($first.Count -ne 1 -or $first[0] -cnotmatch $state.NamePattern -or !$members.Count -or $declaration.Named.Count) {
                    Add-QuietWorkflowViolation $state 'WorkflowLineInvalid' $command 'Line takes a name and a list of task names.'
                    continue
                }
                if ($lines.Contains($first[0])) { Add-QuietWorkflowViolation $state 'WorkflowLineDuplicate' $declaration.Positional[0] "Line '$($first[0])' is declared twice."; continue }
                $lines[$first[0]] = [pscustomobject]@{ Ast = $declaration.Positional[1]; Tasks = $members }
                continue
            }
            if ($name -eq 'Route') {
                $unknown = @($declaration.Named.Keys | Where-Object { $_ -notin @('When', 'Line', 'OwnedBy', 'Name', 'Set') -or $declaration.Named[$_] -isnot [Management.Automation.Language.Ast] })
                $when = if ($declaration.Named.Contains('When')) { $declaration.Named['When'] } else { $null }
                if ($declaration.Positional.Count -or $unknown.Count -or $when -isnot [Management.Automation.Language.ScriptBlockExpressionAst] -or
                    $declaration.Named.Contains('Line') -eq $declaration.Named.Contains('OwnedBy')) {
                    Add-QuietWorkflowViolation $state 'WorkflowRouteInvalid' $command 'Route takes -When { } and either -Line or -OwnedBy, with optional -Name and -Set.'
                    continue
                }
            }
            if ($declaration.Named.Contains('Line')) {
                $lineValue = $declaration.Named['Line']
                $lineUses.Add([pscustomobject]@{ Ast = $(if ($lineValue -is [Management.Automation.Language.Ast]) { $lineValue } else { $command }); Names = @(Get-QuietWorkflowConstant $lineValue) })
            }
        }
    }
    foreach ($line in $lines.Keys) {
        foreach ($task in $lines[$line].Tasks) {
            if (!$tasks.Contains($task)) { Add-QuietWorkflowViolation $state 'WorkflowLineTaskUnknown' $lines[$line].Ast "Line '$line' names the undeclared task '$task'." }
        }
    }
    foreach ($use in $lineUses) {
        if ($use.Names.Count -ne 1 -or !$lines.Contains($use.Names[0])) {
            Add-QuietWorkflowViolation $state 'WorkflowRouteLineUnknown' $use.Ast "'$($use.Ast.Extent.Text)' is not a declared line."
        }
    }
    foreach ($command in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true)) {
        if ($state.Accepted.Contains($command)) { continue }
        # A command already reported as an unknown keyword or a refused statement is not reported twice.
        $reported = @($state.Violations | Where-Object { $_.Line -eq $command.Extent.StartLineNumber -and $_.Column -eq $command.Extent.StartColumnNumber })
        if (!$reported.Count) { Add-QuietWorkflowViolation $state 'WorkflowCommandNotAllowed' $command "A description calls keywords only, not '$($command.Extent.Text.Split([char]10)[0].Trim())'." }
    }
    [pscustomobject]@{
        Ast = $ast
        Violations = @($state.Violations | Sort-Object -Property Line, Column, Code -Unique)
    }
}

function Test-QuietWorkflow {
    <#
    .SYNOPSIS
    Checks a workflow description on its syntax tree, without executing it.
    .DESCRIPTION
    Returns Valid and the violations, each with a code, a line and a column. Lists given by the consumer
    (facts, views, authorizations, variants, script directory) are checked only when they are given.
    .PARAMETER Path
    Description file.
    .PARAMETER Dialect
    Extra keywords of the consumer: name to @{Level='Flow'|'Task'; Expand={ param($arguments) ... }}.
    .PARAMETER Fact
    Names of the facts that the description may read.
    .PARAMETER View
    Names of the views that Show may draw.
    .PARAMETER Authorization
    Names that -Authorize may take.
    .PARAMETER ScriptRoot
    Directory of the scripts that Run may start.
    .PARAMETER VariantName
    Name under which Ask may ask the variant.
    .PARAMETER Variant
    Names that In may take.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Path,
        [hashtable]$Dialect = @{},
        [string[]]$Fact = @(),
        [string[]]$View = @(),
        [string[]]$Authorization = @(),
        [string]$ScriptRoot,
        [string]$VariantName,
        [string[]]$Variant = @()
    )
    $definition = @{ Dialect = $Dialect; Fact = $Fact; View = $View; Authorization = $Authorization; ScriptRoot = $ScriptRoot; VariantName = $VariantName; Variant = $Variant }
    $analysis = Get-QuietWorkflowAnalysis -Path $Path -Definition $definition
    [pscustomobject]@{ Valid = !$analysis.Violations.Count; Path = [IO.Path]::GetFullPath($Path); Violations = @($analysis.Violations) }
}

Export-ModuleMember -Function 'Get-QuietWorkflowCommandShape','Get-QuietWorkflowConstant','Get-QuietWorkflowStatementCommand','Get-QuietWorkflowScriptParameter','Add-QuietWorkflowViolation','Test-QuietWorkflowTaskBody','Test-QuietWorkflowReference','Test-QuietWorkflowLiteralArgument','Get-QuietWorkflowAnalysis','Test-QuietWorkflow'
