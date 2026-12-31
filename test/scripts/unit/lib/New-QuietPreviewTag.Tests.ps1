#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    # The library calls the product facade by its alias; a typed stand-in lets the module-scoped double bind the same parameters.
    function global:quiet {
        param([switch]$AsObject, [string]$C, [string]$WorkingDirectory, [string]$RecordDelimiter, [object]$Data, [scriptblock]$OnOutput, [scriptblock]$OnComplete, [string]$FilePath, [string[]]$ArgumentList)
        throw 'QuietStandInCalled'
    }
    $script:tagModule = Import-QuietTestLibrary -Name 'New-QuietPreviewTag'
    $script:layout = & $tagModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        foreach ($dependency in @('PreviewTag', 'ReleaseTags', 'ModulePackage', 'GalleryRelease')) {
            Import-Module ([IO.Path]::Combine($library, "$dependency.psm1")) -DisableNameChecking -ErrorAction Stop
        }
        $sourceRoot = Split-Path (Split-Path $library -Parent) -Parent
        $modules = @{}
        foreach ($component in @('Core', 'Git')) {
            $name = if ($component -ceq 'Core') { 'Quietly' } else { "Quietly.$component" }
            $modules[$name] = [pscustomobject]@{
                Module = [IO.Path]::Combine((Resolve-QuietWorkspacePath -WorkspaceRoot $sourceRoot -RelativePath $name), ($name + '.psm1'))
                Manifest = Resolve-QuietWorkspacePath -WorkspaceRoot $sourceRoot -RelativePath "$name/$name.psd1"
            }
        }
        [pscustomobject]@{ SourceRoot = $sourceRoot; Modules = $modules; Library = $library }
    }
    $script:core = 'Quietly'
    $script:git = 'Quietly.Git'
    $script:revision = 'a' * 40
    $script:instant = [DateTimeOffset]::new(2026, 12, 12, 10, 20, 30, [TimeSpan]::FromHours(2)).AddTicks(1234567)

    function New-TagWorkspace {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        foreach ($entry in @(@('Core', $core, '1.2.3'), @('Git', $git, '2.0.0'))) {
            $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'src', $entry[0], 'src', $entry[1], "$($entry[1]).psd1")) -Text "@{ ModuleVersion = '$($entry[2])' }`n"
        }
        $root
    }

    function Invoke-PreviewTag {
        param([hashtable]$Parameters = @{})
        $arguments = @{ WorkspaceRoot = $workspace; Timestamp = $instant; Confirm = $false }
        foreach ($key in $Parameters.Keys) { $arguments[$key] = $Parameters[$key] }
        if ($arguments.ContainsKey('Version') -or $arguments.ContainsKey('PushTag')) { $arguments.Remove('Timestamp') }
        Invoke-QuietScriptNewQuietPreviewTag @arguments
    }

    function Get-PreviewTagHostText([scriptblock]$Action) {
        $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $path -UseMinimalHeader
        try { $null = & $Action } finally { $null = Stop-Transcript }
        [IO.File]::ReadAllText($path) -replace '\r?\n', ''
    }
}

AfterAll {
    Remove-Item -LiteralPath 'Function:\quiet' -ErrorAction SilentlyContinue
}

Describe 'Invoke-QuietScriptNewQuietPreviewTag' {
    BeforeEach {
        $script:workspace = New-TagWorkspace
        $script:world = @{ Toplevel = $workspace; Revision = $revision; Dirty = $false; Existing = $false; Outcome = 'Success'; ExitCode = 0; Source = $true; Analysis = $true; Error = @(); FailOn = $null; Diff = @() }
        $script:gitCalls = [Collections.Generic.List[object]]::new()
        Mock quiet -ModuleName 'ReleaseGit' {
            $arguments = @($ArgumentList)
            $script:gitCalls.Add([pscustomobject]@{ Arguments = $arguments; C = $C; WorkingDirectory = $WorkingDirectory; RecordDelimiter = $RecordDelimiter; AsObject = [bool]$AsObject; FilePath = $FilePath })
            $key = $arguments -join ' '
            $lines = switch -Regex ($key) {
                '\Arev-parse --show-toplevel\z' { @($world.Toplevel) }
                '\Arev-parse --verify HEAD\^\{commit\}\z' { @($world.Revision) }
                '\Astatus --porcelain=v1 --untracked-files=normal\z' { if ($world.Dirty) { @(' M file.txt') } else { @() } }
                '\Atag --list ' { if ($world.Existing) { @($arguments[2]) } else { @() } }
                '\A-c tag\.gpgSign=false tag --annotate ' { @() }
                '\Adiff --name-only HEAD\z' { @($world.Diff) }
                '\Aadd -- ' { @() }
                default { throw "UnexpectedGit: $key" }
            }
            $runtime = [pscustomobject]@{ Data = $Data }
            & $OnOutput ([pscustomobject]@{ Stream = 'stderr'; Text = 'diagnostic' }) $runtime
            foreach ($line in $lines) { & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = $line }) $runtime }
            $failing = $world.FailOn -and $key -like $world.FailOn
            [pscustomobject]@{
                Outcome = $(if ($failing) { $world.Outcome } else { 'Success' })
                Execution = [pscustomobject]@{ Native = [pscustomobject]@{ ExitCode = $(if ($failing) { $world.ExitCode } else { 0 }) } }
                Completeness = [pscustomobject]@{ Source = (!$failing -or $world.Source); Analysis = (!$failing -or $world.Analysis) }
                Error = $(if ($failing) { , @($world.Error) } else { , @() }); Data = (& $OnComplete $runtime)
            }
        }
        $script:loaded = @{ $core = @([pscustomobject]@{ Path = $layout.Modules[$core].Module }); $git = @([pscustomobject]@{ Path = $layout.Modules[$git].Module }) }
        $script:importedPath = @{}
        $script:imports = [Collections.Generic.List[object]]::new()
        Mock Get-Module -ModuleName 'New-QuietPreviewTag' { $script:loaded["$Name"] }
        $script:importNames = [Collections.Generic.List[string]]::new()
        Mock Import-Module -ModuleName 'New-QuietPreviewTag' {
            $identity = [IO.Path]::GetFileNameWithoutExtension("$Name")
            $script:importNames.Add("$Name")
            if ($layout.Modules.ContainsKey($identity)) {
                # A script block bound to the module runs in a child of the module's current scope: the calling function's preferences.
                $preferences = & $script:tagModule { [pscustomobject]@{ WhatIf = $WhatIfPreference; Confirm = $ConfirmPreference } }
                $script:imports.Add([pscustomobject]@{ Identity = $identity; Name = "$Name"; Scope = $Scope; WhatIf = $preferences.WhatIf; Confirm = $preferences.Confirm })
                $path = if ($script:importedPath.ContainsKey($identity)) { $script:importedPath[$identity] } else { $layout.Modules[$identity].Module }
                $script:loaded[$identity] = @([pscustomobject]@{ Path = $path })
            }
        }
        $script:pushed = $null
        $script:released = $null
        $script:flowAction = $null
        $script:flowResult = $null
        Mock Push-QuietReleaseTags -ModuleName 'New-QuietPreviewTag' {
            $script:pushed = $PesterBoundParameters.Clone()
            if ($script:flowAction) { $script:flowResult = & $script:flowAction $script:pushed }
            'pushed'
        }
        Mock Invoke-QuietModuleRelease -ModuleName 'New-QuietPreviewTag' {
            $script:released = $PesterBoundParameters.Clone()
            if ($script:flowAction) { $script:flowResult = & $script:flowAction $script:released }
            'released'
        }
        Mock Get-QuietModulePackageIdentity -ModuleName 'New-QuietPreviewTag' { $script:identityPath = $Path; [pscustomobject]@{ Name = 'Public.Name'; Version = '2.0.0-preview3' } }
        Mock Resolve-QuietGalleryReleaseTag -ModuleName 'New-QuietPreviewTag' { $script:planRequest = @{ Root = $WorkspaceRoot; Tag = $Tag }; [pscustomobject]@{ Tag = $Tag; Module = 'Public.Name' } }
    }

    Context 'module selection and product modules' {
        It 'requires exactly one module other than All' -ForEach @(@{ Module = @('Core', 'Git') }, @{ Module = @('All') }, @{ Module = @('all') }, @{ Module = @() }) {
            { Invoke-PreviewTag @{ Module = $Module } } | Should -Throw -ExpectedMessage 'PreviewTagRequiresOneModule: pass a single -Module; release several modules with Invoke-QuietRelease.ps1.'
            $imports.Count | Should -Be 0
            $gitCalls.Count | Should -Be 0
        }

        It 'reimports Core globally and imports a missing Git locally' {
            $loaded.Remove($git)
            $null = Invoke-PreviewTag
            $imports.Count | Should -Be 2
            $imports[0].Name | Should -BeExactly $layout.Modules[$core].Manifest
            $imports[0].Scope | Should -BeExactly 'Global'
            $imports[1].Name | Should -BeExactly $layout.Modules[$git].Manifest
            $imports[1].Scope | Should -BeNullOrEmpty
        }

        It 'keeps an already loaded Git and accepts a path differing only by case' {
            $loaded[$git] = @([pscustomobject]@{ Path = $layout.Modules[$git].Module.ToUpperInvariant() })
            $null = Invoke-PreviewTag
            $imports.Count | Should -Be 1
        }

        It 'refuses a <Identity> loaded from another checkout' -ForEach @(@{ Identity = 'Quietly' }, @{ Identity = 'Quietly.Git' }) {
            $loaded[$Identity] = @($loaded[$Identity][0], [pscustomobject]@{ Path = [IO.Path]::Combine($TestDrive, 'other', "$Identity.psm1") })
            { Invoke-PreviewTag } | Should -Throw -ExpectedMessage "PreviewTagUnexpectedModulePath: $Identity; start a fresh PowerShell session."
        }

        It 'refuses an import of <Identity> that resolves elsewhere' -ForEach @(@{ Identity = 'Quietly' }, @{ Identity = 'Quietly.Git' }) {
            $loaded.Remove($Identity)
            $importedPath[$Identity] = [IO.Path]::Combine($TestDrive, 'other', "$Identity.psm1")
            { Invoke-PreviewTag } | Should -Throw -ExpectedMessage "PreviewTagUnexpectedModulePath: $Identity"
        }

        It 'registers the modules outside preview and confirmation, then restores both' {
            $null = Invoke-QuietScriptNewQuietPreviewTag -WorkspaceRoot $workspace -PushTag 'a/v1' -WhatIf
            $imports[0].WhatIf | Should -BeExactly $false
            [string]$imports[0].Confirm | Should -BeExactly 'None'
            $pushed.WhatIf | Should -BeExactly $true
        }

        It 'loads the <Helper> helper for <Mode>' -ForEach @(
            @{ Mode = 'a timestamp tag'; Parameters = @{}; Helper = 'PreviewTag.psm1' }
            @{ Mode = 'a tag push'; Parameters = @{ PushTag = @('a/v1') }; Helper = 'ReleaseTags.psm1' }
            @{ Mode = 'a module release'; Parameters = @{ Version = '1.3.0' }; Helper = 'ReleaseTags.psm1' }
            @{ Mode = 'a release tag'; Parameters = @{ Release = $true }; Helper = 'ModulePackage.psm1' }
            @{ Mode = 'a release tag'; Parameters = @{ Release = $true }; Helper = 'GalleryRelease.psm1' }
        ) {
            $null = Invoke-PreviewTag $Parameters
            $importNames | Should -Contain ([IO.Path]::Combine($layout.Library, $Helper))
        }
    }

    Context 'local preview tag' {
        It 'creates an annotated timestamp tag on the clean HEAD' {
            $result = Invoke-PreviewTag
            $tag = 'v1.2.3-preview20261212T0820301234567Z'
            $result.Tag | Should -BeExactly $tag
            $result.Version | Should -BeExactly '1.2.3'
            $result.TimestampUtc | Should -Be $instant.ToUniversalTime()
            $result.TimestampUtc.Offset | Should -Be ([TimeSpan]::Zero)
            $result.Revision | Should -BeExactly $revision
            $result.WorkspaceRoot | Should -BeExactly $workspace
            $result.ManifestPath | Should -BeExactly ([IO.Path]::Combine($workspace, 'src', 'Core', 'src', $core, "$core.psd1"))
            $result.Clean | Should -Be $true
            $result.Created | Should -Be $true
            $gitCalls[-1].Arguments | Should -BeExactly @('-c', 'tag.gpgSign=false', 'tag', '--annotate', '--message', 'Quietly 1.2.3 preview (2026-12-12T08:20:30.1234567+00:00)', '--', $tag, $revision)
            $gitCalls[3].Arguments | Should -BeExactly @('tag', '--list', $tag)
        }

        It 'runs every Git request through the bounded preview-tag facade' {
            $null = Invoke-PreviewTag
            foreach ($call in $gitCalls) {
                $call.C | Should -BeExactly 'preview-tag'
                $call.WorkingDirectory | Should -BeExactly $workspace
                $call.RecordDelimiter | Should -BeExactly 'LF'
                $call.AsObject | Should -BeTrue
                $call.FilePath | Should -BeExactly 'git'
            }
        }

        It 'previews a dirty checkout without tagging' {
            $world.Dirty = $true
            $text = Get-PreviewTagHostText { $script:previewResult = Invoke-QuietScriptNewQuietPreviewTag -WorkspaceRoot $workspace -Timestamp $instant -WhatIf }
            $text | Should -Match ([regex]::Escape("Create annotated tag v1.2.3-preview20261212T0820301234567Z"))
            $text | Should -Match ([regex]::Escape("$workspace @ $revision"))
            $previewResult.Created | Should -Be $false
            $previewResult.Clean | Should -Be $false
            @($gitCalls | Where-Object { $_.Arguments[0] -ceq '-c' }).Count | Should -Be 0
        }

        It 'refuses to tag a dirty checkout' {
            $world.Dirty = $true
            { Invoke-PreviewTag } | Should -Throw -ExpectedMessage 'PreviewTagDirtyCheckout: commit changes before tagging HEAD.'
            @($gitCalls | Where-Object { $_.Arguments[0] -ceq '-c' }).Count | Should -Be 0
        }

        It 'refuses an existing tag even in preview' {
            $world.Existing = $true
            { Invoke-QuietScriptNewQuietPreviewTag -WorkspaceRoot $workspace -Timestamp $instant -WhatIf } | Should -Throw -ExpectedMessage 'PreviewTagAlreadyExists: v1.2.3-preview20261212T0820301234567Z'
        }

        It 'refuses the revision <Revision>' -ForEach @(@{ Revision = 'A' * 40 }, @{ Revision = 'a' * 39 }, @{ Revision = 'a' * 41 }, @{ Revision = 'g' * 40 }, @{ Revision = 'a' * 63 }) {
            $world.Revision = $Revision
            { Invoke-PreviewTag } | Should -Throw -ExpectedMessage 'PreviewTagInvalidRevision'
        }

        It 'accepts a SHA-256 revision' {
            $world.Revision = 'b' * 64
            (Invoke-PreviewTag).Revision | Should -BeExactly ('b' * 64)
        }

        It 'requires release mode for a companion module' {
            { Invoke-PreviewTag @{ Module = @('Git') } } | Should -Throw -ExpectedMessage 'CompanionTagRequiresReleaseMode'
        }

        It 'requires the canonical Core spelling outside release mode' {
            { Invoke-PreviewTag @{ Module = @('core') } } | Should -Throw -ExpectedMessage 'CompanionTagRequiresReleaseMode'
        }

        It 'stops if it cannot resolve the script root' {
            { Use-QuietTestNonTerminatingError -Module $tagModule -Command Split-Path -Action { Invoke-PreviewTag } } |
                Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
            $gitCalls.Count | Should -Be 0
        }

        It 'requires the checkout to be its repository root' {
            $world.Toplevel = [IO.Path]::Combine($workspace, 'nested')
            { Invoke-PreviewTag } | Should -Throw -ExpectedMessage 'PreviewTagWorkspaceMustBeRepositoryRoot'
        }

        It 'compares the Windows root without case and trims a trailing separator' {
            $world.Toplevel = $workspace.ToUpperInvariant() + [IO.Path]::DirectorySeparatorChar
            Invoke-QuietTestAsPlatform -Module $tagModule -Platform Windows -ScriptBlock {
                (Invoke-PreviewTag @{ WorkspaceRoot = $workspace + [IO.Path]::DirectorySeparatorChar }).WorkspaceRoot | Should -BeExactly $workspace
            }
        }

        It 'compares the root ordinally on a Unix host' {
            $world.Toplevel = $workspace.ToUpperInvariant()
            Invoke-QuietTestAsPlatform -Module $tagModule -Platform Linux -ScriptBlock {
                { Invoke-PreviewTag } | Should -Throw -ExpectedMessage 'PreviewTagWorkspaceMustBeRepositoryRoot'
            }
        }

        It 'resolves a relative checkout against the current location' {
            Push-Location -LiteralPath $TestDrive
            try { $result = Invoke-PreviewTag @{ WorkspaceRoot = [IO.Path]::GetFileName($workspace) } }
            finally { Pop-Location }
            $result.WorkspaceRoot | Should -BeExactly $workspace
        }

        It 'fails without retry when Git reports <Case>' -ForEach @(
            @{ Case = 'a failed outcome'; Change = @{ Outcome = 'Failed' } }
            @{ Case = 'a non-zero exit'; Change = @{ ExitCode = 128 } }
            @{ Case = 'an incomplete source'; Change = @{ Source = $false } }
            @{ Case = 'an incomplete analysis'; Change = @{ Analysis = $false } }
            @{ Case = 'an error'; Change = @{ Error = @('boom') } }
        ) {
            $world.FailOn = 'status *'
            foreach ($key in $Change.Keys) { $world[$key] = $Change[$key] }
            { Invoke-PreviewTag } | Should -Throw -ExpectedMessage "PreviewTagGitFailed: status; $($world.Outcome). No retry was attempted."
        }
    }

    Context 'release tag' {
        It 'tags the public package identity resolved from the grouped module' {
            $result = Invoke-PreviewTag @{ Release = $true; Module = @('Git') }
            $identityPath | Should -BeExactly ([IO.Path]::Combine($workspace, 'src', 'Git', 'src', $git, "$git.psm1"))
            $planRequest.Tag | Should -BeExactly 'Public.Name/v2.0.0-preview3'
            $planRequest.Root | Should -BeExactly $workspace
            $result.Tag | Should -BeExactly 'Public.Name/v2.0.0-preview3'
            $result.Version | Should -BeExactly '2.0.0-preview3'
            $gitCalls[-1].Arguments[5] | Should -BeExactly 'Public.Name 2.0.0-preview3 release'
        }
    }

    Context 'publication modes' {
        It 'pushes existing release tags with the delivery options' {
            Invoke-PreviewTag @{ PushTag = @('a/v1', 'b/v1'); Remote = 'upstream'; DeliveryBranch = 'main' } | Should -BeExactly 'pushed'
            $pushed.Tag | Should -BeExactly @('a/v1', 'b/v1')
            $pushed.Remote | Should -BeExactly 'upstream'
            $pushed.DeliveryBranch | Should -BeExactly 'main'
            $pushed.WhatIf | Should -BeExactly $false
            $pushed.ContainsKey('Confirm') | Should -BeTrue
            $pushed['Confirm'].IsPresent | Should -BeExactly $false
        }

        It 'forwards preview without a confirmation it did not receive' {
            $null = Invoke-QuietScriptNewQuietPreviewTag -WorkspaceRoot $workspace -PushTag 'a/v1' -WhatIf
            $pushed.WhatIf | Should -BeTrue
            $pushed.ContainsKey('Confirm') | Should -BeFalse
            $pushed.Remote | Should -BeExactly 'origin'
            $pushed.DeliveryBranch | Should -BeExactly 'develop'
        }

        It 'refuses <Parameter>, an option of another mode, together with tags to push' -ForEach @(
            @{ Parameter = 'Timestamp'; Value = [DateTimeOffset]::UnixEpoch }
            @{ Parameter = 'Release'; Value = $true }
            @{ Parameter = 'Preview'; Value = 2 }
            @{ Parameter = 'NextPreview'; Value = $true }
            @{ Parameter = 'NoCommit'; Value = $true }
            @{ Parameter = 'NoPush'; Value = $true }
            @{ Parameter = 'Message'; Value = 'Ship' }
        ) {
            $arguments = @{ WorkspaceRoot = $workspace; PushTag = @('a/v1'); Confirm = $false; $Parameter = $Value }
            { Invoke-QuietScriptNewQuietPreviewTag @arguments } | Should -Throw -ErrorId 'AmbiguousParameterSet,Invoke-QuietScriptNewQuietPreviewTag'
            $pushed | Should -BeNullOrEmpty
        }

        It 'routes push Git requests through the checkout facade' {
            $script:flowAction = { param($options) & $options.GitCommand @('status', '--porcelain=v1', '--untracked-files=normal') }
            $null = Invoke-PreviewTag @{ PushTag = @('a/v1') }
            $flowResult.HasOutput | Should -BeFalse
            $gitCalls[-1].Arguments[0] | Should -BeExactly 'status'
        }

        It 'starts a module release with every publication option' {
            Invoke-PreviewTag @{ Version = '1.3.0'; Module = @('Git'); NextPreview = $true; NoCommit = $true; NoPush = $true; Remote = 'upstream'; DeliveryBranch = 'main'; Message = 'Ship' } | Should -BeExactly 'released'
            $released.WorkspaceRoot | Should -BeExactly $workspace
            $released.Module | Should -BeExactly @('Git')
            $released.Version | Should -BeExactly '1.3.0'
            $released.PreviewSpecified | Should -BeFalse
            $released.NextPreview | Should -BeTrue
            $released.NoCommit | Should -BeTrue
            $released.NoPush | Should -BeTrue
            $released.Remote | Should -BeExactly 'upstream'
            $released.DeliveryBranch | Should -BeExactly 'main'
            $released.Message | Should -BeExactly 'Ship'
            $released.WhatIf | Should -BeExactly $false
            $released.ContainsKey('Confirm') | Should -BeTrue
            $released['Confirm'].IsPresent | Should -BeExactly $false
        }

        It 'marks an explicit preview <Case>' -ForEach @(@{ Case = 'number'; Value = 2 }, @{ Case = 'null'; Value = $null }) {
            $null = Invoke-PreviewTag @{ Version = '1.3.0'; Preview = $Value }
            $released.PreviewSpecified | Should -BeTrue
            $released.Preview | Should -Be $Value
        }

        It 'previews a module release without a confirmation it did not receive' {
            $null = Invoke-QuietScriptNewQuietPreviewTag -WorkspaceRoot $workspace -Version '1.3.0' -WhatIf
            $released.WhatIf | Should -BeTrue
            $released.ContainsKey('Confirm') | Should -BeFalse
        }

        It 'stages exactly the release manifests and commits them through the workspace pipeline' {
            Mock Invoke-QuietPreviewCommitWorkspace -ModuleName 'New-QuietPreviewTag' { $script:committed = $PesterBoundParameters.Clone() }
            $world.Diff = @('src/a.psd1', 'src/b.psd1')
            $script:flowAction = { param($options) & $options.CommitCommand 'C:\root' 'Release 1.3.0' @('src/a.psd1', 'src/b.psd1', 'src/c.psd1') }
            $null = Invoke-PreviewTag @{ Version = '1.3.0' }
            @($gitCalls | Where-Object { $_.Arguments[0] -ceq 'add' })[0].Arguments | Should -BeExactly @('add', '--', 'src/a.psd1', 'src/b.psd1', 'src/c.psd1')
            $gitCalls[-1].Arguments[0] | Should -BeExactly 'add'
            $committed.ScriptDirectory | Should -BeExactly ([IO.Path]::GetDirectoryName($layout.Library))
            $committed.WorkspaceRoot | Should -BeExactly 'C:\root'
            $committed.Message | Should -BeExactly 'Release 1.3.0'
        }

        It 'refuses to commit changes outside the release manifests' -ForEach @(@{ Changed = 'README.md' }, @{ Changed = 'SRC/core.psd1' }) {
            $world.Diff = @('src/core.psd1', $Changed)
            $script:flowAction = { param($options) & $options.CommitCommand $workspace 'Release' @('src/core.psd1') }
            { Invoke-PreviewTag @{ Version = '1.3.0' } } | Should -Throw -ExpectedMessage 'ReleaseUnrelatedChangesBeforeCommit'
            @($gitCalls | Where-Object { $_.Arguments[0] -ceq 'add' }).Count | Should -Be 0
        }

        It 'rejects the malformed <Parameter> <Value>' -ForEach @(
            @{ Parameter = 'Remote'; Value = '-x' }
            @{ Parameter = 'DeliveryBranch'; Value = 'dev elop' }
        ) {
            { Invoke-PreviewTag @{ Version = '1.3.0'; $Parameter = $Value } } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptNewQuietPreviewTag'
        }
    }

    Context 'Git adapter bounds' {
        It 'keeps the first value, counts UTF-8 bytes and bounds the metadata' {
            $script:flowAction = { param($options) & $options.GitCommand @('diff', '--name-only', 'HEAD') }
            $world.Diff = @('', "é`r", 'second')
            $null = Invoke-PreviewTag @{ PushTag = @('a/v1') }
            $flowResult.Value | Should -BeExactly 'é'
            @($flowResult.Lines) | Should -BeExactly @('é', 'second')
            $flowResult.Bytes | Should -Be 8
        }

        It 'returns an empty first value without output and keeps other whitespace' {
            $script:flowAction = { param($options) & $options.GitCommand @('diff', '--name-only', 'HEAD') }
            $null = Invoke-PreviewTag @{ PushTag = @('a/v1') }
            $flowResult.Value | Should -BeExactly ''
            $flowResult.HasOutput | Should -BeExactly $false
            $flowResult.Bytes | Should -Be 0
            $world.Diff = @("  padded `t`r")
            $null = Invoke-PreviewTag @{ PushTag = @('a/v1') }
            $flowResult.Value | Should -BeExactly "  padded `t"
        }

        It 'refuses a first value over 4096 characters' {
            $script:flowAction = { param($options) & $options.GitCommand @('diff', '--name-only', 'HEAD') }
            $world.Diff = @('v' * 4097)
            { Invoke-PreviewTag @{ PushTag = @('a/v1') } } | Should -Throw -ExpectedMessage 'ReleaseGitValueTooLong'
            $world.Diff = @(('v' * 4096), ('w' * 5000))
            $null = Invoke-PreviewTag @{ PushTag = @('a/v1') }
            $flowResult.Value.Length | Should -Be 4096
        }

        It 'bounds the metadata to <Case>' -ForEach @(
            @{ Case = '50000 lines'; Lines = { @(1..50001 | ForEach-Object { 'l' }) }; Throws = $true }
            @{ Case = 'exactly 50000 lines'; Lines = { @(1..50000 | ForEach-Object { 'l' }) }; Throws = $false }
            @{ Case = 'more than 4 MiB'; Lines = { @('x') + @(1..4 | ForEach-Object { 'm' * 1048576 }) }; Throws = $true }
            @{ Case = 'exactly 4 MiB'; Lines = { @('x') + @(1..3 | ForEach-Object { 'm' * 1048576 }) + @('m' * 1048575) }; Throws = $false }
        ) {
            $script:flowAction = { param($options) & $options.GitCommand @('diff', '--name-only', 'HEAD') }
            $world.Diff = & $Lines
            if ($Throws) { { Invoke-PreviewTag @{ PushTag = @('a/v1') } } | Should -Throw -ExpectedMessage 'ReleaseGitMetadataLimitExceeded' }
            else { $null = Invoke-PreviewTag @{ PushTag = @('a/v1') }; $flowResult.HasOutput | Should -BeTrue }
        }
    }
}

Describe 'Invoke-QuietPreviewCommitWorkspace' {
    It 'runs Commit-Workspace.ps1 of the script directory without staging anything else' {
        $scripts = [IO.Path]::Combine($TestDrive, 'commit-' + [guid]::NewGuid().ToString('N'))
        $record = [IO.Path]::Combine($scripts, 'call.txt')
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($scripts, 'Commit-Workspace.ps1')) -Text @"
[CmdletBinding(SupportsShouldProcess)]param([string]`$WorkspaceRoot,[switch]`$NoAll,[string]`$Message)
[IO.File]::WriteAllText('$($record.Replace("'", "''"))',(`$WorkspaceRoot+'|'+[bool]`$NoAll+'|'+`$Message+'|'+`$ConfirmPreference))
'ignored output'
"@
        $output = & $tagModule { param($Directory) Invoke-QuietPreviewCommitWorkspace -ScriptDirectory $Directory -WorkspaceRoot 'C:/ws' -Message 'Release 1.2.3' } $scripts
        $output | Should -BeNullOrEmpty
        [IO.File]::ReadAllText($record) | Should -BeExactly 'C:/ws|True|Release 1.2.3|None'
    }
}
