#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Quietly.Workflow.Runtime.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Quietly.Workflow.State.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Quietly.Workflow.Console.psm1')) -DisableNameChecking -ErrorAction Stop

function New-QuietWorkflowSpectreConsole {
    <#
    .SYNOPSIS
    Builds the console drawn with Spectre.Console: menus moved with the arrow keys, and a live panel while steps run.
    .DESCRIPTION
    The module ships no copy of Spectre.Console and compiles nothing: the assembly is the one that the Core
    of the runtime object ships (Bootstrap.ConsoleAssembly), loaded once into the session. Without it the
    console is refused with WorkflowConsoleUnavailable, and the caller takes another one. So is a terminal
    that takes no keys, such as a redirected stream.
    The answers go back to the engine as any console returns them; it judges them the same way.
    .PARAMETER Runtime
    Runtime object whose Bootstrap.ConsoleAssembly names the assembly.
    .PARAMETER AssemblyPath
    Full path of Spectre.Console.dll, in place of the runtime's.
    .PARAMETER AnsiConsole
    Spectre console to draw on. Defaults to the one of the terminal.
    .PARAMETER TailLines
    Number of last lines that the live panel shows under the steps.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object]$Runtime,
        [string]$AssemblyPath,
        [AllowNull()][object]$AnsiConsole,
        [ValidateRange(0, 200)][int]$TailLines = 12
    )
    if (!$AssemblyPath -and $null -ne $Runtime) { $AssemblyPath = [string](Get-QuietWorkflowMember (Get-QuietWorkflowMember $Runtime 'Bootstrap') 'ConsoleAssembly') }
    if (!('Spectre.Console.AnsiConsole' -as [type])) {
        if (!$AssemblyPath) { throw 'WorkflowConsoleUnavailable: the runtime names no Spectre.Console assembly.' }
        if (![IO.File]::Exists($AssemblyPath)) { throw ('WorkflowConsoleUnavailable: <{0}> does not exist.' -f $AssemblyPath) }
        try { Add-Type -LiteralPath $AssemblyPath -ErrorAction Stop }
        catch { throw ('WorkflowConsoleUnavailable: <{0}> could not be loaded: {1}' -f $AssemblyPath, $_.Exception.Message) }
    }
    if ($null -eq $AnsiConsole) { $AnsiConsole = [Spectre.Console.AnsiConsole]::Console }
    if ($AnsiConsole -isnot [Spectre.Console.IAnsiConsole]) { throw 'WorkflowConsoleUnavailable: -AnsiConsole is not a Spectre console.' }
    # A redirected stream cannot be asked with keys: said here, by a code, before any question is drawn.
    if (!$AnsiConsole.Profile.Capabilities.Interactive) { throw 'WorkflowConsoleUnavailable: this terminal takes no keys; take the Host or the Plain console.' }

    # What a request adds to its title: an example, and what an empty answer does.
    $title = {
        param($request)
        $parts = [Collections.Generic.List[string]]::new()
        $parts.Add([string]$request.Title)
        if ($request.Example) { $parts.Add('example: ' + $request.Example) }
        if ($request.Kind -ceq 'Text') {
            if (!(Test-QuietWorkflowEmpty $request.Default)) { $parts.Add('Enter takes ' + (@($request.Default) -join ', ')) }
            elseif ($request.Optional) { $parts.Add('Enter skips') }
        }
        [Spectre.Console.Markup]::Escape($parts -join '; ')
    }
    $select = {
        param($request, $console)
        $prompt = [Spectre.Console.SelectionPrompt[string]]::new([StringComparer]::Ordinal)
        $prompt.Title = & $console.State.Title $request
        $labels = $request.Labels
        # An optional choice is declined on a line of its own, which answers nothing.
        $none = '(none)'
        $prompt.Converter = [Func[string, string]] {
            param($choice)
            $label = if ($labels.Contains($choice)) { '  ' + [string]$labels[$choice] } else { '' }
            [Spectre.Console.Markup]::Escape($choice + $label)
        }.GetNewClosure()
        foreach ($choice in $request.Choices) { $null = $prompt.AddChoice($choice) }
        if ($request.Optional) { $null = $prompt.AddChoice($none) }
        $prompt.SearchEnabled = $request.Choices.Count -gt 8
        $default = [string](@($request.Default | Where-Object { $null -ne $_ }) | Select-Object -First 1)
        if ($default -and $request.Choices -contains $default) { $prompt.DefaultValue = @($request.Choices | Where-Object { $_ -eq $default })[0] }
        elseif ($request.Optional) { $prompt.DefaultValue = $none }
        $chosen = $prompt.Show($console.State.Ansi)
        if ($request.Optional -and $chosen -ceq $none) { return $null }
        $chosen
    }
    $selectMany = {
        param($request, $console)
        $prompt = [Spectre.Console.MultiSelectionPrompt[string]]::new([StringComparer]::Ordinal)
        $prompt.Title = & $console.State.Title $request
        $prompt.Converter = [Func[string, string]] { param($choice) [Spectre.Console.Markup]::Escape($choice) }
        $defaults = @($request.Default | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
        foreach ($choice in $request.Choices) { $null = $prompt.AddChoice($choice) }
        foreach ($choice in @($request.Choices | Where-Object { $_ -in $defaults })) { $null = [Spectre.Console.MultiSelectionPromptExtensions]::Select($prompt, $choice) }
        # Nothing chosen is an answer when the request is optional; otherwise the engine explains and asks again.
        $prompt.Required = $false
        $prompt.Show($console.State.Ansi)
    }
    $text = {
        param($request, $console)
        $prompt = [Spectre.Console.TextPrompt[string]]::new((& $console.State.Title $request) + ':', $null)
        $prompt.AllowEmpty = $true
        $prompt.Show($console.State.Ansi)
    }
    $confirm = {
        param($request, $console)
        $prompt = [Spectre.Console.ConfirmationPrompt]::new((& $console.State.Title $request))
        $prompt.DefaultValue = [bool]$request.Default
        $prompt.Show($console.State.Ansi)
    }
    $note = { param($line, $console) [Spectre.Console.AnsiConsoleExtensions]::MarkupLine($console.State.Ansi, [Spectre.Console.Markup]::Escape([string]$line)) }
    $watch = {
        param($context, $console, $body)
        $view = @{
            Steps = @($context.Steps); Task = [string]$context.Task; LogDirectory = $context.LogDirectory
            Tail = [Collections.Generic.Queue[string]]::new(); TailLines = [int]$console.State.TailLines
            Started = @{}; Ended = @{}; Clock = [Diagnostics.Stopwatch]::StartNew(); LastDraw = [long]-1000; Display = $null
        }
        $render = {
            $glyphs = @{ Succeeded = 'done'; Failed = 'FAILED'; Running = 'running'; NotRun = ''; Declined = 'declined'; Planned = 'planned' }
            $steps = [Spectre.Console.Table]::new()
            foreach ($column in ('task ' + $view.Task), 'state', 'time') { $null = [Spectre.Console.TableExtensions]::AddColumn($steps, [Spectre.Console.Markup]::Escape($column), $null) }
            foreach ($step in $view.Steps) {
                $elapsed = ''
                if ($view.Started.ContainsKey($step.Index)) {
                    $until = if ($view.Ended.ContainsKey($step.Index)) { $view.Ended[$step.Index] } else { $view.Clock.Elapsed }
                    $elapsed = ($until - $view.Started[$step.Index]).ToString('hh\:mm\:ss', [cultureinfo]::InvariantCulture)
                }
                $name = ('{0} {1} {2}' -f $step.Index, $step.Target, (@($step.Arguments | ForEach-Object { [string]$_ }) -join ' ')).TrimEnd()
                $null = [Spectre.Console.TableExtensions]::AddRow($steps, [string[]]@([Spectre.Console.Markup]::Escape($name), [Spectre.Console.Markup]::Escape([string]$glyphs[[string]$step.State]), $elapsed))
            }
            if ($view.TailLines -le 0) { return $steps }
            $tail = [Spectre.Console.Table]::new()
            $heading = 'last lines' + $(if ($view.LogDirectory) { '; logs in ' + $view.LogDirectory } else { '' })
            $null = [Spectre.Console.TableExtensions]::AddColumn($tail, [Spectre.Console.Markup]::Escape($heading), $null)
            foreach ($line in @($view.Tail)) { $null = [Spectre.Console.TableExtensions]::AddRow($tail, [string[]]@([Spectre.Console.Markup]::Escape($line))) }
            [Spectre.Console.Rows]::new([Spectre.Console.Rendering.IRenderable[]]@($steps, $tail))
        }.GetNewClosure()
        $draw = {
            param([bool]$Now)
            if ($null -eq $view.Display) { return }
            # A flood of lines is drawn at most twenty times a second; a change of step is always drawn.
            if (!$Now -and ($view.Clock.ElapsedMilliseconds - $view.LastDraw) -lt 50) { return }
            $view.LastDraw = $view.Clock.ElapsedMilliseconds
            $view.Display.UpdateTarget((& $render))
            $view.Display.Refresh()
        }.GetNewClosure()
        $onStep = {
            param($step)
            if ($step.State -ceq 'Running') { $view.Started[$step.Index] = $view.Clock.Elapsed }
            elseif ($view.Started.ContainsKey($step.Index)) { $view.Ended[$step.Index] = $view.Clock.Elapsed }
            & $draw $true
        }.GetNewClosure()
        $onLine = {
            param($stream, $line)
            if ($view.TailLines -le 0) { return }
            $view.Tail.Enqueue(([string]$line -creplace '\x1B\[[0-9;?]*[ -/]*[@-~]', '' -creplace '[\x00-\x08\x0B-\x1F\x7F]', ''))
            while ($view.Tail.Count -gt $view.TailLines) { $null = $view.Tail.Dequeue() }
            & $draw $false
        }.GetNewClosure()
        $live = [Spectre.Console.AnsiConsoleExtensions]::Live($console.State.Ansi, (& $render))
        $live.Start([Action[Spectre.Console.LiveDisplayContext]] {
            param($display)
            $view.Display = $display
            try { $null = & $body $onStep $onLine } finally { & $draw $true; $view.Display = $null }
        }.GetNewClosure())
    }
    New-QuietWorkflowConsole -Name Spectre -Interactive -Select $select -SelectMany $selectMany -Text $text -Confirm $confirm -Note $note -Watch $watch -State @{
        Ansi = $AnsiConsole; Title = $title; TailLines = $TailLines
    }
}

Export-ModuleMember -Function 'New-QuietWorkflowSpectreConsole'
