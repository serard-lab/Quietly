#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null = Import-QuietTestLibrary -Name New-QuietCompanion
}

Describe 'Resolve-NewCompanionBranch' {
    It 'derives or validates the branch <Expected>' -ForEach @(
        @{Override=''; Expected='companion/packer'}
        @{Override='packer-parser'; Expected='companion/packer-parser'}
        @{Override='companion/parser/v2'; Expected='companion/parser/v2'}
    ) {
        InModuleScope New-QuietCompanion -Parameters @{Override=$Override; Expected=$Expected} {
            Resolve-NewCompanionBranch 'Packer' $Override | Should -BeExactly $Expected
        }
    }

    It 'rejects the invalid branch <Override>' -ForEach @(
        @{Override='feature/packer'; Expected='CompanionBranchKindRequired'}
        @{Override='companion/'; Expected='WorkBranchNameInvalid*'}
        @{Override='a..b'; Expected='WorkBranchNameInvalid*'}
    ) {
        InModuleScope New-QuietCompanion -Parameters @{Override=$Override; Expected=$Expected} {
            { Resolve-NewCompanionBranch 'Packer' $Override } | Should -Throw -ExpectedMessage $Expected
        }
    }
}

Describe 'Add-QuietCompanionRegistration' {
    It 'keeps existing lines and adds a source registration and a suite' {
        InModuleScope New-QuietCompanion {
            $catalogue = @('schema: 1','companions:','  Core: # keep','    requires: []','    image: base',
                'suites: # keep','  Core:','    core_evidence: true  ','') -join ([string][char]13 + [char]10)
            $expected = @(
                'schema: 1'
                'companions:'
                '  Core: # keep'
                '    requires: []'
                '    image: base'
                '  Packer:'
                '    src: src/Packer/src/Quietly.Packer'
                '    test: src/Packer/test/Quietly.Packer.Tests'
                '    requires: [Core]'
                '    image: none'
                'suites: # keep'
                '  Core:'
                '    core_evidence: true  '
                '  Packer:'
                '    test_project: Quietly.Packer.Tests'
                '    command: Invoke-QuietPackerTests'
                '    requires: [Packer]'
                '    core_evidence: false'
                ''
            ) -join [char]10
            Add-QuietCompanionRegistration $catalogue 'Packer' | Should -BeExactly $expected
        }
    }

    It 'rejects a missing or duplicate suites section' {
        InModuleScope New-QuietCompanion {
            { Add-QuietCompanionRegistration 'companions:' 'Packer' } | Should -Throw 'CompanionCatalogueSuitesSectionInvalid'
            $duplicate = @('suites:', 'suites:') -join [char]10
            { Add-QuietCompanionRegistration $duplicate 'Packer' } | Should -Throw 'CompanionCatalogueSuitesSectionInvalid'
        }
    }
}

Describe 'Publish-NewQuietCompanion' {
    It 'restores shared bytes and removes newly installed files when a downstream write fails' {
        $target = [IO.Path]::Combine($TestDrive, 'target')
        $stage = [IO.Path]::Combine($TestDrive, 'stage')
        $null = New-QuietTestFile ([IO.Path]::Combine($target, 'shared.txt')) 'originalé'
        $null = New-QuietTestFile ([IO.Path]::Combine($stage, 'shared.txt')) 'updated'
        $null = New-QuietTestFile ([IO.Path]::Combine($stage, 'src/Packer/module.txt')) 'new'
        Mock -ModuleName New-QuietCompanion Install-NewCompanionFile {
            if ($Path.EndsWith('fail.txt')) { throw 'SimulatedWriteFailure' }
            [IO.File]::WriteAllBytes($Path, $Bytes)
        }
        InModuleScope New-QuietCompanion -Parameters @{Target=$target; Stage=$stage} {
            $original = @{'shared.txt'=[IO.File]::ReadAllBytes([IO.Path]::Combine($Target, 'shared.txt'))}
            [IO.File]::WriteAllText([IO.Path]::Combine($Stage,'fail.txt'), 'fail', [Text.UTF8Encoding]::new($false))
            { Publish-NewQuietCompanion $Target $Stage @('shared.txt','src/Packer/module.txt','fail.txt') $original } |
                Should -Throw -ExpectedMessage 'SimulatedWriteFailure'
        }
        [IO.File]::ReadAllText([IO.Path]::Combine($target,'shared.txt'), [Text.Encoding]::UTF8) | Should -BeExactly 'originalé'
        [IO.Directory]::Exists([IO.Path]::Combine($target,'src/Packer')) | Should -BeFalse
        [IO.File]::Exists([IO.Path]::Combine($target,'fail.txt')) | Should -BeFalse
    }
}

Describe 'Get-QuietCompanionScaffoldPlan and Invoke-QuietScriptNewQuietCompanion' {
    It 'previews the compiled files and invokes no writes before confirmation' {
        $root = [IO.Path]::Combine($TestDrive, 'preview')
        foreach ($directory in 'src','.github/workflows','docs/ci/github') {
            $null = [IO.Directory]::CreateDirectory([IO.Path]::Combine($root, $directory))
        }
        $credits = New-QuietTestFile ([IO.Path]::Combine($root, 'licenses.md')) ('## Fixture' + [char]10 + 'https://example.test/license')
        Mock -ModuleName New-QuietCompanion Get-QuietWorkspaceProjects {}
        $plan = Get-QuietCompanionScaffoldPlan -Name Packer -WorkspaceRoot $root -LicenseCreditsPath $credits -WithCSharp
        $plan.Branch | Should -BeExactly 'companion/packer'
        $plan.Paths | Should -Contain 'src/Packer/src/Quietly.Packer/engine/Quietly.Packer.Parser.csproj'
        $plan.Paths | Should -Not -Contain '.github/workflows/packer-ci.yml'
        $plan.SharedPaths | Should -Be @('build/companions.yaml', 'Quietly.slnx', 'CREDITS.md', '.github/pull_request_template.md')
        $null = Invoke-QuietScriptNewQuietCompanion -Name Packer -WorkspaceRoot $root -LicenseCreditsPath $credits -WhatIf
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($root, 'src')) -Force).Count | Should -Be 0
    }
}

Describe 'Companion generation in process' {
    BeforeAll {
        $script:companion = (Get-Command Get-QuietCompanionScaffoldPlan -CommandType Function).Module
        $script:realScriptRoot = & $script:companion { ${function:Get-QuietCompanionScriptRoot} }
        (& $script:companion { Get-QuietCompanionScriptRoot }) | Should -Exist
        # Fixture entry scripts stand in for the branch, Git, metadata and credits scripts the generator runs.
        $script:fixtureScripts = [IO.Path]::Combine($TestDrive, 'fixture-scripts')
        $null = New-QuietTestFile ([IO.Path]::Combine($fixtureScripts, 'Start-QuietWorkBranch.ps1')) "[CmdletBinding(SupportsShouldProcess)]`nparam(`$Branch, `$WorkspaceRoot, `$BaseBranch)`n[IO.File]::WriteAllText([IO.Path]::Combine(`$WorkspaceRoot, 'started-branch'), `$Branch)`n[IO.File]::WriteAllText([IO.Path]::Combine(`$WorkspaceRoot, 'started-confirm'), [string]`$ConfirmPreference)"
        $null = New-QuietTestFile ([IO.Path]::Combine($fixtureScripts, 'Invoke-Quiet.ps1')) "param(`$Companion, `$Runtime, [scriptblock]`$Code)`n& `$Code `$Runtime"
        $null = New-QuietTestFile ([IO.Path]::Combine($fixtureScripts, 'Test-TestCaseMetadata.ps1')) "param(`$WorkspaceRoot, `$Suite)`n[IO.File]::WriteAllText([IO.Path]::Combine(`$WorkspaceRoot, 'metadata-checked'), `$Suite)"
        $null = New-QuietTestFile ([IO.Path]::Combine($fixtureScripts, 'Sync-Credits.ps1')) "[CmdletBinding(SupportsShouldProcess)]`nparam(`$WorkspaceRoot, `$CreditsPath, [switch]`$Apply)`n[IO.File]::WriteAllText(`$CreditsPath, 'synced credits')`n[IO.File]::WriteAllText([IO.Path]::Combine(`$WorkspaceRoot, 'credits-confirm'), [string]`$ConfirmPreference)"
        & $script:companion { param($Path) ${function:script:Get-QuietCompanionScriptRoot} = [scriptblock]::Create("'$($Path.Replace("'", "''"))'") } $fixtureScripts

        # A checkout with Core, its YAML resource, the catalogue and the shared files the generator updates.
        function New-CompanionWorkspace {
            $root = [IO.Path]::Combine($TestDrive, 'companion-' + [guid]::NewGuid().ToString('N'))
            $core = 'src/Core/src/Quietly'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, $core, 'Quietly.psd1')) "@{ ModuleVersion = '2.1.0'; PrivateData = @{ Quietly = @{ TestsModule = 'Quietly.Tests' } } }"
            $null = New-QuietTestFile ([IO.Path]::Combine($root, $core, 'README.md')) '# Core'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, $core, 'resources', 'dependencies.lock.json')) '{}'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, $core, 'resources', 'yaml', 'YamlDotNet.dll')) 'fixture yaml'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, $core, 'notes.txt')) 'not copied'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'LICENSE')) 'MIT fixture'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'build', 'companions.yaml')) "schema: 1`ncompanions:`n  Core:`n    requires: []`nsuites:`n  Core:`n    core_evidence: true`n"
            # A version no real lock holds, so the generated requirement can only come from this file.
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'build', 'powershell-hosts.lock.json')) '{"SchemaVersion":1,"StableVersion":"8.1.3"}'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, '.github', 'pull_request_template.md')) '# Template'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'Quietly.slnx')) '<Solution />'
            $null = New-QuietTestFile ([IO.Path]::Combine($root, 'CREDITS.md')) '# Credits'
            $credits = New-QuietTestFile ([IO.Path]::Combine($root, 'native-license.md')) ('## Packer' + [char]10 + 'https://example.test/license')
            [pscustomobject]@{ Root = $root; Credits = $credits }
        }
        function New-TestDirectoryLink([string]$Path, [string]$Target) {
            [void][IO.Directory]::CreateDirectory($Target)
            $null = New-Item -ItemType $(if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }) -Path $Path -Target $Target
        }
        $script:stageDoubles = @{
            'Assert-QuietResource' = { param($WorkspaceRoot, $RelativePath, [switch]$WhatIf) $script:resourceCalls.Add("$WorkspaceRoot|$RelativePath|$WhatIf"); [pscustomobject]@{ State = $script:yamlState } }
            'Read-QuietCiCompanions' = { param($WorkspaceRoot) [pscustomobject]@{ Fixture = $true } }
            'Expand-QuietPullRequestTemplate' = { param($Template, $Configuration) $Template + "`n- expanded" }
            'Get-QuietWorkspaceSuiteSelection' = { param($WorkspaceRoot, $Suite) $script:selectedSuite = $Suite }
            'Get-QuietWorkspaceBuildProjects' = { param($WorkspaceRoot) }
            'Get-QuietWorkspaceSolutions' = { param($WorkspaceRoot) @([pscustomobject]@{ Path = 'Quietly.slnx'; Content = '<Solution Name="all" />' }, [pscustomobject]@{ Path = 'src/Packer/Packer.slnx'; Content = '<Solution Name="Packer" />' }, [pscustomobject]@{ Path = 'src/Core/Core.slnx'; Content = 'ignored' }) }
            'Assert-QuietCompanionProfile' = { param($WorkspaceRoot, $Suite, $SolutionPath, $SourcePath, $TestPath) $script:profiled = $SolutionPath }
        }
    }

    AfterAll {
        if ($script:companion) { & $script:companion { param($Definition) ${function:script:Get-QuietCompanionScriptRoot} = $Definition } $script:realScriptRoot }
    }

    BeforeEach {
        $script:workspace = New-CompanionWorkspace
        $script:yamlState = 'Ready'
        $script:resourceCalls = [Collections.Generic.List[string]]::new()
    }

    It 'renders the product, its tests and the compiled parser with the Core version and license' {
        $stage = [IO.Path]::Combine($TestDrive, 'render-' + [guid]::NewGuid().ToString('N'))
        & $script:companion { param($Root, $Stage, $License) New-QuietCompanionFiles $Root $Stage 'Packer' 'packer' $License -WithCSharp } $workspace.Root $stage "## Packer`nhttps://example.test"
        $product = [IO.Path]::Combine($stage, 'src/Packer/src/Quietly.Packer')
        $manifest = Import-PowerShellDataFile -LiteralPath ([IO.Path]::Combine($product, 'Quietly.Packer.psd1'))
        $manifest.RequiredModules[0].ModuleVersion | Should -BeExactly '2.1.0'
        $manifest.PrivateData.Quietly.Binary | Should -BeExactly 'packer'
        $manifest.Description | Should -BeExactly 'Quietly companion module for packer.'
        [IO.File]::ReadAllText([IO.Path]::Combine($product, 'README.md')) | Should -BeExactly "# Packer companion`n`nThis package is a starting point for Quietly handlers for packer. The test suite verifies local module loading. Add the supported commands and version coverage alongside the first handler.`n"
        [IO.File]::ReadAllText([IO.Path]::Combine($stage, 'src/Packer/test/Quietly.Packer.Tests/README.md')) | Should -BeExactly "# Packer tests`n`nRun this companion's module-loading test from the Quietly checkout with ``./scripts/Invoke-WorkspaceCi.ps1 -Suite Packer``. The suite requires the local Core build and uses no native packer installation.`n"
        $manifest.PrivateData.Quietly.BuildProjects[0].Project | Should -BeExactly 'engine/Quietly.Packer.Parser.csproj'
        [IO.File]::ReadAllText([IO.Path]::Combine($product, 'engine', 'Parser.cs')) | Should -Match 'namespace Quietly\.Packer;'
        [IO.File]::ReadAllText([IO.Path]::Combine($product, 'LICENSE')) | Should -BeExactly 'MIT fixture'
        [IO.File]::ReadAllText([IO.Path]::Combine($product, 'Quietly.Packer.psm1')) | Should -BeExactly "#requires -Version 8.1`nSet-StrictMode -Version Latest`nExport-ModuleMember -Function @() -Alias @() -Cmdlet @() -Variable @()`n"
        $manifest.PowerShellVersion | Should -BeExactly '8.1'
        (Import-PowerShellDataFile -LiteralPath ([IO.Path]::Combine($stage, 'src/Packer/test/Quietly.Packer.Tests/Quietly.Packer.Tests.psd1'))).PowerShellVersion | Should -BeExactly '8.1'
        $runner = [IO.File]::ReadAllText([IO.Path]::Combine($stage, 'src/Packer/test/Quietly.Packer.Tests/Quietly.Packer.Tests.psm1'))
        $runner.StartsWith("#requires -Version 8.1`nSet-StrictMode -Version Latest`nfunction Invoke-QuietPackerTests") | Should -BeTrue
        # Every generated source passes the strictness check against the fixture lock.
        foreach ($source in Get-ChildItem -LiteralPath $stage -Recurse -File -Include '*.ps1', '*.psm1') {
            $text = [IO.File]::ReadAllText($source.FullName)
            @(& $script:companion { param($Text) Get-QuietPowerShellSourceStrictness -Text $Text -LatestVersion ([version]'8.1.3') } $text) | Should -BeNullOrEmpty -Because $source.Name
        }
        $runner | Should -Match 'function Invoke-QuietPackerTests'
        $runner | Should -Not -Match '__[A-Z_]+__'
        $runner.EndsWith("'Invoke-QuietPackerTests'`n") | Should -BeTrue
    }

    It 'renders no parser without -WithCSharp and requires the Core manifest' {
        $stage = [IO.Path]::Combine($TestDrive, 'render-' + [guid]::NewGuid().ToString('N'))
        & $script:companion { param($Root, $Stage) New-QuietCompanionFiles $Root $Stage 'Packer' 'packer' 'credits' } $workspace.Root $stage
        [IO.Directory]::Exists([IO.Path]::Combine($stage, 'src/Packer/src/Quietly.Packer/engine')) | Should -BeFalse
        $other = [IO.Path]::Combine($TestDrive, 'no-core-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($other, 'src/Git/src/Quietly.Git/Quietly.Git.psd1')) "@{ ModuleVersion = '1.0.0' }"
        { & $script:companion { param($Root, $Stage) New-QuietCompanionFiles $Root $Stage 'Packer' 'packer' 'credits' } $other $stage } | Should -Throw '*CompanionCoreManifestMissing*'
    }

    It 'renders a module without a native tool: no Binary, and no word of a companion or an executable' {
        $stage = [IO.Path]::Combine($TestDrive, 'render-' + [guid]::NewGuid().ToString('N'))
        & $script:companion { param($Root, $Stage) New-QuietCompanionFiles $Root $Stage 'Flow' $null "## Flow`nhttps://example.test" -NoExecutable } $workspace.Root $stage
        $product = [IO.Path]::Combine($stage, 'src/Flow/src/Quietly.Flow')
        $manifest = Import-PowerShellDataFile -LiteralPath ([IO.Path]::Combine($product, 'Quietly.Flow.psd1'))
        $manifest.PrivateData.Quietly.ContainsKey('Binary') | Should -BeFalse
        $manifest.PrivateData.Quietly.SolutionGroup | Should -BeExactly 'Flow'
        $manifest.PrivateData.Quietly.TestsModule | Should -BeExactly 'Quietly.Flow.Tests'
        $manifest.Description | Should -BeExactly 'Quietly module Flow.'
        [IO.File]::ReadAllText([IO.Path]::Combine($product, 'README.md')) | Should -BeExactly "# Flow module`n`nThis package is a starting point for the Quietly module Flow. It teaches Core no native tool. The test suite verifies local module loading.`n"
        [IO.File]::ReadAllText([IO.Path]::Combine($stage, 'src/Flow/test/Quietly.Flow.Tests/README.md')) | Should -BeExactly "# Flow tests`n`nRun this module's loading test from the Quietly checkout with ``./scripts/Invoke-WorkspaceCi.ps1 -Suite Flow``. The suite requires the local Core build.`n"
    }

    It 'stages a module without a native tool when asked to' {
        $stage = [IO.Path]::Combine($TestDrive, 'stage-' + [guid]::NewGuid().ToString('N'))
        Use-QuietTestFunctionDouble -Module $script:companion -Doubles $script:stageDoubles -Action {
            & $script:companion { param($Root, $Stage, $Scripts, $License) New-QuietCompanionStage $Root $Stage $Scripts 'Packer' $null $License -NoExecutable } $workspace.Root $stage $fixtureScripts "## Packer`nhttps://example.test"
        }
        (Import-PowerShellDataFile -LiteralPath ([IO.Path]::Combine($stage, 'src/Packer/src/Quietly.Packer/Quietly.Packer.psd1'))).PrivateData.Quietly.ContainsKey('Binary') | Should -BeFalse
    }

    It 'stages the observed sources, the registration, the template, the solutions and the credits' {
        $stage = [IO.Path]::Combine($TestDrive, 'stage-' + [guid]::NewGuid().ToString('N'))
        Use-QuietTestFunctionDouble -Module $script:companion -Doubles $script:stageDoubles -Action {
            & $script:companion { param($Root, $Stage, $Scripts, $License) New-QuietCompanionStage $Root $Stage $Scripts 'Packer' 'packer' $License } $workspace.Root $stage $fixtureScripts "## Packer`nhttps://example.test"
        }
        $core = [IO.Path]::Combine($stage, 'src/Core/src/Quietly')
        [IO.File]::Exists([IO.Path]::Combine($core, 'README.md')) | Should -BeTrue
        [IO.File]::Exists([IO.Path]::Combine($core, 'resources', 'dependencies.lock.json')) | Should -BeTrue
        [IO.File]::Exists([IO.Path]::Combine($core, 'resources', 'yaml', 'YamlDotNet.dll')) | Should -BeTrue
        [IO.File]::Exists([IO.Path]::Combine($core, 'notes.txt')) | Should -BeFalse
        [IO.File]::ReadAllText([IO.Path]::Combine($stage, 'build', 'companions.yaml')) | Should -Match 'command: Invoke-QuietPackerTests'
        [IO.File]::ReadAllText([IO.Path]::Combine($stage, '.github', 'pull_request_template.md')) | Should -BeExactly "# Template`n- expanded`n"
        [IO.File]::ReadAllText([IO.Path]::Combine($stage, 'src', 'Packer', 'Packer.slnx')) | Should -BeExactly "<Solution Name=`"Packer`" />`n"
        [IO.File]::Exists([IO.Path]::Combine($stage, 'src', 'Core', 'Core.slnx')) | Should -BeFalse
        [IO.File]::ReadAllText([IO.Path]::Combine($stage, 'metadata-checked')) | Should -BeExactly 'Packer'
        [IO.File]::ReadAllText([IO.Path]::Combine($stage, 'CREDITS.md')) | Should -BeExactly 'synced credits'
        $script:selectedSuite | Should -BeExactly 'Packer'
        $script:profiled | Should -BeExactly 'src/Packer/Packer.slnx'
        $script:resourceCalls | Should -Be @("$stage|resources/yaml/YamlDotNet.dll|True")
        [IO.File]::ReadAllText([IO.Path]::Combine($stage, 'credits-confirm')) | Should -BeExactly 'None'
    }

    It 'registers in a legacy catalogue without expanding the pull request template' {
        [IO.File]::Move([IO.Path]::Combine($workspace.Root, 'build', 'companions.yaml'), [IO.Path]::Combine($workspace.Root, 'build', 'companions.yml'))
        $stage = [IO.Path]::Combine($TestDrive, 'stage-' + [guid]::NewGuid().ToString('N'))
        Use-QuietTestFunctionDouble -Module $script:companion -Doubles $script:stageDoubles -Action {
            & $script:companion { param($Root, $Stage, $Scripts) New-QuietCompanionStage $Root $Stage $Scripts 'Packer' 'packer' 'credits' } $workspace.Root $stage $fixtureScripts
        }
        [IO.File]::ReadAllText([IO.Path]::Combine($stage, 'build', 'companions.yml')) | Should -Match 'command: Invoke-QuietPackerTests'
        [IO.File]::Exists([IO.Path]::Combine($stage, '.github', 'pull_request_template.md')) | Should -BeFalse
    }

    It 'refuses a catalogue that is not valid UTF-8' {
        [IO.File]::WriteAllBytes([IO.Path]::Combine($workspace.Root, 'build', 'companions.yaml'), [byte[]]([Text.Encoding]::ASCII.GetBytes("schema: 1`ncompanions:`n# ") + 0xFF + [Text.Encoding]::ASCII.GetBytes("`nsuites:`n")))
        $stage = [IO.Path]::Combine($TestDrive, 'stage-' + [guid]::NewGuid().ToString('N'))
        Use-QuietTestFunctionDouble -Module $script:companion -Doubles $script:stageDoubles -Action {
            { & $script:companion { param($Root, $Stage, $Scripts) New-QuietCompanionStage $Root $Stage $Scripts 'Packer' 'packer' 'credits' } $workspace.Root $stage $fixtureScripts } | Should -Throw '*translate*'
        }
    }

    It 'writes strict UTF-8 without a byte order mark, keeping trailing spaces before its single final newline' {
        $path = [IO.Path]::Combine($TestDrive, 'text-' + [guid]::NewGuid().ToString('N'), 'a.txt')
        & $script:companion { param($Path) Write-NewCompanionText $Path ([string][char]0xE9 + "  `r`n`n") } $path
        [IO.File]::ReadAllBytes($path) | Should -Be @(0xC3, 0xA9, 0x20, 0x20, 0x0A)
        { & $script:companion { param($Path) Write-NewCompanionText $Path ([string][char]0xD800) } $path } | Should -Throw
    }

    It 'rejects a name that a solution group already uses in another case' {
        Mock -ModuleName New-QuietCompanion Get-QuietWorkspaceProjects { [pscustomobject]@{ SolutionGroup = 'packer'; Name = 'Other.Project' } }
        { & $script:companion { param($Root) Assert-NewCompanionAvailable $Root 'Packer' } $workspace.Root } | Should -Throw 'CompanionNameAlreadyUsed: Packer'
    }

    It 'refuses a staged YAML resource whose state is <State>' -ForEach @(@{ State = 'Missing' }, @{ State = 'ready' }) {
        $script:yamlState = $State
        $stage = [IO.Path]::Combine($TestDrive, 'stage-' + [guid]::NewGuid().ToString('N'))
        Use-QuietTestFunctionDouble -Module $script:companion -Doubles $script:stageDoubles -Action {
            { & $script:companion { param($Root, $Stage, $Scripts) New-QuietCompanionStage $Root $Stage $Scripts 'Packer' 'packer' 'credits' } $workspace.Root $stage $fixtureScripts } | Should -Throw '*CompanionYamlResourceChanged*'
        }
    }

    It 'rejects <Name>' -ForEach @(
        @{ Name = 'a linked group path'; Case = 'link'; Expected = 'CompanionPathLinkRejected*' }
        @{ Name = 'an existing group directory'; Case = 'directory'; Expected = 'CompanionDestinationExists: src/Packer' }
        @{ Name = 'a project that already uses the name'; Case = 'project'; Expected = 'CompanionNameAlreadyUsed: Packer' }
    ) {
        $root = $workspace.Root
        switch ($Case) {
            'link' { [IO.Directory]::Delete([IO.Path]::Combine($root, 'src'), $true); New-TestDirectoryLink ([IO.Path]::Combine($root, 'src')) ([IO.Path]::Combine($TestDrive, 'linked-' + [guid]::NewGuid().ToString('N'))) }
            'directory' { [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root, 'src', 'packer')) }
            'project' { $null = New-QuietTestFile ([IO.Path]::Combine($root, 'src/Tools/src/Quietly.Packer/Quietly.Packer.psd1')) "@{ ModuleVersion = '1.0.0' }" }
        }
        { & $script:companion { param($Root) Assert-NewCompanionAvailable $Root 'Packer' } $root } | Should -Throw $Expected
    }

    It 'validates the plan inputs: <Name>' -ForEach @(
        @{ Name = 'a lowercase name'; Arguments = @{ Name = 'packer' }; Expected = 'CompanionNameInvalid: packer' }
        @{ Name = 'a reserved device name'; Arguments = @{ Name = 'CON' }; Expected = 'CompanionNameInvalid: CON' }
        @{ Name = 'an orchestration name'; Arguments = @{ Name = 'All' }; Expected = 'CompanionNameInvalid: All' }
        @{ Name = 'the smoke batch name'; Arguments = @{ Name = 'SmokeBatch' }; Expected = 'CompanionNameInvalid: SmokeBatch' }
        @{ Name = 'credits without a link'; Arguments = @{ Name = 'Packer' }; Credits = "## Packer`nno link"; Expected = 'CompanionLicenseCreditsInvalid' }
        @{ Name = 'an executable with a space'; Arguments = @{ Name = 'Packer'; Executable = 'bad exe' }; Expected = 'CompanionExecutableInvalid: bad exe' }
        @{ Name = 'two branch options'; Arguments = @{ Name = 'Packer'; NoGitBranch = $true; GitBranch = 'companion/x' }; Expected = 'CompanionBranchOptionsConflict' }
        @{ Name = 'credits without a heading'; Arguments = @{ Name = 'Packer' }; Credits = 'https://example.test only'; Expected = 'CompanionLicenseCreditsInvalid' }
        @{ Name = 'an executable for a module without one'; Arguments = @{ Name = 'Packer'; NoExecutable = $true; Executable = 'packer' }; Expected = 'CompanionExecutableOptionsConflict' }
    ) {
        if ($Credits) { [IO.File]::WriteAllText($workspace.Credits, $Credits) }
        { Get-QuietCompanionScaffoldPlan @Arguments -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits } | Should -Throw $Expected
    }

    It 'plans the catalogue and template updates of a checkout on its active branch' {
        $plan = Get-QuietCompanionScaffoldPlan -Name Packer -Executable 'packer.io' -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits -NoGitBranch
        $plan.Branch | Should -BeNullOrEmpty
        $plan.Action | Should -BeExactly 'Generate the companion on the active work branch'
        $plan.Executable | Should -BeExactly 'packer.io'
        $plan.SharedPaths | Should -Be @('build/companions.yaml', 'Quietly.slnx', 'CREDITS.md', '.github/pull_request_template.md')
        $product = 'src/Packer/src/Quietly.Packer'
        $tests = 'src/Packer/test/Quietly.Packer.Tests'
        $plan.Paths | Should -Be (@("$product/Quietly.Packer.psd1", "$product/Quietly.Packer.psm1", "$product/README.md", "$product/LICENSE", "$product/LICENSE_CREDITS.md",
            "$tests/Quietly.Packer.Tests.psd1", "$tests/Quietly.Packer.Tests.psm1", "$tests/README.md", "$tests/LICENSE", 'src/Packer/Packer.slnx') + $plan.SharedPaths)
    }

    It 'plans a module without a native tool: no executable, the same files' {
        $plan = Get-QuietCompanionScaffoldPlan -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits -NoExecutable
        $plan.Executable | Should -BeNullOrEmpty
        $plan.Paths | Should -Be (Get-QuietCompanionScaffoldPlan -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits).Paths
        (Get-QuietCompanionScaffoldPlan -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits).Executable | Should -BeExactly 'packer'
    }

    It 'plans a branch creation, and a legacy catalogue without the template' {
        [IO.File]::Move([IO.Path]::Combine($workspace.Root, 'build', 'companions.yaml'), [IO.Path]::Combine($workspace.Root, 'build', 'companions.yml'))
        $plan = Get-QuietCompanionScaffoldPlan -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits
        $plan.Action | Should -BeExactly 'Create companion/packer from origin/develop and generate the companion'
        $plan.SharedPaths | Should -Be @('build/companions.yml', 'Quietly.slnx', 'CREDITS.md')
    }

    It 'refuses license credits that are not valid UTF-8' {
        [IO.File]::WriteAllBytes($workspace.Credits, [byte[]]([Text.Encoding]::ASCII.GetBytes("## Packer`nhttps://example.test/license ") + 0xFF))
        { Get-QuietCompanionScaffoldPlan -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits } | Should -Throw '*translate*'
    }

    It 'stops planning at the first step that fails' {
        { Use-QuietTestNonTerminatingError -Module $script:companion -Command 'Assert-NewCompanionAvailable' -Action {
            Get-QuietCompanionScaffoldPlan -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
    }

    Context 'installation' {
        BeforeEach {
            $script:plan = Get-QuietCompanionScaffoldPlan -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits
            $script:status = [pscustomobject]@{ Outcome = 'Success'; Completeness = [pscustomobject]@{ Source = $true; Analysis = $true }; Error = @(); Data = [pscustomobject]@{ Detached = $false; Unborn = $false; Branch = 'companion/packer-work' } }
            $script:suiteNames = @('Core')
            $script:containerSuiteNames = @('Core')
            $script:install = @{
                'Assert-QuietResource' = { param($WorkspaceRoot, $RelativePath, [switch]$WhatIf) $script:resourceCalls.Add("$WorkspaceRoot|$RelativePath|$WhatIf"); [pscustomobject]@{ State = $script:yamlState } }
                'Get-QuietWorkspaceSuiteNames' = { param($WorkspaceRoot, $Scope) if ($Scope) { $script:containerSuiteNames } else { $script:suiteNames } }
                'New-QuietCompanionStage' = { param($Root, $Stage, $ScriptRoot, $Name, $Executable, $LicenseText, [switch]$WithCSharp, [switch]$NoExecutable)
                    $script:stagePath = $Stage
                    $script:stagedWithoutExecutable = [bool]$NoExecutable
                    $script:stagedExecutable = $Executable
                    foreach ($path in $script:plan.Paths) { $null = New-QuietTestFile ([IO.Path]::Combine($Stage, $path)) ('staged ' + $path) } }
                'quiet' = { $script:status }
            }
        }

        It 'creates the branch, installs every planned file and returns the plan' {
            Use-QuietTestFunctionDouble -Module $script:companion -Doubles $script:install -Action {
                $script:output = @(Invoke-QuietScriptNewQuietCompanion -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits -Confirm:$false -Verbose 4>&1)
            }
            $script:result = $script:output | Where-Object { $_ -isnot [Management.Automation.VerboseRecord] }
            @($script:output | Where-Object { $_ -is [Management.Automation.VerboseRecord] -and $_.Message -like 'Performing the operation*' }).Message |
                Should -BeExactly @('Performing the operation "Create companion/packer from origin/develop and generate the companion" on target "' + ($script:plan.Paths -join ', ') + '".')
            $script:result.Branch | Should -BeExactly 'companion/packer'
            [IO.File]::ReadAllText([IO.Path]::Combine($workspace.Root, 'started-confirm')) | Should -BeExactly 'None'
            $script:resourceCalls | Should -Be @("$($workspace.Root)|resources/yaml/YamlDotNet.dll|True")
            [IO.Path]::GetFileName($script:stagePath) | Should -BeLike 'quiet-companion-*'
            [IO.Directory]::Exists($script:stagePath) | Should -BeFalse
            [IO.File]::ReadAllText([IO.Path]::Combine($workspace.Root, 'started-branch')) | Should -BeExactly 'companion/packer'
            foreach ($path in $script:plan.Paths) { [IO.File]::ReadAllText([IO.Path]::Combine($workspace.Root, $path)) | Should -BeExactly ('staged ' + $path) }
        }

        It 'uses the active companion branch with -NoGitBranch' {
            Use-QuietTestFunctionDouble -Module $script:companion -Doubles $script:install -Action {
                $script:result = Invoke-QuietScriptNewQuietCompanion -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits -NoGitBranch -Confirm:$false
            }
            $script:result.Branch | Should -BeExactly 'companion/packer-work'
            [IO.File]::Exists([IO.Path]::Combine($workspace.Root, 'started-branch')) | Should -BeFalse
            $script:result.Executable | Should -BeExactly 'packer'
            $script:stagedWithoutExecutable | Should -BeFalse
            $script:stagedExecutable | Should -BeExactly 'packer'
        }

        It 'uses an active work branch of another kind, for a module without a native tool' {
            $script:status.Data.Branch = 'feature/dev-workflow'
            Use-QuietTestFunctionDouble -Module $script:companion -Doubles $script:install -Action {
                $script:result = Invoke-QuietScriptNewQuietCompanion -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits -NoGitBranch -NoExecutable -Confirm:$false
            }
            $script:result.Branch | Should -BeExactly 'feature/dev-workflow'
            $script:result.Executable | Should -BeNullOrEmpty
            $script:stagedWithoutExecutable | Should -BeTrue
            $script:stagedExecutable | Should -BeNullOrEmpty
            [IO.File]::Exists([IO.Path]::Combine($workspace.Root, 'started-branch')) | Should -BeFalse
        }

        It 'refuses an executable together with -NoExecutable, before any effect' {
            Use-QuietTestFunctionDouble -Module $script:companion -Doubles $script:install -Action {
                { Invoke-QuietScriptNewQuietCompanion -Name Packer -Executable packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits -NoExecutable -Confirm:$false } | Should -Throw 'CompanionExecutableOptionsConflict'
            }
            $script:resourceCalls | Should -BeNullOrEmpty
        }

        It 'refuses a branch to create together with -NoGitBranch, before it plans anything' {
            { Invoke-QuietScriptNewQuietCompanion -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits -GitBranch 'companion/packer' -NoGitBranch -Confirm:$false } |
                Should -Throw -ErrorId 'AmbiguousParameterSet,Invoke-QuietScriptNewQuietCompanion'
        }

        It 'refuses <Name>' -ForEach @(
            @{ Name = 'an explicit -NoGitBranch:$false'; Case = 'switch'; Expected = 'CompanionNoGitBranchRequiresTrue' }
            @{ Name = 'a YAML resource that is not ready'; Case = 'yaml'; Expected = 'CompanionYamlResourceNotReady*' }
            @{ Name = 'a name already used by a suite'; Case = 'suite'; Expected = 'CompanionNameAlreadyUsed: Packer' }
            @{ Name = 'a YAML resource state in another case'; Case = 'yaml-case'; Expected = 'CompanionYamlResourceNotReady*' }
            @{ Name = 'a name already used by a container suite'; Case = 'container-suite'; Expected = 'CompanionNameAlreadyUsed: Packer' }
            @{ Name = 'a checkout on the delivery branch'; Case = 'branch'; Expected = 'CompanionActiveBranchRequired' }
            @{ Name = 'a checkout on a release branch'; Case = 'branch-release'; Expected = 'CompanionActiveBranchRequired' }
            @{ Name = 'a companion branch named in another case'; Case = 'branch-case'; Expected = 'CompanionActiveBranchRequired' }
            @{ Name = 'a failed status'; Case = 'status-outcome'; Expected = 'CompanionActiveBranchRequired' }
            @{ Name = 'a status without its source'; Case = 'status-source'; Expected = 'CompanionActiveBranchRequired' }
            @{ Name = 'a status without its analysis'; Case = 'status-analysis'; Expected = 'CompanionActiveBranchRequired' }
            @{ Name = 'a status with an error'; Case = 'status-error'; Expected = 'CompanionActiveBranchRequired' }
            @{ Name = 'a detached checkout'; Case = 'status-detached'; Expected = 'CompanionActiveBranchRequired' }
            @{ Name = 'an unborn branch'; Case = 'status-unborn'; Expected = 'CompanionActiveBranchRequired' }
        ) {
            $current = $Case -like 'status-*' -or $Case -like 'branch*'
            switch ($Case) {
                'yaml' { $script:yamlState = 'Missing' }
                'yaml-case' { $script:yamlState = 'ready' }
                'suite' { $script:suiteNames = @('Core', 'packer') }
                'container-suite' { $script:containerSuiteNames = @('Core', 'packer') }
                'branch' { $script:status.Data.Branch = 'develop' }
                'branch-release' { $script:status.Data.Branch = 'release/core-0.3.0' }
                'branch-case' { $script:status.Data.Branch = 'Companion/packer-work' }
                'status-outcome' { $script:status.Outcome = 'Failed' }
                'status-source' { $script:status.Completeness.Source = $false }
                'status-analysis' { $script:status.Completeness.Analysis = $false }
                'status-error' { $script:status.Error = @('unreadable') }
                'status-detached' { $script:status.Data.Detached = $true }
                'status-unborn' { $script:status.Data.Unborn = $true }
            }
            Use-QuietTestFunctionDouble -Module $script:companion -Doubles $script:install -Action {
                if ($Case -ceq 'switch') {
                    { Invoke-QuietScriptNewQuietCompanion -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits -NoGitBranch:$false -Confirm:$false } | Should -Throw $Expected
                } else {
                    $selection = if ($current) { @{ NoGitBranch = $true } } else { @{} }
                    { Invoke-QuietScriptNewQuietCompanion -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits @selection -Confirm:$false } | Should -Throw $Expected
                }
            }
            [IO.Directory]::Exists([IO.Path]::Combine($workspace.Root, 'src', 'Packer')) | Should -BeFalse
        }
    }

    It 'stops the installation at the first step that fails' {
        { Use-QuietTestNonTerminatingError -Module $script:companion -Command 'Get-QuietCompanionScriptRoot' -Action {
            Invoke-QuietScriptNewQuietCompanion -Name Packer -WorkspaceRoot $workspace.Root -NativeLicensePath $workspace.Credits -Confirm:$false } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
        [IO.Directory]::Exists([IO.Path]::Combine($workspace.Root, 'src', 'Packer')) | Should -BeFalse
    }

    Context 'publication' {
        BeforeEach {
            $script:target = [IO.Path]::Combine($TestDrive, 'publish-' + [guid]::NewGuid().ToString('N'))
            $script:stage = [IO.Path]::Combine($TestDrive, 'staged-' + [guid]::NewGuid().ToString('N'))
            $null = New-QuietTestFile ([IO.Path]::Combine($target, 'shared.txt')) 'original'
            $null = New-QuietTestFile ([IO.Path]::Combine($stage, 'shared.txt')) 'updated'
            $null = New-QuietTestFile ([IO.Path]::Combine($stage, 'src/Packer/module.txt')) 'new'
            $null = New-QuietTestFile ([IO.Path]::Combine($stage, 'fail.txt')) 'fail'
            $script:original = @{ 'shared.txt' = [IO.File]::ReadAllBytes([IO.Path]::Combine($target, 'shared.txt')) }
        }

        It 'installs new and replaced files through a temporary sibling' {
            & $script:companion { param($Target, $Stage, $Original) Publish-NewQuietCompanion $Target $Stage @('shared.txt', 'src/Packer/module.txt') $Original } $target $stage $original
            [IO.File]::ReadAllText([IO.Path]::Combine($target, 'shared.txt')) | Should -BeExactly 'updated'
            [IO.File]::ReadAllText([IO.Path]::Combine($target, 'src/Packer/module.txt')) | Should -BeExactly 'new'
            @(Get-ChildItem -LiteralPath $target -Filter '.quiet-companion-*' -Force).Count | Should -Be 0
        }

        It 'refuses an existing destination and a shared file that changed' {
            $null = New-QuietTestFile ([IO.Path]::Combine($target, 'fail.txt')) 'present'
            { & $script:companion { param($Target, $Stage, $Original) Publish-NewQuietCompanion $Target $Stage @('fail.txt') $Original } $target $stage $original } | Should -Throw 'CompanionDestinationExists: fail.txt'
            [IO.File]::WriteAllText([IO.Path]::Combine($target, 'shared.txt'), 'edited meanwhile')
            { & $script:companion { param($Target, $Stage, $Original) Publish-NewQuietCompanion $Target $Stage @('shared.txt') $Original } $target $stage $original } | Should -Throw 'CompanionWorkspaceChanged: shared.txt'
        }

        It 'restores a replaced file with its own installer when a later file fails' {
            $failure = { & $script:companion { param($Target, $Stage, $Original) Publish-NewQuietCompanion $Target $Stage @('shared.txt', 'not-staged.txt') $Original } $target $stage $original } | Should -Throw -PassThru
            $failure.Exception.Message | Should -Not -BeLike 'CompanionRollbackIncomplete*'
            [IO.File]::ReadAllText([IO.Path]::Combine($target, 'shared.txt')) | Should -BeExactly 'original'
        }

        It 'rolls back without touching a directory it could not create' {
            $null = New-QuietTestFile ([IO.Path]::Combine($target, 'src')) 'a file where the group directory goes'
            $failure = { & $script:companion { param($Target, $Stage, $Original) Publish-NewQuietCompanion $Target $Stage @('shared.txt', 'src/Packer/module.txt') $Original } $target $stage $original } | Should -Throw -PassThru
            $failure.Exception.Message | Should -Not -BeLike 'CompanionRollbackIncomplete*'
            [IO.File]::ReadAllText([IO.Path]::Combine($target, 'shared.txt')) | Should -BeExactly 'original'
        }

        It 'reports every rollback step that failed' {
            $script:installCalls = 0
            $doubles = @{ 'Install-NewCompanionFile' = { param($Path, $Bytes, $Replace)
                $script:installCalls++
                if ($Path.EndsWith('fail.txt')) { throw 'SimulatedWriteFailure' }
                if ($script:installCalls -gt 3) { throw 'SimulatedRestoreFailure' }
                [IO.File]::WriteAllBytes($Path, $Bytes)
                if ($Path.EndsWith('module.txt')) { [IO.File]::WriteAllText([IO.Path]::Combine([IO.Path]::GetDirectoryName($Path), 'left.txt'), 'blocks the directory removal') }
            } }
            Use-QuietTestFunctionDouble -Module $script:companion -Doubles $doubles -Action {
                { & $script:companion { param($Target, $Stage, $Original) Publish-NewQuietCompanion $Target $Stage @('shared.txt', 'src/Packer/module.txt', 'fail.txt') $Original } $target $stage $original } |
                    Should -Throw 'CompanionRollbackIncomplete: SimulatedWriteFailure | SimulatedRestoreFailure | *'
            }
        }
    }
}
