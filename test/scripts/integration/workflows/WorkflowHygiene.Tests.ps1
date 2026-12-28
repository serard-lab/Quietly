#requires -Version 7.7
Set-StrictMode -Version Latest
# Rules every workflow and composite action follows, whatever it does: pinned runner images, bounded jobs, pull
# request runs that replace their older ones, no expression pasted into a script, and no falsy value selected by &&.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $root=Get-QuietTestWorkspaceRoot
    # The pinned YAML parser shipped with Core.
    $null=[Reflection.Assembly]::LoadFrom([IO.Path]::Combine($root,'src','Core','src','Quietly','resources','yaml','YamlDotNet.dll'))
    $parser=[YamlDotNet.Serialization.DeserializerBuilder]::new().Build()
    $read={param([string]$Path)[IO.File]::ReadAllText($Path,[Text.Encoding]::UTF8)}
    $workflows=@(Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'.github','workflows')) -Filter '*.yml' -File|Sort-Object Name|ForEach-Object {
        $text=& $read $_.FullName
        [pscustomobject]@{Name=$_.Name;Text=$text;Document=$parser.Deserialize($text)}
    })
    $actions=@(Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'.github','actions')) -Directory|Sort-Object Name|ForEach-Object {
        $text=& $read ([IO.Path]::Combine($_.FullName,'action.yml'))
        [pscustomobject]@{Name=$_.Name;Text=$text;Document=$parser.Deserialize($text)}
    })
    # Every job that has its own runner, as (owner, job).
    $jobs=@(foreach($workflow in $workflows){foreach($name in @($workflow.Document['jobs'].Keys)){
        $job=$workflow.Document['jobs'][$name]
        if($job.ContainsKey('runs-on')){[pscustomobject]@{Owner=$workflow.Name+'/'+$name;Workflow=$workflow;Job=$job}}
    }})
    # Every step of every job and action, as (owner, step).
    $steps=@(
        foreach($entry in $jobs){foreach($step in @($entry.Job['steps'])){[pscustomobject]@{Owner=$entry.Owner;Step=$step}}}
        foreach($action in $actions){foreach($step in @($action.Document['runs']['steps'])){[pscustomobject]@{Owner='actions/'+$action.Name;Step=$step}}}
    )
    # The parser reads the trigger key `on` as the boolean true.
    $triggers={param($Document) foreach($key in @($Document.Keys)){if([string]$key -cin @('on','true','True')){return $Document[$key]}}}
}

Describe 'Runner images' {
    It 'names no floating image in a workflow, an action or the matrix scripts' {
        $sources=@($workflows|ForEach-Object {[pscustomobject]@{Name=$_.Name;Text=$_.Text}})+@($actions|ForEach-Object {[pscustomobject]@{Name='actions/'+$_.Name;Text=$_.Text}})
        foreach($relative in 'scripts/lib/GitHubCi.psm1','scripts/Select-GitHubCiMatrix.ps1'){$sources+=[pscustomobject]@{Name=$relative;Text=(& $read ([IO.Path]::Combine($root,$relative)))}}
        $sources.Count|Should -BeGreaterThan 20
        foreach($source in $sources){$source.Text|Should -Not -Match '\b(?:ubuntu|windows|macos)-latest\b' -Because "$($source.Name) must name its runner image by version"}
    }

    It 'runs every job on a reviewed image, a matrix value or an input' {
        $reviewed='ubuntu-26.04','ubuntu-24.04-arm','windows-2025','windows-11-arm'
        $jobs.Count|Should -BeGreaterThan 30
        foreach($entry in $jobs){
            $runner=$entry.Job['runs-on']
            if($runner -is [string]){
                ($runner -cin $reviewed -or $runner -cmatch '\A\$\{\{ (?:matrix|inputs)(?:\.[a-z_]+)+ \}\}\z')|Should -BeTrue -Because "$($entry.Owner) runs on '$runner'"
            }else{
                # A label list selects a self-hosted runner.
                @($runner)|Should -Contain 'self-hosted' -Because "$($entry.Owner) lists runner labels"
            }
        }
        # A script that builds a matrix names images too: script-selection of tooling-ci.yml does.
        foreach($source in @($workflows)+@($actions)){foreach($image in [regex]::Matches($source.Text,'\b(?:ubuntu|windows|macos)-[0-9][0-9A-Za-z.-]*')){$image.Value|Should -BeIn $reviewed -Because "$($source.Name) names it"}}
    }

    It 'repeats no native Linux target in a workflow or an action' {
        # scripts/lib/GitHubCi.psm1 names the four targets once; a job reads them through
        # Select-GitHubCiMatrix.ps1 -TargetsOnly, so a runner image is bumped in one place.
        Import-QuietTestLibrary -Name GitHubCi|Out-Null
        $targets=@((Get-GitHubCiLinuxMatrix).include)
        (@($targets|ForEach-Object {$_.platform+'/'+$_.rid+'@'+$_.runner}) -join ',')|Should -BeExactly 'debian/linux-x64@ubuntu-26.04,alpine/linux-musl-x64@ubuntu-26.04,debian/linux-arm64@ubuntu-24.04-arm,alpine/linux-musl-arm64@ubuntu-24.04-arm'
        foreach($source in @($workflows)+@($actions)){
            $source.Text|Should -Not -Match '\blinux-(?:musl-)?(?:x64|arm64)\b' -Because "$($source.Name) must read the Linux targets from the matrix"
        }
    }

    It 'gives the matrix scripts the reviewed images' {
        Import-QuietTestLibrary -Name GitHubCi|Out-Null
        $lock=Get-Content -LiteralPath ([IO.Path]::Combine($root,'build','powershell-hosts.lock.json')) -Raw -Encoding utf8|ConvertFrom-Json
        (@((Get-GitHubCiWindowsMatrix -HostLock $lock).Matrix.include|ForEach-Object {$_.rid+'@'+$_.image}|Sort-Object -Unique -CaseSensitive)) -join ','|Should -BeExactly 'win-arm64@windows-11-arm,win-x64@windows-2025'
    }
}

Describe 'Job bounds' {
    It 'bounds every job that has a runner' {
        foreach($entry in $jobs){
            $entry.Job.ContainsKey('timeout-minutes')|Should -BeTrue -Because "$($entry.Owner) would otherwise run for up to six hours"
            # No upper bound here: the self-hosted qualification runs longer than a hosted job may.
            [int]$entry.Job['timeout-minutes']|Should -BeGreaterThan 0
        }
    }

    It 'bounds the profile validation jobs to ten minutes' {
        foreach($name in 'ci.yml','workspace-component-ci.yml'){
            $job=(@($workflows|Where-Object Name -CEQ $name)[0]).Document['jobs']['validate']
            [int]$job['timeout-minutes']|Should -Be 10 -Because "$name validates a profile without building"
        }
    }
}

Describe 'Pull request concurrency' {
    It 'replaces the older run of a pull request in <Name>, and only that one' -ForEach @(
        # Only companions-ci.yml reacts to an edit: a title-only one gets a run of its own, which replaces nothing.
        @{Name='companions-ci.yml';Group='quietly-companions';Unless=" && !(github.event.action == 'edited' && github.event.changes.body == null && github.event.changes.base == null)"}
        @{Name='scripts-docs-check.yml';Group='quietly-scripts-docs-check';Unless=''}
    ) {
        $document=(@($workflows|Where-Object Name -CEQ $Name)[0]).Document
        $document['concurrency']['group']|Should -BeExactly ($Group+"-`${{ github.event_name == 'pull_request'"+$Unless+" && github.ref || github.run_id }}")
        $document['concurrency']['cancel-in-progress']|Should -BeExactly "`${{ github.event_name == 'pull_request' }}"
    }

    It 'declares concurrency in every workflow that a pull request push starts' {
        $started=@(foreach($workflow in $workflows){
            $on=& $triggers $workflow.Document
            if($on -isnot [Collections.IDictionary] -or !$on.ContainsKey('pull_request')){continue}
            $pullRequest=$on['pull_request']
            # A workflow that only reacts to the close of a pull request has no older run to replace.
            if($pullRequest -is [Collections.IDictionary] -and $pullRequest.ContainsKey('types') -and (@($pullRequest['types']) -join ',') -ceq 'closed'){continue}
            $workflow
        })
        ($started.Name|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'companions-ci.yml,scripts-docs-check.yml'
        foreach($workflow in $started){$workflow.Document.ContainsKey('concurrency')|Should -BeTrue -Because "$($workflow.Name) piles up runs on quick pushes"}
    }

    It 'runs the shared check registry in one workflow only, on every pull request and develop push' {
        # A second workflow that ran it on the same events would check the same revision twice.
        $runners=@(foreach($entry in $steps){if(([string]$entry.Step['run']) -cmatch 'Invoke-WorkspaceChecks\.ps1|Sync-(?:Docs)?Credits\.ps1'){$entry.Owner}})
        $automatic=@(foreach($owner in $runners){
            $on=& $triggers (@($workflows|Where-Object Name -CEQ $owner.Split('/')[0])[0]).Document
            if($on -is [Collections.IDictionary] -and ($on.ContainsKey('pull_request') -or $on.ContainsKey('push'))){$owner}
        })
        $automatic -join ','|Should -BeExactly 'companions-ci.yml/source-checks'
        $on=& $triggers (@($workflows|Where-Object Name -CEQ 'companions-ci.yml')[0]).Document
        foreach($eventName in 'pull_request','push'){$on[$eventName].ContainsKey('paths')|Should -BeFalse -Because 'the registry runs whatever changed'}
        (& $triggers (@($workflows|Where-Object Name -CEQ 'sync-credits-check.yml')[0]).Document).Keys -join ','|Should -BeExactly 'workflow_dispatch'
    }

    It 'runs no job for a draft and starts again when the pull request is ready for review' {
        foreach($workflow in $workflows){
            $on=& $triggers $workflow.Document
            if($on -isnot [Collections.IDictionary] -or !$on.ContainsKey('pull_request')){continue}
            $types=@($on['pull_request']['types'])
            # Closing a draft cleans up after it like any other pull request.
            if(($types -join ',') -ceq 'closed'){continue}
            $types|Should -Contain 'ready_for_review' -Because "$($workflow.Name) must start once the draft is ready"
            $jobs=$workflow.Document['jobs']
            # A job without needs starts on its own, so it reads the draft state; a needing job stops on a skipped one,
            # unless a status function makes it run anyway without requiring a job that succeeded.
            foreach($name in @($jobs.Keys)){
                $condition=[string]$jobs[$name]['if']
                if(!$jobs[$name].ContainsKey('needs') -or ($condition -cmatch 'always\(\)' -and $condition -cnotmatch "needs\.[a-z-]+\.result == 'success'")){
                    $condition|Should -Match ([regex]::Escape('!github.event.pull_request.draft')) -Because "$($workflow.Name)/$name must skip a draft"
                }
            }
        }
    }

    It 'gives every concurrency group its own name' {
        $groups=@($workflows|Where-Object {$_.Document.ContainsKey('concurrency')}|ForEach-Object {([string]$_.Document['concurrency']['group']) -creplace '\$\{\{.*\z',''})
        $groups.Count|Should -BeGreaterThan 3
        @($groups|Sort-Object -Unique -CaseSensitive).Count|Should -Be $groups.Count
    }
}

Describe 'Scripts and expressions' {
    It 'pastes no workflow expression into a script' {
        $seen=0
        foreach($entry in $steps){
            if(!$entry.Step.ContainsKey('run')){continue}
            $seen++
            [string]$entry.Step['run']|Should -Not -Match '\$\{\{' -Because "$($entry.Owner) must read context values from env"
        }
        $seen|Should -BeGreaterThan 100
    }

    It 'selects no falsy value with &&, which would always yield the operand after ||' {
        # In an expression, a && b || c yields c whenever b is false, 0, '' or null: `inputs.mutation_parallel && 0 || 1`
        # ran every script mutation batch with one worker. Negate the condition to put such a value after ||.
        $seen=0
        foreach($file in @($workflows)+@($actions)){
            $seen+=[regex]::Matches($file.Text,'&&[^|\n]*\|\|').Count
            $file.Text|Should -Not -Match '&&\s*(false|-?0|''''|""|null)\s*\|\|' -Because "$($file.Name) selects a falsy value with &&"
        }
        $seen|Should -BeGreaterThan 0 -Because 'the workflows choose values with && and ||'
    }

    It 'pushes a bot commit to the branch named by the runner environment' {
        foreach($name in 'packages-update.yml','scripts-docs-apply.yml','sync-credits-apply.yml'){
            (@($workflows|Where-Object Name -CEQ $name)[0]).Text|Should -Match 'git push origin "HEAD:\$env:GITHUB_REF"' -Because $name
        }
    }
}

Describe 'Pinned PowerShell host' {
    BeforeAll {
        # A step that prepares the pinned host. The host script alone declares an older version, the runner's own.
        $prepares={param($Step)([string]$Step['uses']) -cin './.github/actions/setup-powershell','./.github/actions/bootstrap' -or ([string]$Step['run']) -match 'Initialize-PowerShellHost\.ps1'}
        # A PowerShell step that runs or imports a script, a module or a manifest of the repository.
        $runs={param($Step)
            $text=[string]$Step['run']
            (([string]$Step['shell']) -ceq 'pwsh' -or $text -match '\bpwsh\b') -and $text -match 'scripts/|\.ps1\b|\.psm1\b|\.psd1\b|Import-Module'
        }
        # The local actions that run such a step before preparing a host of their own.
        $early=@(foreach($action in $actions){
            foreach($step in @($action.Document['runs']['steps'])){
                if(& $prepares $step){break}
                if(& $runs $step){'./.github/actions/'+$action.Name;break}
            }
        })
    }

    It 'runs no repository PowerShell in a job before the pinned host' {
        # The runner's pwsh is older than the PowerShell 7.7 that the scripts require, and #requires refuses them.
        $early|Should -Contain './.github/actions/result-cache-use'
        $found=@(foreach($entry in $jobs){
            $index=0
            foreach($step in @($entry.Job['steps'])){
                $index++
                if(& $prepares $step){break}
                if((& $runs $step) -or ([string]$step['uses']) -cin $early){'{0} step {1}' -f $entry.Owner,$index}
            }
        })
        $found -join ', '|Should -BeNullOrEmpty
    }
}

Describe 'Symbolic links on Windows runners' {
    It 'allows them in every job, right after the pinned host' {
        $command='./scripts/Enable-WindowsSymbolicLinks.ps1 -Confirm:$false'
        $setup=@((@($actions|Where-Object Name -CEQ 'setup-powershell')[0]).Document['runs']['steps'])
        $setup[-1]['run']|Should -BeExactly $command
        $setup[-1]['if']|Should -BeExactly "runner.os == 'Windows'"
        $direct=@(foreach($entry in $jobs){
            $own=@($entry.Job['steps'])
            $index=@(0..($own.Count-1)|Where-Object {([string]$own[$_]['run']) -match 'Initialize-PowerShellHost\.ps1'})
            # A job whose image comes from a matrix or an input may run on Windows.
            if(!$index.Count -or ([string]$entry.Job['runs-on']) -match '\Aubuntu-'){continue}
            $own[$index[0]+1]['run']|Should -BeExactly $command -Because $entry.Owner
            $own[$index[0]+1].ContainsKey('if')|Should -BeFalse -Because $entry.Owner
            $entry.Owner
        })
        ($direct|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'ci.yml/windows,publish-psgallery.yml/package,publish-psgallery.yml/publish'
    }
}

Describe 'PowerShell host archive cache' {
    BeforeAll {
        $setup=(@($actions|Where-Object Name -CEQ 'setup-powershell')[0]).Document['runs']['steps']
        $resources=(@($actions|Where-Object Name -CEQ 'cache-resources')[0]).Document
        $hostKey={param([string]$Channel)"serard-lab-quietly-host-`${{ runner.os }}-`${{ runner.arch }}-$Channel-`${{ hashFiles('build/powershell-hosts.lock.json') }}"}
    }

    It 'restores the stable host archive on every OS before preparing the host' {
        $setup.Count|Should -Be 3
        [string]$setup[0]['uses']|Should -Match '\Aactions/cache@[a-f0-9]{40}\z'
        $setup[0].ContainsKey('if')|Should -BeFalse -Because 'a Linux job downloads the archive again without this cache'
        $setup[0]['with']['path']|Should -BeExactly '.cache/powershell-hosts'
        $setup[0]['with']['key']|Should -BeExactly (& $hostKey 'stable')
        $setup[0]['with'].ContainsKey('restore-keys')|Should -BeFalse
        [string]$setup[1]['run']|Should -Match 'Initialize-PowerShellHost\.ps1 -Channel stable '
    }

    It 'caches a host archive in cache-resources only for a job that names its channel' {
        $resources['inputs']['host-channel']['default']|Should -BeExactly ''
        $step=@($resources['runs']['steps']|Where-Object {$_['with']['path'] -ceq '.cache/powershell-hosts'})
        $step.Count|Should -Be 1
        $step[0]['if']|Should -BeExactly "inputs.host-channel != ''"
        $step[0]['with']['key']|Should -BeExactly (& $hostKey '${{ inputs.host-channel }}')
    }

    It 'names a host channel exactly in the jobs that prepare their host themselves' {
        $named=@();$direct=@()
        foreach($entry in $jobs){
            $own=@($entry.Job['steps'])
            $uses=@($own|ForEach-Object {[string]$_['uses']})
            $channel=@($own|Where-Object {([string]$_['uses']) -ceq './.github/actions/cache-resources' -and $_.ContainsKey('with') -and $_['with'].ContainsKey('host-channel')})
            if($channel.Count){$named+=$entry.Owner}
            $prepares=@($own|Where-Object {([string]$_['run']) -match 'Initialize-PowerShellHost\.ps1'}).Count -gt 0
            if($prepares -and $uses -cnotcontains './.github/actions/setup-powershell'){$direct+=$entry.Owner}
        }
        ($named|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'ci.yml/windows,publish-psgallery.yml/package,publish-psgallery.yml/publish'
        # The cache cleanup prepares its host without any cache: one it saved would land in the scope it has just emptied.
        ($direct|Sort-Object -CaseSensitive) -join ','|Should -BeExactly ((@($named)+'pr-cache-cleanup.yml/cleanup'|Sort-Object -CaseSensitive) -join ',')
    }
}

Describe 'Secrets of a reusable workflow' {
    BeforeAll {
        # The secrets each reusable workflow declares under on.workflow_call, by file name.
        $declared=@{}
        foreach($workflow in $workflows){
            $on=& $triggers $workflow.Document
            if($on -isnot [Collections.IDictionary] -or !$on.ContainsKey('workflow_call')){continue}
            $call=$on['workflow_call']
            $declared[$workflow.Name]=@(if($call -is [Collections.IDictionary] -and $call.ContainsKey('secrets')){$call['secrets'].Keys})
        }
    }

    It 'declares every secret it reads' {
        # A called workflow sees only the secrets its caller passes: an undeclared one, even a secret of the job's
        # own environment, is an empty string and raises no error.
        $declared.Count|Should -BeGreaterThan 3
        $reading=@()
        foreach($workflow in @($workflows|Where-Object {$declared.ContainsKey($_.Name)})){
            $read=@([regex]::Matches($workflow.Text,'\bsecrets\.([A-Za-z_][A-Za-z0-9_]*)')|ForEach-Object {$_.Groups[1].Value}|Where-Object {$_ -cne 'GITHUB_TOKEN'}|Sort-Object -Unique -CaseSensitive)
            foreach($name in $read){$declared[$workflow.Name]|Should -Contain $name -Because "$($workflow.Name) reads secrets.$name"}
            if($read.Count){$reading+=$workflow.Name}
        }
        $reading -join ','|Should -BeExactly 'publish-psgallery.yml'
    }

    It 'receives its secrets by name, never through secrets: inherit' {
        $passing=@()
        foreach($workflow in $workflows){foreach($name in @($workflow.Document['jobs'].Keys)){
            $job=$workflow.Document['jobs'][$name]
            if(!$job.ContainsKey('secrets')){continue}
            $owner=$workflow.Name+'/'+$name
            $job['secrets']|Should -BeOfType ([Collections.IDictionary]) -Because "$owner must name each secret it hands over"
            $called=([string]$job['uses']) -creplace '\A\./\.github/workflows/',''
            $declared.ContainsKey($called)|Should -BeTrue -Because "$owner passes secrets to '$($job['uses'])'"
            foreach($secret in @($job['secrets'].Keys)){$declared[$called]|Should -Contain $secret -Because "$owner passes $secret to $called"}
            $passing+=$owner
        }}
        $passing -join ','|Should -BeExactly 'release-tags.yml/release'
    }
}

Describe 'pr-cache-cleanup.yml' {
    BeforeAll {
        $cleanup=(@($workflows|Where-Object Name -CEQ 'pr-cache-cleanup.yml')[0]).Document
        $job=$cleanup['jobs']['cleanup']
    }

    It 'runs only when a pull request closes' {
        $on=& $triggers $cleanup
        @($on.Keys) -join ','|Should -BeExactly 'pull_request'
        @($on['pull_request']['types']) -join ','|Should -BeExactly 'closed'
    }

    It 'may delete caches in its one job and nowhere else' {
        @($cleanup['permissions'].Keys) -join ','|Should -BeExactly 'contents'
        $cleanup['permissions']['contents']|Should -BeExactly 'read'
        @($cleanup['jobs'].Keys) -join ','|Should -BeExactly 'cleanup'
        (@($job['permissions'].Keys)|Sort-Object) -join ','|Should -BeExactly 'actions,contents'
        $job['permissions']['actions']|Should -BeExactly 'write'
        $job['permissions']['contents']|Should -BeExactly 'read'
    }

    It 'skips a pull request from a fork, whose token cannot delete' {
        $job['if']|Should -BeExactly 'github.event.pull_request.head.repo.full_name == github.repository'
    }

    It 'runs the script of the base branch, never the one the pull request proposed' {
        $checkout=@($job['steps']|Where-Object {([string]$_['uses']) -clike 'actions/checkout@*'})
        $checkout.Count|Should -Be 1
        $checkout[0]['with']['ref']|Should -BeExactly '${{ github.event.pull_request.base.ref }}'
        [string]$checkout[0]['with']['persist-credentials']|Should -BeExactly 'false'
    }

    It 'deletes the caches of the closed pull request and the mutation seeds of its runs, and saves no cache of its own' {
        $steps=@($job['steps'])
        $steps.Count|Should -Be 3
        @($steps|Where-Object {([string]$_['uses']) -match 'cache|setup-powershell|bootstrap'}).Count|Should -Be 0 -Because 'a cache saved here lands in the scope the job has just emptied'
        # The runner's pwsh is older than the PowerShell 7.7 that the script requires: the host comes first, uncached.
        [string]$steps[1]['run']|Should -Match '\A\$hostInfo=\./scripts/Initialize-PowerShellHost\.ps1 -Channel stable '
        [string]$steps[1]['run']|Should -Match '\$env:GITHUB_PATH'
        $steps[2]['run']|Should -BeExactly './scripts/Remove-PullRequestCaches.ps1 -Repository $env:GITHUB_REPOSITORY -Number ([int]$env:PULL_REQUEST) -HeadBranch $env:HEAD_BRANCH -RepositoryId ([long]$env:GITHUB_REPOSITORY_ID) -Apply -Confirm:$false'
        $steps[2]['env']['PULL_REQUEST']|Should -BeExactly '${{ github.event.pull_request.number }}'
        $steps[2]['env']['HEAD_BRANCH']|Should -BeExactly '${{ github.event.pull_request.head.ref }}'
        $steps[2]['env']['GH_TOKEN']|Should -BeExactly '${{ github.token }}'
        (@($steps[2]['env'].Keys)|Sort-Object) -join ','|Should -BeExactly 'GH_TOKEN,HEAD_BRANCH,PULL_REQUEST'
    }
}

Describe 'Permissions of a reusable workflow' {
    BeforeAll {
        $rank=@{none=0;read=1;write=2}
        # A permissions value as scope -> level; read-all and write-all grant every scope named anywhere.
        $scopes=@('actions','attestations','checks','contents','deployments','id-token','issues','models','discussions','packages','pages','pull-requests','repository-projects','security-events','statuses')
        $levels={param($Value)
            $map=@{}
            if($Value -is [string]){$level=$Value -creplace '-all\z','';foreach($scope in $scopes){$map[$scope]=$level};return $map}
            foreach($scope in @($Value.Keys)){$map[[string]$scope]=[string]$Value[$scope]}
            $map
        }
        $byName=@{};foreach($workflow in $workflows){$byName[$workflow.Name]=$workflow}
        # What one job of a workflow holds: its own permissions, else those of its workflow, else nothing declared.
        $held={param($Workflow,$Job)
            if($Job.ContainsKey('permissions')){return ,(& $levels $Job['permissions'])}
            if($Workflow.Document.ContainsKey('permissions')){return ,(& $levels $Workflow.Document['permissions'])}
            $null
        }
        # Every job that calls a reusable workflow of this repository, with what it grants and what the callee asks.
        $calls=@(foreach($workflow in $workflows){foreach($name in @($workflow.Document['jobs'].Keys)){
            $job=$workflow.Document['jobs'][$name]
            if(([string]$job['uses']) -cnotmatch '\A\./\.github/workflows/(?<callee>[^/]+\.yml)\z'){continue}
            $callee=$byName[$Matches['callee']]
            $asked=@{}
            $sources=@(if($callee.Document.ContainsKey('permissions')){,(& $levels $callee.Document['permissions'])})
            foreach($inner in @($callee.Document['jobs'].Keys)){$own=& $held $callee $callee.Document['jobs'][$inner];if($own){$sources+=,$own}}
            foreach($source in $sources){foreach($scope in @($source.Keys)){if(!$asked.ContainsKey($scope) -or $rank[$source[$scope]] -gt $rank[$asked[$scope]]){$asked[$scope]=$source[$scope]}}}
            [pscustomobject]@{Owner=$workflow.Name+'/'+$name;Callee=$callee.Name;Granted=(& $held $workflow $job);Asked=$asked}
        }})
    }

    It 'is granted by every caller what any of its jobs asks for, which GitHub checks before the run starts' {
        # A nested job that asks for more than its caller grants fails the whole run at startup, even when it would be skipped.
        $calls.Count|Should -BeGreaterThan 10
        $checked=0
        foreach($call in $calls){
            if($null -eq $call.Granted){continue}
            $checked++
            foreach($scope in @($call.Asked.Keys)){
                $granted=if($call.Granted.ContainsKey($scope)){$call.Granted[$scope]}else{'none'}
                $rank[$granted]|Should -BeGreaterOrEqual $rank[$call.Asked[$scope]] -Because "$($call.Owner) calls $($call.Callee), whose jobs ask for $scope`: $($call.Asked[$scope])"
            }
        }
        $checked|Should -BeGreaterThan 8
    }

    It 'grants actions: read down to the script mutation batches from every caller of ci.yml and tooling-ci.yml' {
        foreach($owner in 'ci.yml/tooling','companions-ci.yml/products','publish-psgallery.yml/qualification','release-tags.yml/release','preview-psgallery.yml/preview'){
            $call=@($calls|Where-Object Owner -CEQ $owner)
            $call.Count|Should -Be 1 -Because $owner
            $call[0].Granted['actions']|Should -BeExactly 'read' -Because $owner
            $call[0].Granted.ContainsKey('actions')|Should -BeTrue
        }
        (@($calls|Where-Object Owner -CEQ 'ci.yml/tooling')[0]).Asked['actions']|Should -BeExactly 'read'
    }

    It 'refuses a call that grants less than its callee asks for' {
        $short=@{contents='read'}
        $asked=@{contents='read';actions='read'}
        $missing=@(foreach($scope in $asked.Keys){$granted=if($short.ContainsKey($scope)){$short[$scope]}else{'none'};if($rank[$granted] -lt $rank[$asked[$scope]]){$scope}})
        $missing -join ','|Should -BeExactly 'actions'
        (& $levels 'read-all')['actions']|Should -BeExactly 'read'
        (& $levels 'write-all')['packages']|Should -BeExactly 'write'
    }
}

Describe 'Job bootstrap' {
    BeforeAll {
        $command='./scripts/Initialize-CiEnvironment.ps1 -Target GitHub -ContainerRuntime docker -Confirm:$false'
        $bootstrap=@((@($actions|Where-Object Name -CEQ 'bootstrap')[0]).Document['runs']['steps'])
        # What a job would repeat if it spelled the bootstrap out: the environment, the bare resource cache, the host.
        $parts={param($Job)
            $own=@($Job['steps'])
            [pscustomobject]@{
                Environment=@($own|Where-Object {([string]$_['run']).Contains('Initialize-CiEnvironment.ps1')}).Count
                Resources=@($own|Where-Object {([string]$_['uses']) -ceq './.github/actions/cache-resources' -and !$_.ContainsKey('with') -and !$_.ContainsKey('if')}).Count
                Host=@($own|Where-Object {([string]$_['uses']) -ceq './.github/actions/setup-powershell' -and !$_.ContainsKey('if')}).Count
                Bootstrap=@($own|Where-Object {([string]$_['uses']) -ceq './.github/actions/bootstrap'}).Count
            }
        }
    }

    It 'prepares the stable host first, then selects the container runtime and restores the resources' {
        # The runner's pwsh is older than the PowerShell 7.7 that the container runtime script requires.
        $bootstrap.Count|Should -Be 3
        [string]$bootstrap[0]['uses']|Should -BeExactly './.github/actions/setup-powershell'
        [string]$bootstrap[1]['run']|Should -BeExactly $command
        [string]$bootstrap[1]['shell']|Should -BeExactly 'pwsh'
        [string]$bootstrap[2]['uses']|Should -BeExactly './.github/actions/cache-resources'
        foreach($step in $bootstrap){
            $step.ContainsKey('if')|Should -BeFalse
            $step.ContainsKey('with')|Should -BeFalse -Because 'a job that prepares its own host channel does not use the bootstrap'
        }
        (@($actions|Where-Object Name -CEQ 'bootstrap')[0]).Document.ContainsKey('inputs')|Should -BeFalse
    }

    It 'is used by exactly the jobs that need its three steps' {
        $users=@($jobs|Where-Object {(& $parts $_.Job).Bootstrap}|ForEach-Object {$_.Owner}|Sort-Object -CaseSensitive)
        $users -join ','|Should -BeExactly 'ci.yml/core-independence,ci.yml/linux-matrix,ci.yml/linux-result,ci.yml/validate,companions-ci.yml/engine-coverage,companions-ci.yml/engine-mutation,quietly-readytorun.yml/readytorun,quietly-readytorun.yml/readytorun-linux,tooling-ci.yml/script-mutation,tooling-ci.yml/script-tests,workspace-component-ci.yml/component,workspace-component-ci.yml/validate'
    }

    It 'replaces its three steps in a job, once, before the first script of that job' {
        foreach($entry in @($jobs|Where-Object {(& $parts $_.Job).Bootstrap})){
            $found=& $parts $entry.Job
            $found.Bootstrap|Should -Be 1 -Because $entry.Owner
            ($found.Environment+$found.Resources+$found.Host)|Should -Be 0 -Because "$($entry.Owner) must not repeat a step of the bootstrap"
            $own=@($entry.Job['steps'])
            $index=0;while(([string]$own[$index]['uses']) -cne './.github/actions/bootstrap'){$index++}
            $own[$index].ContainsKey('if')|Should -BeFalse -Because $entry.Owner
            $own[$index].ContainsKey('with')|Should -BeFalse -Because $entry.Owner
            @($own[0..$index]|Where-Object {$_.ContainsKey('run')}).Count|Should -Be 0 -Because "$($entry.Owner) runs no script before its bootstrap"
            ([string]$own[0]['uses'])|Should -BeLike 'actions/checkout@*' -Because 'a local action needs the checkout'
        }
    }

    It 'leaves no job that spells the three steps out' {
        $spelled=@($jobs|Where-Object {$found=& $parts $_.Job;$found.Environment -and $found.Resources -and $found.Host}|ForEach-Object {$_.Owner})
        $spelled -join ','|Should -BeNullOrEmpty -Because 'such a job uses ./.github/actions/bootstrap'
    }
}

Describe 'Profile validation of the reusable engines' {
    BeforeAll {
        $document={param([string]$Name)(@($workflows|Where-Object Name -CEQ $Name)[0]).Document}
        $needs={param($Job)if($Job.ContainsKey('needs')){[string[]]@($Job['needs'])}else{[string[]]@()}}
        $accepted="(needs.validate.result == 'success' || (inputs.prevalidated && needs.validate.result == 'skipped'))"
        # Every job that needs the given one, directly or through another job.
        $downstream={param($Jobs,[string]$Root)
            $found=[Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
            do{
                $added=$false
                foreach($name in @($Jobs.Keys)){
                    $own=& $needs $Jobs[$name]
                    if(($own -ccontains $Root -or @($own|Where-Object {$found.Contains($_)}).Count) -and $found.Add([string]$name)){$added=$true}
                }
            }while($added)
            [string[]]@($found)
        }
        # Every job, in any workflow, that calls one of the two engines.
        $calls=@(foreach($workflow in $workflows){foreach($name in @($workflow.Document['jobs'].Keys)){
            $job=$workflow.Document['jobs'][$name]
            if(([string]$job['uses']) -cmatch '\A\./\.github/workflows/(ci|workspace-component-ci)\.yml\z'){[pscustomobject]@{Owner=$workflow.Name+'/'+$name;Job=$job}}
        }})
    }

    It 'validates <Name> unless its caller says the plan already did' -ForEach @(
        @{Name='ci.yml';Needing='build,component-check,linux-matrix';After='build,component-check,core-independence,linux-images,linux-matrix,linux-result,performance-results,qualification-gate,tooling,windows'}
        @{Name='workspace-component-ci.yml';Needing='component';After='component'}
    ) {
        $workflow=& $document $Name
        $declared=(& $triggers $workflow)['workflow_call']['inputs']['prevalidated']
        [string]$declared['type']|Should -BeExactly 'boolean'
        [string]$declared['default']|Should -BeExactly 'false' -Because 'a caller that says nothing is validated'
        $jobs=$workflow['jobs']
        [string]$jobs['validate']['if']|Should -BeExactly '${{ !inputs.prevalidated }}'
        $direct=@($jobs.Keys|Where-Object {(& $needs $jobs[$_]) -ccontains 'validate'}|Sort-Object -CaseSensitive)
        $direct -join ','|Should -BeExactly $Needing
        foreach($name in $direct){
            $condition=[string]$jobs[$name]['if']
            ($condition.StartsWith('${{ !cancelled() && '+$accepted+' && ',[StringComparison]::Ordinal) -or $condition -ceq '${{ !cancelled() && '+$accepted+' }}')|Should -BeTrue -Because "$Name/$name runs after a passed validation or a skipped one the caller answers for, and after no other"
        }
        # A skipped job skips every job downstream of it that names no status function.
        $reached=& $downstream $jobs 'validate'
        $reached -join ','|Should -BeExactly $After
        foreach($name in $reached){
            $condition=[string]$jobs[$name]['if']
            $condition|Should -Match '\A\$\{\{ (?:always\(\)|!cancelled\(\)) && ' -Because "$Name/$name would be skipped with the validation"
            if($condition -cmatch '\A\$\{\{ always\(\)'){continue}
            # Without the implicit success(), the job names the result of every job it needs.
            foreach($need in & $needs $jobs[$name]){$condition|Should -Match ([regex]::Escape("needs.$need.result == 'success'")) -Because "$Name/$name must not run after a failed $need"}
        }
    }

    It 'passes prevalidated only from the calls the plan job of companions-ci.yml validated' {
        $entries=@($calls|Where-Object {$_.Job.ContainsKey('with') -and $_.Job['with'].ContainsKey('prevalidated')})
        ($entries.Owner|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'ci.yml/component-check,companions-ci.yml/companion-checks,companions-ci.yml/products,companions-ci.yml/smokes'
        foreach($entry in $entries){
            if($entry.Owner -ceq 'ci.yml/component-check'){
                # The engine only hands on what its own caller said.
                [string]$entry.Job['with']['prevalidated']|Should -BeExactly '${{ inputs.prevalidated == true }}'
                continue
            }
            [string]$entry.Job['with']['prevalidated']|Should -BeExactly 'true'
            (& $needs $entry.Job)|Should -Contain 'plan'
            [string]$entry.Job['if']|Should -Match ([regex]::Escape("needs.plan.result == 'success'")) -Because "$($entry.Owner) relies on the validation of the plan job"
        }
        $plan=(& $document 'companions-ci.yml')['jobs']['plan']
        @($plan['steps']|Where-Object {([string]$_['run']) -ceq './scripts/Invoke-GitHubCiPlan.ps1 -Suite $env:DISPATCH_SUITES'}).Count|Should -Be 1 -Because 'New-CiImpactPlan.ps1 validates the calls'
    }

    It 'validates in the plan exactly what each prevalidated call passes' {
        # Get-QuietCompanionsCiComponentChecks lists these arguments; a call that passed another profile input
        # (a path, a mode, a campaign, a suite list) would skip a validation nobody ran.
        $jobs=(& $document 'companions-ci.yml')['jobs']
        $profileInputs='suite','qualification_mode','solution_path','source_path','test_path','suites_json','campaign'
        $passed={param([string]$Name)
            $with=$jobs[$Name]['with']
            (@($profileInputs|Where-Object {$with.ContainsKey($_)}|ForEach-Object {$_+'='+[string]$with[$_]}) -join ';')
        }
        & $passed 'products'|Should -BeExactly 'suite=${{ matrix.suite }};qualification_mode=full;solution_path=${{ matrix.solution_path }};source_path=${{ matrix.source_path }};test_path=${{ matrix.test_path }}'
        & $passed 'smokes'|Should -BeExactly 'suite=SmokeBatch;qualification_mode=smoke;suites_json=${{ needs.plan.outputs.smoke_suites }}'
        & $passed 'companion-checks'|Should -BeExactly 'suite=${{ matrix.suite }};campaign=${{ matrix.campaign }}'
        [string]$jobs['products']['strategy']['matrix']|Should -BeExactly '${{ fromJson(needs.plan.outputs.matrix) }}'
        [string]$jobs['companion-checks']['strategy']['matrix']|Should -BeExactly '${{ fromJson(needs.plan.outputs.companion_checks) }}'
        Import-QuietTestLibrary -Name CompanionWorkflows|Out-Null
        $row=[ordered]@{suite='S';solution_path='a';source_path='b';test_path='c'}
        $validated=@(Get-QuietCompanionsCiComponentChecks -Products @($row) -SmokeSuites S -CompanionChecks @([ordered]@{suite='S';campaign='mutation'}))
        (@($validated|ForEach-Object {@($_.Keys) -join '+'}) -join ',')|Should -BeExactly 'Suite+QualificationMode+SolutionPath+SourcePath+TestPath,Suite+QualificationMode+SuitesJson,Suite+Campaign'
    }
}

Describe 'Dependabot' {
    BeforeAll {
        $dependabot=$parser.Deserialize((& $read ([IO.Path]::Combine($root,'.github','dependabot.yml'))))
        $updates=@($dependabot['updates'])
    }

    It 'proposes action pins only, weekly, against develop' {
        [string]$dependabot['version']|Should -BeExactly '2'
        (@($dependabot.Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'updates,version'
        $updates.Count|Should -Be 1 -Because 'NuGet packages are updated by packages-update.yml, images and hosts by their locks'
        [string]$updates[0]['package-ecosystem']|Should -BeExactly 'github-actions'
        [string]$updates[0]['target-branch']|Should -BeExactly 'develop'
        [string]$updates[0]['schedule']['interval']|Should -BeExactly 'weekly'
        (@($updates[0].Keys)|Sort-Object -CaseSensitive) -join ','|Should -BeExactly 'directories,groups,package-ecosystem,schedule,target-branch'
    }

    It 'reads the workflows and every composite action' {
        $directories=@($updates[0]['directories'])
        $directories -join ','|Should -BeExactly '/,/.github/actions/*'
        # The glob has one level: an action nested deeper would be read by nobody.
        $actions.Count|Should -BeGreaterThan 5
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'.github','actions')) -Recurse -File|Where-Object {$_.Name -cin 'action.yml','action.yaml'}).Count|Should -Be $actions.Count
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'.github','workflows')) -Directory).Count|Should -Be 0
    }

    It 'groups every pin in one pull request' {
        $groups=$updates[0]['groups']
        @($groups.Keys) -join ','|Should -BeExactly 'actions'
        @($groups['actions']['patterns']) -join ','|Should -BeExactly '*'
    }

    It 'keeps something to update: every remote action is pinned by commit, with its release in a comment' {
        $pins=@(foreach($source in @($workflows)+@($actions)){[regex]::Matches($source.Text,'(?m)^\s*(?:- )?uses: (?!\./)(\S+)(.*)$')|ForEach-Object {[pscustomobject]@{Owner=$source.Name;Reference=$_.Groups[1].Value;Rest=$_.Groups[2].Value}}})
        $pins.Count|Should -BeGreaterThan 20
        foreach($pin in $pins){
            $pin.Reference|Should -Match '\A[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[a-f0-9]{40}\z' -Because "$($pin.Owner) pins $($pin.Reference) by commit"
            $pin.Rest|Should -Match '\A # v\d+\.\d+\.\d+' -Because "Dependabot keeps the release comment of $($pin.Reference) current"
        }
    }
}

Describe 'Job graph' {
    It 'needs only jobs of its own workflow' {
        foreach($workflow in $workflows){
            $declared=$workflow.Document['jobs']
            foreach($name in @($declared.Keys)){
                foreach($dependency in @($declared[$name]['needs']|Where-Object {$_})){
                    $declared.ContainsKey($dependency)|Should -BeTrue -Because "$($workflow.Name)/$name needs $dependency"
                }
            }
        }
    }

    It 'schedules no native TTY campaign: no PTY or TTY job, no PTY mutation, no independence probe, no container mutation suite' {
        foreach($workflow in $workflows){foreach($name in @($workflow.Document['jobs'].Keys)){$name|Should -Not -Match '(?i)pty|tty' -Because $workflow.Name}}
        foreach($entry in $steps){
            if(!$entry.Step){continue}
            [string]$entry.Step['run']|Should -Not -Match 'Invoke-PtyMutation|Probe-Independent|Invoke-ContainerCi[^\r\n]+-Suite Mutation' -Because $entry.Owner
        }
    }
}
