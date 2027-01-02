#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Quietly.Workflow.State.psm1')) -DisableNameChecking -ErrorAction Stop

function New-QuietWorkflowConsole {
    <#
    .SYNOPSIS
    Builds a console: the port through which the engine asks a person and tells them something.
    .DESCRIPTION
    A console is a name and five blocks. Select, SelectMany, Text and Confirm each receive a request and the
    console, and return the answer as the person gave it; the engine checks it. Note receives one line of
    text and the console. A console that is not interactive is never asked anything.
    A sixth block, Watch, is optional: a console that has one draws the steps of a task while they run.
    .PARAMETER Name
    Name of the adapter, shown to the person.
    .PARAMETER Interactive
    The console can ask. It then needs its four asking blocks.
    .PARAMETER Select
    Block that asks for one of the choices of a request.
    .PARAMETER SelectMany
    Block that asks for several of the choices of a request.
    .PARAMETER Text
    Block that asks for text.
    .PARAMETER Confirm
    Block that asks yes or no.
    .PARAMETER Note
    Block that shows one line.
    .PARAMETER Watch
    Block that surrounds the run of a task. It receives what runs (Task, Steps, LogDirectory), the console
    and a block; it calls that block once, with a block called on each change of a step and a block called
    with the stream and the text of each line.
    .PARAMETER State
    Table owned by the adapter, which its blocks read through the console they receive.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z][A-Za-z0-9]*\z')][string]$Name,
        [switch]$Interactive,
        [scriptblock]$Select,
        [scriptblock]$SelectMany,
        [scriptblock]$Text,
        [scriptblock]$Confirm,
        [scriptblock]$Note,
        [scriptblock]$Watch,
        [ValidateNotNull()][hashtable]$State = @{}
    )
    $console = [pscustomobject]@{
        Name = $Name; Interactive = [bool]$Interactive
        Select = $Select; SelectMany = $SelectMany; Text = $Text; Confirm = $Confirm; Note = $Note; Watch = $Watch
        State = $State
    }
    Assert-QuietWorkflowConsole -Console $console
    $console
}

function Assert-QuietWorkflowConsole {
    <#
    .SYNOPSIS
    Refuses an object that is not a console, or an interactive console that lacks an asking block.
    .PARAMETER Console
    Object to judge.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Console)
    if ($null -eq $Console) { throw 'WorkflowConsoleInvalid: no console.' }
    foreach ($name in 'Name', 'Interactive', 'Select', 'SelectMany', 'Text', 'Confirm', 'Note', 'State') {
        if ($null -eq $Console.PSObject.Properties[$name]) { throw ('WorkflowConsoleInvalid: the console has no member {0}.' -f $name) }
    }
    if ($Console.Interactive -isnot [bool]) { throw 'WorkflowConsoleInvalid: Interactive is not true or false.' }
    foreach ($name in 'Select', 'SelectMany', 'Text', 'Confirm', 'Note') {
        $block = $Console.$name
        if ($null -ne $block -and $block -isnot [scriptblock]) { throw ('WorkflowConsoleInvalid: {0} is not a block.' -f $name) }
        if ($null -eq $block -and $Console.Interactive -and $name -cne 'Note') { throw ('WorkflowConsoleInvalid: an interactive console needs {0}.' -f $name) }
    }
    # Watch is optional, and so is its member: a console written before it existed is still a console.
    $watch = $Console.PSObject.Properties['Watch']
    if ($null -ne $watch -and $null -ne $watch.Value -and $watch.Value -isnot [scriptblock]) { throw 'WorkflowConsoleInvalid: Watch is not a block.' }
}

function Write-QuietWorkflowNote {
    <#
    .SYNOPSIS
    Shows lines on a console; a console without a Note block shows nothing.
    .PARAMETER Console
    Console.
    .PARAMETER Line
    Lines to show, in order.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Console, [AllowEmptyCollection()][AllowEmptyString()][AllowNull()][string[]]$Line = @())
    $note = $Console.Note
    if ($null -eq $note) { return }
    foreach ($text in @($Line)) { $null = & $note ([string]$text) $Console }
}

function New-QuietWorkflowRequest {
    <#
    .SYNOPSIS
    Builds what a console is asked: the kind of question, its title, its choices and its default.
    .PARAMETER Kind
    Select, SelectMany, Text or Confirm.
    .PARAMETER Name
    What is asked: a parameter name, or the subject of the question.
    .PARAMETER Title
    Question shown to the person.
    .PARAMETER Choice
    Choices of a Select or a SelectMany.
    .PARAMETER Label
    Text shown beside a choice, by choice.
    .PARAMETER Default
    Answer taken when the person gives none.
    .PARAMETER Example
    Example of an answer.
    .PARAMETER Optional
    No answer is an answer.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Select', 'SelectMany', 'Text', 'Confirm')][string]$Kind,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Name,
        [string]$Title,
        [AllowEmptyCollection()][string[]]$Choice = @(),
        [Collections.IDictionary]$Label = @{},
        [AllowNull()][object]$Default,
        [string]$Example,
        [switch]$Optional
    )
    if ($Kind -cin @('Select', 'SelectMany') -and !$Choice.Count) { throw ('WorkflowRequestInvalid: {0} has no choice.' -f $Name) }
    [pscustomobject]@{
        Kind = $Kind; Name = $Name; Title = $(if ($Title) { $Title } else { $Name })
        Choices = [string[]]@($Choice); Labels = $Label; Default = $Default
        Example = $(if ($Example) { $Example } else { $null }); Optional = [bool]$Optional
    }
}

function ConvertTo-QuietWorkflowAnswer {
    <#
    .SYNOPSIS
    Judges what a console returned for a request: the accepted value, or why it is not accepted.
    .DESCRIPTION
    No answer takes the default of the request; without a default it is accepted as "not given" only when
    the request is optional. A choice is matched without case and returned as the request spells it.
    .PARAMETER Request
    Request that was asked.
    .PARAMETER Raw
    What the console returned.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Request, [AllowNull()][object]$Raw)
    $accept = { param($value, $given) [pscustomobject]@{ Accepted = $true; Given = [bool]$given; Value = $value; Reason = $null } }
    $reject = { param($reason) [pscustomobject]@{ Accepted = $false; Given = $false; Value = $null; Reason = [string]$reason } }
    $items = @(@($Raw) | Where-Object { !(Test-QuietWorkflowEmpty $_) })
    if ($Request.Kind -ceq 'Confirm') {
        if (!$items.Count) { return & $accept ([bool]$Request.Default) $true }
        if ($items.Count -eq 1 -and $items[0] -is [bool]) { return & $accept $items[0] $true }
        if ($items.Count -eq 1 -and [string]$items[0] -in @('y', 'yes')) { return & $accept $true $true }
        if ($items.Count -eq 1 -and [string]$items[0] -in @('n', 'no')) { return & $accept $false $true }
        return & $reject 'answer yes or no.'
    }
    if (!$items.Count) {
        if (!(Test-QuietWorkflowEmpty $Request.Default)) { $items = @(@($Request.Default) | Where-Object { !(Test-QuietWorkflowEmpty $_) }) }
        elseif ($Request.Optional) { return & $accept $null $false }
        else { return & $reject 'an answer is needed.' }
    }
    if ($Request.Kind -ceq 'Text') {
        if ($items.Count -ne 1) { return & $reject 'one text is expected.' }
        return & $accept ([string]$items[0]) $true
    }
    $chosen = [Collections.Generic.List[string]]::new()
    foreach ($item in $items) {
        $match = @($Request.Choices | Where-Object { $_ -eq [string]$item })
        if (!$match.Count) { return & $reject ('<{0}> is not one of the choices.' -f $item) }
        if (!$chosen.Contains($match[0])) { $chosen.Add($match[0]) }
    }
    if ($Request.Kind -ceq 'Select') {
        if ($chosen.Count -ne 1) { return & $reject 'one choice is expected.' }
        return & $accept $chosen[0] $true
    }
    & $accept $chosen.ToArray() $true
}

function Read-QuietWorkflowAnswer {
    <#
    .SYNOPSIS
    Asks one request on a console and returns the accepted answer.
    .DESCRIPTION
    An answer that is not accepted is explained and asked again, Attempts times in all. Returns Name, Value
    and Given; Given is false when an optional request got no answer.
    .PARAMETER Console
    Console to ask. One that is not interactive is refused with WorkflowConsoleNotInteractive.
    .PARAMETER Request
    Request built by New-QuietWorkflowRequest.
    .PARAMETER Attempts
    Number of times the request is asked before WorkflowAnswerInvalid.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Console, [Parameter(Mandatory)][object]$Request, [ValidateRange(1, 10)][int]$Attempts = 3)
    Assert-QuietWorkflowConsole -Console $Console
    if (!$Console.Interactive) { throw ('WorkflowConsoleNotInteractive: {0} {1}' -f $Request.Kind, $Request.Name) }
    $block = $Console.PSObject.Properties[[string]$Request.Kind].Value
    $reason = $null
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        $raw = & $block $Request $Console
        $answer = ConvertTo-QuietWorkflowAnswer -Request $Request -Raw $raw
        if ($answer.Accepted) { return [pscustomobject]@{ Name = $Request.Name; Value = $answer.Value; Given = $answer.Given } }
        $reason = $answer.Reason
        Write-QuietWorkflowNote -Console $Console -Line ('not accepted: ' + $reason)
    }
    throw ('WorkflowAnswerInvalid: {0}: {1}' -f $Request.Name, $reason)
}

function New-QuietWorkflowPlainConsole {
    <#
    .SYNOPSIS
    Builds the console that never asks: for a script, an agent, a redirected stream.
    .PARAMETER Note
    Block that shows one line. Without it, nothing is shown.
    #>
    [CmdletBinding()]
    param([scriptblock]$Note)
    New-QuietWorkflowConsole -Name Plain -Note $Note
}

function New-QuietWorkflowScriptedConsole {
    <#
    .SYNOPSIS
    Builds a console that answers from a list, for tests and for callers that know the answers.
    .DESCRIPTION
    Each request takes the next answer of the list; a request that finds the list empty is refused with
    WorkflowConsoleAnswerMissing. State.Requests holds every request asked and State.Notes every line shown.
    .PARAMETER Answer
    Answers, in the order the requests come. $null or empty text is "no answer".
    #>
    [CmdletBinding()]
    param([AllowEmptyCollection()][AllowNull()][object[]]$Answer = @())
    $answers = [Collections.Generic.Queue[object]]::new()
    foreach ($item in @($Answer)) { $answers.Enqueue($item) }
    $take = {
        param($request, $console)
        $console.State.Requests.Add($request)
        if (!$console.State.Answers.Count) { throw ('WorkflowConsoleAnswerMissing: {0} {1}' -f $request.Kind, $request.Name) }
        $console.State.Answers.Dequeue()
    }
    $note = { param($line, $console) $console.State.Notes.Add([string]$line) }
    New-QuietWorkflowConsole -Name Scripted -Interactive -Select $take -SelectMany $take -Text $take -Confirm $take -Note $note -State @{
        Answers = $answers
        Requests = [Collections.Generic.List[object]]::new()
        Notes = [Collections.Generic.List[string]]::new()
    }
}

function New-QuietWorkflowHostConsole {
    <#
    .SYNOPSIS
    Builds the console of any PowerShell host: numbered choices and typed lines.
    .DESCRIPTION
    A choice is answered by its number or its name, several choices by numbers or names separated by spaces
    or commas, and an empty line takes the default. Nothing but the host's line reading and writing is used,
    so it works wherever a person can type.
    .PARAMETER ReadLine
    Block that returns the line the person typed. Defaults to the host.
    .PARAMETER WriteLine
    Block that shows one line. Defaults to the host.
    #>
    [CmdletBinding()]
    param([scriptblock]$ReadLine, [scriptblock]$WriteLine)
    if (!$ReadLine) { $ReadLine = { $Host.UI.ReadLine() } }
    if (!$WriteLine) { $WriteLine = { param($text) $Host.UI.WriteLine([string]$text) } }
    $list = {
        param($request, $console)
        $null = & $console.State.WriteLine $request.Title
        $defaults = @($request.Default | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
        for ($index = 0; $index -lt $request.Choices.Count; $index++) {
            $choice = $request.Choices[$index]
            $label = if ($request.Labels.Contains($choice)) { '  ' + [string]$request.Labels[$choice] } else { '' }
            $mark = if ($choice -in $defaults) { '*' } else { ' ' }
            $null = & $console.State.WriteLine (('{0}{1,3} {2}{3}' -f $mark, ($index + 1), $choice, $label).TrimEnd())
        }
    }
    $pick = {
        param($request, $word)
        $number = 0
        if ([int]::TryParse([string]$word, [Globalization.NumberStyles]::None, [cultureinfo]::InvariantCulture, [ref]$number) -and $number -ge 1 -and $number -le $request.Choices.Count) {
            return $request.Choices[$number - 1]
        }
        [string]$word
    }
    $hint = {
        param($request, $lead)
        $parts = [Collections.Generic.List[string]]::new()
        $parts.Add([string]$lead)
        if ($request.Example) { $parts.Add('example: ' + $request.Example) }
        if (!(Test-QuietWorkflowEmpty $request.Default)) { $parts.Add('Enter takes ' + (@($request.Default) -join ', ')) }
        elseif ($request.Optional) { $parts.Add('Enter skips') }
        ($parts -join '; ') + ':'
    }
    $state = @{ ReadLine = $ReadLine; WriteLine = $WriteLine; List = $list; Pick = $pick; Hint = $hint }
    $select = {
        param($request, $console)
        $null = & $console.State.List $request $console
        $null = & $console.State.WriteLine (& $console.State.Hint $request 'number or name')
        $line = ([string](& $console.State.ReadLine)).Trim()
        if (!$line) { return $null }
        & $console.State.Pick $request $line
    }
    $selectMany = {
        param($request, $console)
        $null = & $console.State.List $request $console
        $null = & $console.State.WriteLine (& $console.State.Hint $request 'numbers or names, separated by spaces or commas')
        $line = [string](& $console.State.ReadLine)
        foreach ($word in @($line -split '[,\s]+' | Where-Object { $_ })) { & $console.State.Pick $request $word }
    }
    $text = {
        param($request, $console)
        $null = & $console.State.WriteLine (& $console.State.Hint $request $request.Title)
        [string](& $console.State.ReadLine)
    }
    $confirm = {
        param($request, $console)
        $null = & $console.State.WriteLine ('{0} [{1}]:' -f $request.Title, $(if ($request.Default) { 'Y/n' } else { 'y/N' }))
        ([string](& $console.State.ReadLine)).Trim()
    }
    $note = { param($line, $console) $null = & $console.State.WriteLine ([string]$line) }
    New-QuietWorkflowConsole -Name Host -Interactive -Select $select -SelectMany $selectMany -Text $text -Confirm $confirm -Note $note -State $state
}

function Request-QuietWorkflowTaskInput {
    <#
    .SYNOPSIS
    Asks on a console what the Ask declarations of a task ask, and returns the parameters and the variant.
    .DESCRIPTION
    Each Ask that applies is asked once, in the order the task declares it, unless the caller gave its
    parameter. Its default is offered as the answer that an empty reply takes; a default that reads an
    earlier answer is worked out after that answer. The declarations of a variant are asked once the
    variant is chosen.
    -Choose and -ChooseMany offer what their block returns; when it returns nothing, the value is typed.
    -File offers the files of the working directory that match its pattern; when none does, the path is typed.
    .PARAMETER Console
    Interactive console.
    .PARAMETER Flow
    Loaded flow.
    .PARAMETER Task
    Task name.
    .PARAMETER Fact
    Observed facts.
    .PARAMETER Route
    Route taken.
    .PARAMETER Parameter
    Values that the caller gives: they are not asked.
    .PARAMETER Variant
    Variant that the caller gives: it is not asked.
    .PARAMETER FlowData
    Values that the consumer adds to the settings of the flow.
    .PARAMETER WorkingDirectory
    Directory in which the patterns of -File are looked up.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Console,
        [Parameter(Mandatory)][object]$Flow,
        [Parameter(Mandatory)][string]$Task,
        [Parameter(Mandatory)][object]$Fact,
        [AllowNull()][object]$Route,
        [Collections.IDictionary]$Parameter = @{},
        [string]$Variant,
        [Collections.IDictionary]$FlowData = @{},
        [string]$WorkingDirectory
    )
    Assert-QuietWorkflowConsole -Console $Console
    $variantName = [string]$Flow.Definition['VariantName']
    $variants = @($Flow.Definition['Variant'] | Where-Object { $_ })
    $given = [ordered]@{}
    foreach ($key in $Parameter.Keys) { if (!(Test-QuietWorkflowEmpty $Parameter[$key])) { $given[[string]$key] = $Parameter[$key] } }
    $values = [ordered]@{}
    foreach ($key in $given.Keys) { $values[$key] = $given[$key] }
    $chosen = $Variant
    $asked = [Collections.Generic.List[string]]::new()
    $scope = Get-QuietWorkflowScope -Flow $Flow -Fact $Fact -Route $Route -FlowData $FlowData
    while ($true) {
        $current = Get-QuietWorkflowTaskInput -Flow $Flow -Task $Task -Fact $Fact -Route $Route -Parameter $values -Variant $chosen -FlowData $FlowData
        $ask = $null
        foreach ($candidate in $current.Asks) {
            $forVariant = $variantName -and $candidate.Parameter -eq $variantName
            if ($candidate.Parameter -in $asked) { continue }
            if ($forVariant -and $Variant) { continue }
            if (!$forVariant -and $given.Contains($candidate.Parameter)) { continue }
            $ask = $candidate
            break
        }
        if ($null -eq $ask) { break }
        $asked.Add($ask.Parameter)
        $isVariant = $variantName -and $ask.Parameter -eq $variantName
        $default = if ($isVariant) { $current.Variant } elseif ($current.Values.Contains($ask.Parameter)) { $current.Values[$ask.Parameter] } else { $null }
        $choices = @()
        if ($ask.Kind -cin @('Choose', 'ChooseMany')) {
            $variables = [ordered]@{}
            foreach ($key in $scope.Keys) { $variables[$key] = $scope[$key] }
            foreach ($key in $current.Values.Keys) { $variables[$key] = $current.Values[$key] }
            if ($ask.Choices) {
                $offered = Invoke-QuietWorkflowBlock -Block $ask.Choices -Variable $variables -Subject ('choices of {0} in task {1}' -f $ask.Parameter, $Task)
                $choices = @(@($offered) | Where-Object { !(Test-QuietWorkflowEmpty $_) } | ForEach-Object { [string]$_ } | Select-Object -Unique)
            }
            if (!$choices.Count -and $isVariant) { $choices = $variants }
        } elseif ($ask.Kind -ceq 'File' -and $WorkingDirectory -and $ask.Pattern) {
            $folder = [IO.Path]::GetDirectoryName([string]$ask.Pattern)
            $root = [IO.Path]::GetFullPath([IO.Path]::Combine($WorkingDirectory, [string]$folder))
            if ([IO.Directory]::Exists($root)) {
                $names = [string[]]@([IO.Directory]::EnumerateFiles($root, [IO.Path]::GetFileName([string]$ask.Pattern)) | ForEach-Object { [IO.Path]::GetFileName($_) })
                [Array]::Sort($names, [StringComparer]::Ordinal)
                $choices = @($names | Select-Object -First 50 | ForEach-Object { if ($folder) { ($folder -creplace '\\', '/').TrimEnd('/') + '/' + $_ } else { $_ } })
            }
        }
        $request = @{ Name = $ask.Parameter; Title = $ask.Title; Optional = $ask.Optional; Default = $default }
        if ($ask.Example) { $request['Example'] = $ask.Example }
        if ($choices.Count) {
            $request['Kind'] = if ($ask.Kind -ceq 'ChooseMany') { 'SelectMany' } else { 'Select' }
            $request['Choice'] = $choices
            # A default that is not offered is not a default: the person chooses among what is there.
            if (@(@($default) | Where-Object { $null -ne $_ -and [string]$_ -notin $choices }).Count) { $request['Default'] = $null }
        } else {
            $request['Kind'] = 'Text'
            if ($ask.Kind -ceq 'File' -and !$ask.Example) { $request['Example'] = $ask.Pattern }
            if (@($default).Count -gt 1) { $request['Default'] = @($default) -join ' ' }
        }
        $answer = Read-QuietWorkflowAnswer -Console $Console -Request (New-QuietWorkflowRequest @request)
        if (!$answer.Given) { continue }
        $value = $answer.Value
        # Several values typed as text are split as a list of choices would be.
        if ($ask.Kind -ceq 'ChooseMany' -and $request['Kind'] -ceq 'Text') { $value = @([string]$value -split '[,\s]+' | Where-Object { $_ }) }
        if ($isVariant) {
            if ($variants.Count -and [string]$value -cnotin $variants) { throw ('WorkflowVariantUnknown: ' + $value) }
            $chosen = [string]$value
        } else { $values[$ask.Parameter] = $value }
    }
    [pscustomobject]@{ Task = $Task; Values = $current.Values; Variant = $current.Variant; Asked = $asked.ToArray(); Missing = $current.Missing }
}

function Request-QuietWorkflowAuthorization {
    <#
    .SYNOPSIS
    Asks the person at the console to authorize the action of a resolved task, after showing its steps.
    .DESCRIPTION
    A task with a typed target is authorized only by typing that target in full; any other answer declines.
    Otherwise the answer is yes or no, and no answer is no. Returns Granted, Authorize and Typed.
    .PARAMETER Console
    Interactive console.
    .PARAMETER Plan
    Result of Resolve-QuietWorkflowTask.
    .PARAMETER Target
    Where the task runs, named in the question.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Console, [Parameter(Mandatory)][object]$Plan, [string]$Target)
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add(('task {0} would run{1}:' -f $Plan.Task, $(if ($Target) { ' in ' + $Target } else { '' })))
    $index = 0
    foreach ($step in @($Plan.Steps)) {
        $index++
        $lines.Add(('  {0} {1} {2}' -f $index, $step.Target, (@($step.Arguments | ForEach-Object { [string]$_ }) -join ' ')).TrimEnd())
    }
    Write-QuietWorkflowNote -Console $Console -Line $lines.ToArray()
    $action = [string]$Plan.Authorize
    if ($Plan.Typed) {
        $title = 'Type {0} in full to authorize {1}' -f $Plan.Typed, $(if ($action) { $action } else { 'task ' + $Plan.Task })
        $answer = Read-QuietWorkflowAnswer -Console $Console -Request (New-QuietWorkflowRequest -Kind Text -Name Typed -Title $title -Optional)
        $granted = $answer.Given -and [string]$answer.Value -ceq [string]$Plan.Typed
        if ($answer.Given -and !$granted) { Write-QuietWorkflowNote -Console $Console -Line ('declined: <{0}> is not <{1}>.' -f $answer.Value, $Plan.Typed) }
        return [pscustomobject]@{ Granted = $granted; Authorize = $(if ($granted) { $action } else { $null }); Typed = $(if ($granted) { [string]$answer.Value } else { $null }) }
    }
    $answer = Read-QuietWorkflowAnswer -Console $Console -Request (New-QuietWorkflowRequest -Kind Confirm -Name $action -Title ('Authorize {0} for task {1}?' -f $action, $Plan.Task) -Default $false)
    [pscustomobject]@{ Granted = [bool]$answer.Value; Authorize = $(if ($answer.Value) { $action } else { $null }); Typed = $null }
}

Export-ModuleMember -Function 'New-QuietWorkflowConsole','Assert-QuietWorkflowConsole','Write-QuietWorkflowNote','New-QuietWorkflowRequest','ConvertTo-QuietWorkflowAnswer','Read-QuietWorkflowAnswer','New-QuietWorkflowPlainConsole','New-QuietWorkflowScriptedConsole','New-QuietWorkflowHostConsole','Request-QuietWorkflowTaskInput','Request-QuietWorkflowAuthorization'
