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

function New-QuietDevWorkflowTestRuntime {
    <#
    .SYNOPSIS
    Builds a runtime whose quiet is a scripted git: each query is answered from a table, and recorded.
    .DESCRIPTION
    An answer is the lines that git writes, or a table: Fail (what a failing git says), Code (the error
    code of a call that quiet could not complete) or Repeat (a number of lines to write). A query that
    the table does not hold fails, as git would.
    .PARAMETER Answer
    Answers by query: the git arguments joined by a space.
    .PARAMETER Seen
    List receiving each query, in order.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Answer, [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Seen)
    $double = {
        $value = { param($list, $name) $index = [array]::IndexOf($list, $name); if ($index -lt 0) { $null } else { $list[$index + 1] } }
        $all = @($args)
        $native = [pscustomobject]@{ Data = (& $value $all '-Data') }
        $output = & $value $all '-OnOutput'
        $query = @(& $value $all '-ArgumentList') -join ' '
        $Seen.Add((& $value $all '-FilePath') + '@' + (& $value $all '-WorkingDirectory') + '>' + $query)
        # Assigned in each branch: an empty answer must stay an empty list.
        if ($Answer.ContainsKey($query)) { $scripted = $Answer[$query] } else { $scripted = @{ Fail = 'fatal: not scripted: ' + $query } }
        $result = @{ Outcome = 'Success'; Completeness = @{ Source = $true; Analysis = $true }; Error = @() }
        if ($scripted -is [hashtable]) {
            if ($scripted.ContainsKey('Fail')) {
                $result.Outcome = 'Failed'
                if ($scripted['Fail']) { & $output ([pscustomobject]@{ Stream = 'stderr'; Text = $scripted['Fail'] + "`n" }) $native }
            }
            if ($scripted.ContainsKey('Code')) {
                $result.Outcome = 'Failed'
                $result.Completeness = @{ Source = $false; Analysis = $false }
                $result.Error = @([pscustomobject]@{ Code = $scripted['Code'] })
            }
            if ($scripted.ContainsKey('Repeat')) { foreach ($number in 1..$scripted['Repeat']) { & $output ([pscustomobject]@{ Stream = 'stdout'; Text = "? file $number`n" }) $native } }
        } else {
            foreach ($text in @($scripted)) { & $output ([pscustomobject]@{ Stream = 'stdout'; Text = [string]$text + "`n" }) $native }
        }
        [pscustomobject]$result
    }.GetNewClosure()
    New-QuietWorkflowRuntime -Quiet $double
}

function New-QuietDevWorkflowTestRepository {
    <#
    .SYNOPSIS
    Builds a fixture repository on branch fix/keys, cloned from a seed whose scripts are recording stand-ins.
    .DESCRIPTION
    Each stand-in has the name and the parameters of a script that the flow runs; it appends its call to
    calls.log beside the repositories, and fails when a file fail-<script> stands there.
    .PARAMETER Runtime
    Runtime object whose quiet runs git.
    .PARAMETER RootDirectory
    Directory owned by the test run.
    .PARAMETER WorkspaceRoot
    Quietly checkout whose scripts are imitated.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Runtime, [Parameter(Mandatory)][string]$RootDirectory, [Parameter(Mandatory)][string]$WorkspaceRoot)
    $root = [IO.Path]::Combine($RootDirectory, 'run-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $seed = [IO.Path]::Combine($root, 'seed')
    $work = [IO.Path]::Combine($root, 'work')
    $calls = [IO.Path]::Combine($root, 'calls.log')
    $standIns = [IO.Path]::Combine($seed, 'scripts')
    [void][IO.Directory]::CreateDirectory($standIns)
    $utf8 = [Text.UTF8Encoding]::new($false)
    # Stand-ins for the scripts that the flow runs: the same names and parameters, and a body that only
    # records the call beside the repositories, and fails when a marker asks for it.
    $flow = Get-QuietDevWorkflow -WorkspaceRoot $WorkspaceRoot
    $common = [Management.Automation.PSCmdlet]::CommonParameters + [Management.Automation.PSCmdlet]::OptionalCommonParameters
    $targets = @($flow.Tasks.Values | ForEach-Object { $_.Steps } | Where-Object { $_.Keyword -ceq 'Run' } | ForEach-Object { $_.Target } | Select-Object -Unique)
    if ($targets.Count -lt 10) { throw 'The scripts that the flow runs could not be listed.' }
    foreach ($target in $targets) {
        $real = Get-Command -Name ([IO.Path]::Combine($WorkspaceRoot, 'scripts', $target)) -ErrorAction Stop
        $parameters = @($real.Parameters.Values | Where-Object { $_.Name -cnotin $common } | ForEach-Object { $(if ($_.SwitchParameter) { '[switch]' } else { '[object]' }) + '$' + $_.Name })
        $lines = @(
            '[CmdletBinding(SupportsShouldProcess)]'
            'param(' + ($parameters -join ', ') + ')'
            'if (!$PSCmdlet.ShouldProcess(''stand-in'', ''Record the call'')) { return }'
            '$standIn = [IO.Path]::GetFileName($PSCommandPath)'
            '$standInRoot = ''' + $root.Replace("'", "''") + ''''
            '$standInCall = $standIn + '' in '' + [IO.Path]::GetFileName((Get-Location).ProviderPath) + '': '' + (($PSBoundParameters.GetEnumerator() | Sort-Object Key | ForEach-Object { $_.Key + ''='' + ($_.Value -join '','') }) -join ''; '')'
            '[IO.File]::AppendAllText([IO.Path]::Combine($standInRoot, ''calls.log''), $standInCall + "`n")'
            '''ran '' + $standInCall'
            'if ([IO.File]::Exists([IO.Path]::Combine($standInRoot, ''fail-'' + $standIn))) { ''stopping as asked''; exit 4 }'
        )
        [IO.File]::WriteAllText([IO.Path]::Combine($standIns, $target), ($lines -join "`n") + "`n", $utf8)
    }
    [IO.File]::WriteAllText([IO.Path]::Combine($seed, '.gitignore'), ".tmp/`n", $utf8)
    $git = {
        param([string]$Directory, [string[]]$Arguments)
        $fixed = @('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', '-c', 'commit.gpgsign=false', '-c', 'core.autocrlf=false')
        $native = Invoke-QuietWorkflowNative -Runtime $runtime -FilePath git -ArgumentList ($fixed + $Arguments) -WorkingDirectory $Directory
        if (!$native.Succeeded) { throw ('Fixture git {0} failed: {1}' -f ($Arguments -join ' '), (($native.Lines | Select-Object -Last 3 | ForEach-Object { $_.Text }) -join ' / ')) }
    }
    & $git $seed @('init', '--quiet')
    & $git $seed @('symbolic-ref', 'HEAD', 'refs/heads/develop')
    & $git $seed @('add', '--all')
    & $git $seed @('commit', '--quiet', '-m', 'seed')
    & $git $root @('clone', '--quiet', $seed, $work)
    & $git $work @('checkout', '--quiet', '-b', 'fix/keys')
    @{ Root = $root; Seed = $seed; Work = $work; Calls = $calls; Git = $git.GetNewClosure(); Utf8 = $utf8 }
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
            @{ Task = 'plan'; Steps = @('Run New-CiImpactPlan.ps1 [-Base|' + ('b' * 40) + '|-Revision|' + ('a' * 40) + '|-MarkdownPath|artifacts/ci-plan/impact.md]') }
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

    $cases['the real planner accepts the call of the plan task, and refuses it without a destination'] = {
        # The planner checks its destination in its body, before its preview guard: neither the description check nor
        # a stand-in sees that rule, and a preview of the real script does, without writing anything.
        $flow = Get-QuietDevWorkflow -WorkspaceRoot $WorkspaceRoot
        $fact = [pscustomobject]@{ Base = ('b' * 40); Head = ('a' * 40); Ahead = 1; Branch = 'fix/dotenv'; Kind = 'fix'; Tag = $null }
        $data = Get-QuietDevWorkflowFlowData -Flow $flow
        $route = Resolve-QuietWorkflowRoute -Flow $flow -Fact $fact -FlowData $data
        $step = @((Resolve-QuietWorkflowTask -Flow $flow -Task plan -Fact $fact -Route $route -FlowData $data -Parameter @{}).Steps)
        Assert-QuietDevWorkflowEqual $step.Count 1 'steps of plan'
        $runtime = New-QuietWorkflowRuntime
        $preview = {
            param([string[]]$Arguments)
            $script = [IO.Path]::Combine([IO.Path]::GetFullPath($WorkspaceRoot), 'scripts', $step[0].Target)
            Invoke-QuietWorkflowNative -Runtime $runtime -FilePath ([Environment]::ProcessPath) -ArgumentList (@('-NoProfile', '-NonInteractive', '-File', $script) + $Arguments + @('-WhatIf')) -WorkingDirectory $RootDirectory
        }
        $given = @($step[0].Arguments | ForEach-Object { [string]$_ })
        $accepted = & $preview $given
        if (!$accepted.Succeeded) { throw ('The planner refuses the call of the plan task: ' + (($accepted.Lines | ForEach-Object { $_.Text }) -join ' / ')) }
        $at = [array]::IndexOf($given, '-MarkdownPath')
        if ($at -lt 0) { throw 'The plan task gives no Markdown destination.' }
        $refused = & $preview @(for ($index = 0; $index -lt $given.Count; $index++) { if ($index -notin $at, ($at + 1)) { $given[$index] } })
        if ($refused.Succeeded -or (($refused.Lines | ForEach-Object { $_.Text }) -join ' ') -cnotlike '*CiImpactOutputPathRequired*') { throw 'Without a destination, the planner must refuse the call.' }
    }

    $cases['a git status is read into the branch, its head and what is pending, and an unknown line is refused'] = {
        $oid = 'a84468708997772a0b0f824738c3f067c4cd00d4'
        $describe = { param($status) @($status.Head, $status.Branch, $status.Detached, $status.Upstream, $status.Ahead, $status.Behind, $status.Changed, $status.Unmerged, $status.Untracked, $status.Dirty, $status.Conflicted | ForEach-Object { if ($null -eq $_) { '~' } else { [string]$_ } }) -join ' ' }
        $table = @(
            @{ Lines = @("# branch.oid $oid", '# branch.head feature/dev-workflow'); Expected = "$oid feature/dev-workflow False ~ ~ ~ 0 0 0 False False" }
            @{ Lines = @("# branch.oid $oid", '# branch.head fix/a', '# branch.upstream origin/fix/a', '# branch.ab +2 -1'); Expected = "$oid fix/a False origin/fix/a 2 1 0 0 0 False False" }
            @{ Lines = @("# branch.oid $oid", '# branch.head fix/a', '# branch.upstream origin/fix/a'); Expected = "$oid fix/a False origin/fix/a ~ ~ 0 0 0 False False" }
            @{ Lines = @('# branch.oid (initial)', '# branch.head develop'); Expected = '~ develop False ~ ~ ~ 0 0 0 False False' }
            @{ Lines = @("# branch.oid $oid", '# branch.head (detached)'); Expected = "$oid ~ True ~ ~ ~ 0 0 0 False False" }
            @{ Lines = @("# branch.oid $oid", '# branch.head x', '# stash 2', "1 .M N... 100644 100644 100644 $oid $oid a file.txt"); Expected = "$oid x False ~ ~ ~ 1 0 0 True False" }
            @{ Lines = @("# branch.oid $oid", '# branch.head x', "2 R. N... 100644 100644 100644 $oid $oid R100 new.txt`told.txt", '? # not a header'); Expected = "$oid x False ~ ~ ~ 1 0 1 True False" }
            @{ Lines = @("# branch.oid $oid", '# branch.head x', "u UU N... 100644 100644 100644 100644 $oid $oid $oid both.txt"); Expected = "$oid x False ~ ~ ~ 0 1 0 True True" }
            @{ Lines = @("# branch.oid $oid", '# branch.head x', '! ignored.log'); Expected = "$oid x False ~ ~ ~ 0 0 0 False False" }
            @{ Lines = @(('# branch.oid ' + ('b' * 64)), '# branch.head x'); Expected = ('b' * 64) + ' x False ~ ~ ~ 0 0 0 False False' }
        )
        foreach ($entry in $table) {
            Assert-QuietDevWorkflowEqual (& $describe (ConvertFrom-QuietDevWorkflowGitStatus -Line $entry.Lines)) $entry.Expected ('status <' + ($entry.Lines -join ' / ') + '>')
        }
        foreach ($bad in @(
                , @()
                , @("# branch.oid $oid")
                , @('# branch.head x')
                , @("# branch.oid $oid", '# branch.head x', '# branch.head y')
                , @('# branch.oid abc', '# branch.head x')
                , @('# branch.oid (Initial)', '# branch.head x')
                , @("# branch.oid $oid", '# branch.head x', '# branch.ab +1')
                , @("# branch.oid $oid", '# branch.head x', '# branch.ab 1 2')
                , @("# branch.oid $oid", '# branch.head x', '')
                , @("# branch.oid $oid", '# branch.head x', 'M  file.txt')
                , @("# branch.oid $oid", '# branch.head x', '3 .M file.txt')
                , @("# branch.oid $oid", '# branch.head x', 'U UU file.txt')
                , @("# branch.oid $oid", '# branch.head x', '?')
                , @("# branch.oid $oid", '# branch.head x', 'fatal: not a git repository')
            )) {
            $refused = $null
            try { $null = ConvertFrom-QuietDevWorkflowGitStatus -Line $bad } catch { $refused = $_.Exception.Message }
            if ($refused -cnotlike 'DevWorkflowStatusInvalid: *') { throw ('<{0}> must be refused as DevWorkflowStatusInvalid, got <{1}>' -f ($bad -join ' / '), $refused) }
        }
        $refused = $null
        try { $null = ConvertFrom-QuietDevWorkflowGitStatus -Line @("# branch.oid $oid", '# branch.head x', ('z' * 500)) } catch { $refused = $_.Exception.Message }
        if ($refused.Length -gt 120) { throw 'The refusal of a long line is bounded.' }
        # Property: a status written from a model reads back as that model, whatever the order of its entries;
        # one line that git does not write is enough for a refusal.
        $seed = 20270106
        $random = [Random]::new($seed)
        for ($iteration = 0; $iteration -lt 200; $iteration++) {
            $hex = -join (1..40 | ForEach-Object { '0123456789abcdef'[$random.Next(0, 16)] })
            $model = @{
                Head = $(if ($random.Next(0, 8)) { $hex } else { $null })
                Branch = $(if ($random.Next(0, 5)) { @('develop', 'fix/a', 'feature/a/b', 'x')[$random.Next(0, 4)] } else { $null })
                Upstream = $null; Ahead = $null; Behind = $null
                Changed = $random.Next(0, 4); Unmerged = $random.Next(0, 3); Untracked = $random.Next(0, 4)
            }
            if ($model.Branch -and $random.Next(0, 2)) {
                $model.Upstream = 'origin/' + $model.Branch
                if ($random.Next(0, 4)) { $model.Ahead = $random.Next(0, 50); $model.Behind = $random.Next(0, 50) }
            }
            $lines = [Collections.Generic.List[string]]::new()
            $lines.Add('# branch.oid ' + $(if ($model.Head) { $model.Head } else { '(initial)' }))
            $lines.Add('# branch.head ' + $(if ($model.Branch) { $model.Branch } else { '(detached)' }))
            if ($model.Upstream) { $lines.Add('# branch.upstream ' + $model.Upstream) }
            if ($null -ne $model.Ahead) { $lines.Add('# branch.ab +' + $model.Ahead + ' -' + $model.Behind) }
            if ($random.Next(0, 3) -eq 0) { $lines.Add('# stash ' + $random.Next(1, 9)) }
            $entries = @(
                for ($number = 0; $number -lt $model.Changed; $number++) { if ($random.Next(0, 2)) { "1 M. N... 100644 100644 100644 $hex $hex c $number.txt" } else { "2 R. N... 100644 100644 100644 $hex $hex R90 n$number.txt`to$number.txt" } }
                for ($number = 0; $number -lt $model.Unmerged; $number++) { "u AA N... 100644 100644 100644 100644 $hex $hex $hex u$number.txt" }
                for ($number = 0; $number -lt $model.Untracked; $number++) { "? new $number/" }
                for ($number = 0; $number -lt $random.Next(0, 3); $number++) { "! ignored$number.log" }
            ) | Sort-Object { $random.Next() }
            foreach ($entry in $entries) { $lines.Add($entry) }
            $status = ConvertFrom-QuietDevWorkflowGitStatus -Line $lines.ToArray()
            $pending = $model.Changed + $model.Unmerged + $model.Untracked
            $expected = @($model.Head, $model.Branch, !$model.Branch, $model.Upstream, $model.Ahead, $model.Behind, $model.Changed, $model.Unmerged, $model.Untracked, ($pending -gt 0), ($model.Unmerged -gt 0) | ForEach-Object { if ($null -eq $_) { '~' } else { [string]$_ } }) -join ' '
            Assert-QuietDevWorkflowEqual (& $describe $status) $expected "seed $seed iteration $iteration"
            $damaged = [Collections.Generic.List[string]]::new($lines)
            $damaged.Insert($random.Next(2, $damaged.Count + 1), @('x y', ' 1 M. a', '#branch.ab +1 -1', '??', 'warning: something')[$random.Next(0, 5)])
            $refused = $null
            try { $null = ConvertFrom-QuietDevWorkflowGitStatus -Line $damaged.ToArray() } catch { $refused = $_.Exception.Message }
            if ($refused -cnotlike 'DevWorkflowStatusInvalid: unknown line *') { throw ("seed $seed iteration ${iteration}: a damaged status was read: " + ($damaged -join ' / ')) }
        }
    }

    $cases['the facts come from read-only git answers, and what cannot be observed is listed, never guessed'] = {
        $oid = 'a' * 40
        $base = 'b' * 40
        $repository = [IO.Path]::GetFullPath([IO.Path]::Combine($RootDirectory, 'facts-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))
        $main = [IO.Path]::Combine($repository, 'main')
        $linked = [IO.Path]::Combine($repository, 'linked')
        $gitMain = [IO.Path]::Combine($main, '.git')
        $gitLinked = [IO.Path]::Combine($gitMain, 'worktrees', 'linked')
        foreach ($directory in $gitMain, $linked, $gitLinked) { [void][IO.Directory]::CreateDirectory($directory) }
        $where = 'rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel'
        $statusQuery = '--no-optional-locks status --porcelain=v2 --branch'
        $verify = 'rev-parse --verify --quiet refs/remotes/origin/develop^{commit}'
        $mergeBase = 'merge-base HEAD refs/remotes/origin/develop'
        $counts = 'rev-list --left-right --count refs/remotes/origin/develop...HEAD'
        $tags = 'tag --points-at HEAD'
        $slashes = { param($path) $path.Replace('\', '/') }
        $inMain = @((& $slashes $gitMain), (& $slashes $gitMain), (& $slashes $main))
        $observe = {
            param([hashtable]$Answer, [string]$Root = $main, [hashtable]$Extra = @{})
            $seen = [Collections.Generic.List[string]]::new()
            $runtime = New-QuietDevWorkflowTestRuntime -Answer $Answer -Seen $seen
            $result = $null
            $refused = $null
            try { $result = Get-QuietDevWorkflowFact -Runtime $runtime -WorkspaceRoot $Root @Extra } catch { $refused = $_.Exception.Message }
            @{ Result = $result; Refused = $refused; Seen = $seen.ToArray(); Queries = @($seen | ForEach-Object { $_.Substring($_.IndexOf('>') + 1) }) }
        }
        $network = @('PullRequest', 'Checks', 'RunId', 'Modules', 'NextVersion')

        # A branch with an upstream: the counts are the upstream's, the base is the delivery branch's.
        $run = & $observe @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head fix/dotenv/keys', '# branch.upstream origin/fix/dotenv/keys', '# branch.ab +2 -1', '? new.txt'); $verify = @($base); $mergeBase = @($base) }
        Assert-QuietDevWorkflowEqual $run.Refused $null 'branch with an upstream'
        $fact = $run.Result.Fact
        Assert-QuietDevWorkflowEqual @($fact.PSObject.Properties | ForEach-Object { $_.Name }) (Get-QuietDevWorkflowDefinition -WorkspaceRoot $WorkspaceRoot)['Fact'] 'the facts are the declared ones, in order'
        Assert-QuietDevWorkflowEqual @($fact.Branch, $fact.Kind, $fact.Name, $fact.Detached, $fact.Head, $fact.Base, $fact.Dirty, $fact.Conflicted, $fact.Ahead, $fact.Behind, $fact.InWorktree, $fact.Prepared) @('fix/dotenv/keys', 'fix', 'dotenv/keys', $false, $oid, $base, $true, $false, 2, 1, $false, $false) 'facts of a branch with an upstream'
        foreach ($name in @('Tag', 'Operation', 'WorktreeRoot') + $network) { if ($null -ne $fact.$name) { throw "Fact $name must be empty." } }
        Assert-QuietDevWorkflowEqual $run.Result.Unobserved $network 'unobserved facts of a fetched branch'
        Assert-QuietDevWorkflowEqual $run.Result.Place 'main' 'place'
        Assert-QuietDevWorkflowEqual $run.Result.Upstream 'origin/fix/dotenv/keys' 'upstream'
        Assert-QuietDevWorkflowEqual ($run.Result.Pending.Changed.ToString() + '/' + $run.Result.Pending.Unmerged + '/' + $run.Result.Pending.Untracked) '0/0/1' 'pending'
        Assert-QuietDevWorkflowEqual $run.Result.WorkspaceRoot $main 'observed root'
        Assert-QuietDevWorkflowEqual $run.Queries @($where, $statusQuery, $verify, $mergeBase) 'queries of a branch with an upstream'
        foreach ($call in $run.Seen) { if (!$call.StartsWith('git@' + $main + '>', [StringComparison]::Ordinal)) { throw ('Every query is git, in the repository: ' + $call) } }

        # Without an upstream the counts are taken against the fetched delivery branch: behind first, ahead second.
        $run = & $observe @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head develop'); $verify = @($base); $mergeBase = @($base); $counts = @("4`t3") }
        $fact = $run.Result.Fact
        Assert-QuietDevWorkflowEqual @($fact.Branch, $fact.Kind, $fact.Name, $fact.Ahead, $fact.Behind, $fact.Dirty) @('develop', $null, 'develop', 3, 4, $false) 'facts without an upstream'
        Assert-QuietDevWorkflowEqual $run.Queries @($where, $statusQuery, $verify, $mergeBase, $counts) 'queries without an upstream'
        if ($null -ne $fact.Kind) { throw 'A branch without a kind has none.' }
        # Another remote and delivery branch are asked by their names.
        $run = & $observe @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head x'); 'rev-parse --verify --quiet refs/remotes/up/main^{commit}' = @($base); 'merge-base HEAD refs/remotes/up/main' = @($base); 'rev-list --left-right --count refs/remotes/up/main...HEAD' = @('0 7') } -Extra @{ Remote = 'up'; Delivery = 'main' }
        Assert-QuietDevWorkflowEqual @($run.Refused, $run.Result.Fact.Ahead, $run.Result.Fact.Base) @($null, 7, $base) 'another remote'

        # A delivery branch that was never fetched: base and counts are unobserved, and nothing is asked about it.
        $run = & $observe @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head fix/a'); $verify = @{ Fail = '' } }
        Assert-QuietDevWorkflowEqual $run.Result.Unobserved (@('Base', 'Ahead', 'Behind') + $network) 'unobserved facts without the delivery branch'
        foreach ($name in 'Base', 'Ahead', 'Behind') { if ($null -ne $run.Result.Fact.$name) { throw "Unobserved fact $name must be empty, not zero." } }
        Assert-QuietDevWorkflowEqual $run.Queries @($where, $statusQuery, $verify) 'queries without the delivery branch'
        # With an upstream the counts are known even then; only the base is not.
        $run = & $observe @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head fix/a', '# branch.upstream origin/fix/a', '# branch.ab +0 -0'); $verify = @{ Fail = '' } }
        Assert-QuietDevWorkflowEqual $run.Result.Unobserved (@('Base') + $network) 'unobserved facts with an upstream only'
        Assert-QuietDevWorkflowEqual @($run.Result.Fact.Ahead, $run.Result.Fact.Behind) @(0, 0) 'zero is observed'
        # Unrelated histories have no base: that answer of git is not an error.
        $run = & $observe @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head fix/a'); $verify = @($base); $mergeBase = @{ Fail = '' }; $counts = @('9 1') }
        Assert-QuietDevWorkflowEqual @($run.Refused, ($run.Result.Unobserved -join ','), $run.Result.Fact.Ahead) @($null, (@('Base') + $network -join ','), 1) 'no common commit'
        # Before the first commit there is no head to compare.
        $run = & $observe @{ $where = $inMain; $statusQuery = @('# branch.oid (initial)', '# branch.head develop') }
        Assert-QuietDevWorkflowEqual $run.Queries @($where, $statusQuery) 'queries before the first commit'
        Assert-QuietDevWorkflowEqual $run.Result.Unobserved (@('Base', 'Ahead', 'Behind') + $network) 'unobserved facts before the first commit'

        # A detached head is named by its tag, a module tag first; a branch never asks for tags.
        foreach ($entry in @{ Tags = @('alpha', 'core/v0.2.0', 'zeta'); Expected = 'core/v0.2.0' }, @{ Tags = @('alpha', 'zeta'); Expected = 'alpha' }, @{ Tags = @(); Expected = $null }, @{ Tags = @('git/v1', 'core/v2'); Expected = 'git/v1' }) {
            $run = & $observe @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head (detached)'); $tags = $entry.Tags; $verify = @{ Fail = '' } }
            $fact = $run.Result.Fact
            Assert-QuietDevWorkflowEqual @($fact.Tag, $fact.Detached, $fact.Branch, $fact.Kind, $fact.Name) @($entry.Expected, $true, $null, $null, $null) ('detached head with tags ' + ($entry.Tags -join ','))
            Assert-QuietDevWorkflowEqual $run.Queries @($where, $statusQuery, $tags, $verify) 'queries of a detached head'
        }

        # A linked worktree: its git directory is not the common one.
        $run = & $observe @{ $where = @((& $slashes $gitLinked), (& $slashes $gitMain), (& $slashes $linked)); $statusQuery = @("# branch.oid $oid", '# branch.head feature/x'); $verify = @{ Fail = '' } } -Root $linked
        Assert-QuietDevWorkflowEqual @($run.Result.Fact.InWorktree, $run.Result.Fact.WorktreeRoot, $run.Result.Place, $run.Result.WorkspaceRoot, $run.Result.MainRoot) @($true, $linked, 'worktree', $linked, $main) 'linked worktree'
        # The main checkout is its own main root; a worktree of a bare repository has none.
        Assert-QuietDevWorkflowEqual (& $observe @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head fix/a'); $verify = @{ Fail = '' } }).Result.MainRoot $main 'main root of the main checkout'
        $bare = [IO.Path]::Combine($repository, 'store.git')
        $run = & $observe @{ $where = @((& $slashes ([IO.Path]::Combine($bare, 'worktrees', 'linked'))), (& $slashes $bare), (& $slashes $linked)); $statusQuery = @("# branch.oid $oid", '# branch.head feature/x'); $verify = @{ Fail = '' } } -Root $linked
        Assert-QuietDevWorkflowEqual @($run.Result.Fact.InWorktree, $run.Result.MainRoot, $run.Result.Place) @($true, $null, 'worktree') 'worktree of a bare repository'
        if ($null -ne $run.Result.MainRoot) { throw 'A bare repository has no main checkout.' }

        # An operation in progress is read from the git directory of the worktree observed.
        $quiet = @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head fix/a'); $verify = @{ Fail = '' } }
        foreach ($entry in @('BISECT_LOG', 'bisect', 'File'), @('REVERT_HEAD', 'revert', 'File'), @('CHERRY_PICK_HEAD', 'cherry-pick', 'File'), @('rebase-apply', 'rebase', 'Directory'), @('rebase-merge', 'rebase', 'Directory'), @('MERGE_HEAD', 'merge', 'File')) {
            $marker = [IO.Path]::Combine($gitMain, $entry[0])
            if ($entry[2] -ceq 'File') { [IO.File]::WriteAllText($marker, $oid) } else { [void][IO.Directory]::CreateDirectory($marker) }
            Assert-QuietDevWorkflowEqual (& $observe $quiet).Result.Fact.Operation $entry[1] ('operation marked by ' + $entry[0])
        }
        foreach ($marker in [IO.Directory]::GetFileSystemEntries($gitMain)) { if ([IO.Path]::GetFileName($marker) -cne 'worktrees') { if ([IO.Directory]::Exists($marker)) { [IO.Directory]::Delete($marker) } else { [IO.File]::Delete($marker) } } }
        if ($null -ne (& $observe $quiet).Result.Fact.Operation) { throw 'Without a marker no operation is in progress.' }
        [IO.File]::WriteAllText([IO.Path]::Combine($gitLinked, 'MERGE_HEAD'), $oid)
        if ($null -ne (& $observe $quiet).Result.Fact.Operation) { throw 'The operation of another worktree is not this one''s.' }

        # Prepared needs the built engine and the restored test tools, both.
        $engine = [IO.Path]::Combine($main, 'src', 'Core', 'src', 'Quietly', 'lib', 'engine', 'Quietly.Engine.dll')
        $receipt = [IO.Path]::Combine($main, '.cache', 'test-tools', 'tool-receipt.json')
        foreach ($file in $engine, $receipt) { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file)) }
        [IO.File]::WriteAllText($engine, '')
        Assert-QuietDevWorkflowEqual (& $observe $quiet).Result.Fact.Prepared $false 'engine without test tools'
        [IO.File]::WriteAllText($receipt, '{}')
        Assert-QuietDevWorkflowEqual (& $observe $quiet).Result.Fact.Prepared $true 'engine and test tools'
        [IO.File]::Delete($engine)
        Assert-QuietDevWorkflowEqual (& $observe $quiet).Result.Fact.Prepared $false 'test tools without engine'

        # What git or quiet could not answer stops the observation under a code: no fact is made up.
        $good = @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head fix/a'); $verify = @($base); $mergeBase = @($base); $counts = @('0 1') }
        Assert-QuietDevWorkflowEqual (& $observe $good).Refused $null 'complete answers'
        foreach ($entry in @(
                @{ Query = $where; Answer = @{ Fail = 'fatal: not a git repository' }; Expected = "DevWorkflowGitFailed: git ${where}: fatal: not a git repository" }
                @{ Query = $where; Answer = @((& $slashes $gitMain), (& $slashes $main)); Expected = 'DevWorkflowGitFailed: git rev-parse: the repository paths could not be read.' }
                @{ Query = $statusQuery; Answer = @{ Fail = 'fatal: bad index' }; Expected = "DevWorkflowGitFailed: git ${statusQuery}: fatal: bad index" }
                @{ Query = $statusQuery; Answer = @{ Fail = '' }; Expected = "DevWorkflowGitFailed: git ${statusQuery}: outcome Failed " }
                @{ Query = $statusQuery; Answer = @{ Code = 'NativeTimeout' }; Expected = "DevWorkflowGitFailed: git ${statusQuery}: outcome Failed NativeTimeout" }
                @{ Query = $statusQuery; Answer = @{ Repeat = 20001 }; Expected = "DevWorkflowGitTruncated: git $statusQuery wrote 20001 lines." }
                @{ Query = $statusQuery; Answer = @('On branch fix/a'); Expected = 'DevWorkflowStatusInvalid: unknown line <On branch fix/a>' }
                @{ Query = $verify; Answer = @{ Code = 'NativeTimeout' }; Expected = "DevWorkflowGitFailed: git ${verify}: outcome Failed NativeTimeout" }
                @{ Query = $mergeBase; Answer = @{ Code = 'NativeTimeout' }; Expected = "DevWorkflowGitFailed: git ${mergeBase}: outcome Failed NativeTimeout" }
                @{ Query = $counts; Answer = @{ Fail = 'fatal: bad revision' }; Expected = "DevWorkflowGitFailed: git ${counts}: fatal: bad revision" }
                @{ Query = $counts; Answer = @('3'); Expected = 'DevWorkflowGitFailed: git rev-list: the commit counts could not be read.' }
                @{ Query = $counts; Answer = @('1 2', '3 4'); Expected = 'DevWorkflowGitFailed: git rev-list: the commit counts could not be read.' }
            )) {
            $answers = $good.Clone()
            $answers[$entry.Query] = $entry.Answer
            Assert-QuietDevWorkflowEqual (& $observe $answers).Refused $entry.Expected ('refusal when <' + $entry.Query + '> goes wrong')
        }
        # A merge base that is not a commit id is not a base.
        $answers = $good.Clone()
        $answers[$mergeBase] = @('warning: odd')
        Assert-QuietDevWorkflowEqual (& $observe $answers).Result.Unobserved (@('Base') + $network) 'a base that is not a commit id'
        foreach ($missing in [IO.Path]::Combine($repository, 'nowhere'), '') {
            $seen = [Collections.Generic.List[string]]::new()
            $refused = $null
            try { $null = Get-QuietDevWorkflowFact -Runtime (New-QuietDevWorkflowTestRuntime -Answer $good -Seen $seen) -WorkspaceRoot $missing } catch { $refused = $_.Exception.Message }
            Assert-QuietDevWorkflowEqual ($refused + '|' + $seen.Count) ('DevWorkflowWorkspaceMissing: <' + $missing + '>|0') 'missing workspace'
        }
        # Everything asked of git over all these observations reads, and nothing else.
        $allowed = '\A(?:rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel|--no-optional-locks status --porcelain=v2 --branch|rev-parse --verify --quiet refs/remotes/\S+\^\{commit\}|merge-base HEAD refs/remotes/\S+|rev-list --left-right --count refs/remotes/\S+\.\.\.HEAD|tag --points-at HEAD)\z'
        $seen = [Collections.Generic.List[string]]::new()
        $runtime = New-QuietDevWorkflowTestRuntime -Answer @{ $where = $inMain; $statusQuery = @("# branch.oid $oid", '# branch.head (detached)'); $tags = @('core/v1'); $verify = @($base); $mergeBase = @($base); $counts = @('0 0') } -Seen $seen
        $null = Get-QuietDevWorkflowFact -Runtime $runtime -WorkspaceRoot $main
        Assert-QuietDevWorkflowEqual $seen.Count 6 'queries of the longest observation'
        foreach ($call in $seen) { if ($call.Substring($call.IndexOf('>') + 1) -cnotmatch $allowed) { throw ('A query that is not a known read: ' + $call) } }
    }

    $cases['the status of a real repository follows its branch, its tree, its tag and its worktree'] = {
        $runtime = New-QuietWorkflowRuntime
        $root = [IO.Path]::Combine($RootDirectory, 'repo-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $seed = [IO.Path]::Combine($root, 'seed')
        $work = [IO.Path]::Combine($root, 'work')
        $tree = [IO.Path]::Combine($root, 'tree')
        [void][IO.Directory]::CreateDirectory($seed)
        $git = {
            param([string]$Directory, [string[]]$Arguments)
            $fixed = @('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false', '-c', 'core.autocrlf=false', '-c', 'init.defaultBranch=develop')
            $native = Invoke-QuietWorkflowNative -Runtime $runtime -FilePath git -ArgumentList ($fixed + $Arguments) -WorkingDirectory $Directory
            if (!$native.Succeeded) { throw ('Fixture git {0} failed: {1}' -f ($Arguments -join ' '), (($native.Lines | Select-Object -Last 3 | ForEach-Object { $_.Text }) -join ' / ')) }
        }
        $describe = { param($status) $status.State.Route + '>' + $status.State.Line + '>' + (($status.State.Tasks | ForEach-Object { $_.Name + '=' + $_.State }) -join ',') + '>' + $status.State.Next }
        $same = { param($left, $right) [string]::Equals([IO.Path]::GetFullPath($left), [IO.Path]::GetFullPath($right), $(if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal })) }
        $network = @('PullRequest', 'Checks', 'RunId', 'Modules', 'NextVersion')
        & $git $seed @('init', '--quiet')
        & $git $seed @('symbolic-ref', 'HEAD', 'refs/heads/develop')
        [IO.File]::WriteAllText([IO.Path]::Combine($seed, 'a.txt'), "a`n")
        & $git $seed @('add', 'a.txt')
        & $git $seed @('commit', '--quiet', '-m', 'seed')
        & $git $root @('clone', '--quiet', $seed, $work)

        # The delivery branch, clean and level with its remote.
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work
        $first = $status.Fact.Head
        if ($first -cnotmatch '\A[0-9a-f]{40,64}\z') { throw ('The head is a commit id: ' + $first) }
        Assert-QuietDevWorkflowEqual (& $describe $status) 'branch develop>delivery>start=NeedsAuthorization,release=NeedsAuthorization,tag=NeedsAuthorization>' 'state on the delivery branch'
        Assert-QuietDevWorkflowEqual @($status.Fact.Branch, $status.Fact.Kind, $status.Fact.Dirty, $status.Fact.Ahead, $status.Fact.Behind, $status.Fact.Base, $status.Fact.InWorktree, $status.Fact.Prepared, $status.Place) @('develop', $null, $false, 0, 0, $first, $false, $false, 'main') 'facts on the delivery branch'
        Assert-QuietDevWorkflowEqual $status.Unobserved $network 'unobserved on the delivery branch'
        if (!(& $same $status.WorkspaceRoot $work)) { throw ('The observed root is the repository: ' + $status.WorkspaceRoot) }
        Assert-QuietDevWorkflowEqual $status.Build.Source 'Session' 'build in use'

        # A work branch with an untracked file: dirty, nothing ahead, not prepared.
        & $git $work @('checkout', '--quiet', '-b', 'fix/dotenv')
        [IO.File]::WriteAllText([IO.Path]::Combine($work, 'b.txt'), "b`n")
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual (& $describe $status) 'kind fix,chore,doc>work>start=NeedsAuthorization,prepare=Ready,check=Ready,commit=Ready,plan=NotApplicable,push=NotApplicable,open=Unknown,watch=Unknown,merge=Unknown,finish=NotApplicable>prepare' 'state of a dirty work branch'
        Assert-QuietDevWorkflowEqual @($status.Fact.Branch, $status.Fact.Kind, $status.Fact.Name, $status.Fact.Dirty, $status.Fact.Conflicted, $status.Fact.Ahead, $status.Fact.Behind, $status.Fact.Head) @('fix/dotenv', 'fix', 'dotenv', $true, $false, 0, 0, $first) 'facts of a dirty work branch'
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowStatus -Status $status) @(
            'Quietly flow on branch fix/dotenv at ' + $first.Substring(0, 8) + ', main checkout'
            'tree: 1 untracked; 0 ahead, 0 behind'
            'route: kind fix,chore,doc, line work'
            '  start    needs authorization SwitchBranch: Start a work branch from the fetched delivery branch.'
            '  prepare  ready               Restore resources, test tools and binaries.'
            '  check    ready               Run the gates that a commit runs.'
            '  commit   ready               Commit the checkpoint, after its checks.'
            '  plan     not applicable'
            '  push     not applicable'
            '  open     unknown             not observed: PullRequest'
            '  watch    unknown             not observed: Checks'
            '  merge    unknown             not observed: Checks'
            '  finish   not applicable'
            'next: prepare'
            'not observed: PullRequest, Checks, RunId, Modules, NextVersion'
            'build: Quietly ' + $runtime.Bootstrap.Modules[0].Version + ' (Session)'
        ) 'status lines of a dirty work branch'

        # Committed: clean, one commit ahead of the delivery branch, which is the base.
        & $git $work @('add', 'b.txt')
        & $git $work @('commit', '--quiet', '-m', 'second')
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual (& $describe $status) 'kind fix,chore,doc>work>start=NeedsAuthorization,prepare=Ready,check=Ready,commit=NotApplicable,plan=Ready,push=NeedsAuthorization,open=Unknown,watch=Unknown,merge=Unknown,finish=NotApplicable>prepare' 'state of a committed work branch'
        Assert-QuietDevWorkflowEqual @($status.Fact.Dirty, $status.Fact.Ahead, $status.Fact.Behind, $status.Fact.Base) @($false, 1, 0, $first) 'facts of a committed work branch'
        if ($status.Fact.Head -ceq $first) { throw 'The head follows the commit.' }
        $second = $status.Fact.Head
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowStatus -Status $status)[1] 'tree: clean; 1 ahead, 0 behind' 'tree line of a clean branch'

        # A linked worktree on a feature branch: a task bound to the main checkout can be reached from there.
        & $git $work @('worktree', 'add', '--quiet', '--no-track', '-b', 'feature/panel', $tree, 'origin/develop')
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $tree
        Assert-QuietDevWorkflowEqual (& $describe $status) 'kind feature,companion>work>start=NeedsAuthorization,prepare=Ready,check=Ready,commit=NotApplicable,plan=NotApplicable,push=NotApplicable,open=Unknown,watch=Unknown,merge=Unknown,finish=NeedsAuthorization>prepare' 'state in a linked worktree'
        if (!(& $same $status.MainRoot $work)) { throw ('The main root of a linked worktree is the main checkout: ' + $status.MainRoot) }
        Assert-QuietDevWorkflowEqual @($status.Fact.Branch, $status.Fact.InWorktree, $status.Place, $status.Fact.Head, $status.Fact.Ahead) @('feature/panel', $true, 'worktree', $first, 0) 'facts in a linked worktree'
        if (!(& $same $status.Fact.WorktreeRoot $tree)) { throw ('The worktree root is the linked folder: ' + $status.Fact.WorktreeRoot) }
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowStatus -Status $status)[0] ('Quietly flow on branch feature/panel at ' + $first.Substring(0, 8) + ', worktree checkout') 'first line in a linked worktree'
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual @($status.Fact.InWorktree, $status.Place, $status.Fact.WorktreeRoot) @($false, 'main', $null) 'the main checkout stays the main one'

        # A module tag on a detached head: only the checks run there.
        & $git $work @('tag', 'core/v0.9.0')
        & $git $work @('checkout', '--quiet', '--detach')
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual (& $describe $status) 'tag */v*>observe>check=Ready>check' 'state on a module tag'
        Assert-QuietDevWorkflowEqual @($status.Fact.Tag, $status.Fact.Detached, $status.Fact.Branch, $status.Fact.Head, $status.Fact.Ahead) @('core/v0.9.0', $true, $null, $second, 1) 'facts on a module tag'
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowStatus -Status $status)[0] ('Quietly flow on tag core/v0.9.0 at ' + $second.Substring(0, 8) + ', main checkout') 'first line on a module tag'

        # A branch of no known kind, and a release branch: no task is offered on either.
        & $git $work @('checkout', '--quiet', '-b', 'wip/notes')
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual (& $describe $status) '>>>' 'state on an unknown kind'
        $lines = @(Format-QuietDevWorkflowStatus -Status $status)
        Assert-QuietDevWorkflowEqual $lines[2] 'route: none, no line of the flow claims this place' 'route line on an unknown kind'
        if (@($lines | Where-Object { $_ -clike 'next:*' }).Count) { throw 'Without a line there is no next task.' }
        & $git $work @('checkout', '--quiet', '-b', 'release/core-0.9.0')
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowStatus -Status $status)[2] 'route: kind release, owned by Invoke-QuietRelease.ps1' 'route line on a release branch'
        Assert-QuietDevWorkflowEqual $status.State.Tasks.Count 0 'tasks on a release branch'

        # A merge that stops on a conflict: the tree is conflicted, the operation is named, and nothing is committed.
        & $git $work @('checkout', '--quiet', '-b', 'fix/left', $first)
        [IO.File]::WriteAllText([IO.Path]::Combine($work, 'a.txt'), "left`n")
        & $git $work @('commit', '--quiet', '-am', 'left')
        & $git $work @('checkout', '--quiet', '-b', 'fix/right', $first)
        [IO.File]::WriteAllText([IO.Path]::Combine($work, 'a.txt'), "right`n")
        & $git $work @('commit', '--quiet', '-am', 'right')
        $merge = Invoke-QuietWorkflowNative -Runtime $runtime -FilePath git -ArgumentList @('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'merge', '--no-edit', 'fix/left') -WorkingDirectory $work
        if ($merge.Succeeded) { throw 'The fixture merge was expected to stop on a conflict.' }
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual @($status.Fact.Dirty, $status.Fact.Conflicted, $status.Fact.Operation, $status.Pending.Unmerged) @($true, $true, 'merge', 1) 'facts of a stopped merge'
        Assert-QuietDevWorkflowEqual @($status.State.Tasks | Where-Object { $_.Name -ceq 'commit' } | ForEach-Object { $_.State }) @('NotApplicable') 'commit during a conflict'
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowStatus -Status $status)[1] 'tree: 1 unmerged; merge in progress; 1 ahead, 0 behind' 'tree line of a stopped merge'
    }

    $cases['a task runs where the repository stands, with its authorization, and a preview runs nothing'] = {
        $runtime = New-QuietWorkflowRuntime
        $fixture = New-QuietDevWorkflowTestRepository -Runtime $runtime -RootDirectory $RootDirectory -WorkspaceRoot $WorkspaceRoot
        $root = $fixture.Root
        $work = $fixture.Work
        $calls = $fixture.Calls
        $git = $fixture.Git
        $utf8 = $fixture.Utf8
        $recorded = { if ([IO.File]::Exists($calls)) { @([IO.File]::ReadAllLines($calls)) } else { @() } }
        $refusal = { param([hashtable]$Call) try { $null = Invoke-QuietDevWorkflow -Runtime $runtime @Call; $null } catch { $_.Exception.Message } }
        $steps = { param($result) $result.Run.State + '>' + (($result.Run.Steps | ForEach-Object { $_.Target + '=' + $_.State }) -join ',') }

        # status runs nothing; a preview of the next task names its steps, needs nothing and starts nothing.
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual ($result.Task + '|' + $result.Status.State.Next + '|' + ($null -eq $result.Run) + '|' + ($null -eq $result.Plan)) 'status|prepare|True|True' 'status'
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowRun -Result $result).Count 0 'run lines of a status'
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task next -WorkspaceRoot $work -WhatIf
        Assert-QuietDevWorkflowEqual ($result.Task + '|' + (& $steps $result)) 'prepare|Planned>Initialize-Workspace.ps1=Planned,Initialize-TestTools.ps1=Planned,Build-Workspace.ps1=Planned' 'preview of the next task'
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowRun -Result $result) @('task prepare: planned', '  1 planned   Initialize-Workspace.ps1 -Restore', '  2 planned   Initialize-TestTools.ps1', '  3 planned   Build-Workspace.ps1') 'lines of a preview'
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task start -Parameter @{ Kind = 'fix'; Name = 'other' } -WorkspaceRoot $work -WhatIf
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowRun -Result $result) @('task start: planned', '  needs authorization: SwitchBranch', '  1 planned   Start-QuietWorkBranch.ps1 -Kind fix -Name other') 'lines of a preview that needs an authorization'
        Assert-QuietDevWorkflowEqual @(& $recorded).Count 0 'calls made by previews'
        if ([IO.Directory]::Exists([IO.Path]::Combine($work, '.tmp'))) { throw 'A preview writes no log.' }

        # next runs the first ready task: one process per step, in order, in the repository, each with its log.
        $heard = [Collections.Generic.List[string]]::new()
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task next -WorkspaceRoot $work -OnStep { param($report) $heard.Add($report.Target + '=' + $report.State) }.GetNewClosure()
        Assert-QuietDevWorkflowEqual ($result.Task + '|' + (& $steps $result)) 'prepare|Succeeded>Initialize-Workspace.ps1=Succeeded,Initialize-TestTools.ps1=Succeeded,Build-Workspace.ps1=Succeeded' 'the next task'
        Assert-QuietDevWorkflowEqual (& $recorded) @('Initialize-Workspace.ps1 in work: Restore=True', 'Initialize-TestTools.ps1 in work: ', 'Build-Workspace.ps1 in work: ') 'calls of prepare'
        Assert-QuietDevWorkflowEqual $heard.Count 6 'step events'
        foreach ($step in $result.Run.Steps) {
            if (!$step.LogFile.StartsWith([IO.Path]::Combine($result.Status.WorkspaceRoot, '.tmp', 'dev') + [IO.Path]::DirectorySeparatorChar, [StringComparison]::Ordinal)) { throw ('The log of a step is under .tmp/dev of the repository: ' + $step.LogFile) }
            if (![IO.File]::ReadAllText($step.LogFile).Contains('ran ' + $step.Target)) { throw ('The log of a step holds what it wrote: ' + $step.LogFile) }
        }
        Assert-QuietDevWorkflowEqual (Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work).Fact.Dirty $false 'the logs leave the tree clean'
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowRun -Result $result)[0] 'task prepare: succeeded' 'first line of a run'

        # A step that fails stops the task; the report shows its end and its log, and the next step did not start.
        [IO.File]::Delete($calls)
        [IO.File]::WriteAllText([IO.Path]::Combine($root, 'fail-Initialize-TestTools.ps1'), '')
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task prepare -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual (& $steps $result) 'Failed>Initialize-Workspace.ps1=Succeeded,Initialize-TestTools.ps1=Failed,Build-Workspace.ps1=NotRun' 'a failing step'
        Assert-QuietDevWorkflowEqual @(& $recorded).Count 2 'calls until the failure'
        $lines = @(Format-QuietDevWorkflowRun -Result $result)
        Assert-QuietDevWorkflowEqual @($lines[0], $lines[1], $lines[2], $lines[-1]) @('task prepare: failed', '  1 succeeded Initialize-Workspace.ps1 -Restore', '  2 failed    Initialize-TestTools.ps1', '  3 not run   Build-Workspace.ps1') 'lines of a failed run'
        if (@($lines | Where-Object { $_ -ceq '      | stopping as asked' }).Count -ne 1 -or @($lines | Where-Object { $_ -ceq ('      log: ' + $result.Run.Steps[1].LogFile) }).Count -ne 1) { throw ('A failed step shows its end and its log: ' + ($lines -join ' / ')) }
        [IO.File]::Delete([IO.Path]::Combine($root, 'fail-Initialize-TestTools.ps1'))
        [IO.File]::Delete($calls)

        # What a task needs is asked for by name, and a value reaches the script as it was given.
        [IO.File]::WriteAllText([IO.Path]::Combine($work, 'keys.txt'), "keys`n", $utf8)
        Assert-QuietDevWorkflowEqual (& $refusal @{ Task = 'commit'; WorkspaceRoot = $work }) 'WorkflowParameterMissing: commit needs Message' 'commit without a message'
        Assert-QuietDevWorkflowEqual (& $refusal @{ Task = 'commit'; WorkspaceRoot = $work; Parameter = @{ Mesage = 'm' } }) 'WorkflowParameterUnknown: commit has no parameter Mesage' 'commit with an unknown parameter'
        $message = 'Read -keys "now"; it''s $HOME'
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task commit -Parameter @{ Message = $message } -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual (& $steps $result) 'Succeeded>Commit-Workspace.ps1=Succeeded' 'commit'
        Assert-QuietDevWorkflowEqual (& $recorded) @('Commit-Workspace.ps1 in work: Message=' + $message) 'call of commit'
        [IO.File]::Delete($calls)

        # A task that needs an authorization runs only when it is given, by its exact name.
        & $git $work @('add', '--all')
        & $git $work @('commit', '--quiet', '-m', 'keys')
        foreach ($given in @(), @('push'), @('Merge', 'Tag')) {
            Assert-QuietDevWorkflowEqual (& $refusal @{ Task = 'push'; WorkspaceRoot = $work; Authorize = $given }) 'WorkflowAuthorizationRequired: push needs Push' ('push authorized by <' + ($given -join ',') + '>')
        }
        Assert-QuietDevWorkflowEqual @(& $recorded).Count 0 'calls of an unauthorized push'
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task push -WorkspaceRoot $work -Authorize Push
        Assert-QuietDevWorkflowEqual (& $recorded) @('Push-Workspace.ps1 in work: Branch=fix/keys') 'call of an authorized push'
        [IO.File]::Delete($calls)

        # Tasks that cannot run here say why, and start nothing.
        foreach ($entry in @{ Task = 'merge'; Expected = 'WorkflowFactNotObserved: task merge reads PullRequest' }, @{ Task = 'release'; Expected = 'DevWorkflowTaskNotOnLine: release is not a task of line work (kind fix,chore,doc).' },
            @{ Task = 'finish'; Expected = 'DevWorkflowTaskNotApplicable: finish: its condition does not hold: $Fact.InWorktree' }, @{ Task = 'nope'; Expected = 'WorkflowTaskUnknown: nope' }, @{ Task = 'Push'; Expected = 'WorkflowTaskUnknown: Push' }, @{ Task = 'Status'; Expected = 'WorkflowTaskUnknown: Status' }) {
            Assert-QuietDevWorkflowEqual (& $refusal @{ Task = $entry.Task; WorkspaceRoot = $work; Authorize = 'Push', 'Merge', 'DeleteWorktree', 'Release' }) $entry.Expected ('refusal of ' + $entry.Task)
            Assert-QuietDevWorkflowEqual (& $refusal @{ Task = $entry.Task; WorkspaceRoot = $work; WhatIf = $true }) $entry.Expected ('refusal of a preview of ' + $entry.Task)
        }

        # On the delivery branch nothing runs as is; a typed task runs once its target is typed in full.
        & $git $work @('checkout', '--quiet', 'develop')
        Assert-QuietDevWorkflowEqual (& $refusal @{ Task = 'next'; WorkspaceRoot = $work }) 'DevWorkflowNothingNext: nothing runs as is on line delivery (branch develop).' 'next on the delivery branch'
        Assert-QuietDevWorkflowEqual (& $refusal @{ Task = 'push'; WorkspaceRoot = $work; Authorize = 'Push' }) 'DevWorkflowTaskNotOnLine: push is not a task of line delivery (branch develop).' 'push on the delivery branch'
        foreach ($typed in '', '0.9.0', '0.9.0-preview2', '0.9.0-PREVIEW1') {
            Assert-QuietDevWorkflowEqual (& $refusal @{ Task = 'tag'; WorkspaceRoot = $work; Parameter = @{ Version = '0.9.0-preview1' }; Authorize = 'Tag'; Typed = $typed }) 'WorkflowTypedMismatch: tag runs once <0.9.0-preview1> is typed in full.' ('tag typed as <' + $typed + '>')
        }
        Assert-QuietDevWorkflowEqual (& $refusal @{ Task = 'tag'; WorkspaceRoot = $work; Parameter = @{ Version = '0.9.0-preview1' }; Typed = '0.9.0-preview1' }) 'WorkflowAuthorizationRequired: tag needs Tag' 'tag typed but not authorized'
        Assert-QuietDevWorkflowEqual @(& $recorded).Count 0 'calls of refused tasks'
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task tag -Parameter @{ Version = '0.9.0-preview1' } -WorkspaceRoot $work -Authorize Tag -Typed '0.9.0-preview1'
        Assert-QuietDevWorkflowEqual (& $recorded) @('New-QuietPreviewTag.ps1 in work: Version=0.9.0-preview1') 'call of tag'
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task release -Parameter @{ Module = 'Quietly.Git', 'Quietly'; Version = '0.9.0' } -WorkspaceRoot $work -Authorize Release -Typed '0.9.0'
        Assert-QuietDevWorkflowEqual @(& $recorded)[1] 'Invoke-QuietRelease.ps1 in work: Merge=True; Module=Quietly.Git,Quietly; NextPreview=True; Version=0.9.0' 'call of release with two modules'
        [IO.File]::Delete($calls)

        # start in a worktree is real git: it fetches the delivery branch and adds the worktree beside the checkout.
        Assert-QuietDevWorkflowEqual (& $refusal @{ Task = 'start'; WorkspaceRoot = $work; Parameter = @{ Kind = 'feature' }; Authorize = 'SwitchBranch' }) 'WorkflowParameterMissing: start needs Name' 'start without a name'
        Assert-QuietDevWorkflowEqual (& $refusal @{ Task = 'start'; WorkspaceRoot = $work; Parameter = @{ Kind = 'feature'; Name = 'panel' }; Workspace = 'attic'; Authorize = 'SwitchBranch' }) 'WorkflowVariantUnknown: attic' 'start in an unknown workspace'
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task start -Parameter @{ Kind = 'feature'; Name = 'panel' } -WorkspaceRoot $work -Authorize SwitchBranch
        Assert-QuietDevWorkflowEqual ($result.Plan.Variant + '|' + (& $steps $result)) 'worktree|Succeeded>git=Succeeded,git=Succeeded' 'start of a feature, in a worktree by default'
        $panel = [IO.Path]::Combine($root, 'QuietCli.PoSh.worktrees', 'panel')
        if (![IO.File]::Exists([IO.Path]::Combine($panel, 'scripts', 'Build-Workspace.ps1'))) { throw 'The worktree was added beside the checkout.' }
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $panel
        Assert-QuietDevWorkflowEqual @($status.Fact.Branch, $status.Fact.InWorktree, $status.Place, $status.Fact.Ahead, $status.State.Next) @('feature/panel', $true, 'worktree', 0, 'prepare') 'status of the new worktree'
        Assert-QuietDevWorkflowEqual (Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work).Fact.Branch 'develop' 'the checkout stays on its branch'

        # A task of the worktree runs in the worktree; one bound to the main checkout runs there, on the worktree's facts.
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task check -WorkspaceRoot $panel
        Assert-QuietDevWorkflowEqual (& $recorded) @('Invoke-WorkspaceChecks.ps1 in panel: ') 'a task of the worktree runs in it'
        Assert-QuietDevWorkflowEqual (& $refusal @{ Task = 'finish'; WorkspaceRoot = $panel }) 'WorkflowAuthorizationRequired: finish needs DeleteWorktree' 'finish without its authorization'
        if (![IO.Directory]::Exists($panel)) { throw 'An unauthorized finish removes nothing.' }
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task finish -WorkspaceRoot $panel -Authorize DeleteWorktree
        Assert-QuietDevWorkflowEqual (& $steps $result) 'Succeeded>git=Succeeded' 'finish'
        if ([IO.Directory]::Exists([IO.Path]::Combine($panel, 'scripts'))) { throw 'finish removes the worktree.' }
        if (!$result.Run.LogDirectory.StartsWith([IO.Path]::Combine($result.Status.MainRoot, '.tmp', 'dev'), [StringComparison]::Ordinal)) { throw ('A task bound to the main checkout logs there: ' + $result.Run.LogDirectory) }
        # A worktree with uncommitted work is not removed: git refuses, and the task reports the failure.
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task start -Parameter @{ Kind = 'feature'; Name = 'board' } -WorkspaceRoot $work -Authorize SwitchBranch
        $board = [IO.Path]::Combine($root, 'QuietCli.PoSh.worktrees', 'board')
        [IO.File]::WriteAllText([IO.Path]::Combine($board, 'draft.txt'), "draft`n", $utf8)
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task finish -WorkspaceRoot $board -Authorize DeleteWorktree
        Assert-QuietDevWorkflowEqual (& $steps $result) 'Failed>git=Failed' 'finish of a worktree with uncommitted work'
        if (![IO.File]::Exists([IO.Path]::Combine($board, 'draft.txt'))) { throw 'Uncommitted work survives a refused finish.' }
    }

    $cases['at a console a task shows its views, asks what is missing and takes the answer as its authorization; the board runs one task per choice'] = {
        $runtime = New-QuietWorkflowRuntime
        $fixture = New-QuietDevWorkflowTestRepository -Runtime $runtime -RootDirectory $RootDirectory -WorkspaceRoot $WorkspaceRoot
        $work = $fixture.Work
        $calls = $fixture.Calls
        $recorded = { if ([IO.File]::Exists($calls)) { @([IO.File]::ReadAllLines($calls)) } else { @() } }
        $asked = { param($console) @($console.State.Requests | ForEach-Object { '{0}:{1}:{2}:{3}:{4}' -f $_.Kind, $_.Name, ($_.Choices -join ','), $_.Example, $_.Optional }) }
        $steps = { param($result) $result.Run.State + '>' + (($result.Run.Steps | ForEach-Object { $_.Target + '=' + $_.State }) -join ',') }
        [IO.File]::WriteAllText([IO.Path]::Combine($work, 'keys.txt'), "keys`n", $fixture.Utf8)

        # commit: the pending paths are shown, then the message is asked, then the script receives it.
        $console = New-QuietWorkflowScriptedConsole -Answer 'Typed at the console'
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task commit -WorkspaceRoot $work -Console $console
        Assert-QuietDevWorkflowEqual (& $steps $result) 'Succeeded>Commit-Workspace.ps1=Succeeded' 'commit asked at the console'
        Assert-QuietDevWorkflowEqual (& $recorded) @('Commit-Workspace.ps1 in work: Message=Typed at the console') 'call of commit'
        Assert-QuietDevWorkflowEqual @($console.State.Requests | ForEach-Object { $_.Kind + ':' + $_.Name + ':' + $_.Title }) @('Text:Message:Commit message: the resulting behaviour') 'what commit asks'
        Assert-QuietDevWorkflowEqual @($console.State.Notes) @('pending paths: 1', '  ?? keys.txt') 'the view of commit'
        [IO.File]::Delete($calls)
        # A value the caller gave is not asked; a console that cannot ask still shows the view, and the refusal stands.
        $console = New-QuietWorkflowScriptedConsole
        $null = Invoke-QuietDevWorkflow -Runtime $runtime -Task commit -Parameter @{ Message = 'given' } -WorkspaceRoot $work -Console $console
        Assert-QuietDevWorkflowEqual ((& $recorded) -join '/') 'Commit-Workspace.ps1 in work: Message=given' 'commit with a given message'
        Assert-QuietDevWorkflowEqual $console.State.Requests.Count 0 'questions when the message is given'
        [IO.File]::Delete($calls)
        $shown = [Collections.Generic.List[string]]::new()
        $plain = New-QuietWorkflowPlainConsole -Note { param($line) $shown.Add($line) }.GetNewClosure()
        $refused = $null
        try { $null = Invoke-QuietDevWorkflow -Runtime $runtime -Task commit -WorkspaceRoot $work -Console $plain } catch { $refused = $_.Exception.Message }
        Assert-QuietDevWorkflowEqual $refused 'WorkflowParameterMissing: commit needs Message' 'commit on a console that cannot ask'
        Assert-QuietDevWorkflowEqual @($shown) @('pending paths: 1', '  ?? keys.txt') 'the view on a console that cannot ask'
        foreach ($index in 1..3) { [IO.File]::WriteAllText([IO.Path]::Combine($work, "more-$index.txt"), 'x') }
        $status = Get-QuietDevWorkflowStatus -Runtime $runtime -WorkspaceRoot $work
        Assert-QuietDevWorkflowEqual @(Get-QuietDevWorkflowView -Runtime $runtime -Status $status -Name Pending -Limit 2) @('pending paths: 4', '  ?? keys.txt', '  ?? more-1.txt', '  ... and 2 more') 'a view is bounded and says what it leaves out'
        Assert-QuietDevWorkflowEqual @('Checks', 'ReleasePlan' | ForEach-Object { Get-QuietDevWorkflowView -Runtime $runtime -Status $status -Name $_ }) @('checks: not observed', 'release plan: not observed') 'views of facts that are not observed'
        $refused = $null
        try { $null = Get-QuietDevWorkflowView -Runtime $runtime -Status $status -Name pending } catch { $refused = $_.Exception.Message }
        Assert-QuietDevWorkflowEqual $refused 'DevWorkflowViewUnknown: pending' 'an unknown view'
        foreach ($index in 1..3) { [IO.File]::Delete([IO.Path]::Combine($work, "more-$index.txt")) }

        # push: the commits ahead are shown, the optional file is asked, and the answer of the person is the authorization.
        & $fixture.Git $work @('add', '--all')
        & $fixture.Git $work @('commit', '--quiet', '-m', 'keys')
        $logs = { @([IO.Directory]::GetDirectories([IO.Path]::Combine($work, '.tmp', 'dev'))).Count }
        $before = & $logs
        $console = New-QuietWorkflowScriptedConsole -Answer '', $false
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task push -WorkspaceRoot $work -Console $console
        Assert-QuietDevWorkflowEqual (& $steps $result) 'Declined>Push-Workspace.ps1=Declined' 'push declined at the console'
        Assert-QuietDevWorkflowEqual @(& $recorded).Count 0 'calls of a declined push'
        Assert-QuietDevWorkflowEqual (& $asked $console) @('Text:CommentFile::artifacts/*.md:True', 'Confirm:Push:::False') 'what push asks'
        $notes = @($console.State.Notes)
        if ($notes[0] -cne 'commits ahead: 1' -or $notes[1] -cnotmatch '\A  [0-9a-f]{7,} keys\z') { throw ('push shows the commits ahead: ' + ($notes -join ' / ')) }
        Assert-QuietDevWorkflowEqual @($notes | Select-Object -Skip 2) @(('task push would run in ' + $result.Status.WorkspaceRoot + ':'), '  1 Push-Workspace.ps1 -Branch fix/keys') 'the steps shown before the question'
        Assert-QuietDevWorkflowEqual @(Format-QuietDevWorkflowRun -Result $result) @('task push: declined', '  1 declined  Push-Workspace.ps1 -Branch fix/keys') 'lines of a declined run'
        Assert-QuietDevWorkflowEqual (& $logs) $before 'log folders after a declined task'
        # A file that matches the pattern is offered; yes authorizes, once.
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($work, 'artifacts'))
        [IO.File]::WriteAllText([IO.Path]::Combine($work, 'artifacts', 'note.md'), "note`n", $fixture.Utf8)
        $console = New-QuietWorkflowScriptedConsole -Answer 'artifacts/note.md', $true
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task push -WorkspaceRoot $work -Console $console
        Assert-QuietDevWorkflowEqual (& $steps $result) 'Succeeded>Push-Workspace.ps1=Succeeded' 'push authorized at the console'
        Assert-QuietDevWorkflowEqual (& $recorded) @('Push-Workspace.ps1 in work: Branch=fix/keys; PrCommentBodyFile=artifacts/note.md') 'call of push'
        Assert-QuietDevWorkflowEqual (& $asked $console)[0] 'Select:CommentFile:artifacts/note.md::True' 'a file that matches is offered'
        [IO.File]::Delete($calls)
        $console = New-QuietWorkflowScriptedConsole -Answer $null
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task push -WorkspaceRoot $work -Console $console -Authorize Push
        Assert-QuietDevWorkflowEqual ((& $recorded) -join '/') 'Push-Workspace.ps1 in work: Branch=fix/keys' 'push authorized by the caller'
        Assert-QuietDevWorkflowEqual $console.State.Requests.Count 1 'an authorization the caller gave is not asked'
        [IO.File]::Delete($calls)
        # A preview asks for the parameters, never for the authorization.
        $console = New-QuietWorkflowScriptedConsole -Answer $null
        $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task push -WorkspaceRoot $work -Console $console -WhatIf
        Assert-QuietDevWorkflowEqual ((& $steps $result) + '|' + $console.State.Requests.Count + '|' + @(& $recorded).Count) 'Planned>Push-Workspace.ps1=Planned|1|0' 'a preview at the console'

        # The board: the status, a choice, the task, again. The default choice is the next task.
        $console = New-QuietWorkflowScriptedConsole -Answer $null, 'merge', 'refresh', 'quit'
        $results = @(Invoke-QuietDevWorkflowBoard -Runtime $runtime -Console $console -WorkspaceRoot $work)
        Assert-QuietDevWorkflowEqual @($results | ForEach-Object { $_.Task + '=' + $_.Run.State }) @('prepare=Succeeded') 'tasks started from the board'
        Assert-QuietDevWorkflowEqual (& $recorded) @('Initialize-Workspace.ps1 in work: Restore=True', 'Initialize-TestTools.ps1 in work: ', 'Build-Workspace.ps1 in work: ') 'calls of the task chosen by default'
        $menus = @($console.State.Requests)
        Assert-QuietDevWorkflowEqual @($menus | ForEach-Object { $_.Kind + ':' + $_.Name + ':' + $_.Title + ':' + $_.Default }) @(1..4 | ForEach-Object { 'Select:Task:What next?:prepare' }) 'the menu of each round'
        foreach ($name in 'start', 'prepare', 'check', 'push', 'merge', 'refresh', 'quit') { if ($menus[0].Choices -cnotcontains $name) { throw ('The menu offers ' + $name + ': ' + ($menus[0].Choices -join ',')) } }
        if ($menus[0].Choices -ccontains 'finish' -or $menus[0].Choices -ccontains 'release') { throw ('The menu offers only what can be named here: ' + ($menus[0].Choices -join ',')) }
        Assert-QuietDevWorkflowEqual ($menus[0].Choices[-2] + '|' + $menus[0].Choices[-1] + '|' + $menus[0].Labels['prepare']) 'refresh|quit|Restore resources, test tools and binaries.' 'the end of the menu and a label'
        $notes = @($console.State.Notes)
        Assert-QuietDevWorkflowEqual @($notes | Where-Object { $_ -clike 'Quietly flow on branch fix/keys at *' }).Count 4 'the status is shown at each round'
        foreach ($line in 'task prepare: succeeded', 'checks: not observed', 'refused: WorkflowFactNotObserved: task merge reads PullRequest') {
            if ($notes -cnotcontains $line) { throw ('The board shows <' + $line + '>: ' + ($notes -join ' / ')) }
        }
        [IO.File]::Delete($calls)
        # A preview of the board starts nothing; a console that cannot ask has no board; the rounds are bounded.
        $console = New-QuietWorkflowScriptedConsole -Answer 'check', 'quit'
        $results = @(Invoke-QuietDevWorkflowBoard -Runtime $runtime -Console $console -WorkspaceRoot $work -WhatIf)
        Assert-QuietDevWorkflowEqual (@($results | ForEach-Object { $_.Task + '=' + $_.Run.State }) + @(& $recorded).Count) @('check=Planned', 0) 'a preview of the board'
        $refused = $null
        try { $null = Invoke-QuietDevWorkflowBoard -Runtime $runtime -Console (New-QuietWorkflowPlainConsole) -WorkspaceRoot $work } catch { $refused = $_.Exception.Message }
        Assert-QuietDevWorkflowEqual $refused 'DevWorkflowBoardNeedsPerson: the board asks, and this console cannot.' 'the board without a person'
        $console = New-QuietWorkflowScriptedConsole -Answer 'refresh', 'refresh', 'refresh'
        $results = @(Invoke-QuietDevWorkflowBoard -Runtime $runtime -Console $console -WorkspaceRoot $work -MaxRounds 2)
        Assert-QuietDevWorkflowEqual ($results.Count.ToString() + '|' + $console.State.Requests.Count) '0|2' 'the rounds of the board are bounded'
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
