#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Quietly.Workflow.Validation.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietWorkflowBuilderStack {
    <#
    .SYNOPSIS
    Returns the descriptions being loaded: a stack, so that a dialect may load another description while one is open.
    #>
    [CmdletBinding()]
    param()
    if (!(Get-Variable -Name QuietWorkflowBuilders -Scope Script -ErrorAction Ignore)) {
        $script:QuietWorkflowBuilders = [Collections.Generic.Stack[hashtable]]::new()
    }
    , $script:QuietWorkflowBuilders
}

function Get-QuietWorkflowBuilder {
    <#
    .SYNOPSIS
    Returns the description being loaded, or refuses a keyword used outside a load.
    #>
    [CmdletBinding()]
    param()
    $stack = Get-QuietWorkflowBuilderStack
    if (!$stack.Count) { throw 'WorkflowKeywordOutsideFlow' }
    $stack.Peek()
}

function Get-QuietWorkflowTaskOutline {
    <#
    .SYNOPSIS
    Lists the steps that a task body declares, read on its syntax tree.
    .PARAMETER Body
    Task body, or the block of one variant.
    .PARAMETER Variant
    Variant that the block belongs to; empty for the steps common to every variant.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Management.Automation.Language.ScriptBlockAst]$Body, [string]$Variant)
    if (!$Body.EndBlock) { return }
    foreach ($statement in $Body.EndBlock.Statements) {
        $command = Get-QuietWorkflowStatementCommand -Statement $statement
        if (!$command) { continue }
        $first = @(if ($command.CommandElements.Count -gt 1) { Get-QuietWorkflowConstant $command.CommandElements[1] })
        $target = if ($first.Count -eq 1) { $first[0] } else { $null }
        if ($command.GetCommandName() -eq 'In') {
            $block = $command.CommandElements[-1]
            if ($block -is [Management.Automation.Language.ScriptBlockExpressionAst]) { Get-QuietWorkflowTaskOutline -Body $block.ScriptBlock -Variant $target }
            continue
        }
        [pscustomobject]@{ Keyword = $command.GetCommandName(); Target = $target; Variant = $(if ($Variant) { $Variant } else { $null }); Line = $command.Extent.StartLineNumber }
    }
}

function Add-QuietWorkflowFlow {
    <#
    .SYNOPSIS
    The Flow keyword: names the flow, keeps its settings, and evaluates its declarations.
    .DESCRIPTION
    Called as Flow <name> [-<Setting> <value>]... { declarations }. The settings are free, so this function
    reads its arguments itself.
    #>
    $builder = Get-QuietWorkflowBuilder
    $items = @($args)
    if ($builder.Flow) { throw 'WorkflowFlowCount' }
    if ($items.Count -lt 2 -or ($items.Count % 2) -or $items[-1] -isnot [scriptblock]) { throw 'WorkflowFlowInvalid' }
    $settings = [ordered]@{}
    for ($index = 1; $index -lt $items.Count - 1; $index += 2) {
        $key = [string]$items[$index]
        if ($key -cnotmatch '\A-[A-Za-z][A-Za-z0-9]*\z' -or $settings.Contains($key.Substring(1))) { throw ('WorkflowFlowInvalid: ' + $key) }
        $settings[$key.Substring(1)] = $items[$index + 1]
    }
    $builder.Flow = [pscustomobject]@{ Name = [string]$items[0]; Settings = $settings }
    $null = & $items[-1]
}

function Add-QuietWorkflowTask {
    <#
    .SYNOPSIS
    The Task keyword: declares one named action. Its body is kept, not run.
    .PARAMETER Name
    Task name.
    .PARAMETER Body
    Steps, after an optional param block.
    .PARAMETER When
    Condition on the facts under which the task applies.
    .PARAMETER Authorize
    Action that a person must authorize before the task runs.
    .PARAMETER Typed
    Text that the person types in full to authorize.
    .PARAMETER From
    Place the task must run from.
    .PARAMETER Help
    One sentence shown next to the task.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Name,
        [Parameter(Mandatory, Position = 1)][scriptblock]$Body,
        [scriptblock]$When,
        [string]$Authorize,
        [scriptblock]$Typed,
        [string]$From,
        [string]$Help
    )
    $builder = Get-QuietWorkflowBuilder
    if ($builder.Tasks.Contains($Name)) { throw ('WorkflowTaskDuplicate: ' + $Name) }
    $parameters = @()
    if ($Body.Ast.ParamBlock) {
        $parameters = @(foreach ($parameter in $Body.Ast.ParamBlock.Parameters) {
            $mandatory = @($parameter.Attributes | Where-Object { $_ -is [Management.Automation.Language.AttributeAst] -and $_.TypeName.Name -eq 'Parameter' } |
                ForEach-Object { $_.NamedArguments } | Where-Object { $_.ArgumentName -eq 'Mandatory' -and ($_.ExpressionOmitted -or $_.Argument.Extent.Text -eq '$true') })
            [pscustomobject]@{ Name = $parameter.Name.VariablePath.UserPath; Type = $parameter.StaticType; Mandatory = [bool]$mandatory.Count }
        })
    }
    $builder.Tasks[$Name] = [pscustomobject]@{
        Name = $Name
        Help = $(if ($Help) { $Help } else { $null })
        When = $When
        Authorize = $(if ($Authorize) { $Authorize } else { $null })
        Typed = $Typed
        From = $(if ($From) { $From } else { $null })
        Parameters = $parameters
        Steps = @(Get-QuietWorkflowTaskOutline -Body $Body.Ast)
        Body = $Body
        Line = $Body.Ast.Extent.StartLineNumber
    }
}

function Add-QuietWorkflowLine {
    <#
    .SYNOPSIS
    The Line keyword: declares an ordered list of tasks.
    .PARAMETER Name
    Line name.
    .PARAMETER Task
    Task names, in order.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)][string]$Name, [Parameter(Mandatory, Position = 1)][string[]]$Task)
    $builder = Get-QuietWorkflowBuilder
    if ($builder.Lines.Contains($Name)) { throw ('WorkflowLineDuplicate: ' + $Name) }
    $builder.Lines[$Name] = @($Task)
}

function Add-QuietWorkflowRoute {
    <#
    .SYNOPSIS
    The Route keyword: chooses a line from the facts, or names the owner of what the flow does not drive.
    .PARAMETER When
    Condition on the facts. The first route whose condition holds is taken.
    .PARAMETER Line
    Line that the route selects.
    .PARAMETER OwnedBy
    What drives this situation in place of the flow.
    .PARAMETER Name
    Label of the route.
    .PARAMETER Set
    Values that the route gives, read as $Route.<Name>.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][scriptblock]$When, [string]$Line, [string]$OwnedBy, [string]$Name, [hashtable]$Set = @{})
    $builder = Get-QuietWorkflowBuilder
    if ([bool]$Line -eq [bool]$OwnedBy) { throw 'WorkflowRouteInvalid: a route takes either -Line or -OwnedBy.' }
    $builder.Routes.Add([pscustomobject]@{
        Name = $(if ($Name) { $Name } else { 'route ' + ($builder.Routes.Count + 1) })
        When = $When
        Line = $(if ($Line) { $Line } else { $null })
        OwnedBy = $(if ($OwnedBy) { $OwnedBy } else { $null })
        Set = $Set
    })
}

function Invoke-QuietWorkflowDialectKeyword {
    <#
    .SYNOPSIS
    A declaration keyword of the consumer's dialect: expands into engine declarations.
    .DESCRIPTION
    Reached through an alias that carries the keyword. The dialect's Expand block receives the raw arguments
    and returns one or more @{Keyword='Route'; Parameters=@{...}}.
    #>
    $builder = Get-QuietWorkflowBuilder
    $keyword = $MyInvocation.InvocationName
    $entry = $builder.Dialect[$keyword]
    if ($entry -isnot [hashtable]) { throw ('WorkflowKeywordUnknown: ' + $keyword) }
    $arguments = @($args)
    foreach ($expansion in @(& $entry.Expand $arguments)) {
        if ($expansion -isnot [hashtable] -or $expansion['Keyword'] -cne 'Route' -or $expansion['Parameters'] -isnot [hashtable]) {
            throw ('WorkflowDialectInvalid: ' + $keyword)
        }
        $parameters = $expansion['Parameters']
        Add-QuietWorkflowRoute @parameters
    }
}

function Import-QuietWorkflow {
    <#
    .SYNOPSIS
    Loads a workflow description and returns its model: tasks, lines and routes.
    .DESCRIPTION
    The description is first checked on its syntax tree (Test-QuietWorkflow); a violation stops the load with
    WorkflowInvalid before anything is evaluated. The keywords exist only while the description is evaluated:
    nothing named Flow, Task or Run is added to the session. Task bodies are kept, never run by the load.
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
    if ($analysis.Violations.Count) {
        $first = $analysis.Violations[0]
        $more = if ($analysis.Violations.Count -gt 1) { ' (+{0} more)' -f ($analysis.Violations.Count - 1) } else { '' }
        throw ('WorkflowInvalid: {0} at line {1}, column {2}: {3}{4}' -f $first.Code, $first.Line, $first.Column, $first.Message, $more)
    }
    $builder = @{ Flow = $null; Tasks = [ordered]@{}; Lines = [ordered]@{}; Routes = [Collections.Generic.List[object]]::new(); Dialect = $Dialect }
    Set-Alias -Name Flow -Value Add-QuietWorkflowFlow -Scope Local
    Set-Alias -Name Task -Value Add-QuietWorkflowTask -Scope Local
    Set-Alias -Name Line -Value Add-QuietWorkflowLine -Scope Local
    Set-Alias -Name Route -Value Add-QuietWorkflowRoute -Scope Local
    foreach ($keyword in @($Dialect.Keys)) {
        if ($Dialect[$keyword]['Level'] -ceq 'Flow') { Set-Alias -Name $keyword -Value Invoke-QuietWorkflowDialectKeyword -Scope Local }
    }
    $stack = Get-QuietWorkflowBuilderStack
    $stack.Push($builder)
    try { $null = & $analysis.Ast.GetScriptBlock() }
    catch {
        # A refusal of the engine or of a dialect keeps its code; anything else is reported as one.
        $message = [string]$_.Exception.Message
        if ($message -cmatch '\A[A-Z][A-Za-z0-9]+(?:: [\s\S]*)?\z') { throw $message }
        throw ('WorkflowEvaluationFailed: ' + $message)
    }
    finally { $null = $stack.Pop() }
    if (!$builder.Flow) { throw 'WorkflowFlowCount' }
    [pscustomobject]@{
        Name = $builder.Flow.Name
        Path = [IO.Path]::GetFullPath($Path)
        Settings = $builder.Flow.Settings
        Tasks = $builder.Tasks
        Lines = $builder.Lines
        Routes = $builder.Routes.ToArray()
        Definition = $definition
    }
}

Export-ModuleMember -Function 'Import-QuietWorkflow'
