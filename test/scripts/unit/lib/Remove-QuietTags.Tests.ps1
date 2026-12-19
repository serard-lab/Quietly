#requires -Version 7.6
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    # The library calls the product facade by its alias; a typed stand-in lets the module-scoped double bind the same parameters.
    function global:quiet {
        param([switch]$AsObject, [string]$C, [string]$WorkingDirectory, [string]$RecordDelimiter, [object]$Data, [scriptblock]$Output, [scriptblock]$Complete, [string]$FilePath, [string[]]$ArgumentList)
        throw 'QuietStandInCalled'
    }
    $script:tagModule = Import-QuietTestLibrary -Name 'Remove-QuietTags'
    $script:layout = & $tagModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        $sourceRoot = Split-Path (Split-Path $library -Parent) -Parent
        $modules = @{}
        foreach ($name in @('Core', 'Git')) {
            $identity = "FrenchExDev2.QuietCli.$name.PoSh"
            $manifest = Resolve-QuietWorkspacePath -WorkspaceRoot $sourceRoot -RelativePath "$identity/$identity.psd1"
            $modules[$identity] = [pscustomobject]@{ Manifest = $manifest; Module = [IO.Path]::GetFullPath([IO.Path]::ChangeExtension($manifest, '.psm1')) }
        }
        [pscustomobject]@{ SourceRoot = [IO.Path]::TrimEndingDirectorySeparator($sourceRoot); Modules = $modules }
    }
    $script:core = 'FrenchExDev2.QuietCli.Core.PoSh'
    $script:git = 'FrenchExDev2.QuietCli.Git.PoSh'
    $script:listLocal = 'git for-each-ref --format=%(refname)%09%(objectname) refs/tags/'
    $script:shaA = 'a' * 40
    $script:shaB = 'b' * 40
    $script:shaC = 'c' * 64
    $script:shaD = 'd' * 40

    function Get-TagRemovalHostText([scriptblock]$Action) {
        $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $path -UseMinimalHeader
        try { $null = & $Action } finally { $null = Stop-Transcript }
        [IO.File]::ReadAllText($path) -replace '\r?\n', ''
    }

    function New-TagRemovalWorld {
        param([string]$Repository = 'FrenchExDev2/QuietCli.PoSh')
        $workspace = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $script:world = [pscustomobject]@{
            Repository = $Repository; Workspace = $workspace; Toplevel = $workspace
            RemoteUrl = "https://github.com/$Repository.git"
            Local = [Collections.Specialized.OrderedDictionary]::new(); Remote = [Collections.Specialized.OrderedDictionary]::new()
            ExtraLines = @{}; Faults = [Collections.Generic.List[object]]::new(); Sticky = [Collections.Generic.HashSet[string]]::new()
            ReportPath = $null
        }
        $script:calls = [Collections.Generic.List[string]]::new()
        $script:requests = [Collections.Generic.List[object]]::new()
        $script:snapshots = [Collections.Generic.List[object]]::new()
        $script:imports = [Collections.Generic.List[object]]::new()
        $script:loaded = @{ $core = $layout.Modules[$core].Module; $git = $layout.Modules[$git].Module }
        $script:importedPath = @{}
    }

    function Get-TagDoubleListing([Collections.Specialized.OrderedDictionary]$Set, [string]$Kind) {
        foreach ($entry in $Set.GetEnumerator()) { "$($entry.Key)`t$($entry.Value)" }
        foreach ($line in @($world.ExtraLines[$Kind])) { if ($null -ne $line) { $line } }
    }

    function Get-TagDoubleReply([string]$FilePath, [string[]]$Arguments) {
        $key = $FilePath + ' ' + ($Arguments -join ' ')
        $reply = [pscustomobject]@{ Lines = @(); Outcome = 'Success'; Source = $true; Analysis = $true; Error = $null }
        foreach ($fault in $world.Faults) {
            if ($key -clike $fault.Pattern) {
                foreach ($property in $fault.Keys) { if ($property -cne 'Pattern') { $reply.$property = $fault[$property] } }
                return $reply
            }
        }
        $repository = [regex]::Escape($world.Repository)
        if ($key -ceq 'git rev-parse --show-toplevel') { $reply.Lines = @($world.Toplevel) }
        elseif ($key -cmatch '\Agit remote get-url [A-Za-z0-9_.-]+\z') { $reply.Lines = @($world.RemoteUrl) }
        elseif ($key -ceq $listLocal) { $reply.Lines = @(Get-TagDoubleListing $world.Local 'Local') }
        elseif ($key -ceq "gh api --hostname github.com --paginate repos/$($world.Repository)/git/matching-refs/tags/ --jq .[] | [.ref, .object.sha] | @tsv") { $reply.Lines = @(Get-TagDoubleListing $world.Remote 'Remote') }
        elseif ($key -cmatch "\Agh api --hostname github\.com --method DELETE repos/$repository/git/refs/tags/(?<name>[^/\s]+)\z") {
            $ref = 'refs/tags/' + [Uri]::UnescapeDataString($Matches.name)
            if (!$world.Remote.Contains($ref)) { throw "UnknownRemoteTag: $ref" }
            if (!$world.Sticky.Contains($ref)) { $world.Remote.Remove($ref) }
        }
        elseif ($key -cmatch '\Agit update-ref -d (?<ref>refs/tags/\S+) (?<sha>[a-f0-9]+)\z') {
            if ($world.Local[$Matches.ref] -cne $Matches.sha) { throw "UnknownLocalTag: $($Matches.ref)" }
            if (!$world.Sticky.Contains($Matches.ref)) { $world.Local.Remove($Matches.ref) }
        }
        else { throw "UnexpectedTagCommand: $key" }
        $reply
    }

    function Read-TagRemovalReceipt([string]$Path) {
        [pscustomobject]@{ Text = [IO.File]::ReadAllText($Path); Bytes = [IO.File]::ReadAllBytes($Path); Json = [IO.File]::ReadAllText($Path) | ConvertFrom-Json }
    }
}

AfterAll {
    Remove-Item -LiteralPath 'Function:\quiet' -ErrorAction SilentlyContinue
}

Describe 'Invoke-QuietScriptRemoveQuietTags' {
    BeforeEach {
        New-TagRemovalWorld
        Mock quiet -ModuleName 'Remove-QuietTags' {
            $arguments = @($ArgumentList)
            $script:calls.Add($FilePath + ' ' + ($arguments -join ' '))
            $script:requests.Add([pscustomobject]@{ AsObject = [bool]$AsObject; C = $C; WorkingDirectory = $WorkingDirectory; RecordDelimiter = $RecordDelimiter; FilePath = $FilePath })
            $script:snapshots.Add($(if ($world.ReportPath -and [IO.File]::Exists($world.ReportPath)) { $text = [IO.File]::ReadAllText($world.ReportPath); if ($text.StartsWith('{')) { $text | ConvertFrom-Json } else { $text } }))
            $runtime = [pscustomobject]@{ Data = $Data }
            $reply = Get-TagDoubleReply $FilePath $arguments
            & $Output ([pscustomobject]@{ Stream = 'stderr'; Text = 'refs/tags/diagnostic' }) $runtime
            foreach ($line in $reply.Lines) { & $Output ([pscustomobject]@{ Stream = 'stdout'; Text = $line }) $runtime }
            $errors = if ($null -ne $reply.Error) { @($reply.Error) } else { @() }
            [pscustomobject]@{ Outcome = $reply.Outcome; Completeness = [pscustomobject]@{ Source = $reply.Source; Analysis = $reply.Analysis }; Error = $errors; Data = (& $Complete $runtime) }
        }
        Mock Get-Module -ModuleName 'Remove-QuietTags' {
            $path = $script:loaded["$Name"]
            if ($path) { [pscustomobject]@{ Name = "$Name"; Path = $path } }
        }
        Mock Import-Module -ModuleName 'Remove-QuietTags' {
            $identity = [IO.Path]::GetFileNameWithoutExtension("$Name")
            $script:imports.Add([pscustomobject]@{ Name = "$Name"; Identity = $identity; Scope = $Scope })
            $script:loaded[$identity] = if ($script:importedPath.ContainsKey($identity)) { $script:importedPath[$identity] } else { $layout.Modules[$identity].Module }
        }
    }

    Context 'preview and parameters' {
        It 'previews the deletion without any native request' {
            $text = Get-TagRemovalHostText { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -WhatIf }
            $text | Should -Match ([regex]::Escape('Delete all local and GitHub tag references'))
            $text | Should -Match ([regex]::Escape($world.Workspace))
            $calls.Count | Should -Be 0
            $imports.Count | Should -Be 0
        }

        It 'previews the inspection with its own operation' {
            $text = Get-TagRemovalHostText { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly -WhatIf }
            $text | Should -Match ([regex]::Escape('Inspect all local and GitHub tag references'))
            $text | Should -Not -Match 'Delete all'
            $calls.Count | Should -Be 0
        }

        It 'rejects a malformed <Parameter> before any request' -ForEach @(
            @{ Parameter = 'Repository'; Value = 'owner' }
            @{ Parameter = 'Repository'; Value = 'owner/repo/extra' }
            @{ Parameter = 'Remote'; Value = 'two words' }
        ) {
            $arguments = @{ WorkspaceRoot = $world.Workspace; $Parameter = $Value }
            { Invoke-QuietScriptRemoveQuietTags @arguments -PlanOnly } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptRemoveQuietTags'
            $calls.Count | Should -Be 0
        }

        It 'defaults to the source checkout, the public repository and origin' {
            $world.Toplevel = $layout.SourceRoot
            $plan = Invoke-QuietScriptRemoveQuietTags -PlanOnly
            $plan.Repository | Should -BeExactly 'FrenchExDev2/QuietCli.PoSh'
            $requests[0].WorkingDirectory | Should -BeExactly $layout.SourceRoot
            $calls[1] | Should -BeExactly 'git remote get-url origin'
        }
    }

    Context 'product module loading' {
        It 'reuses both product modules already loaded from this checkout' {
            $null = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly
            $imports.Count | Should -Be 0
        }

        It 'imports Core globally and Git locally when they are absent' {
            $loaded.Clear()
            $null = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly
            $imports.Count | Should -Be 2
            $imports[0].Name | Should -BeExactly $layout.Modules[$core].Manifest
            $imports[0].Scope | Should -BeExactly 'Global'
            $imports[1].Name | Should -BeExactly $layout.Modules[$git].Manifest
            $imports[1].Scope | Should -BeExactly 'Local'
        }

        It 'reloads a module loaded from a path differing only by case' {
            $loaded[$git] = $layout.Modules[$git].Module.ToUpperInvariant()
            $null = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly
            $imports.Count | Should -Be 1
            $imports[0].Identity | Should -BeExactly $git
        }

        It 'refuses an import that resolves to a path differing only by case' {
            $loaded.Remove($git)
            $importedPath[$git] = $layout.Modules[$git].Module.ToUpperInvariant()
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw 'TagRemovalModulePathMismatch'
            $calls.Count | Should -Be 0
        }

        It 'stops at a failed step instead of going on to the next one' {
            {
                Use-QuietTestNonTerminatingError -Module $tagModule -Command 'Resolve-QuietWorkspacePath' -Action { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly }
            } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
            $imports.Count | Should -Be 0
            $calls.Count | Should -Be 0
        }

        It 'refuses a <Identity> import that resolves elsewhere' -ForEach @(@{ Identity = 'FrenchExDev2.QuietCli.Core.PoSh' }, @{ Identity = 'FrenchExDev2.QuietCli.Git.PoSh' }) {
            $loaded.Remove($Identity)
            $importedPath[$Identity] = [IO.Path]::Combine($TestDrive, 'other', "$Identity.psm1")
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw 'TagRemovalModulePathMismatch'
            $calls.Count | Should -Be 0
        }
    }

    Context 'checkout and remote identity' {
        It 'issues every metadata request through the bounded tag-removal facade' {
            $null = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly
            $requests.Count | Should -Be 4
            foreach ($request in $requests) {
                $request.AsObject | Should -BeTrue
                $request.C | Should -BeExactly 'tag-removal'
                $request.WorkingDirectory | Should -BeExactly $world.Workspace
                $request.RecordDelimiter | Should -BeExactly "`n"
            }
        }

        It 'trims a trailing separator and accepts a toplevel differing by case' {
            $world.Toplevel = $world.Workspace.ToUpperInvariant()
            $plan = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot ($world.Workspace + [IO.Path]::DirectorySeparatorChar) -PlanOnly
            $plan.PlanOnly | Should -BeTrue
            $requests[0].WorkingDirectory | Should -BeExactly $world.Workspace
        }

        It 'resolves a relative checkout against the current location' {
            Push-Location -LiteralPath $TestDrive
            try { $null = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot ([IO.Path]::GetFileName($world.Workspace)) -PlanOnly }
            finally { Pop-Location }
            $requests[0].WorkingDirectory | Should -BeExactly $world.Workspace
        }

        It 'refuses another checkout' {
            $world.Toplevel = [IO.Path]::Combine($TestDrive, 'elsewhere')
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw 'TagRemovalCheckoutMismatch'
            $calls.Count | Should -Be 1
        }

        It 'accepts the remote URL <Url>' -ForEach @(
            @{ Url = 'https://github.com/FrenchExDev2/QuietCli.PoSh.git' }
            @{ Url = 'https://github.com/FrenchExDev2/QuietCli.PoSh' }
            @{ Url = 'https://github.com/FrenchExDev2/QuietCli.PoSh/' }
            @{ Url = 'git@github.com:FrenchExDev2/QuietCli.PoSh.git' }
            @{ Url = 'ssh://git@github.com/FrenchExDev2/QuietCli.PoSh.git/' }
        ) {
            $world.RemoteUrl = $Url
            (Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly).PlanOnly | Should -BeTrue
        }

        It 'refuses the remote URL <Url>' -ForEach @(
            @{ Url = 'https://github.com/FrenchExDev2/Other.git' }
            @{ Url = 'https://github.com/frenchexdev2/quietcli.posh.git' }
            @{ Url = 'https://gitlab.com/FrenchExDev2/QuietCli.PoSh.git' }
            @{ Url = 'http://github.com/FrenchExDev2/QuietCli.PoSh.git' }
            @{ Url = 'https://github.com/FrenchExDev2/QuietCli.PoSh.git/extra' }
            @{ Url = 'xhttps://github.com/FrenchExDev2/QuietCli.PoSh.git' }
        ) {
            $world.RemoteUrl = $Url
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw 'TagRemovalRemoteMismatch'
            $calls.Count | Should -Be 2
        }

        It 'verifies the selected remote and repository' {
            New-TagRemovalWorld -Repository 'owner/fork.repo'
            $world.RemoteUrl = 'git@github.com:owner/fork.repo'
            $plan = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -Repository 'owner/fork.repo' -Remote 'upstream' -PlanOnly
            $plan.Repository | Should -BeExactly 'owner/fork.repo'
            $calls[1] | Should -BeExactly 'git remote get-url upstream'
        }
    }

    Context 'metadata requests' {
        It 'plans local and GitHub tags without deleting or writing a receipt' {
            $world.Local['refs/tags/v1'] = $shaA
            $world.Local['refs/tags/Core/v2'] = $shaC
            $world.Remote['refs/tags/v1'] = $shaB
            $before = @([IO.Directory]::GetFiles([IO.Path]::GetTempPath(), 'quietcli-tag-removal-*.json'))
            $plan = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly
            @([IO.Directory]::GetFiles([IO.Path]::GetTempPath(), 'quietcli-tag-removal-*.json')).Count | Should -Be $before.Count
            $plan.Repository | Should -BeExactly 'FrenchExDev2/QuietCli.PoSh'
            $plan.PlanOnly | Should -Be $true
            @($plan.Local.Ref) | Should -BeExactly @('refs/tags/v1', 'refs/tags/Core/v2')
            @($plan.Local.ObjectId) | Should -BeExactly @($shaA, $shaC)
            @($plan.GitHub.Ref) | Should -BeExactly @('refs/tags/v1')
            $plan.GitHub[0].ObjectId | Should -BeExactly $shaB
            $calls | Should -BeExactly @(
                'git rev-parse --show-toplevel'
                'git remote get-url origin'
                $listLocal
                'gh api --hostname github.com --paginate repos/FrenchExDev2/QuietCli.PoSh/git/matching-refs/tags/ --jq .[] | [.ref, .object.sha] | @tsv'
            )
        }

        It 'returns empty tag sets as arrays' {
            $plan = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly
            , $plan.Local | Should -BeOfType [object[]]
            $plan.Local.Count | Should -Be 0
            $plan.GitHub.Count | Should -Be 0
        }

        It 'ignores blank metadata lines' {
            $world.ExtraLines['Local'] = @('', "refs/tags/v9`t$shaD", '')
            @((Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly).Local.Ref) | Should -BeExactly @('refs/tags/v9')
        }

        It 'rejects <Case> metadata' -ForEach @(
            @{ Case = 'a non-tag reference'; Line = "refs/heads/main`t$('a' * 40)" }
            @{ Case = 'a short object id'; Line = "refs/tags/v1`t$('a' * 39)" }
            @{ Case = 'a 41-character object id'; Line = "refs/tags/v1`t$('a' * 41)" }
            @{ Case = 'an upper-case object id'; Line = "refs/tags/v1`t$('A' * 40)" }
            @{ Case = 'a space separator'; Line = "refs/tags/v1 $('a' * 40)" }
            @{ Case = 'a reference with a space'; Line = "refs/tags/v 1`t$('a' * 40)" }
            @{ Case = 'trailing text'; Line = "refs/tags/v1`t$('a' * 40) x" }
            @{ Case = 'leading text'; Line = "xrefs/tags/v1`t$('a' * 40)" }
            @{ Case = 'an empty tag name'; Line = "refs/tags/`t$('a' * 40)" }
            @{ Case = 'an upper-case prefix'; Line = "REFS/TAGS/v1`t$('a' * 40)" }
        ) {
            $world.ExtraLines['Remote'] = @($Line)
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw 'TagReferenceMetadataInvalid'
        }

        It 'rejects a duplicated reference but accepts references differing by case' {
            $world.ExtraLines['Local'] = @("refs/tags/v1`t$shaA", "refs/tags/V1`t$shaB")
            @((Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly).Local.Ref) | Should -BeExactly @('refs/tags/v1', 'refs/tags/V1')
            $world.ExtraLines['Local'] = @("refs/tags/v1`t$shaA", "refs/tags/v1`t$shaB")
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw 'TagReferenceMetadataInvalid'
        }

        It 'fails a request reporting <Case>' -ForEach @(
            @{ Case = 'a failed outcome'; Fault = @{ Outcome = 'Failed' } }
            @{ Case = 'an incomplete source'; Fault = @{ Source = $false } }
            @{ Case = 'an incomplete analysis'; Fault = @{ Analysis = $false } }
            @{ Case = 'an error'; Fault = @{ Error = 'boom' } }
        ) {
            $fault = $Fault.Clone(); $fault.Pattern = 'git remote *'
            $world.Faults.Add($fault)
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw -ExpectedMessage 'TagCommandFailed: git remote'
        }

        It 'names the GitHub request that failed' {
            $world.Faults.Add(@{ Pattern = 'gh *'; Outcome = 'Failed' })
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw -ExpectedMessage 'TagCommandFailed: gh api'
        }

        It 'keeps standard output only and accepts exactly 2 MiB of it' {
            $world.RemoteUrl = 'x' * 2097152
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw 'TagRemovalRemoteMismatch'
        }

        It 'refuses metadata larger than 2 MiB' {
            $world.RemoteUrl = 'x' * 2097153
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw 'TagMetadataTooLarge'
        }

        It 'refuses metadata whose accumulated lines exceed 2 MiB' {
            $world.ExtraLines['Local'] = @(('refs/tags/' + 'x' * 1048576 + "`t" + $shaA), ('refs/tags/' + 'y' * 1048576 + "`t" + $shaB))
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -PlanOnly } | Should -Throw 'TagMetadataTooLarge'
        }
    }

    Context 'deletion' {
        BeforeEach {
            $world.Remote['refs/tags/FrenchExDev2.QuietCli.Core.PoSh/v1.0.0'] = $shaA
            $world.Remote['refs/tags/v2+build'] = $shaB
            $world.Local['refs/tags/FrenchExDev2.QuietCli.Core.PoSh/v1.0.0'] = $shaA
            $world.Local['refs/tags/local-only'] = $shaC
            $world.ReportPath = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.json')
        }

        It 'deletes GitHub tags, then local tags, and verifies nothing remains' {
            $result = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -ReportPath $world.ReportPath -Confirm:$false
            $calls[4..7] | Should -BeExactly @(
                'gh api --hostname github.com --method DELETE repos/FrenchExDev2/QuietCli.PoSh/git/refs/tags/FrenchExDev2.QuietCli.Core.PoSh%2Fv1.0.0'
                'gh api --hostname github.com --method DELETE repos/FrenchExDev2/QuietCli.PoSh/git/refs/tags/v2%2Bbuild'
                "git update-ref -d refs/tags/FrenchExDev2.QuietCli.Core.PoSh/v1.0.0 $shaA"
                "git update-ref -d refs/tags/local-only $shaC"
            )
            $calls.Count | Should -Be 10
            $calls[8] | Should -BeExactly $listLocal
            $calls[9] | Should -BeLike 'gh api --hostname github.com --paginate *'
            $result.Repository | Should -BeExactly 'FrenchExDev2/QuietCli.PoSh'
            $result.State | Should -BeExactly 'Success'
            $result.DeletedLocal | Should -Be 2
            $result.DeletedGitHub | Should -Be 2
            $result.RemainingLocal | Should -Be 0
            $result.RemainingGitHub | Should -Be 0
            $result.ReportPath | Should -BeExactly $world.ReportPath
            $world.Local.Count | Should -Be 0
            $world.Remote.Count | Should -Be 0
        }

        It 'writes a final UTF-8 LF receipt with the original identities' {
            $null = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -ReportPath $world.ReportPath -Confirm:$false
            $receipt = Read-TagRemovalReceipt $world.ReportPath
            $receipt.Bytes[0] | Should -Be ([byte][char]'{')
            $receipt.Text | Should -Not -Match "`r"
            $receipt.Text | Should -Match '\}\n\z'
            $receipt.Text | Should -Not -Match '\n\n\z'
            $receipt.Text | Should -Match '\A\{\n  "'
            ($receipt.Text -split "`n").Count | Should -BeGreaterThan 20
            $receipt.Text | Should -Match '"StartedUtc": "\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00"'
            $receipt.Json.Repository | Should -BeExactly 'FrenchExDev2/QuietCli.PoSh'
            $receipt.Json.Workspace | Should -BeExactly $world.Workspace
            $receipt.Json.State | Should -BeExactly 'Success'
            $receipt.Json.Error | Should -BeNullOrEmpty
            @($receipt.Json.GitHub.Ref) | Should -BeExactly @('refs/tags/FrenchExDev2.QuietCli.Core.PoSh/v1.0.0', 'refs/tags/v2+build')
            @($receipt.Json.Local.ObjectId) | Should -BeExactly @($shaA, $shaC)
            @($receipt.Json.DeletedGitHub) | Should -BeExactly @('refs/tags/FrenchExDev2.QuietCli.Core.PoSh/v1.0.0', 'refs/tags/v2+build')
            @($receipt.Json.DeletedLocal) | Should -BeExactly @('refs/tags/FrenchExDev2.QuietCli.Core.PoSh/v1.0.0', 'refs/tags/local-only')
        }

        It 'saves the receipt before the first deletion and after each one' {
            $null = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -ReportPath $world.ReportPath -Confirm:$false
            $snapshots[3] | Should -BeNullOrEmpty
            $snapshots[4].State | Should -BeExactly 'Running'
            $snapshots[4].Error | Should -BeNullOrEmpty
            @($snapshots[4].DeletedGitHub).Count | Should -Be 0
            @($snapshots[5].DeletedGitHub) | Should -BeExactly @('refs/tags/FrenchExDev2.QuietCli.Core.PoSh/v1.0.0')
            @($snapshots[6].DeletedGitHub).Count | Should -Be 2
            @($snapshots[6].DeletedLocal).Count | Should -Be 0
            @($snapshots[7].DeletedLocal) | Should -BeExactly @('refs/tags/FrenchExDev2.QuietCli.Core.PoSh/v1.0.0')
            @($snapshots[8].DeletedLocal).Count | Should -Be 2
            $snapshots[9].State | Should -BeExactly 'Running'
        }

        It 'records the failure and the completed progress when a deletion fails' {
            $world.Faults.Add(@{ Pattern = 'gh api * DELETE */v2%2Bbuild'; Outcome = 'Failed' })
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -ReportPath $world.ReportPath -Confirm:$false } | Should -Throw -ExpectedMessage 'TagCommandFailed: gh api'
            $receipt = (Read-TagRemovalReceipt $world.ReportPath).Json
            $receipt.State | Should -BeExactly 'Failed'
            $receipt.Error | Should -BeExactly 'TagCommandFailed: gh api'
            @($receipt.DeletedGitHub) | Should -BeExactly @('refs/tags/FrenchExDev2.QuietCli.Core.PoSh/v1.0.0')
            @($receipt.DeletedLocal).Count | Should -Be 0
            $calls | Should -Not -Contain "git update-ref -d refs/tags/local-only $shaC"
        }

        It 'fails when <Side> references remain after deletion' -ForEach @(
            @{ Side = 'local'; Ref = 'refs/tags/local-only' }
            @{ Side = 'GitHub'; Ref = 'refs/tags/v2+build' }
        ) {
            $null = $world.Sticky.Add($Ref)
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -ReportPath $world.ReportPath -Confirm:$false } | Should -Throw 'TagRemovalReferencesRemain'
            $receipt = (Read-TagRemovalReceipt $world.ReportPath).Json
            $receipt.State | Should -BeExactly 'Failed'
            $receipt.Error | Should -BeExactly 'TagRemovalReferencesRemain'
        }

        It 'succeeds with nothing to delete' {
            $world.Local.Clear(); $world.Remote.Clear()
            $result = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -ReportPath $world.ReportPath -Confirm:$false
            $result.State | Should -BeExactly 'Success'
            $result.DeletedLocal | Should -Be 0
            $result.DeletedGitHub | Should -Be 0
            $calls.Count | Should -Be 6
        }

        It 'refuses to overwrite an existing receipt' {
            [IO.File]::WriteAllText($world.ReportPath, 'previous')
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -ReportPath $world.ReportPath -Confirm:$false } | Should -Throw 'TagRemovalReceiptAlreadyExists'
            [IO.File]::ReadAllText($world.ReportPath) | Should -BeExactly 'previous'
            $calls.Count | Should -Be 4
        }

        It 'refuses a receipt whose parent directory is missing' {
            $missing = [IO.Path]::Combine($TestDrive, 'missing', 'receipt.json')
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -ReportPath $missing -Confirm:$false } | Should -Throw 'TagRemovalReceiptParentMissing'
            $calls.Count | Should -Be 4
        }

        It 'refuses a receipt whose parent is a file' {
            $file = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
            [IO.File]::WriteAllText($file, '')
            { Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -ReportPath ([IO.Path]::Combine($file, 'receipt.json')) -Confirm:$false } | Should -Throw 'TagRemovalReceiptParentMissing'
        }

        It 'resolves a relative receipt path against the current location' {
            $name = [IO.Path]::GetFileName($world.ReportPath)
            Push-Location -LiteralPath $TestDrive
            try { $result = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -ReportPath $name -Confirm:$false }
            finally { Pop-Location }
            $result.ReportPath | Should -BeExactly $world.ReportPath
            [IO.File]::Exists($world.ReportPath) | Should -BeTrue
        }

        It 'writes a unique receipt in the temporary directory by default' {
            $result = Invoke-QuietScriptRemoveQuietTags -WorkspaceRoot $world.Workspace -Confirm:$false
            try {
                [IO.Path]::GetDirectoryName($result.ReportPath) | Should -BeExactly ([IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath())))
                [IO.Path]::GetFileName($result.ReportPath) | Should -Match '\Aquietcli-tag-removal-[a-f0-9]{32}\.json\z'
                (Read-TagRemovalReceipt $result.ReportPath).Json.State | Should -BeExactly 'Success'
            }
            finally { [IO.File]::Delete($result.ReportPath) }
        }
    }
}
