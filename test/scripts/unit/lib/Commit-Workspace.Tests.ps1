#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $commitModule = Import-QuietTestLibrary -Name 'Commit-Workspace'
}

Describe 'Remove-QuietCommitSnapshot' {
    BeforeEach {
        $script:snapshot = [IO.Path]::Combine($TestDrive,'snapshot-'+[guid]::NewGuid().ToString('N'))
        $script:held = [IO.Path]::Combine($script:snapshot,'scripts','held.ps1')
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($script:held))
        [IO.File]::WriteAllText($script:held,'x')
        [IO.File]::WriteAllText([IO.Path]::Combine($script:snapshot,'free.txt'),'y')
        $script:waits = 0
        $script:pauses = [Collections.Generic.List[int]]::new()
    }

    It 'deletes the whole snapshot and ignores a missing one' {
        Mock Wait-QuietCommitSnapshotRetry -ModuleName 'Commit-Workspace' { $script:waits++; $script:pauses.Add($Milliseconds) }
        & $commitModule { param($p) Remove-QuietCommitSnapshot -Path $p } $script:snapshot
        [IO.Directory]::Exists($script:snapshot) | Should -BeFalse
        & $commitModule { param($p) Remove-QuietCommitSnapshot -Path $p } $script:snapshot
        $script:waits | Should -Be 0
    }

    It 'retries a file another process holds until it is released' -Skip:(!$IsWindows) {
        $script:hold = [IO.File]::Open($script:held,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        Mock Wait-QuietCommitSnapshotRetry -ModuleName 'Commit-Workspace' { $script:waits++; $script:pauses.Add($Milliseconds); if ($script:waits -eq 2) { $script:hold.Dispose() } }
        try { & $commitModule { param($p) Remove-QuietCommitSnapshot -Path $p } $script:snapshot } finally { $script:hold.Dispose() }
        $script:waits | Should -Be 2
        [IO.Directory]::Exists($script:snapshot) | Should -BeFalse
    }

    It 'raises the last failure after nine waits on a file that stays held' -Skip:(!$IsWindows) {
        Mock Wait-QuietCommitSnapshotRetry -ModuleName 'Commit-Workspace' { $script:waits++; $script:pauses.Add($Milliseconds) }
        $hold = [IO.File]::Open($script:held,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        try { { & $commitModule { param($p) Remove-QuietCommitSnapshot -Path $p } $script:snapshot } | Should -Throw } finally { $hold.Dispose() }
        $script:waits | Should -Be 9
        [IO.File]::Exists($script:held) | Should -BeTrue
    }

    It 'retries an I/O failure only on Windows, where a scanner holds a file briefly (<Platform>)' -ForEach @(
        @{ Platform = 'Linux'; Waits = 0; Attempts = 1 }
        @{ Platform = 'Windows'; Waits = 9; Attempts = 10 }
    ) {
        Mock Wait-QuietCommitSnapshotRetry -ModuleName 'Commit-Workspace' { $script:waits++; $script:pauses.Add($Milliseconds) }
        Mock Remove-Item -ModuleName 'Commit-Workspace' { throw [IO.IOException]::new('held') }
        { Invoke-QuietTestAsPlatform -Module $commitModule -Platform $Platform -ScriptBlock { & $commitModule { param($p) Remove-QuietCommitSnapshot -Path $p } $script:snapshot } } | Should -Throw 'held'
        $script:waits | Should -Be $Waits
        ($script:pauses -join ',') | Should -BeExactly ((@(100) * $Waits) -join ',') -Because 'each pause lasts a tenth of a second'
        Should -Invoke Remove-Item -ModuleName 'Commit-Workspace' -Times $Attempts -Exactly
    }

    It 'retries an access failure on Windows as it does an I/O failure' {
        Mock Wait-QuietCommitSnapshotRetry -ModuleName 'Commit-Workspace' { $script:waits++; $script:pauses.Add($Milliseconds) }
        Mock Remove-Item -ModuleName 'Commit-Workspace' { throw [UnauthorizedAccessException]::new('denied') }
        { Invoke-QuietTestAsPlatform -Module $commitModule -Platform Windows -ScriptBlock { & $commitModule { param($p) Remove-QuietCommitSnapshot -Path $p } $script:snapshot } } | Should -Throw 'denied'
        $script:waits | Should -Be 9
    }

    It 'raises a failure that is not an I/O or access failure without waiting, on Windows too' {
        Mock Wait-QuietCommitSnapshotRetry -ModuleName 'Commit-Workspace' { $script:waits++; $script:pauses.Add($Milliseconds) }
        Mock Remove-Item -ModuleName 'Commit-Workspace' { throw [InvalidOperationException]::new('unexpected') }
        { Invoke-QuietTestAsPlatform -Module $commitModule -Platform Windows -ScriptBlock { & $commitModule { param($p) Remove-QuietCommitSnapshot -Path $p } $script:snapshot } } | Should -Throw 'unexpected'
        $script:waits | Should -Be 0
        Should -Invoke Remove-Item -ModuleName 'Commit-Workspace' -Times 1 -Exactly -ParameterFilter { $LiteralPath -ceq $script:snapshot -and $Recurse -and $Force }
    }
}

Describe 'Test-QuietCommitWorkflowChanges' {
    It 'scopes status to scripts and workflows, including both sides of a rename' {
        Mock Invoke-CiProcess -ModuleName 'Commit-Workspace' {
            $FilePath | Should -BeExactly 'git'
            $ArgumentList | Should -Be @('--no-optional-locks','status','--porcelain=v1',
                '--untracked-files=all','--no-renames','--','scripts/','.github/workflows/')
            & $OnOutput @{Stream='stdout';Text=' D scripts/Get-OldName.ps1'} $State
            @{Outcome='Success'}
        }
        (& $commitModule { param($root) Test-QuietCommitWorkflowChanges -WorkspaceRoot $root } $TestDrive) | Should -BeTrue
        Should -Invoke Invoke-CiProcess -ModuleName 'Commit-Workspace' -Exactly 1 -ParameterFilter {
            $WorkingDirectory -ceq $TestDrive
        }
    }

    It 'ignores stderr and empty records when status reports no relevant changes' {
        Mock Invoke-CiProcess -ModuleName 'Commit-Workspace' {
            & $OnOutput @{Stream='stderr';Text='warning'} $State
            & $OnOutput @{Stream='STDOUT';Text='?? scripts/Get-Shouted.ps1'} $State
            & $OnOutput @{Stream='stdout';Text=''} $State
            @{Outcome='Success'}
        }
        (& $commitModule { param($root) Test-QuietCommitWorkflowChanges -WorkspaceRoot $root } $TestDrive) | Should -BeFalse
    }

    It 'rejects an outcome that is Success in another case only' {
        Mock Invoke-CiProcess -ModuleName 'Commit-Workspace' { @{Outcome='success'} }
        { & $commitModule { param($root) Test-QuietCommitWorkflowChanges -WorkspaceRoot $root } $TestDrive } |
            Should -Throw '*CommitWorkspaceWorkflowChangesUnavailable*'
    }

    It 'rejects a failed status query even if it already emitted a pending path' {
        Mock Invoke-CiProcess -ModuleName 'Commit-Workspace' {
            & $OnOutput @{Stream='stdout';Text='?? scripts/Get-Pending.ps1'} $State
            @{Outcome='Failed'}
        }
        { & $commitModule { param($root) Test-QuietCommitWorkflowChanges -WorkspaceRoot $root } $TestDrive } |
            Should -Throw '*CommitWorkspaceWorkflowChangesUnavailable*'
    }
}


Describe 'Invoke-QuietScriptCommitWorkspace' {
    BeforeEach {
        $script:commitWorkspace = [IO.Path]::Combine($TestDrive,('commit-' + [guid]::NewGuid().ToString('N')))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:commitWorkspace,'test','scripts'))
        Set-Content -LiteralPath ([IO.Path]::Combine($script:commitWorkspace,'test','scripts','ScriptAnalyzer.baseline.json')) -Value '{"SchemaVersion":1,"Analyzer":"PSScriptAnalyzer","Entries":[]}' -Encoding utf8
        $script:commitOperations = [Collections.Generic.List[string]]::new()

        Mock Get-QuietWorkspaceProjects -ModuleName 'Commit-Workspace' { @() }
        Mock Invoke-WorkspaceChecksForCommit -ModuleName 'Commit-Workspace' { @() }
        Mock Invoke-CiProcess -ModuleName 'Commit-Workspace' {
            if ($FilePath -eq 'pwsh') {
                return @{Outcome='Success';ExitCode=0}
            }
            if (@($ArgumentList) -contains 'HEAD' -and @($ArgumentList) -contains 'rev-parse') {
                & $OnOutput @{Stream='stdout';Text=('a' * 40)} $State
                return @{Outcome='Success';ExitCode=0}
            }
            if (@($ArgumentList) -contains 'refs/remotes/origin/develop' -or @($ArgumentList) -contains ('a' * 40 + '^')) {
                return @{Outcome='Failed';ExitCode=1}
            }
            return @{Outcome='Success';ExitCode=0}
        }
        Mock Invoke-WorkspaceNative -ModuleName 'Commit-Workspace' {
            $script:commitOperations.Add(($FilePath + ' ' + ($Arguments -join ' ')))
            [pscustomobject]@{Tool=$FilePath;Outcome='Success';Lines=0;LogPath=$null}
        }
    }

    It 'stages and commits when ShouldProcess approves the normal path' {
        & $commitModule { param($root)
            Invoke-QuietScriptCommitWorkspace -Message 'test commit' -WorkspaceRoot $root -NoScriptDocDriftWarning -NoCommitFileSnifferWarning -Confirm:$false
        } $script:commitWorkspace

        @($script:commitOperations | Where-Object {$_ -like 'git *'}).Count | Should -BeGreaterThan 0
        ($script:commitOperations -join "`n") | Should -Match 'git -C \S+ add --all --'
        ($script:commitOperations -join "`n") | Should -Match 'git -C \S+ commit -m test commit'
        ($script:commitOperations -ccontains ('git -C ' + $script:commitWorkspace + ' commit -m test commit')) | Should -BeTrue -Because 'a message without co-author is committed unchanged'
    }

    It 'exports the commit command only' {
        @($commitModule.ExportedFunctions.Keys) | Should -Be @('Invoke-QuietScriptCommitWorkspace')
    }

    It 'stops at a failed step instead of going on to the commit' {
        Use-QuietTestNonTerminatingError -Module $commitModule -Command 'ConvertTo-QuietByteCount' -Action {
            { & $commitModule { param($root)
                Invoke-QuietScriptCommitWorkspace -Message 'never committed' -WorkspaceRoot $root -NoScriptDocDriftWarning -NoCommitFileSnifferWarning -WhatIf
            } $script:commitWorkspace } | Should -Throw '*QuietTestNonTerminatingError*'
        }
        Should -Invoke Invoke-WorkspaceChecksForCommit -ModuleName 'Commit-Workspace' -Times 0 -Exactly
    }

    It 'runs validation but neither stages nor commits under WhatIf' {
        & $commitModule { param($root)
            Invoke-QuietScriptCommitWorkspace -Message 'preview only' -WorkspaceRoot $root -NoScriptDocDriftWarning -NoCommitFileSnifferWarning -WhatIf
        } $script:commitWorkspace

        @($script:commitOperations).Count | Should -Be 0
        Should -Invoke Invoke-WorkspaceChecksForCommit -ModuleName 'Commit-Workspace' -Exactly 1
    }

    It 'refuses Watch when the post-commit CI plan could not be produced' {
        Mock Write-QuietCommitCiPlan -ModuleName 'Commit-Workspace' { throw 'plan unavailable in test' }

        {
            & $commitModule { param($root)
                Invoke-QuietScriptCommitWorkspace -Message 'watch requires a plan' -WorkspaceRoot $root -Watch -NoScriptDocDriftWarning -NoCommitFileSnifferWarning -Confirm:$false
            } $script:commitWorkspace
        } | Should -Throw '*CommitWorkspacePullRequestPlanUnavailable*'

        ($script:commitOperations -join "`n") | Should -Match 'git -C \S+ commit -m watch requires a plan'
        ($script:commitOperations -join "`n") | Should -Not -Match 'push'
    }

    It 'honours NoAll by never staging the working tree' {
        # NoAll requires a prepared index; this case verifies the command rejects an empty index
        # before reaching either the staging or commit operation.
        Mock Invoke-CiProcess -ModuleName 'Commit-Workspace' {
            if ($FilePath -eq 'git' -and @($ArgumentList) -contains '--cached') {
                return @{Outcome='Success';ExitCode=0}
            }
            return @{Outcome='Success';ExitCode=0}
        }

        {
            & $commitModule { param($root)
                Invoke-QuietScriptCommitWorkspace -Message 'prepared index' -WorkspaceRoot $root -NoAll -NoScriptDocDriftWarning -NoCommitFileSnifferWarning -Confirm:$false
            } $script:commitWorkspace
        } | Should -Throw '*CommitWorkspaceNothingStaged*'

        @($script:commitOperations).Count | Should -Be 0
    }
}

Describe 'Invoke-WorkspaceChecksForCommit' {
    BeforeEach {
        $script:checkWorkspace = [IO.Path]::Combine($TestDrive,'workspace-' + [guid]::NewGuid().ToString('N'))
        $script:checkTree = [IO.Path]::Combine($TestDrive,'tree-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:checkWorkspace)
        [void][IO.Directory]::CreateDirectory($script:checkTree)
        $script:checkCall = $null
        $script:checkOutput = @()
        $script:checkOutcome = 'Success'
        Mock Invoke-CiProcess -ModuleName 'Commit-Workspace' {
            $script:checkCall = [pscustomobject]@{
                FilePath = $FilePath
                ArgumentList = @($ArgumentList)
                WorkingDirectory = $WorkingDirectory
                TimeoutSeconds = $TimeoutSeconds
            }
            foreach ($line in $script:checkOutput) { & $OnOutput @{Stream='stdout';Text=$line} $State }
            @{Outcome=$script:checkOutcome;ExitCode=0}
        }
    }

    It 'runs the trusted registry in a child pwsh over the selected tree with the escaped skip list' {
        & $commitModule { param($root,$wsRoot,$skips) $WorkspaceRoot=$wsRoot; Invoke-WorkspaceChecksForCommit -Root $root -Skipped $skips } $script:checkTree $script:checkWorkspace @('Credits',"Owner's")

        $script:checkCall.WorkingDirectory | Should -BeExactly $script:checkWorkspace
        $script:checkCall.TimeoutSeconds | Should -Be 600
        ($script:checkCall.ArgumentList[0..4] -join '|') | Should -BeExactly '-NoProfile|-NonInteractive|-OutputFormat|Text|-EncodedCommand'
        $code = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($script:checkCall.ArgumentList[5]))
        $scriptsRoot = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($commitModule.Path))
        $registry = [IO.Path]::Combine($scriptsRoot,'Invoke-WorkspaceChecks.ps1')
        $code | Should -Match ([regex]::Escape("& '$registry' -WorkspaceRoot '$($script:checkTree)' -SkipCheck @('Credits','Owner''s')"))
        $code | Should -Match ([regex]::Escape('$ErrorActionPreference=''Stop'''))
        $code | Should -Match 'QUIET_INDEX_CHECK:'
        $code | Should -Match 'QUIET_INDEX_ERROR:'
    }

    It 'decodes registry checks from the child output and forwards every other line' {
        $script:checkOutput = @('QUIET_INDEX_CHECK:{"Name":"Alpha","Status":"Passed"}','plain child line')

        $result = & $commitModule { param($root,$wsRoot) $WorkspaceRoot=$wsRoot; Invoke-WorkspaceChecksForCommit -Root $root -Skipped @() } $script:checkTree $script:checkWorkspace 6>&1
        $checks = @($result | Where-Object { $_ -isnot [Management.Automation.InformationRecord] })
        $forwarded = @($result | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { "$($_.MessageData)" })

        $checks.Count | Should -Be 1
        $checks[0].Name | Should -BeExactly 'Alpha'
        $checks[0].Status | Should -BeExactly 'Passed'
        $forwarded | Should -Contain 'plain child line'
    }

    It 'throws the child error record when the registry reports a failure' {
        $script:checkOutput = @('QUIET_INDEX_ERROR:"ContractDrift"')
        $script:checkOutcome = 'Failed'

        { & $commitModule { param($root,$wsRoot) $WorkspaceRoot=$wsRoot; Invoke-WorkspaceChecksForCommit -Root $root -Skipped @() } $script:checkTree $script:checkWorkspace } |
            Should -Throw '*ContractDrift*'
    }

    It 'throws the generic index failure when the child fails without an error record' {
        $script:checkOutcome = 'Failed'

        { & $commitModule { param($root,$wsRoot) $WorkspaceRoot=$wsRoot; Invoke-WorkspaceChecksForCommit -Root $root -Skipped @() } $script:checkTree $script:checkWorkspace } |
            Should -Throw '*CommitWorkspaceIndexChecksFailed*'
    }

    It 'accepts a successful silent child and returns no checks' {
        $result = @(& $commitModule { param($root,$wsRoot) $WorkspaceRoot=$wsRoot; Invoke-WorkspaceChecksForCommit -Root $root -Skipped @() } $script:checkTree $script:checkWorkspace)

        $result.Count | Should -Be 0
        $script:checkCall | Should -Not -BeNullOrEmpty
    }
}

Describe 'Invoke-WorkspaceChecksForCommit in-process registry' {
    BeforeEach {
        $script:wsRoot = [IO.Path]::Combine($TestDrive,'root-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:wsRoot)
        $script:registryCall = $null
        $script:workflowChanges = $false
        Mock Invoke-QuietWorkspaceRegistry -ModuleName 'Commit-Workspace' {
            $script:registryCall = [pscustomobject]@{
                RegistryPath = $RegistryPath
                WorkspaceRoot = $WorkspaceRoot
                Skipped = @($Skipped)
                Sync = [bool]$SyncGitHubWorkflowDocs
                Preview = [bool]$Preview
            }
        }
        Mock Test-QuietCommitWorkflowChanges -ModuleName 'Commit-Workspace' { $script:workflowChanges }
        Mock Invoke-CiProcess -ModuleName 'Commit-Workspace' { throw 'the child process must not run for the workspace root' }
    }

    It 'runs the registry in process for the workspace root and requests workflow sync when workflow inputs changed' {
        $script:workflowChanges = $true

        & $commitModule { param($wsRoot) $WorkspaceRoot=$wsRoot; $WhatIfPreference=$true; Invoke-WorkspaceChecksForCommit -Root $wsRoot -Skipped @('Credits') } $script:wsRoot

        $script:registryCall.WorkspaceRoot | Should -BeExactly $script:wsRoot
        $script:registryCall.Sync | Should -BeTrue
        $script:registryCall.Preview | Should -BeTrue
        $script:registryCall.Skipped | Should -Be @('Credits')
        $script:registryCall.RegistryPath | Should -Match 'Invoke-WorkspaceChecks\.ps1$'
        Should -Invoke Invoke-CiProcess -ModuleName 'Commit-Workspace' -Times 0
    }

    It 'does not request workflow sync when GitHubWorkflowDocs is skipped or no workflow input changed' {
        $script:workflowChanges = $true
        & $commitModule { param($wsRoot) $WorkspaceRoot=$wsRoot; Invoke-WorkspaceChecksForCommit -Root $wsRoot -Skipped @('GitHubWorkflowDocs') } $script:wsRoot
        $script:registryCall.Sync | Should -BeFalse

        $script:workflowChanges = $false
        & $commitModule { param($wsRoot) $WorkspaceRoot=$wsRoot; Invoke-WorkspaceChecksForCommit -Root $wsRoot -Skipped @() } $script:wsRoot
        $script:registryCall.Sync | Should -BeFalse
        $script:registryCall.Preview | Should -BeFalse
    }

    It 'requests workflow sync when the skipped name is GitHubWorkflowDocs in another case only' {
        $script:workflowChanges = $true
        & $commitModule { param($wsRoot) $WorkspaceRoot=$wsRoot; Invoke-WorkspaceChecksForCommit -Root $wsRoot -Skipped @('githubworkflowdocs') } $script:wsRoot
        $script:registryCall.Sync | Should -BeTrue
    }

    It 'treats a tree whose path is the workspace root in another case only as another tree' {
        { & $commitModule { param($tree,$wsRoot) $WorkspaceRoot=$wsRoot; Invoke-WorkspaceChecksForCommit -Root $tree -Skipped @() } $script:wsRoot.ToUpperInvariant() $script:wsRoot } |
            Should -Throw '*the child process must not run for the workspace root*'
        $script:registryCall | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-QuietWorkspaceRegistry' {
    BeforeAll {
        $script:wsRoot = [IO.Path]::Combine($TestDrive,'seam-root')
    }
    It 'forwards the registry path, skips, sync request and preview flag through the seam to the script' {
        $fakeRegistry = [IO.Path]::Combine($TestDrive,'fake-registry.ps1')
        Set-Content -LiteralPath $fakeRegistry -Encoding utf8 -Value @'
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot,[string[]]$SkipCheck,[switch]$SyncGitHubWorkflowDocs)
[pscustomobject]@{Root=$WorkspaceRoot;Skip=@($SkipCheck);Sync=[bool]$SyncGitHubWorkflowDocs;Preview=[bool]$WhatIfPreference}
'@

        $live = & $commitModule { param($registry,$root) Invoke-QuietWorkspaceRegistry -RegistryPath $registry -WorkspaceRoot $root -Skipped @('A','B') -SyncGitHubWorkflowDocs -Preview:$false } $fakeRegistry $script:wsRoot
        $preview = & $commitModule { param($registry,$root) Invoke-QuietWorkspaceRegistry -RegistryPath $registry -WorkspaceRoot $root -Skipped @() -Preview } $fakeRegistry $script:wsRoot

        $live.Root | Should -BeExactly $script:wsRoot
        ($live.Skip -join ',') | Should -BeExactly 'A,B'
        $live.Sync | Should -BeTrue
        $live.Preview | Should -BeFalse
        $preview.Sync | Should -BeFalse
        $preview.Preview | Should -BeTrue
    }
}

Describe 'Commit workspace paths in process' {
    BeforeAll {
        function Invoke-FixtureGit([string]$Root, [string[]]$Arguments) {
            $output = & git -C $Root -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false @Arguments 2>&1
            if ($LASTEXITCODE) { throw "FixtureGitFailed: $($Arguments -join ' '): $output" }
        }
        # A repository with one committed script and its doc; Changes then edits the script and adds a documented one.
        function New-CommitRepository {
            $root = [IO.Path]::Combine($TestDrive, 'repository-' + [guid]::NewGuid().ToString('N'))
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'scripts', 'lib', 'A.psm1')) 'function A { 1 }'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'docs', 'scripts', 'lib', 'A.md')) '# A'
            Invoke-FixtureGit $root @('init', '-q')
            Invoke-FixtureGit $root @('add', '--all')
            Invoke-FixtureGit $root @('commit', '-q', '-m', 'fixture')
            [IO.File]::WriteAllText([IO.Path]::Combine($root, 'scripts', 'lib', 'A.psm1'), 'function A { 2 }')
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'scripts', 'B.ps1')) 'param()'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'docs', 'scripts', 'B.md')) '# B'
            $root
        }
        $script:flowDoubles = @{
            'Assert-QuietCommitScriptAnalysisBaseline' = { param($WorkspaceRoot, $BaselineRoot, [switch]$IndexOnly) $script:sequence.Add('baseline') }
            'Get-QuietWorkspaceProjects' = { param($WorkspaceRoot) }
            'Invoke-WorkspaceChecksForCommit' = { param($Root, $Skipped) $script:sequence.Add('checks'); $script:skipped = @($Skipped) }
            'Test-QuietCommitFileSniffer' = { param($WorkspaceRoot, $MaxBytes) $script:sniffedBytes = $MaxBytes }
            'Invoke-WorkspaceNative' = { param($FilePath, $Arguments, $Root) $script:sequence.Add([string]$Arguments[2]); $script:operations.Add(@($Arguments)) }
            'Get-QuietCommitPlanRevision' = { param($Arguments) $script:revisionQuery = $Arguments -join ' '; 'b' * 40 }
            'Write-QuietCommitCiPlan' = { param($Revision) $script:planned = $Revision }
            'Invoke-QuietCommitPullRequest' = { param($WorkspaceRoot, $Revision, [switch]$MergePullRequest, [switch]$NoBranchDelete, [switch]$Confirm) $script:pullRequest = [pscustomobject]@{ Root = $WorkspaceRoot; Revision = $Revision; Merge = [bool]$MergePullRequest; Keep = [bool]$NoBranchDelete; Confirm = [bool]$Confirm } }
        }
        # Operations a run approved, read from the verbose stream of its output.
        function Get-ApprovedOperation($Output) {
            @($Output | Where-Object { $_ -is [Management.Automation.VerboseRecord] -and $_.Message -like 'Performing the operation *' } | ForEach-Object {$_.Message})
        }
    }

    BeforeEach {
        $script:operations = [Collections.Generic.List[object]]::new()
        $script:sequence = [Collections.Generic.List[string]]::new()
        $script:skipped = $null; $script:sniffedBytes = $null; $script:planned = $null; $script:pullRequest = $null; $script:revisionQuery = $null
    }

    It 'adds each co-author once, warns about undocumented script changes, sniffs, commits and merges' {
        $root = New-CommitRepository
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'scripts', 'C.ps1')) 'param()'
        $output = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $flowDoubles -Action {
            & $commitModule { param($Root)
                Invoke-QuietScriptCommitWorkspace -Message "Change A`n`nCo-Authored-By: Codex <noreply@openai.com>" -WorkspaceRoot $Root -CoAuthoredBy @('Claude', 'Codex', 'Claude', 'Fixture <fixture@example.invalid>') -MaxChangedFileSize 1KB -MergePullRequest -NoBranchDelete -NoSyncChecks -NoScriptShouldProcessCheck -SkipCheck Extra -Confirm:$false -Verbose
            } $root 3>&1 4>&1
        }
        $warnings = @($output | Where-Object { $_ -is [Management.Automation.WarningRecord] } | ForEach-Object {$_.Message})
        $warnings | Should -Be @(
            'ScriptDocDrift: scripts/C.ps1 changed without a matching change to docs/scripts/C.md. Update the doc, or pass -NoScriptDocDriftWarning to override.'
            'ScriptDocDrift: scripts/lib/A.psm1 changed without a matching change to docs/scripts/lib/A.md. Update the doc, or pass -NoScriptDocDriftWarning to override.'
        ) -Because 'an untracked script counts as much as a tracked one'
        $script:sniffedBytes | Should -Be 1000 -Because "KB is decimal; KiB is binary"
        $script:skipped | Should -Be @('Extra', 'ScriptsReadme', 'DocsCredits', 'Credits', 'GitHubWorkflowDocs', 'ScriptShouldProcess', 'Resources', 'ScriptContracts')
        $commit = @($script:operations | Where-Object { $_ -contains 'commit' })[0]
        $commit[-1] | Should -BeExactly "Change A`n`nCo-Authored-By: Codex <noreply@openai.com>`n`nCo-Authored-By: Claude Sonnet 5 <noreply@anthropic.com>`nCo-Authored-By: Fixture <fixture@example.invalid>"
        $script:revisionQuery | Should -BeExactly 'rev-parse HEAD'
        $script:planned | Should -BeExactly ('b' * 40)
        $script:pullRequest.Root | Should -BeExactly $root
        $script:pullRequest.Revision | Should -BeExactly ('b' * 40)
        $script:pullRequest.Merge | Should -BeTrue
        $script:pullRequest.Keep | Should -BeTrue
        $script:pullRequest.Confirm | Should -BeFalse -Because 'the approved push runs without a further prompt'
        Get-ApprovedOperation $output | Should -Be @(
            "Performing the operation `"git add --all --`" on target `"$root`"."
            "Performing the operation `"git commit -m <message>`" on target `"$root`"."
        )
    }

    It 'checks the baseline before the registry and again after staging, then commits the message unchanged' {
        $root = New-CommitRepository
        $output = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $flowDoubles -Action {
            & $commitModule { param($Root) Invoke-QuietScriptCommitWorkspace -Message 'Plain message' -WorkspaceRoot $Root -NoScriptDocDriftWarning -Confirm:$false } $root 3>&1
        }
        @($output | Where-Object { $_ -is [Management.Automation.WarningRecord] }).Count | Should -Be 0 -Because 'the drift warning is silenced'
        $script:sequence | Should -Be @('baseline', 'checks', 'add', 'baseline', 'commit')
        @($script:skipped).Count | Should -Be 0 -Because 'no check is skipped unless asked'
        @($script:operations | Where-Object { $_ -contains 'commit' })[0][-1] | Should -BeExactly 'Plain message'
        $script:pullRequest | Should -BeNullOrEmpty
    }

    It 'names a known agent by its documented trailer and pushes without merging on -Watch' {
        $root = New-CommitRepository
        $output = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $flowDoubles -Action {
            & $commitModule { param($Root) Invoke-QuietScriptCommitWorkspace -Message 'Change' -WorkspaceRoot $Root -CoAuthoredBy Codex -Watch -NoScriptDocDriftWarning -Confirm:$false } $root
        }
        @($script:operations | Where-Object { $_ -contains 'commit' })[0][-1] | Should -BeExactly "Change`n`nCo-Authored-By: Codex <noreply@openai.com>"
        $script:pullRequest.Revision | Should -BeExactly ('b' * 40)
        $script:pullRequest.Merge | Should -BeFalse
        $script:pullRequest.Keep | Should -BeFalse
    }

    It 'previews the push step without pushing' {
        Use-QuietTestFunctionDouble -Module $commitModule -Doubles $flowDoubles -Action {
            & $commitModule { param($Root) Send-QuietCommitToPullRequest -WorkspaceRoot $Root -Revision ('b' * 40) -MergePullRequest -WhatIf } $TestDrive
        }
        $script:pullRequest | Should -BeNullOrEmpty
    }

    It 'asks to approve the push step as: <Action>' -ForEach @(
        @{ Merge = $true; Action = 'Push, watch and merge the existing pull request after required CI' }
        @{ Merge = $false; Action = 'Push and watch the existing pull request' }
    ) {
        $output = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $flowDoubles -Action {
            & $commitModule { param($Root, $Merge) Send-QuietCommitToPullRequest -WorkspaceRoot $Root -Revision ('b' * 40) -MergePullRequest:$Merge -Confirm:$false -Verbose } $TestDrive $Merge 4>&1
        }
        Get-ApprovedOperation $output | Should -Be @("Performing the operation `"$Action`" on target `"$('b' * 40)`".")
        $script:pullRequest.Merge | Should -Be $Merge
        $script:pullRequest.Confirm | Should -BeFalse
    }

    It 'reads only the prepared index for the drift warning with -NoAll' {
        $root = New-CommitRepository
        Invoke-FixtureGit $root @('add', '--', 'scripts/B.ps1')
        $doubles = $flowDoubles.Clone()
        $doubles['Assert-QuietStagedWorkspaceChecks'] = { param($WorkspaceRoot) $script:stagedChecked = $WorkspaceRoot }
        $output = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $doubles -Action {
            & $commitModule { param($Root) Invoke-QuietScriptCommitWorkspace -Message 'Index only' -WorkspaceRoot $Root -NoAll -Watch -NoCommitFileSnifferWarning -Confirm:$false } $root 3>&1
        }
        @($output | Where-Object { $_ -is [Management.Automation.WarningRecord] } | ForEach-Object {$_.Message}) | Should -Be @('ScriptDocDrift: scripts/B.ps1 changed without a matching change to docs/scripts/B.md. Update the doc, or pass -NoScriptDocDriftWarning to override.')
        $script:stagedChecked | Should -BeExactly $root
        $script:sequence | Should -Be @('commit') -Because 'the working tree is neither checked nor staged'
        @($script:operations | Where-Object { $_ -contains 'add' }).Count | Should -Be 0
        $script:pullRequest.Merge | Should -BeFalse
        $script:sniffedBytes | Should -BeNullOrEmpty
    }

    It 'treats a checkout whose HEAD cannot be read as having no tracked change for the drift warning' {
        $root = New-CommitRepository
        $doubles = $flowDoubles.Clone()
        $doubles['git'] = { if ($args -contains 'HEAD') { throw 'FixtureHeadUnreadable' } }
        $output = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $doubles -Action {
            & $commitModule { param($Root) Invoke-QuietScriptCommitWorkspace -Message 'No HEAD' -WorkspaceRoot $Root -NoCommitFileSnifferWarning -NoSyncChecks -NoScriptShouldProcessCheck -Confirm:$false } $root 3>&1
        }
        @($output | Where-Object { $_ -is [Management.Automation.WarningRecord] }).Count | Should -Be 0
        @($script:operations | Where-Object { $_ -contains 'commit' }).Count | Should -Be 1
    }

    It 'refuses a script analysis baseline that is <Case>' -ForEach @(
        @{ Case = 'missing'; Text = $null; Expected = 'CommitWorkspaceScriptAnalysisBaselineInvalid: baseline file is missing.' }
        @{ Case = 'malformed'; Text = '{'; Expected = 'CommitWorkspaceScriptAnalysisBaselineInvalid: malformed JSON.' }
        @{ Case = 'of another schema'; Text = '{"SchemaVersion":2,"Analyzer":"PSScriptAnalyzer","Entries":[]}'; Expected = 'CommitWorkspaceScriptAnalysisBaselineInvalid: invalid schema.' }
    ) {
        $root = [IO.Path]::Combine($TestDrive, 'baseline-' + [guid]::NewGuid().ToString('N'))
        if ($null -ne $Text) { $null = New-QuietTestFile ([IO.Path]::Combine($root, 'test', 'scripts', 'ScriptAnalyzer.baseline.json')) $Text } else { [void][IO.Directory]::CreateDirectory($root) }
        { & $commitModule { param($Root) Assert-QuietCommitScriptAnalysisBaseline -WorkspaceRoot $Root } $root } | Should -Throw $Expected
    }

    It 'warns only for a script under scripts/ other than the commit entry point, whose doc did not change' {
        $paths = @('README.md', 'src/a.ps1', 'scripts/RunProfiles/a.json', 'scripts/Commit-Workspace.ps1', 'scripts/lib/X.psm1', 'docs/scripts/lib/X.md', 'scripts/Y.ps1')
        $warnings = @(& $commitModule { param($Paths) Test-QuietScriptDocDrift -ChangedPaths $Paths } $paths 3>&1 | ForEach-Object {$_.Message})
        $warnings | Should -Be @('ScriptDocDrift: scripts/Y.ps1 changed without a matching change to docs/scripts/Y.md. Update the doc, or pass -NoScriptDocDriftWarning to override.')
    }

    It 'pauses for the duration it is given' {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        & $commitModule { Wait-QuietCommitSnapshotRetry -Milliseconds 100 }
        $watch.ElapsedMilliseconds | Should -BeGreaterOrEqual 90
    }

    Context 'prepared index' {
        BeforeEach {
            $script:diffResult = @{ Outcome = 'Failed'; ExitCode = 1 }
            $script:checkedRoots = [Collections.Generic.List[string]]::new()
            $script:indexDoubles = @{
                'Invoke-CiProcess' = { param($FilePath, $ArgumentList, $WorkingDirectory) $script:diffCall = $FilePath + ' ' + ($ArgumentList -join ' ') + ' in ' + $WorkingDirectory; $script:diffResult }
                'Invoke-WorkspaceNative' = { param($FilePath, $Arguments, $Root)
                    $script:exportCall = $FilePath + ' ' + ($Arguments -join ' ') + ' in ' + $Root
                    $prefix = ($Arguments | Where-Object { $_ -like '--prefix=*' }).Substring(9)
                    # A prefix that is not absolute would export into the current directory.
                    if ([IO.Path]::IsPathFullyQualified($prefix)) { $null = New-QuietTestFile ($prefix + 'scripts/lib/A.psm1') 'exported' } }
                'Assert-QuietCommitScriptAnalysisBaseline' = { param($WorkspaceRoot, $BaselineRoot, [switch]$IndexOnly) $script:checkedRoots.Add('baseline:' + [bool]$IndexOnly) }
                'Invoke-QuietCommitChecks' = { param($Root) $script:checkedRoots.Add('checks'); $script:snapshotSeen = $Root; $script:ceilingSeen = $env:GIT_CEILING_DIRECTORIES; [IO.File]::Exists([IO.Path]::Combine($Root, 'scripts', 'lib', 'A.psm1')) | Should -BeTrue }
            }
        }

        It 'checks an exported snapshot of the index and deletes it' {
            $savedCeiling = $env:GIT_CEILING_DIRECTORIES
            try {
                $env:GIT_CEILING_DIRECTORIES = 'before'
                Use-QuietTestFunctionDouble -Module $commitModule -Doubles $indexDoubles -Action {
                    & $commitModule { param($Root) Assert-QuietStagedWorkspaceChecks -WorkspaceRoot $Root } $TestDrive
                }
                $env:GIT_CEILING_DIRECTORIES | Should -BeExactly 'before'
            } finally { $env:GIT_CEILING_DIRECTORIES = $savedCeiling }
            $script:ceilingSeen | Should -BeExactly ([IO.Path]::GetDirectoryName($script:snapshotSeen)) -Because 'Git must not find the workspace around the snapshot'
            $script:checkedRoots | Should -Be @('baseline:True', 'checks', 'baseline:True')
            [IO.Directory]::Exists($script:snapshotSeen) | Should -BeFalse
            $script:diffCall | Should -BeExactly "git -C $TestDrive diff --cached --quiet --exit-code in $TestDrive"
            [IO.Path]::GetDirectoryName($script:snapshotSeen) | Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetFullPath($TestDrive), '.tmp', 'commit-index'))
            [IO.Path]::GetFileName($script:snapshotSeen) | Should -MatchExactly '\A[0-9a-f]{32}\z'
            $script:exportCall | Should -BeExactly "git -C $TestDrive checkout-index --all --prefix=$($script:snapshotSeen.Replace('\', '/'))/ in $TestDrive"
        }

        It 'refuses <Name>' -ForEach @(
            @{ Name = 'an empty index'; Result = @{ Outcome = 'Success'; ExitCode = 0 }; Expected = 'CommitWorkspaceNothingStaged' }
            @{ Name = 'an unreadable index'; Result = @{ Outcome = 'Failed'; ExitCode = 128 }; Expected = 'CommitWorkspaceIndexUnavailable' }
        ) {
            $script:diffResult = $Result
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $indexDoubles -Action {
                { & $commitModule { param($Root) Assert-QuietStagedWorkspaceChecks -WorkspaceRoot $Root } $TestDrive } | Should -Throw $Expected
            }
        }
    }

    Context 'analyzer baseline with entries' {
        BeforeEach {
            $script:baselineRoot = [IO.Path]::Combine($TestDrive, 'baseline-' + [guid]::NewGuid().ToString('N'))
            $null = New-QuietTestFile ([IO.Path]::Combine($baselineRoot, 'test', 'scripts', 'ScriptAnalyzer.baseline.json')) '{"SchemaVersion":1,"Analyzer":"PSScriptAnalyzer","Entries":[{"Rule":"x"}]}'
            $script:comparisons = [Collections.Generic.List[string]]::new()
        }

        It 'compares the worktree and the index with HEAD, or the index only, and reports <Name>' -ForEach @(
            @{ Name = 'a match'; Result = @{ Outcome = 'Success'; ExitCode = 0 }; Expected = $null }
            @{ Name = 'a change'; Result = @{ Outcome = 'Failed'; ExitCode = 1 }; Expected = 'CommitWorkspaceScriptAnalysisBaselineChanged*' }
            @{ Name = 'a failed comparison'; Result = @{ Outcome = 'Crash'; ExitCode = -1 }; Expected = 'CommitWorkspaceScriptAnalysisBaselineCheckFailed: worktree comparison Crash exit=-1' }
            @{ Name = 'a success in another case as a failed comparison'; Result = @{ Outcome = 'success'; ExitCode = 0 }; Expected = 'CommitWorkspaceScriptAnalysisBaselineCheckFailed: worktree comparison success exit=0' }
            @{ Name = 'a failure without difference as a failed comparison'; Result = @{ Outcome = 'Failed'; ExitCode = 0 }; Expected = 'CommitWorkspaceScriptAnalysisBaselineCheckFailed: worktree comparison Failed exit=0' }
            @{ Name = 'a failure in another case as a failed comparison'; Result = @{ Outcome = 'failed'; ExitCode = 1 }; Expected = 'CommitWorkspaceScriptAnalysisBaselineCheckFailed: worktree comparison failed exit=1' }
            @{ Name = 'a failure with another exit code as a failed comparison'; Result = @{ Outcome = 'Failed'; ExitCode = 2 }; Expected = 'CommitWorkspaceScriptAnalysisBaselineCheckFailed: worktree comparison Failed exit=2' }
        ) {
            $script:baselineResult = $Result
            $doubles = @{ 'Invoke-CiProcess' = { param($FilePath, $ArgumentList, $WorkingDirectory) $script:comparisons.Add($FilePath + ' ' + ($ArgumentList -join ' ') + ' in ' + $WorkingDirectory); $script:baselineResult } }
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $doubles -Action {
                if ($Expected) {
                    { & $commitModule { param($Root) Assert-QuietCommitScriptAnalysisBaseline -WorkspaceRoot $Root } $baselineRoot } | Should -Throw $Expected
                } else {
                    & $commitModule { param($Root) Assert-QuietCommitScriptAnalysisBaseline -WorkspaceRoot $Root } $baselineRoot
                    & $commitModule { param($Root) Assert-QuietCommitScriptAnalysisBaseline -WorkspaceRoot $Root -IndexOnly } $baselineRoot
                    $worktree = "git -C $baselineRoot diff --quiet --exit-code HEAD -- test/scripts/ScriptAnalyzer.baseline.json in $baselineRoot"
                    $index = "git -C $baselineRoot diff --quiet --exit-code --cached HEAD -- test/scripts/ScriptAnalyzer.baseline.json in $baselineRoot"
                    ($script:comparisons -join "`n") | Should -BeExactly (@($worktree, $index, $index) -join "`n")
                }
            }
        }

        It 'compares nothing for a baseline without entries' {
            $emptyRoot = [IO.Path]::Combine($TestDrive, 'baseline-' + [guid]::NewGuid().ToString('N'))
            $null = New-QuietTestFile ([IO.Path]::Combine($emptyRoot, 'test', 'scripts', 'ScriptAnalyzer.baseline.json')) '{"SchemaVersion":1,"Analyzer":"PSScriptAnalyzer","Entries":[]}'
            $doubles = @{ 'Invoke-CiProcess' = { param($FilePath, $ArgumentList, $WorkingDirectory) $script:comparisons.Add('compared'); @{ Outcome = 'Failed'; ExitCode = 1 } } }
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $doubles -Action {
                & $commitModule { param($Root) Assert-QuietCommitScriptAnalysisBaseline -WorkspaceRoot $Root } $emptyRoot
            }
            $script:comparisons.Count | Should -Be 0
        }
    }

    It 'detects a NUL byte in the leading 8000 bytes only: <Name>' -ForEach @(
        @{ Name = 'second byte'; Bytes = [byte[]](65, 0, 66); Expected = $true }
        @{ Name = 'first byte'; Bytes = [byte[]](0, 65); Expected = $true }
        @{ Name = 'byte 8000'; Bytes = [byte[]](@(65) * 7999 + @(0)); Expected = $true }
        @{ Name = 'byte 8001'; Bytes = [byte[]](@(65) * 8000 + @(0)); Expected = $false }
        @{ Name = 'a byte of value one'; Bytes = [byte[]](65, 1, 66); Expected = $false }
        @{ Name = 'no byte at all'; Bytes = [byte[]]::new(0); Expected = $false }
    ) {
        $path = [IO.Path]::Combine($TestDrive, 'content-' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllBytes($path, $Bytes)
        & $commitModule { param($Path) Test-QuietBinaryContent -Path $Path } $path | Should -BeExactly $Expected
    }

    Context 'changed file sniffer' {
        BeforeEach {
            $script:sniffRoot = [IO.Path]::Combine($TestDrive, 'sniff-' + [guid]::NewGuid().ToString('N'))
            $null = New-QuietTestFile ([IO.Path]::Combine($sniffRoot, 'small.txt')) 'small'
            $null = New-QuietTestFile ([IO.Path]::Combine($sniffRoot, 'large.txt')) ('x' * 64)
            $null = New-QuietTestFile ([IO.Path]::Combine($sniffRoot, 'exact.txt')) ('x' * 32)
            # Entries the sniffer must leave alone are oversized, so that reading one of them would warn.
            foreach ($name in 'ignored.txt', '3', 'gone.txt') { $null = New-QuietTestFile ([IO.Path]::Combine($sniffRoot, $name)) ('x' * 64) }
            foreach ($name in 'declared.bin', 'shouted.bin', 'unread.bin', 'blob.bin') { [IO.File]::WriteAllBytes([IO.Path]::Combine($sniffRoot, $name), [byte[]](1, 0, 2)) }
            $script:statusOutcome = 'Success'
            $script:loaded = @()
            $script:repositoryRoot = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($commitModule.Path)))
            $script:gitModulePath = [IO.Path]::Combine($repositoryRoot, 'src', 'Git', 'src', 'Quietly.Git', 'Quietly.Git.psm1')
            $script:sniffDoubles = @{
                'Import-Module' = { param($Name, $Scope, [switch]$DisableNameChecking) $script:sniffImports += @($Name) }
                'Get-Module' = { param($Name, [switch]$All) $script:loaded | Where-Object Name -CEQ $Name }
                'quiet' = {
                    if ($args -contains 'status') {
                        $entries = @(
                            [pscustomobject]@{ Kind = 'Ignored'; Path = 'ignored.txt'; Status = '' }
                            [pscustomobject]@{ Kind = 'Changed'; Path = 3; Status = '' }
                            [pscustomobject]@{ Kind = 'Changed'; Path = 'gone.txt'; Status = ' D' }
                            [pscustomobject]@{ Kind = 'Untracked'; Path = 'missing.txt'; Status = '' }
                            [pscustomobject]@{ Kind = 'Changed'; Path = 'declared.bin'; Status = 'M' }
                            [pscustomobject]@{ Kind = 'Changed'; Path = 'shouted.bin'; Status = 'M' }
                            [pscustomobject]@{ Kind = 'Changed'; Path = 'unread.bin'; Status = 'M' }
                            [pscustomobject]@{ Kind = 'Changed'; Path = 'blob.bin'; Status = 'M' }
                            [pscustomobject]@{ Kind = 'Changed'; Path = 'large.txt'; Status = $null }
                            [pscustomobject]@{ Kind = 'Changed'; Path = 'exact.txt'; Status = 'M' }
                            [pscustomobject]@{ Kind = 'Changed'; Path = 'small.txt'; Status = 'M' }
                        )
                        return [pscustomobject]@{ Outcome = $script:statusOutcome; Data = [pscustomobject]@{ Entries = $entries } }
                    }
                    # The attribute query: declared.bin is binary, shouted.bin holds another value, unread.bin could not be queried.
                    $value = @{ 'declared.bin' = 'set'; 'shouted.bin' = 'SET'; 'unread.bin' = 'set' }[[string]$args[-1]]
                    if (!$value) { $value = 'unspecified' }
                    $outcome = if ($args[-1] -ceq 'unread.bin') { 'Failed' } else { 'Success' }
                    [pscustomobject]@{ Outcome = $outcome; Data = [pscustomobject]@{ Entries = @([pscustomobject]@{ Value = $value }) } }
                }
            }
        }

        It 'warns about binary and oversized changes unless they are declared binary' {
            $script:sniffImports = @()
            $output = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $sniffDoubles -Action {
                & $commitModule { param($Root) Test-QuietCommitFileSniffer -WorkspaceRoot $Root -MaxBytes 32 } $sniffRoot 3>&1
            }
            $warnings = @($output | ForEach-Object {$_.Message})
            $warnings | Should -Be @(
                'CommitFileSniffer: shouted.bin (binary content). Mark it binary in .gitattributes if intentional, or pass -NoCommitFileSnifferWarning to override.'
                'CommitFileSniffer: unread.bin (binary content). Mark it binary in .gitattributes if intentional, or pass -NoCommitFileSnifferWarning to override.'
                'CommitFileSniffer: blob.bin (binary content). Mark it binary in .gitattributes if intentional, or pass -NoCommitFileSnifferWarning to override.'
                'CommitFileSniffer: large.txt (size 64 bytes exceeds 32 bytes). Mark it binary in .gitattributes if intentional, or pass -NoCommitFileSnifferWarning to override.'
            )
            ($script:sniffImports -join "`n") | Should -BeExactly (@(
                [IO.Path]::Combine($repositoryRoot, 'src/Core/src/Quietly/Quietly.psd1')
                [IO.Path]::Combine($repositoryRoot, 'src/Git/src/Quietly.Git/Quietly.Git.psd1')
            ) -join "`n")
        }

        It 'accepts the Git module already loaded from this checkout and does not import it again' {
            $script:sniffImports = @()
            $script:loaded = @([pscustomobject]@{ Name = 'Quietly.Git'; Path = $gitModulePath })
            $output = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $sniffDoubles -Action {
                & $commitModule { param($Root) Test-QuietCommitFileSniffer -WorkspaceRoot $Root -MaxBytes 32 } $sniffRoot 3>&1
            }
            @($output).Count | Should -Be 4
            @($script:sniffImports).Count | Should -Be 1 -Because 'only Core is registered again'
        }

        It 'refuses a Quietly module whose loaded path is this checkout''s in another case only' {
            $script:loaded = @([pscustomobject]@{ Name = 'Quietly.Git'; Path = $gitModulePath.ToUpperInvariant() })
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $sniffDoubles -Action {
                { & $commitModule { param($Root) Test-QuietCommitFileSniffer -WorkspaceRoot $Root -MaxBytes 32 } $sniffRoot } | Should -Throw 'CommitLocalModulePathMismatch: Quietly.Git; start a fresh session.'
            }
        }

        It 'registers the modules outside the global preview and confirmation preferences of a commit started with pwsh -File, and restores them' {
            # pwsh -File Commit-Workspace.ps1 -WhatIf -Confirm binds both preferences in the global scope. The top-level
            # code of a module reads them there, never in the function that imports it: the double loads a module too.
            $script:sniffSeen = @()
            $doubles = $sniffDoubles.Clone()
            $doubles['Import-Module'] = { param($Name, $Scope, [switch]$DisableNameChecking)
                $script:sniffSeen += @(New-Module -ScriptBlock { [string]$WhatIfPreference + '/' + [string]$ConfirmPreference } -ReturnResult)
            }
            $after = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $doubles -Action {
                $ambientWhatIf = $global:WhatIfPreference; $ambientConfirm = $global:ConfirmPreference
                try {
                    $global:WhatIfPreference = $true; $global:ConfirmPreference = 'Low'
                    $null = & $commitModule { param($Root) Test-QuietCommitFileSniffer -WorkspaceRoot $Root -MaxBytes 32 } $sniffRoot 3>&1
                    [string]$global:WhatIfPreference + '/' + [string]$global:ConfirmPreference
                } finally { $global:WhatIfPreference = $ambientWhatIf; $global:ConfirmPreference = $ambientConfirm }
            }
            $script:sniffSeen | Should -Be @('False/None', 'False/None')
            $after | Should -BeExactly 'True/Low' -Because 'staging and the commit are still previewed and confirmed'
        }

        It 'restores the global preview and confirmation preferences when a module fails to load' {
            $doubles = $sniffDoubles.Clone()
            $doubles['Import-Module'] = { param($Name, $Scope, [switch]$DisableNameChecking) throw 'QuietTestImportFailed' }
            $after = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $doubles -Action {
                $ambientWhatIf = $global:WhatIfPreference; $ambientConfirm = $global:ConfirmPreference
                try {
                    $global:WhatIfPreference = $true; $global:ConfirmPreference = 'Low'
                    try { $null = & $commitModule { param($Root) Test-QuietCommitFileSniffer -WorkspaceRoot $Root -MaxBytes 32 } $sniffRoot 3>&1; 'loaded' } catch { $_.Exception.Message }
                    [string]$global:WhatIfPreference + '/' + [string]$global:ConfirmPreference
                } finally { $global:WhatIfPreference = $ambientWhatIf; $global:ConfirmPreference = $ambientConfirm }
            }
            $after | Should -Be @('QuietTestImportFailed', 'True/Low')
        }

        It 'skips the check when git status cannot be read' {
            $script:statusOutcome = 'Failed'
            $output = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $sniffDoubles -Action {
                & $commitModule { param($Root) Test-QuietCommitFileSniffer -WorkspaceRoot $Root -MaxBytes 32 } $sniffRoot 3>&1
            }
            @($output | ForEach-Object {$_.Message}) | Should -Be @("CommitFileSniffer: could not read 'git status' via quiet (Outcome=Failed); skipping the binary/oversized-file check.")
        }

        It 'refuses a Quietly module loaded from another checkout' {
            $script:loaded = @([pscustomobject]@{ Name = 'Quietly.Git'; Path = [IO.Path]::Combine($TestDrive, 'other', 'Git.psm1') })
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $sniffDoubles -Action {
                { & $commitModule { param($Root) Test-QuietCommitFileSniffer -WorkspaceRoot $Root -MaxBytes 32 } $sniffRoot } | Should -Throw 'CommitLocalModulePathMismatch: Quietly.Git; start a fresh session.'
            }
        }
    }

    Context 'CI plan' {
        BeforeEach {
            $script:planRoot = [IO.Path]::Combine($TestDrive, 'plan-' + [guid]::NewGuid().ToString('N'))
            $null = New-QuietTestFile ([IO.Path]::Combine($planRoot, 'src/Core/src/Quietly/resources/yaml/YamlDotNet.dll')) 'parser'
            $script:planFile = [IO.Path]::Combine($planRoot, 'artifacts', 'plan.md')
            $script:plannerOutcome = 'Success'
            $script:plannerWrites = $true
            $script:archivedParser = $false
            $script:delivery = 'd' * 40
            $script:revisionQueries = [Collections.Generic.List[string]]::new()
            $script:plannerLines = [Collections.Generic.List[string]]::new()
            $script:planDoubles = @{
                'Get-QuietCommitPlanRevision' = { param($Arguments) $script:revisionQueries.Add($Arguments -join ' ')
                    if ($Arguments -contains 'refs/remotes/origin/develop') { return $script:delivery }
                    if ($Arguments[0] -ceq 'merge-base') { return 'e' * 40 } }
                'Invoke-WorkspaceNative' = { param($FilePath, $Arguments, $Root)
                    $script:archiveCall = $FilePath + ' ' + ($Arguments -join ' ') + ' in ' + $Root
                    $output = ($Arguments | Where-Object { $_ -like '--output=*' }).Substring(9)
                    $source = [IO.Path]::Combine($TestDrive, 'tree-' + [guid]::NewGuid().ToString('N'))
                    $null = New-QuietTestFile ([IO.Path]::Combine($source, 'src/Core/src/Quietly/README.md')) 'core'
                    if ($script:archivedParser) { $null = New-QuietTestFile ([IO.Path]::Combine($source, 'src/Core/src/Quietly/resources/yaml/YamlDotNet.dll')) 'archived' }
                    [Formats.Tar.TarFile]::CreateFromDirectory($source, $output, $false) }
                'Invoke-CiProcess' = { param($FilePath, $ArgumentList, $WorkingDirectory, $State, $OnOutput)
                    $script:plannerArguments = @($ArgumentList)
                    $snapshot = $ArgumentList[[array]::IndexOf($ArgumentList, '-SourceRoot') + 1]
                    $script:plannerSnapshot = $snapshot
                    $parser = [IO.Path]::Combine($snapshot, 'src/Core/src/Quietly/resources/yaml/YamlDotNet.dll')
                    $script:parserCopied = [IO.File]::Exists($parser)
                    $script:parserText = if ($script:parserCopied) { [IO.File]::ReadAllText($parser) }
                    foreach ($index in 1..9) { & $OnOutput @{ Stream = 'stderr'; Text = "diagnostic $index" } $State }
                    & $OnOutput @{ Stream = 'STDERR'; Text = 'shouted' } $State
                    & $OnOutput @{ Stream = 'stdout'; Text = 'planner progress' } $State
                    if ($script:plannerWrites) { $null = New-QuietTestFile $script:planFile '# Plan' }
                    @{ Outcome = $script:plannerOutcome; ExitCode = 0 } }
                'Write-Host' = { param($Object) $script:plannerLines.Add([string]$Object) }
            }
        }

        It 'plans from the merge base with origin/develop and copies the YAML parser into the snapshot' {
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $planDoubles -Action {
                & $commitModule { param($Root, $Plan) $WorkspaceRoot = $Root; $planPath = $Plan; Write-QuietCommitCiPlan -Revision ('a' * 40) } $planRoot $planFile
            }
            $script:revisionQueries[0] | Should -BeExactly 'rev-parse --verify --quiet refs/remotes/origin/develop'
            $script:revisionQueries[1] | Should -BeExactly ('merge-base ' + ('d' * 40) + ' ' + ('a' * 40))
            $planner = [IO.Path]::Combine([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($commitModule.Path)), 'New-CiImpactPlan.ps1')
            ($script:plannerArguments -join "`n") | Should -BeExactly (@('-NoProfile', '-NonInteractive', '-File', $planner, '-WorkspaceRoot', $planRoot, '-SourceRoot', $script:plannerSnapshot, '-Base', ('e' * 40), '-Revision', ('a' * 40), '-MarkdownPath', $planFile) -join "`n")
            $script:parserCopied | Should -BeTrue
            $script:plannerLines | Should -Be @('shouted', 'planner progress', "CI plan for $('a' * 40) written to $planFile") -Because 'only the stream named stderr exactly is kept as diagnostics'
            # Checks this run's own snapshot: other workers share the temporary directory.
            [IO.Path]::GetDirectoryName($script:plannerSnapshot) | Should -BeExactly ([IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar))
            [IO.Path]::GetFileName($script:plannerSnapshot) | Should -MatchExactly '\Aquiet-commit-plan-[0-9a-f]{32}\z'
            $script:archiveCall | Should -BeExactly "git archive --format=tar --output=$($script:plannerSnapshot).tar $('a' * 40) in $planRoot"
            [IO.Directory]::Exists($script:plannerSnapshot) | Should -BeFalse
            [IO.File]::Exists($script:plannerSnapshot + '.tar') | Should -BeFalse
        }

        It 'replaces a parser the archive already holds with the one of the workspace' {
            $script:archivedParser = $true
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $planDoubles -Action {
                & $commitModule { param($Root, $Plan) $WorkspaceRoot = $Root; $planPath = $Plan; Write-QuietCommitCiPlan -Revision ('a' * 40) } $planRoot $planFile
            }
            $script:parserText | Should -BeExactly 'parser'
        }

        It 'plans without a parser when the workspace holds none' {
            [IO.File]::Delete([IO.Path]::Combine($planRoot, 'src/Core/src/Quietly/resources/yaml/YamlDotNet.dll'))
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $planDoubles -Action {
                & $commitModule { param($Root, $Plan) $WorkspaceRoot = $Root; $planPath = $Plan; Write-QuietCommitCiPlan -Revision ('a' * 40) } $planRoot $planFile
            }
            $script:parserCopied | Should -BeFalse
            $script:plannerLines[-1] | Should -BeExactly "CI plan for $('a' * 40) written to $planFile"
        }

        It 'refuses <Name>' -ForEach @(
            @{ Name = 'a planner that succeeds without writing the plan'; Outcome = 'Success'; Writes = $false }
            @{ Name = 'a planner that fails after writing the plan'; Outcome = 'Failed'; Writes = $true }
            @{ Name = 'an outcome that is Success in another case only'; Outcome = 'success'; Writes = $true }
        ) {
            $script:plannerOutcome = $Outcome
            $script:plannerWrites = $Writes
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $planDoubles -Action {
                { & $commitModule { param($Root, $Plan) $WorkspaceRoot = $Root; $planPath = $Plan; Write-QuietCommitCiPlan -Revision ('a' * 40) } $planRoot $planFile } |
                    Should -Throw "CommitWorkspacePlanUnavailable ($Outcome): *"
            }
            [IO.Directory]::Exists($script:plannerSnapshot) | Should -BeFalse
        }

        It 'plans a first commit against the empty tree and reports a failed planner with its last diagnostics' {
            $script:delivery = $null
            $script:plannerOutcome = 'Failed'
            $script:plannerWrites = $false
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $planDoubles -Action {
                { & $commitModule { param($Root, $Plan) $WorkspaceRoot = $Root; $planPath = $Plan; Write-QuietCommitCiPlan -Revision ('a' * 40) } $planRoot $planFile } |
                    Should -Throw 'CommitWorkspacePlanUnavailable (Failed): diagnostic 2 diagnostic 3 diagnostic 4 diagnostic 5 diagnostic 6 diagnostic 7 diagnostic 8 diagnostic 9'
            }
            $script:revisionQueries[1] | Should -BeExactly ('rev-parse --verify --quiet ' + ('a' * 40) + '^')
            $script:plannerArguments[$script:plannerArguments.IndexOf('-Base') + 1] | Should -BeExactly '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
        }

        It 'returns no revision for a missing optional ref and refuses any other failure' {
            $script:revisionResult = @{ Outcome = 'Failed'; ExitCode = 1 }
            $doubles = @{ 'Invoke-CiProcess' = { param($FilePath, $ArgumentList, $WorkingDirectory, $State, $OnOutput) $script:revisionResult } }
            Use-QuietTestFunctionDouble -Module $commitModule -Doubles $doubles -Action {
                & $commitModule { $WorkspaceRoot = $TestDrive; Get-QuietCommitPlanRevision @('rev-parse', '--verify', '--quiet', 'refs/x') } | Should -BeNullOrEmpty
                $script:revisionResult = @{ Outcome = 'Failed'; ExitCode = 128 }
                { & $commitModule { $WorkspaceRoot = $TestDrive; Get-QuietCommitPlanRevision @('rev-parse', 'HEAD') } } | Should -Throw 'CommitWorkspacePlanRevisionUnavailable: rev-parse HEAD'
            }
        }

        Context 'revision query' {
            BeforeEach {
                $script:revisionResult = @{ Outcome = 'Success'; ExitCode = 0 }
                $script:revisionRecords = @()
                $script:revisionDoubles = @{ 'Invoke-CiProcess' = { param($FilePath, $ArgumentList, $WorkingDirectory, $State, $OnOutput)
                        $script:revisionCall = $FilePath + ' ' + ($ArgumentList -join ' ') + ' in ' + $WorkingDirectory
                        foreach ($record in $script:revisionRecords) { & $OnOutput $record $State }
                        $script:revisionResult } }
            }

            It 'returns the <Length>-character SHA that Git prints on the stream named stdout exactly' -ForEach @(@{ Length = 40 }, @{ Length = 64 }) {
                $script:revisionRecords = @(
                    @{ Stream = 'stderr'; Text = 'f' * 40 }
                    @{ Stream = 'stdout'; Text = 'a' * $Length }
                    @{ Stream = 'STDOUT'; Text = 'e' * 40 }
                    @{ Stream = 'stderr'; Text = 'c' * 40 }
                )
                $sha = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $revisionDoubles -Action {
                    & $commitModule { param($Root) $WorkspaceRoot = $Root; Get-QuietCommitPlanRevision @('rev-parse', 'HEAD') } $TestDrive
                }
                $sha | Should -BeExactly ('a' * $Length)
                $script:revisionCall | Should -BeExactly "git rev-parse HEAD in $TestDrive"
            }

            It 'refuses <Name>' -ForEach @(
                @{ Name = 'an outcome that is Success in another case only'; Result = @{ Outcome = 'success'; ExitCode = 0 }; Text = 'a' * 40; Arguments = @('rev-parse', 'HEAD') }
                @{ Name = 'a successful query that prints no SHA'; Result = @{ Outcome = 'Success'; ExitCode = 0 }; Text = 'not-a-sha'; Arguments = @('rev-parse', 'HEAD') }
                @{ Name = 'a SHA of neither object format'; Result = @{ Outcome = 'Success'; ExitCode = 0 }; Text = 'a' * 52; Arguments = @('rev-parse', 'HEAD') }
                @{ Name = 'a SHA in upper case'; Result = @{ Outcome = 'Success'; ExitCode = 0 }; Text = 'A' * 40; Arguments = @('rev-parse', 'HEAD') }
                @{ Name = 'a required ref that is missing'; Result = @{ Outcome = 'Failed'; ExitCode = 1 }; Text = ''; Arguments = @('rev-parse', 'HEAD') }
                @{ Name = 'an optional ref whose query fails otherwise'; Result = @{ Outcome = 'Failed'; ExitCode = 128 }; Text = ''; Arguments = @('rev-parse', '--verify', '--quiet', 'refs/x') }
                @{ Name = 'a missing ref whose quiet option is in another case only'; Result = @{ Outcome = 'Failed'; ExitCode = 1 }; Text = ''; Arguments = @('rev-parse', '--verify', '--QUIET', 'refs/x') }
            ) {
                $script:revisionResult = $Result
                $script:revisionRecords = @(@{ Stream = 'stdout'; Text = $Text })
                Use-QuietTestFunctionDouble -Module $commitModule -Doubles $revisionDoubles -Action {
                    { & $commitModule { param($Root, $Query) $WorkspaceRoot = $Root; Get-QuietCommitPlanRevision $Query } $TestDrive $Arguments } |
                        Should -Throw ('CommitWorkspacePlanRevisionUnavailable: ' + ($Arguments -join ' '))
                }
            }

            It 'returns no revision for a missing optional ref even when the failed query printed a SHA' {
                $script:revisionResult = @{ Outcome = 'Failed'; ExitCode = 1 }
                $script:revisionRecords = @(@{ Stream = 'stdout'; Text = 'a' * 40 })
                $sha = Use-QuietTestFunctionDouble -Module $commitModule -Doubles $revisionDoubles -Action {
                    & $commitModule { param($Root) $WorkspaceRoot = $Root; Get-QuietCommitPlanRevision @('rev-parse', '--verify', '--quiet', 'refs/x') } $TestDrive
                }
                $sha | Should -BeNullOrEmpty
            }
        }
    }
}
