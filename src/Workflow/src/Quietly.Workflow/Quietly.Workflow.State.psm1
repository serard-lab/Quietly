#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Quietly.Workflow.Validation.psm1')) -DisableNameChecking -ErrorAction Stop

function Test-QuietWorkflowEmpty {
    <#
    .SYNOPSIS
    Tells whether a value counts as not given: $null, empty text or an empty list.
    .PARAMETER Value
    Value to judge.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return $true }
    if ($Value -is [string]) { return $Value.Length -eq 0 }
    if ($Value -is [Collections.ICollection]) { return $Value.Count -eq 0 }
    $false
}

function Invoke-QuietWorkflowBlock {
    <#
    .SYNOPSIS
    Evaluates one block of a description with the variables it may read, and returns its value.
    .PARAMETER Block
    Condition, default or text block.
    .PARAMETER Variable
    Variables given to the block, by name.
    .PARAMETER Subject
    What the block belongs to, named in the refusal when it fails.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][scriptblock]$Block, [Parameter(Mandatory)][Collections.IDictionary]$Variable, [Parameter(Mandatory)][string]$Subject)
    $variables = [Collections.Generic.List[psvariable]]::new()
    foreach ($name in $Variable.Keys) { $variables.Add([psvariable]::new([string]$name, $Variable[$name])) }
    try { $values = @($Block.InvokeWithContext($null, $variables, @())) }
    catch {
        $inner = $_.Exception
        while ($inner.InnerException) { $inner = $inner.InnerException }
        throw ('WorkflowBlockFailed: {0}: {1}' -f $Subject, $inner.Message)
    }
    if ($values.Count -eq 0) { return $null }
    if ($values.Count -eq 1) { return $values[0] }
    , $values
}

function Get-QuietWorkflowScope {
    <#
    .SYNOPSIS
    Builds what a block reads as $Fact, $Flow and $Route.
    .PARAMETER Flow
    Loaded flow.
    .PARAMETER Fact
    Observed facts.
    .PARAMETER Route
    Route taken, when one is.
    .PARAMETER FlowData
    Values that the consumer adds to the settings of the flow.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Flow, [Parameter(Mandatory)][object]$Fact, [AllowNull()][object]$Route, [Collections.IDictionary]$FlowData = @{})
    $settings = [ordered]@{ Name = $Flow.Name }
    foreach ($key in $Flow.Settings.Keys) { $settings[$key] = $Flow.Settings[$key] }
    foreach ($key in $FlowData.Keys) { $settings[[string]$key] = $FlowData[$key] }
    $values = [ordered]@{ Name = $null; Line = $null; OwnedBy = $null }
    if ($null -ne $Route) {
        foreach ($key in $Route.Set.Keys) { $values[[string]$key] = $Route.Set[$key] }
        $values['Name'] = $Route.Name
        $values['Line'] = $Route.Line
        $values['OwnedBy'] = $Route.OwnedBy
    }
    [ordered]@{ Fact = $Fact; Flow = [pscustomobject]$settings; Route = [pscustomobject]$values }
}

function Get-QuietWorkflowBlockFact {
    <#
    .SYNOPSIS
    Lists the facts that a block reads, on its syntax tree.
    .PARAMETER Block
    Condition, default or text block.
    .PARAMETER StepsOnly
    Leaves out what the Ask declarations of a task body read.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][scriptblock]$Block, [switch]$StepsOnly)
    $names = [Collections.Generic.List[string]]::new()
    foreach ($variable in $Block.Ast.FindAll({ param($node) $node -is [Management.Automation.Language.VariableExpressionAst] }, $true)) {
        if ($variable.VariablePath.UserPath -ne 'Fact') { continue }
        if ($StepsOnly) {
            # What an Ask reads is a choice or a default offered to the person, not an argument of a step.
            $asked = $false
            for ($node = $variable.Parent; $null -ne $node -and $node -ne $Block.Ast; $node = $node.Parent) {
                if ($node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Ask') { $asked = $true; break }
            }
            if ($asked) { continue }
        }
        $member = $variable.Parent
        if ($member -is [Management.Automation.Language.MemberExpressionAst] -and $member.Member -is [Management.Automation.Language.StringConstantExpressionAst] -and
            !$names.Contains($member.Member.Value)) { $names.Add($member.Member.Value) }
    }
    $names.ToArray()
}

function Resolve-QuietWorkflowRoute {
    <#
    .SYNOPSIS
    Returns the first route of a flow whose condition holds for the facts, or nothing.
    .PARAMETER Flow
    Loaded flow.
    .PARAMETER Fact
    Observed facts.
    .PARAMETER FlowData
    Values that the consumer adds to the settings of the flow.
    .PARAMETER UnobservedFact
    Facts that could not be observed. A route that reads one cannot be judged: the resolution stops.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Flow, [Parameter(Mandatory)][object]$Fact, [Collections.IDictionary]$FlowData = @{}, [string[]]$UnobservedFact = @())
    $scope = Get-QuietWorkflowScope -Flow $Flow -Fact $Fact -Route $null -FlowData $FlowData
    foreach ($route in $Flow.Routes) {
        $unobserved = @(Get-QuietWorkflowBlockFact -Block $route.When | Where-Object { $_ -cin $UnobservedFact })
        if ($unobserved.Count) { throw ('WorkflowFactNotObserved: route {0} reads {1}' -f $route.Name, ($unobserved -join ', ')) }
        if ([bool](Invoke-QuietWorkflowBlock -Block $route.When -Variable $scope -Subject ('route ' + $route.Name))) { return $route }
    }
}

function Get-QuietWorkflowState {
    <#
    .SYNOPSIS
    Observes where a flow stands: the route taken, each task of its line with its state, and the next task.
    .DESCRIPTION
    A task is NotApplicable when its condition does not hold, Blocked when it must run from another place,
    NeedsAuthorization when it is ready but a person must authorize it, and Ready otherwise. Next is the
    first Ready task: a task that needs an authorization is never the next one.
    .PARAMETER Flow
    Loaded flow.
    .PARAMETER Fact
    Observed facts.
    .PARAMETER Place
    Where the flow is run from, compared to the -From of a task.
    .PARAMETER FlowData
    Values that the consumer adds to the settings of the flow.
    .PARAMETER UnobservedFact
    Facts that could not be observed. A task whose condition reads one is Unknown: it is neither assumed
    to apply nor assumed not to.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Flow, [Parameter(Mandatory)][object]$Fact, [string]$Place, [Collections.IDictionary]$FlowData = @{}, [string[]]$UnobservedFact = @())
    $route = Resolve-QuietWorkflowRoute -Flow $Flow -Fact $Fact -FlowData $FlowData -UnobservedFact $UnobservedFact
    $tasks = [Collections.Generic.List[object]]::new()
    if ($null -ne $route -and $route.Line) {
        $scope = Get-QuietWorkflowScope -Flow $Flow -Fact $Fact -Route $route -FlowData $FlowData
        foreach ($name in $Flow.Lines[$route.Line]) {
            $task = $Flow.Tasks[$name]
            $state = 'Ready'
            $reason = $null
            $unobserved = @(if ($task.When) { Get-QuietWorkflowBlockFact -Block $task.When | Where-Object { $_ -cin $UnobservedFact } })
            if ($unobserved.Count) {
                $state = 'Unknown'
                $reason = 'not observed: ' + ($unobserved -join ', ')
            } elseif ($task.When -and ![bool](Invoke-QuietWorkflowBlock -Block $task.When -Variable $scope -Subject ('condition of task ' + $name))) {
                $state = 'NotApplicable'
                $reason = 'its condition does not hold: ' + $task.When.ToString().Trim()
            } elseif ($task.From -and $task.From -cne $Place) {
                $state = 'Blocked'
                $reason = 'runs from ' + $task.From
            } elseif ($task.Authorize) {
                $state = 'NeedsAuthorization'
                $reason = $task.Authorize
            }
            $tasks.Add([pscustomobject]@{ Name = $name; State = $state; Reason = $reason; Authorize = $task.Authorize; Help = $task.Help })
        }
    }
    $next = @($tasks | Where-Object { $_.State -ceq 'Ready' } | Select-Object -First 1)
    [pscustomobject]@{
        Flow = $Flow.Name
        Route = $(if ($null -ne $route) { $route.Name } else { $null })
        Line = $(if ($null -ne $route) { $route.Line } else { $null })
        OwnedBy = $(if ($null -ne $route) { $route.OwnedBy } else { $null })
        Tasks = $tasks.ToArray()
        Next = $(if ($next.Count) { $next[0].Name } else { $null })
    }
}

function Get-QuietWorkflowTaskAsk {
    <#
    .SYNOPSIS
    Lists the Ask declarations of a task body, read on its syntax tree.
    .PARAMETER Body
    Task body, or the block of one variant.
    .PARAMETER Variant
    Variant that the block belongs to; empty for the declarations common to every variant.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Management.Automation.Language.ScriptBlockAst]$Body, [string]$Variant)
    if (!$Body.EndBlock) { return }
    foreach ($statement in $Body.EndBlock.Statements) {
        $command = Get-QuietWorkflowStatementCommand -Statement $statement
        if (!$command) { continue }
        $shape = Get-QuietWorkflowCommandShape -Command $command -Switch @('Optional')
        if ($shape.Name -eq 'In') {
            $names = @(Get-QuietWorkflowConstant $shape.Positional[0])
            Get-QuietWorkflowTaskAsk -Body $shape.Positional[1].ScriptBlock -Variant $names[0]
            continue
        }
        if ($shape.Name -ne 'Ask') { continue }
        $kind = @($shape.Named.Keys | Where-Object { $_ -in @('Choose', 'ChooseMany', 'Text', 'File') })[0]
        $default = if ($shape.Named.Contains('Default')) { $shape.Named['Default'] } else { $null }
        $source = $shape.Named[$kind]
        $word = @{}
        foreach ($name in 'Title', 'Example') { $word[$name] = if ($shape.Named.Contains($name)) { Get-QuietWorkflowConstant $shape.Named[$name] | Select-Object -First 1 } else { $null } }
        $literal = Get-QuietWorkflowConstant $source | Select-Object -First 1
        $parameter = @(Get-QuietWorkflowConstant $shape.Positional[0])[0]
        [pscustomobject]@{
            Parameter = $parameter
            Kind = @('Choose', 'ChooseMany', 'Text', 'File' | Where-Object { $_ -eq $kind })[0]
            Source = $source
            # What a console shows: -Title, else the text of -Text, else the name of the parameter.
            Title = $(if ($word['Title']) { $word['Title'] } elseif ($kind -eq 'Text' -and $literal) { $literal } else { $parameter })
            Example = $word['Example']
            Pattern = $(if ($kind -eq 'File') { $literal } else { $null })
            Choices = $(if ($source -is [Management.Automation.Language.ScriptBlockExpressionAst]) { $source.ScriptBlock.GetScriptBlock() } else { $null })
            Default = $(if ($default -is [Management.Automation.Language.ScriptBlockExpressionAst]) { $default.ScriptBlock.GetScriptBlock() } else { $null })
            Optional = $shape.Named.Contains('Optional')
            Variant = $(if ($Variant) { $Variant } else { $null })
        }
    }
}

function Get-QuietWorkflowTaskInput {
    <#
    .SYNOPSIS
    Works out the parameters and the variant of a task from what is given and from the defaults it declares.
    .DESCRIPTION
    Returns the values, the variant, the Ask declarations that apply and the mandatory parameters still
    missing. Nothing is asked here: a console asks what is missing, a script gives it.
    .PARAMETER Flow
    Loaded flow.
    .PARAMETER Task
    Task name.
    .PARAMETER Fact
    Observed facts.
    .PARAMETER Route
    Route taken.
    .PARAMETER Parameter
    Values given for the parameters of the task.
    .PARAMETER Variant
    Variant to run; otherwise the one that the task's default gives.
    .PARAMETER FlowData
    Values that the consumer adds to the settings of the flow.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Flow,
        [Parameter(Mandatory)][string]$Task,
        [Parameter(Mandatory)][object]$Fact,
        [AllowNull()][object]$Route,
        [Collections.IDictionary]$Parameter = @{},
        [string]$Variant,
        [Collections.IDictionary]$FlowData = @{}
    )
    if (!$Flow.Tasks.Contains($Task)) { throw ('WorkflowTaskUnknown: ' + $Task) }
    $declaration = $Flow.Tasks[$Task]
    $declared = @($declaration.Parameters | ForEach-Object { $_.Name })
    $variantName = [string]$Flow.Definition['VariantName']
    $variants = @($Flow.Definition['Variant'] | Where-Object { $_ })
    $values = [ordered]@{}
    foreach ($key in $Parameter.Keys) {
        $name = @($declared | Where-Object { $_ -eq $key })
        if (!$name.Count) { throw ('WorkflowParameterUnknown: {0} has no parameter {1}' -f $Task, $key) }
        if (!(Test-QuietWorkflowEmpty $Parameter[$key])) { $values[$name[0]] = $Parameter[$key] }
    }
    $scope = Get-QuietWorkflowScope -Flow $Flow -Fact $Fact -Route $Route -FlowData $FlowData
    $asks = @(Get-QuietWorkflowTaskAsk -Body $declaration.Body.Ast)
    $chosen = $(if ($Variant) { $Variant } else { $null })
    $applied = [Collections.Generic.List[object]]::new()
    # Two passes: the declarations common to every variant, which may choose the variant, then those of the variant.
    foreach ($pass in 'Common', 'Variant') {
        foreach ($ask in $asks) {
            if ($pass -ceq 'Common' -and $ask.Variant) { continue }
            if ($pass -ceq 'Variant' -and (!$ask.Variant -or $ask.Variant -cne $chosen)) { continue }
            $applied.Add($ask)
            $isVariant = $variantName -and $ask.Parameter -eq $variantName
            $given = if ($isVariant) { !(Test-QuietWorkflowEmpty $chosen) } else { $values.Contains($ask.Parameter) }
            if ($given -or !$ask.Default) { continue }
            # A default that reads a parameter still missing cannot be worked out yet: it waits for that answer.
            $read = @($ask.Default.Ast.FindAll({ param($node) $node -is [Management.Automation.Language.VariableExpressionAst] }, $true) | ForEach-Object { $_.VariablePath.UserPath })
            if (@($declared | Where-Object { $_ -in $read -and !$values.Contains($_) }).Count) { continue }
            $variables = [ordered]@{}
            foreach ($key in $scope.Keys) { $variables[$key] = $scope[$key] }
            foreach ($key in $values.Keys) { $variables[$key] = $values[$key] }
            $value = Invoke-QuietWorkflowBlock -Block $ask.Default -Variable $variables -Subject ('default of {0} in task {1}' -f $ask.Parameter, $Task)
            if (Test-QuietWorkflowEmpty $value) { continue }
            if ($isVariant) { $chosen = [string]$value } else { $values[@($declared | Where-Object { $_ -eq $ask.Parameter })[0]] = $value }
        }
    }
    # Given or defaulted, the values are reported in the order the task declares its parameters.
    $ordered = [ordered]@{}
    foreach ($name in $declared) { if ($values.Contains($name)) { $ordered[$name] = $values[$name] } }
    $values = $ordered
    $needsVariant = @($declaration.Steps | Where-Object { $_.Variant }).Count -gt 0
    if ($chosen -and $variants.Count -and $chosen -cnotin $variants) { throw ('WorkflowVariantUnknown: ' + $chosen) }
    [pscustomobject]@{
        Task = $Task
        Values = $values
        Variant = $chosen
        Asks = $applied.ToArray()
        Missing = @($declaration.Parameters | Where-Object { $_.Mandatory -and !$values.Contains($_.Name) } | ForEach-Object { $_.Name }) +
            @($(if ($needsVariant -and !$chosen) { $variantName }))
    }
}

function ConvertTo-QuietWorkflowStep {
    <#
    .SYNOPSIS
    Turns what a step keyword received into a resolved step.
    .DESCRIPTION
    Run: a parameter whose value is not given is dropped with its name, so an optional parameter needs no
    condition in the description. Exec: an argument that is not given is dropped. Not given means $null, empty
    text or an empty list: a parameter that the task declares as text arrives as empty text when it is absent.
    .PARAMETER Keyword
    Run or Exec.
    .PARAMETER Argument
    Arguments as the keyword received them.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('Run', 'Exec')][string]$Keyword, [AllowEmptyCollection()][AllowNull()][object[]]$Argument = @())
    if (!$Argument.Count -or (Test-QuietWorkflowEmpty $Argument[0])) { throw ('WorkflowStepInvalid: ' + $Keyword + ' has no target') }
    $kept = [Collections.Generic.List[object]]::new()
    if ($Keyword -ceq 'Exec') {
        for ($index = 1; $index -lt $Argument.Count; $index++) { if (!(Test-QuietWorkflowEmpty $Argument[$index])) { $kept.Add($Argument[$index]) } }
        return [pscustomobject]@{ Keyword = 'Exec'; Target = [string]$Argument[0]; Arguments = $kept.ToArray(); Parameters = @() }
    }
    # A parameter name arrives as text that PowerShell marked as such; quoted text that starts with a dash is a value.
    $isName = { param($item) $item -is [string] -and $null -ne ([psobject]$item).PSObject.Properties['<CommandParameterName>'] }
    # Parameters keeps what Arguments flattens: which text is a name, and which value it carries.
    $parameters = [Collections.Generic.List[object]]::new()
    for ($index = 1; $index -lt $Argument.Count; $index++) {
        $item = $Argument[$index]
        if (!(& $isName $item)) {
            if (!(Test-QuietWorkflowEmpty $item)) { $kept.Add($item); $parameters.Add([pscustomobject]@{ Name = $null; HasValue = $true; Value = $item }) }
            continue
        }
        $name = ([string]$item).Substring(1)
        if ($index + 1 -ge $Argument.Count -or (& $isName $Argument[$index + 1])) {
            $kept.Add([string]$item)
            $parameters.Add([pscustomobject]@{ Name = $name; HasValue = $false; Value = $null })
            continue
        }
        $index++
        if (Test-QuietWorkflowEmpty $Argument[$index]) { continue }
        $kept.Add([string]$item)
        $kept.Add($Argument[$index])
        $parameters.Add([pscustomobject]@{ Name = $name; HasValue = $true; Value = $Argument[$index] })
    }
    [pscustomobject]@{ Keyword = 'Run'; Target = [string]$Argument[0]; Arguments = $kept.ToArray(); Parameters = $parameters.ToArray() }
}

function Resolve-QuietWorkflowTask {
    <#
    .SYNOPSIS
    Resolves a task into the steps it would run, with their arguments, without running any of them.
    .DESCRIPTION
    The task body is evaluated with recording keywords: Run and Exec record a step, Show records a view, In
    keeps the steps of the chosen variant. A mandatory parameter that is neither given nor defaulted stops
    the resolution with WorkflowParameterMissing before the body is evaluated.
    .PARAMETER Flow
    Loaded flow.
    .PARAMETER Task
    Task name.
    .PARAMETER Fact
    Observed facts.
    .PARAMETER Route
    Route taken.
    .PARAMETER Parameter
    Values given for the parameters of the task.
    .PARAMETER Variant
    Variant to run; otherwise the one that the task's default gives.
    .PARAMETER FlowData
    Values that the consumer adds to the settings of the flow.
    .PARAMETER UnobservedFact
    Facts that could not be observed. A task whose body or typed target reads one is refused with
    WorkflowFactNotObserved. A default that reads one gives nothing, so its parameter is asked.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Flow,
        [Parameter(Mandatory)][string]$Task,
        [Parameter(Mandatory)][object]$Fact,
        [AllowNull()][object]$Route,
        [Collections.IDictionary]$Parameter = @{},
        [string]$Variant,
        [Collections.IDictionary]$FlowData = @{},
        [string[]]$UnobservedFact = @()
    )
    $given = @{}
    foreach ($key in $PSBoundParameters.Keys) { if ($key -ne 'UnobservedFact') { $given[$key] = $PSBoundParameters[$key] } }
    $taskInput = Get-QuietWorkflowTaskInput @given
    if ($taskInput.Missing.Count) { throw ('WorkflowParameterMissing: {0} needs {1}' -f $Task, ($taskInput.Missing -join ', ')) }
    $declaration = $Flow.Tasks[$Task]
    # Steps are never built on a fact that was not observed: its empty value would silently drop an argument.
    $unobserved = @(@($declaration.Body, $declaration.Typed) | Where-Object { $_ } | ForEach-Object { Get-QuietWorkflowBlockFact -Block $_ -StepsOnly } | Where-Object { $_ -cin $UnobservedFact } | Select-Object -Unique)
    if ($unobserved.Count) { throw ('WorkflowFactNotObserved: task {0} reads {1}' -f $Task, ($unobserved -join ', ')) }
    $scope = Get-QuietWorkflowScope -Flow $Flow -Fact $Fact -Route $Route -FlowData $FlowData
    $recorder = @{ Items = [Collections.Generic.List[object]]::new(); Variant = $taskInput.Variant }
    $functions = [Collections.Generic.Dictionary[string, scriptblock]]::new([StringComparer]::OrdinalIgnoreCase)
    $functions['Run'] = { $recorder.Items.Add(@{ Keyword = 'Run'; Arguments = @($args) }) }.GetNewClosure()
    $functions['Exec'] = { $recorder.Items.Add(@{ Keyword = 'Exec'; Arguments = @($args) }) }.GetNewClosure()
    $functions['Show'] = { $recorder.Items.Add(@{ Keyword = 'Show'; Arguments = @($args) }) }.GetNewClosure()
    $functions['Ask'] = { }
    $functions['In'] = { if ([string]$args[0] -ceq $recorder.Variant) { & $args[1] } }.GetNewClosure()
    $dialect = $Flow.Definition['Dialect']
    foreach ($keyword in @($dialect.Keys)) {
        if ($dialect[$keyword]['Level'] -cne 'Task') { continue }
        $expand = $dialect[$keyword]['Expand']
        $functions[$keyword] = {
            $arguments = @($args)
            foreach ($expansion in @(& $expand $arguments)) {
                if ($expansion -isnot [hashtable] -or $expansion['Keyword'] -cnotin @('Run', 'Exec')) { throw ('WorkflowDialectInvalid: ' + $keyword) }
                $recorder.Items.Add(@{ Keyword = $expansion['Keyword']; Arguments = @($expansion['Arguments']) })
            }
        }.GetNewClosure()
    }
    $variables = [Collections.Generic.List[psvariable]]::new()
    foreach ($name in $scope.Keys) { $variables.Add([psvariable]::new([string]$name, $scope[$name])) }
    # The body binds its parameters by position, in the order it declares them.
    $arguments = @($declaration.Parameters | ForEach-Object { if ($taskInput.Values.Contains($_.Name)) { , $taskInput.Values[$_.Name] } else { , $null } })
    try { $null = $declaration.Body.InvokeWithContext($functions, $variables, $arguments) }
    catch {
        $inner = $_.Exception
        while ($inner.InnerException) { $inner = $inner.InnerException }
        if ($inner.Message -cmatch '\A[A-Z][A-Za-z0-9]+(?:: [\s\S]*)?\z') { throw $inner.Message }
        throw ('WorkflowBlockFailed: task {0}: {1}' -f $Task, $inner.Message)
    }
    $steps = @($recorder.Items | Where-Object { $_.Keyword -cne 'Show' } | ForEach-Object { ConvertTo-QuietWorkflowStep -Keyword $_.Keyword -Argument $_.Arguments })
    $typed = $null
    if ($declaration.Typed) {
        $all = [ordered]@{}
        foreach ($key in $scope.Keys) { $all[$key] = $scope[$key] }
        foreach ($key in $taskInput.Values.Keys) { $all[$key] = $taskInput.Values[$key] }
        $typed = [string](Invoke-QuietWorkflowBlock -Block $declaration.Typed -Variable $all -Subject ('typed authorization of task ' + $Task))
        if (!$typed) { throw ('WorkflowTypedTargetMissing: ' + $Task) }
    }
    [pscustomobject]@{
        Task = $Task
        Variant = $taskInput.Variant
        Parameters = $taskInput.Values
        Authorize = $declaration.Authorize
        Typed = $typed
        Shows = @($recorder.Items | Where-Object { $_.Keyword -ceq 'Show' } | ForEach-Object { [string]$_.Arguments[0] })
        Steps = $steps
    }
}

Export-ModuleMember -Function 'Test-QuietWorkflowEmpty','Invoke-QuietWorkflowBlock','Get-QuietWorkflowScope','Resolve-QuietWorkflowRoute','Get-QuietWorkflowState','Get-QuietWorkflowTaskAsk','Get-QuietWorkflowTaskInput','ConvertTo-QuietWorkflowStep','Resolve-QuietWorkflowTask'
