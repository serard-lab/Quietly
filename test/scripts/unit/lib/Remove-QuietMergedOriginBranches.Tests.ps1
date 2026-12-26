#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    $support = [IO.Path]::Combine($PSScriptRoot, '..', '..', 'support')
    Import-Module ([IO.Path]::Combine($support, 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($support, 'Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    $module = Import-QuietTestLibrary -Name Remove-QuietMergedOriginBranches
    $base = 'a' * 40
    $tip = 'b' * 40
    $moved = 'c' * 40
    $default = 'd' * 40
    $refs = "ref: refs/heads/stable`tHEAD`n$default`tHEAD`n$default`trefs/heads/stable`n$base`trefs/heads/develop"
    $pr = {
        param($Number, $Branch, $Oid, $Base = 'develop', $Fork = $false)
        @{ number = $Number; headRefName = $Branch; headRefOid = $Oid; baseRefName = $Base; mergedAt = '2026-11-19T09:00:00Z'; isCrossRepository = $Fork }
    }
    $plan = {
        param($Text, $Records)
        $json = ConvertTo-Json -InputObject @($Records) -Compress
        & $module {
            param($Text, $Json)
            $prs = ConvertFrom-QuietMergedBranchPullRequests -Json $Json
            Get-QuietMergedOriginBranchPlan -RemoteRefs $Text -PullRequests $prs
        } $Text $json
    }
}

Describe 'Merged origin policy' {
    It 'requires exact same-repository merge evidence in develop and protects delivery branches' {
        $text = "$refs`n$tip`trefs/heads/feature/squashed`n$moved`trefs/heads/feature/advanced`n$tip`trefs/heads/fix/fork`n$tip`trefs/heads/fix/other-base`n$tip`trefs/heads/main`n$tip`trefs/heads/master"
        $prs = @(
            & $pr 1 'feature/squashed' $tip
            & $pr 2 'feature/advanced' $tip
            & $pr 3 'fix/fork' $tip 'develop' $true
            & $pr 4 'fix/other-base' $tip 'main'
            & $pr 5 'stable' $default
            & $pr 6 'develop' $base
            & $pr 7 'main' $tip
            & $pr 8 'master' $tip
        )
        $rows = & $plan $text $prs
        $eligible = @($rows | Where-Object State -eq 'Eligible')
        $eligible.Count | Should -Be 1
        $eligible[0].Branch | Should -BeExactly 'feature/squashed'
        $eligible[0].PullRequest | Should -Be 1
        $eligible[0].Tip | Should -BeExactly $tip
        ($rows | Where-Object Branch -eq 'feature/advanced').Reason | Should -BeExactly 'TipDiffersFromPullRequest'
        ($rows | Where-Object Branch -eq 'fix/fork').Reason | Should -BeExactly 'NoMergedPullRequest'
        ($rows | Where-Object Branch -eq 'fix/other-base').Reason | Should -BeExactly 'NoMergedPullRequest'
        @($rows | Where-Object Reason -eq 'Protected').Branch | Should -Be @('develop', 'main', 'master', 'stable')
        @($rows | Where-Object State -eq 'Kept').Count | Should -Be 7
    }

    It 'keeps a branch whose only eligible-looking PR has a different case' {
        $rows = & $plan "$refs`n$tip`trefs/heads/fix/Speed" @(& $pr 1 'fix/speed' $tip)
        ($rows | Where-Object Branch -ceq 'fix/Speed').Reason | Should -BeExactly 'NoMergedPullRequest'
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'missing develop'; Pattern = 'MergedOriginDevelopMissing'; Transform = { param($s) $s -replace '[^\n]+refs/heads/develop', '' } }
        @{ Case = 'missing symbolic HEAD'; Pattern = 'MergedOriginDefaultUnknown'; Transform = { param($s) $s -replace 'ref: [^\n]+\n', '' } }
        @{ Case = 'missing HEAD hash'; Pattern = 'MergedOriginDefaultUnknown'; Transform = { param($s) $s -replace '[a-f0-9]{40}\tHEAD\n', '' } }
        @{ Case = 'mismatched HEAD'; Pattern = 'MergedOriginDefaultUnknown'; Transform = { param($s) $s -replace '[a-f0-9]{40}\tHEAD', (('f' * 40) + "`tHEAD") } }
        @{ Case = 'missing default branch'; Pattern = 'MergedOriginDefaultUnknown'; Transform = { param($s) $s -replace '[a-f0-9]{40}\trefs/heads/stable\n', '' } }
        @{ Case = 'unexpected tag'; Pattern = 'MergedOriginUnexpectedRef'; Transform = { param($s) "$s`n$('a' * 40)`trefs/tags/v1" } }
        @{ Case = 'duplicate symbolic HEAD'; Pattern = 'MergedOriginDefaultAmbiguous'; Transform = { param($s) "$s`nref: refs/heads/develop`tHEAD" } }
        @{ Case = 'duplicate HEAD hash'; Pattern = 'MergedOriginDefaultAmbiguous'; Transform = { param($s) "$s`n$('a' * 40)`tHEAD" } }
    ) {
        { & $plan (& $Transform $refs) @() } | Should -Throw -ExpectedMessage "$Pattern*"
    }

    It 'reads the HEAD lines only as Git writes them: <Case>' -ForEach @(
        @{ Case = 'another case of ref'; Transform = { param($s) $s -creplace '\Aref: ', 'Ref: ' } }
        @{ Case = 'another case of HEAD after the ref'; Transform = { param($s) $s -creplace '(refs/heads/stable)\tHEAD', "`$1`thead" } }
        @{ Case = 'another case of HEAD after the hash'; Transform = { param($s) $s -creplace '([a-f0-9]{40})\tHEAD', "`$1`thead" } }
    ) {
        $changed = & $Transform $refs
        $changed | Should -Not -BeExactly $refs
        { & $plan $changed @() } | Should -Throw -ExpectedMessage 'WorkBranchRemoteOutputInvalid*'
    }

    It 'protects the default branch by its exact name only' {
        $rows = & $plan "$refs`n$tip`trefs/heads/Stable" @(& $pr 1 'Stable' $tip)
        ($rows | Where-Object Branch -ceq 'Stable').Reason | Should -BeExactly 'MergedPullRequest'
        ($rows | Where-Object Branch -ceq 'stable').Reason | Should -BeExactly 'Protected'
    }

    It 'accepts only matching tips across generated branch and PR names' {
        $random = [Random]::new((Get-QuietTestSeed))
        $records = @()
        $lines = @($refs)
        $expected = @()
        foreach ($index in 1..40) {
            $name = "fix/$index-$($random.Next())"
            $head = if ($random.Next(2)) { $tip } else { $moved }
            $lines += "$tip`trefs/heads/$name"
            $records += & $pr $index $name $head
            if ($head -eq $tip) { $expected += $name }
        }
        @((& $plan ($lines -join "`r`n") $records | Where-Object State -eq 'Eligible').Branch | Sort-Object) | Should -Be @($expected | Sort-Object)
    }

    It 'fails closed on generated malformed ref lines' {
        $random = [Random]::new((Get-QuietTestSeed))
        foreach ($index in 1..20) {
            $oid = 'a' * $random.Next(1, 39)
            { & $plan "$refs`n$oid`trefs/heads/fix/$index" @() } | Should -Throw -ExpectedMessage 'WorkBranchRemoteOutputInvalid*'
        }
    }
}

Describe 'Merged origin orchestration' {
    BeforeEach {
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name { throw 'Unexpected native invocation' }
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name { 'https://github.com/owner/repo.git' } -ParameterFilter { $ArgumentList[0] -eq 'remote' }
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name { "ref: refs/heads/develop`tHEAD`n$('a'*40)`tHEAD`n$('a'*40)`trefs/heads/develop`n$('b'*40)`trefs/heads/fix/old" } -ParameterFilter { $ArgumentList[0] -eq 'ls-remote' }
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name { '[{"number":42,"headRefName":"fix/old","headRefOid":"' + ('b'*40) + '","baseRefName":"develop","mergedAt":"2026-11-19T09:00:00Z","isCrossRepository":false}]' } -ParameterFilter {
            $FilePath -eq 'gh' -and ($ArgumentList -join ' ') -like 'pr list --repo github.com/owner/repo --state merged --base develop *'
        }
    }

    It 'queries the plan by default without pushing' {
        $result = Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive -WarningVariable warnings -WarningAction SilentlyContinue
        ($result | Where-Object Branch -eq 'fix/old').State | Should -BeExactly 'Eligible'
        @($warnings) | Should -HaveCount 0 -Because 'one pull request is far below the default limit'
        Should -Invoke Invoke-QuietOriginBranchTool -ModuleName $module.Name -Times 0 -Exactly -ParameterFilter { 'push' -in $ArgumentList }
    }

    It 'reads the remote with these exact commands, in the workspace' {
        $null = Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive
        foreach ($line in @(
                'git remote get-url --all origin'
                'git remote get-url --push --all origin'
                'git ls-remote --symref origin HEAD refs/heads/*'
                'gh pr list --repo github.com/owner/repo --state merged --base develop --limit 1000 --json number,headRefName,headRefOid,baseRefName,mergedAt,isCrossRepository'
            )) {
            Should -Invoke Invoke-QuietOriginBranchTool -ModuleName $module.Name -Times 1 -Exactly -ParameterFilter { ($FilePath + ' ' + ($ArgumentList -join ' ')) -ceq $line -and $WorkspaceRoot -ceq $TestDrive }
        }
        Should -Invoke Invoke-QuietOriginBranchTool -ModuleName $module.Name -Times 4 -Exactly
    }

    It 'accepts a push URL that names the same repository in another case' {
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name { 'https://github.com/Owner/Repo' } -ParameterFilter { '--push' -in $ArgumentList }
        $result = Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive
        ($result | Where-Object Branch -eq 'fix/old').State | Should -BeExactly 'Eligible'
    }

    It 'stops at a failed step instead of going on to the next one' {
        {
            Use-QuietTestNonTerminatingError -Module $module -Command 'Get-QuietMergedBranchRepository' -Action { Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive }
        } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
        Should -Invoke Invoke-QuietOriginBranchTool -ModuleName $module.Name -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'ls-remote' }
    }

    It 'names the remote and the operation it previews' {
        $transcript = [IO.Path]::Combine($TestDrive, 'whatif-' + [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $transcript
        try { Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive -Apply -WhatIf } finally { $null = Stop-Transcript }
        [IO.File]::ReadAllText($transcript) | Should -Match ([regex]::Escape('"Check and optionally remove branches merged into develop" on target "origin"'))
    }

    It 'names every branch it is about to delete' {
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name { "ref: refs/heads/develop`tHEAD`n$('a'*40)`tHEAD`n$('a'*40)`trefs/heads/develop`n$('b'*40)`trefs/heads/fix/old`n$('c'*40)`trefs/heads/fix/older" } -ParameterFilter { $ArgumentList[0] -eq 'ls-remote' }
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name {
            '[{"number":42,"headRefName":"fix/old","headRefOid":"' + ('b'*40) + '","baseRefName":"develop","mergedAt":"2026-11-19T09:00:00Z","isCrossRepository":false},' +
            '{"number":41,"headRefName":"fix/older","headRefOid":"' + ('c'*40) + '","baseRefName":"develop","mergedAt":"2026-11-18T09:00:00Z","isCrossRepository":false}]'
        } -ParameterFilter { $FilePath -eq 'gh' }
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name {} -ParameterFilter { 'push' -in $ArgumentList }
        $records = @(Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive -Apply -Confirm:$false -Verbose 4>&1)
        $messages = @($records | Where-Object { $_ -is [Management.Automation.VerboseRecord] } | ForEach-Object { $_.Message })
        $messages | Should -Contain 'Performing the operation "Delete branches with an atomic, SHA-guarded Git push" on target "owner/repo on origin (fix/old, fix/older)".'
        @($records | Where-Object { $_ -isnot [Management.Automation.VerboseRecord] } | Where-Object State -eq 'Deleted').Branch | Should -Be @('fix/old', 'fix/older')
    }

    It 'warns when the merged pull request listing reaches its limit' {
        $result = Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive -Limit 1 -WarningVariable warnings -WarningAction SilentlyContinue
        ($result | Where-Object Branch -eq 'fix/old').State | Should -BeExactly 'Eligible'
        @($warnings) | Should -HaveCount 1
        [string]$warnings[0] | Should -BeExactly 'MergedOriginLimitReached: older pull requests might be missing from this plan.'
    }

    It 'does not invoke Git or GitHub with WhatIf' {
        Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive -Apply -WhatIf
        Should -Invoke Invoke-QuietOriginBranchTool -ModuleName $module.Name -Times 0 -Exactly
    }

    It 'deletes only the proven remote ref with an explicit SHA lease and atomic push' {
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name {} -ParameterFilter { 'push' -in $ArgumentList }
        $result = Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive -Apply -Confirm:$false
        ($result | Where-Object Branch -eq 'fix/old').State | Should -BeExactly 'Deleted'
        Should -Invoke Invoke-QuietOriginBranchTool -ModuleName $module.Name -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq 'git' -and ($ArgumentList -join ' ') -ceq (
                '-c remote.origin.mirror=false push --atomic --no-follow-tags --recurse-submodules=no --force-with-lease=refs/heads/fix/old:' + ('b'*40) + ' origin :refs/heads/fix/old'
            )
        }
    }

    It 'refuses a different push destination before reading the network' {
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name { 'https://github.com/other/repo' } -ParameterFilter { '--push' -in $ArgumentList }
        { Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive -Apply -Confirm:$false } | Should -Throw -ExpectedMessage 'MergedOriginRepositoryMismatch*'
        Should -Invoke Invoke-QuietOriginBranchTool -ModuleName $module.Name -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -in 'ls-remote', 'pr' -or 'push' -in $ArgumentList }
    }

    It 'reports an unconfirmed push without retrying' {
        Mock Invoke-QuietOriginBranchTool -ModuleName $module.Name { throw 'stale lease' } -ParameterFilter { 'push' -in $ArgumentList }
        { Invoke-QuietScriptRemoveQuietMergedOriginBranches -WorkspaceRoot $TestDrive -Apply -Confirm:$false } | Should -Throw -ExpectedMessage 'MergedOriginDeletionUnconfirmed*stale lease*'
        Should -Invoke Invoke-QuietOriginBranchTool -ModuleName $module.Name -Times 1 -Exactly -ParameterFilter { 'push' -in $ArgumentList }
    }
}

Describe 'Invoke-QuietOriginBranchTool' {
    BeforeEach {
        $script:toolRecords = @()
        $script:toolResult = [pscustomobject]@{ Outcome = 'Success'; ExitCode = 0 }
        Mock Invoke-CiProcess -ModuleName $module.Name {
            foreach ($record in $script:toolRecords) { & $OnOutput $record $State }
            $script:toolResult
        }
        $script:invokeTool = { & $module { Invoke-QuietOriginBranchTool git @('ls-remote', 'origin') $TestDrive } }
    }

    It 'returns standard output only, without the trailing line break' {
        $script:toolRecords = @([pscustomobject]@{ Stream = 'stdout'; Text = 'one' }, [pscustomobject]@{ Stream = 'stderr'; Text = 'noise' }, [pscustomobject]@{ Stream = 'stdout'; Text = 'two' })
        (& $invokeTool) -replace "`r", '' | Should -BeExactly "one`ntwo"
    }

    It 'runs the tool in the workspace for two minutes at most, with records of 1 MiB at most' {
        $null = & $invokeTool
        Should -Invoke Invoke-CiProcess -ModuleName $module.Name -Times 1 -Exactly -ParameterFilter {
            $FilePath -ceq 'git' -and ($ArgumentList -join ' ') -ceq 'ls-remote origin' -and $WorkingDirectory -ceq $TestDrive -and $TimeoutSeconds -eq 120 -and $MaxRecordChars -eq 1048576
        }
    }

    It 'returns standard output one character short of 1 MiB and refuses 1 MiB' {
        $script:toolRecords = @([pscustomobject]@{ Stream = 'stdout'; Text = ('x' * 1048575) })
        (& $invokeTool).Length | Should -Be 1048575
        $script:toolRecords = @([pscustomobject]@{ Stream = 'stdout'; Text = ('x' * 1048576) })
        { & $invokeTool } | Should -Throw -ExpectedMessage 'MergedOriginOutputTooLarge'
    }

    It 'stops before standard output reaches 1 MiB' {
        $script:toolRecords = @([pscustomobject]@{ Stream = 'stdout'; Text = ('x' * 1048000) }, [pscustomobject]@{ Stream = 'stdout'; Text = ('y' * 576) })
        { & $invokeTool } | Should -Throw -ExpectedMessage 'MergedOriginOutputTooLarge'
    }

    It 'reports a failed tool with its first argument' {
        $script:toolResult = [pscustomobject]@{ Outcome = 'Success'; ExitCode = 2 }
        { & $invokeTool } | Should -Throw -ExpectedMessage 'MergedOriginToolFailed: git ls-remote (Success, exit 2)'
    }
}
