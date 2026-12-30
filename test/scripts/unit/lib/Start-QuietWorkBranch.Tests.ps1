#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    # The library calls the product facade by its alias, also with a positional native command; a typed stand-in lets
    # the module-scoped double bind the same parameters.
    function global:quiet {
        [CmdletBinding(PositionalBinding = $false)]
        param([switch]$AsObject, [string]$C, [string]$WorkingDirectory, [string]$RecordDelimiter, [object]$Data, [scriptblock]$OnOutput, [scriptblock]$OnComplete, [string]$FilePath, [string[]]$ArgumentList, [Parameter(ValueFromRemainingArguments)][string[]]$Command)
        throw 'QuietStandInCalled'
    }
    $script:branchModule = Import-QuietTestLibrary -Name 'Start-QuietWorkBranch'
    $script:expectedModules = & $branchModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        $sourceRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($library, '..', '..'))
        $paths = @{}
        foreach ($component in @('Core', 'Git')) {
            $name = if ($component -ceq 'Core') { 'Quietly' } else { "Quietly.$component" }
            $manifest = Resolve-QuietWorkspacePath -WorkspaceRoot $sourceRoot -RelativePath "$name/$name.psd1"
            $paths[$name] =[pscustomobject]@{ Manifest = $manifest; Module = [IO.Path]::GetFullPath([IO.Path]::ChangeExtension($manifest, '.psm1')) }
        }
        [pscustomobject]@{ SourceRoot = $sourceRoot; Paths = $paths }
    }
    $script:core = 'Quietly'
    $script:git = 'Quietly.Git'
    $script:baseCommit = 'b' * 40
    $script:stashCommit = 'c' * 40

    function New-BranchStatus {
        param([string]$Branch = 'fix/old', [object[]]$Entries = @(), [long]$Conflicted = 0, [hashtable]$Extra = @{})
        $status = @{ Branch = $Branch; Clean = ($Entries.Count -eq 0); Entries = $Entries; Counts = @{ Conflicted = $Conflicted }; Detached = $false; Unborn = $false; Operations = @() }
        foreach ($key in $Extra.Keys) { $status[$key] = $Extra[$key] }
        $status
    }

    function Invoke-WorkBranch {
        param([hashtable]$Parameters = @{})
        $arguments = @{ Kind = 'feature'; Name = 'x'; WorkspaceRoot = $workspace; Confirm = $false }
        if ($Parameters.ContainsKey('Branch')) { $arguments.Remove('Kind'); $arguments.Remove('Name') }
        foreach ($key in $Parameters.Keys) { $arguments[$key] = $Parameters[$key] }
        Invoke-QuietScriptStartQuietWorkBranch @arguments
    }

    function Get-BranchFailure([scriptblock]$Action) {
        try { $null = & $Action } catch { return $_.Exception.Message }
        throw 'ExpectedFailure'
    }

    function Get-BranchHostText([scriptblock]$Action) {
        $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $path -UseMinimalHeader
        try { $null = & $Action } finally { $null = Stop-Transcript }
        [IO.File]::ReadAllText($path) -replace '\r?\n', ''
    }
}

AfterAll {
    Remove-Item -LiteralPath 'Function:\quiet' -ErrorAction SilentlyContinue
}

Describe 'Invoke-QuietScriptStartQuietWorkBranch' {
    BeforeEach {
        $script:workspace = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'README.md')) -Text "pending`n"
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($workspace, 'notes', 'new.txt')) -Text "new`n"
        $script:pending = @(@{ Path = 'README.md'; Status = 'Modified' }, @{ Path = 'notes/new.txt'; Status = 'Untracked' }, @{ Path = 'gone.txt'; Status = 'Deleted' })
        $script:world = @{
            Local = [Collections.Generic.List[string]]@('develop', 'fix/old')
            Remote = @{ 'refs/heads/develop' = $baseCommit }
            Head = $baseCommit
            Stash = $stashCommit
            Statuses = [Collections.Generic.Queue[object]]::new()
            Fail = @()
            Outcome = 'Failed'; ExitSource = $true; ExitAnalysis = $true; Error = @()
            StatusFailure = $null
            OnApply = $null
            Extra = @(); ExtraOn = '*'
        }
        $world.Statuses.Enqueue((New-BranchStatus -Entries $pending))
        $world.Statuses.Enqueue((New-BranchStatus))
        $world.Statuses.Enqueue((New-BranchStatus -Branch 'feature/x' -Entries $pending))
        $script:gitCalls = [Collections.Generic.List[string]]::new()
        $script:gitPreferences = [Collections.Generic.List[string]]::new()
        Mock quiet -ModuleName 'Start-QuietWorkBranch' {
            if ($Command) {
                $script:gitCalls.Add('status')
                $C | Should -BeExactly 'work-branch'
                $WorkingDirectory | Should -BeExactly $workspace
                $AsObject | Should -BeTrue
                $Command | Should -BeExactly @('git', 'status')
                $failure = $world.StatusFailure
                return [pscustomobject]@{
                    Outcome = $(if ($failure -eq 'Outcome') { 'Failed' } else { 'Success' })
                    Completeness = [pscustomobject]@{ Source = ($failure -ne 'Source'); Analysis = ($failure -ne 'Analysis') }
                    Error = $(if ($failure -eq 'Error') { , @('boom') } else { , @() })
                    Data = $world.Statuses.Dequeue()
                }
            }
            $arguments = @($ArgumentList)
            $key = $arguments -join ' '
            $script:gitCalls.Add($key)
            $script:gitPreferences.Add((& $script:branchModule { [string]$ConfirmPreference + '/' + [string]$WhatIfPreference }))
            $C | Should -BeExactly 'work-branch'
            $WorkingDirectory | Should -BeExactly $workspace
            $RecordDelimiter | Should -BeExactly "`n"
            $FilePath | Should -BeExactly 'git'
            $AsObject | Should -BeTrue
            $lines = switch -Regex ($key) {
                '\Acheck-ref-format --branch ' { @() }
                '\Abranch --list (?<name>.+)\z' { if ($world.Local -ccontains $Matches['name']) { @('  ' + $Matches['name']) } else { @() } }
                '\Als-remote --heads ' { @($arguments[3..($arguments.Count - 1)] | Where-Object { $world.Remote.ContainsKey($_) } | ForEach-Object { $world.Remote[$_] + "`t" + $_ }) }
                '\Astash push --include-untracked --message ' { @('Saved working directory') }
                '\Arev-parse --verify refs/stash\z' { @($world.Stash) }
                '\Aswitch ' { @() }
                '\Apull --ff-only --no-tags ' { if ($world.RemoteAfterPull) { $world.Remote = $world.RemoteAfterPull }; @() }
                '\Arev-parse HEAD\z' { @($world.Head) }
                '\Astash apply --index ' { if ($world.OnApply) { & $world.OnApply }; @() }
                default { throw "UnexpectedGit: $key" }
            }
            $runtime = [pscustomobject]@{ Data = $Data }
            & $OnOutput ([pscustomobject]@{ Stream = 'stderr'; Text = 'progress' }) $runtime
            if ($key -like $world.ExtraOn) { $lines = @($lines) + @($world.Extra) }
            foreach ($line in @($lines)) { & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = $line }) $runtime }
            $failing = @($world.Fail | Where-Object { $key -like $_ }).Count -gt 0
            [pscustomobject]@{
                Outcome = $(if ($failing) { $world.Outcome } else { 'Success' })
                Completeness = [pscustomobject]@{ Source = (!$failing -or $world.ExitSource); Analysis = (!$failing -or $world.ExitAnalysis) }
                Error = $(if ($failing) { , @($world.Error) } else { , @() })
                Data = (& $OnComplete $runtime)
            }
        }
        $script:loaded = @{ $core = @([pscustomobject]@{ Path = $expectedModules.Paths[$core].Module }); $git = @([pscustomobject]@{ Path = $expectedModules.Paths[$git].Module }) }
        $script:importedPath = @{}
        $script:imports = [Collections.Generic.List[object]]::new()
        Mock Get-Module -ModuleName 'Start-QuietWorkBranch' { $script:loaded["$Name"] }
        Mock Import-Module -ModuleName 'Start-QuietWorkBranch' {
            $identity = [IO.Path]::GetFileNameWithoutExtension("$Name")
            # A script block bound to the module runs in a child of the module's current scope: the calling function's preferences.
            $preferences = & $script:branchModule { [pscustomobject]@{ WhatIf = $WhatIfPreference; Confirm = $ConfirmPreference } }
            $script:imports.Add([pscustomobject]@{ Identity = $identity; Name = "$Name"; Scope = $Scope; WhatIf = $preferences.WhatIf; Confirm = $preferences.Confirm })
            $path = if ($script:importedPath.ContainsKey($identity)) { $script:importedPath[$identity] } else { $expectedModules.Paths[$identity].Module }
            $script:loaded[$identity] = @([pscustomobject]@{ Path = $path })
        }
        $script:hostLines = [Collections.Generic.List[string]]::new()
        Mock Write-Host -ModuleName 'Start-QuietWorkBranch' { $script:hostLines.Add([string]$Object) }
    }

    Context 'validation and preview' {
        It 'stops on a non-terminating failure while validating the delivery branch' {
            { Use-QuietTestNonTerminatingError -Module $branchModule -Command Assert-QuietWorkBranchBase -Action { Invoke-WorkBranch } } | Should -Throw '*QuietTestNonTerminatingError*'
            $gitCalls.Count | Should -Be 0
        }

        It 'refuses <Case> before any effect, also under WhatIf' -ForEach @(
            @{ Case = 'an unknown kind'; Parameters = @{ Branch = 'hotfix/x' }; Expected = 'WorkBranchKindInvalid' }
            @{ Case = 'an invalid name'; Parameters = @{ Name = 'a..b' }; Expected = 'WorkBranchNameInvalid' }
            @{ Case = 'a work branch as base'; Parameters = @{ BaseBranch = 'fix/old' }; Expected = 'WorkBranchBaseIsWorkBranch' }
        ) {
            foreach ($preview in @($false, $true)) {
                $Parameters['WhatIf'] = $preview
                Get-BranchFailure { Invoke-WorkBranch $Parameters } | Should -Match $Expected
            }
            $gitCalls.Count | Should -Be 0
            $imports.Count | Should -Be 0
        }

        It 'rejects the remote <Remote>' -ForEach @(@{ Remote = "origin`n" }, @{ Remote = 'or igin' }, @{ Remote = '' }) {
            { Invoke-WorkBranch @{ Remote = $Remote } } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptStartQuietWorkBranch'
        }

        It 'asks for the branch when neither a branch nor a kind and a name are given' {
            { Invoke-QuietScriptStartQuietWorkBranch -WorkspaceRoot $workspace -Confirm:$false } | Should -Throw -ErrorId 'MissingMandatoryParameter,Invoke-QuietScriptStartQuietWorkBranch'
            $gitCalls.Count | Should -Be 0
        }

        It 'takes a whole branch name by default, and never with a kind' {
            (Get-Command Invoke-QuietScriptStartQuietWorkBranch).DefaultParameterSet | Should -BeExactly 'Branch'
            { Invoke-QuietScriptStartQuietWorkBranch -Branch 'fix/x' -Kind fix -Name x -WhatIf } | Should -Throw -ErrorId 'AmbiguousParameterSet,Invoke-QuietScriptStartQuietWorkBranch'
        }

        It 'previews against the default checkout without loading modules or running Git' {
            $text = Get-BranchHostText { Invoke-QuietScriptStartQuietWorkBranch -Kind doc -Name multi-version -WhatIf }
            $text | Should -Match ([regex]::Escape('Shelve pending work, pull origin/develop and create doc/multi-version'))
            $text | Should -Match ([regex]::Escape('"' + $expectedModules.SourceRoot + '"'))
            $gitCalls.Count | Should -Be 0
            $imports.Count | Should -Be 0
        }
    }

    Context 'product modules' {
        It 'reimports Core globally and imports a missing Git locally' {
            $loaded.Remove($git)
            $null = Invoke-WorkBranch
            $imports.Count | Should -Be 2
            $imports[0].Name | Should -BeExactly $expectedModules.Paths[$core].Manifest
            $imports[0].Scope | Should -BeExactly 'Global'
            $imports[1].Name | Should -BeExactly $expectedModules.Paths[$git].Manifest
            $imports[1].Scope | Should -BeExactly 'Local'
        }

        It 'imports outside preview and confirmation, then restores both for Git' {
            $null = Invoke-QuietScriptStartQuietWorkBranch -Kind feature -Name x -WorkspaceRoot $workspace
            $imports[0].WhatIf | Should -BeExactly $false
            [string]$imports[0].Confirm | Should -BeExactly 'None'
            @($gitPreferences | Select-Object -Unique) | Should -BeExactly @("$ConfirmPreference/False")
        }

        It 'keeps an already loaded Git' {
            $null = Invoke-WorkBranch
            $imports.Count | Should -Be 1
            $imports[0].Identity | Should -BeExactly $core
        }

        It 'refuses a loaded <Identity> from another path' -ForEach @(@{ Identity = 'Quietly'; Component = 'Core' }, @{ Identity = 'Quietly.Git'; Component = 'Git' }) {
            $loaded[$Identity] = @([pscustomobject]@{ Path = $expectedModules.Paths[$Identity].Module.ToUpperInvariant() })
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeExactly "WorkBranchModulePathMismatch: $Component; start a fresh session."
            $gitCalls.Count | Should -Be 0
        }

        It 'refuses an import of <Identity> that resolves elsewhere' -ForEach @(@{ Identity = 'Quietly'; Component = 'Core' }, @{ Identity = 'Quietly.Git'; Component = 'Git' }) {
            $loaded.Remove($Identity)
            $importedPath[$Identity] = $expectedModules.Paths[$Identity].Module.ToUpperInvariant()
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeExactly "WorkBranchModulePathMismatch: $Component"
        }
    }

    Context 'starting the branch' {
        It 'shelves pending work, pulls the base and restores the work on a new untracked branch' {
            $result = Invoke-WorkBranch
            $shelfName = $result.ShelfName
            $shelfName | Should -Match '\Aquietly-shelf-before-feature/x-\d{8}-\d{6}\z'
            @($gitCalls) | Should -BeExactly @(
                'check-ref-format --branch feature/x'
                'check-ref-format --branch develop'
                'branch --list feature/x'
                'branch --list develop'
                'status'
                'ls-remote --heads origin refs/heads/feature/x refs/heads/develop'
                "stash push --include-untracked --message $shelfName"
                'rev-parse --verify refs/stash'
                'status'
                'switch develop'
                'pull --ff-only --no-tags origin develop'
                'rev-parse HEAD'
                'ls-remote --heads origin refs/heads/develop'
                'switch --no-track -c feature/x develop'
                "stash apply --index $stashCommit"
                'status'
            )
            $result.Branch | Should -BeExactly 'feature/x'
            $result.Kind | Should -BeExactly 'feature'
            $result.BaseBranch | Should -BeExactly 'develop'
            $result.BaseCommit | Should -BeExactly $baseCommit
            $result.PreviousBranch | Should -BeExactly 'fix/old'
            $result.Shelf | Should -BeExactly $stashCommit
            $result.RestoredFiles | Should -Be 3
            $result.ShelfRetained | Should -BeTrue
            @($hostLines) | Should -BeExactly @("Shelf retained: $stashCommit | $shelfName")
        }

        It 'uses the supplied branch, base, remote and shelf name' {
            $world.Local.Add('main')
            $world.Remote = @{ 'refs/heads/main' = $baseCommit }
            $world.Statuses.Clear()
            $world.Statuses.Enqueue((New-BranchStatus -Branch 'chore/a' -Entries $pending))
            $world.Statuses.Enqueue((New-BranchStatus -Branch 'chore/a'))
            $world.Statuses.Enqueue((New-BranchStatus -Branch 'doc/guide' -Entries $pending))
            $result = Invoke-WorkBranch @{ Branch = 'doc/guide'; BaseBranch = 'main'; Remote = 'upstream'; ShelfName = 'mine' }
            $gitCalls | Should -Contain 'ls-remote --heads upstream refs/heads/doc/guide refs/heads/main'
            $gitCalls | Should -Contain 'stash push --include-untracked --message mine'
            $gitCalls | Should -Contain 'pull --ff-only --no-tags upstream main'
            $gitCalls | Should -Contain 'switch --no-track -c doc/guide main'
            $result.ShelfName | Should -BeExactly 'mine'
            $result.Kind | Should -BeExactly 'doc'
            $result.PreviousBranch | Should -BeExactly 'chore/a'
        }

        It 'does not shelve a clean checkout' {
            $world.Statuses.Clear()
            foreach ($branch in @('fix/old', 'fix/old', 'feature/x')) { $world.Statuses.Enqueue((New-BranchStatus -Branch $branch)) }
            $result = Invoke-WorkBranch
            $gitCalls | Should -Not -Contain 'rev-parse --verify refs/stash'
            @($gitCalls | Where-Object { $_ -like 'stash *' }).Count | Should -Be 0
            $result.Shelf | Should -BeNullOrEmpty
            $result.ShelfName | Should -BeNullOrEmpty
            $result.RestoredFiles | Should -Be 0
            $result.ShelfRetained | Should -BeFalse
            $hostLines.Count | Should -Be 0
        }

        It 'accepts a SHA-256 shelf and base' {
            $world.Stash = 'd' * 64
            $world.Head = 'e' * 64
            $world.Remote['refs/heads/develop'] = 'e' * 64
            $result = Invoke-WorkBranch
            $result.Shelf | Should -BeExactly ('d' * 64)
            $result.BaseCommit | Should -BeExactly ('e' * 64)
        }
    }

    Context 'refusals before shelving' {
        It 'refuses <Case> and changes nothing' -ForEach @(
            @{ Case = 'a local branch'; Setup = { $world.Local.Add('feature/x') }; Expected = 'WorkBranchAlreadyExists: feature/x' }
            @{ Case = 'a missing local base'; Setup = { $world.Local.Remove('develop') }; Expected = 'WorkBranchLocalBaseMissing: develop' }
            @{ Case = 'a remote branch'; Setup = { $world.Remote['refs/heads/feature/x'] = $baseCommit }; Expected = 'WorkBranchAlreadyExistsOnRemote: origin/feature/x' }
            @{ Case = 'a missing remote base'; Setup = { $world.Remote.Clear() }; Expected = 'WorkBranchRemoteBaseMissing: origin/develop' }
            @{ Case = 'a detached unborn conflicted state'; Setup = { $world.Statuses.Clear(); $world.Statuses.Enqueue((New-BranchStatus -Conflicted 1 -Extra @{ Detached = $true; Unborn = $true; Operations = @(@{ Kind = 'Merge' }) })) }; Expected = 'WorkBranchInitialStateInvalid: Detached, Unborn, Conflicted, Operation:Merge' }
        ) {
            . $Setup
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeExactly $Expected
            @($gitCalls | Where-Object { $_ -like 'stash *' -or $_ -like 'switch *' -or $_ -like 'pull *' }).Count | Should -Be 0
        }

        It 'fails on an unreadable status: <Failure>' -ForEach @(@{ Failure = 'Outcome' }, @{ Failure = 'Source' }, @{ Failure = 'Analysis' }, @{ Failure = 'Error' }) {
            $world.StatusFailure = $Failure
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeExactly 'WorkBranchStatusFailed'
        }

        It 'refuses a reference git rejects' {
            $world.Fail = @('check-ref-format --branch develop')
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeExactly 'WorkBranchGitFailed: check-ref-format'
        }
    }

    Context 'recovery before the branch exists' {
        It 'restores the shelf on the original branch when <Case>' -ForEach @(
            @{ Case = 'the pull fails'; Setup = { $world.Fail = @('pull *') }; Expected = 'WorkBranchGitFailed: pull' }
            @{ Case = 'the branch cannot be created'; Setup = { $world.Fail = @('switch --no-track *') }; Expected = 'WorkBranchGitFailed: switch' }
            @{ Case = 'the base differs from the remote'; Setup = { $world.Head = 'f' * 40 }; Expected = "WorkBranchBaseDiffersFromRemote: develop $('f' * 40) vs origin $('b' * 40)" }
            @{ Case = 'the local SHA is uppercase'; Setup = { $world.Head = 'B' * 40 }; Expected = "WorkBranchBaseDiffersFromRemote: develop $('B' * 40) vs origin $('b' * 40)" }
            @{ Case = 'the remote base disappears'; Setup = { $world.RemoteAfterPull = @{ 'refs/heads/other' = 'b' * 40 } }; Expected = "WorkBranchBaseDiffersFromRemote: develop $('b' * 40) vs origin " }
            @{ Case = 'the shelf did not clean the checkout'; Setup = { $world.Statuses.Clear(); $world.Statuses.Enqueue((New-BranchStatus -Entries $pending)); $world.Statuses.Enqueue((New-BranchStatus -Entries $pending)) }; Expected = 'WorkBranchShelfDidNotCleanCheckout' }
        ) {
            . $Setup
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeExactly "$Expected | pending work restored on fix/old; shelf $stashCommit retained"
            @($gitCalls)[-2..-1] | Should -BeExactly @('switch fix/old', "stash apply --index $stashCommit")
        }

        It 'returns to the original branch without a shelf' {
            $world.Statuses.Clear()
            $world.Statuses.Enqueue((New-BranchStatus))
            $world.Statuses.Enqueue((New-BranchStatus))
            $world.Fail = @('pull *')
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeExactly 'WorkBranchGitFailed: pull | back on fix/old'
            $gitCalls[-1] | Should -BeExactly 'switch fix/old'
        }

        It 'reports where the work is when the recovery fails <Case>' -ForEach @(
            @{ Case = 'with a shelf'; Clean = $false; Expected = "WorkBranchGitFailed: pull | pending work kept in shelf $('c' * 40) (keep); restore it with git stash apply --index $('c' * 40)" }
            @{ Case = 'without a shelf'; Clean = $true; Expected = 'WorkBranchGitFailed: pull | checkout left on its current branch' }
        ) {
            if ($Clean) { $world.Statuses.Clear(); $world.Statuses.Enqueue((New-BranchStatus)); $world.Statuses.Enqueue((New-BranchStatus)) }
            $world.Fail = @('pull *', 'switch fix/old')
            Get-BranchFailure { Invoke-WorkBranch @{ ShelfName = 'keep' } } | Should -BeExactly $Expected
        }

        It 'reports a shelf whose re-application fails' {
            $world.Fail = @('pull *', 'stash apply *')
            Get-BranchFailure { Invoke-WorkBranch @{ ShelfName = 'keep' } } | Should -BeExactly "WorkBranchGitFailed: pull | pending work kept in shelf $stashCommit (keep); restore it with git stash apply --index $stashCommit"
        }

        It 'refuses the shelf identity <Identity>' -ForEach @(@{ Identity = 'C' * 40 }, @{ Identity = 'c' * 39 }, @{ Identity = 'c' * 41 }, @{ Identity = 'c' * 63 }, @{ Identity = 'g' * 40 }, @{ Identity = "$('c' * 40)`n$('c' * 40)" }) {
            $world.Stash = $Identity
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeLike 'WorkBranchShelfIdentityInvalid | pending work restored on fix/old; shelf *'
            $hostLines.Count | Should -Be 0
            $gitCalls | Should -Not -Contain 'switch develop'
        }
    }

    Context 'restoring on the new branch' {
        It 'keeps the branch and names the shelf when it cannot be applied' {
            $world.Fail = @('stash apply *')
            Get-BranchFailure { Invoke-WorkBranch @{ ShelfName = 'keep' } } | Should -BeExactly "WorkBranchGitFailed: stash | feature/x created; pending work kept in shelf $stashCommit (keep); restore it with git stash apply --index $stashCommit"
            $gitCalls[-1] | Should -BeExactly "stash apply --index $stashCommit"
        }

        It 'refuses a restore that ends <Case>' -ForEach @(
            @{ Case = 'on another branch'; Status = @{ Branch = 'develop' } }
            @{ Case = 'on a branch with different casing'; Status = @{ Branch = 'feature/X' } }
            @{ Case = 'with conflicts'; Status = @{ Conflicted = 2 } }
        ) {
            $world.Statuses.Clear()
            $world.Statuses.Enqueue((New-BranchStatus -Entries $pending))
            $world.Statuses.Enqueue((New-BranchStatus))
            $world.Statuses.Enqueue((New-BranchStatus -Branch $(if ($Status.Branch) { $Status.Branch } else { 'feature/x' }) -Entries $pending -Conflicted ([long]$Status.Conflicted)))
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeExactly "WorkBranchRestoreFailed: shelf $stashCommit retained"
        }

        It 'reports every shelved path whose content or status changed' {
            $world.OnApply = { [IO.File]::WriteAllText([IO.Path]::Combine($workspace, 'README.md'), "changed`n") }
            $world.Statuses.Clear()
            $world.Statuses.Enqueue((New-BranchStatus -Entries $pending))
            $world.Statuses.Enqueue((New-BranchStatus))
            $world.Statuses.Enqueue((New-BranchStatus -Branch 'feature/x' -Entries @($pending[0], @{ Path = 'notes/new.txt'; Status = 'Added' })))
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeExactly "WorkBranchShelfContentChanged: README.md, gone.txt, notes/new.txt; shelf $stashCommit retained"
        }
    }

    Context 'Git adapter bounds' {
        It 'ignores other streams and trims the returned text' {
            $world.Extra = @('', '')
            (Invoke-WorkBranch).BaseCommit | Should -BeExactly $baseCommit
        }

        It 'fails when Git reports <Case>' -ForEach @(
            @{ Case = 'a non-success outcome'; Change = @{} }
            @{ Case = 'an incomplete source'; Change = @{ Outcome = 'Success'; ExitSource = $false } }
            @{ Case = 'an incomplete analysis'; Change = @{ Outcome = 'Success'; ExitAnalysis = $false } }
            @{ Case = 'an error'; Change = @{ Outcome = 'Success'; Error = @('boom') } }
        ) {
            foreach ($key in $Change.Keys) { $world[$key] = $Change[$key] }
            $world.Fail = @('branch --list feature/x')
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeExactly 'WorkBranchGitFailed: branch'
        }

        It 'bounds the metadata to 65536 characters counting one LF per line: <Length>' -ForEach @(
            @{ Length = 65494; Expected = 'WorkBranchBaseDiffersFromRemote' }
            @{ Length = 65495; Expected = 'WorkBranchBaseDiffersFromRemote' }
            @{ Length = 65496; Expected = 'WorkBranchMetadataTooLarge' }
        ) {
            # rev-parse HEAD returns 40 characters and an LF before the extra line; a line is accepted while the text
            # before it plus the line itself stays within 65536 characters.
            $world.ExtraOn = 'rev-parse HEAD'
            $world.Extra = @('m' * $Length)
            Get-BranchFailure { Invoke-WorkBranch } | Should -BeLike "$Expected*| pending work restored on fix/old; shelf $stashCommit retained"
        }
    }
}
