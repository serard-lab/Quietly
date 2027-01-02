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

function New-QuietWorkflowTestAnsiConsole {
    <#
    .SYNOPSIS
    Builds a Spectre console whose keys come from a queue and whose output goes to a writer, for a test.
    .DESCRIPTION
    Spectre.Console ships no test console in the engine. This one wraps a real console created on a
    writer and replaces only its input; the two classes are written from the interface as the loaded
    assembly declares it, so a change of that interface fails here by name.
    .PARAMETER AssemblyPath
    Full path of the Spectre.Console assembly that Core ships.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$AssemblyPath)
    if (!('Spectre.Console.AnsiConsole' -as [type])) { Add-Type -LiteralPath $AssemblyPath -ErrorAction Stop }
    $interface = [Spectre.Console.IAnsiConsole]
    $name = { param($member) $interface.GetProperty($member).PropertyType.FullName }
    $text = @(
        'class QuietWorkflowTestInput : Spectre.Console.IAnsiConsoleInput {'
        '    [System.Collections.Generic.Queue[System.ConsoleKeyInfo]]$Keys = [System.Collections.Generic.Queue[System.ConsoleKeyInfo]]::new()'
        '    [bool] IsKeyAvailable() { return $this.Keys.Count -gt 0 }'
        '    [System.Nullable[System.ConsoleKeyInfo]] ReadKey([bool]$intercept) { if (!$this.Keys.Count) { throw ''TestKeysExhausted'' }; return $this.Keys.Dequeue() }'
        '    [System.Threading.Tasks.Task[System.Nullable[System.ConsoleKeyInfo]]] ReadKeyAsync([bool]$intercept, [System.Threading.CancellationToken]$token) {'
        '        return [System.Threading.Tasks.Task]::FromResult([System.Nullable[System.ConsoleKeyInfo]]$this.ReadKey($intercept))'
        '    }'
        '}'
        'class QuietWorkflowTestAnsi : Spectre.Console.IAnsiConsole {'
        '    [' + (& $name 'Profile') + ']$Profile'
        '    [' + (& $name 'Cursor') + ']$Cursor'
        '    [' + (& $name 'Input') + ']$Input'
        '    [' + (& $name 'ExclusivityMode') + ']$ExclusivityMode'
        '    [' + (& $name 'Pipeline') + ']$Pipeline'
        '    hidden [Spectre.Console.IAnsiConsole]$Inner'
        '    [void] Clear([bool]$home) { $this.Inner.Clear($home) }'
        '    [void] Write([' + $interface.GetMethod('Write').GetParameters()[0].ParameterType.FullName + ']$renderable) { $this.Inner.Write($renderable) }'
        '    [void] WriteAnsi([System.Action[' + $interface.GetMethod('WriteAnsi').GetParameters()[0].ParameterType.GetGenericArguments()[0].FullName + ']]$action) { $this.Inner.WriteAnsi($action) }'
        '}'
        '@{ Input = [QuietWorkflowTestInput]; Ansi = [QuietWorkflowTestAnsi] }'
    ) -join "`n"
    $types = . ([scriptblock]::Create($text))
    $writer = [IO.StringWriter]::new()
    $settings = [Spectre.Console.AnsiConsoleSettings]::new()
    $settings.Ansi = [Spectre.Console.AnsiSupport]::Yes
    $settings.Interactive = [Spectre.Console.InteractionSupport]::Yes
    # Spectre turns interaction off when it recognizes a CI service, whatever was asked; the keys here come from a queue.
    $settings.Enrichment.UseDefaultEnrichers = $false
    $settings.Out = [Spectre.Console.AnsiConsoleOutput]::new($writer)
    $inner = [Spectre.Console.AnsiConsole]::Create($settings)
    $keys = $types.Input::new()
    $ansi = $types.Ansi::new()
    $ansi.Inner = $inner
    $ansi.Profile = $inner.Profile
    $ansi.Cursor = $inner.Cursor
    $ansi.Input = $keys
    $ansi.ExclusivityMode = $inner.ExclusivityMode
    $ansi.Pipeline = $inner.Pipeline
    $press = {
        param([object[]]$Pressed)
        foreach ($item in $Pressed) {
            if ($item -is [ConsoleKey]) { $keys.Keys.Enqueue([ConsoleKeyInfo]::new($(if ($item -eq [ConsoleKey]::Enter) { [char]13 } elseif ($item -eq [ConsoleKey]::Spacebar) { [char]32 } else { [char]0 }), $item, $false, $false, $false)); continue }
            foreach ($char in ([string]$item).ToCharArray()) { $keys.Keys.Enqueue([ConsoleKeyInfo]::new($char, [ConsoleKey]::NoName, $false, $false, $false)) }
        }
    }.GetNewClosure()
    @{ Ansi = $ansi; Writer = $writer; Keys = $keys.Keys; Press = $press }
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
        # No step is built on an unobserved fact, in any variant and in the typed target; what an Ask reads is
        # only an offer to the person, so an unobserved default gives nothing and the task still resolves.
        $text = "Flow Steps {`nTask body { Run Do-Thing.ps1 -Name `$Fact.P }`nTask typed -Authorize Push -Typed { `$Fact.P } { Show V }`n" +
            "Task asked { param([string]`$Name)`nAsk Name -Text 'n' -Default { `$Fact.P }`nRun Do-Thing.ps1 -Name `$Name -Fast }`nTask other { Run Do-Thing.ps1 -Name `$Fact.Q }`nLine l body, typed, asked, other`nRoute -When { `$true } -Line l`n}`n"
        $stepFlow = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $text) @wider
        $stepFact = [pscustomobject]@{ P = $null; Q = 'q' }
        $stepRoute = Resolve-QuietWorkflowRoute -Flow $stepFlow -Fact $stepFact -UnobservedFact P
        foreach ($entry in @{ Task = 'body'; Expected = 'WorkflowFactNotObserved: task body reads P' }, @{ Task = 'typed'; Expected = 'WorkflowFactNotObserved: task typed reads P' }, @{ Task = 'asked'; Expected = $null }, @{ Task = 'other'; Expected = $null }) {
            $refused = $null
            $resolved = $null
            try { $resolved = Resolve-QuietWorkflowTask -Flow $stepFlow -Task $entry.Task -Fact $stepFact -Route $stepRoute -UnobservedFact P, Other } catch { $refused = $_.Exception.Message }
            Assert-QuietWorkflowEqual $refused $entry.Expected ('resolution of task ' + $entry.Task + ' without fact P')
        }
        $resolved = Resolve-QuietWorkflowTask -Flow $stepFlow -Task asked -Fact $stepFact -Route $stepRoute -UnobservedFact P
        Assert-QuietWorkflowEqual @($resolved.Steps[0].Arguments) @('-Fast') 'an unobserved default gives no value'
        Assert-QuietWorkflowEqual @((Resolve-QuietWorkflowTask -Flow $stepFlow -Task body -Fact ([pscustomobject]@{ P = 'p'; Q = 'q' }) -Route $stepRoute).Steps[0].Arguments) @('-Name', 'p') 'an observed fact reaches the step'
        $refused = $null
        try { $null = Resolve-QuietWorkflowTask -Flow $flow -Task build -Fact ([pscustomobject]@{ A = $true; B = $null }) -Route (Resolve-QuietWorkflowRoute -Flow $flow -Fact ([pscustomobject]@{ A = $true; B = $null })) -Parameter @{ Name = 'n' } -Variant x -UnobservedFact B } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowFactNotObserved: task build reads B' 'a fact read by another variant of the task'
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

    $cases['a plan is checked in full before its first step: authorization, typed target, scripts and arguments'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $flow = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text (Get-QuietWorkflowTestDescription)) @definition
        $fact = [pscustomobject]@{ A = $true; B = 'b' }
        $route = Resolve-QuietWorkflowRoute -Flow $flow -Fact $fact
        $plan = Resolve-QuietWorkflowTask -Flow $flow -Task build -Fact $fact -Route $route -Parameter @{ Name = '-n 1'; Note = 'later' } -Variant x
        Assert-QuietWorkflowEqual @($plan.Steps[0].Parameters | ForEach-Object { [string]$_.Name + '=' + $_.HasValue + '=' + $_.Value }) @('Name=True=-n 1', 'Fast=False=') 'parameters kept by the resolved Run step'
        Assert-QuietWorkflowEqual @($plan.Steps[1].Parameters).Count 0 'parameters of an Exec step'
        $calls = @{ Count = 0 }
        $runtime = New-QuietWorkflowRuntime -Quiet { $calls.Count++; [pscustomobject]@{ Outcome = 'Success'; Completeness = @{ Source = $true; Analysis = $true }; Error = @() } }.GetNewClosure()
        $logs = [IO.Path]::Combine($RootDirectory, 'plan-logs-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $common = @{ Runtime = $runtime; WorkingDirectory = $RootDirectory; ScriptRoot = $definition['ScriptRoot']; LogDirectory = $logs }
        $step = { param($keyword, $target, $parameters, $arguments) [pscustomobject]@{ Keyword = $keyword; Target = $target; Arguments = @($arguments); Parameters = @($parameters) } }
        $named = { param($name, $value) [pscustomobject]@{ Name = $name; HasValue = $true; Value = $value } }
        $handMade = { param($steps) [pscustomobject]@{ Task = 'hand'; Authorize = $null; Typed = $null; Steps = @($steps) } }
        $good = & $step 'Run' 'Do-Thing.ps1' @() @()
        $table = @(
            @{ Plan = $plan; Extra = @{}; Expected = 'WorkflowAuthorizationRequired: build needs Push' }
            @{ Plan = $plan; Extra = @{ Authorize = 'push'; Typed = '-n 1' }; Expected = 'WorkflowAuthorizationRequired: build needs Push' }
            @{ Plan = $plan; Extra = @{ Authorize = 'Merge', 'Tag'; Typed = '-n 1' }; Expected = 'WorkflowAuthorizationRequired: build needs Push' }
            @{ Plan = $plan; Extra = @{ Authorize = 'Push' }; Expected = 'WorkflowTypedMismatch: build runs once <-n 1> is typed in full.' }
            @{ Plan = $plan; Extra = @{ Authorize = 'Push'; Typed = '-n' }; Expected = 'WorkflowTypedMismatch: build runs once <-n 1> is typed in full.' }
            @{ Plan = $plan; Extra = @{ Authorize = 'Push'; Typed = '-N 1' }; Expected = 'WorkflowTypedMismatch: build runs once <-n 1> is typed in full.' }
            @{ Plan = $plan; Extra = @{ Authorize = 'Push'; Typed = '-n 1 ' }; Expected = 'WorkflowTypedMismatch: build runs once <-n 1> is typed in full.' }
            @{ Plan = (& $handMade @()); Extra = @{}; Expected = 'WorkflowPlanEmpty: hand' }
            @{ Plan = (& $handMade @($good, (& $step 'Run' 'Absent.ps1' @() @()))); Extra = @{}; Expected = 'WorkflowScriptMissing: Absent.ps1' }
            @{ Plan = (& $handMade @($good, (& $step 'Run' '../flow-scripts/Do-Thing.ps1' @() @()))); Extra = @{}; Expected = 'WorkflowScriptMissing: ../flow-scripts/Do-Thing.ps1' }
            @{ Plan = (& $handMade @($good, (& $step 'Run' 'Do-Thing.txt' @() @()))); Extra = @{}; Expected = 'WorkflowScriptMissing: Do-Thing.txt' }
            @{ Plan = (& $handMade @($good)); Extra = @{ ScriptRoot = '' }; Expected = 'WorkflowScriptRootMissing: Do-Thing.ps1' }
            @{ Plan = (& $handMade @($good)); Extra = @{ WorkingDirectory = [IO.Path]::Combine($RootDirectory, 'absent-directory') }; Expected = 'WorkflowWorkingDirectoryMissing: <' + [IO.Path]::Combine($RootDirectory, 'absent-directory') + '>' }
            @{ Plan = (& $handMade @($good, (& $step 'Run' 'Do-Thing.ps1' @((& $named 'Name' @('a', @('b')))) @()))); Extra = @{}; Expected = 'WorkflowStepArgumentUnsupported: Do-Thing.ps1 -Name is a Object[].' }
            @{ Plan = (& $handMade @($good, (& $step 'Run' 'Do-Thing.ps1' @((& $named 'Name' @('a', { 'b' }))) @()))); Extra = @{}; Expected = 'WorkflowStepArgumentUnsupported: Do-Thing.ps1 -Name is a Object[].' }
            @{ Plan = (& $handMade @($good, (& $step 'Run' 'Do-Thing.ps1' @((& $named 'Name' @{ a = 1 })) @()))); Extra = @{}; Expected = 'WorkflowStepArgumentUnsupported: Do-Thing.ps1 -Name is a Hashtable.' }
            @{ Plan = (& $handMade @($good, (& $step 'Run' 'Do-Thing.ps1' @((& $named $null { 'b' })) @()))); Extra = @{}; Expected = 'WorkflowStepArgumentUnsupported: Do-Thing.ps1 a value is a ScriptBlock.' }
            @{ Plan = (& $handMade @($good, (& $step 'Run' 'Do-Thing.ps1' @([pscustomobject]@{ Name = 'Fast; exit'; HasValue = $false; Value = $null }) @()))); Extra = @{}; Expected = 'WorkflowStepArgumentUnsupported: Do-Thing.ps1 takes no parameter named <Fast; exit>.' }
            @{ Plan = (& $handMade @($good, (& $step 'Run' 'Do-Thing.ps1' @((& $named 'Name:x' 'v')) @()))); Extra = @{}; Expected = 'WorkflowStepArgumentUnsupported: Do-Thing.ps1 takes no parameter named <Name:x>.' }
            @{ Plan = (& $handMade @($good, (& $step 'Exec' 'tool' @() @('a', @{ b = 1 })))); Extra = @{}; Expected = 'WorkflowStepArgumentUnsupported: tool takes an argument that is a Hashtable.' }
            @{ Plan = (& $handMade @($good, (& $step 'Show' 'V' @() @()))); Extra = @{}; Expected = 'WorkflowStepInvalid: Show' }
        )
        $row = 0
        foreach ($entry in $table) {
            $call = $common.Clone()
            foreach ($key in $entry.Extra.Keys) { $call[$key] = $entry.Extra[$key] }
            $refused = $null
            try { $null = Invoke-QuietWorkflowPlan -Plan $entry.Plan @call } catch { $refused = $_.Exception.Message }
            Assert-QuietWorkflowEqual $refused $entry.Expected "refusal of row $row"
            $row++
        }
        Assert-QuietWorkflowEqual $calls.Count 0 'steps started by a refused plan'
        if ([IO.Directory]::Exists($logs)) { throw 'A refused plan writes no log.' }
        $refused = $null
        try { $null = Invoke-QuietWorkflowPlan -Plan $plan -Runtime ([pscustomobject]@{ Bootstrap = $null }) -WorkingDirectory $RootDirectory -ScriptRoot $definition['ScriptRoot'] -Authorize Push -Typed '-n 1' } catch { $refused = $_.Exception.Message }
        if ($refused -cnotlike 'WorkflowRuntimeInvalid: *') { throw ('A plan needs a runtime that carries quiet, got ' + $refused) }

        # A preview needs no authorization, starts nothing, writes nothing, and shows each call in full.
        $preview = Invoke-QuietWorkflowPlan -Plan $plan @common -WhatIf
        Assert-QuietWorkflowEqual ($preview.Task + '|' + $preview.State + '|' + $calls.Count + '|' + [IO.Directory]::Exists($logs)) 'build|Planned|0|False' 'preview'
        Assert-QuietWorkflowEqual @($preview.Steps | ForEach-Object { $_.Index.ToString() + ':' + $_.Keyword + ':' + $_.Target + ':' + $_.State }) @('1:Run:Do-Thing.ps1:Planned', '2:Exec:tool:Planned') 'previewed steps'
        $script = [IO.Path]::Combine([IO.Path]::GetFullPath($definition['ScriptRoot']), 'Do-Thing.ps1')
        # A Run step sets UTF-8 output, calls the script with literal values, and exits as the script did.
        $before = '[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding; & '
        $after = '; if (!$?) { if ($LASTEXITCODE) { exit $LASTEXITCODE }; exit 1 }; exit 0'
        Assert-QuietWorkflowEqual $preview.Steps[0].ArgumentList @('-NoProfile', '-Command', ($before.Substring(0, $before.Length - 2) + '$ConfirmPreference = ''None''; & ' + "'" + $script + "' -Name:'-n 1' -Fast" + $after)) 'arguments of the Run step of a task that a person authorizes'
        if ([IO.Path]::GetFileNameWithoutExtension($preview.Steps[0].FilePath) -cne 'pwsh') { throw ('A Run step starts pwsh: ' + $preview.Steps[0].FilePath) }
        Assert-QuietWorkflowEqual ($preview.Steps[1].FilePath + '|' + ($preview.Steps[1].ArgumentList -join '|')) 'tool|--flag|later' 'the Exec step'
        Assert-QuietWorkflowEqual @($preview.Steps | ForEach-Object { [IO.Path]::GetFileName($_.LogFile) }) @('01-Do-Thing.ps1.log', '02-tool.log') 'log file of each step'
        Assert-QuietWorkflowEqual $preview.LogDirectory ([IO.Path]::GetFullPath($logs)) 'log directory'
        # Every value is written as a literal that nothing can expand or run; a switch is its name.
        $curly = [string][char]0x2019
        $table = @(
            @{ Parameter = (& $named 'Name' 'two words'); Expected = "-Name:'two words'" }
            @{ Parameter = (& $named 'Name' '-Fast'); Expected = "-Name:'-Fast'" }
            @{ Parameter = (& $named 'Name' "it's"); Expected = "-Name:'it''s'" }
            @{ Parameter = (& $named 'Name' ('it' + $curly + 's')); Expected = "-Name:'it" + $curly + $curly + "s'" }
            @{ Parameter = (& $named 'Name' '$(exit 9) `n "q" ; exit 9'); Expected = '-Name:''$(exit 9) `n "q" ; exit 9''' }
            @{ Parameter = (& $named 'Name' @('only')); Expected = "-Name:@('only')" }
            @{ Parameter = (& $named 'Name' @('a', 'b c', 3)); Expected = "-Name:'a','b c',3" }
            @{ Parameter = (& $named 'Count' 3); Expected = '-Count:3' }
            @{ Parameter = (& $named 'Count' (-3)); Expected = '-Count:(-3)' }
            @{ Parameter = (& $named 'Ratio' 1.5); Expected = '-Ratio:1.5' }
            @{ Parameter = (& $named 'Ratio' ([double]::PositiveInfinity)); Expected = "-Ratio:'Infinity'" }
            @{ Parameter = (& $named 'Fast' $false); Expected = '-Fast:$false' }
            @{ Parameter = (& $named 'Fast' $true); Expected = '-Fast:$true' }
            @{ Parameter = [pscustomobject]@{ Name = 'Fast'; HasValue = $false; Value = $null }; Expected = '-Fast' }
            @{ Parameter = (& $named $null 'positional'); Expected = "'positional'" }
            @{ Parameter = (& $named $null '-dash'); Expected = "'-dash'" }
        )
        $values = & $handMade @(& $step 'Run' 'Do-Thing.ps1' @($table | ForEach-Object { $_.Parameter }) @())
        $preview = Invoke-QuietWorkflowPlan -Plan $values -Runtime $runtime -WorkingDirectory $RootDirectory -ScriptRoot $definition['ScriptRoot'] -WhatIf
        Assert-QuietWorkflowEqual $preview.Steps[0].ArgumentList[2] ($before + "'" + $script + "' " + (($table | ForEach-Object { $_.Expected }) -join ' ') + $after) 'script arguments'
        # The command that a step would run parses as one call of the script, whatever the values hold.
        $errors = $null
        $parsed = [Management.Automation.Language.Parser]::ParseInput($preview.Steps[0].ArgumentList[2], [ref]$null, [ref]$errors)
        Assert-QuietWorkflowEqual @($errors).Count 0 'parse errors of the command'
        $commands = @($parsed.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true))
        Assert-QuietWorkflowEqual $commands.Count 1 'commands in the command'
        Assert-QuietWorkflowEqual @($parsed.FindAll({ param($node) $node -is [Management.Automation.Language.SubExpressionAst] -or $node -is [Management.Automation.Language.ExpandableStringExpressionAst] }, $true)).Count 0 'expansions in the command'
        if ($null -ne $preview.Steps[0].LogFile -or $null -ne $preview.LogDirectory) { throw 'Without a log directory no log file is named.' }
        Assert-QuietWorkflowEqual $calls.Count 0 'steps started by previews'
    }

    $cases['the steps of a plan run in order through quiet, stop at the first failure and report what ran'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $step = { param($keyword, $target, $arguments) [pscustomobject]@{ Keyword = $keyword; Target = $target; Arguments = @($arguments); Parameters = @() } }
        $plan = [pscustomobject]@{ Task = 'three'; Authorize = 'Push'; Typed = 'go'; Steps = @((& $step 'Run' 'Do-Thing.ps1' @()), (& $step 'Exec' 'tool one' @('a b', 2)), (& $step 'Run' 'Plain.ps1' @())) }
        $script = { param($outcomes)
            $seen = [Collections.Generic.List[object]]::new()
            $double = {
                $all = @($args)
                $value = { param($name) $index = [array]::IndexOf($all, $name); if ($index -lt 0) { $null } else { $all[$index + 1] } }.GetNewClosure()
                $native = [pscustomobject]@{ Data = (& $value '-Data') }
                $number = $seen.Count + 1
                $seen.Add(@{ FilePath = (& $value '-FilePath'); ArgumentList = @(& $value '-ArgumentList'); WorkingDirectory = (& $value '-WorkingDirectory'); LogFile = (& $value '-LogFile'); LogDirectoryExisted = [IO.Directory]::Exists([IO.Path]::GetDirectoryName((& $value '-LogFile'))) })
                foreach ($line in 1..25) { & (& $value '-OnOutput') ([pscustomobject]@{ Stream = 'stdout'; Text = "step $number line $line`n" }) $native }
                $outcome = $outcomes[$number - 1]
                [pscustomobject]@{ Outcome = $(if ($outcome -ceq 'Incomplete') { 'Success' } else { $outcome }); Completeness = @{ Source = $outcome -cne 'Incomplete'; Analysis = $true }; Error = @() }
            }.GetNewClosure()
            @{ Seen = $seen; Runtime = (New-QuietWorkflowRuntime -Quiet $double) }
        }
        $run = {
            param($outcomes, [hashtable]$Extra = @{})
            $quiet = & $script $outcomes
            $logs = [IO.Path]::Combine($RootDirectory, 'run-logs-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            $events = [Collections.Generic.List[string]]::new()
            $lines = [Collections.Generic.List[string]]::new()
            $result = Invoke-QuietWorkflowPlan -Plan $plan -Runtime $quiet.Runtime -WorkingDirectory $RootDirectory -ScriptRoot $definition['ScriptRoot'] -LogDirectory $logs -Authorize Tag, Push -Typed go @Extra -OnStep { param($report) $events.Add($report.Index.ToString() + $report.State) }.GetNewClosure() -OnLine { param($stream, $text) $lines.Add($text) }.GetNewClosure()
            @{ Result = $result; Seen = $quiet.Seen; Events = $events.ToArray(); Lines = $lines; Logs = [IO.Path]::GetFullPath($logs) }
        }
        $states = { param($result) $result.State + '>' + (($result.Steps | ForEach-Object { $_.State }) -join ',') }

        $done = & $run @('Success', 'Success', 'Success')
        Assert-QuietWorkflowEqual (& $states $done.Result) 'Succeeded>Succeeded,Succeeded,Succeeded' 'every step succeeds'
        Assert-QuietWorkflowEqual $done.Events @('1Running', '1Succeeded', '2Running', '2Succeeded', '3Running', '3Succeeded') 'step events'
        Assert-QuietWorkflowEqual $done.Seen.Count 3 'processes started'
        $scripts = [IO.Path]::GetFullPath($definition['ScriptRoot'])
        Assert-QuietWorkflowEqual @($done.Seen[0].ArgumentList | Select-Object -First 2) @('-NoProfile', '-Command') 'first process'
        if (!$done.Seen[0].ArgumentList[2].Contains("& '" + [IO.Path]::Combine($scripts, 'Do-Thing.ps1') + "';")) { throw ('The first process calls the first script: ' + $done.Seen[0].ArgumentList[2]) }
        if ([IO.Path]::GetFileNameWithoutExtension($done.Seen[0].FilePath) -cne 'pwsh') { throw 'A Run step starts pwsh.' }
        Assert-QuietWorkflowEqual ($done.Seen[1].FilePath + '|' + ($done.Seen[1].ArgumentList -join '|')) 'tool one|a b|2' 'second process'
        if (!$done.Seen[2].ArgumentList[2].Contains("& '" + [IO.Path]::Combine($scripts, 'Plain.ps1') + "';")) { throw ('The third process calls the third script: ' + $done.Seen[2].ArgumentList[2]) }
        foreach ($seen in $done.Seen) {
            Assert-QuietWorkflowEqual $seen.WorkingDirectory $RootDirectory 'working directory of a step'
            if (!$seen.LogDirectoryExisted) { throw 'The log directory exists before a step writes to it.' }
        }
        Assert-QuietWorkflowEqual @($done.Seen | ForEach-Object { $_.LogFile }) @([IO.Path]::Combine($done.Logs, '01-Do-Thing.ps1.log'), [IO.Path]::Combine($done.Logs, '02-tool_one.log'), [IO.Path]::Combine($done.Logs, '03-Plain.ps1.log')) 'log files'
        Assert-QuietWorkflowEqual ($done.Result.Steps[1].TotalLines.ToString() + '|' + $done.Result.Steps[1].Tail.Count + '|' + $done.Result.Steps[1].Tail[0] + '|' + $done.Result.Steps[1].Tail[19] + '|' + $done.Result.Steps[1].Outcome) '25|20|step 2 line 6|step 2 line 25|Success' 'bounded tail of a step'
        Assert-QuietWorkflowEqual $done.Lines.Count 75 'lines heard live'
        Assert-QuietWorkflowEqual (& $run @('Success', 'Success', 'Success') @{ TailLines = 0 }).Result.Steps[0].Tail.Count 0 'no tail kept'

        # The first failure stops the plan: what follows did not run, and is not reported as anything else.
        foreach ($entry in @{ Outcomes = @('Success', 'Failed', 'Success'); Expected = 'Failed>Succeeded,Failed,NotRun'; Started = 2 }, @{ Outcomes = @('Failed', 'Success', 'Success'); Expected = 'Failed>Failed,NotRun,NotRun'; Started = 1 },
            @{ Outcomes = @('Success', 'Success', 'Failed'); Expected = 'Failed>Succeeded,Succeeded,Failed'; Started = 3 }, @{ Outcomes = @('Incomplete', 'Success', 'Success'); Expected = 'Failed>Failed,NotRun,NotRun'; Started = 1 },
            @{ Outcomes = @('Success', 'Cancelled', 'Success'); Expected = 'Failed>Succeeded,Failed,NotRun'; Started = 2 }) {
            $stopped = & $run $entry.Outcomes
            Assert-QuietWorkflowEqual (& $states $stopped.Result) $entry.Expected ('outcomes ' + ($entry.Outcomes -join ','))
            Assert-QuietWorkflowEqual $stopped.Seen.Count $entry.Started ('processes started for ' + ($entry.Outcomes -join ','))
            $notRun = @($stopped.Result.Steps | Where-Object { $_.State -ceq 'NotRun' })
            if (@($notRun | Where-Object { $null -ne $_.Outcome -or $_.TotalLines -or $_.Tail.Count }).Count) { throw 'A step that did not run reports no outcome and no output.' }
        }
        $stopped = & $run @('Success', 'Cancelled', 'Success')
        Assert-QuietWorkflowEqual $stopped.Result.Steps[1].Outcome 'Cancelled' 'outcome of the failed step'
        Assert-QuietWorkflowEqual $stopped.Events @('1Running', '1Succeeded', '2Running', '2Failed') 'events of a stopped plan'
    }

    $cases['a Run step reaches its script in a fresh process with every value intact, and its output is logged'] = {
        $runtime = New-QuietWorkflowRuntime
        $scripts = [IO.Path]::Combine($RootDirectory, 'real-scripts-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $logs = [IO.Path]::Combine($scripts, 'logs')
        [void][IO.Directory]::CreateDirectory($scripts)
        $lines = @(
            '[CmdletBinding(SupportsShouldProcess)]'
            'param([string]$Name, [string]$Note, [int]$Count, [switch]$Fast, [switch]$Slow, [string[]]$List)'
            'if (!$PSCmdlet.ShouldProcess(''echo'', ''Write the parameters'')) { return }'
            '''NAME='' + $Name; ''NOTE='' + $Note; ''COUNT='' + ($Count + 1); ''FAST='' + $Fast.IsPresent; ''SLOW='' + $Slow.IsPresent; ''LIST='' + @($List).Count + '':'' + ($List -join ''|'')'
            '''PID='' + $PID; ''CWD='' + (Get-Location).ProviderPath'
            'if ($Name -ceq ''fail'') { exit 3 }'
            'if ($Name -ceq ''throw'') { throw ''EchoStopped'' }'
            'if ($Name -ceq ''inner'') { & ([Environment]::ProcessPath) -NoProfile -Command ''exit 5''; ''INNER='' + $LASTEXITCODE }'
        )
        [IO.File]::WriteAllText([IO.Path]::Combine($scripts, 'Echo-Values.ps1'), ($lines -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
        $named = { param($name, $value) [pscustomobject]@{ Name = $name; HasValue = $true; Value = $value } }
        $step = { param($parameters) [pscustomobject]@{ Keyword = 'Run'; Target = 'Echo-Values.ps1'; Arguments = @(); Parameters = @($parameters) } }
        $switch = [pscustomobject]@{ Name = 'Fast'; HasValue = $false; Value = $null }
        foreach ($entry in @{ Name = 'two words'; Note = '-Fast' }, @{ Name = 'it''s "quoted"'; Note = 'a:b;c|d&e' }, @{ Name = '$env:PATH `tick'; Note = '-Note:x' }, @{ Name = 'caf' + [char]0xE9 + ' ' + [char]0x65E5; Note = '--' }, @{ Name = '@splat (paren) {brace}'; Note = 'trailing\' }) {
            $plan = [pscustomobject]@{ Task = 'echo'; Authorize = $null; Typed = $null; Steps = @(& $step @((& $named 'Name' $entry.Name), (& $named 'Note' $entry.Note), (& $named 'Count' 41), $switch, (& $named 'Slow' $false), (& $named 'List' @($entry.Note, 'b c', $entry.Name)))) }
            $result = Invoke-QuietWorkflowPlan -Plan $plan -Runtime $runtime -WorkingDirectory $scripts -ScriptRoot $scripts -LogDirectory $logs
            if ($result.State -cne 'Succeeded') { throw ('The step failed for <{0}>: {1} {2} {3}' -f $entry.Name, $result.Steps[0].Outcome, ($result.Steps[0].ErrorCodes -join ','), ($result.Steps[0].Tail -join ' / ')) }
            $tail = $result.Steps[0].Tail
            Assert-QuietWorkflowEqual @($tail | Select-Object -First 6) @(('NAME=' + $entry.Name), ('NOTE=' + $entry.Note), 'COUNT=42', 'FAST=True', 'SLOW=False', ('LIST=3:' + $entry.Note + '|b c|' + $entry.Name)) ('values received for <' + $entry.Name + '>')
            $child = @($tail | Where-Object { $_ -clike 'PID=*' })[0].Substring(4)
            if ($child -ceq [string]$PID) { throw 'A step runs in a process of its own.' }
            $where = @($tail | Where-Object { $_ -clike 'CWD=*' })[0].Substring(4)
            if (![string]::Equals([IO.Path]::GetFullPath($where), [IO.Path]::GetFullPath($scripts), $(if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }))) { throw ('A step runs in the working directory: ' + $where) }
            $logged = [IO.File]::ReadAllText($result.Steps[0].LogFile)
            if (!$logged.Contains('COUNT=42')) { throw 'The log of a step holds what it wrote.' }
        }
        # A script that exits with a failure stops the plan; the step after it does not start.
        $plan = [pscustomobject]@{ Task = 'echo'; Authorize = $null; Typed = $null; Steps = @((& $step @((& $named 'Name' 'fail'))), (& $step @((& $named 'Name' 'after')))) }
        $result = Invoke-QuietWorkflowPlan -Plan $plan -Runtime $runtime -WorkingDirectory $scripts -ScriptRoot $scripts -LogDirectory $logs
        Assert-QuietWorkflowEqual ($result.State + '>' + (($result.Steps | ForEach-Object { $_.State }) -join ',')) 'Failed>Failed,NotRun' 'a failing script'
        if (@($result.Steps[0].Tail | Where-Object { $_ -ceq 'NAME=fail' }).Count -ne 1) { throw 'The failing step still reports what it wrote.' }
        if ([IO.File]::Exists($result.Steps[1].LogFile)) { throw 'A step that did not run has no log.' }
        # A script that stops on an error fails its step; one that survives a failing command of its own does not.
        $plan = [pscustomobject]@{ Task = 'echo'; Authorize = $null; Typed = $null; Steps = @((& $step @((& $named 'Name' 'inner'))), (& $step @((& $named 'Name' 'throw'))), (& $step @((& $named 'Name' 'after')))) }
        $result = Invoke-QuietWorkflowPlan -Plan $plan -Runtime $runtime -WorkingDirectory $scripts -ScriptRoot $scripts -LogDirectory $logs
        Assert-QuietWorkflowEqual ($result.State + '>' + (($result.Steps | ForEach-Object { $_.State }) -join ',')) 'Failed>Succeeded,Failed,NotRun' 'an inner failure, then a script that stops'
        if (@($result.Steps[0].Tail | Where-Object { $_ -ceq 'INNER=5' }).Count -ne 1) { throw 'The surviving script saw the failure of its own command.' }
        # The script's own preview: a step given -WhatIf changes nothing and says so.
        $plan = [pscustomobject]@{ Task = 'echo'; Authorize = $null; Typed = $null; Steps = @(& $step @((& $named 'Name' 'quiet'), [pscustomobject]@{ Name = 'WhatIf'; HasValue = $false; Value = $null })) }
        $result = Invoke-QuietWorkflowPlan -Plan $plan -Runtime $runtime -WorkingDirectory $scripts -ScriptRoot $scripts
        Assert-QuietWorkflowEqual $result.State 'Succeeded' 'a script run with its own -WhatIf'
        if (@($result.Steps[0].Tail | Where-Object { $_ -clike 'NAME=*' }).Count) { throw 'A script previewed with -WhatIf wrote its values.' }
        # A script that asks for a confirmation does not ask again for a step that a person authorized or typed;
        # any other step keeps the preference of a fresh process.
        $lines = @(
            '[CmdletBinding(SupportsShouldProcess, ConfirmImpact=''High'')]'
            'param([switch]$Act)'
            '$ErrorActionPreference = ''Stop'''
            '''PREFERENCE='' + $ConfirmPreference'
            'if ($Act -and $PSCmdlet.ShouldProcess(''target'', ''Act'')) { ''ACTED'' }'
        )
        [IO.File]::WriteAllText([IO.Path]::Combine($scripts, 'Act-High.ps1'), ($lines -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
        $act = [pscustomobject]@{ Name = 'Act'; HasValue = $false; Value = $null }
        foreach ($entry in @{ Authorize = 'Merge'; Typed = $null; Given = @($act); Expected = @('PREFERENCE=None', 'ACTED') }, @{ Authorize = $null; Typed = '42'; Given = @($act); Expected = @('PREFERENCE=None', 'ACTED') }, @{ Authorize = $null; Typed = $null; Given = @(); Expected = @('PREFERENCE=High') }) {
            $plan = [pscustomobject]@{ Task = 'act'; Authorize = $entry.Authorize; Typed = $entry.Typed; Steps = @([pscustomobject]@{ Keyword = 'Run'; Target = 'Act-High.ps1'; Arguments = @(); Parameters = $entry.Given }) }
            $result = Invoke-QuietWorkflowPlan -Plan $plan -Runtime $runtime -WorkingDirectory $scripts -ScriptRoot $scripts -Authorize Merge -Typed 42
            Assert-QuietWorkflowEqual ($result.State + '>' + ($result.Steps[0].Tail -join ',')) ('Succeeded>' + ($entry.Expected -join ',')) ('confirmation of a step authorized by <' + $entry.Authorize + '> and typed <' + $entry.Typed + '>')
        }
    }

    $cases['an answer is judged by the engine, whatever the console: default, choice, refusal, and a console that cannot ask'] = {
        $ask = {
            param($request, $answers, [int]$Attempts = 1)
            $console = New-QuietWorkflowScriptedConsole -Answer $answers
            $refused = $null
            $answer = $null
            try { $answer = Read-QuietWorkflowAnswer -Console $console -Request (New-QuietWorkflowRequest @request) -Attempts $Attempts } catch { $refused = $_.Exception.Message }
            @{ Answer = $answer; Refused = $refused; Console = $console }
        }
        $select = @{ Kind = 'Select'; Name = 'Pick'; Choice = @('alpha', 'Beta', 'gamma') }
        $many = @{ Kind = 'SelectMany'; Name = 'Picks'; Choice = @('alpha', 'Beta', 'gamma') }
        $text = @{ Kind = 'Text'; Name = 'Word' }
        $confirm = @{ Kind = 'Confirm'; Name = 'Sure' }
        $table = @(
            @{ Request = $select; Answer = 'gamma'; Expected = 'True:gamma' }
            @{ Request = $select; Answer = 'beta'; Expected = 'True:Beta' }
            @{ Request = $select + @{ Default = 'alpha' }; Answer = $null; Expected = 'True:alpha' }
            @{ Request = $select + @{ Default = 'alpha' }; Answer = ''; Expected = 'True:alpha' }
            @{ Request = $select + @{ Optional = $true }; Answer = $null; Expected = 'False:' }
            @{ Request = $select; Answer = $null; Refused = 'WorkflowAnswerInvalid: Pick: an answer is needed.' }
            @{ Request = $select; Answer = 'delta'; Refused = 'WorkflowAnswerInvalid: Pick: <delta> is not one of the choices.' }
            @{ Request = $select; Answer = @('alpha', 'gamma'); Refused = 'WorkflowAnswerInvalid: Pick: one choice is expected.' }
            @{ Request = $many; Answer = @('gamma', 'ALPHA', 'gamma'); Expected = 'True:gamma|alpha' }
            @{ Request = $many; Answer = 'Beta'; Expected = 'True:Beta' }
            @{ Request = $many + @{ Default = @('Beta', 'gamma') }; Answer = $null; Expected = 'True:Beta|gamma' }
            @{ Request = $many + @{ Optional = $true }; Answer = @(); Expected = 'False:' }
            @{ Request = $many; Answer = @('alpha', 'nope'); Refused = 'WorkflowAnswerInvalid: Picks: <nope> is not one of the choices.' }
            @{ Request = $text; Answer = ' kept as typed '; Expected = 'True: kept as typed ' }
            @{ Request = $text + @{ Default = 'fallback' }; Answer = ''; Expected = 'True:fallback' }
            @{ Request = $text + @{ Optional = $true }; Answer = ''; Expected = 'False:' }
            @{ Request = $text; Answer = ''; Refused = 'WorkflowAnswerInvalid: Word: an answer is needed.' }
            @{ Request = $text; Answer = @('two', 'texts'); Refused = 'WorkflowAnswerInvalid: Word: one text is expected.' }
            @{ Request = $confirm; Answer = $true; Expected = 'True:True' }
            @{ Request = $confirm; Answer = $false; Expected = 'True:False' }
            @{ Request = $confirm; Answer = 'YES'; Expected = 'True:True' }
            @{ Request = $confirm; Answer = 'n'; Expected = 'True:False' }
            @{ Request = $confirm; Answer = $null; Expected = 'True:False' }
            @{ Request = $confirm + @{ Default = $true }; Answer = ''; Expected = 'True:True' }
            @{ Request = $confirm; Answer = 'maybe'; Refused = 'WorkflowAnswerInvalid: Sure: answer yes or no.' }
        )
        $row = 0
        foreach ($entry in $table) {
            $got = & $ask $entry.Request @(, $entry.Answer)
            if ($entry.ContainsKey('Refused')) { Assert-QuietWorkflowEqual $got.Refused $entry.Refused "refusal of row $row" }
            else {
                if ($got.Refused) { throw "Row $row was refused: $($got.Refused)" }
                Assert-QuietWorkflowEqual ([string]$got.Answer.Given + ':' + (@($got.Answer.Value) -join '|')) $entry.Expected "answer of row $row"
                Assert-QuietWorkflowEqual $got.Answer.Name $entry.Request.Name "name of row $row"
            }
            $row++
        }
        # An answer that is not accepted is explained and asked again; the attempts are counted.
        $got = & $ask $select @('nope', 'still', 'gamma') 3
        Assert-QuietWorkflowEqual ($got.Answer.Value + '|' + $got.Console.State.Requests.Count) 'gamma|3' 'accepted at the third attempt'
        Assert-QuietWorkflowEqual @($got.Console.State.Notes) @('not accepted: <nope> is not one of the choices.', 'not accepted: <still> is not one of the choices.') 'why an answer was not accepted'
        $got = & $ask $select @('nope', 'still', 'gamma') 2
        Assert-QuietWorkflowEqual ($got.Refused + '|' + $got.Console.State.Requests.Count) 'WorkflowAnswerInvalid: Pick: <still> is not one of the choices.|2' 'refused after the last attempt'
        $got = & $ask $select @()
        Assert-QuietWorkflowEqual $got.Refused 'WorkflowConsoleAnswerMissing: Select Pick' 'a scripted console without an answer left'
        # What a request holds: its title falls back to its name, and a choice needs choices.
        $request = New-QuietWorkflowRequest -Kind Text -Name Word
        Assert-QuietWorkflowEqual ($request.Title + '|' + $request.Choices.Count + '|' + $request.Optional + '|' + ($null -eq $request.Example) + '|' + ($null -eq $request.Default)) 'Word|0|False|True|True' 'a bare request'
        foreach ($kind in 'Select', 'SelectMany') {
            $refused = $null
            try { $null = New-QuietWorkflowRequest -Kind $kind -Name Empty } catch { $refused = $_.Exception.Message }
            Assert-QuietWorkflowEqual $refused 'WorkflowRequestInvalid: Empty has no choice.' "$kind without a choice"
        }
        # A console that cannot ask is never asked, and shows what it is given only when it has a Note block.
        $shown = [Collections.Generic.List[string]]::new()
        $plain = New-QuietWorkflowPlainConsole -Note { param($line) $shown.Add($line) }.GetNewClosure()
        Assert-QuietWorkflowEqual ($plain.Name + '|' + $plain.Interactive) 'Plain|False' 'the plain console'
        foreach ($request in $select, $many, $text, $confirm) {
            $refused = $null
            try { $null = Read-QuietWorkflowAnswer -Console $plain -Request (New-QuietWorkflowRequest @request) } catch { $refused = $_.Exception.Message }
            Assert-QuietWorkflowEqual $refused ('WorkflowConsoleNotInteractive: {0} {1}' -f $request.Kind, $request.Name) 'a console that cannot ask'
        }
        Write-QuietWorkflowNote -Console $plain -Line 'one', '', 'three'
        Assert-QuietWorkflowEqual @($shown) @('one', '', 'three') 'lines shown'
        Write-QuietWorkflowNote -Console (New-QuietWorkflowPlainConsole) -Line 'dropped'
        # What is not a console is refused by name.
        $block = { 'x' }
        foreach ($entry in @(
                @{ Expected = 'WorkflowConsoleInvalid: no console.'; Console = $null }
                @{ Expected = 'WorkflowConsoleInvalid: the console has no member Name.'; Console = [pscustomobject]@{ Interactive = $true } }
                @{ Expected = 'WorkflowConsoleInvalid: the console has no member State.'; Console = [pscustomobject]@{ Name = 'n'; Interactive = $true; Select = $block; SelectMany = $block; Text = $block; Confirm = $block; Note = $null } }
                @{ Expected = 'WorkflowConsoleInvalid: Interactive is not true or false.'; Console = [pscustomobject]@{ Name = 'n'; Interactive = 'yes'; Select = $block; SelectMany = $block; Text = $block; Confirm = $block; Note = $null; State = @{} } }
                @{ Expected = 'WorkflowConsoleInvalid: Text is not a block.'; Console = [pscustomobject]@{ Name = 'n'; Interactive = $true; Select = $block; SelectMany = $block; Text = 'x'; Confirm = $block; Note = $null; State = @{} } }
                @{ Expected = 'WorkflowConsoleInvalid: an interactive console needs Confirm.'; Console = [pscustomobject]@{ Name = 'n'; Interactive = $true; Select = $block; SelectMany = $block; Text = $block; Confirm = $null; Note = $null; State = @{} } }
            )) {
            $refused = $null
            try { $null = Read-QuietWorkflowAnswer -Console $entry.Console -Request (New-QuietWorkflowRequest @text) } catch { $refused = $_.Exception.Message }
            if ($null -eq $entry.Console) { if ($refused -cnotlike '*Console*') { throw ('No console is refused, got ' + $refused) } }
            else { Assert-QuietWorkflowEqual $refused $entry.Expected 'what is not a console' }
        }
        $refused = $null
        try { $null = New-QuietWorkflowConsole -Name Mine -Interactive -Select $block -Text $block -Confirm $block } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowConsoleInvalid: an interactive console needs SelectMany.' 'an interactive console that lacks a block'
        $own = New-QuietWorkflowConsole -Name Mine -Interactive -Select { 'gamma' } -SelectMany { 'alpha' } -Text { 'typed' } -Confirm { $true } -State @{ Mark = 1 }
        Assert-QuietWorkflowEqual (Read-QuietWorkflowAnswer -Console $own -Request (New-QuietWorkflowRequest @select)).Value 'gamma' 'a console of one''s own'
        Assert-QuietWorkflowEqual $own.State['Mark'] 1 'the state of a console of one''s own'
    }

    $cases['the host console turns typed lines into answers: a number or a name, several of them, an empty line for the default'] = {
        $session = {
            param([string[]]$Typed)
            $state = @{ Typed = [Collections.Generic.Queue[string]]::new(); Shown = [Collections.Generic.List[string]]::new() }
            foreach ($line in @($Typed)) { $state.Typed.Enqueue($line) }
            $console = New-QuietWorkflowHostConsole -ReadLine { if ($state.Typed.Count) { $state.Typed.Dequeue() } else { $null } }.GetNewClosure() -WriteLine { param($text) $state.Shown.Add([string]$text) }.GetNewClosure()
            @{ Console = $console; Shown = $state.Shown; Typed = $state.Typed }
        }
        $select = New-QuietWorkflowRequest -Kind Select -Name Pick -Title 'Pick one' -Choice 'a', 'b', 'c' -Default 'b' -Label @{ a = 'the first' }
        $run = & $session '3'
        Assert-QuietWorkflowEqual ($run.Console.Name + '|' + $run.Console.Interactive) 'Host|True' 'the host console'
        Assert-QuietWorkflowEqual (Read-QuietWorkflowAnswer -Console $run.Console -Request $select).Value 'c' 'a choice by its number'
        Assert-QuietWorkflowEqual @($run.Shown) @('Pick one', '   1 a  the first', '*  2 b', '   3 c', 'number or name; Enter takes b:') 'what a choice shows'
        foreach ($entry in @{ Typed = ''; Expected = 'b' }, @{ Typed = '  '; Expected = 'b' }, @{ Typed = 'C'; Expected = 'c' }, @{ Typed = ' a '; Expected = 'a' }, @{ Typed = '1'; Expected = 'a' }) {
            $run = & $session $entry.Typed
            Assert-QuietWorkflowEqual (Read-QuietWorkflowAnswer -Console $run.Console -Request $select).Value $entry.Expected ('typed <' + $entry.Typed + '>')
        }
        foreach ($wrong in '0', '4', '-1', '1.0', 'd') {
            $run = & $session $wrong, $wrong, $wrong, 'a'
            $refused = $null
            try { $null = Read-QuietWorkflowAnswer -Console $run.Console -Request $select } catch { $refused = $_.Exception.Message }
            Assert-QuietWorkflowEqual $refused ('WorkflowAnswerInvalid: Pick: <{0}> is not one of the choices.' -f $wrong) ('typed <' + $wrong + '> three times')
            Assert-QuietWorkflowEqual $run.Typed.Count 1 'lines left unread after three attempts'
            Assert-QuietWorkflowEqual @($run.Shown | Where-Object { $_ -clike 'not accepted: *' }).Count 3 'explanations shown'
        }
        $many = New-QuietWorkflowRequest -Kind SelectMany -Name Picks -Title 'Pick some' -Choice 'a', 'b', 'c' -Optional
        $run = & $session '3, 1 b,,3'
        Assert-QuietWorkflowEqual @((Read-QuietWorkflowAnswer -Console $run.Console -Request $many).Value) @('c', 'a', 'b') 'several choices, each once, in the order typed'
        Assert-QuietWorkflowEqual $run.Shown[-1] 'numbers or names, separated by spaces or commas; Enter skips:' 'how to give several choices'
        Assert-QuietWorkflowEqual (Read-QuietWorkflowAnswer -Console (& $session '').Console -Request $many).Given $false 'no choice among optional ones'
        $text = New-QuietWorkflowRequest -Kind Text -Name Word -Title 'A word' -Example 'like-this' -Default 'fallback'
        $run = & $session ' kept as typed '
        Assert-QuietWorkflowEqual (Read-QuietWorkflowAnswer -Console $run.Console -Request $text).Value ' kept as typed ' 'typed text'
        Assert-QuietWorkflowEqual @($run.Shown) @('A word; example: like-this; Enter takes fallback:') 'what a text request shows'
        Assert-QuietWorkflowEqual (Read-QuietWorkflowAnswer -Console (& $session '').Console -Request $text).Value 'fallback' 'an empty line takes the default'
        # A stream that has ended reads as no answer: a needed answer is then refused, never invented.
        $run = & $session @()
        $refused = $null
        try { $null = Read-QuietWorkflowAnswer -Console $run.Console -Request (New-QuietWorkflowRequest -Kind Text -Name Word) } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowAnswerInvalid: Word: an answer is needed.' 'an ended stream'
        $confirm = New-QuietWorkflowRequest -Kind Confirm -Name Sure -Title 'Sure?' -Default $false
        foreach ($entry in @{ Typed = 'y'; Expected = $true }, @{ Typed = ' Yes '; Expected = $true }, @{ Typed = 'N'; Expected = $false }, @{ Typed = ''; Expected = $false }) {
            $run = & $session $entry.Typed
            Assert-QuietWorkflowEqual (Read-QuietWorkflowAnswer -Console $run.Console -Request $confirm).Value $entry.Expected ('confirmation typed <' + $entry.Typed + '>')
            Assert-QuietWorkflowEqual @($run.Shown) @('Sure? [y/N]:') 'what a confirmation shows'
        }
        $run = & $session ''
        Assert-QuietWorkflowEqual (Read-QuietWorkflowAnswer -Console $run.Console -Request (New-QuietWorkflowRequest -Kind Confirm -Name Sure -Title 'Sure?' -Default $true)).Value $true 'a confirmation whose default is yes'
        Assert-QuietWorkflowEqual @($run.Shown) @('Sure? [Y/n]:') 'a default of yes is shown'
        $run = & $session 'true', 'ok', '1'
        $refused = $null
        try { $null = Read-QuietWorkflowAnswer -Console $run.Console -Request $confirm } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowAnswerInvalid: Sure: answer yes or no.' 'anything but yes or no'
        Write-QuietWorkflowNote -Console $run.Console -Line 'a note'
        Assert-QuietWorkflowEqual $run.Shown[-1] 'a note' 'a note goes to the host'
    }

    $cases['a task asks what it declares, in order, offers its defaults, and skips what the caller gave'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $text = @'
Flow Asking -Remote origin {
    Task t {
        param([Parameter(Mandatory)][string]$Target, [string]$Folder, [string[]]$List, [string]$Doc, [string]$Kind)
        Ask Kind -Choose { $Flow.Kinds } -Title 'Kind of thing'
        Ask Where -Choose { 'x', 'y' } -Default { $Route.Variant }
        Ask Target -Text 'Target name' -Example 'tgt' -Default { $Flow.Extra }
        Ask List -ChooseMany { $Fact.B }
        Ask Doc -File 'docs/*.md' -Optional
        In y {
            Ask Folder -Text 'Folder' -Default { "$($Flow.Remote)/$Target" }
            Exec mk $Folder
        }
        In x { Exec never }
        Exec tool $Kind $Target $List $Doc
    }
    Line l t
    Route -When { $true } -Line l -Set @{ Variant = 'y' }
}
'@
        $flow = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $text) @definition
        $fact = [pscustomobject]@{ A = $true; B = @('b1', 'b2', 'b3') }
        $route = Resolve-QuietWorkflowRoute -Flow $flow -Fact $fact
        $work = [IO.Path]::Combine($RootDirectory, 'asking-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($work, 'docs'))
        foreach ($name in 'b.md', 'a.md', 'c.txt') { [IO.File]::WriteAllText([IO.Path]::Combine($work, 'docs', $name), 'x') }
        $data = @{ Kinds = @('k1', 'k2'); Extra = 'tgt' }
        $common = @{ Flow = $flow; Task = 't'; Fact = $fact; Route = $route }
        $shape = { param($console) @($console.State.Requests | ForEach-Object { '{0}:{1}:{2}:{3}:{4}:{5}:{6}' -f $_.Kind, $_.Name, $_.Title, ($_.Choices -join ','), (@($_.Default) -join ','), $_.Example, $_.Optional }) }
        $steps = { param($plan) @($plan.Steps | ForEach-Object { $_.Keyword + ' ' + $_.Target + ' [' + (($_.Arguments | ForEach-Object { [string]$_ }) -join '|') + ']' }) }

        # Nothing given: every declaration is asked, the variant's own once the variant is known.
        $console = New-QuietWorkflowScriptedConsole -Answer 'k2', $null, 'named', @('b3', 'b1'), 'docs/b.md', ''
        $asked = Request-QuietWorkflowTaskInput -Console $console @common -FlowData $data -WorkingDirectory $work
        Assert-QuietWorkflowEqual (& $shape $console) @(
            'Select:Kind:Kind of thing:k1,k2:::False'
            'Select:Where:Where:x,y:y::False'
            'Text:Target:Target name::tgt:tgt:False'
            'SelectMany:List:List:b1,b2,b3:::False'
            'Select:Doc:Doc:docs/a.md,docs/b.md:::True'
            'Text:Folder:Folder::origin/named::False'
        ) 'requests, in the order declared'
        Assert-QuietWorkflowEqual @($asked.Values.Keys) @('Target', 'Folder', 'List', 'Doc', 'Kind') 'parameters, in the order declared'
        Assert-QuietWorkflowEqual @($asked.Values.Values | ForEach-Object { @($_) -join '+' }) @('named', 'origin/named', 'b3+b1', 'docs/b.md', 'k2') 'values'
        Assert-QuietWorkflowEqual ($asked.Task + '|' + $asked.Variant + '|' + ($asked.Asked -join ',') + '|' + $asked.Missing.Count) 't|y|Kind,Where,Target,List,Doc,Folder|0' 'what was asked'
        $plan = Resolve-QuietWorkflowTask @common -FlowData $data -Parameter $asked.Values -Variant $asked.Variant
        Assert-QuietWorkflowEqual (& $steps $plan) @('Exec mk [origin/named]', 'Exec tool [k2|named|b3 b1|docs/b.md]') 'steps built on the answers'

        # What the caller gave is not asked; another variant has other declarations.
        $console = New-QuietWorkflowScriptedConsole -Answer 'b2', $null
        $asked = Request-QuietWorkflowTaskInput -Console $console @common -FlowData $data -WorkingDirectory $work -Parameter @{ target = 'given'; Kind = 'k1'; Folder = '' } -Variant x
        Assert-QuietWorkflowEqual ($asked.Asked -join ',') 'List,Doc' 'asked when the rest is given'
        Assert-QuietWorkflowEqual (@($asked.Values.Keys) -join ',') 'Target,List,Kind' 'an optional answer left empty gives no value'
        Assert-QuietWorkflowEqual ($asked.Variant + '|' + $asked.Values['Target'] + '|' + @($asked.Values['List']).Count) 'x|given|1' 'given values are kept'
        $console = New-QuietWorkflowScriptedConsole -Answer 'k1', 'x', '', 'b1', $null
        $asked = Request-QuietWorkflowTaskInput -Console $console @common -FlowData $data -WorkingDirectory $work
        Assert-QuietWorkflowEqual ($asked.Variant + '|' + ($asked.Asked -join ',') + '|' + $asked.Values['Target']) 'x|Kind,Where,Target,List,Doc|tgt' 'a variant chosen at the console drops the declarations of the other'

        # Nothing to offer: the value is typed. Several values typed as text become a list.
        $console = New-QuietWorkflowScriptedConsole -Answer 'typed-kind', 'y', 'named', 'p, q  r', 'other/file.md', 'here'
        $asked = Request-QuietWorkflowTaskInput -Console $console -Flow $flow -Task t -Route $route -Fact ([pscustomobject]@{ A = $true; B = $null }) -FlowData @{ Kinds = @(); Extra = '' } -WorkingDirectory $RootDirectory
        Assert-QuietWorkflowEqual (& $shape $console) @(
            'Text:Kind:Kind of thing::::False'
            'Select:Where:Where:x,y:y::False'
            'Text:Target:Target name:::tgt:False'
            'Text:List:List::::False'
            'Text:Doc:Doc:::docs/*.md:True'
            'Text:Folder:Folder::origin/named::False'
        ) 'requests when nothing can be offered'
        Assert-QuietWorkflowEqual @($asked.Values.Values | ForEach-Object { @($_) -join '+' }) @('named', 'here', 'p+q+r', 'other/file.md', 'typed-kind') 'typed values'
        # Without a working directory no file is looked up.
        $console = New-QuietWorkflowScriptedConsole -Answer 'k1', 'x', 'named', 'b1', $null
        $null = Request-QuietWorkflowTaskInput -Console $console @common -FlowData $data
        Assert-QuietWorkflowEqual (& $shape $console)[4] 'Text:Doc:Doc:::docs/*.md:True' 'a file asked without a working directory'

        # Refusals: a console that cannot ask, an answer outside the choices, a variant that does not exist.
        foreach ($entry in @(
                @{ Console = (New-QuietWorkflowPlainConsole); Expected = 'WorkflowConsoleNotInteractive: Select Kind' }
                @{ Console = (New-QuietWorkflowScriptedConsole -Answer 'k9', 'k9', 'k9'); Expected = 'WorkflowAnswerInvalid: Kind: <k9> is not one of the choices.' }
                @{ Console = (New-QuietWorkflowScriptedConsole -Answer 'k1'); Expected = 'WorkflowConsoleAnswerMissing: Select Where' }
                @{ Console = $null; Expected = 'WorkflowConsoleInvalid: no console.' }
            )) {
            $refused = $null
            try { $null = Request-QuietWorkflowTaskInput -Console $entry.Console @common -FlowData $data -WorkingDirectory $work } catch { $refused = $_.Exception.Message }
            if ($null -eq $entry.Console) { if (!$refused) { throw 'No console is refused.' } } else { Assert-QuietWorkflowEqual $refused $entry.Expected 'refusal while asking' }
        }
        foreach ($entry in @{ Arguments = @{ Task = 'nope' }; Expected = 'WorkflowTaskUnknown: nope' }, @{ Arguments = @{ Task = 't'; Parameter = @{ Nope = 1 } }; Expected = 'WorkflowParameterUnknown: t has no parameter Nope' },
            @{ Arguments = @{ Task = 't'; Variant = 'z' }; Expected = 'WorkflowVariantUnknown: z' }) {
            $console = New-QuietWorkflowScriptedConsole -Answer 'k1', 'x', 'named', 'b1', $null
            $refused = $null
            $arguments = $entry.Arguments
            try { $null = Request-QuietWorkflowTaskInput -Console $console -Flow $flow -Fact $fact -Route $route -FlowData $data @arguments } catch { $refused = $_.Exception.Message }
            Assert-QuietWorkflowEqual $refused $entry.Expected 'refusal before asking'
            Assert-QuietWorkflowEqual $console.State.Requests.Count 0 'requests made before a refusal'
        }
        # A task that declares nothing asks nothing.
        $plain = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text (Get-QuietWorkflowTestDescription)) @definition
        $console = New-QuietWorkflowScriptedConsole
        $asked = Request-QuietWorkflowTaskInput -Console $console -Flow $plain -Task clean -Fact $fact -Route (Resolve-QuietWorkflowRoute -Flow $plain -Fact $fact)
        Assert-QuietWorkflowEqual ($asked.Asked.Count.ToString() + '|' + $asked.Values.Count + '|' + $console.State.Requests.Count + '|' + ($null -eq $asked.Variant)) '0|0|0|True' 'a task without declarations'
    }

    $cases['a missing authorization is asked at the console once the plan is checked, and a refusal starts nothing'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $step = { param($keyword, $target, $arguments) [pscustomobject]@{ Keyword = $keyword; Target = $target; Arguments = @($arguments); Parameters = @() } }
        $steps = @((& $step 'Run' 'Do-Thing.ps1' @()), (& $step 'Exec' 'tool' @('a b', 2)))
        $typed = [pscustomobject]@{ Task = 'two'; Authorize = 'Push'; Typed = 'go 7'; Steps = $steps }
        $simple = [pscustomobject]@{ Task = 'two'; Authorize = 'Push'; Typed = $null; Steps = $steps }
        $free = [pscustomobject]@{ Task = 'two'; Authorize = $null; Typed = $null; Steps = $steps }
        $run = {
            param($plan, $answers, [hashtable]$Extra = @{})
            $calls = @{ Count = 0 }
            $runtime = New-QuietWorkflowRuntime -Quiet { $calls.Count++; [pscustomobject]@{ Outcome = 'Success'; Completeness = @{ Source = $true; Analysis = $true }; Error = @() } }.GetNewClosure()
            $console = New-QuietWorkflowScriptedConsole -Answer $answers
            $events = [Collections.Generic.List[string]]::new()
            $refused = $null
            $result = $null
            try { $result = Invoke-QuietWorkflowPlan -Plan $plan -Runtime $runtime -WorkingDirectory $RootDirectory -ScriptRoot $definition['ScriptRoot'] -Console $console @Extra -OnStep { param($report) $events.Add($report.Index.ToString() + $report.State) }.GetNewClosure() }
            catch { $refused = $_.Exception.Message }
            @{ Result = $result; Refused = $refused; Console = $console; Started = $calls.Count; Events = $events.ToArray() }
        }
        $states = { param($got) if ($got.Refused) { $got.Refused } else { $got.Result.State + '>' + (($got.Result.Steps | ForEach-Object { $_.State }) -join ',') + '>' + $got.Started } }
        $asked = { param($got) @($got.Console.State.Requests | ForEach-Object { $_.Kind + ':' + $_.Name + ':' + $_.Title + ':' + $_.Optional + ':' + $_.Default }) }

        # A typed target: only the target, in full and with its case, authorizes.
        $got = & $run $typed @(, 'go 7')
        Assert-QuietWorkflowEqual (& $states $got) 'Succeeded>Succeeded,Succeeded>2' 'the target typed in full'
        Assert-QuietWorkflowEqual (& $asked $got) @('Text:Typed:Type go 7 in full to authorize Push:True:') 'the question of a typed target'
        Assert-QuietWorkflowEqual @($got.Console.State.Notes) @(('task two would run in ' + $RootDirectory + ':'), '  1 Do-Thing.ps1', '  2 tool a b 2') 'the steps are shown before the question'
        foreach ($answer in 'Go 7', 'go', 'go 7 ', 'yes') {
            $got = & $run $typed @(, $answer)
            Assert-QuietWorkflowEqual (& $states $got) 'Declined>Declined,Declined>0' ('typed <' + $answer + '>')
            Assert-QuietWorkflowEqual $got.Console.State.Notes[-1] ('declined: <{0}> is not <go 7>.' -f $answer) 'why it was declined'
            Assert-QuietWorkflowEqual $got.Events @('1Declined', '2Declined') 'events of a declined plan'
            Assert-QuietWorkflowEqual $got.Console.State.Requests.Count 1 'a wrong target is not asked again'
        }
        foreach ($answer in $null, '') { Assert-QuietWorkflowEqual (& $states (& $run $typed @(, $answer))) 'Declined>Declined,Declined>0' 'nothing typed' }
        # The action given by the caller does not replace the typing, and the typing given by the caller is not asked again.
        $got = & $run $typed @(, 'go 7') @{ Authorize = 'Push' }
        Assert-QuietWorkflowEqual ((& $states $got) + '|' + $got.Console.State.Requests.Count) 'Succeeded>Succeeded,Succeeded>2|1' 'action given, target asked'
        $got = & $run $typed @() @{ Authorize = 'Push'; Typed = 'go 7' }
        Assert-QuietWorkflowEqual ((& $states $got) + '|' + $got.Console.State.Requests.Count) 'Succeeded>Succeeded,Succeeded>2|0' 'everything given, nothing asked'

        # Yes or no: only yes authorizes, and no answer is no.
        $got = & $run $simple @(, $true)
        Assert-QuietWorkflowEqual (& $states $got) 'Succeeded>Succeeded,Succeeded>2' 'yes'
        Assert-QuietWorkflowEqual (& $asked $got) @('Confirm:Push:Authorize Push for task two?:False:False') 'the question of an action'
        foreach ($answer in $false, 'no', $null, '') { Assert-QuietWorkflowEqual (& $states (& $run $simple @(, $answer))) 'Declined>Declined,Declined>0' ('answered <' + $answer + '>') }
        Assert-QuietWorkflowEqual (& $states (& $run $simple @('maybe', 'perhaps', 'ok'))) 'WorkflowAnswerInvalid: Push: answer yes or no.' 'neither yes nor no'
        $got = & $run $simple @() @{ Authorize = 'Tag', 'Push' }
        Assert-QuietWorkflowEqual ((& $states $got) + '|' + $got.Console.State.Requests.Count) 'Succeeded>Succeeded,Succeeded>2|0' 'an action the caller gave is not asked'
        $got = & $run $free @()
        Assert-QuietWorkflowEqual ((& $states $got) + '|' + $got.Console.State.Requests.Count + '|' + $got.Console.State.Notes.Count) 'Succeeded>Succeeded,Succeeded>2|0|0' 'a plan that needs nothing'

        # The plan is checked first: a person is never asked to authorize what cannot run.
        $broken = [pscustomobject]@{ Task = 'two'; Authorize = 'Push'; Typed = $null; Steps = @($steps[0], (& $step 'Run' 'Absent.ps1' @())) }
        $got = & $run $broken @(, $true)
        Assert-QuietWorkflowEqual ((& $states $got) + '|' + $got.Console.State.Requests.Count + '|' + $got.Started) 'WorkflowScriptMissing: Absent.ps1|0|0' 'a plan that cannot run'
        # A preview asks nothing; a console that cannot ask changes nothing to the refusals.
        $got = & $run $typed @() @{ WhatIf = $true }
        Assert-QuietWorkflowEqual ((& $states $got) + '|' + $got.Console.State.Requests.Count) 'Planned>Planned,Planned>0|0' 'a preview'
        $runtime = New-QuietWorkflowRuntime -Quiet { throw 'a refused plan starts nothing' }
        foreach ($entry in @{ Plan = $simple; Extra = @{}; Expected = 'WorkflowAuthorizationRequired: two needs Push' }, @{ Plan = $typed; Extra = @{ Authorize = 'Push' }; Expected = 'WorkflowTypedMismatch: two runs once <go 7> is typed in full.' }) {
            foreach ($console in (New-QuietWorkflowPlainConsole), $null) {
                $refused = $null
                $extra = $entry.Extra
                try { $null = Invoke-QuietWorkflowPlan -Plan $entry.Plan -Runtime $runtime -WorkingDirectory $RootDirectory -ScriptRoot $definition['ScriptRoot'] -Console $console @extra } catch { $refused = $_.Exception.Message }
                Assert-QuietWorkflowEqual $refused $entry.Expected 'refusal without a person to ask'
            }
        }
    }

    $cases['a console with a Watch block surrounds the run of the steps, once, and hears every step and every line'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $step = { param($keyword, $target, $arguments) [pscustomobject]@{ Keyword = $keyword; Target = $target; Arguments = @($arguments); Parameters = @() } }
        $plan = [pscustomobject]@{ Task = 'two'; Authorize = $null; Typed = $null; Steps = @((& $step 'Run' 'Do-Thing.ps1' @()), (& $step 'Exec' 'tool' @('a'))) }
        $started = @{ Count = 0 }
        $quiet = {
            $all = @($args)
            $value = { param($name) $index = [array]::IndexOf($all, $name); if ($index -lt 0) { $null } else { $all[$index + 1] } }.GetNewClosure()
            $started.Count++
            foreach ($line in 1..3) { & (& $value '-OnOutput') ([pscustomobject]@{ Stream = 'stdout'; Text = "process $($started.Count) line $line`n" }) ([pscustomobject]@{ Data = (& $value '-Data') }) }
            [pscustomobject]@{ Outcome = $(if ($started.Count -eq 2 -and $started.ContainsKey('FailSecond')) { 'Failed' } else { 'Success' }); Completeness = @{ Source = $true; Analysis = $true }; Error = @() }
        }.GetNewClosure()
        $runtime = New-QuietWorkflowRuntime -Quiet $quiet
        $logs = [IO.Path]::Combine($RootDirectory, 'watch-logs-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $common = @{ Plan = $plan; Runtime = $runtime; WorkingDirectory = $RootDirectory; ScriptRoot = $definition['ScriptRoot'] }
        $block = { 'unused' }
        $seen = @{ Calls = 0; Context = $null; Steps = [Collections.Generic.List[string]]::new(); Lines = [Collections.Generic.List[string]]::new(); Before = 0; After = 0 }
        $watching = New-QuietWorkflowConsole -Name Watching -Watch {
            param($context, $console, $body)
            $seen.Calls++
            $seen.Context = $context
            $seen.Before = $started.Count
            $null = & $body { param($report) $seen.Steps.Add($report.Index.ToString() + $report.State) } { param($stream, $text) $seen.Lines.Add($stream + ':' + $text) }
            $seen.After = $started.Count
            'what a Watch block returns is not the result'
        }.GetNewClosure()
        $heard = @{ Steps = [Collections.Generic.List[string]]::new(); Lines = 0 }
        $result = Invoke-QuietWorkflowPlan @common -LogDirectory $logs -Console $watching -OnStep { param($report) $heard.Steps.Add($report.Index.ToString() + $report.State) }.GetNewClosure() -OnLine { param($stream, $text) $heard.Lines++ }.GetNewClosure()
        Assert-QuietWorkflowEqual ($result.State + '>' + (($result.Steps | ForEach-Object { $_.State }) -join ',')) 'Succeeded>Succeeded,Succeeded' 'a watched run'
        Assert-QuietWorkflowEqual ($seen.Calls.ToString() + '|' + $seen.Before + '|' + $seen.After) '1|0|2' 'the steps run inside the Watch block, once'
        Assert-QuietWorkflowEqual ($seen.Context.Task + '|' + (($seen.Context.Steps | ForEach-Object { $_.Index.ToString() + $_.Target }) -join ',') + '|' + $seen.Context.LogDirectory) ('two|1Do-Thing.ps1,2tool|' + [IO.Path]::GetFullPath($logs)) 'what a Watch block is told'
        Assert-QuietWorkflowEqual @($seen.Steps) @('1Running', '1Succeeded', '2Running', '2Succeeded') 'steps heard by the Watch block'
        Assert-QuietWorkflowEqual @($seen.Lines) @(1..2 | ForEach-Object { $process = $_; 1..3 | ForEach-Object { "stdout:process $process line $_" } }) 'lines heard by the Watch block'
        Assert-QuietWorkflowEqual (($heard.Steps -join ',') + '|' + $heard.Lines) '1Running,1Succeeded,2Running,2Succeeded|6' 'the caller still hears every step and every line'
        Assert-QuietWorkflowEqual @($seen.Context.Steps | ForEach-Object { $_.State }) @('Succeeded', 'Succeeded') 'the Watch block holds the step reports of the run, not copies'
        # A failure inside a watched run is the same failure.
        $started.Count = 0
        $started['FailSecond'] = $true
        $seen.Steps.Clear()
        $result = Invoke-QuietWorkflowPlan @common -Console $watching
        Assert-QuietWorkflowEqual (($result.State + '>' + (($result.Steps | ForEach-Object { $_.State }) -join ',')) + '|' + ($seen.Steps -join ',')) 'Failed>Succeeded,Failed|1Running,1Succeeded,2Running,2Failed' 'a watched run that fails'
        $started.Remove('FailSecond')
        # A preview is not watched; a console without the member, or without the block, runs as before.
        $started.Count = 0
        $seen.Calls = 0
        $result = Invoke-QuietWorkflowPlan @common -Console $watching -WhatIf
        Assert-QuietWorkflowEqual ($result.State + '|' + $seen.Calls + '|' + $started.Count) 'Planned|0|0' 'a preview is not watched'
        foreach ($console in (New-QuietWorkflowPlainConsole), (New-QuietWorkflowScriptedConsole), [pscustomobject]@{ Name = 'Older'; Interactive = $false; Select = $null; SelectMany = $null; Text = $null; Confirm = $null; Note = $null; State = @{} }) {
            $started.Count = 0
            Assert-QuietWorkflowEqual ((Invoke-QuietWorkflowPlan @common -Console $console).State + '|' + $started.Count) 'Succeeded|2' ('a run on the console ' + $console.Name)
        }
        # A Watch block that does not run the steps, or runs them twice, is a broken console, not a result.
        foreach ($entry in @(
                @{ Watch = { param($context, $console, $body) }; Expected = 'WorkflowConsoleInvalid: Watch did not run the steps.'; Started = 0 }
                @{ Watch = { param($context, $console, $body) $null = & $body $null $null; $null = & $body $null $null }; Expected = 'WorkflowConsoleInvalid: Watch ran the steps twice.'; Started = 2 }
            )) {
            $started.Count = 0
            $refused = $null
            try { $null = Invoke-QuietWorkflowPlan @common -Console (New-QuietWorkflowConsole -Name Broken -Watch $entry.Watch) } catch { $refused = $_.Exception.Message }
            Assert-QuietWorkflowEqual ($refused + '|' + $started.Count) ($entry.Expected + '|' + $entry.Started) 'a broken Watch block'
        }
        $started.Count = 0
        $refused = $null
        try { $null = Invoke-QuietWorkflowPlan @common -Console ([pscustomobject]@{ Name = 'Odd'; Interactive = $true; Select = $block; SelectMany = $block; Text = $block; Confirm = $block; Note = $null; Watch = 'x'; State = @{} }) -Authorize Push } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual ($refused + '|' + $started.Count) 'WorkflowConsoleInvalid: Watch is not a block.|0' 'a plan on a console whose Watch member is not a block'
        $refused = $null
        try { $null = Read-QuietWorkflowAnswer -Console ([pscustomobject]@{ Name = 'Odd'; Interactive = $true; Select = $block; SelectMany = $block; Text = $block; Confirm = $block; Note = $null; Watch = 'x'; State = @{} }) -Request (New-QuietWorkflowRequest -Kind Text -Name Word) } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowConsoleInvalid: Watch is not a block.' 'a Watch member that is not a block'
    }

    $cases['the Spectre console answers from the keys a person presses and draws the steps while they run, on the assembly that Core ships'] = {
        $session = New-QuietWorkflowRuntime
        $assembly = $session.Bootstrap.ConsoleAssembly
        if (!$assembly -or ![IO.File]::Exists($assembly)) { throw 'The Core of the session ships no Spectre.Console assembly.' }
        $screen = New-QuietWorkflowTestAnsiConsole -AssemblyPath $assembly
        $console = New-QuietWorkflowSpectreConsole -Runtime $session -AnsiConsole $screen.Ansi -TailLines 2
        Assert-QuietWorkflowEqual ($console.Name + '|' + $console.Interactive + '|' + ($console.Watch -is [scriptblock])) 'Spectre|True|True' 'the Spectre console'
        $down = [ConsoleKey]::DownArrow
        $enter = [ConsoleKey]::Enter
        $space = [ConsoleKey]::Spacebar
        $answer = {
            param([hashtable]$Request, [object[]]$Pressed)
            & $screen.Press $Pressed
            $got = Read-QuietWorkflowAnswer -Console $console -Request (New-QuietWorkflowRequest @Request)
            if ($screen.Keys.Count) { throw ('Keys were left unread for ' + $Request.Name) }
            [string]$got.Given + ':' + (@($got.Value) -join '|')
        }
        $select = @{ Kind = 'Select'; Name = 'Pick'; Title = 'Pick [one]'; Choice = @('a', 'b', 'c'); Label = @{ a = 'the [first]' } }
        Assert-QuietWorkflowEqual (& $answer $select @($down, $down, $enter)) 'True:c' 'a choice reached with the arrow keys'
        Assert-QuietWorkflowEqual (& $answer $select @($enter)) 'True:a' 'the first choice'
        Assert-QuietWorkflowEqual (& $answer ($select + @{ Default = 'b' }) @($enter)) 'True:b' 'Enter on the default'
        Assert-QuietWorkflowEqual (& $answer ($select + @{ Default = 'b' }) @($down, $enter)) 'True:c' 'a move away from the default'
        Assert-QuietWorkflowEqual (& $answer ($select + @{ Optional = $true }) @($enter)) 'False:' 'Enter on an optional choice declines it'
        Assert-QuietWorkflowEqual (& $answer ($select + @{ Optional = $true; Default = 'c' }) @($enter)) 'True:c' 'an optional choice with a default'
        $many = @{ Kind = 'SelectMany'; Name = 'Picks'; Title = 'Pick some'; Choice = @('a', 'b', 'c') }
        Assert-QuietWorkflowEqual (& $answer $many @($space, $down, $down, $space, $enter)) 'True:a|c' 'several choices'
        Assert-QuietWorkflowEqual (& $answer ($many + @{ Default = @('b', 'c') }) @($enter)) 'True:b|c' 'the defaults of several choices'
        Assert-QuietWorkflowEqual (& $answer ($many + @{ Optional = $true }) @($enter)) 'False:' 'no choice among optional ones'
        $text = @{ Kind = 'Text'; Name = 'Word'; Title = 'A [word]'; Example = 'like-this' }
        Assert-QuietWorkflowEqual (& $answer $text @('it''s [typed] $now', $enter)) 'True:it''s [typed] $now' 'typed text, kept as typed'
        Assert-QuietWorkflowEqual (& $answer ($text + @{ Default = 'fallback' }) @($enter)) 'True:fallback' 'Enter takes the default of a text'
        Assert-QuietWorkflowEqual (& $answer ($text + @{ Optional = $true }) @($enter)) 'False:' 'Enter skips an optional text'
        $confirm = @{ Kind = 'Confirm'; Name = 'Sure'; Title = 'Sure?' }
        Assert-QuietWorkflowEqual (& $answer $confirm @('y', $enter)) 'True:True' 'yes'
        Assert-QuietWorkflowEqual (& $answer $confirm @('n', $enter)) 'True:False' 'no'
        Assert-QuietWorkflowEqual (& $answer $confirm @($enter)) 'True:False' 'Enter is no by default'
        Assert-QuietWorkflowEqual (& $answer ($confirm + @{ Default = $true }) @($enter)) 'True:True' 'Enter on a default of yes'
        # What is shown is text, never markup: brackets come out as they went in.
        Write-QuietWorkflowNote -Console $console -Line 'a [note] with [/] brackets'
        $drawn = $screen.Writer.ToString()
        foreach ($shown in 'Pick [one]', 'the [first]', 'A [word]', 'example: like-this', 'Enter takes fallback', 'Enter skips', 'Sure?', 'a [note] with [/] brackets') {
            if (!$drawn.Contains($shown)) { throw ('The console shows <' + $shown + '>.') }
        }
        # A required text left empty is the engine's refusal, explained on the console, then asked again.
        & $screen.Press @($enter, 'second', $enter)
        Assert-QuietWorkflowEqual (Read-QuietWorkflowAnswer -Console $console -Request (New-QuietWorkflowRequest -Kind Text -Name Word)).Value 'second' 'a needed text asked again'
        if (!$screen.Writer.ToString().Contains('not accepted: an answer is needed.')) { throw 'The refusal of an empty answer is shown.' }

        # The live panel: the steps and the last lines are drawn while the plan runs, and the result is the plan's.
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $step = { param($keyword, $target, $arguments) [pscustomobject]@{ Keyword = $keyword; Target = $target; Arguments = @($arguments); Parameters = @() } }
        $plan = [pscustomobject]@{ Task = 'panel'; Authorize = 'Push'; Typed = $null; Steps = @((& $step 'Run' 'Do-Thing.ps1' @()), (& $step 'Exec' 'tool [x]' @('arg one'))) }
        $frames = [Collections.Generic.List[int]]::new()
        $started = @{ Count = 0 }
        $quiet = {
            $all = @($args)
            $value = { param($name) $index = [array]::IndexOf($all, $name); if ($index -lt 0) { $null } else { $all[$index + 1] } }.GetNewClosure()
            $started.Count++
            foreach ($line in 1..5) {
                & (& $value '-OnOutput') ([pscustomobject]@{ Stream = 'stdout'; Text = "process $($started.Count) [line] $line$([char]27)[31m`n" }) ([pscustomobject]@{ Data = (& $value '-Data') })
                $frames.Add($screen.Writer.GetStringBuilder().Length)
                Start-Sleep -Milliseconds 60
            }
            [pscustomobject]@{ Outcome = 'Success'; Completeness = @{ Source = $true; Analysis = $true }; Error = @() }
        }.GetNewClosure()
        $before = $screen.Writer.GetStringBuilder().Length
        & $screen.Press @('y', $enter)
        $logs = [IO.Path]::Combine($RootDirectory, 'panel-logs-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $result = Invoke-QuietWorkflowPlan -Plan $plan -Runtime (New-QuietWorkflowRuntime -Quiet $quiet) -WorkingDirectory $RootDirectory -ScriptRoot $definition['ScriptRoot'] -LogDirectory $logs -Console $console
        Assert-QuietWorkflowEqual ($result.State + '>' + (($result.Steps | ForEach-Object { $_.State }) -join ',') + '>' + $started.Count) 'Succeeded>Succeeded,Succeeded>2' 'a plan authorized and run on the Spectre console'
        $panel = $screen.Writer.ToString().Substring($before)
        foreach ($shown in 'Authorize Push for task panel?', 'task panel', '1 Do-Thing.ps1', '2 tool [x] arg one', 'running', 'done', 'process 2 [line] 5', 'process 2 [line] 4', 'last lines; logs in') {
            if (!$panel.Contains($shown)) { throw ('The panel shows <' + $shown + '>.') }
        }
        if (@($frames | Select-Object -Unique).Count -lt 6) { throw ('The panel is drawn again while lines arrive: ' + ($frames -join ',')) }
        # The tail keeps the last two lines: after the last frame, the third line from the end is gone from it.
        $lastFrame = $panel.Substring($panel.LastIndexOf('process 2 [line] 4'))
        if ($lastFrame.Contains('process 2 [line] 3') -or $lastFrame.Contains('process 1 [line]')) { throw 'The tail of the panel is bounded.' }
        if ($panel.Contains([string][char]27 + '[31m' + [char]27) -or $panel -cmatch 'line\] \d\x1B\[31m') { throw 'A colour sequence written by a step does not reach the panel as it is.' }

        # What cannot be a Spectre console is refused by name.
        $refused = $null
        try { $null = New-QuietWorkflowSpectreConsole -Runtime $session -AnsiConsole 'not a console' } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowConsoleUnavailable: -AnsiConsole is not a Spectre console.' 'a console that is not Spectre''s'
        $settings = [Spectre.Console.AnsiConsoleSettings]::new()
        $settings.Interactive = [Spectre.Console.InteractionSupport]::No
        $settings.Out = [Spectre.Console.AnsiConsoleOutput]::new([IO.StringWriter]::new())
        $refused = $null
        try { $null = New-QuietWorkflowSpectreConsole -Runtime $session -AnsiConsole ([Spectre.Console.AnsiConsole]::Create($settings)) } catch { $refused = $_.Exception.Message }
        Assert-QuietWorkflowEqual $refused 'WorkflowConsoleUnavailable: this terminal takes no keys; take the Host or the Plain console.' 'a terminal that takes no keys'
    }

    $cases['a flow renders as a document: its tasks, a diagram of each line and its routes, the same text each time'] = {
        $definition = New-QuietWorkflowTestDefinition -RootDirectory $RootDirectory
        $flow = Import-QuietWorkflow -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text (Get-QuietWorkflowTestDescription)) @definition
        $expected = @(
            '# Demo flow'
            ''
            '## Tasks'
            ''
            '| Task | What it does | Runs when | Needs | Parameters | Steps |'
            '| --- | --- | --- | --- | --- | --- |'
            '| `build` | Build it. | `$Fact.A` | authorization `Push`; typing `$Name` in full; the main checkout | `-Name` (mandatory), `-Note` | `Run Do-Thing.ps1` in x<br>`Sh echo` in y<br>`Exec tool` |'
            '| `clean` |  | always |  |  | `Run Do-Thing.ps1` |'
            ''
            '## Lines'
            ''
            '### main'
            ''
            '```mermaid'
            'flowchart LR'
            '    build(["build<br>Push"])'
            '    clean["clean"]'
            '    build --> clean'
            '```'
            ''
            '### short'
            ''
            '```mermaid'
            'flowchart LR'
            '    clean["clean"]'
            '```'
            ''
            '## Routes'
            ''
            'The first route whose condition holds is taken.'
            ''
            '| Route | Line | Owner | Sets |'
            '| --- | --- | --- | --- |'
            '| first | `main` |  | `Mode = a` |'
            '| pick y | `short` |  | `Variant = y` |'
            '| route 3 |  | `Someone` |  |'
        )
        $lines = @(ConvertTo-QuietWorkflowDocument -Flow $flow)
        Assert-QuietWorkflowEqual $lines.Count $expected.Count 'number of lines'
        for ($index = 0; $index -lt $expected.Count; $index++) { Assert-QuietWorkflowEqual $lines[$index] $expected[$index] ('line ' + ($index + 1)) }
        Assert-QuietWorkflowEqual ((ConvertTo-QuietWorkflowDocument -Flow $flow) -join "`n") ($expected -join "`n") 'a second rendering'

        # A title and an introduction take the place of the default heading; the rest is the same.
        $titled = @(ConvertTo-QuietWorkflowDocument -Flow $flow -Title 'T' -Introduction 'one', '', 'two')
        Assert-QuietWorkflowEqual ($titled[0..5] -join '/') '# T//one//two/' 'title and introduction'
        Assert-QuietWorkflowEqual ($titled[6..($titled.Count - 1)] -join "`n") ($expected[2..($expected.Count - 1)] -join "`n") 'the body under an introduction'
        Assert-QuietWorkflowEqual (@(ConvertTo-QuietWorkflowDocument -Flow $flow -Introduction @())[1..2] -join '/') '/## Tasks' 'an empty introduction'

        # A cell is one line: a line break becomes a space, a pipe is escaped, a backquote cannot end the code.
        $oddText = @(
            'Set-StrictMode -Version Latest'
            'Flow Odd {'
            '    Task t -When { $Fact.A -and'
            '        ($Fact.B -ceq "a|`b") } -Help "one | two'
            'three" { Exec tool }'
            '    Line l t'
            '    Route -When { $true } -Line l -Set @{ Mode = ''''; Keep = ''k'', ''m''; Also = ''z'' }'
            '}'
        ) -join "`n"
        $odd = Import-QuietWorkflow @definition -Path (New-QuietWorkflowTestFile -RootDirectory $RootDirectory -Text $oddText)
        $oddLines = @(ConvertTo-QuietWorkflowDocument -Flow $odd)
        Assert-QuietWorkflowEqual $oddLines[0] '# Odd flow' 'the default title'
        Assert-QuietWorkflowEqual $oddLines[6] '| `t` | one \| two three | `$Fact.A -and ($Fact.B -ceq "a\|''b")` |  |  | `Exec tool` |' 'a task whose texts hold a pipe, a line break and a backquote'
        Assert-QuietWorkflowEqual $oddLines[($oddLines.Count - 1)] '| route 1 | `l` |  | `Also = z`, `Keep = k, m` |' 'a route: its values in name order, an empty one left out'
        Assert-QuietWorkflowEqual @($oddLines | Where-Object { $_ -cmatch '-->' }).Count 0 'a line of one task draws no arrow'
    }

    $cases
}
