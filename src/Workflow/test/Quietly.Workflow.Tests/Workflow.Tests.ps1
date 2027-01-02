#requires -Version 7.7
Set-StrictMode -Version Latest

function New-QuietWorkflowTestDefinition {
    <#
    .SYNOPSIS
    Builds the consumer definition that the cases load descriptions with, and its small script directory.
    .PARAMETER RootDirectory
    Directory owned by the test run.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RootDirectory)
    $scripts = [IO.Path]::Combine($RootDirectory, 'flow-scripts')
    [void][IO.Directory]::CreateDirectory($scripts)
    $utf8 = [Text.UTF8Encoding]::new($false)
    [IO.File]::WriteAllText([IO.Path]::Combine($scripts, 'Do-Thing.ps1'), "[CmdletBinding(SupportsShouldProcess)]`nparam([string]`$Name,[switch]`$Fast)`n", $utf8)
    [IO.File]::WriteAllText([IO.Path]::Combine($scripts, 'Plain.ps1'), "param([string]`$Name)`n", $utf8)
    [IO.File]::WriteAllText([IO.Path]::Combine($scripts, 'Dyn.ps1'), "[CmdletBinding()]`nparam([string]`$Name)`ndynamicparam { `$null }`nend { }`n", $utf8)
    @{
        Dialect = @{
            Sh = @{ Level = 'Task'; Expand = { param($arguments) @{ Keyword = 'Exec'; Arguments = @('sh') + @($arguments) } } }
            Pick = @{ Level = 'Flow'; Expand = {
                    param($arguments)
                    if ($arguments.Count -ne 3 -or $arguments[1] -cne '-Line') { throw 'PickInvalid: give a variant and -Line.' }
                    $wanted = [string]$arguments[0]
                    @{ Keyword = 'Route'; Parameters = @{ Name = 'pick ' + $wanted; When = { $Fact.B -ceq $wanted }.GetNewClosure(); Line = [string]$arguments[2]; Set = @{ Variant = $wanted } } }
                } }
        }
        Fact = @('A', 'B')
        View = @('V')
        Authorization = @('Push')
        ScriptRoot = $scripts
        VariantName = 'Where'
        Variant = @('x', 'y')
    }
}

function New-QuietWorkflowTestFile {
    <#
    .SYNOPSIS
    Writes one description under the run directory and returns its path.
    .PARAMETER RootDirectory
    Directory owned by the test run.
    .PARAMETER Text
    Description text.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RootDirectory, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $directory = [IO.Path]::Combine($RootDirectory, 'descriptions')
    [void][IO.Directory]::CreateDirectory($directory)
    $path = [IO.Path]::Combine($directory, [guid]::NewGuid().ToString('N') + '.workflow.ps1')
    [IO.File]::WriteAllText($path, $Text, [Text.UTF8Encoding]::new($false))
    $path
}

function Assert-QuietWorkflowEqual {
    <#
    .SYNOPSIS
    Fails a case when two values differ, naming what was compared.
    .PARAMETER Actual
    Observed value.
    .PARAMETER Expected
    Expected value.
    .PARAMETER Label
    What is compared.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Actual, [AllowNull()][object]$Expected, [Parameter(Mandatory)][string]$Label)
    $left = if ($null -eq $Actual) { '<null>' } else { [string]::Join('|', @($Actual | ForEach-Object { [string]$_ })) }
    $right = if ($null -eq $Expected) { '<null>' } else { [string]::Join('|', @($Expected | ForEach-Object { [string]$_ })) }
    if ($left -cne $right) { throw ('{0}: expected <{1}>, got <{2}>' -f $Label, $right, $left) }
}

function Get-QuietWorkflowTestDescription {
    <#
    .SYNOPSIS
    Returns the valid description that the cases start from.
    #>
    [CmdletBinding()]
    param()
    @'
Set-StrictMode -Version Latest
Flow Demo -Remote origin -Count 3 {
    Task build -When { $Fact.A } -Authorize Push -Typed { $Name } -From main -Help 'Build it.' {
        param([Parameter(Mandatory)][string]$Name, [string]$Note)
        Ask Name -Text 'Name' -Default { $Flow.Remote }
        Ask Where -Choose { 'x', 'y' }
        Show V
        In x { Run Do-Thing.ps1 -Name $Name -Fast }
        In y { Sh echo "$Name" $Fact.B }
        Exec tool --flag $Note
    }
    Task clean { Run Do-Thing.ps1 -WhatIf }
    Line main build, clean
    Line short clean
    Route -When { $Fact.A } -Line main -Name first -Set @{ Mode = 'a' }
    Pick y -Line short
    Route -When { $true } -OwnedBy Someone
}
'@
}

function Get-QuietWorkflowCases {
    <#
    .SYNOPSIS
    Returns the cases of the workflow engine: description loading, static validation, runtime and native calls.
    .PARAMETER RootDirectory
    Directory owned by the test run.
    .PARAMETER WorkspaceRoot
    Quietly checkout providing the imported modules.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RootDirectory, [Parameter(Mandatory)][string]$WorkspaceRoot)
    $cases = [ordered]@{}

    $cases['a valid description loads into tasks, lines and routes in declaration order'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $path = New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text (Get-QuietWorkflowTestDescription)
        $flow = Import-QuietWorkflow -Path $path @definition
        Assert-QuietWorkflowEqual $flow.Name 'Demo' 'flow name'
        Assert-QuietWorkflowEqual $flow.Path ([IO.Path]::GetFullPath($path)) 'flow path'
        Assert-QuietWorkflowEqual @($flow.Settings.Keys) @('Remote', 'Count') 'settings'
        Assert-QuietWorkflowEqual $flow.Settings['Remote'] 'origin' 'setting Remote'
        Assert-QuietWorkflowEqual $flow.Settings['Count'] 3 'setting Count'
        Assert-QuietWorkflowEqual @($flow.Tasks.Keys) @('build', 'clean') 'tasks'
        $build = $flow.Tasks['build']
        Assert-QuietWorkflowEqual $build.Authorize 'Push' 'authorization'
        Assert-QuietWorkflowEqual $build.From 'main' 'from'
        Assert-QuietWorkflowEqual $build.Help 'Build it.' 'help'
        Assert-QuietWorkflowEqual $build.Line 3 'task line'
        Assert-QuietWorkflowEqual @($build.Parameters | ForEach-Object { $_.Name + ':' + $_.Type.Name + ':' + $_.Mandatory }) @('Name:String:True', 'Note:String:False') 'parameters'
        Assert-QuietWorkflowEqual @($build.Steps | ForEach-Object { $_.Keyword + ':' + $_.Target + '@' + $_.Variant }) @('Ask:Name@', 'Ask:Where@', 'Show:V@', 'Run:Do-Thing.ps1@x', 'Sh:echo@y', 'Exec:tool@') 'steps'
        if ($build.When -isnot [scriptblock] -or $build.Typed -isnot [scriptblock] -or $build.Body -isnot [scriptblock]) { throw 'The blocks of a task are kept as blocks.' }
        $clean = $flow.Tasks['clean']
        if ($null -ne $clean.Authorize -or $null -ne $clean.From -or $null -ne $clean.Help -or $null -ne $clean.When -or $clean.Parameters.Count) { throw 'An undeclared option of a task is absent, not empty text.' }
        Assert-QuietWorkflowEqual @($flow.Lines.Keys) @('main', 'short') 'lines'
        Assert-QuietWorkflowEqual @($flow.Lines['main']) @('build', 'clean') 'line main'
        Assert-QuietWorkflowEqual @($flow.Lines['short']) @('clean') 'line short'
        Assert-QuietWorkflowEqual @($flow.Routes | ForEach-Object { $_.Name + '>' + $_.Line + '>' + $_.OwnedBy }) @('first>main>', 'pick y>short>', 'route 3>>Someone') 'routes'
        Assert-QuietWorkflowEqual $flow.Routes[0].Set['Mode'] 'a' 'route values'
        foreach ($expected in @{ Value = 'y'; Hit = $true }, @{ Value = 'z'; Hit = $false }) {
            $fact = [pscustomobject]@{ A = $false; B = $expected.Value }
            $hit = [bool]@($flow.Routes[1].When.InvokeWithContext($null, [psvariable[]]@([psvariable]::new('Fact', $fact))))[0]
            Assert-QuietWorkflowEqual $hit $expected.Hit ('dialect route on ' + $expected.Value)
        }
    }

    $cases['every violation of a description carries its exact code and line'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        # A flow body starts on line 3 of the wrapped text.
        $wrap = { param($body) "Set-StrictMode -Version Latest`nFlow Demo {`n" + $body + "`n}`n" }
        $task = 'Task a { Show V }'
        $table = @(
            @{ Code = 'WorkflowParseError'; Line = 1; Text = 'Flow Demo {' }
            @{ Code = 'WorkflowFunctionNotAllowed'; Line = 1; Text = "function f { }`nFlow Demo { $task }" }
            @{ Code = 'WorkflowAssignmentNotAllowed'; Line = 1; Text = "`$x = 1`nFlow Demo { $task }" }
            @{ Code = 'WorkflowStatementNotAllowed'; Line = 1; Text = "'text'`nFlow Demo { $task }" }
            @{ Code = 'WorkflowStatementNotAllowed'; Line = 1; Text = "param(`$x)`nFlow Demo { $task }" }
            @{ Code = 'WorkflowStatementNotAllowed'; Line = 3; Text = (& $wrap "'text'") }
            @{ Code = 'WorkflowStatementNotAllowed'; Line = 4; Text = (& $wrap "Task a {`n'text' }") }
            @{ Code = 'WorkflowStatementNotAllowed'; Line = 3; Text = (& $wrap "$task | Out-Null") }
            @{ Code = 'WorkflowStatementNotAllowed'; Line = 3; Text = (& $wrap "& Task a { Show V }") }
            @{ Code = 'WorkflowFlowCount'; Line = 1; Text = 'Set-StrictMode -Version Latest' }
            @{ Code = 'WorkflowFlowCount'; Line = 2; Text = "Flow A { $task }`nFlow B { $task }" }
            @{ Code = 'WorkflowFlowInvalid'; Line = 1; Text = "Flow Demo -Remote { $task }" }
            @{ Code = 'WorkflowFlowInvalid'; Line = 1; Text = "Flow 9x { $task }" }
            @{ Code = 'WorkflowFlowInvalid'; Line = 1; Text = "Flow Demo extra { $task }" }
            @{ Code = 'WorkflowKeywordUnknown'; Line = 3; Text = (& $wrap 'Job a { }') }
            @{ Code = 'WorkflowKeywordUnknown'; Line = 3; Text = (& $wrap 'Task a { Jump now }') }
            @{ Code = 'WorkflowKeywordUnknown'; Line = 3; Text = (& $wrap 'Sh echo') }
            @{ Code = 'WorkflowKeywordUnknown'; Line = 3; Text = (& $wrap 'Task a { Pick y -Line l }') }
            @{ Code = 'WorkflowTaskInvalid'; Line = 3; Text = (& $wrap 'Task a -Wen { $true } { Show V }') }
            @{ Code = 'WorkflowTaskInvalid'; Line = 3; Text = (& $wrap 'Task a -When yes { Show V }') }
            @{ Code = 'WorkflowTaskInvalid'; Line = 3; Text = (& $wrap 'Task a') }
            @{ Code = 'WorkflowTaskInvalid'; Line = 3; Text = (& $wrap "Task 'a b' { Show V }") }
            @{ Code = 'WorkflowTaskDuplicate'; Line = 4; Text = (& $wrap "$task`n$task") }
            @{ Code = 'WorkflowAuthorizationUnknown'; Line = 3; Text = (& $wrap 'Task a -Authorize Fly { Show V }') }
            @{ Code = 'WorkflowAuthorizationUnknown'; Line = 3; Text = (& $wrap 'Task a -Authorize push { Show V }') }
            @{ Code = 'WorkflowStepInvalid'; Line = 3; Text = (& $wrap 'Task a { In x }') }
            @{ Code = 'WorkflowStepInvalid'; Line = 3; Text = (& $wrap 'Task a { Exec }') }
            @{ Code = 'WorkflowStepInvalid'; Line = 3; Text = (& $wrap 'Task a { Sh }') }
            @{ Code = 'WorkflowStepInvalid'; Line = 3; Text = (& $wrap 'Task a { Show }') }
            @{ Code = 'WorkflowStepInvalid'; Line = 3; Text = (& $wrap 'Task a { Show V -Wide }') }
            @{ Code = 'WorkflowVariantNested'; Line = 3; Text = (& $wrap 'Task a { In x { In y { Show V } } }') }
            @{ Code = 'WorkflowVariantUnknown'; Line = 3; Text = (& $wrap 'Task a { In z { Show V } }') }
            @{ Code = 'WorkflowVariantUnknown'; Line = 3; Text = (& $wrap 'Task a { In X { Show V } }') }
            @{ Code = 'WorkflowScriptUnknown'; Line = 3; Text = (& $wrap 'Task a { Run ../Do-Thing.ps1 }') }
            @{ Code = 'WorkflowScriptUnknown'; Line = 3; Text = (& $wrap 'Task a { Run Missing.ps1 }') }
            @{ Code = 'WorkflowScriptUnknown'; Line = 3; Text = (& $wrap 'Task a { Run }') }
            @{ Code = 'WorkflowScriptParameterUnknown'; Line = 3; Text = (& $wrap 'Task a { Run Do-Thing.ps1 -Nope 1 }') }
            @{ Code = 'WorkflowScriptParameterUnknown'; Line = 3; Text = (& $wrap 'Task a { Run Plain.ps1 -WhatIf }') }
            @{ Code = 'WorkflowAskInvalid'; Line = 3; Text = (& $wrap 'Task a { param($P) Ask P }') }
            @{ Code = 'WorkflowAskInvalid'; Line = 3; Text = (& $wrap 'Task a { param($P) Ask P -Text t -Choose { 1 } }') }
            @{ Code = 'WorkflowAskInvalid'; Line = 3; Text = (& $wrap 'Task a { param($P) Ask P -Text t -Bogus 1 }') }
            @{ Code = 'WorkflowAskInvalid'; Line = 3; Text = (& $wrap 'Task a { param($P) Ask P Q -Text t }') }
            @{ Code = 'WorkflowAskParameterUnknown'; Line = 3; Text = (& $wrap 'Task a { Ask Q -Text t }') }
            @{ Code = 'WorkflowViewUnknown'; Line = 3; Text = (& $wrap 'Task a { Show W }') }
            @{ Code = 'WorkflowVariableUnknown'; Line = 3; Text = (& $wrap 'Task a { Exec tool $env:PATH }') }
            @{ Code = 'WorkflowVariableUnknown'; Line = 3; Text = (& $wrap 'Task a { Exec tool $Undeclared }') }
            @{ Code = 'WorkflowVariableUnknown'; Line = 5; Text = (& $wrap "$task`nLine l a`nRoute -When { `$Other } -Line l") }
            @{ Code = 'WorkflowFactUnknown'; Line = 3; Text = (& $wrap 'Task a -When { $Fact.Z } { Show V }') }
            @{ Code = 'WorkflowFactUnknown'; Line = 3; Text = (& $wrap 'Task a -When { $Fact.a } { Show V }') }
            @{ Code = 'WorkflowFactUnknown'; Line = 3; Text = (& $wrap 'Task a -When { $Fact } { Show V }') }
            @{ Code = 'WorkflowLineInvalid'; Line = 4; Text = (& $wrap "$task`nLine l") }
            @{ Code = 'WorkflowLineInvalid'; Line = 4; Text = (& $wrap "$task`nLine l a -Fast") }
            @{ Code = 'WorkflowLineDuplicate'; Line = 5; Text = (& $wrap "$task`nLine l a`nLine l a") }
            @{ Code = 'WorkflowLineTaskUnknown'; Line = 4; Text = (& $wrap "$task`nLine l a, b") }
            @{ Code = 'WorkflowRouteInvalid'; Line = 5; Text = (& $wrap "$task`nLine l a`nRoute -Line l") }
            @{ Code = 'WorkflowRouteInvalid'; Line = 5; Text = (& $wrap "$task`nLine l a`nRoute -When { `$true } -Line l -OwnedBy x") }
            @{ Code = 'WorkflowRouteInvalid'; Line = 5; Text = (& $wrap "$task`nLine l a`nRoute -When { `$true }") }
            @{ Code = 'WorkflowRouteInvalid'; Line = 5; Text = (& $wrap "$task`nLine l a`nRoute l -When { `$true } -Line l") }
            @{ Code = 'WorkflowRouteLineUnknown'; Line = 4; Text = (& $wrap "$task`nRoute -When { `$true } -Line nope") }
            @{ Code = 'WorkflowRouteLineUnknown'; Line = 4; Text = (& $wrap "$task`nPick y -Line nope") }
            @{ Code = 'WorkflowRouteLineUnknown'; Line = 4; Text = (& $wrap "$task`nPick y -Line") }
            @{ Code = 'WorkflowCommandNotAllowed'; Line = 3; Text = (& $wrap 'Task a -When { Get-Date } { Show V }') }
            @{ Code = 'WorkflowCommandNotAllowed'; Line = 3; Text = (& $wrap 'Task a { param($P = (Get-Date)) Show V }') }
            @{ Code = 'WorkflowCommandNotAllowed'; Line = 3; Text = (& $wrap 'Task a { Exec tool (Get-Date) }') }
            @{ Code = 'WorkflowExpressionNotAllowed'; Line = 3; Text = (& $wrap 'Task a -When { $Fact.A.ToString() } { Show V }') }
            @{ Code = 'WorkflowExpressionNotAllowed'; Line = 3; Text = (& $wrap "Task a -When { [IO.File]::Exists('x') } { Show V }") }
            @{ Code = 'WorkflowExpressionNotAllowed'; Line = 3; Text = (& $wrap "Task a -When { 'x' > out.txt } { Show V }") }
            @{ Code = 'WorkflowArgumentNotLiteral'; Line = 3; Text = (& $wrap 'Task a -Help "x$(1)" { Show V }') }
            @{ Code = 'WorkflowArgumentNotLiteral'; Line = 3; Text = (& $wrap 'Task a -Help (1 + 1) { Show V }') }
            @{ Code = 'WorkflowArgumentNotLiteral'; Line = 5; Text = (& $wrap "$task`nLine l a`nRoute -When { `$true } -Line l -Set @{ A = (1 + 1) }") }
            @{ Code = 'WorkflowArgumentNotLiteral'; Line = 1; Text = "Flow Demo -Remote (1 + 1) { $task }" }
        )
        $codes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($entry in $table) {
            $path = New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $entry.Text
            $check = Test-QuietWorkflow -Path $path @definition
            $found = @($check.Violations | Where-Object { $_.Code -ceq $entry.Code -and $_.Line -eq $entry.Line })
            if ($check.Valid -or !$found.Count) {
                throw ('Expected {0} at line {1} for <{2}>, got: {3}' -f $entry.Code, $entry.Line, $entry.Text, (($check.Violations | ForEach-Object { $_.Code + '@' + $_.Line }) -join ', '))
            }
            if (@($check.Violations | Where-Object { $_.Code -cnotmatch '\AWorkflow[A-Za-z]+\z' -or $_.Line -lt 1 -or $_.Column -lt 1 -or !$_.Message }).Count) { throw ('A violation lacks a code, a position or a message: ' + $entry.Text) }
            $refused = $null
            try { $null = Import-QuietWorkflow -Path $path @definition } catch { $refused = $_.Exception.Message }
            $first = $check.Violations[0]
            $expected = 'WorkflowInvalid: {0} at line {1}, column {2}: ' -f $first.Code, $first.Line, $first.Column
            if (!$refused -or !$refused.StartsWith($expected, [StringComparison]::Ordinal)) { throw ('The load must refuse with <{0}>, got <{1}>' -f $expected, $refused) }
            $more = ' (+{0} more)' -f ($check.Violations.Count - 1)
            if (($check.Violations.Count -gt 1) -ne $refused.EndsWith($more, [StringComparison]::Ordinal)) { throw ('The refusal must count the other violations: ' + $refused) }
            $null = $codes.Add($entry.Code)
        }
        # One fault, one violation: the minimal fault of these codes reports nothing else.
        foreach ($single in @{ Code = 'WorkflowViewUnknown'; Text = (& $wrap 'Task a { Show W }') }, @{ Code = 'WorkflowLineTaskUnknown'; Text = (& $wrap "$task`nLine l b") },
            @{ Code = 'WorkflowKeywordUnknown'; Text = (& $wrap 'Job a') }, @{ Code = 'WorkflowCommandNotAllowed'; Text = (& $wrap 'Task a -When { Get-Date } { Show V }') }) {
            $check = Test-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $single.Text) @definition
            Assert-QuietWorkflowEqual @($check.Violations | ForEach-Object { $_.Code }) @($single.Code) ('single fault ' + $single.Code)
        }
        if ($codes.Count -ne 28) { throw ('The table must cover the 28 violation codes, it covers ' + $codes.Count) }
    }

    $cases['what the consumer does not declare is not checked, and what it declares is'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $text = "Set-StrictMode -Version Latest`nFlow Demo {`nTask a -When { `$Fact.Z } -Authorize Fly { Show W`nIn z { Run Missing.ps1 -Nope 1 } }`n}`n"
        $path = New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $text
        $open = Test-QuietWorkflow -Path $path
        if (!$open.Valid) { throw ('Without lists nothing is checked against them: ' + (($open.Violations | ForEach-Object { $_.Code }) -join ',')) }
        foreach ($entry in @{ Key = 'Fact'; Code = 'WorkflowFactUnknown' }, @{ Key = 'View'; Code = 'WorkflowViewUnknown' }, @{ Key = 'Authorization'; Code = 'WorkflowAuthorizationUnknown' },
            @{ Key = 'Variant'; Code = 'WorkflowVariantUnknown' }, @{ Key = 'ScriptRoot'; Code = 'WorkflowScriptUnknown' }) {
            $only = @{ $entry.Key = $definition[$entry.Key] }
            $check = Test-QuietWorkflow -Path $path @only
            Assert-QuietWorkflowEqual @($check.Violations | ForEach-Object { $_.Code }) @($entry.Code) ('declared ' + $entry.Key)
        }
        $dynamic = New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text "Flow Demo {`nTask a { Run Dyn.ps1 -Anything 1 }`n}`n"
        if (!(Test-QuietWorkflow -Path $dynamic @definition).Valid) { throw 'The parameters of a script with dynamic parameters cannot be judged, so they are accepted.' }
        $missing = $null
        try { $null = Test-QuietWorkflow -Path ([IO.Path]::Combine($RootDirectory, 'absent.workflow.ps1')) } catch { $missing = $_.Exception.Message }
        if ($missing -cnotlike 'WorkflowDescriptionMissing: *') { throw ('A missing description is refused by its code, got ' + $missing) }
        foreach ($bad in @{ Task = @{ Level = 'Task'; Expand = { } } }, @{ Mine = @{ Level = 'Other'; Expand = { } } }, @{ Mine = @{ Level = 'Task' } }, @{ 'my-word' = @{ Level = 'Task'; Expand = { } } }, @{ Mine = 'text' }) {
            $refused = $null
            try { $null = Test-QuietWorkflow -Path $path -Dialect $bad } catch { $refused = $_.Exception.Message }
            if ($refused -cnotlike 'WorkflowDialectInvalid: *') { throw ('A malformed dialect is refused by its code, got ' + $refused) }
        }
    }

    $cases['an invalid description is refused before any of it is evaluated, and a load leaves no keyword behind'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $names = @('Flow', 'Task', 'Line', 'Route', 'Run', 'Exec', 'Ask', 'Show', 'Sh', 'Pick')
        $visible = { @(Get-Command -Name $names -CommandType Alias, Function -ErrorAction Ignore).Count }
        $before = & $visible
        $null = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text (Get-QuietWorkflowTestDescription)) @definition
        Assert-QuietWorkflowEqual (& $visible) $before 'keywords after a load'
        # The dialect block would leave a marker if the flow were evaluated; the violation sits after it.
        $marker = [IO.Path]::Combine($RootDirectory, 'evaluated-' + [guid]::NewGuid().ToString('N'))
        $definition.Dialect['Pick'] = @{ Level = 'Flow'; Expand = { param($arguments) [IO.File]::WriteAllText($marker, 'evaluated'); throw 'PickEvaluated' }.GetNewClosure() }
        $invalid = New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text "Flow Demo {`nTask a { Show V }`nLine l a`nPick y -Line l`nTask b { Show W }`n}`n"
        $refused = $null
        try { $null = Import-QuietWorkflow -Path $invalid @definition } catch { $refused = $_.Exception.Message }
        if ($refused -cnotlike 'WorkflowInvalid: WorkflowViewUnknown at line 5, *') { throw ('Expected the static refusal, got ' + $refused) }
        if ([IO.File]::Exists($marker)) { throw 'A refused description was evaluated.' }
        # A dialect that fails while a valid description is evaluated: its code is kept, and nothing stays loaded.
        $valid = New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text "Flow Demo {`nTask a { Show V }`nLine l a`nPick y -Line l`n}`n"
        $refused = $null
        try { $null = Import-QuietWorkflow -Path $valid @definition } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'PickEvaluated' 'dialect refusal'
        if (![IO.File]::Exists($marker)) { throw 'A valid description is evaluated.' }
        Assert-QuietWorkflowEqual (& $visible) $before 'keywords after a failed load'
        $definition.Dialect['Pick'] = @{ Level = 'Flow'; Expand = { param($arguments) 'not a declaration' } }
        $refused = $null
        try { $null = Import-QuietWorkflow -Path $valid @definition } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowDialectInvalid: Pick' 'dialect result'
        # A fault that only evaluation can see is reported under a code too.
        $uncoded = New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text "Flow Demo -Remote a -Remote b {`nTask a { Show V }`n}`n"
        $refused = $null
        try { $null = Import-QuietWorkflow -Path $uncoded @definition } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowFlowInvalid: -Remote' 'repeated setting'
        $next = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text "Flow Next {`nTask a { Show V }`n}`n") @definition
        Assert-QuietWorkflowEqual $next.Name 'Next' 'a load after failed loads'
    }

    $cases['generated valid descriptions load exactly what they declare (seeded property)'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $seed = 20270102
        $random = [Random]::new($seed)
        for ($iteration = 0; $iteration -lt 60; $iteration++) {
            $taskNames = @(1..$random.Next(1, 7) | ForEach-Object { 't{0}-{1}' -f $_, $random.Next(0, 1000) })
            $expected = [ordered]@{}
            $text = [Text.StringBuilder]::new("Set-StrictMode -Version Latest`nFlow Gen$iteration -Remote r$iteration {`n")
            foreach ($name in $taskNames) {
                $authorized = $random.Next(0, 2) -eq 1
                $conditional = $random.Next(0, 2) -eq 1
                $parameters = @(1..$random.Next(1, 4) | ForEach-Object { 'P{0}' -f $_ } | Select-Object -First $random.Next(0, 4))
                $steps = [Collections.Generic.List[string]]::new()
                $body = [Text.StringBuilder]::new()
                if ($parameters.Count) { $null = $body.Append('param(' + (($parameters | ForEach-Object { '[string]$' + $_ }) -join ', ') + ")`n") }
                foreach ($step in 1..$random.Next(1, 5)) {
                    switch ($random.Next(0, 4)) {
                        0 { $null = $body.Append("Run Do-Thing.ps1 -Name n$step`n"); $steps.Add('Run:Do-Thing.ps1@') }
                        1 { $null = $body.Append("Show V`n"); $steps.Add('Show:V@') }
                        2 { $variant = @('x', 'y')[$random.Next(0, 2)]; $null = $body.Append("In $variant { Exec tool$step a }`n"); $steps.Add("Exec:tool$step@$variant") }
                        3 { $null = $body.Append("Sh word$step `$Fact.A`n"); $steps.Add("Sh:word$step@") }
                    }
                }
                $null = $text.Append("Task $name" + $(if ($conditional) { ' -When { $Fact.B }' }) + $(if ($authorized) { ' -Authorize Push' }) + " {`n" + $body + "}`n")
                $expected[$name] = @{ Authorized = $authorized; Conditional = $conditional; Parameters = $parameters; Steps = $steps.ToArray() }
            }
            $lines = [ordered]@{}
            foreach ($line in 1..$random.Next(1, 4)) {
                $members = @($taskNames | Where-Object { $random.Next(0, 2) -eq 1 })
                if (!$members.Count) { $members = @($taskNames[0]) }
                $lines["l$line"] = $members
                $null = $text.Append("Line l$line " + ($members -join ', ') + "`n")
            }
            $routed = @($lines.Keys)[$random.Next(0, $lines.Count)]
            $null = $text.Append("Route -When { `$Fact.A } -Line $routed`n}`n")
            $flow = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $text.ToString()) @definition
            $label = "seed $seed iteration $iteration"
            Assert-QuietWorkflowEqual $flow.Name "Gen$iteration" "$label name"
            Assert-QuietWorkflowEqual $flow.Settings['Remote'] "r$iteration" "$label setting"
            Assert-QuietWorkflowEqual @($flow.Tasks.Keys) $taskNames "$label tasks"
            foreach ($name in $taskNames) {
                $task = $flow.Tasks[$name]
                Assert-QuietWorkflowEqual ($null -ne $task.Authorize) $expected[$name].Authorized "$label $name authorized"
                Assert-QuietWorkflowEqual ($null -ne $task.When) $expected[$name].Conditional "$label $name conditional"
                Assert-QuietWorkflowEqual @($task.Parameters | ForEach-Object { $_.Name }) $expected[$name].Parameters "$label $name parameters"
                Assert-QuietWorkflowEqual @($task.Steps | ForEach-Object { $_.Keyword + ':' + $_.Target + '@' + $_.Variant }) $expected[$name].Steps "$label $name steps"
            }
            Assert-QuietWorkflowEqual @($flow.Lines.Keys) @($lines.Keys) "$label lines"
            foreach ($line in $lines.Keys) { Assert-QuietWorkflowEqual @($flow.Lines[$line]) $lines[$line] "$label line $line" }
            Assert-QuietWorkflowEqual $flow.Routes.Count 1 "$label routes"
            Assert-QuietWorkflowEqual $flow.Routes[0].Line $routed "$label routed line"
        }
    }

    $cases['damaged descriptions yield coded violations or a coded refusal, never anything else (seeded fuzz)'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $base = Get-QuietWorkflowTestDescription
        $fragments = @('{', '}', '(', ')', '"', "'", '$', '$Fact.', '-', ',', '|', ';', '&', '@{', "`n", ' ', 'Task ', 'Flow ', 'Line ', 'Route ', 'In ', 'Run ', 'Ask ', '-When ', '-Line ', '#', '<#', '`', '[', ']', '::', '.', '=', '>')
        $seed = 20270103
        $random = [Random]::new($seed)
        $outcomes = @{ Valid = 0; Invalid = 0; Refused = 0 }
        for ($iteration = 0; $iteration -lt 300; $iteration++) {
            $text = $base
            foreach ($edit in 1..$random.Next(1, 4)) {
                $position = $random.Next(0, $text.Length + 1)
                switch ($random.Next(0, 4)) {
                    0 { $text = $text.Insert($position, $fragments[$random.Next(0, $fragments.Count)]) }
                    1 { if ($position -lt $text.Length) { $text = $text.Remove($position, [Math]::Min($random.Next(1, 12), $text.Length - $position)) } }
                    2 { $text = $text.Substring(0, $position) }
                    3 { $other = $random.Next(0, $text.Length + 1); $low = [Math]::Min($position, $other); $high = [Math]::Max($position, $other)
                        $text = $text.Substring(0, $low) + $text.Substring($low, $high - $low) + $text.Substring($low) }
                }
            }
            $label = "seed $seed iteration $iteration"
            $path = New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $text
            $check = Test-QuietWorkflow -Path $path @definition
            if ($check.Valid -ne !$check.Violations.Count) { throw "$label Valid disagrees with the violations" }
            foreach ($violation in $check.Violations) {
                if ($violation.Code -cnotmatch '\AWorkflow[A-Za-z]+\z' -or $violation.Line -lt 1 -or $violation.Column -lt 1) { throw "$label uncoded violation: $($violation.Code)" }
            }
            $refused = $null
            try { $flow = Import-QuietWorkflow -Path $path @definition } catch { $refused = $_.Exception.Message }
            if (!$check.Valid) {
                if ($refused -cnotlike 'WorkflowInvalid: *') { throw "$label an invalid description must be refused as WorkflowInvalid, got <$refused>" }
                $outcomes.Invalid++
            } elseif ($refused) {
                if ($refused -cnotmatch '\A(?:Workflow[A-Za-z]+|PickInvalid)(?:: [\s\S]*)?\z') { throw "$label uncoded refusal <$refused> for <$text>" }
                $outcomes.Refused++
            } else {
                if (!$flow.Name -or !$flow.Tasks.Count) { throw "$label a loaded flow has a name and a task" }
                $outcomes.Valid++
            }
        }
        if (!$outcomes.Invalid -or !$outcomes.Valid) { throw ('The fuzz must reach both verdicts: ' + ($outcomes | ConvertTo-Json -Compress)) }
    }

    $cases['a flow resolves its route, the state of each task and the next task from the facts'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $flow = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text (Get-QuietWorkflowTestDescription)) @definition
        $describe = { param($state) $state.Route + '>' + $state.Line + '>' + $state.OwnedBy + '>' + (($state.Tasks | ForEach-Object { $_.Name + '=' + $_.State }) -join ',') + '>' + $state.Next }
        $table = @(
            @{ Fact = @{ A = $true; B = '' }; Place = 'main'; Expected = 'first>main>>build=NeedsAuthorization,clean=Ready>clean' }
            @{ Fact = @{ A = $true; B = 'y' }; Place = 'main'; Expected = 'first>main>>build=NeedsAuthorization,clean=Ready>clean' }
            @{ Fact = @{ A = $true; B = '' }; Place = ''; Expected = 'first>main>>build=Blocked,clean=Ready>clean' }
            @{ Fact = @{ A = $true; B = '' }; Place = 'Main'; Expected = 'first>main>>build=Blocked,clean=Ready>clean' }
            @{ Fact = @{ A = $false; B = 'y' }; Place = 'main'; Expected = 'pick y>short>>clean=Ready>clean' }
            @{ Fact = @{ A = $false; B = 'n' }; Place = 'main'; Expected = 'route 3>>Someone>>' }
        )
        foreach ($entry in $table) {
            $state = Get-QuietWorkflowState -Flow $flow -Fact ([pscustomobject]$entry.Fact) -Place $entry.Place
            Assert-QuietWorkflowEqual (& $describe $state) $entry.Expected ('state for ' + ($entry.Fact | ConvertTo-Json -Compress) + ' from <' + $entry.Place + '>')
        }
        $state = Get-QuietWorkflowState -Flow $flow -Fact ([pscustomobject]@{ A = $true; B = '' }) -Place 'main'
        Assert-QuietWorkflowEqual ($state.Tasks[0].Reason + '|' + $state.Tasks[0].Authorize + '|' + $state.Tasks[0].Help) 'Push|Push|Build it.' 'why build waits'
        Assert-QuietWorkflowEqual (Get-QuietWorkflowState -Flow $flow -Fact ([pscustomobject]@{ A = $true; B = '' })).Tasks[0].Reason 'runs from main' 'why build is blocked'
        Assert-QuietWorkflowEqual (Resolve-QuietWorkflowRoute -Flow $flow -Fact ([pscustomobject]@{ A = $false; B = 'y' })).Name 'pick y' 'route alone'
        # A condition that does not hold comes before the place and the authorization; a ready task with an authorization is never next.
        $text = "Flow Order {`nTask a -When { `$Fact.A } -From main -Authorize Push { Show V }`nTask b -Authorize Push { Show V }`nTask c -When { `$Fact.B } { Show V }`nLine l a, b, c`nRoute -When { `$Flow.Gate -ceq 'open' } -Line l`n}`n"
        $order = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $text) @definition
        $state = Get-QuietWorkflowState -Flow $order -Fact ([pscustomobject]@{ A = $false; B = $false }) -FlowData @{ Gate = 'open' }
        Assert-QuietWorkflowEqual (& $describe $state) 'route 1>l>>a=NotApplicable,b=NeedsAuthorization,c=NotApplicable>' 'no ready task'
        if ($state.Tasks[0].Reason -cnotlike 'its condition does not hold: *$Fact.A*') { throw ('The reason names the condition: ' + $state.Tasks[0].Reason) }
        $state = Get-QuietWorkflowState -Flow $order -Fact ([pscustomobject]@{ A = $true; B = $true }) -FlowData @{ Gate = 'open' }
        Assert-QuietWorkflowEqual (& $describe $state) 'route 1>l>>a=Blocked,b=NeedsAuthorization,c=Ready>c' 'third task is next'
        # No route claims the situation: the state says so, with no task and no next task.
        $state = Get-QuietWorkflowState -Flow $order -Fact ([pscustomobject]@{ A = $true; B = $true }) -FlowData @{ Gate = 'shut' }
        Assert-QuietWorkflowEqual (& $describe $state) '>>>>' 'no route'
        if ($null -ne $state.Route -or $null -ne $state.Next -or $state.Tasks.Count) { throw 'Without a route nothing is reported as present.' }
        $refused = $null
        try { $null = Get-QuietWorkflowState -Flow $flow -Fact ([pscustomobject]@{ B = 'y' }) } catch { $refused = $_.Exception.Message }
        if ($refused -cnotlike 'WorkflowBlockFailed: route first: *') { throw ('A fact that is not observed stops the evaluation under a code, got ' + $refused) }
        # A fact declared as unobserved makes the tasks whose condition reads it Unknown, whatever value it carries:
        # Unknown is neither ready nor next, and the other tasks are judged as usual.
        foreach ($value in $true, $false, $null) {
            $state = Get-QuietWorkflowState -Flow $order -Fact ([pscustomobject]@{ A = $value; B = $true }) -Place 'main' -FlowData @{ Gate = 'open' } -UnobservedFact A
            Assert-QuietWorkflowEqual (& $describe $state) 'route 1>l>>a=Unknown,b=NeedsAuthorization,c=Ready>c' "unobserved fact carrying <$value>"
            Assert-QuietWorkflowEqual $state.Tasks[0].Reason 'not observed: A' 'why a task is unknown'
        }
        $state = Get-QuietWorkflowState -Flow $order -Fact ([pscustomobject]@{ A = $true; B = $true }) -Place 'main' -FlowData @{ Gate = 'open' } -UnobservedFact A, B, Other
        Assert-QuietWorkflowEqual (& $describe $state) 'route 1>l>>a=Unknown,b=NeedsAuthorization,c=Unknown>' 'every conditional task unknown'
        # Fact names are case-sensitive, and a name that no condition reads changes nothing.
        $state = Get-QuietWorkflowState -Flow $order -Fact ([pscustomobject]@{ A = $true; B = $true }) -Place 'main' -FlowData @{ Gate = 'open' } -UnobservedFact a, Gate, Fact
        Assert-QuietWorkflowEqual (& $describe $state) 'route 1>l>>a=NeedsAuthorization,b=NeedsAuthorization,c=Ready>c' 'unrelated unobserved names'
        # A member of an unobserved fact is as unknown as the fact, also behind a negation.
        $text = "Flow Deep {`nTask a -When { !`$Fact.P.Number } { Show V }`nTask b -When { `$Fact.Q -and `$Fact.P } { Show V }`nTask c -When { `$Fact.Q } { Show V }`nLine l a, b, c`nRoute -When { `$Fact.Q } -Line l`n}`n"
        $wider = $definition.Clone()
        $wider['Fact'] = @('P', 'Q')
        $deep = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $text) @wider
        $state = Get-QuietWorkflowState -Flow $deep -Fact ([pscustomobject]@{ P = $null; Q = $true }) -UnobservedFact P
        Assert-QuietWorkflowEqual (& $describe $state) 'route 1>l>>a=Unknown,b=Unknown,c=Ready>c' 'member of an unobserved fact'
        Assert-QuietWorkflowEqual $state.Tasks[1].Reason 'not observed: P' 'only the unobserved fact is named'
        # A route cannot be chosen on a fact that was not observed: no route is guessed, none is skipped.
        foreach ($entry in @{ Flow = $deep; Fact = @{ P = 1; Q = $true }; Unobserved = 'Q'; Expected = 'WorkflowFactNotObserved: route route 1 reads Q' },
            @{ Flow = $flow; Fact = @{ A = $false; B = 'y' }; Unobserved = 'B', 'A'; Expected = 'WorkflowFactNotObserved: route first reads A' },
            @{ Flow = $flow; Fact = @{ A = $false; B = 'y' }; Unobserved = 'B'; Expected = 'WorkflowFactNotObserved: route pick y reads B' },
            @{ Flow = $flow; Fact = @{ A = $true; B = 'y' }; Unobserved = 'B'; Expected = $null }) {
            $refused = $null
            try { $null = Get-QuietWorkflowState -Flow $entry.Flow -Fact ([pscustomobject]$entry.Fact) -UnobservedFact $entry.Unobserved } catch { $refused = $_.Exception.Message }
            Assert-QuietWorkflowEqual $refused $entry.Expected ('route on unobserved ' + ($entry.Unobserved -join ','))
        }
        $refused = $null
        try { $null = Resolve-QuietWorkflowRoute -Flow $deep -Fact ([pscustomobject]@{ P = 1; Q = $true }) -UnobservedFact Q } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowFactNotObserved: route route 1 reads Q' 'route resolution alone'
    }

    $cases['a task resolves into its steps with evaluated arguments, and what is not given is dropped'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $flow = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text (Get-QuietWorkflowTestDescription)) @definition
        $fact = [pscustomobject]@{ A = $true; B = 'bee' }
        $route = Resolve-QuietWorkflowRoute -Flow $flow -Fact $fact
        $steps = { param($plan) @($plan.Steps | ForEach-Object { $_.Keyword + ' ' + $_.Target + ' [' + (($_.Arguments | ForEach-Object { [string]$_ }) -join '|') + ']' }) }
        $plan = Resolve-QuietWorkflowTask -Flow $flow -Task build -Fact $fact -Route $route -Parameter @{ Name = 'n1' } -Variant x
        Assert-QuietWorkflowEqual (& $steps $plan) @('Run Do-Thing.ps1 [-Name|n1|-Fast]', 'Exec tool [--flag]') 'steps of variant x'
        Assert-QuietWorkflowEqual ($plan.Task + '|' + $plan.Variant + '|' + $plan.Authorize + '|' + $plan.Typed + '|' + ($plan.Shows -join ',')) 'build|x|Push|n1|V' 'plan of variant x'
        Assert-QuietWorkflowEqual @($plan.Parameters.Keys) @('Name') 'given parameters'
        $plan = Resolve-QuietWorkflowTask -Flow $flow -Task build -Fact $fact -Route $route -Parameter @{ name = 'n 1'; Note = 'memo' } -Variant y
        Assert-QuietWorkflowEqual (& $steps $plan) @('Exec sh [echo|n 1|bee]', 'Exec tool [--flag|memo]') 'steps of variant y'
        Assert-QuietWorkflowEqual @($plan.Parameters.Keys) @('Name', 'Note') 'parameter names as declared'
        # The default of a parameter fills it; text that starts with a dash stays a value.
        $plan = Resolve-QuietWorkflowTask -Flow $flow -Task build -Fact $fact -Route $route -Variant x
        Assert-QuietWorkflowEqual (& $steps $plan)[0] 'Run Do-Thing.ps1 [-Name|origin|-Fast]' 'defaulted parameter'
        Assert-QuietWorkflowEqual $plan.Typed 'origin' 'typed target from the default'
        $plan = Resolve-QuietWorkflowTask -Flow $flow -Task build -Fact $fact -Route $route -Parameter @{ Name = '-Fast' } -Variant x
        Assert-QuietWorkflowEqual (& $steps $plan)[0] 'Run Do-Thing.ps1 [-Name|-Fast|-Fast]' 'a value that looks like a parameter'
        $plan = Resolve-QuietWorkflowTask -Flow $flow -Task clean -Fact $fact -Route $route
        Assert-QuietWorkflowEqual (& $steps $plan) @('Run Do-Thing.ps1 [-WhatIf]') 'a task without parameter or variant'
        if ($null -ne $plan.Variant -or $null -ne $plan.Typed -or $null -ne $plan.Authorize -or $plan.Shows.Count) { throw 'What a task does not declare is absent from its plan.' }
        foreach ($entry in @(
                @{ Code = 'WorkflowParameterMissing: build needs Where'; Arguments = @{ Task = 'build'; Parameter = @{ Name = 'n1' } } }
                @{ Code = 'WorkflowParameterUnknown: build has no parameter Nope'; Arguments = @{ Task = 'build'; Parameter = @{ Nope = 1 }; Variant = 'x' } }
                @{ Code = 'WorkflowTaskUnknown: nope'; Arguments = @{ Task = 'nope' } }
                @{ Code = 'WorkflowVariantUnknown: z'; Arguments = @{ Task = 'build'; Variant = 'z' } }
                @{ Code = 'WorkflowVariantUnknown: X'; Arguments = @{ Task = 'build'; Variant = 'X' } }
            )) {
            $refused = $null
            $arguments = $entry.Arguments
            try { $null = Resolve-QuietWorkflowTask -Flow $flow -Fact $fact -Route $route @arguments } catch { $refused = $_.Exception.Message }
            Assert-QuietWorkflowEqual $refused $entry.Code 'refusal'
        }
        $taskInput = Get-QuietWorkflowTaskInput -Flow $flow -Task build -Fact $fact -Route $route
        Assert-QuietWorkflowEqual ($taskInput.Missing -join ',') 'Where' 'what is still to ask'
        Assert-QuietWorkflowEqual @($taskInput.Asks | ForEach-Object { $_.Parameter + ':' + $_.Kind + ':' + $_.Optional }) @('Name:Text:False', 'Where:Choose:False') 'how to ask'
        # Defaults read the route, the flow data and earlier answers; a variant chosen by default selects its own declarations.
        $text = @'
Flow Inputs -Remote origin {
    Task t -Typed { $Target } {
        param([Parameter(Mandatory)][string]$Target, [string]$Folder, [string[]]$List, [string]$Unset)
        Ask Where -Choose { 'x', 'y' } -Default { $Route.Variant }
        Ask Target -Text 'Target' -Default { $Flow.Extra }
        In y {
            Ask Folder -Text 'Folder' -Default { "$($Flow.Remote)/$Target" }
            Exec mk $Folder
        }
        In x { Exec never }
        Run Plain.ps1 -Name $Unset
        Run Do-Thing.ps1 -Name $List -Fast
        Exec tool $Unset $Fact.A last
    }
    Line l t
    Route -When { $true } -Line l -Set @{ Variant = 'y' }
}
'@
        $inputs = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $text) @definition
        $taken = Resolve-QuietWorkflowRoute -Flow $inputs -Fact $fact
        $plan = Resolve-QuietWorkflowTask -Flow $inputs -Task t -Fact $fact -Route $taken -FlowData @{ Extra = 'tgt' } -Parameter @{ List = @('a', 'b c') }
        Assert-QuietWorkflowEqual (& $steps $plan) @('Exec mk [origin/tgt]', 'Run Plain.ps1 []', 'Run Do-Thing.ps1 [-Name|a b c|-Fast]', 'Exec tool [True|last]') 'defaults, variant and dropped values'
        Assert-QuietWorkflowEqual @($plan.Steps[2].Arguments[1]).Count 2 'a list stays one argument of two items'
        Assert-QuietWorkflowEqual ($plan.Variant + '|' + $plan.Typed) 'y|tgt' 'variant and typed target from defaults'
        $refused = $null
        try { $null = Resolve-QuietWorkflowTask -Flow $inputs -Task t -Fact $fact -Route $taken -FlowData @{ Extra = '' } } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowParameterMissing: t needs Target' 'a default that gives nothing leaves the parameter missing'
        $refused = $null
        try { $null = Resolve-QuietWorkflowTask -Flow $inputs -Task t -Fact $fact -Route $taken } catch { $refused = $_.Exception.Message }
        if ($refused -cnotlike 'WorkflowBlockFailed: default of Target in task t: *') { throw ('A default that reads a value nobody gave fails under a code, got ' + $refused) }
        $plan = Resolve-QuietWorkflowTask -Flow $inputs -Task t -Fact $fact -Route $taken -Parameter @{ Target = 'given'; Folder = 'mine' } -Variant x
        Assert-QuietWorkflowEqual (& $steps $plan)[0] 'Exec never []' 'a given variant wins over the default'
    }

    $cases['a resolved Run step holds exactly the given parameters, in order (seeded property)'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $definition.Remove('ScriptRoot')
        $names = @('Alpha', 'Beta', 'Gamma', 'Delta', 'Epsilon')
        $text = "Flow Prop {`nTask t {`nparam(" + (($names | ForEach-Object { '$' + $_ }) -join ', ') + ")`nRun Any.ps1 " + (($names | ForEach-Object { '-' + $_ + ' $' + $_ }) -join ' ') + " -Always`n}`n}`n"
        $flow = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $text) @definition
        $pool = @('plain', 'with space', '-dash', '--double', '-Always', '-Alpha', '0', 'é', '"quoted"', "it's", '$dollar', '`tick')
        $seed = 20270106
        $random = [Random]::new($seed)
        for ($iteration = 0; $iteration -lt 200; $iteration++) {
            $given = [ordered]@{}
            $expected = [Collections.Generic.List[string]]::new()
            foreach ($name in $names) {
                switch ($random.Next(0, 4)) {
                    0 { }
                    1 { $given[$name] = '' }
                    2 { $given[$name] = $pool[$random.Next(0, $pool.Count)]; $expected.Add('-' + $name); $expected.Add($given[$name]) }
                    3 { $given[$name] = $random.Next(0, 1000); $expected.Add('-' + $name); $expected.Add([string]$given[$name]) }
                }
            }
            $expected.Add('-Always')
            $plan = Resolve-QuietWorkflowTask -Flow $flow -Task t -Fact ([pscustomobject]@{ A = 1; B = 2 }) -Route $null -Parameter $given
            Assert-QuietWorkflowEqual @($plan.Steps[0].Arguments | ForEach-Object { [string]$_ }) $expected.ToArray() ("seed $seed iteration ${iteration}: " + ($given | ConvertTo-Json -Compress))
        }
    }

    $cases['a runtime without a quiet command is refused before anything runs'] = {
        foreach ($bad in 'text', 42, @{ }) {
            $refused = $null
            try { $null = New-QuietWorkflowRuntime -Quiet $bad } catch { $refused = $_.Exception.Message }
            if ($refused -cnotlike 'WorkflowRuntimeInvalid: *') { throw ('A runtime is not built on ' + $bad.GetType().Name + ': ' + $refused) }
        }
        $calls = @{ Count = 0 }
        $good = New-QuietWorkflowRuntime -Quiet { $calls.Count++ }.GetNewClosure() -WorkspaceRoot $RootDirectory -ConsoleAssembly 'console.dll' -Data @{ A = 1 } -State @{ B = 2 }
        Assert-QuietWorkflowEqual $good.Bootstrap.Source 'Explicit' 'source'
        Assert-QuietWorkflowEqual $good.Bootstrap.WorkspaceRoot ([IO.Path]::GetFullPath($RootDirectory)) 'workspace root'
        Assert-QuietWorkflowEqual $good.Bootstrap.ConsoleAssembly 'console.dll' 'console assembly'
        Assert-QuietWorkflowEqual ($good.Data['A'] + $good.State['B']) 3 'caller tables'
        Assert-QuietWorkflowEqual @($good.PSObject.Properties | ForEach-Object { $_.Name }) @('Data', 'State', 'Bootstrap') 'runtime members'
        Assert-QuietWorkflowEqual @($good.Bootstrap.PSObject.Properties | ForEach-Object { $_.Name }) @('WorkspaceRoot', 'Script', 'Companion', 'Modules', 'Quiet', 'ConsoleAssembly', 'Source') 'bootstrap members'
        $bare = New-QuietWorkflowRuntime -Quiet { }
        if ($null -ne $bare.Bootstrap.WorkspaceRoot -or $null -ne $bare.Bootstrap.ConsoleAssembly -or $null -ne $bare.Bootstrap.Script) { throw 'What is not given is absent, not empty text.' }
        foreach ($runtime in $null, [pscustomobject]@{ Data = @{} }, [pscustomobject]@{ Bootstrap = $null }, [pscustomobject]@{ Bootstrap = [pscustomobject]@{ Quiet = 'quiet' } }, [pscustomobject]@{ Bootstrap = [pscustomobject]@{ Source = 'x' } }) {
            $refused = $null
            try { $null = Invoke-QuietWorkflowNative -Runtime $runtime -FilePath 'tool' } catch { $refused = $_.Exception.Message }
            if ($refused -cnotlike '*WorkflowRuntimeInvalid*' -and $null -ne $runtime) { throw ('A native call needs a runtime with a quiet command: ' + $refused) }
            if ($null -eq $refused) { throw 'A native call without a usable runtime must fail.' }
        }
        Assert-QuietWorkflowEqual $calls.Count 0 'calls made while building and refusing'
    }

    $cases['a native call reaches quiet only through the runtime object and keeps a bounded tail'] = {
        $seen = @{ Arguments = $null; Calls = 0 }
        $double = {
            $seen.Calls++
            $seen.Arguments = @($args)
            $data = $args[[array]::IndexOf($args, '-Data') + 1]
            $output = $args[[array]::IndexOf($args, '-OnOutput') + 1]
            $complete = $args[[array]::IndexOf($args, '-OnComplete') + 1]
            $native = [pscustomobject]@{ Data = $data }
            foreach ($number in 1..5) { & $output ([pscustomobject]@{ Stream = $(if ($number -eq 2) { 'stderr' } else { 'stdout' }); Text = "line $number`r`n" }) $native }
            [pscustomobject]@{ Outcome = 'Success'; Completeness = @{ Source = $true; Analysis = $true }; Error = @(); Data = (& $complete $native) }
        }.GetNewClosure()
        $runtime = New-QuietWorkflowRuntime -Quiet $double
        $heard = [Collections.Generic.List[string]]::new()
        $result = Invoke-QuietWorkflowNative -Runtime $runtime -FilePath 'no-such-tool-here' -ArgumentList @('a', '', 'c d') -WorkingDirectory $RootDirectory -LogFile 'step.log' -MaxLines 3 -OnLine { param($stream, $text) $heard.Add($stream + '>' + $text) }.GetNewClosure()
        Assert-QuietWorkflowEqual $seen.Calls 1 'calls'
        $arguments = $seen.Arguments
        $value = { param($name) $arguments[[array]::IndexOf($arguments, $name) + 1] }
        if ($arguments[0] -cne '-AsObject') { throw 'The call asks quiet for an object first.' }
        Assert-QuietWorkflowEqual (& $value '-RecordDelimiter') 'LF' 'record delimiter'
        Assert-QuietWorkflowEqual (& $value '-WorkingDirectory') $RootDirectory 'working directory'
        Assert-QuietWorkflowEqual (& $value '-LogFile') 'step.log' 'log file'
        Assert-QuietWorkflowEqual (& $value '-FilePath') 'no-such-tool-here' 'file path'
        Assert-QuietWorkflowEqual @(& $value '-ArgumentList') @('a', '', 'c d') 'argument list'
        Assert-QuietWorkflowEqual $result.Succeeded $true 'verdict'
        Assert-QuietWorkflowEqual @($result.Lines | ForEach-Object { $_.Stream + '>' + $_.Text }) @('stdout>line 3', 'stdout>line 4', 'stdout>line 5') 'kept tail'
        Assert-QuietWorkflowEqual $result.TotalLines 5 'total lines'
        Assert-QuietWorkflowEqual $result.DroppedLines 2 'dropped lines'
        Assert-QuietWorkflowEqual $result.Result.Data 5 'quiet result kept'
        Assert-QuietWorkflowEqual $heard.ToArray() @('stdout>line 1', 'stderr>line 2', 'stdout>line 3', 'stdout>line 4', 'stdout>line 5') 'lines heard live'
        $plain = Invoke-QuietWorkflowNative -Runtime $runtime -FilePath 'tool' -MaxLines 0
        Assert-QuietWorkflowEqual ($plain.Lines.Count.ToString() + '/' + $plain.TotalLines + '/' + $plain.DroppedLines) '0/5/5' 'no tail kept'
        if ([array]::IndexOf($seen.Arguments, '-WorkingDirectory') -ge 0 -or [array]::IndexOf($seen.Arguments, '-LogFile') -ge 0) { throw 'An option that is not given is not passed.' }
        Assert-QuietWorkflowEqual @($seen.Arguments[[array]::IndexOf($seen.Arguments, '-ArgumentList') + 1]).Count 0 'empty argument list'
    }

    $cases['the verdict of a native call needs success, a complete source and analysis, and no error'] = {
        $writable = [Collections.Generic.Dictionary[string, object]]::new()
        $writable['Source'] = $true
        $writable['Analysis'] = $true
        $readOnly = [Collections.ObjectModel.ReadOnlyDictionary[string, object]]::new($writable)
        $table = @(
            @{ Succeeded = $true; Result = [pscustomobject]@{ Outcome = 'Success'; Completeness = @{ Source = $true; Analysis = $true }; Error = @() } }
            @{ Succeeded = $true; Result = [pscustomobject]@{ Outcome = 'Success'; Completeness = [pscustomobject]@{ Source = $true; Analysis = $true }; Error = $null } }
            @{ Succeeded = $true; Result = [pscustomobject]@{ Outcome = 'Success'; Completeness = $readOnly; Error = @() } }
            @{ Succeeded = $false; Result = [pscustomobject]@{ Outcome = 'Failed'; Completeness = @{ Source = $true; Analysis = $true }; Error = @() } }
            @{ Succeeded = $false; Result = [pscustomobject]@{ Outcome = 'success'; Completeness = @{ Source = $true; Analysis = $true }; Error = @() } }
            @{ Succeeded = $false; Result = [pscustomobject]@{ Outcome = 'Success'; Completeness = @{ Source = $false; Analysis = $true }; Error = @() } }
            @{ Succeeded = $false; Result = [pscustomobject]@{ Outcome = 'Success'; Completeness = @{ Source = $true; Analysis = $false }; Error = @() } }
            @{ Succeeded = $false; Result = [pscustomobject]@{ Outcome = 'Success'; Completeness = @{ Source = $true }; Error = @() } }
            @{ Succeeded = $false; Result = [pscustomobject]@{ Outcome = 'Success'; Error = @() } }
            @{ Succeeded = $false; Result = [pscustomobject]@{ Outcome = 'Success'; Completeness = @{ Source = $true; Analysis = $true }; Error = @([pscustomobject]@{ Code = 'LogFileWriteFailed' }) }; Codes = @('LogFileWriteFailed') }
            @{ Succeeded = $false; Result = [pscustomobject]@{ Completeness = @{ Source = $true; Analysis = $true }; Error = @() } }
            @{ Succeeded = $false; Result = $null }
        )
        $index = 0
        foreach ($entry in $table) {
            $result = $entry.Result
            $runtime = New-QuietWorkflowRuntime -Quiet { $result }.GetNewClosure()
            $observed = Invoke-QuietWorkflowNative -Runtime $runtime -FilePath 'tool'
            Assert-QuietWorkflowEqual $observed.Succeeded $entry.Succeeded "verdict of row $index"
            Assert-QuietWorkflowEqual @($observed.ErrorCodes) @($entry['Codes'] | Where-Object { $_ }) "error codes of row $index"
            $index++
        }
    }

    $cases['the session runtime names the loaded Core, and a real native call returns its lines'] = {
        $runtime = New-QuietWorkflowRuntime -WorkspaceRoot $WorkspaceRoot
        Assert-QuietWorkflowEqual $runtime.Bootstrap.Source 'Session' 'source'
        $core = [IO.Path]::Combine([IO.Path]::GetFullPath($WorkspaceRoot), 'src', 'Core', 'src', 'Quietly')
        Assert-QuietWorkflowEqual $runtime.Bootstrap.Quiet.Name 'Invoke-Quietly' 'quiet command'
        Assert-QuietWorkflowEqual $runtime.Bootstrap.Quiet.Module.Path ([IO.Path]::Combine($core, 'Quietly.psm1')) 'quiet module'
        Assert-QuietWorkflowEqual @($runtime.Bootstrap.Modules | ForEach-Object { $_.Name + '|' + $_.ManifestPath }) @('Quietly|' + [IO.Path]::Combine($core, 'Quietly.psd1')) 'modules'
        $console = [IO.Path]::Combine($core, 'lib', 'engine', 'Spectre.Console.dll')
        Assert-QuietWorkflowEqual $runtime.Bootstrap.ConsoleAssembly $(if ([IO.File]::Exists($console)) { $console } else { $null }) 'console assembly'
        $pwsh = [Environment]::ProcessPath
        $result = Invoke-QuietWorkflowNative -Runtime $runtime -FilePath $pwsh -ArgumentList @('-NoProfile', '-NonInteractive', '-Command', "'first'; 'second'") -WorkingDirectory $RootDirectory
        if (!$result.Succeeded) { throw ('The native call failed: ' + $result.Outcome + ' ' + ($result.ErrorCodes -join ',')) }
        Assert-QuietWorkflowEqual @($result.Lines | ForEach-Object { $_.Stream + '>' + $_.Text }) @('stdout>first', 'stdout>second') 'lines'
        $failed = Invoke-QuietWorkflowNative -Runtime $runtime -FilePath $pwsh -ArgumentList @('-NoProfile', '-NonInteractive', '-Command', 'exit 3') -WorkingDirectory $RootDirectory
        if ($failed.Succeeded -or $failed.Outcome -ceq 'Success') { throw 'A non-zero exit code is not a success.' }
    }

    $cases
}
