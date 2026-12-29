#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $planModule = Import-QuietTestLibrary -Name 'Get-QuietReleasePlan'
    # The entry point imports these lazily; loading them first lets the doubles replace their commands.
    & $planModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        Import-Module ([IO.Path]::Combine($library, 'GalleryRelease.psm1')) -DisableNameChecking -ErrorAction Stop
        Import-Module ([IO.Path]::Combine($library, 'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
    }
    $script:revision = 'c' * 40
    $script:tag = 'Quietly/v1.2.3'
    $script:gitTag = 'Quietly.Git/v1.2.3'
    # The checkout two levels above the loaded module: the default WorkspaceRoot of the entry point.
    $script:defaultRoot = [IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($planModule.Path), '..', '..'))
    # ShouldProcess writes its preview to the host only: a transcript keeps the text.
    $script:whatIfText={
        param([scriptblock]$Action)
        $transcript=[IO.Path]::Combine($TestDrive,'whatif-'+[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=& $Action}finally{$null=Stop-Transcript}
        [IO.File]::ReadAllText($transcript)
    }
}


Describe 'Invoke-QuietScriptGetQuietReleasePlan' {
    BeforeEach {
        $script:gitCalls = [Collections.Generic.List[object]]::new()
        $script:gitOutput = @{}
        $script:gitOutcome = 'Success'
        $script:gitFailure = ''
        Mock Resolve-QuietGalleryReleaseTag -ModuleName 'Get-QuietReleasePlan' {
            [pscustomobject]@{ Tag = $Tag; Module = $Tag.Split('/')[0]; Component = 'Core'; Project = 'p'; Version = '1.2.3'; Published = $false }
        }
        Mock Resolve-QuietGalleryReleaseBatch -ModuleName 'Get-QuietReleasePlan' {
            $script:batchRequest = [pscustomobject]@{ Tag = $Tag; Revision = $Revision; Annotation = $Annotation }
            [pscustomobject]@{ Tags = @($script:tag, $script:gitTag); IsLeader = $true }
        }
        Mock Invoke-CiProcess -ModuleName 'Get-QuietReleasePlan' {
            $script:gitCalls.Add([pscustomobject]@{ FilePath = $FilePath; Arguments = @($ArgumentList); WorkingDirectory = $WorkingDirectory; Timeout = $TimeoutSeconds })
            & $OnOutput ([pscustomobject]@{ Stream = 'stderr'; Text = 'ignored diagnostic' }) $State
            foreach ($line in @($script:gitOutput[$ArgumentList[0]])) { if ($null -ne $line) { & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = $line }) $State } }
            [pscustomobject]@{ Outcome = $(if ($script:gitFailure -ceq $ArgumentList[0]) { 'Failure' } else { $script:gitOutcome }) }
        }
        $script:workspace = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
    }

    It 'returns the validated tag plan without Git access' {
        $plan = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace
        $plan.Module | Should -BeExactly 'Quietly'
        $plan.Version | Should -BeExactly '1.2.3'
        $gitCalls.Count | Should -Be 0
        Should -Invoke Resolve-QuietGalleryReleaseTag -ModuleName 'Get-QuietReleasePlan' -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq $script:workspace -and $Tag -ceq $script:tag }
    }

    It 'plans the checkout that holds the library when no workspace is given' {
        $plan = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag
        $plan.Module | Should -BeExactly 'Quietly'
        Should -Invoke Resolve-QuietGalleryReleaseTag -ModuleName 'Get-QuietReleasePlan' -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq $script:defaultRoot -and $Tag -ceq $script:tag }
    }

    It 'reads the tags from that checkout when no workspace is given' {
        $script:gitOutput['ls-remote'] = @(($revision + "`trefs/tags/$tag"), ($revision + "`trefs/tags/$gitTag"))
        $null = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -ReadBatch -Revision $revision -Confirm:$false
        $gitCalls.Count | Should -Be 2
        foreach ($call in $gitCalls) { $call.WorkingDirectory | Should -BeExactly $script:defaultRoot }
    }

    It 'appends the job outputs as UTF-8 LF lines after existing content' {
        $output = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        [IO.File]::WriteAllText($output, "previous=1`n")
        $null = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -OutputPath $output -Confirm:$false
        $bytes = [IO.File]::ReadAllBytes($output)
        $bytes[0] | Should -Be ([byte][char]'p')
        [Text.Encoding]::UTF8.GetString($bytes) | Should -BeExactly "previous=1`nmodule=Quietly`ncomponent=Core`nversion=1.2.3`n"
    }

    It 'creates the output file without a byte order mark' {
        $output = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -OutputPath $output -Confirm:$false
        [IO.File]::ReadAllBytes($output)[0] | Should -Be ([byte][char]'m')
    }

    It 'names each effect in its preview' {
        $output = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $text = & $script:whatIfText { Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -OutputPath $output -WhatIf }
        $text | Should -Match 'Append validated Gallery release outputs'
        $text = & $script:whatIfText { Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -WhatIf }
        $text | Should -Match 'Read annotated release batch and verify remote tag commits'
    }

    It 'stops at the first failed step' {
        { Use-QuietTestNonTerminatingError -Module (Get-Module 'Get-QuietReleasePlan') -Command Import-Module -Action {
            Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace
        } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
    }

    It 'resolves a relative output path from the current directory' {
        $directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = [IO.Directory]::CreateDirectory($directory)
        Push-Location -LiteralPath $directory
        try { $null = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -OutputPath 'out.txt' -Confirm:$false }
        finally { Pop-Location }
        [IO.File]::Exists([IO.Path]::Combine($directory, 'out.txt')) | Should -Be $true
    }

    It 'previews without writing outputs or reading Git' {
        $output = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $plan = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -OutputPath $output -WhatIf
        $plan.Module | Should -BeExactly 'Quietly'
        [IO.File]::Exists($output) | Should -Be $false
        $result = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -OutputPath $output -WhatIf
        $result | Should -BeNullOrEmpty
        $result = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -DeliveryBranch develop -OutputPath $output -WhatIf
        $result | Should -BeNullOrEmpty
        $gitCalls.Count | Should -Be 0
        [IO.File]::Exists($output) | Should -Be $false
    }

    It 'requires a full lower-case revision to read a batch (<Revision>)' -ForEach @(
        @{ Revision = '' }
        @{ Revision = 'C' * 40 }
        @{ Revision = 'c' * 39 }
        @{ Revision = 'c' * 52 }
        @{ Revision = ('c' * 40) + "`n" }
    ) {
        { Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $Revision -Confirm:$false } | Should -Throw -ExpectedMessage 'ReleaseBatchRevisionRequired'
        $gitCalls.Count | Should -Be 0
    }

    It 'checks every batch member on origin and emits the leader outputs' {
        $script:gitOutput['for-each-ref'] = @('Core 1.2.3 release', '', 'Quietly-Release-Batch: {}')
        $script:gitOutput['ls-remote'] = @(
            ('e' * 40) + "`trefs/tags/$tag"
            $revision + "`trefs/tags/$tag^{}"
            $revision + "`trefs/tags/$gitTag"
        )
        $output = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $plan = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -OutputPath $output -Confirm:$false
        $plan.Batch.IsLeader | Should -Be $true
        $gitCalls[0].FilePath | Should -BeExactly 'git'
        $gitCalls[0].Arguments | Should -Be @('for-each-ref', '--format=%(contents)', '--', "refs/tags/$tag")
        $gitCalls[0].WorkingDirectory | Should -BeExactly $workspace
        $gitCalls[0].Timeout | Should -Be 60
        $gitCalls[1].Arguments | Should -Be @('ls-remote', 'origin', "refs/tags/$tag", "refs/tags/$tag^{}", "refs/tags/$gitTag", "refs/tags/$gitTag^{}")
        # Without a delivery branch the plan reads the tags only.
        $gitCalls.Count | Should -Be 2
        $batchRequest.Annotation | Should -BeExactly "Core 1.2.3 release$([Environment]::NewLine)$([Environment]::NewLine)Quietly-Release-Batch: {}$([Environment]::NewLine)"
        $batchRequest.Revision | Should -BeExactly $revision
        [IO.File]::ReadAllText($output) | Should -BeExactly "module=Quietly`ncomponent=Core`nversion=1.2.3`nis_leader=true`nrelease_tags=[`"$tag`",`"$gitTag`"]`n"
    }

    It 'reads the batch of a repository that uses SHA-256 object names' {
        $long = 'c' * 64
        $script:gitOutput['ls-remote'] = @((('e' * 64) + "`trefs/tags/$tag"), ($long + "`trefs/tags/$tag^{}"), ($long + "`trefs/tags/$gitTag"))
        $plan = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $long -Confirm:$false
        $plan.Batch.IsLeader | Should -Be $true
        $batchRequest.Revision | Should -BeExactly $long
    }

    It 'rejects a batch member that origin does not point at the revision (<Case>)' -ForEach @(
        @{ Case = 'missing member'; Lines = @('REVISION' + "`trefs/tags/CORE^{}") }
        @{ Case = 'commit in upper case'; Lines = @((('C' * 40) + "`trefs/tags/CORE^{}"), ('REVISION' + "`trefs/tags/GIT")) }
        @{ Case = 'peeled commit elsewhere'; Lines = @(('REVISION' + "`trefs/tags/CORE"), (('d' * 40) + "`trefs/tags/CORE^{}"), ('REVISION' + "`trefs/tags/GIT")) }
    ) {
        $script:gitOutput['ls-remote'] = @($Lines | ForEach-Object { $_.Replace('REVISION', $revision).Replace('CORE', $tag).Replace('GIT', $gitTag) })
        $expected = if ($Case -eq 'missing member') { $gitTag } else { $tag }
        { Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -Confirm:$false } |
            Should -Throw -ExpectedMessage "ReleaseBatchRemoteTagMismatch: $expected"
    }

    It 'fails closed when Git <Case>' -ForEach @(
        @{ Case = 'fails'; Outcome = 'Failure'; Size = 1; Expected = 'ReleaseMetadataUnavailable' }
        @{ Case = 'returns more than 64 KiB'; Outcome = 'Success'; Size = 65537; Expected = 'ReleaseMetadataLimitExceeded' }
    ) {
        $script:gitOutcome = $Outcome
        $script:gitOutput['for-each-ref'] = @('x' * $Size)
        { Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -Confirm:$false } | Should -Throw -ExpectedMessage $Expected
    }

    It 'accepts exactly 64 KiB of tag metadata' {
        $script:gitOutput['for-each-ref'] = @('x' * 65536)
        $script:gitOutput['ls-remote'] = @(($revision + "`trefs/tags/$tag"), ($revision + "`trefs/tags/$gitTag"))
        $plan = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -Confirm:$false
        $plan.Batch.IsLeader | Should -Be $true
        $batchRequest.Annotation.Trim().Length | Should -Be 65536
    }

    It 'fetches the delivery branch <Branch> of origin and accepts a revision that it contains' -ForEach @(
        @{ Branch = 'develop' }
        @{ Branch = 'release/1.x' }
    ) {
        $script:gitOutput['ls-remote'] = @(($revision + "`trefs/tags/$tag"), ($revision + "`trefs/tags/$gitTag"))
        $output = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $plan = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -DeliveryBranch $Branch -OutputPath $output -Confirm:$false
        $plan.Batch.IsLeader | Should -Be $true
        $gitCalls.Count | Should -Be 4
        $gitCalls[2].Arguments | Should -Be @('fetch', '--no-tags', '--quiet', 'origin', "+refs/heads/${Branch}:refs/remotes/origin/$Branch")
        $gitCalls[3].Arguments | Should -Be @('rev-list', '--max-count=1', $revision, "^refs/remotes/origin/$Branch", '--')
        foreach ($call in $gitCalls) { $call.WorkingDirectory | Should -BeExactly $workspace }
        [IO.File]::ReadAllText($output) | Should -BeExactly "module=Quietly`ncomponent=Core`nversion=1.2.3`nis_leader=true`nrelease_tags=[`"$tag`",`"$gitTag`"]`n"
    }

    It 'refuses a revision that the delivery branch does not contain, before any output' {
        $script:gitOutput['ls-remote'] = @(($revision + "`trefs/tags/$tag"), ($revision + "`trefs/tags/$gitTag"))
        # rev-list names the commit that the branch leaves outside.
        $script:gitOutput['rev-list'] = @($revision)
        $output = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        { Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -DeliveryBranch develop -OutputPath $output -Confirm:$false } |
            Should -Throw -ExpectedMessage "ReleaseRevisionNotOnDeliveryBranch: $revision is not contained in origin/develop; tag a commit that a pull request merged into develop."
        [IO.File]::Exists($output) | Should -Be $false
    }

    It 'checks the remote tags before the delivery branch' {
        $script:gitOutput['ls-remote'] = @(($revision + "`trefs/tags/$tag"))
        { Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -DeliveryBranch develop -Confirm:$false } |
            Should -Throw -ExpectedMessage "ReleaseBatchRemoteTagMismatch: $gitTag"
        $gitCalls.Count | Should -Be 2
    }

    It 'fails closed when Git cannot <Case>' -ForEach @(
        @{ Case = 'fetch the delivery branch'; Command = 'fetch'; Calls = 3 }
        @{ Case = 'list the commits outside it'; Command = 'rev-list'; Calls = 4 }
    ) {
        $script:gitOutput['ls-remote'] = @(($revision + "`trefs/tags/$tag"), ($revision + "`trefs/tags/$gitTag"))
        $script:gitFailure = $Command
        $output = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        { Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -DeliveryBranch develop -OutputPath $output -Confirm:$false } |
            Should -Throw -ExpectedMessage 'ReleaseMetadataUnavailable'
        $gitCalls.Count | Should -Be $Calls
        [IO.File]::Exists($output) | Should -Be $false
    }

    It 'refuses a delivery branch without the batch read that checks it' {
        { Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -DeliveryBranch develop } | Should -Throw -ExpectedMessage 'ReleaseDeliveryBranchRequiresReadBatch'
        Should -Invoke Resolve-QuietGalleryReleaseTag -ModuleName 'Get-QuietReleasePlan' -Times 0 -Exactly
        $gitCalls.Count | Should -Be 0
    }

    It 'rejects a delivery branch that is not a plain branch name (<Label>)' -ForEach @(
        @{ Label = 'empty'; Branch = '' }
        @{ Label = 'option'; Branch = '--upload-pack=x' }
        @{ Label = 'leading dot'; Branch = '.develop' }
        @{ Label = 'space'; Branch = 'develop x' }
        @{ Label = 'exclusion'; Branch = '^develop' }
        @{ Label = 'refspec'; Branch = 'develop:refs/heads/x' }
        @{ Label = 'trailing line feed'; Branch = "develop`n" }
        # The Kelvin sign folds to k: a comparison that ignores case would take it for a letter of the name.
        @{ Label = 'letter that only folds to ASCII'; Branch = 'develop' + [char]0x212A }
    ) {
        # Before the plan, before Git and before the preview: with a batch read, without one and under WhatIf.
        foreach ($arguments in @(
                @{ ReadBatch = $true; Revision = $revision; Confirm = $false }
                @{ }
                @{ ReadBatch = $true; Revision = $revision; WhatIf = $true }
            )) {
            { Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -DeliveryBranch $Branch @arguments } |
                Should -Throw -ExpectedMessage 'ReleaseDeliveryBranchInvalid'
        }
        Should -Invoke Resolve-QuietGalleryReleaseTag -ModuleName 'Get-QuietReleasePlan' -Times 0 -Exactly
        $gitCalls.Count | Should -Be 0
    }

    It 'accepts a delivery branch name made of letters, digits, dots, dashes, underscores and slashes' {
        $script:gitOutput['ls-remote'] = @(($revision + "`trefs/tags/$tag"), ($revision + "`trefs/tags/$gitTag"))
        $null = Invoke-QuietScriptGetQuietReleasePlan -Tag $tag -WorkspaceRoot $workspace -ReadBatch -Revision $revision -DeliveryBranch '9a/B_c-d.e' -Confirm:$false
        $gitCalls[3].Arguments[3] | Should -BeExactly '^refs/remotes/origin/9a/B_c-d.e'
    }
}
