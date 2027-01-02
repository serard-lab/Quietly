#requires -Version 7.7
Set-StrictMode -Version Latest

function ConvertTo-QuietWorkflowDocument {
    <#
    .SYNOPSIS
    Renders a loaded flow as Markdown: its tasks, its lines with a diagram of each, and its routes.
    .DESCRIPTION
    The text depends on the flow alone: no date, no path, no machine. The same flow gives the same lines,
    so a document written from it can be compared with a fresh rendering to tell whether it is current.
    Returns the lines, without a trailing empty one.
    .PARAMETER Flow
    Flow loaded by Import-QuietWorkflow.
    .PARAMETER Title
    Title of the document. Defaults to the name of the flow.
    .PARAMETER Introduction
    Lines placed under the title.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][object]$Flow, [string]$Title, [AllowEmptyCollection()][AllowEmptyString()][string[]]$Introduction = @())
    # A cell holds one line of text in which a pipe does not end the cell.
    $cell = { param($text) ([string]$text -creplace '\s*\r?\n\s*', ' ' -creplace '\|', '\|').Trim() }
    $code = { param($text) if ([string]$text) { '`' + ([string]$text -creplace '`', "'") + '`' } else { '' } }
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('# ' + $(if ($Title) { $Title } else { [string]$Flow.Name + ' flow' }))
    if ($Introduction.Count) { $lines.Add(''); $lines.AddRange([string[]]$Introduction) }

    $lines.Add('')
    $lines.Add('## Tasks')
    $lines.Add('')
    $lines.Add('| Task | What it does | Runs when | Needs | Parameters | Steps |')
    $lines.Add('| --- | --- | --- | --- | --- | --- |')
    foreach ($name in $Flow.Tasks.Keys) {
        $task = $Flow.Tasks[$name]
        $when = if ($task.When) { & $code (& $cell $task.When.ToString()) } else { 'always' }
        $needs = @()
        if ($task.Authorize) { $needs += 'authorization ' + (& $code $task.Authorize) }
        if ($task.Typed) { $needs += 'typing ' + (& $code (& $cell $task.Typed.ToString())) + ' in full' }
        if ($task.From) { $needs += 'the ' + $task.From + ' checkout' }
        $parameters = @($task.Parameters | ForEach-Object { (& $code ('-' + $_.Name)) + $(if ($_.Mandatory) { ' (mandatory)' } else { '' }) })
        $steps = @($task.Steps | Where-Object { $_.Keyword -cnotin @('Ask', 'Show') } | ForEach-Object {
                (& $code ($_.Keyword + ' ' + $_.Target)) + $(if ($_.Variant) { ' in ' + $_.Variant } else { '' })
            })
        $lines.Add(('| {0} | {1} | {2} | {3} | {4} | {5} |' -f (& $code $name), (& $cell $task.Help), $when, ($needs -join '; '), ($parameters -join ', '), ($steps -join '<br>')))
    }

    $lines.Add('')
    $lines.Add('## Lines')
    foreach ($name in $Flow.Lines.Keys) {
        $tasks = @($Flow.Lines[$name])
        $lines.Add('')
        $lines.Add('### ' + $name)
        $lines.Add('')
        $lines.Add('```mermaid')
        $lines.Add('flowchart LR')
        foreach ($task in $tasks) {
            $authorize = $Flow.Tasks[$task].Authorize
            # A task that a person authorizes is drawn as a rounded box that names the action.
            $lines.Add(('    {0}{1}' -f $task, $(if ($authorize) { '(["' + $task + '<br>' + $authorize + '"])' } else { '["' + $task + '"]' })))
        }
        for ($index = 1; $index -lt $tasks.Count; $index++) { $lines.Add(('    {0} --> {1}' -f $tasks[$index - 1], $tasks[$index])) }
        $lines.Add('```')
    }

    $lines.Add('')
    $lines.Add('## Routes')
    $lines.Add('')
    $lines.Add('The first route whose condition holds is taken.')
    $lines.Add('')
    $lines.Add('| Route | Line | Owner | Sets |')
    $lines.Add('| --- | --- | --- | --- |')
    foreach ($route in $Flow.Routes) {
        # A value that the route leaves empty says nothing, and is left out.
        $sets = @(foreach ($key in @($route.Set.Keys | Sort-Object { [string]$_ })) {
                $values = @(@($route.Set[$key]) | Where-Object { $null -ne $_ -and [string]$_ })
                if ($values.Count) { & $code ([string]$key + ' = ' + ($values -join ', ')) }
            })
        $lines.Add(('| {0} | {1} | {2} | {3} |' -f (& $cell $route.Name), (& $code $route.Line), (& $code $route.OwnedBy), ($sets -join ', ')))
    }
    $lines.ToArray()
}

Export-ModuleMember -Function 'ConvertTo-QuietWorkflowDocument'
