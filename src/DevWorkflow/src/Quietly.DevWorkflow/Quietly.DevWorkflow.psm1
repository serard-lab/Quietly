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

function Invoke-QuietDevWorkflowGit {
    <#
    .SYNOPSIS
    Runs one read-only git query through the quiet of the runtime and returns what it wrote to its output.
    .DESCRIPTION
    A query that fails stops the observation under DevWorkflowGitFailed, unless the caller reads the failure
    as an answer (-AllowFailure). Output that did not fit is refused: a partial answer is not an answer.
    .PARAMETER Runtime
    Runtime object carrying Bootstrap.Quiet.
    .PARAMETER WorkingDirectory
    Directory of the repository.
    .PARAMETER ArgumentList
    Git arguments.
    .PARAMETER AllowFailure
    Returns Succeeded false when git answers with a failure, where the failure is the answer.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Runtime,
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [switch]$AllowFailure
    )
    $native = Invoke-QuietWorkflowNative -Runtime $Runtime -FilePath git -ArgumentList $ArgumentList -WorkingDirectory $WorkingDirectory -MaxLines 20000
    $subject = 'git ' + ($ArgumentList -join ' ')
    if ($native.DroppedLines) { throw ('DevWorkflowGitTruncated: {0} wrote {1} lines.' -f $subject, $native.TotalLines) }
    if (!$native.Succeeded) {
        # Only a complete call that git itself failed is an answer; anything else is a call that went wrong.
        if ($AllowFailure -and $native.Complete -and $native.Outcome -ceq 'Failed' -and !$native.ErrorCodes.Count) {
            return [pscustomobject]@{ Succeeded = $false; Lines = [string[]]@() }
        }
        $said = @($native.Lines | Where-Object { $_.Stream -ceq 'stderr' -and $_.Text } | Select-Object -Last 1 | ForEach-Object { $_.Text })
        throw ('DevWorkflowGitFailed: {0}: {1}' -f $subject, $(if ($said.Count) { $said[0] } else { 'outcome ' + $native.Outcome + ' ' + ($native.ErrorCodes -join ',') }))
    }
    [pscustomobject]@{ Succeeded = $true; Lines = [string[]]@($native.Lines | Where-Object { $_.Stream -ceq 'stdout' } | ForEach-Object { $_.Text }) }
}

function ConvertFrom-QuietDevWorkflowGitStatus {
    <#
    .SYNOPSIS
    Reads the lines of "git status --porcelain=v2 --branch" into the branch, its head and what is pending.
    .DESCRIPTION
    Head is $null before the first commit. Branch is $null on a detached head. Ahead and Behind are $null
    without an upstream, or when the upstream is gone. A line of an unknown shape is refused under
    DevWorkflowStatusInvalid, so that a change of format is never read as a clean tree.
    .PARAMETER Line
    Lines of the status, in order.
    #>
    [CmdletBinding()]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Line = @())
    $header = @{}
    $count = @{ Changed = 0; Unmerged = 0; Untracked = 0 }
    foreach ($text in $Line) {
        if ($text -cmatch '\A# (branch\.(?:oid|head|upstream|ab)) (.+)\z') {
            if ($header.ContainsKey($Matches[1])) { throw ('DevWorkflowStatusInvalid: repeated header ' + $Matches[1]) }
            $header[$Matches[1]] = $Matches[2]
        } elseif ($text -cmatch '\A# \S') {
            # Another header, such as the stash count: not a fact of this flow.
        } elseif ($text -cmatch '\A[12] \S') { $count.Changed++ }
        elseif ($text -cmatch '\Au \S') { $count.Unmerged++ }
        elseif ($text -cmatch '\A\? .') { $count.Untracked++ }
        elseif ($text -cmatch '\A! .') {
            # Ignored files are listed on request only, and are never pending.
        } else {
            $shown = if ($text.Length -gt 60) { $text.Substring(0, 60) + '...' } else { $text }
            throw ('DevWorkflowStatusInvalid: unknown line <{0}>' -f $shown)
        }
    }
    foreach ($name in 'branch.oid', 'branch.head') { if (!$header.ContainsKey($name)) { throw ('DevWorkflowStatusInvalid: no ' + $name) } }
    if ($header['branch.oid'] -cnotmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64}|\(initial\))\z') { throw ('DevWorkflowStatusInvalid: head <{0}>' -f $header['branch.oid']) }
    $ahead = $null
    $behind = $null
    if ($header.ContainsKey('branch.ab')) {
        if ($header['branch.ab'] -cnotmatch '\A\+(\d{1,9}) -(\d{1,9})\z') { throw ('DevWorkflowStatusInvalid: ahead and behind <{0}>' -f $header['branch.ab']) }
        $ahead = [int]$Matches[1]
        $behind = [int]$Matches[2]
    }
    $detached = $header['branch.head'] -ceq '(detached)'
    [pscustomobject]@{
        Head = $(if ($header['branch.oid'] -ceq '(initial)') { $null } else { $header['branch.oid'] })
        Branch = $(if ($detached) { $null } else { $header['branch.head'] })
        Detached = $detached
        Upstream = $header['branch.upstream']
        Ahead = $ahead
        Behind = $behind
        Changed = $count.Changed
        Unmerged = $count.Unmerged
        Untracked = $count.Untracked
        Dirty = ($count.Changed + $count.Unmerged + $count.Untracked) -gt 0
        Conflicted = $count.Unmerged -gt 0
    }
}

function Get-QuietDevWorkflowFact {
    <#
    .SYNOPSIS
    Observes the facts of the Quietly flow in one repository, through the quiet of the runtime, changing nothing.
    .DESCRIPTION
    Returns Fact (every declared fact), Unobserved (the facts that could not be observed, whose value is
    $null and must not be read as false) and Place (main or worktree). What needs the network or the
    release tooling (PullRequest, Checks, RunId, Modules, NextVersion) is not observed here. Base, and
    Ahead and Behind without an upstream, need the remote delivery branch to have been fetched.
    .PARAMETER Runtime
    Runtime object carrying Bootstrap.Quiet, and the workspace when none is given.
    .PARAMETER WorkspaceRoot
    Repository to observe. Defaults to Bootstrap.WorkspaceRoot.
    .PARAMETER Remote
    Remote of the delivery branch.
    .PARAMETER Delivery
    Delivery branch.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Runtime,
        [string]$WorkspaceRoot,
        [ValidateNotNullOrEmpty()][string]$Remote = 'origin',
        [ValidateNotNullOrEmpty()][string]$Delivery = 'develop'
    )
    if (!$WorkspaceRoot) { $WorkspaceRoot = [string](Get-QuietDevWorkflowBootstrapMember -Runtime $Runtime -Name WorkspaceRoot) }
    if (!$WorkspaceRoot -or ![IO.Directory]::Exists($WorkspaceRoot)) { throw ('DevWorkflowWorkspaceMissing: <{0}>' -f $WorkspaceRoot) }
    $WorkspaceRoot = [IO.Path]::GetFullPath($WorkspaceRoot)
    $query = @{ Runtime = $Runtime; WorkingDirectory = $WorkspaceRoot }
    $where = (Invoke-QuietDevWorkflowGit @query -ArgumentList 'rev-parse', '--path-format=absolute', '--git-dir', '--git-common-dir', '--show-toplevel').Lines
    if ($where.Count -ne 3 -or @($where | Where-Object { !$_ }).Count) { throw 'DevWorkflowGitFailed: git rev-parse: the repository paths could not be read.' }
    $gitDirectory = [IO.Path]::GetFullPath($where[0])
    $topLevel = [IO.Path]::GetFullPath($where[2])
    $commonDirectory = [IO.Path]::GetFullPath($where[1])
    $inWorktree = $gitDirectory -cne $commonDirectory
    # The main checkout holds the common git directory; a bare repository has no main checkout.
    $mainRoot = if (!$inWorktree) { $topLevel } elseif ([IO.Path]::GetFileName($commonDirectory) -ceq '.git') { [IO.Path]::GetDirectoryName($commonDirectory) } else { $null }
    # Without optional locks a status does not refresh the index file: the observation writes nothing.
    $status = ConvertFrom-QuietDevWorkflowGitStatus -Line (Invoke-QuietDevWorkflowGit @query -ArgumentList '--no-optional-locks', 'status', '--porcelain=v2', '--branch').Lines
    $unobserved = [Collections.Generic.List[string]]::new()

    $kind = $null
    $name = $status.Branch
    $slash = if ($status.Branch) { $status.Branch.IndexOf('/') } else { -1 }
    if ($slash -gt 0 -and $slash -lt $status.Branch.Length - 1) {
        $kind = $status.Branch.Substring(0, $slash)
        $name = $status.Branch.Substring($slash + 1)
    }

    $tag = $null
    if ($status.Detached -and $status.Head) {
        $tags = @((Invoke-QuietDevWorkflowGit @query -ArgumentList 'tag', '--points-at', 'HEAD').Lines | Where-Object { $_ })
        # A module tag comes first: it is the one a route can claim.
        foreach ($candidate in @($tags | Where-Object { $_ -clike '*/v*' }) + $tags) { $tag = $candidate; break }
    }

    $base = $null
    $ahead = $status.Ahead
    $behind = $status.Behind
    $deliveryRef = "refs/remotes/$Remote/$Delivery"
    $fetched = $status.Head -and (Invoke-QuietDevWorkflowGit @query -ArgumentList 'rev-parse', '--verify', '--quiet', ($deliveryRef + '^{commit}') -AllowFailure).Succeeded
    if ($fetched) {
        # Histories that share no commit have no base: the failure of merge-base is that answer.
        $merge = Invoke-QuietDevWorkflowGit @query -ArgumentList 'merge-base', 'HEAD', $deliveryRef -AllowFailure
        if ($merge.Succeeded -and $merge.Lines.Count -eq 1 -and $merge.Lines[0] -cmatch '\A[0-9a-f]{40,64}\z') { $base = $merge.Lines[0] }
        if ($null -eq $ahead) {
            $counts = (Invoke-QuietDevWorkflowGit @query -ArgumentList 'rev-list', '--left-right', '--count', ($deliveryRef + '...HEAD')).Lines
            if ($counts.Count -ne 1 -or $counts[0] -cnotmatch '\A(\d{1,9})\s+(\d{1,9})\z') { throw 'DevWorkflowGitFailed: git rev-list: the commit counts could not be read.' }
            $behind = [int]$Matches[1]
            $ahead = [int]$Matches[2]
        }
    }
    if ($null -eq $base) { $unobserved.Add('Base') }
    if ($null -eq $ahead) { $unobserved.AddRange([string[]]@('Ahead', 'Behind')) }

    $operation = $null
    foreach ($entry in @('MERGE_HEAD', 'merge'), @('rebase-merge', 'rebase'), @('rebase-apply', 'rebase'), @('CHERRY_PICK_HEAD', 'cherry-pick'), @('REVERT_HEAD', 'revert'), @('BISECT_LOG', 'bisect')) {
        $marker = [IO.Path]::Combine($gitDirectory, $entry[0])
        if ([IO.File]::Exists($marker) -or [IO.Directory]::Exists($marker)) { $operation = $entry[1]; break }
    }
    $prepared = [IO.File]::Exists([IO.Path]::Combine($topLevel, 'src', 'Core', 'src', 'Quietly', 'lib', 'engine', 'Quietly.Engine.dll')) -and
        [IO.File]::Exists([IO.Path]::Combine($topLevel, '.cache', 'test-tools', 'tool-receipt.json'))
    $unobserved.AddRange([string[]]@('PullRequest', 'Checks', 'RunId', 'Modules', 'NextVersion'))
    [pscustomobject]@{
        Fact = [pscustomobject]@{
            Branch = $status.Branch; Kind = $kind; Name = $name; Detached = $status.Detached; Tag = $tag; Head = $status.Head; Base = $base
            Dirty = $status.Dirty; Conflicted = $status.Conflicted; Operation = $operation; Ahead = $ahead; Behind = $behind
            InWorktree = $inWorktree; WorktreeRoot = $(if ($inWorktree) { $topLevel } else { $null }); Prepared = $prepared
            PullRequest = $null; Checks = $null; RunId = $null; Modules = $null; NextVersion = $null
        }
        Unobserved = $unobserved.ToArray()
        Place = $(if ($inWorktree) { 'worktree' } else { 'main' })
        Pending = [pscustomobject]@{ Changed = $status.Changed; Unmerged = $status.Unmerged; Untracked = $status.Untracked }
        Upstream = $status.Upstream
        WorkspaceRoot = $topLevel
        MainRoot = $mainRoot
    }
}

function Get-QuietDevWorkflowBootstrapMember {
    <#
    .SYNOPSIS
    Reads one member of the Bootstrap of a runtime object; an absent member is $null.
    .PARAMETER Runtime
    Runtime object.
    .PARAMETER Name
    Member of its Bootstrap.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Runtime, [Parameter(Mandatory)][string]$Name)
    $bootstrap = if ($null -ne $Runtime) { $Runtime.PSObject.Properties['Bootstrap']?.Value } else { $null }
    if ($null -eq $bootstrap) { return $null }
    $bootstrap.PSObject.Properties[$Name]?.Value
}

function Get-QuietDevWorkflowStatus {
    <#
    .SYNOPSIS
    Observes where the Quietly flow stands in one repository: the facts, the route, each task and the next one.
    .DESCRIPTION
    Read-only. A task whose condition reads a fact that could not be observed is Unknown.
    .PARAMETER Runtime
    Runtime object carrying Bootstrap.Quiet, and the workspace when none is given.
    .PARAMETER WorkspaceRoot
    Repository to observe. Defaults to Bootstrap.WorkspaceRoot.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Runtime, [string]$WorkspaceRoot)
    if (!$WorkspaceRoot) { $WorkspaceRoot = [string](Get-QuietDevWorkflowBootstrapMember -Runtime $Runtime -Name WorkspaceRoot) }
    if (!$WorkspaceRoot) { throw 'DevWorkflowWorkspaceMissing: <>' }
    $flow = Get-QuietDevWorkflow -WorkspaceRoot $WorkspaceRoot
    $data = Get-QuietDevWorkflowFlowData -Flow $flow
    $observation = Get-QuietDevWorkflowFact -Runtime $Runtime -WorkspaceRoot $WorkspaceRoot -Remote $flow.Settings['Remote'] -Delivery $flow.Settings['Delivery']
    # A task bound to the main checkout is run there, with the facts of the worktree observed: it is
    # blocked only when no main checkout can be reached.
    $reach = if ($observation.MainRoot) { 'main' } else { $observation.Place }
    $state = Get-QuietWorkflowState -Flow $flow -Fact $observation.Fact -Place $reach -FlowData $data -UnobservedFact $observation.Unobserved
    [pscustomobject]@{
        WorkspaceRoot = $observation.WorkspaceRoot
        MainRoot = $observation.MainRoot
        Build = [pscustomobject]@{
            Source = [string](Get-QuietDevWorkflowBootstrapMember -Runtime $Runtime -Name Source)
            Modules = @(Get-QuietDevWorkflowBootstrapMember -Runtime $Runtime -Name Modules | Where-Object { $null -ne $_ })
        }
        Fact = $observation.Fact
        Unobserved = $observation.Unobserved
        Place = $observation.Place
        Pending = $observation.Pending
        State = $state
        Flow = $flow
        FlowData = $data
    }
}

function Invoke-QuietDevWorkflow {
    <#
    .SYNOPSIS
    Runs one task of the Quietly flow where the repository stands, or reports its status.
    .DESCRIPTION
    "status" observes and runs nothing. "next" runs the first task that is ready as is; a task that needs
    an authorization is never chosen that way. Any other name runs that task, which must be on the line of
    the current branch, applicable and not bound to another place.
    The task is resolved into its steps from the facts, then run one fresh process per step through the
    quiet of the runtime, with a log per step under .tmp/dev/ in the repository. A task that needs an
    authorization runs only when -Authorize names it; one with a typed target, only when -Typed is that
    target in full. With -WhatIf nothing runs and no authorization is needed: the steps are reported Planned.
    Returns Task, Status, Plan and Run; Run.State is Succeeded only when every step succeeded.
    .PARAMETER Runtime
    Runtime object carrying Bootstrap.Quiet, and the workspace when none is given.
    .PARAMETER Task
    status, next, or a task of the flow.
    .PARAMETER Parameter
    Values for the parameters of the task.
    .PARAMETER Workspace
    Where a task with workspace variants works: checkout or worktree.
    .PARAMETER Authorize
    Actions that a person authorized for this call.
    .PARAMETER Typed
    What the person typed for a task with a typed target.
    .PARAMETER WorkspaceRoot
    Repository to work in. Defaults to Bootstrap.WorkspaceRoot.
    .PARAMETER Console
    Console of the person at the keyboard. The views of the task are shown on it. When it is interactive,
    what the task asks and the caller did not give is asked there, and so is a missing authorization:
    the answer of the person is the authorization, for that task, once.
    .PARAMETER OnStep
    Block called with each step report as it changes state.
    .PARAMETER OnLine
    Block called with the stream name and the text of each line as it arrives.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object]$Runtime,
        [Parameter(Position = 0)][ValidateNotNullOrEmpty()][string]$Task = 'status',
        [Collections.IDictionary]$Parameter = @{},
        [string]$Workspace,
        [AllowEmptyCollection()][string[]]$Authorize = @(),
        [string]$Typed,
        [string]$WorkspaceRoot,
        [AllowNull()][object]$Console,
        [scriptblock]$OnStep,
        [scriptblock]$OnLine
    )
    $status = Get-QuietDevWorkflowStatus -Runtime $Runtime -WorkspaceRoot $WorkspaceRoot
    if ($Task -ceq 'status') { return [pscustomobject]@{ Task = 'status'; Status = $status; Plan = $null; Run = $null } }
    $state = $status.State
    $where = if ($state.OwnedBy) { '{0}, owned by {1}' -f $state.Route, $state.OwnedBy } elseif ($state.Route) { 'line {0} ({1})' -f $state.Line, $state.Route } else { 'no line of the flow' }
    $name = $Task
    if ($Task -ceq 'next') {
        if (!$state.Next) { throw ('DevWorkflowNothingNext: nothing runs as is on {0}.' -f $where) }
        $name = $state.Next
    }
    $entry = @($state.Tasks | Where-Object { $_.Name -ceq $name })
    if (!$entry.Count) {
        if (!$status.Flow.Tasks.Contains($name) -or @($status.Flow.Tasks.Keys) -cnotcontains $name) { throw ('WorkflowTaskUnknown: ' + $name) }
        throw ('DevWorkflowTaskNotOnLine: {0} is not a task of {1}.' -f $name, $where)
    }
    if ($entry[0].State -ceq 'NotApplicable') { throw ('DevWorkflowTaskNotApplicable: {0}: {1}' -f $name, $entry[0].Reason) }
    if ($entry[0].State -ceq 'Blocked') { throw ('DevWorkflowTaskBlocked: {0} {1}, and no main checkout was found.' -f $name, $entry[0].Reason) }
    $resolution = @{ Flow = $status.Flow; Fact = $status.Fact; FlowData = $status.FlowData; UnobservedFact = $status.Unobserved }
    $route = Resolve-QuietWorkflowRoute @resolution
    # A task bound to the main checkout runs there, its scripts included, whichever worktree was observed.
    $root = if ($status.Flow.Tasks[$name].From -ceq 'main') { $status.MainRoot } else { $status.WorkspaceRoot }
    $given = $Parameter
    $variant = $Workspace
    if ($null -ne $Console) {
        # The views of the task come first: they are what the person reads before answering.
        foreach ($view in @($status.Flow.Tasks[$name].Steps | Where-Object { $_.Keyword -ceq 'Show' } | ForEach-Object { [string]$_.Target } | Select-Object -Unique)) {
            Write-QuietWorkflowNote -Console $Console -Line @(Get-QuietDevWorkflowView -Runtime $Runtime -Status $status -Name $view)
        }
        if ($Console.Interactive) {
            $answers = Request-QuietWorkflowTaskInput -Console $Console -Flow $status.Flow -Task $name -Fact $status.Fact -Route $route -Parameter $Parameter -Variant $Workspace -FlowData $status.FlowData -WorkingDirectory $root
            $given = $answers.Values
            $variant = $answers.Variant
        }
    }
    $plan = Resolve-QuietWorkflowTask @resolution -Task $name -Route $route -Parameter $given -Variant $variant
    $scripts = [IO.Path]::Combine($root, 'scripts')
    $run = @{
        Runtime = $Runtime; Plan = $plan; WorkingDirectory = $root; Authorize = $Authorize; Typed = $Typed; Console = $Console
        LogDirectory = [IO.Path]::Combine($root, '.tmp', 'dev',('{0:yyyyMMdd-HHmmss}-{1}-{2}' -f [datetime]::UtcNow, $name, [guid]::NewGuid().ToString('N').Substring(0, 6)))
    }
    if ([IO.Directory]::Exists($scripts)) { $run['ScriptRoot'] = $scripts }
    if ($OnStep) { $run['OnStep'] = $OnStep }
    if ($OnLine) { $run['OnLine'] = $OnLine }
    # The preference does not cross into another module by itself: the preview is passed on.
    $result = Invoke-QuietWorkflowPlan @run -WhatIf:$WhatIfPreference
    [pscustomobject]@{ Task = $name; Status = $status; Plan = $plan; Run = $result }
}

function Get-QuietDevWorkflowView {
    <#
    .SYNOPSIS
    Renders one view of the flow as plain lines: what a person reads before a task runs.
    .DESCRIPTION
    Pending lists the paths that a commit would take, and Commits the commits ahead of the delivery branch;
    both are read from the repository, read-only, and show at most Limit entries, saying how many are left
    out. A view whose facts are not observed says so and shows nothing else.
    .PARAMETER Runtime
    Runtime object carrying Bootstrap.Quiet.
    .PARAMETER Status
    Result of Get-QuietDevWorkflowStatus.
    .PARAMETER Name
    Pending, Commits, Checks or ReleasePlan.
    .PARAMETER Limit
    Number of entries shown.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Runtime,
        [Parameter(Mandatory)][object]$Status,
        [Parameter(Mandatory)][string]$Name,
        [ValidateRange(1, 500)][int]$Limit = 20
    )
    $bounded = {
        param($title, $entries)
        $all = @($entries)
        '{0}: {1}' -f $title, $all.Count
        foreach ($entry in @($all | Select-Object -First $Limit)) { '  ' + $entry }
        if ($all.Count -gt $Limit) { '  ... and {0} more' -f ($all.Count - $Limit) }
    }
    switch -CaseSensitive ($Name) {
        'Pending' {
            $lines = (Invoke-QuietDevWorkflowGit -Runtime $Runtime -WorkingDirectory $Status.WorkspaceRoot -ArgumentList '--no-optional-locks', 'status', '--porcelain=v1', '--untracked-files=all').Lines
            return & $bounded 'pending paths' @($lines | Where-Object { $_ })
        }
        'Commits' {
            if (!$Status.Fact.Base -or !$Status.Fact.Head) { return 'commits ahead: not observed' }
            $lines = (Invoke-QuietDevWorkflowGit -Runtime $Runtime -WorkingDirectory $Status.WorkspaceRoot -ArgumentList 'log', '--format=%h %s', ($Status.Fact.Base + '..' + $Status.Fact.Head)).Lines
            return & $bounded 'commits ahead' @($lines | Where-Object { $_ })
        }
        'Checks' { return 'checks: not observed' }
        'ReleasePlan' { return 'release plan: not observed' }
        default { throw ('DevWorkflowViewUnknown: ' + $Name) }
    }
}

function Invoke-QuietDevWorkflowBoard {
    <#
    .SYNOPSIS
    Runs the board of the Quietly flow on a console: the status, a task chosen by the person, its result, again.
    .DESCRIPTION
    Each round observes the repository, shows its status and offers the tasks of the line that can be named:
    those that are ready, that need an authorization, or whose condition could not be judged. The chosen
    task runs once, through Invoke-QuietDevWorkflow with the same console, so its questions and its
    authorization are asked there. A task that is refused or that fails is reported, and the board goes on.
    "refresh" observes again; "quit" ends the board. Returns the result of every task that was started.
    .PARAMETER Runtime
    Runtime object carrying Bootstrap.Quiet, and the workspace when none is given.
    .PARAMETER Console
    Interactive console.
    .PARAMETER WorkspaceRoot
    Repository to work in. Defaults to Bootstrap.WorkspaceRoot.
    .PARAMETER MaxRounds
    Number of rounds after which the board ends by itself.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object]$Runtime,
        [Parameter(Mandatory)][object]$Console,
        [string]$WorkspaceRoot,
        [ValidateRange(1, 10000)][int]$MaxRounds = 1000
    )
    if (!$Console.Interactive) { throw 'DevWorkflowBoardNeedsPerson: the board asks, and this console cannot.' }
    $results = [Collections.Generic.List[object]]::new()
    for ($round = 1; $round -le $MaxRounds; $round++) {
        $status = Get-QuietDevWorkflowStatus -Runtime $Runtime -WorkspaceRoot $WorkspaceRoot
        Write-QuietWorkflowNote -Console $Console -Line @(Format-QuietDevWorkflowStatus -Status $status)
        $labels = [ordered]@{}
        foreach ($task in $status.State.Tasks) {
            if ($task.State -cnotin @('Ready', 'NeedsAuthorization', 'Unknown')) { continue }
            $labels[[string]$task.Name] = [string]$task.Help
        }
        $labels['refresh'] = 'Observe the repository again.'
        $labels['quit'] = 'Leave the board.'
        $default = if ($status.State.Next) { [string]$status.State.Next } else { 'quit' }
        $chosen = (Read-QuietWorkflowAnswer -Console $Console -Request (New-QuietWorkflowRequest -Kind Select -Name Task -Title 'What next?' -Choice @($labels.Keys) -Label $labels -Default $default)).Value
        if ($chosen -ceq 'quit') { break }
        if ($chosen -ceq 'refresh') { continue }
        try {
            # The preference does not cross into another module by itself: the preview is passed on.
            $result = Invoke-QuietDevWorkflow -Runtime $Runtime -Task $chosen -WorkspaceRoot $status.WorkspaceRoot -Console $Console -WhatIf:$WhatIfPreference
            $results.Add($result)
            Write-QuietWorkflowNote -Console $Console -Line @(Format-QuietDevWorkflowRun -Result $result)
        } catch {
            $message = [string]$_.Exception.Message
            # A coded refusal is an answer of the flow; anything else is a fault of the board and stops it.
            if ($message -cnotmatch '\A[A-Z][A-Za-z0-9]+: ') { throw }
            Write-QuietWorkflowNote -Console $Console -Line ('refused: ' + $message)
        }
    }
    $results.ToArray()
}

function Format-QuietDevWorkflowRun {
    <#
    .SYNOPSIS
    Renders the result of a task as plain lines: each step, its state, and the end of what a failed step wrote.
    .PARAMETER Result
    Result of Invoke-QuietDevWorkflow for a task.
    .PARAMETER TailLines
    Number of last lines shown for a step that failed.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Result, [ValidateRange(0, 200)][int]$TailLines = 10)
    if ($null -eq $Result.Run) { return }
    $labels = @{ Planned = 'planned'; Succeeded = 'succeeded'; Failed = 'failed'; NotRun = 'not run'; Declined = 'declined'; Running = 'running' }
    'task {0}: {1}' -f $Result.Task, $labels[$Result.Run.State]
    if ($Result.Run.State -ceq 'Planned') {
        if ($Result.Plan.Authorize) { '  needs authorization: ' + $Result.Plan.Authorize }
        if ($Result.Plan.Typed) { '  needs typing in full: ' + $Result.Plan.Typed }
    }
    foreach ($step in $Result.Run.Steps) {
        ('  {0} {1,-9} {2} {3}' -f $step.Index, $labels[$step.State], $step.Target, (@($step.Arguments | ForEach-Object { [string]$_ }) -join ' ')).TrimEnd()
        if ($step.State -cne 'Failed') { continue }
        '      outcome: ' + (@($step.Outcome) + @($step.ErrorCodes) -join ' ')
        foreach ($line in @($step.Tail | Select-Object -Last $TailLines)) { '      | ' + $line }
        if ($step.LogFile) { '      log: ' + $step.LogFile }
    }
}

function Format-QuietDevWorkflowStatus {
    <#
    .SYNOPSIS
    Renders a status as plain lines: where the repository stands, each task of the line, and the next one.
    .PARAMETER Status
    Result of Get-QuietDevWorkflowStatus.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Status)
    $fact = $Status.Fact
    $state = $Status.State
    $on = if ($fact.Branch) { 'branch ' + $fact.Branch } elseif ($fact.Tag) { 'tag ' + $fact.Tag } else { 'a detached head' }
    $head = if ($fact.Head) { $fact.Head.Substring(0, 8) } else { 'no commit' }
    '{0} flow on {1} at {2}, {3} checkout' -f $state.Flow, $on, $head, $Status.Place
    $pending = @(foreach ($name in 'Changed', 'Unmerged', 'Untracked') { if ($Status.Pending.$name) { '{0} {1}' -f $Status.Pending.$name, $name.ToLowerInvariant() } })
    $parts = @($(if ($pending.Count) { $pending -join ', ' } else { 'clean' }))
    if ($fact.Operation) { $parts += $fact.Operation + ' in progress' }
    if ($null -ne $fact.Ahead) { $parts += '{0} ahead, {1} behind' -f $fact.Ahead, $fact.Behind }
    'tree: ' + ($parts -join '; ')
    if (!$state.Route) { 'route: none, no line of the flow claims this place' }
    elseif ($state.OwnedBy) { 'route: {0}, owned by {1}' -f $state.Route, $state.OwnedBy }
    else { 'route: {0}, line {1}' -f $state.Route, $state.Line }
    $labels = @{ Ready = 'ready'; NeedsAuthorization = 'needs authorization'; NotApplicable = 'not applicable'; Blocked = 'blocked'; Unknown = 'unknown' }
    foreach ($task in $state.Tasks) {
        $detail = switch -CaseSensitive ($task.State) {
            'Ready' { $task.Help }
            'NeedsAuthorization' { $task.Reason + ': ' + $task.Help }
            'NotApplicable' { $null }
            default { $task.Reason }
        }
        ('  {0,-8} {1,-19} {2}' -f $task.Name, $labels[$task.State], $detail).TrimEnd()
    }
    if ($state.Tasks.Count) { 'next: ' + $(if ($state.Next) { $state.Next } else { 'nothing runs without an authorization or an observation' }) }
    if ($Status.Unobserved.Count) { 'not observed: ' + ($Status.Unobserved -join ', ') }
    $core = @($Status.Build.Modules | Where-Object { $_.Name -ceq 'Quietly' } | Select-Object -First 1)
    if ($core.Count) { 'build: {0} {1} ({2})' -f $core[0].Name, $core[0].Version, $Status.Build.Source }
}

Export-ModuleMember -Function 'Get-QuietDevWorkflowDefinition','Get-QuietDevWorkflow','Get-QuietDevWorkflowFlowData','ConvertFrom-QuietDevWorkflowGitStatus','Get-QuietDevWorkflowFact','Get-QuietDevWorkflowStatus','Format-QuietDevWorkflowStatus','Invoke-QuietDevWorkflow','Format-QuietDevWorkflowRun','Get-QuietDevWorkflowView','Invoke-QuietDevWorkflowBoard' -Alias @() -Cmdlet @() -Variable @()
