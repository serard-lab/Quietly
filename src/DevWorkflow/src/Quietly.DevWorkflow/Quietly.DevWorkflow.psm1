#requires -Version 7.7
Set-StrictMode -Version Latest

function ConvertTo-QuietDevWorkflowRoute {
    <#
    .SYNOPSIS
    Expands one Ref declaration into a route: branch kinds, one exact branch or one tag pattern, to a line.
    .DESCRIPTION
    Ref <kind>[,<kind>...] | -Branch <name> | -Tag <pattern>, then -Line <line> [-Workspace checkout|worktree],
    or -OwnedBy <what drives it>. Exactly one selector, and either a line or an owner.
    .PARAMETER Argument
    Raw arguments of the declaration.
    #>
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Argument = @())
    $named = @{}
    $kinds = @()
    for ($index = 0; $index -lt $Argument.Count; $index++) {
        $item = $Argument[$index]
        if ($item -is [string] -and $item -cmatch '\A-(Branch|Tag|Line|Workspace|OwnedBy)\z') {
            $key = $Matches[1]
            if ($index + 1 -ge $Argument.Count -or $named.ContainsKey($key) -or $Argument[$index + 1] -isnot [string] -or !$Argument[$index + 1]) {
                throw ('DevWorkflowRefInvalid: ' + $item)
            }
            $named[$key] = $Argument[++$index]
            continue
        }
        if ($index -ne 0) { throw ('DevWorkflowRefInvalid: ' + [string]$item) }
        $kinds = @($item | ForEach-Object { [string]$_ })
        if (@($kinds | Where-Object { $_ -cnotmatch '\A[a-z][a-z0-9-]*\z' }).Count) { throw ('DevWorkflowRefInvalid: ' + ($kinds -join ',')) }
    }
    $selectors = [int][bool]$kinds.Count + [int]$named.ContainsKey('Branch') + [int]$named.ContainsKey('Tag')
    if ($selectors -ne 1) { throw 'DevWorkflowRefInvalid: give branch kinds, -Branch or -Tag, and only one of them.' }
    if ($named.ContainsKey('Line') -eq $named.ContainsKey('OwnedBy')) { throw 'DevWorkflowRefInvalid: give either -Line or -OwnedBy.' }
    if ($named.ContainsKey('Workspace') -and ($named['Workspace'] -cnotin @('checkout', 'worktree') -or $named.ContainsKey('OwnedBy'))) {
        throw 'DevWorkflowRefInvalid: -Workspace is checkout or worktree, with -Line.'
    }
    $branch = $named['Branch']
    $tag = $named['Tag']
    if ($kinds.Count) {
        $name = 'kind ' + ($kinds -join ',')
        $when = { $Fact.Kind -cin $kinds }.GetNewClosure()
    } elseif ($branch) {
        $name = 'branch ' + $branch
        $when = { $Fact.Branch -ceq $branch }.GetNewClosure()
    } else {
        $name = 'tag ' + $tag
        $when = { [bool]$Fact.Tag -and $Fact.Tag -clike $tag }.GetNewClosure()
    }
    $parameters = @{
        Name = $name
        When = $when
        Set = @{ Kinds = $kinds; Branch = $branch; Tag = $tag; Workspace = $(if ($named.ContainsKey('Workspace')) { $named['Workspace'] } else { 'checkout' }) }
    }
    if ($named.ContainsKey('Line')) { $parameters['Line'] = $named['Line'] } else { $parameters['OwnedBy'] = $named['OwnedBy'] }
    @{ Keyword = 'Route'; Parameters = $parameters }
}

function Get-QuietDevWorkflowDefinition {
    <#
    .SYNOPSIS
    Returns what the Quietly flow declares to the workflow engine: its description, dialect, facts, views and authorizations.
    .DESCRIPTION
    The result splats onto Test-QuietWorkflow and Import-QuietWorkflow. The script directory is given only
    when the workspace holds one, so that Run targets and their parameters are checked in a checkout.
    .PARAMETER WorkspaceRoot
    Quietly checkout. Defaults to the checkout that holds this module.
    #>
    [CmdletBinding()]
    param([string]$WorkspaceRoot)
    if (!$WorkspaceRoot) { $WorkspaceRoot = [IO.Path]::GetFullPath('../../../..', $PSScriptRoot) }
    $definition = @{
        Path = [IO.Path]::Combine($PSScriptRoot, 'Quietly.workflow.ps1')
        Dialect = @{
            Git = @{ Level = 'Task'; Expand = { param($arguments) @{ Keyword = 'Exec'; Arguments = @('git') + @($arguments) } } }
            Ref = @{ Level = 'Flow'; Expand = { param($arguments) ConvertTo-QuietDevWorkflowRoute -Argument $arguments } }
        }
        Fact = @('Branch', 'Kind', 'Name', 'Detached', 'Tag', 'Head', 'Base', 'Dirty', 'Conflicted', 'Operation', 'Ahead', 'Behind', 'InWorktree',
            'WorktreeRoot', 'Prepared', 'PullRequest', 'Checks', 'RunId', 'Modules', 'NextVersion')
        View = @('Pending', 'Commits', 'Checks', 'ReleasePlan')
        # The actions of "Ask first" in .agents/conduct.md that a task of the flow can take.
        Authorization = @('SwitchBranch', 'Push', 'OpenPullRequest', 'FollowCi', 'Merge', 'DeleteWorktree', 'Release', 'Tag')
        VariantName = 'Workspace'
        Variant = @('checkout', 'worktree')
    }
    $scripts = [IO.Path]::Combine([IO.Path]::GetFullPath($WorkspaceRoot), 'scripts')
    if ([IO.Directory]::Exists($scripts)) { $definition['ScriptRoot'] = $scripts }
    $definition
}

function Get-QuietDevWorkflowFlowData {
    <#
    .SYNOPSIS
    Returns what the flow's blocks read as $Flow.Kinds and $Flow.Workspaces, derived from its Ref declarations.
    .DESCRIPTION
    Kinds lists the branch kinds that a Ref gives a line to, in declaration order. Workspaces maps each of
    them to the workspace of its Ref. A kind that is owned, such as release, is in neither.
    .PARAMETER Flow
    Flow loaded by Get-QuietDevWorkflow.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Flow)
    $kinds = [Collections.Generic.List[string]]::new()
    $workspaces = @{}
    foreach ($route in $Flow.Routes) {
        if (!$route.Line) { continue }
        foreach ($kind in @($route.Set['Kinds'])) {
            if (!$kind -or $workspaces.ContainsKey($kind)) { continue }
            $kinds.Add($kind)
            $workspaces[$kind] = $route.Set['Workspace']
        }
    }
    @{ Kinds = $kinds.ToArray(); Workspaces = $workspaces }
}

function Get-QuietDevWorkflow {
    <#
    .SYNOPSIS
    Loads the Quietly development flow and returns its model: tasks, lines and routes.
    .PARAMETER WorkspaceRoot
    Quietly checkout. Defaults to the checkout that holds this module.
    #>
    [CmdletBinding()]
    param([string]$WorkspaceRoot)
    $definition = Get-QuietDevWorkflowDefinition -WorkspaceRoot $WorkspaceRoot
    Import-QuietWorkflow @definition
}

Export-ModuleMember -Function 'Get-QuietDevWorkflowDefinition','Get-QuietDevWorkflow','Get-QuietDevWorkflowFlowData' -Alias @() -Cmdlet @() -Variable @()
