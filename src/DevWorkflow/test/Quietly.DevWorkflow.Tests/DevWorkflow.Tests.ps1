#requires -Version 7.7
Set-StrictMode -Version Latest

function Assert-QuietDevWorkflowEqual {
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

function Get-QuietDevWorkflowTestRoute {
    <#
    .SYNOPSIS
    Returns the routes of a flow whose condition holds for the given facts.
    .PARAMETER Flow
    Loaded flow.
    .PARAMETER Fact
    Facts: Kind, Branch and Tag.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Flow, [Parameter(Mandatory)][hashtable]$Fact)
    $facts = [pscustomobject]@{ Kind = $Fact['Kind']; Branch = $Fact['Branch']; Tag = $Fact['Tag'] }
    $variables = [psvariable[]]@([psvariable]::new('Fact', $facts))
    @($Flow.Routes | Where-Object { [bool]@($_.When.InvokeWithContext($null, $variables))[0] })
}

function Get-QuietDevWorkflowCases {
    <#
    .SYNOPSIS
    Returns the cases of the Quietly development flow: its description, its routes and its Ref keyword.
    .PARAMETER RootDirectory
    Directory owned by the test run.
    .PARAMETER WorkspaceRoot
    Quietly checkout providing the imported modules and the scripts that the flow runs.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RootDirectory, [Parameter(Mandatory)][string]$WorkspaceRoot)
    $cases = [ordered]@{}

    $cases['the Quietly description is valid against the scripts of the checkout'] = {
        $root = [IO.Path]::GetFullPath($WorkspaceRoot)
        $definition = Get-QuietDevWorkflowDefinition -WorkspaceRoot $WorkspaceRoot
        Assert-QuietDevWorkflowEqual $definition['Path'] ([IO.Path]::Combine($root, 'src', 'DevWorkflow', 'src', 'Quietly.DevWorkflow', 'Quietly.workflow.ps1')) 'description path'
        Assert-QuietDevWorkflowEqual $definition['ScriptRoot'] ([IO.Path]::Combine($root, 'scripts')) 'script directory'
        $default = Get-QuietDevWorkflowDefinition
        Assert-QuietDevWorkflowEqual $default['ScriptRoot'] $definition['ScriptRoot'] 'default script directory'
        $check = Test-QuietWorkflow @definition
        if (!$check.Valid) { throw ('The description has violations: ' + (($check.Violations | ForEach-Object { $_.Code + '@' + $_.Line }) -join ', ')) }
        # Away from a checkout there is no script directory: the description still loads, its Run targets unchecked.
        $elsewhere = Get-QuietDevWorkflowDefinition -WorkspaceRoot $RootDirectory
        if ($elsewhere.ContainsKey('ScriptRoot')) { throw 'A workspace without scripts gives no script directory.' }
        Assert-QuietDevWorkflowEqual (Get-QuietDevWorkflow -WorkspaceRoot $RootDirectory).Name 'Quietly' 'flow away from a checkout'
        $keywords = @(Get-Command -Name Flow, Task, Line, Route, Run, Exec, Ask, Show, Git, Ref -CommandType Alias, Function -ErrorAction Ignore | Where-Object { $_.Source -cin @('Quietly.Workflow', 'Quietly.DevWorkflow') })
        Assert-QuietDevWorkflowEqual $keywords.Count 0 'keywords that the modules add to the session'
    }

    $cases['the flow declares its tasks, lines and authorizations'] = {
        $flow = Get-QuietDevWorkflow -WorkspaceRoot $WorkspaceRoot
        Assert-QuietDevWorkflowEqual $flow.Name 'Quietly' 'flow name'
        Assert-QuietDevWorkflowEqual ($flow.Settings['Remote'] + '/' + $flow.Settings['Delivery']) 'origin/develop' 'remote and delivery branch'
        Assert-QuietDevWorkflowEqual @($flow.Tasks.Keys) @('start', 'prepare', 'check', 'commit', 'plan', 'push', 'open', 'watch', 'merge', 'finish', 'release', 'tag') 'tasks'
        $authorizations = @{ start = 'SwitchBranch'; push = 'Push'; open = 'OpenPullRequest'; watch = 'FollowCi'; merge = 'Merge'; finish = 'DeleteWorktree'; release = 'Release'; tag = 'Tag' }
        foreach ($task in $flow.Tasks.Values) {
            Assert-QuietDevWorkflowEqual $task.Authorize $authorizations[$task.Name] ('authorization of ' + $task.Name)
            if (!$task.Help) { throw ('Task ' + $task.Name + ' has no help.') }
        }
        Assert-QuietDevWorkflowEqual @($flow.Tasks.Values | Where-Object { $_.Typed } | ForEach-Object { $_.Name }) @('merge', 'release', 'tag') 'tasks authorized by typing the target'
        Assert-QuietDevWorkflowEqual @($flow.Tasks.Values | Where-Object { $_.From } | ForEach-Object { $_.Name + ':' + $_.From }) @('merge:main', 'finish:main') 'tasks bound to the main checkout'
        Assert-QuietDevWorkflowEqual @($flow.Lines.Keys) @('work', 'delivery', 'observe') 'lines'
        Assert-QuietDevWorkflowEqual @($flow.Lines['work']) @('start', 'prepare', 'check', 'commit', 'plan', 'push', 'open', 'watch', 'merge', 'finish') 'line work'
        Assert-QuietDevWorkflowEqual @($flow.Lines['delivery']) @('start', 'release', 'tag') 'line delivery'
        Assert-QuietDevWorkflowEqual @($flow.Lines['observe']) @('check') 'line observe'
        # Independent of the table above: what .agents/conduct.md lists under "Ask first" never runs unauthorized.
        $askFirst = @('Start-QuietWorkBranch.ps1', 'Push-Workspace.ps1', 'New-PullRequest.ps1', 'Watch-GitHubRun.ps1', 'Merge-PullRequest.ps1', 'Invoke-QuietRelease.ps1', 'New-QuietPreviewTag.ps1')
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($task in $flow.Tasks.Values) {
            foreach ($step in $task.Steps) {
                $guarded = ($step.Keyword -ceq 'Run' -and $step.Target -cin $askFirst) -or $step.Keyword -ceq 'Git'
                if ($guarded -and !$task.Authorize) { throw ('Task ' + $task.Name + ' runs ' + $step.Target + ' without an authorization.') }
                if ($step.Keyword -ceq 'Run') { $null = $seen.Add($step.Target) }
            }
        }
        foreach ($script in $askFirst) { if (!$seen.Contains($script)) { throw ('The flow no longer runs ' + $script + ': review this list.') } }
        # On the delivery branch and on a tag, nothing edits, commits or pushes.
        foreach ($line in 'delivery', 'observe') {
            $forbidden = @($flow.Lines[$line] | Where-Object { $_ -cin @('prepare', 'commit', 'plan', 'push', 'open', 'watch', 'merge', 'finish') })
            if ($forbidden.Count) { throw ('Line ' + $line + ' holds ' + ($forbidden -join ',')) }
        }
    }

    $cases['each branch kind reaches one line and one workspace, release is owned, anything else reaches none'] = {
        Import-Module ([IO.Path]::Combine($WorkspaceRoot, 'scripts/lib/WorkBranch.psm1')) -DisableNameChecking -ErrorAction Stop
        $flow = Get-QuietDevWorkflow -WorkspaceRoot $WorkspaceRoot
        $kinds = @(Get-QuietWorkBranchKinds)
        if ($kinds.Count -lt 5) { throw 'The work branch kinds of the repository could not be read.' }
        $worktree = @('feature', 'companion')
        foreach ($kind in $kinds) {
            $routes = @(Get-QuietDevWorkflowTestRoute -Flow $flow -Fact @{ Kind = $kind; Branch = "$kind/some-work" })
            Assert-QuietDevWorkflowEqual $routes.Count 1 "routes of kind $kind"
            Assert-QuietDevWorkflowEqual $routes[0].Line 'work' "line of kind $kind"
            Assert-QuietDevWorkflowEqual $routes[0].Set['Workspace'] $(if ($kind -cin $worktree) { 'worktree' } else { 'checkout' }) "workspace of kind $kind"
        }
        $release = @(Get-QuietDevWorkflowTestRoute -Flow $flow -Fact @{ Kind = 'release'; Branch = 'release/core-0.3.0' })
        Assert-QuietDevWorkflowEqual ($release.Count.ToString() + '|' + $release[0].Line + '|' + $release[0].OwnedBy) '1||Invoke-QuietRelease.ps1' 'release branch'
        $delivery = @(Get-QuietDevWorkflowTestRoute -Flow $flow -Fact @{ Branch = 'develop' })
        Assert-QuietDevWorkflowEqual ($delivery.Count.ToString() + '|' + $delivery[0].Line) '1|delivery' 'delivery branch'
        $tag = @(Get-QuietDevWorkflowTestRoute -Flow $flow -Fact @{ Tag = 'core/v0.2.0-preview1' })
        Assert-QuietDevWorkflowEqual ($tag.Count.ToString() + '|' + $tag[0].Line) '1|observe' 'module tag'
        foreach ($nowhere in @{ Kind = 'Feature'; Branch = 'Feature/x' }, @{ Kind = 'wip'; Branch = 'wip/x' }, @{ Branch = 'main' }, @{ Branch = 'Develop' }, @{ Branch = 'develop2' }, @{ Tag = 'v1.0.0' }, @{ Tag = 'core/1.0.0' }, @{ }) {
            $routes = @(Get-QuietDevWorkflowTestRoute -Flow $flow -Fact $nowhere)
            if ($routes.Count) { throw ('No route was expected for ' + ($nowhere | ConvertTo-Json -Compress) + ', got ' + $routes[0].Name) }
        }
        # Property: whatever the situation, at most one route claims it, and a work branch kind is always claimed.
        $seed = 20270104
        $random = [Random]::new($seed)
        $pool = @($kinds) + @('release', 'wip', 'Fix', 'docs', '')
        for ($iteration = 0; $iteration -lt 200; $iteration++) {
            $fact = switch ($random.Next(0, 3)) {
                0 { $kind = $pool[$random.Next(0, $pool.Count)]; @{ Kind = $(if ($kind) { $kind } else { $null }); Branch = $kind + '/n' + $random.Next(0, 99) } }
                1 { @{ Branch = @('develop', 'main', 'develop ', 'DEVELOP')[$random.Next(0, 4)] } }
                2 { @{ Tag = @('core', 'git', '')[$random.Next(0, 3)] + @('/v', '/', 'v')[$random.Next(0, 3)] + $random.Next(0, 9) } }
            }
            $routes = @(Get-QuietDevWorkflowTestRoute -Flow $flow -Fact $fact)
            if ($routes.Count -gt 1) { throw ("seed $seed iteration ${iteration}: several routes claim " + ($fact | ConvertTo-Json -Compress)) }
            if ($fact['Kind'] -cin $kinds -and $routes.Count -ne 1) { throw ("seed $seed iteration ${iteration}: no route for kind " + $fact['Kind']) }
        }
    }

    $cases['a malformed Ref is refused by its code, and a well-formed one becomes one route'] = {
        $definition = Get-QuietDevWorkflowDefinition -WorkspaceRoot $WorkspaceRoot
        $directory = [IO.Path]::Combine($RootDirectory, 'refs')
        [void][IO.Directory]::CreateDirectory($directory)
        $load = {
            param([string]$Ref)
            $path = [IO.Path]::Combine($directory, [guid]::NewGuid().ToString('N') + '.workflow.ps1')
            [IO.File]::WriteAllText($path, "Set-StrictMode -Version Latest`nFlow Probe {`nTask a { Show Pending }`nLine l a`n$Ref`n}`n", [Text.UTF8Encoding]::new($false))
            $probe = $definition.Clone()
            $probe['Path'] = $path
            Import-QuietWorkflow @probe
        }
        foreach ($entry in @(
                @{ Ref = 'Ref fix -Line l'; Name = 'kind fix'; Workspace = 'checkout' }
                @{ Ref = 'Ref fix, doc -Line l -Workspace worktree'; Name = 'kind fix,doc'; Workspace = 'worktree' }
                @{ Ref = 'Ref -Branch develop -Line l'; Name = 'branch develop'; Workspace = 'checkout' }
                @{ Ref = "Ref -Tag '*/v*' -Line l"; Name = 'tag */v*'; Workspace = 'checkout' }
                @{ Ref = 'Ref release -OwnedBy Someone'; Name = 'kind release'; Workspace = 'checkout'; OwnedBy = 'Someone' }
            )) {
            $flow = & $load $entry.Ref
            Assert-QuietDevWorkflowEqual $flow.Routes.Count 1 ('routes of ' + $entry.Ref)
            $route = $flow.Routes[0]
            Assert-QuietDevWorkflowEqual ($route.Name + '|' + $route.Line + '|' + $route.OwnedBy + '|' + $route.Set['Workspace']) ($entry.Name + '|' + $(if ($entry['OwnedBy']) { '' } else { 'l' }) + '|' + $entry['OwnedBy'] + '|' + $entry.Workspace) ('route of ' + $entry.Ref)
        }
        foreach ($bad in 'Ref', 'Ref fix', 'Ref -Line l', 'Ref fix -Line l -OwnedBy x', 'Ref fix -Branch develop -Line l', 'Ref -Branch a -Tag b -Line l', 'Ref fix -Line l -Workspace attic',
            'Ref fix -Line l -Workspace Checkout', 'Ref fix -OwnedBy x -Workspace checkout', 'Ref fix -Line l extra', 'Ref Fix -Line l', "Ref 'fix it' -Line l", 'Ref fix -Line l -Line l', 'Ref fix -Line l -Branch', 'Ref fix -line l') {
            $refused = $null
            try { $null = & $load $bad } catch { $refused = $_.Exception.Message }
            if ($refused -cnotlike 'DevWorkflowRefInvalid: *') { throw ('<{0}> must be refused as DevWorkflowRefInvalid, got <{1}>' -f $bad, $refused) }
        }
        # Fuzz: any sequence of Ref words either becomes exactly one route or is refused under a code.
        $words = @('fix', 'doc', 'fix, doc', 'Fix', '-Line', 'l', '-Line l', '-Workspace', 'checkout', 'worktree', '-Branch', 'develop', '-Tag', "'*/v*'", '-OwnedBy', 'Someone', 'nope', '7')
        $templates = @(@('fix', '-Line', 'l'), @('fix, doc', '-Line', 'l', '-Workspace', 'worktree'), @('-Branch', 'develop', '-Line', 'l'), @('-Tag', "'*/v*'", '-Line', 'l'), @('fix', '-OwnedBy', 'Someone'))
        $seed = 20270105
        $random = [Random]::new($seed)
        $outcomes = @{ Loaded = 0; Refused = 0 }
        for ($iteration = 0; $iteration -lt 150; $iteration++) {
            # Half of the sequences start from a well-formed Ref with at most one word dropped or inserted.
            $sequence = [Collections.Generic.List[string]]::new()
            if ($random.Next(0, 2)) {
                $sequence.AddRange([string[]]$templates[$random.Next(0, $templates.Count)])
                switch ($random.Next(0, 3)) {
                    0 { $sequence.RemoveAt($random.Next(0, $sequence.Count)) }
                    1 { $sequence.Insert($random.Next(0, $sequence.Count + 1), $words[$random.Next(0, $words.Count)]) }
                }
            } else {
                foreach ($word in 1..$random.Next(1, 6)) { $sequence.Add($words[$random.Next(0, $words.Count)]) }
            }
            $ref = 'Ref ' + ($sequence -join ' ')
            $refused = $null
            $flow = $null
            try { $flow = & $load $ref } catch { $refused = $_.Exception.Message }
            if ($refused) {
                if ($refused -cnotmatch '\A(?:DevWorkflowRefInvalid|WorkflowInvalid): ') { throw ("seed $seed iteration ${iteration}: <$ref> failed without a code: $refused") }
                $outcomes.Refused++
            } else {
                $route = @($flow.Routes)
                if ($route.Count -ne 1 -or [bool]$route[0].Line -eq [bool]$route[0].OwnedBy -or $route[0].Set['Workspace'] -cnotin @('checkout', 'worktree')) { throw ("seed $seed iteration ${iteration}: <$ref> loaded a malformed route") }
                $outcomes.Loaded++
            }
        }
        if (!$outcomes.Loaded -or !$outcomes.Refused) { throw ('The fuzz must reach both outcomes: ' + ($outcomes | ConvertTo-Json -Compress)) }
    }

    $cases['the tasks of the flow resolve into the expected script and git calls'] = {
        $flow = Get-QuietDevWorkflow -WorkspaceRoot $WorkspaceRoot
        $data = Get-QuietDevWorkflowFlowData -Flow $flow
        Assert-QuietDevWorkflowEqual $data.Kinds @('feature', 'companion', 'fix', 'chore', 'doc') 'kinds that have a line'
        Assert-QuietDevWorkflowEqual @($data.Kinds | ForEach-Object { $data.Workspaces[$_] }) @('worktree', 'worktree', 'checkout', 'checkout', 'checkout') 'workspace of each kind'
        $fact = [pscustomobject]@{
            Branch = 'fix/dotenv'; Kind = 'fix'; Name = 'dotenv'; Detached = $false; Tag = $null; Head = ('a' * 40); Base = ('b' * 40); Dirty = $true; Conflicted = $false
            Operation = $null; Ahead = 2; Behind = 0; InWorktree = $true; WorktreeRoot = 'C:/work/dotenv'; Prepared = $true
            PullRequest = [pscustomobject]@{ Number = 42; State = 'OPEN'; Head = ('a' * 40) }; Checks = 'Green'; RunId = '777'; Modules = @('Quietly', 'Quietly.Git'); NextVersion = '0.3.0'
        }
        $route = Resolve-QuietWorkflowRoute -Flow $flow -Fact $fact -FlowData $data
        Assert-QuietDevWorkflowEqual $route.Name 'kind fix,chore,doc' 'route of the sample branch'
        $table = @(
            @{ Task = 'start'; Parameter = @{ Kind = 'fix'; Name = 'dotenv' }; Variant = 'checkout'; Steps = @('Run Start-QuietWorkBranch.ps1 [-Kind|fix|-Name|dotenv]') }
            @{ Task = 'start'; Parameter = @{ Kind = 'feature'; Name = 'dev-flow' }; Variant = 'worktree'; Steps = @('Exec git [fetch|--no-tags|origin|develop]', 'Exec git [worktree|add|--no-track|-b|feature/dev-flow|../QuietCli.PoSh.worktrees/dev-flow|origin/develop]') }
            @{ Task = 'start'; Parameter = @{ Kind = 'companion'; Name = 'jq'; Root = 'D:/w/jq' }; Variant = 'worktree'; Steps = @('Exec git [fetch|--no-tags|origin|develop]', 'Exec git [worktree|add|--no-track|-b|companion/jq|D:/w/jq|origin/develop]') }
            @{ Task = 'prepare'; Steps = @('Run Initialize-Workspace.ps1 [-Restore]', 'Run Initialize-TestTools.ps1 []', 'Run Build-Workspace.ps1 []') }
            @{ Task = 'check'; Steps = @('Run Invoke-WorkspaceChecks.ps1 []') }
            @{ Task = 'commit'; Parameter = @{ Message = 'Read duplicate keys' }; Steps = @('Run Commit-Workspace.ps1 [-Message|Read duplicate keys]'); Shows = 'Pending' }
            @{ Task = 'commit'; Parameter = @{ Message = 'm'; CoAuthoredBy = 'Someone <s@example.invalid>' }; Steps = @('Run Commit-Workspace.ps1 [-Message|m|-CoAuthoredBy|Someone <s@example.invalid>]'); Shows = 'Pending' }
            @{ Task = 'plan'; Steps = @('Run New-CiImpactPlan.ps1 [-Base|' + ('b' * 40) + '|-Revision|' + ('a' * 40) + ']') }
            @{ Task = 'push'; Steps = @('Run Push-Workspace.ps1 [-Branch|fix/dotenv]'); Shows = 'Commits'; Authorize = 'Push' }
            @{ Task = 'push'; Parameter = @{ CommentFile = 'artifacts/note.md' }; Steps = @('Run Push-Workspace.ps1 [-Branch|fix/dotenv|-PrCommentBodyFile|artifacts/note.md]'); Shows = 'Commits'; Authorize = 'Push' }
            @{ Task = 'open'; Parameter = @{ Title = 'Read duplicate keys'; BodyFile = 'artifacts/pr.md' }; Steps = @('Run New-PullRequest.ps1 [-Title|Read duplicate keys|-BodyFile|artifacts/pr.md]'); Authorize = 'OpenPullRequest' }
            @{ Task = 'watch'; Steps = @('Run Watch-GitHubRun.ps1 [-RunId|777]'); Authorize = 'FollowCi' }
            @{ Task = 'watch'; Parameter = @{ RunId = '9' }; Steps = @('Run Watch-GitHubRun.ps1 [-RunId|9]'); Authorize = 'FollowCi' }
            @{ Task = 'merge'; Steps = @('Run Merge-PullRequest.ps1 [-PullRequest|42|-ExpectedHead|' + ('a' * 40) + ']'); Shows = 'Checks'; Authorize = 'Merge'; Typed = '42' }
            @{ Task = 'finish'; Steps = @('Exec git [worktree|remove|C:/work/dotenv]'); Authorize = 'DeleteWorktree' }
            @{ Task = 'release'; Parameter = @{ Module = @('Quietly.Git') }; Steps = @('Run Invoke-QuietRelease.ps1 [-Module|Quietly.Git|-Version|0.3.0|-NextPreview|-Merge]'); Shows = 'ReleasePlan'; Authorize = 'Release'; Typed = '0.3.0' }
            @{ Task = 'tag'; Parameter = @{ Version = '0.3.0-preview2' }; Steps = @('Run New-QuietPreviewTag.ps1 [-Version|0.3.0-preview2]'); Authorize = 'Tag'; Typed = '0.3.0-preview2' }
        )
        $resolved = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($entry in $table) {
            $given = if ($entry['Parameter']) { $entry['Parameter'] } else { @{} }
            $plan = Resolve-QuietWorkflowTask -Flow $flow -Task $entry.Task -Fact $fact -Route $route -FlowData $data -Parameter $given
            $label = $entry.Task + ' ' + ($given | ConvertTo-Json -Compress)
            Assert-QuietDevWorkflowEqual @($plan.Steps | ForEach-Object { $_.Keyword + ' ' + $_.Target + ' [' + (($_.Arguments | ForEach-Object { [string]$_ }) -join '|') + ']' }) $entry.Steps ('steps of ' + $label)
            Assert-QuietDevWorkflowEqual $plan.Variant $entry['Variant'] ('variant of ' + $label)
            Assert-QuietDevWorkflowEqual ($plan.Shows -join ',') ([string]$entry['Shows']) ('views of ' + $label)
            Assert-QuietDevWorkflowEqual $plan.Typed $entry['Typed'] ('typed target of ' + $label)
            if ($entry.ContainsKey('Authorize')) { Assert-QuietDevWorkflowEqual $plan.Authorize $entry['Authorize'] ('authorization of ' + $label) }
            $null = $resolved.Add($entry.Task)
        }
        Assert-QuietDevWorkflowEqual @($flow.Tasks.Keys | Where-Object { !$resolved.Contains($_) }) @() 'tasks that the table does not resolve'
        # What a task cannot work out is asked, never guessed.
        foreach ($entry in @{ Task = 'start'; Missing = 'Kind, Name, Workspace' }, @{ Task = 'start'; Parameter = @{ Kind = 'release'; Name = 'x' }; Missing = 'Workspace' }, @{ Task = 'commit'; Missing = 'Message' },
            @{ Task = 'open'; Missing = 'Title, BodyFile' }, @{ Task = 'release'; Missing = 'Module' }, @{ Task = 'tag'; Missing = 'Version' }) {
            $given = if ($entry['Parameter']) { $entry['Parameter'] } else { @{} }
            $refused = $null
            try { $null = Resolve-QuietWorkflowTask -Flow $flow -Task $entry.Task -Fact $fact -Route $route -FlowData $data -Parameter $given } catch { $refused = $_.Exception.Message }
            Assert-QuietDevWorkflowEqual $refused ('WorkflowParameterMissing: {0} needs {1}' -f $entry.Task, $entry.Missing) ('missing input of ' + $entry.Task)
        }
        $state = Get-QuietWorkflowState -Flow $flow -Fact $fact -Place 'worktree' -FlowData $data
        Assert-QuietDevWorkflowEqual @($state.Tasks | ForEach-Object { $_.Name + '=' + $_.State }) @('start=NeedsAuthorization', 'prepare=NotApplicable', 'check=Ready', 'commit=Ready', 'plan=Ready', 'push=NeedsAuthorization', 'open=NotApplicable', 'watch=NotApplicable', 'merge=Blocked', 'finish=Blocked') 'states of the sample branch'
        Assert-QuietDevWorkflowEqual $state.Next 'check' 'next task of the sample branch'
    }

    $cases['the Git keyword expands to a git call'] = {
        $definition = Get-QuietDevWorkflowDefinition -WorkspaceRoot $WorkspaceRoot
        Assert-QuietDevWorkflowEqual @($definition.Dialect.Keys | Sort-Object) @('Git', 'Ref') 'dialect keywords'
        Assert-QuietDevWorkflowEqual ($definition.Dialect['Git']['Level'] + '/' + $definition.Dialect['Ref']['Level']) 'Task/Flow' 'dialect levels'
        $expansion = & $definition.Dialect['Git']['Expand'] @('worktree', 'remove', 'some folder')
        Assert-QuietDevWorkflowEqual $expansion['Keyword'] 'Exec' 'expanded keyword'
        Assert-QuietDevWorkflowEqual @($expansion['Arguments']) @('git', 'worktree', 'remove', 'some folder') 'expanded arguments'
        Assert-QuietDevWorkflowEqual @((& $definition.Dialect['Git']['Expand'] @())['Arguments']) @('git') 'no argument'
        Assert-QuietDevWorkflowEqual ($definition['VariantName'] + ':' + ($definition['Variant'] -join ',')) 'Workspace:checkout,worktree' 'variants'
        foreach ($list in 'Fact', 'View', 'Authorization') {
            $values = @($definition[$list])
            if (!$values.Count -or @($values | Select-Object -Unique).Count -ne $values.Count) { throw ("The $list list is empty or repeats a name.") }
        }
    }

    $cases
}
