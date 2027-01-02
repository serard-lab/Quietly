#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: RequiresBuild
# The development flow entry point in a fresh pwsh, on a fixture repository whose scripts are recording
# stand-ins with the names and parameters of the real ones: status writes nothing, a preview starts nothing,
# a task runs its script with its values, and a failure or a missing authorization ends with a coded error.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Invoke-DevWorkflow.ps1')
    $script:root=[IO.Path]::Combine($TestDrive,'flow')
    $script:seed=[IO.Path]::Combine($script:root,'seed')
    $script:work=[IO.Path]::Combine($script:root,'work')
    $script:calls=[IO.Path]::Combine($script:root,'calls.log')
    $script:git={
        param([string]$Repository,[string[]]$Arguments)
        $identity=@('-c','user.name=Fixture','-c','user.email=fixture@example.invalid','-c','commit.gpgsign=false','-c','core.autocrlf=false')
        $output=& git -C $Repository @identity @Arguments 2>&1
        if($LASTEXITCODE){throw ('git '+($Arguments -join ' ')+': '+($output -join "`n"))}
        $output
    }
    # Stand-ins: every script that the description runs, with the parameters of the real one.
    $description=[IO.File]::ReadAllText([IO.Path]::Combine((Get-QuietTestWorkspaceRoot),'src','DevWorkflow','src','Quietly.DevWorkflow','Quietly.workflow.ps1'))
    $targets=@([regex]::Matches($description,'(?m)\bRun\s+([A-Za-z0-9-]+\.ps1)')|ForEach-Object {$_.Groups[1].Value}|Select-Object -Unique)
    $targets.Count|Should -BeGreaterThan 9
    $common=[Management.Automation.PSCmdlet]::CommonParameters+[Management.Automation.PSCmdlet]::OptionalCommonParameters
    foreach($target in $targets){
        $real=Get-Command -Name ([IO.Path]::Combine((Get-QuietTestScriptsRoot),$target)) -ErrorAction Stop
        $parameters=@($real.Parameters.Values|Where-Object {$_.Name -cnotin $common}|ForEach-Object {$(if($_.SwitchParameter){'[switch]'}else{'[object]'})+'$'+$_.Name})
        $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'scripts',$target)) (@(
            '[CmdletBinding(SupportsShouldProcess)]'
            'param('+($parameters -join ', ')+')'
            'if(!$PSCmdlet.ShouldProcess(''stand-in'',''Record the call'')){return}'
            '$standIn=[IO.Path]::GetFileName($PSCommandPath)'
            '$standInRoot='''+$script:root.Replace("'","''")+''''
            '$standInCall=$standIn+'': ''+(($PSBoundParameters.GetEnumerator()|Sort-Object Key|ForEach-Object {$_.Key+''=''+($_.Value -join '','')}) -join ''; '')'
            '[IO.File]::AppendAllText([IO.Path]::Combine($standInRoot,''calls.log''),$standInCall+"`n")'
            '''ran ''+$standInCall'
            'if([IO.File]::Exists([IO.Path]::Combine($standInRoot,''fail-''+$standIn))){''stopping as asked'';exit 4}'
        ) -join "`n")
    }
    $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'.gitignore')) ".tmp/`n"
    $null=& $script:git $script:seed @('init','-q','-b','develop')
    $null=& $script:git $script:seed @('add','--all')
    $null=& $script:git $script:seed @('commit','-q','-m','seed')
    $null=& $script:git $script:root @('clone','-q',$script:seed,$script:work)
    $null=& $script:git $script:work @('switch','-q','-c','fix/keys')
    $script:run={
        param([string[]]$Arguments)
        $child=Invoke-QuietTestScript -ScriptPath $script:entry -ArgumentList (@($Arguments)+@('-WorkspaceRoot',$script:work)) -TimeoutSeconds 300
        $child.TimedOut|Should -BeFalse -Because $child.Processes
        [pscustomobject]@{ExitCode=$child.ExitCode;Lines=@($child.Output -split "`r?`n"|Where-Object {$_});Text=$child.Output+$child.Error}
    }
    $script:recorded={if([IO.File]::Exists($script:calls)){@([IO.File]::ReadAllLines($script:calls))}else{@()}}
    # Everything in the fixture, with sizes and times: a read-only run leaves it exactly as it was.
    $script:snapshot={
        @([IO.Directory]::EnumerateFileSystemEntries($script:root,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object {
            $_.Substring($script:root.Length)+'|'+$(if([IO.File]::Exists($_)){([IO.FileInfo]$_).Length.ToString()+'|'+[IO.File]::GetLastWriteTimeUtc($_).Ticks}else{'directory'})
        }) -join "`n"
    }
}

AfterAll {
    # Git writes its objects read-only on Windows; clear the flag so TestDrive can be removed.
    if([IO.Directory]::Exists($TestDrive)){
        foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
    }
}

Describe 'Invoke-DevWorkflow.ps1' {
    BeforeEach {
        if([IO.File]::Exists($script:calls)){[IO.File]::Delete($script:calls)}
    }

    It 'prints the status of the branch, and writes nothing' {
        # A first status lets git refresh its index: the comparison is between two later runs.
        $null=& $script:run @()
        $before=& $script:snapshot
        $status=& $script:run @()
        $status.ExitCode|Should -Be 0 -Because $status.Text
        $status.Lines[0]|Should -Match '\AQuietly flow on branch fix/keys at [0-9a-f]{8}, main checkout\z'
        $status.Lines|Should -Contain 'route: kind fix,chore,doc, line work'
        $status.Lines|Should -Contain 'next: prepare'
        $status.Lines|Should -Contain 'not observed: PullRequest, Checks, RunId, Modules, NextVersion'
        @($status.Lines|Where-Object {$_ -clike 'build: Quietly * (Checkout)'}).Count|Should -Be 1
        (& $script:run @('status')).Lines|Should -Be $status.Lines
        & $script:snapshot|Should -BeExactly $before
        @(& $script:recorded).Count|Should -Be 0
    }

    It 'previews a task with -WhatIf: the steps are named, nothing starts, nothing is written' {
        $before=& $script:snapshot
        $preview=& $script:run @('next','-WhatIf')
        $preview.ExitCode|Should -Be 0 -Because $preview.Text
        $planned=@($preview.Lines|Where-Object {$_ -cnotlike 'What if:*'})
        $planned|Should -Be @('task prepare: planned','  1 planned   Initialize-Workspace.ps1 -Restore','  2 planned   Initialize-TestTools.ps1','  3 planned   Build-Workspace.ps1')
        $guarded=& $script:run @('push','-WhatIf')
        $guarded.ExitCode|Should -Not -Be 0
        $guarded.Text|Should -Match 'DevWorkflowTaskNotApplicable: push: '
        & $script:snapshot|Should -BeExactly $before
        @(& $script:recorded).Count|Should -Be 0
    }

    It 'runs a task: each step in its own process, in the repository, with its log' {
        $done=& $script:run @('check')
        $done.ExitCode|Should -Be 0 -Because $done.Text
        $done.Lines|Should -Be @('task check: succeeded','  1 succeeded Invoke-WorkspaceChecks.ps1')
        & $script:recorded|Should -Be @('Invoke-WorkspaceChecks.ps1: ')
        $logs=@([IO.Directory]::GetFiles([IO.Path]::Combine($script:work,'.tmp','dev'),'01-Invoke-WorkspaceChecks.ps1.log',[IO.SearchOption]::AllDirectories))
        $logs.Count|Should -Be 1
        [IO.File]::ReadAllText($logs[0])|Should -Match 'ran Invoke-WorkspaceChecks\.ps1'
    }

    It 'hands the Name=Value words to the task as its parameters, each value intact' {
        $null=New-QuietTestFile ([IO.Path]::Combine($script:work,'keys.txt')) "keys`n"
        $message='Read -keys "now"; it''s $HOME = '+[char]0xE9
        $done=& $script:run @('commit',('Message='+$message),'CoAuthoredBy=A <a@example.invalid>')
        $done.ExitCode|Should -Be 0 -Because $done.Text
        & $script:recorded|Should -Be @('Commit-Workspace.ps1: CoAuthoredBy=A <a@example.invalid>; Message='+$message)
        $missing=& $script:run @('commit')
        $missing.ExitCode|Should -Not -Be 0
        $missing.Text|Should -Match 'WorkflowParameterMissing: commit needs Message'
        $malformed=& $script:run @('commit','Message')
        $malformed.ExitCode|Should -Not -Be 0
        $malformed.Text|Should -Match 'DevWorkflowArgumentInvalid: <Message> is not Name=Value\.'
        @(& $script:recorded).Count|Should -Be 1
    }

    It 'ends with DevWorkflowTaskFailed when a step fails, after showing what the step wrote' {
        $null=New-QuietTestFile ([IO.Path]::Combine($script:root,'fail-Invoke-WorkspaceChecks.ps1')) ''
        try{$failed=& $script:run @('check')}finally{[IO.File]::Delete([IO.Path]::Combine($script:root,'fail-Invoke-WorkspaceChecks.ps1'))}
        $failed.ExitCode|Should -Not -Be 0
        $failed.Lines[0]|Should -BeExactly 'task check: failed'
        $failed.Lines[1]|Should -BeExactly '  1 failed    Invoke-WorkspaceChecks.ps1'
        $failed.Lines|Should -Contain '      | stopping as asked'
        @($failed.Lines|Where-Object {$_ -clike '      log: *01-Invoke-WorkspaceChecks.ps1.log'}).Count|Should -Be 1
        $failed.Text|Should -Match 'DevWorkflowTaskFailed: check: step 1, Invoke-WorkspaceChecks\.ps1, is Failed\.'
    }

    It 'runs a task that needs an authorization only with -Authorize and its action' {
        $null=& $script:git $script:work @('add','--all')
        $null=& $script:git $script:work @('commit','-q','-m','keys')
        foreach($arguments in @(,@('push')),@(,@('push','-Authorize','Merge')),@(,@('push','-Authorize','push'))){
            $refused=& $script:run $arguments[0]
            $refused.ExitCode|Should -Not -Be 0
            $refused.Text|Should -Match 'WorkflowAuthorizationRequired: push needs Push'
        }
        @(& $script:recorded).Count|Should -Be 0
        $preview=& $script:run @('push','-WhatIf')
        $preview.ExitCode|Should -Be 0 -Because $preview.Text
        $preview.Lines|Should -Contain '  needs authorization: Push'
        @(& $script:recorded).Count|Should -Be 0
        $done=& $script:run @('push','-Authorize','Push')
        $done.ExitCode|Should -Be 0 -Because $done.Text
        & $script:recorded|Should -Be @('Push-Workspace.ps1: Branch=fix/keys')
    }

    It 'returns the result object with -AsObject, and leaves the verdict to the caller' {
        $driver=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'as-object-driver.ps1')) @'
param([string]$Entry,[string]$Root,[string]$Marker)
$ErrorActionPreference='Stop'
$status=& $Entry -WorkspaceRoot $Root -AsObject
'STATUS '+$status.Task+'|'+$status.Status.Fact.Branch+'|'+($null -eq $status.Run)
[IO.File]::WriteAllText($Marker,'')
$failed=& $Entry check -WorkspaceRoot $Root -AsObject
'FAILED '+$failed.Task+'|'+$failed.Run.State+'|'+$failed.Run.Steps[0].State+'|'+@($failed).Count
'@
        $marker=[IO.Path]::Combine($script:root,'fail-Invoke-WorkspaceChecks.ps1')
        try{$child=Invoke-QuietTestScript -ScriptPath $driver -ArgumentList @('-Entry',$script:entry,'-Root',$script:work,'-Marker',$marker) -TimeoutSeconds 300}finally{if([IO.File]::Exists($marker)){[IO.File]::Delete($marker)}}
        $child.ExitCode|Should -Be 0 -Because ($child.Output+$child.Error)
        $lines=@($child.Output -split "`r?`n"|Where-Object {$_ -cmatch '\A(STATUS|FAILED) '})
        $lines|Should -Be @('STATUS status|fix/keys|True','FAILED check|Failed|Failed|1')
    }

    It 'asks on the Host console what a task needs and takes a typed yes as its authorization; the board runs what is chosen' {
        # The typed lines arrive on the input of the entry point, as a person would type them.
        $driver=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'host-console-driver.ps1')) @'
param([string]$Entry,[string]$Root,[string]$Name,[string]$Typed,[string]$Rest)
$ErrorActionPreference='Continue'
# Each list arrives as one word, after a prefix that keeps an empty list from being an empty argument.
$lines=@($Typed.Substring(6) -split '\|')
$words=@($Rest.Substring(5) -split '\|'|Where-Object {$_})
$output=@($lines|& ([Environment]::ProcessPath) -NoProfile -File $Entry @words -Console Host -WorkspaceRoot $Root 2>&1|ForEach-Object {[string]$_})
$Name+' EXIT '+$LASTEXITCODE
$output|ForEach-Object {$Name+' > '+$_}
'@
        $typed={
            param([string]$Name,[string[]]$Lines,[string[]]$Rest)
            $child=Invoke-QuietTestScript -ScriptPath $driver -ArgumentList @('-Entry',$script:entry,'-Root',$script:work,'-Name',$Name,'-Typed',('typed:'+($Lines -join '|')),'-Rest',('rest:'+($Rest -join '|'))) -TimeoutSeconds 300
            $child.TimedOut|Should -BeFalse -Because $child.Processes
            $all=@($child.Output -split "`r?`n")
            [pscustomobject]@{Exit=@($all|Where-Object {$_ -clike ($Name+' EXIT *')});Lines=@($all|Where-Object {$_ -clike ($Name+' > *')}|ForEach-Object {$_.Substring($Name.Length+3)});Text=$child.Output+$child.Error}
        }
        $unique='asked-'+[guid]::NewGuid().ToString('N').Substring(0,8)+'.txt'
        $null=New-QuietTestFile ([IO.Path]::Combine($script:work,$unique)) "asked`n"
        $commit=& $typed 'COMMIT' @('Typed by a person') @('commit')
        $commit.Exit|Should -Be @('COMMIT EXIT 0') -Because $commit.Text
        $commit.Lines|Should -Contain 'Commit message: the resulting behaviour:'
        $commit.Lines|Should -Contain ('  ?? '+$unique)
        $commit.Lines|Should -Contain 'task commit: succeeded'
        & $script:recorded|Should -Be @('Commit-Workspace.ps1: Message=Typed by a person')
        [IO.File]::Delete($script:calls)
        # An empty line skips the optional file; anything but yes declines, and a declined task is a failure of the call.
        $null=& $script:git $script:work @('add','--all')
        $null=& $script:git $script:work @('commit','-q','-m','asked')
        $declined=& $typed 'DECLINED' @('','n') @('push')
        $declined.Exit|Should -Not -Be @('DECLINED EXIT 0')
        $declined.Lines|Should -Contain 'Authorize Push for task push? [y/N]:'
        $declined.Lines|Should -Contain 'task push: declined'
        $declined.Text|Should -Match 'DevWorkflowTaskDeclined: push'
        @(& $script:recorded).Count|Should -Be 0
        $ended=& $typed 'ENDED' @('') @('push')
        $ended.Exit|Should -Not -Be @('ENDED EXIT 0')
        $ended.Lines|Should -Contain 'task push: declined'
        @(& $script:recorded).Count|Should -Be 0
        $pushed=& $typed 'PUSHED' @('','yes') @('push')
        $pushed.Exit|Should -Be @('PUSHED EXIT 0') -Because $pushed.Text
        $pushed.Lines|Should -Contain '  1 Push-Workspace.ps1 -Branch fix/keys'
        $pushed.Lines|Should -Contain 'task push: succeeded'
        & $script:recorded|Should -Be @('Push-Workspace.ps1: Branch=fix/keys')
        [IO.File]::Delete($script:calls)
        # Without a task the Host console opens the board: a task by its name, then quit.
        $board=& $typed 'BOARD' @('check','quit') @()
        $board.Exit|Should -Be @('BOARD EXIT 0') -Because $board.Text
        @($board.Lines|Where-Object {$_ -clike 'Quietly flow on branch fix/keys at *'}).Count|Should -Be 2
        @($board.Lines|Where-Object {$_ -ceq 'What next?'}).Count|Should -Be 2
        $board.Lines|Should -Contain 'task check: succeeded'
        & $script:recorded|Should -Be @('Invoke-WorkspaceChecks.ps1: ')
        [IO.File]::Delete($script:calls)
        # The Plain console, and the default one of a redirected stream, never ask: the same call is refused.
        foreach($console in @('-Console','Plain'),@()){
            $refused=& $script:run (@('push')+$console)
            $refused.ExitCode|Should -Not -Be 0
            $refused.Text|Should -Match 'WorkflowAuthorizationRequired: push needs Push'
        }
        @(& $script:recorded).Count|Should -Be 0
        # The Spectre console needs keys: on a redirected stream it is refused by its code, before anything runs.
        $spectre=& $script:run @('check','-Console','Spectre')
        $spectre.ExitCode|Should -Not -Be 0
        $spectre.Text|Should -Match 'WorkflowConsoleUnavailable: this terminal takes no keys'
        @(& $script:recorded).Count|Should -Be 0
    }
}
