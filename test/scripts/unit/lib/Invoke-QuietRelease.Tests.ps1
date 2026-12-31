#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    # The library calls the product facade by its alias; a typed stand-in lets the module-scoped double bind the same parameters.
    function global:quiet {
        param([switch]$AsObject, [string]$C, [string]$WorkingDirectory, [string]$RecordDelimiter, [object]$Data, [scriptblock]$OnOutput, [scriptblock]$OnComplete, [string]$FilePath, [string[]]$ArgumentList)
        throw 'QuietStandInCalled'
    }
    $script:releaseModule = Import-QuietTestLibrary -Name 'Invoke-QuietRelease'
    $script:layout = & $releaseModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        Import-Module ([IO.Path]::Combine($library, 'ReleaseFlow.psm1')) -DisableNameChecking -ErrorAction Stop
        Import-Module ([IO.Path]::Combine($library, 'PullRequestUpdates.psm1')) -DisableNameChecking -ErrorAction Stop
        $sourceRoot = Split-Path (Split-Path $library -Parent) -Parent
        $modules = @{}
        foreach ($component in @('Core', 'Git')) {
            $name = if ($component -ceq 'Core') { 'Quietly' } else { "Quietly.$component" }
            $modules[$name] = [pscustomobject]@{
                Module = [IO.Path]::Combine((Resolve-QuietWorkspacePath -WorkspaceRoot $sourceRoot -RelativePath $name), ($name + '.psm1'))
                Manifest = Resolve-QuietWorkspacePath -WorkspaceRoot $sourceRoot -RelativePath "$name/$name.psd1"
            }
        }
        [pscustomobject]@{ SourceRoot = $sourceRoot; Modules = $modules }
    }
    $script:core = 'Quietly'
    $script:git = 'Quietly.Git'

    function Invoke-Release {
        param([hashtable]$Parameters = @{})
        $arguments = @{ WorkspaceRoot = $workspace; Version = '1.2.3'; Confirm = $false }
        foreach ($key in $Parameters.Keys) { $arguments[$key] = $Parameters[$key] }
        Invoke-QuietScriptInvokeQuietRelease @arguments
    }

    function Invoke-ReleaseGit([string[]]$Arguments) {
        $script:gitArguments = $Arguments
        $script:flowAction = { param($flow) & $flow.GitCommand $script:gitArguments }
        $null = Invoke-Release
        $script:flowResult
    }

    function Get-ReleaseHostText([scriptblock]$Action) {
        $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $path -UseMinimalHeader
        try { $null = & $Action } finally { $null = Stop-Transcript }
        [IO.File]::ReadAllText($path) -replace '\r?\n', ''
    }
}

AfterAll {
    Remove-Item -LiteralPath 'Function:\quiet' -ErrorAction SilentlyContinue
}

Describe 'Invoke-QuietScriptInvokeQuietRelease' {
    BeforeEach {
        $script:workspace = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $script:toplevel = $workspace
        $script:gitReplies = @{}
        $script:gitCalls = [Collections.Generic.List[object]]::new()
        $script:quietResult = @{ Outcome = 'Success'; ExitCode = 0; Source = $true; Analysis = $true; Error = @() }
        Mock quiet -ModuleName 'ReleaseGit' {
            $arguments = @($ArgumentList)
            $script:gitCalls.Add([pscustomobject]@{ Arguments = $arguments; C = $C; WorkingDirectory = $WorkingDirectory; RecordDelimiter = $RecordDelimiter; AsObject = [bool]$AsObject; FilePath = $FilePath })
            $runtime = [pscustomobject]@{ Data = $Data }
            $lines = if ($arguments[0] -ceq 'rev-parse') { @($script:toplevel) } else { @($script:gitReplies[$arguments[0]]) }
            & $OnOutput ([pscustomobject]@{ Stream = 'stderr'; Text = 'diagnostic' }) $runtime
            foreach ($line in $lines) { if ($null -ne $line) { & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = $line }) $runtime } }
            [pscustomobject]@{
                Outcome = $script:quietResult.Outcome; Execution = [pscustomobject]@{ Native = [pscustomobject]@{ ExitCode = $script:quietResult.ExitCode } }
                Completeness = [pscustomobject]@{ Source = $script:quietResult.Source; Analysis = $script:quietResult.Analysis }
                Error = $script:quietResult.Error; Data = (& $OnComplete $runtime)
            }
        }
        $script:loaded = @{ $core = @([pscustomobject]@{ Path = $layout.Modules[$core].Module }); $git = @([pscustomobject]@{ Path = $layout.Modules[$git].Module }) }
        $script:importedPath = @{}
        $script:imports = [Collections.Generic.List[object]]::new()
        Mock Get-Module -ModuleName 'Invoke-QuietRelease' { $script:loaded["$Name"] }
        Mock Import-Module -ModuleName 'Invoke-QuietRelease' {
            $identity = [IO.Path]::GetFileNameWithoutExtension("$Name")
            if ($layout.Modules.ContainsKey($identity)) {
                # A mock runs in the test's scopes: the library's own scope chain holds the preferences of the running function.
                $preference = & $releaseModule { [pscustomobject]@{ WhatIf = $WhatIfPreference; Confirm = $ConfirmPreference } }
                $script:imports.Add([pscustomobject]@{ Identity = $identity; Name = "$Name"; Scope = $PesterBoundParameters['Scope']; WhatIf = $preference.WhatIf; Confirm = $preference.Confirm })
                $path = if ($script:importedPath.ContainsKey($identity)) { $script:importedPath[$identity] } else { $layout.Modules[$identity].Module }
                $script:loaded[$identity] = @([pscustomobject]@{ Path = $path })
            }
        }
        $script:flow = $null
        # The command adapters resolve the library's nested helpers only while the command runs, so a test exercises
        # them from inside the flow double through $flowAction.
        $script:flowAction = $null
        $script:flowResult = $null
        Mock Invoke-QuietReleaseFlow -ModuleName 'Invoke-QuietRelease' {
            $script:flow = $PesterBoundParameters.Clone()
            if ($script:flowAction) { $script:flowResult = & $script:flowAction $script:flow }
            'flow-result'
        }
        Mock Invoke-QuietPullRequestTool -ModuleName 'Invoke-QuietRelease' { $script:prTool = [pscustomobject]@{ Root = $WorkspaceRoot; FilePath = $FilePath; Arguments = @($ArgumentList) }; 'gh-output' }
    }

    Context 'product modules' {
        It 'reimports Core globally and keeps an already loaded Git' {
            Invoke-Release | Should -BeExactly 'flow-result'
            $imports.Count | Should -Be 1
            $imports[0].Identity | Should -BeExactly $core
            $imports[0].Name | Should -BeExactly $layout.Modules[$core].Manifest
            $imports[0].Scope | Should -BeExactly 'Global'
        }

        It 'imports a missing Git into the module scope' {
            $loaded.Remove($git)
            $null = Invoke-Release
            $imports.Count | Should -Be 2
            $imports[1].Identity | Should -BeExactly $git
            $imports[1].Name | Should -BeExactly $layout.Modules[$git].Manifest
            $imports[1].Scope | Should -BeNullOrEmpty
        }

        It 'accepts a loaded module path differing only by case' {
            $loaded[$git] = @([pscustomobject]@{ Path = $layout.Modules[$git].Module.ToUpperInvariant() })
            $null = Invoke-Release
            $flow | Should -Not -BeNullOrEmpty
        }

        It 'refuses a <Identity> already loaded from another checkout' -ForEach @(@{ Identity = 'Quietly' }, @{ Identity = 'Quietly.Git' }) {
            $loaded[$Identity] = @($loaded[$Identity][0], [pscustomobject]@{ Path = [IO.Path]::Combine($TestDrive, 'other', "$Identity.psm1") })
            { Invoke-Release } | Should -Throw -ExpectedMessage "ReleaseFlowUnexpectedModulePath: $Identity; start a fresh PowerShell session."
            $gitCalls.Count | Should -Be 0
        }

        It 'refuses an import of <Identity> that resolves elsewhere' -ForEach @(@{ Identity = 'Quietly' }, @{ Identity = 'Quietly.Git' }) {
            $loaded.Remove($Identity)
            $importedPath[$Identity] = [IO.Path]::Combine($TestDrive, 'other', "$Identity.psm1")
            { Invoke-Release } | Should -Throw -ExpectedMessage "ReleaseFlowUnexpectedModulePath: $Identity"
        }

        It 'registers the modules outside preview and restores the preview preferences' {
            $loaded.Remove($git)
            $WhatIfPreference = $false
            $null = Invoke-QuietScriptInvokeQuietRelease -WorkspaceRoot $workspace -Version '1.2.3' -WhatIf
            $imports.Count | Should -Be 2
            $imports | ForEach-Object { $_.WhatIf | Should -BeFalse; $_.Confirm | Should -BeExactly 'None' }
            $flow.WhatIf | Should -BeTrue
        }

        It 'imports the <Library> library' -ForEach @(@{ Library = 'ReleaseFlow.psm1' }, @{ Library = 'PullRequestUpdates.psm1' }) {
            $script:libraryName = $Library
            $null = Invoke-Release
            Should -Invoke Import-Module -ModuleName 'Invoke-QuietRelease' -Times 1 -Exactly -ParameterFilter { [IO.Path]::GetFileName("$Name") -ceq $script:libraryName }
        }

        It 'stops at the first failed step' {
            { Use-QuietTestNonTerminatingError -Module $releaseModule -Command Get-QuietModuleName -Action { Invoke-Release } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
            $gitCalls.Count | Should -Be 0
        }
    }

    Context 'checkout and confirmation' {
        It 'requires the selected checkout to be its repository root' {
            $script:toplevel = [IO.Path]::Combine($workspace, 'nested')
            { Invoke-Release } | Should -Throw -ExpectedMessage 'ReleaseFlowWorkspaceMustBeRepositoryRoot'
            $flow | Should -BeNullOrEmpty
        }

        It 'trims a trailing separator before comparing the root' {
            $script:toplevel = $workspace + [IO.Path]::DirectorySeparatorChar
            $null = Invoke-QuietScriptInvokeQuietRelease -WorkspaceRoot ($workspace + [IO.Path]::DirectorySeparatorChar) -Version '1.2.3' -Confirm:$false
            $flow.WorkspaceRoot | Should -BeExactly $workspace
        }

        It 'compares a differently cased root by platform' {
            $script:toplevel = $workspace.ToUpperInvariant()
            if ($IsWindows) { $null = Invoke-Release; $flow | Should -Not -BeNullOrEmpty }
            else { { Invoke-Release } | Should -Throw -ExpectedMessage 'ReleaseFlowWorkspaceMustBeRepositoryRoot' }
        }

        It 'compares the root ordinally on a Unix host' {
            $script:toplevel = $workspace.ToUpperInvariant()
            Invoke-QuietTestAsPlatform -Module $releaseModule -Platform Linux -ScriptBlock {
                { Invoke-Release } | Should -Throw -ExpectedMessage 'ReleaseFlowWorkspaceMustBeRepositoryRoot'
            }
        }

        It 'ignores the case of the root on a Windows host' {
            $script:toplevel = $workspace.ToUpperInvariant()
            Invoke-QuietTestAsPlatform -Module $releaseModule -Platform Windows -ScriptBlock { $null = Invoke-Release }
            $flow | Should -Not -BeNullOrEmpty
        }

        It 'resolves a relative checkout against the current location' {
            Push-Location -LiteralPath $TestDrive
            try { $null = Invoke-QuietScriptInvokeQuietRelease -WorkspaceRoot ([IO.Path]::GetFileName($workspace)) -Version '1.2.3' -Confirm:$false }
            finally { Pop-Location }
            $flow.WorkspaceRoot | Should -BeExactly $workspace
        }

        It 'previews the start through the flow provisional plan' {
            $text = Get-ReleaseHostText { Invoke-QuietScriptInvokeQuietRelease -WorkspaceRoot $workspace -Module Core, Git -Version '1.2.3' -DeliveryBranch 'main' -Merge -WhatIf }
            $text | Should -Match ([regex]::Escape('Release Core,Git 1.2.3 through a release/* pull request into main; merge=True; tags follow the merge'))
            $flow.WhatIf | Should -BeTrue
            $flow.ContainsKey('Confirm') | Should -BeFalse
        }

        It 'names Core and develop in the preview of a start that selects neither' {
            $text = Get-ReleaseHostText { Invoke-QuietScriptInvokeQuietRelease -WorkspaceRoot $workspace -Version '1.2.3' -WhatIf }
            $text | Should -Match ([regex]::Escape('Release Core 1.2.3 through a release/* pull request into develop; merge=False; tags follow the merge'))
        }

        It 'previews a resume with its receipt' {
            $receipt = [IO.Path]::Combine($TestDrive, 'release-flow.json')
            $text = Get-ReleaseHostText { Invoke-QuietScriptInvokeQuietRelease -WorkspaceRoot $workspace -Resume $receipt -WhatIf }
            $text | Should -Match ([regex]::Escape("Resume the release flow recorded in $receipt; merge=False"))
            $flow.Resume | Should -BeExactly $receipt
        }

        It 'starts nothing when the operator declines the confirmation' {
            # No operator can answer a test. -WhatIf makes ShouldProcess refuse, and the last import turns the preview
            # preference off again in the running function, which leaves what a declined confirmation leaves.
            Mock Import-Module -ModuleName 'Invoke-QuietRelease' -ParameterFilter { [IO.Path]::GetFileName("$Name") -ceq 'PullRequestUpdates.psm1' } {
                & $releaseModule {
                    foreach ($scope in 1..20) {
                        if (Get-Variable -Name savedWhatIf -Scope $scope -ErrorAction Ignore) { Set-Variable -Name WhatIfPreference -Value $false -Scope $scope -WhatIf:$false; $script:declined = $true; return }
                    }
                }
            }
            $result = Invoke-QuietScriptInvokeQuietRelease -WorkspaceRoot $workspace -Version '1.2.3' -WhatIf
            & $releaseModule { $script:declined } | Should -BeExactly $true
            $result | Should -BeNullOrEmpty
            $flow | Should -BeNullOrEmpty
        }

        It 'runs the confirmed flow without its own preview or confirmation' {
            $null = Invoke-Release
            $flow.WhatIf | Should -BeFalse
            $flow.Confirm | Should -BeFalse
        }
    }

    Context 'New-QuietRelease' {
        BeforeEach {
            $script:lowered = @()
            Mock Get-QuietReleaseLoweredMinimum -ModuleName 'Invoke-QuietRelease' { $script:loweredRequest = "$WorkspaceRoot|$($Module -join ',')|$Version"; $script:lowered }
            function New-Release([hashtable]$Parameters) { Invoke-QuietScriptNewQuietRelease -WorkspaceRoot $workspace -Version '0.0.1' -Confirm:$false @Parameters }
        }

        It 'asks the flow for <Expected> with -Preview <Preview>' -ForEach @(
            @{ Preview = $null; Expected = '0.0.1'; Number = $null; Next = $false }
            @{ Preview = ''; Expected = '0.0.1-preview'; Number = $null; Next = $false }
            @{ Preview = '12'; Expected = '0.0.1'; Number = 12; Next = $false }
            @{ Preview = 'Next'; Expected = '0.0.1'; Number = $null; Next = $true }
            @{ Preview = '1'; Expected = '0.0.1'; Number = 1; Next = $false }
        ) {
            $parameters = @{}
            if ($null -ne $Preview) { $parameters.Preview = $Preview }
            New-Release $parameters | Should -BeExactly 'flow-result'
            $flow.WorkspaceRoot | Should -BeExactly $workspace
            $flow.Module | Should -BeExactly @('Core')
            $flow.Version | Should -BeExactly $Expected
            $flow['Preview'] | Should -Be $Number
            $flow.ContainsKey('PreviewSpecified') | Should -Be ($null -ne $Number)
            [bool]$flow['NextPreview'] | Should -Be $Next
            $flow.LowerMinimum | Should -BeTrue
            $flow.Merge | Should -BeFalse
            $flow.WhatIf | Should -BeFalse
        }

        It 'forwards the modules, the merge and a full version' {
            $null = Invoke-QuietScriptNewQuietRelease -WorkspaceRoot $workspace -Module Core, Git -Version '1.2.3-preview4' -Merge -Confirm:$false
            $flow.Module | Should -BeExactly @('Core', 'Git')
            $flow.Version | Should -BeExactly '1.2.3-preview4'
            $flow.Merge | Should -BeTrue
        }

        It 'refuses the preview <Preview>' -ForEach @(@{ Preview = '0' }, @{ Preview = '-1' }, @{ Preview = ' 1' }, @{ Preview = 'beta' }, @{ Preview = '99999999999' }) {
            { New-Release @{ Preview = $Preview } } | Should -Throw -ExpectedMessage 'ReleasePreviewNumberInvalid: pass a positive number, next, or an empty value.'
            $flow | Should -BeNullOrEmpty
        }

        It 'refuses a preview for a version that already has a label' {
            { Invoke-QuietScriptNewQuietRelease -WorkspaceRoot $workspace -Version '0.0.1-preview' -Preview '' -Confirm:$false } | Should -Throw -ExpectedMessage 'ReleasePreviewVersionConflict'
            $flow | Should -BeNullOrEmpty
        }

        It 'asks to confirm <Label> for -Preview <Preview>' -ForEach @(
            @{ Preview = $null; Label = '0.0.1' }
            @{ Preview = ''; Label = '0.0.1-preview' }
            @{ Preview = '7'; Label = '0.0.1-preview7' }
            @{ Preview = 'next'; Label = '0.0.1-preview<next>' }
        ) {
            $parameters = @{ WorkspaceRoot = $workspace; Module = @('Core', 'Git'); Version = '0.0.1'; WhatIf = $true }
            if ($null -ne $Preview) { $parameters.Preview = $Preview }
            $text = Get-ReleaseHostText { Invoke-QuietScriptNewQuietRelease @parameters }
            # The closing quote ends the text of the confirmation: nothing follows when no minimum is lowered.
            $text | Should -Match ([regex]::Escape("`"Release Core,Git $Label through a pull request into develop; merge=False; the tags publish it after the merge`""))
        }

        It 'starts nothing when the operator declines the confirmation' {
            # As above for the flow: WhatIf refuses the confirmation, then the running function loses its preview preference.
            Mock Get-QuietReleaseLoweredMinimum -ModuleName 'Invoke-QuietRelease' {
                & $releaseModule {
                    foreach ($scope in 1..20) {
                        if (Get-Variable -Name label -Scope $scope -ErrorAction Ignore) { Set-Variable -Name WhatIfPreference -Value $false -Scope $scope -WhatIf:$false; $script:declinedRelease = $true; return }
                    }
                }
            }
            $result = Invoke-QuietScriptNewQuietRelease -WorkspaceRoot $workspace -Version '0.0.1' -WhatIf
            & $releaseModule { $script:declinedRelease } | Should -BeExactly $true
            $result | Should -BeNullOrEmpty
            $flow | Should -BeNullOrEmpty
        }

        It 'stops when the minimums cannot be read' {
            { Use-QuietTestNonTerminatingError -Module $releaseModule -Command Get-QuietReleaseLoweredText -Action { New-Release @{} } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
            # The inner command would fail in the same way, but only after its first Git call.
            $gitCalls.Count | Should -Be 0
            $flow | Should -BeNullOrEmpty
        }

        It 'previews through the flow and names the lowered minimums' {
            $script:lowered = @('Quietly.Git requires Quietly 0.0.1 (was 0.2.0)', 'Other requires Quietly 0.0.1 (was 0.2.0)')
            $text = Get-ReleaseHostText { Invoke-QuietScriptNewQuietRelease -WorkspaceRoot $workspace -Version '0.0.1' -Preview '' -WhatIf }
            $text | Should -Match ([regex]::Escape('Release Core 0.0.1-preview through a release/* pull request into develop; merge=False; tags follow the merge; Quietly.Git requires Quietly 0.0.1 (was 0.2.0), Other requires Quietly 0.0.1 (was 0.2.0)'))
            $text | Should -Match ([regex]::Escape('the tags publish it after the merge; Quietly.Git requires Quietly 0.0.1 (was 0.2.0), Other requires Quietly 0.0.1 (was 0.2.0)"'))
            $loweredRequest | Should -BeExactly "$workspace|Core|0.0.1-preview"
            $flow.WhatIf | Should -BeTrue
        }

        It 'leaves the minimums out of the confirmation of a release that does not lower them' {
            $script:lowered = @('Quietly.Git requires Quietly 0.0.1 (was 0.2.0)')
            $text = Get-ReleaseHostText { Invoke-QuietScriptInvokeQuietRelease -WorkspaceRoot $workspace -Version '0.0.1' -WhatIf }
            $text | Should -Not -Match 'requires'
        }

        It 'loads the modules outside a global preview preference and restores it' {
            $loaded.Remove($git)
            $script:during = [Collections.Generic.List[object]]::new()
            Mock Import-Module -ModuleName 'Invoke-QuietRelease' -ParameterFilter { [IO.Path]::GetFileNameWithoutExtension("$Name") -ceq 'Quietly.Git' } {
                $script:during.Add($global:WhatIfPreference); $script:loaded[$script:git] = @([pscustomobject]@{ Path = $layout.Modules[$script:git].Module })
            }
            $saved = $global:WhatIfPreference
            try {
                $global:WhatIfPreference = $true
                $null = Invoke-QuietScriptNewQuietRelease -WorkspaceRoot $workspace -Version '0.0.1' -WhatIf
                $after = $global:WhatIfPreference
            } finally { $global:WhatIfPreference = $saved }
            $during | Should -BeExactly @($false)
            $after | Should -BeTrue
        }
    }

    Context 'flow options' {
        It 'passes only the start options that were supplied' {
            $null = Invoke-Release
            @($flow.Keys | Where-Object { $_ -notin @('WhatIf', 'Confirm') } | Sort-Object) | Should -BeExactly @('CommitCommand', 'GitCommand', 'GitHubCommand', 'Merge', 'PollSeconds', 'PushBranchCommand', 'TimeoutMinutes', 'Version', 'WorkspaceRoot')
            $flow.Version | Should -BeExactly '1.2.3'
            $flow.Merge | Should -BeFalse
            $flow.PollSeconds | Should -Be 30
            $flow.TimeoutMinutes | Should -Be 360
        }

        It 'passes every supplied start option' {
            $null = Invoke-Release @{ Module = @('Core', 'Git'); NextPreview = $true; Message = 'Release'; Remote = 'upstream'; DeliveryBranch = 'main'; Merge = $true; PollSeconds = 5; TimeoutMinutes = 0.5 }
            $flow.Module | Should -BeExactly @('Core', 'Git')
            $flow.NextPreview | Should -BeTrue
            $flow.Message | Should -BeExactly 'Release'
            $flow.Remote | Should -BeExactly 'upstream'
            $flow.DeliveryBranch | Should -BeExactly 'main'
            $flow.Merge | Should -BeTrue
            $flow.PollSeconds | Should -Be 5
            $flow.TimeoutMinutes | Should -Be 0.5
            $flow.ContainsKey('PreviewSpecified') | Should -BeFalse
        }

        It 'marks an explicit preview <Case>' -ForEach @(@{ Case = 'number'; Value = 4 }, @{ Case = 'null'; Value = $null }) {
            $null = Invoke-Release @{ Preview = $Value }
            $flow.PreviewSpecified | Should -BeTrue
            $flow.Preview | Should -Be $Value
        }

        It 'resumes with only the receipt and the wait options' {
            $receipt = [IO.Path]::Combine($TestDrive, 'release-flow.json')
            $null = Invoke-QuietScriptInvokeQuietRelease -WorkspaceRoot $workspace -Resume $receipt -Merge -Confirm:$false
            $flow.Resume | Should -BeExactly $receipt
            $flow.Merge | Should -BeTrue
            $flow.ContainsKey('Version') | Should -BeFalse
            $flow.ContainsKey('Module') | Should -BeFalse
        }

        It 'refuses the start option <Parameter> with a receipt to resume' -ForEach @(
            @{ Parameter = 'Module'; Value = 'Core' }
            @{ Parameter = 'Version'; Value = '1.2.3' }
            @{ Parameter = 'Preview'; Value = 4 }
            @{ Parameter = 'NextPreview'; Value = $true }
            @{ Parameter = 'Message'; Value = 'Release' }
            @{ Parameter = 'LowerMinimum'; Value = $true }
            @{ Parameter = 'Remote'; Value = 'upstream' }
            @{ Parameter = 'DeliveryBranch'; Value = 'main' }
        ) {
            $arguments = @{ WorkspaceRoot = $workspace; Resume = [IO.Path]::Combine($TestDrive, 'release-flow.json'); Confirm = $false; $Parameter = $Value }
            { Invoke-QuietScriptInvokeQuietRelease @arguments } | Should -Throw -ErrorId 'AmbiguousParameterSet,Invoke-QuietScriptInvokeQuietRelease'
            $flow | Should -BeNullOrEmpty
        }

        It 'asks for the version when neither a version nor a receipt to resume is given' {
            { Invoke-QuietScriptInvokeQuietRelease -WorkspaceRoot $workspace -Confirm:$false } | Should -Throw -ErrorId 'MissingMandatoryParameter,Invoke-QuietScriptInvokeQuietRelease'
            $flow | Should -BeNullOrEmpty
        }

        It 'rejects the malformed <Parameter> <Value>' -ForEach @(
            @{ Parameter = 'Remote'; Value = '-upstream' }
            @{ Parameter = 'Remote'; Value = 'up stream' }
            @{ Parameter = 'DeliveryBranch'; Value = '/develop' }
            @{ Parameter = 'DeliveryBranch'; Value = "develop`n" }
            @{ Parameter = 'PollSeconds'; Value = 4 }
            @{ Parameter = 'TimeoutMinutes'; Value = 1441 }
        ) {
            { Invoke-Release @{ $Parameter = $Value } } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptInvokeQuietRelease'
            $gitCalls.Count | Should -Be 0
        }

        It 'forwards GitHub requests to the pull request tool from the checkout' {
            $script:flowAction = { param($flow) & $flow.GitHubCommand @('pr', 'view') }
            $null = Invoke-Release
            $flowResult | Should -BeExactly 'gh-output'
            $prTool.Root | Should -BeExactly $workspace
            $prTool.FilePath | Should -BeExactly 'gh'
            $prTool.Arguments | Should -BeExactly @('pr', 'view')
        }

        It 'refuses to push anything but a release branch' -ForEach @(@{ Branch = 'develop' }, @{ Branch = 'feature/release/x' }, @{ Branch = 'Release/x' }) {
            $script:pushBranch = $Branch
            $script:flowAction = { param($flow) & $flow.PushBranchCommand $workspace 'origin' $script:pushBranch }
            { Invoke-Release } | Should -Throw -ExpectedMessage 'ReleaseFlowPushRestrictedToReleaseBranches'
        }

        It 'refuses to commit changes outside the release paths' {
            $script:gitReplies['diff'] = @('src/a.psd1', 'README.md')
            $script:flowAction = { param($flow) & $flow.CommitCommand $workspace 'Release' @('src/a.psd1') }
            { Invoke-Release } | Should -Throw -ExpectedMessage 'ReleaseUnrelatedChangesBeforeCommit'
            $gitCalls[-1].Arguments | Should -BeExactly @('diff', '--name-only', 'HEAD')
            @($gitCalls | Where-Object { $_.Arguments[0] -ceq 'add' }).Count | Should -Be 0
        }

        It 'runs the checked commit entry point of the scripts directory after staging the release paths' {
            # An empty message stops Commit-Workspace.ps1 at parameter binding, before any effect.
            $script:gitReplies['diff'] = @('src/a.psd1')
            $script:flowAction = { param($flow) & $flow.CommitCommand $workspace '' @('src/a.psd1') }
            $failure = { Invoke-Release } | Should -Throw -PassThru
            $failure.Exception.Message | Should -Match 'Message'
            @($gitCalls | Where-Object { $_.Arguments[0] -ceq 'add' }).Count | Should -Be 1
        }

        It 'runs the push entry point of the scripts directory for a release branch' {
            # A branch name with a space stops Push-Workspace.ps1 at parameter binding, before any effect.
            $script:flowAction = { param($flow) & $flow.PushBranchCommand $workspace 'origin' 'release/not valid' }
            $failure = { Invoke-Release } | Should -Throw -PassThru
            $failure.Exception.Message | Should -Match 'Branch'
        }

        It 'passes the exact request to the <Script> of the scripts directory, without a second confirmation' -ForEach @(
            @{ Script = 'Commit-Workspace.ps1'; Command = 'CommitCommand'; Request = @('Release 1.2.3', @('src/a.psd1')); Expected = @{ NoAll = $true; Message = 'Release 1.2.3'; Confirm = $false } }
            @{ Script = 'Push-Workspace.ps1'; Command = 'PushBranchCommand'; Request = @('upstream', 'release/1.2.3'); Expected = @{ Remote = 'upstream'; Branch = 'release/1.2.3'; Confirm = $false } }
        ) {
            $script:gitReplies['diff'] = @('src/a.psd1')
            $script:standIns = [IO.Path]::Combine($TestDrive, 'stand-ins-' + [guid]::NewGuid().ToString('N'))
            $null = New-QuietTestFile ([IO.Path]::Combine($standIns, $Script)) (@(
                '[CmdletBinding(SupportsShouldProcess)]param([string]$WorkspaceRoot,[switch]$NoAll,[string]$Message,[string]$Remote,[string]$Branch)'
                '$request=@{};foreach($pair in $PSBoundParameters.GetEnumerator()){$request[$pair.Key]=[string]$pair.Value}'
                '[IO.File]::WriteAllText([IO.Path]::Combine($PSScriptRoot,"request.json"),(ConvertTo-Json $request))'
                "'stand-in output'"
            ) -join "`n")
            $script:standInRequest = @($workspace) + $Request
            $script:standInCommand = $Command
            # The block runs below the release function in the library's own scope chain, so its directory hides the real one.
            $script:flowAction = { param($flow)
                & $releaseModule { param($scriptDirectory, $command, $request) & $command @request } $script:standIns $flow[$script:standInCommand] $script:standInRequest
            }
            $null = Invoke-Release
            $received = [IO.File]::ReadAllText([IO.Path]::Combine($standIns, 'request.json')) | ConvertFrom-Json -AsHashtable
            $received['WorkspaceRoot'] | Should -BeExactly $workspace
            foreach ($key in $Expected.Keys) { $received[$key] | Should -BeExactly ([string]$Expected[$key]) -Because $key }
            $received.Count | Should -Be ($Expected.Count + 1)
            $flowResult | Should -BeNullOrEmpty
        }

        It 'refuses a changed path differing from a release path only by case' {
            $script:gitReplies['diff'] = @('SRC/a.psd1')
            $script:flowAction = { param($flow) & $flow.CommitCommand $workspace 'Release' @('src/a.psd1') }
            { Invoke-Release } | Should -Throw -ExpectedMessage 'ReleaseUnrelatedChangesBeforeCommit'
        }
    }

    Context 'Git adapter' {
        It 'runs Git through the bounded release-flow facade from the checkout' {
            $null = Invoke-Release
            $gitCalls[0].Arguments | Should -BeExactly @('rev-parse', '--show-toplevel')
            $gitCalls[0].C | Should -BeExactly 'release-flow'
            $gitCalls[0].WorkingDirectory | Should -BeExactly $workspace
            $gitCalls[0].RecordDelimiter | Should -BeExactly 'LF'
            $gitCalls[0].AsObject | Should -BeTrue
            $gitCalls[0].FilePath | Should -BeExactly 'git'
        }

        It 'keeps the first non-empty standard output line as the value' {
            $script:gitReplies['log'] = @('', "first`r", 'second')
            $data = Invoke-ReleaseGit @('log')
            $data.Value | Should -BeExactly 'first'
            $data.HasOutput | Should -BeTrue
            @($data.Lines) | Should -BeExactly @('first', 'second')
            $data.Bytes | Should -Be 11
        }

        It 'reports no output for silent Git' {
            $data = Invoke-ReleaseGit @('status')
            $data.Value | Should -BeExactly ''
            $data.HasOutput | Should -BeFalse
            $data.Lines.Count | Should -Be 0
        }

        It 'counts UTF-8 bytes of the retained lines' {
            $script:gitReplies['log'] = @('é')
            (Invoke-ReleaseGit @('log')).Bytes | Should -Be 2
        }

        It 'bounds a first value to 4096 characters but not later lines' {
            $script:gitReplies['show'] = @(('v' * 4096), ('w' * 5000))
            (Invoke-ReleaseGit @('show')).Value.Length | Should -Be 4096
            $script:gitReplies['show'] = @('v' * 4097)
            { Invoke-ReleaseGit @('show') } | Should -Throw -ExpectedMessage 'ReleaseGitValueTooLong'
        }

        It 'bounds the retained metadata to <Case>' -ForEach @(
            @{ Case = '50000 lines'; Lines = { @(1..50001 | ForEach-Object { 'l' }) } }
            @{ Case = '4 MiB'; Lines = { @('x') + @(1..4 | ForEach-Object { 'm' * 1048576 }) } }
        ) {
            $script:gitReplies['ls-files'] = & $Lines
            { Invoke-ReleaseGit @('ls-files') } | Should -Throw -ExpectedMessage 'ReleaseGitMetadataLimitExceeded'
        }

        It 'accepts exactly 50000 lines' {
            $script:gitReplies['ls-files'] = @(1..50000 | ForEach-Object { 'l' })
            (Invoke-ReleaseGit @('ls-files')).Lines.Count | Should -Be 50000
        }

        It 'accepts exactly 4 MiB of metadata' {
            $script:gitReplies['ls-files'] = @('x') + @(1..3 | ForEach-Object { 'm' * 1048576 }) + @('m' * 1048575)
            (Invoke-ReleaseGit @('ls-files')).Bytes | Should -Be 4194304
        }

        It 'fails without retry when Git reports <Case>' -ForEach @(
            @{ Case = 'a failed outcome'; Result = @{ Outcome = 'Failed' } }
            @{ Case = 'a non-zero exit'; Result = @{ ExitCode = 1 } }
            @{ Case = 'an incomplete source'; Result = @{ Source = $false } }
            @{ Case = 'an incomplete analysis'; Result = @{ Analysis = $false } }
            @{ Case = 'an error'; Result = @{ Error = @('boom') } }
        ) {
            foreach ($key in $Result.Keys) { $script:quietResult[$key] = $Result[$key] }
            $outcome = $script:quietResult.Outcome
            { Invoke-Release } | Should -Throw -ExpectedMessage "ReleaseFlowGitFailed: rev-parse; $outcome. No retry was attempted."
            $gitCalls.Count | Should -Be 1
        }
    }
}
