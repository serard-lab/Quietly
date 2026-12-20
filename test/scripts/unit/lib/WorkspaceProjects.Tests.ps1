#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $projectsModule = Import-QuietTestLibrary -Name 'WorkspaceProjects'

    # Writes one inert manifest under src/<Group>/<src|test>/<Name>; Quiet is the PrivateData.QuietCli body.
    function New-TestProjectManifest {
        param([string]$Root,[string]$Group,[string]$Name,[string[]]$Required=@(),[string[]]$Functions=@(),[string]$Quiet='')
        $category=if($Name.EndsWith('.Tests')){'test'}else{'src'}
        $directory=[IO.Path]::Combine($Root,'src',$Group,$category,$Name)
        [void][IO.Directory]::CreateDirectory($directory)
        $requiredText=($Required|ForEach-Object {"'$_'"}) -join ','
        $functionText=($Functions|ForEach-Object {"'$_'"}) -join ','
        $text=@"
@{
    RootModule = '$Name.psm1'
    ModuleVersion = '1.0.0'
    GUID = '$([guid]::NewGuid().ToString())'
    RequiredModules = @($requiredText)
    FunctionsToExport = @($functionText)
    PrivateData = @{ QuietCli = @{ $Quiet } }
}
"@
        [IO.File]::WriteAllText([IO.Path]::Combine($directory,$Name+'.psd1'),$text,[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText([IO.Path]::Combine($directory,$Name+'.psm1'),'',[Text.UTF8Encoding]::new($false))
    }

    # Standard workspace: Core (publishable) and Git (not publishable), each with its test companion.
    function New-TestWorkspaceProjects {
        param([string]$Root)
        New-TestProjectManifest $Root 'Core' 'Quietly' -Quiet "Publishable = `$true; PackageName = 'Quietly'; TestsModule = 'Quietly.Tests'"
        New-TestProjectManifest $Root 'Core' 'Quietly.Tests' -Required @('Quietly') -Functions @('Invoke-QuietCoreTests') -Quiet "BuildProjects = @(@{ Project = 'fixture/QuietCli.Fixture.csproj'; Outputs = @{ 'net11.0' = 'out' } })"
        New-TestProjectManifest $Root 'Git' 'Quietly.Git' -Required @('Quietly') -Quiet "Publishable = `$false; TestsModule = 'Quietly.Git.Tests'"
        New-TestProjectManifest $Root 'Git' 'Quietly.Git.Tests' -Required @('Quietly.Git') -Functions @('Invoke-QuietGitTests')
    }

    function New-TestRoot {
        $root = [IO.Path]::Combine($TestDrive,'projects-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($root)
        $root
    }
}

Describe 'Get-QuietWorkspaceBuildSelection' {
    BeforeEach {
        $script:root = New-TestRoot
        New-TestWorkspaceProjects $script:root
    }

    It 'selects every project for the All suite' {
        $names = @(& $projectsModule { param($r) Get-QuietWorkspaceBuildSelection $r -Suite All } $script:root)
        $names | Should -Contain 'Quietly'
        $names | Should -Contain 'Quietly.Git.Tests'
    }

    It 'selects a suite test project with its transitive manifest dependencies only' {
        $names = @(& $projectsModule { param($r) Get-QuietWorkspaceBuildSelection $r -Suite Git } $script:root)
        $names | Should -Contain 'Quietly.Git.Tests'
        $names | Should -Contain 'Quietly.Git'
        $names | Should -Contain 'Quietly'
        $names | Should -Not -Contain 'Quietly.Tests'
    }

    It 'selects explicit modules and their dependencies' {
        $names = @(& $projectsModule { param($r,$m) Get-QuietWorkspaceBuildSelection $r -Module $m } $script:root @('Quietly.Git.Tests'))
        $names | Should -Contain 'Quietly'
        $names | Should -Not -Contain 'Quietly.Tests'
    }

    It 'fails when a selected module has no manifest' {
        { & $projectsModule { param($r,$m) Get-QuietWorkspaceBuildSelection $r -Module $m } $script:root @('Quietly.Missing.Tests') } |
            Should -Throw '*WorkspaceBuildModuleMissing*'
    }
}

Describe 'Get-QuietWorkspaceDotNetHost' {
    BeforeEach {
        $script:root = New-TestRoot
        New-TestWorkspaceProjects $script:root
        [IO.File]::WriteAllText([IO.Path]::Combine($script:root,'global.json'),'{"sdk":{"version":"11.0.100"}}',[Text.UTF8Encoding]::new($false))
    }

    It 'returns nothing without a global.json pin' {
        Remove-Item -LiteralPath ([IO.Path]::Combine($script:root,'global.json'))
        @(& $projectsModule { param($r) Get-QuietWorkspaceDotNetHost $r } $script:root).Count | Should -Be 0
    }

    It 'rejects an SDK pin that is not a plain version' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:root,'global.json'),'{"sdk":{"version":"10.0/../x"}}')
        { & $projectsModule { param($r) Get-QuietWorkspaceDotNetHost $r } $script:root } | Should -Throw '*WorkspaceSdkVersionInvalid*'
    }

    It 'returns nothing when the pinned SDK has no installation receipt' {
        $sdkDirectory = [IO.Path]::Combine($script:root,'.dotnet','11.0.100')
        [void][IO.Directory]::CreateDirectory($sdkDirectory)
        [IO.File]::WriteAllText([IO.Path]::Combine($sdkDirectory,'dotnet'),'')
        @(& $projectsModule { param($r) Get-QuietWorkspaceDotNetHost $r } $script:root).Count | Should -Be 0
    }

    It 'returns the host when the receipt, runtime and fixture framework match' {
        $sdkDirectory = [IO.Path]::Combine($script:root,'.dotnet','11.0.100')
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($sdkDirectory,'shared','Microsoft.NETCore.App','11.0.0'))
        $hostName = if ($IsWindows) { 'dotnet.exe' } else { 'dotnet' }
        [IO.File]::WriteAllText([IO.Path]::Combine($sdkDirectory,$hostName),'')
        $rid = [Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        [IO.File]::WriteAllText([IO.Path]::Combine($sdkDirectory,'frenchexdev-install.json'),(@{SdkVersion='11.0.100';Rid=$rid}|ConvertTo-Json),[Text.UTF8Encoding]::new($false))

        $selected = & $projectsModule { param($r) Get-QuietWorkspaceDotNetHost $r } $script:root
        $selected.SdkVersion | Should -BeExactly '11.0.100'
        $selected.FixtureFramework | Should -BeExactly 'net11.0'
        [IO.Path]::GetFullPath($selected.Path) | Should -BeExactly ([IO.Path]::GetFullPath([IO.Path]::Combine($sdkDirectory,$hostName)))
    }

    It 'returns nothing when the receipt was made for another runtime identifier' {
        $sdkDirectory = [IO.Path]::Combine($script:root,'.dotnet','11.0.100')
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($sdkDirectory,'shared','Microsoft.NETCore.App','11.0.0'))
        [IO.File]::WriteAllText([IO.Path]::Combine($sdkDirectory,'dotnet'),'')
        [IO.File]::WriteAllText([IO.Path]::Combine($sdkDirectory,'frenchexdev-install.json'),(@{SdkVersion='11.0.100';Rid='other-rid'}|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
        @(& $projectsModule { param($r) Get-QuietWorkspaceDotNetHost $r } $script:root).Count | Should -Be 0
    }
}

Describe 'Get-QuietWorkspaceTestSuites' {
    BeforeEach {
        $script:root = New-TestRoot
        New-TestWorkspaceProjects $script:root
    }

    It 'maps each product to its declared test companion and runner' {
        $suites = @(& $projectsModule { param($r) Get-QuietWorkspaceTestSuites $r } $script:root)
        ($suites | Where-Object Name -EQ 'Git').Command | Should -BeExactly 'Invoke-QuietGitTests'
        ($suites | Where-Object Name -EQ 'Git').TestsModule | Should -BeExactly 'Quietly.Git.Tests'
        ($suites | Where-Object Name -EQ 'Core').Command | Should -BeExactly 'Invoke-QuietCoreTests'
    }

    It 'rejects a product without a declared test companion' {
        New-TestProjectManifest $script:root 'Vagrant' 'Quietly.Vagrant'
        { & $projectsModule { param($r) Get-QuietWorkspaceTestSuites $r } $script:root } | Should -Throw '*WorkspaceTestModuleUndeclared: Quietly.Vagrant*'
    }

    It 'rejects a runner that the test companion does not export' {
        New-TestProjectManifest $script:root 'Vagrant' 'Quietly.Vagrant' -Quiet "TestsModule = 'Quietly.Vagrant.Tests'"
        New-TestProjectManifest $script:root 'Vagrant' 'Quietly.Vagrant.Tests' -Required @('Quietly.Vagrant') -Functions @('Something-Else')
        { & $projectsModule { param($r) Get-QuietWorkspaceTestSuites $r } $script:root } | Should -Throw '*WorkspaceTestRunnerNotExported: Invoke-QuietVagrantTests*'
    }
}

Describe 'Get-QuietWorkspacePackages' {
    BeforeEach {
        $script:root = New-TestRoot
        New-TestWorkspaceProjects $script:root
    }

    It 'classifies each project with an explicit publication reason' {
        $packages = @(& $projectsModule { param($r) Get-QuietWorkspacePackages -WorkspaceRoot $r } $script:root)
        ($packages | Where-Object Name -EQ 'Quietly').Reason | Should -BeExactly 'ExplicitlyPublishable'
        ($packages | Where-Object Name -EQ 'Quietly.Git').Reason | Should -BeExactly 'PublicationDisabled'
        ($packages | Where-Object Name -EQ 'Quietly.Git.Tests').Reason | Should -BeExactly 'TestProject'
    }

    It 'denies publication of a business module without a declaration' {
        New-TestProjectManifest $script:root 'Vagrant' 'Quietly.Vagrant'
        $package = @(& $projectsModule { param($r) Get-QuietWorkspacePackages -WorkspaceRoot $r } $script:root) | Where-Object Name -EQ 'Quietly.Vagrant'
        $package.Publishable | Should -BeFalse
        $package.Reason | Should -BeExactly 'PublicationNotDeclared'
    }

    It 'filters to publishable or non-publishable packages' {
        $publishable = @(& $projectsModule { param($r) Get-QuietWorkspacePackages -WorkspaceRoot $r -Publishable } $script:root)
        $publishable.Name | Should -Be @('Quietly')

        $excluded = @(& $projectsModule { param($r) Get-QuietWorkspacePackages -WorkspaceRoot $r -NonPublishable } $script:root)
        $excluded.Name | Should -Not -Contain 'Quietly'
        $excluded.Name | Should -Contain 'Quietly.Tests'
    }

    It 'rejects the two filters together' {
        { & $projectsModule { param($r) Get-QuietWorkspacePackages -WorkspaceRoot $r -Publishable -NonPublishable } $script:root } | Should -Throw '*WorkspacePackageFiltersAreExclusive*'
    }

    It 'rejects a non-boolean publication flag' {
        New-TestProjectManifest $script:root 'Vagrant' 'Quietly.Vagrant' -Quiet "Publishable = 'yes'"
        { & $projectsModule { param($r) Get-QuietWorkspacePackages -WorkspaceRoot $r } $script:root } | Should -Throw '*WorkspacePublishableMustBeBoolean: Quietly.Vagrant*'
    }

    It 'rejects a package name that is not a publishable identifier' {
        New-TestProjectManifest $script:root 'Vagrant' 'Quietly.Vagrant' -Quiet "Publishable = `$false; PackageName = 'bad name'"
        { & $projectsModule { param($r) Get-QuietWorkspacePackages -WorkspaceRoot $r } $script:root } | Should -Throw '*WorkspacePackageNameInvalid*'
    }
}

Describe 'Get-QuietWorkspaceSuiteNames and New-QuietWorkspaceSuiteParameter' {
    BeforeEach {
        $script:root = New-TestRoot
        New-TestWorkspaceProjects $script:root
    }

    It 'lists the discovered suites with the host orchestration modes' {
        $names = @(& $projectsModule { param($r) Get-QuietWorkspaceSuiteNames $r } $script:root)
        $names | Should -Contain 'Core'
        $names | Should -Contain 'Git'
        $names | Should -Contain 'All'
        $names | Should -Contain 'RealStatus'
    }

    It 'omits host-only modes from the container scope' {
        $names = @(& $projectsModule { param($r) Get-QuietWorkspaceSuiteNames $r -Scope Container } $script:root)
        $names | Should -Contain 'All'
        $names | Should -Not -Contain 'RealStatus'
    }

    It 'rejects a product whose suite name collides with an orchestration mode' {
        New-TestProjectManifest $script:root 'All' 'Quietly.All' -Quiet "TestsModule = 'Quietly.All.Tests'"
        New-TestProjectManifest $script:root 'All' 'Quietly.All.Tests' -Required @('Quietly.All') -Functions @('Invoke-QuietAllTests')
        { & $projectsModule { param($r) Get-QuietWorkspaceSuiteNames $r } $script:root } | Should -Throw '*WorkspaceSuiteNameConflict: All*'
    }

    It 'builds a Suite parameter whose ValidateSet is the same list' {
        $dictionary = & $projectsModule { param($r) New-QuietWorkspaceSuiteParameter $r } $script:root
        $parameter = $dictionary['Suite']
        $parameter.ParameterType | Should -Be ([string])
        $valid = @($parameter.Attributes | Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] })[0].ValidValues
        $valid | Should -Contain 'Git'
        $valid | Should -Contain 'All'
    }
}

Describe 'Get-QuietWorkspaceSuiteSelection' {
    BeforeEach {
        $script:root = New-TestRoot
        New-TestWorkspaceProjects $script:root
    }

    It 'expands All to every discovered suite' {
        $selected = @(& $projectsModule { param($r) Get-QuietWorkspaceSuiteSelection $r } $script:root)
        @($selected.Name) | Should -Be @('Core','Git')
    }

    It 'selects one named suite with its project and command' {
        $selected = @(& $projectsModule { param($r) Get-QuietWorkspaceSuiteSelection $r -Suite Git } $script:root)
        $selected.Count | Should -Be 1
        $selected[0].Command | Should -BeExactly 'Invoke-QuietGitTests'
        $selected[0].TestsModule | Should -BeExactly 'Quietly.Git.Tests'
    }

    It 'rejects an unknown suite' {
        { & $projectsModule { param($r) Get-QuietWorkspaceSuiteSelection $r -Suite Nope } $script:root } | Should -Throw '*WorkspaceCompanionSuiteUnknown: Nope*'
    }
}

Describe 'Get-QuietWorkspaceProjects refusals' {
    BeforeAll {
        # Directory links need no privilege as junctions on Windows; other hosts use symbolic links.
        function New-TestDirectoryLink {
            param([string]$Path,[string]$Target)
            [void][IO.Directory]::CreateDirectory($Target)
            $type = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
            $null = New-Item -ItemType $type -Path $Path -Target $Target
        }
    }

    BeforeEach {
        $script:root = New-TestRoot
    }

    It 'rejects a linked src directory' {
        New-TestDirectoryLink ([IO.Path]::Combine($script:root,'src')) ([IO.Path]::Combine($TestDrive,'elsewhere-'+[guid]::NewGuid().ToString('N')))
        { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw '*WorkspaceProjectLinkRejected*'
    }

    It 'rejects a linked group directory' {
        $target = [IO.Path]::Combine($TestDrive,'group-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($target,'src'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'src'))
        New-TestDirectoryLink ([IO.Path]::Combine($script:root,'src','Git')) $target
        { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw '*WorkspaceProjectLinkRejected*'
    }

    It 'rejects a linked project directory and ignores other directories' {
        New-TestWorkspaceProjects $script:root
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'src','Git','src','notes'))
        @(& $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root).Count | Should -Be 4
        New-TestDirectoryLink ([IO.Path]::Combine($script:root,'src','Git','src','Quietly.Linked')) ([IO.Path]::Combine($TestDrive,'linked-'+[guid]::NewGuid().ToString('N')))
        { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw '*WorkspaceProjectLinkRejected*'
    }

    It 'rejects two projects with the same name' {
        New-TestWorkspaceProjects $script:root
        $duplicate = [IO.Path]::Combine($script:root,'Quietly')
        [void][IO.Directory]::CreateDirectory($duplicate)
        [IO.File]::WriteAllText([IO.Path]::Combine($duplicate,'Quietly.psd1'),"@{ ModuleVersion = '1.0.0' }")
        { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw '*WorkspaceProjectNameCollision*'
    }

    It 'rejects a project directory without its manifest' {
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'src','Core','src','Quietly'))
        { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw '*ProjectManifestMissing: Quietly*'
    }

    It 'rejects a linked manifest' {
        New-TestWorkspaceProjects $script:root
        $linked = @{ 'Get-Item' = { param([string]$LiteralPath)
            if ($LiteralPath.EndsWith('.psd1')) { return [pscustomobject]@{ Attributes = [IO.FileAttributes]::ReparsePoint } }
            Microsoft.PowerShell.Management\Get-Item -LiteralPath $LiteralPath } }
        Use-QuietTestFunctionDouble -Module $projectsModule -Doubles $linked -Action {
            { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw '*WorkspaceProjectLinkRejected*'
        }
    }

    It 'rejects an invalid declared solution group' {
        New-TestProjectManifest $script:root 'Core' 'Quietly' -Quiet "SolutionGroup = 'bad-group'"
        { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw '*WorkspaceSolutionGroupInvalid*'
    }

    It 'rejects a project whose declared group differs from its directory' {
        New-TestProjectManifest $script:root 'Core' 'Quietly' -Quiet "SolutionGroup = 'Other'"
        { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw '*WorkspaceProjectCategoryMismatch: src/Core/src/Quietly*'
    }

    It 'reads manifests without importing their modules and skips directories outside a group' {
        New-TestWorkspaceProjects $script:root
        foreach($module in @(Get-ChildItem -LiteralPath $script:root -Recurse -Filter '*.psm1' -File)){[IO.File]::WriteAllText($module.FullName,"throw 'DiscoveryMustNotImportModules'",[Text.UTF8Encoding]::new($false))}
        $hidden=[IO.Path]::Combine($script:root,'artifacts','Quietly.Hidden')
        [void][IO.Directory]::CreateDirectory($hidden)
        [IO.File]::WriteAllText([IO.Path]::Combine($hidden,'Quietly.Hidden.psd1'),"@{ ModuleVersion = '1.0.0' }",[Text.UTF8Encoding]::new($false))
        $names=@(& $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root).Name
        $names | Should -Be @('Quietly','Quietly.Tests','Quietly.Git','Quietly.Git.Tests')
    }

    It 'rejects a manifest that <Label>' -ForEach @(
        @{ Label='is empty'; Text='' }
        @{ Label='is truncated'; Text='@{' }
        @{ Label='would run a subexpression'; Text="@{ RequiredModules = `$(throw 'must not execute') }" }
        @{ Label='would call a method'; Text="@{ PrivateData = [IO.File]::ReadAllText('absent') }" }
    ) {
        New-TestWorkspaceProjects $script:root
        [IO.File]::WriteAllText([IO.Path]::Combine($script:root,'src','Git','src','Quietly.Git','Quietly.Git.psd1'),$Text,[Text.UTF8Encoding]::new($false))
        { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw
    }

    It 'rejects a manifest that is not valid UTF-8' {
        New-TestWorkspaceProjects $script:root
        [IO.File]::WriteAllBytes([IO.Path]::Combine($script:root,'src','Git','src','Quietly.Git','Quietly.Git.psd1'),[byte[]]@(255))
        { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw
    }

    It 'rejects a dependency cycle' {
        New-TestProjectManifest $script:root 'Core' 'Quietly' -Required @('Quietly.Git')
        New-TestProjectManifest $script:root 'Git' 'Quietly.Git' -Required @('Quietly')
        { & $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $script:root } | Should -Throw '*WorkspaceProjectDependencyCycle*'
    }
}

Describe 'Get-QuietWorkspaceBuildProjects' {
    BeforeAll {
        # One Tool project declaring Declarations, with its csproj files written under the project directory.
        function New-TestBuildWorkspace {
            param([string]$Declarations,[hashtable]$Projects=@{})
            $root = New-TestRoot
            New-TestProjectManifest $root 'Tool' 'Quietly.Tool' -Quiet "BuildProjects = @($Declarations)"
            $directory = [IO.Path]::Combine($root,'src','Tool','src','Quietly.Tool')
            foreach ($name in $Projects.Keys) {
                $path = [IO.Path]::Combine($directory,$name)
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
                [IO.File]::WriteAllText($path,$Projects[$name],[Text.UTF8Encoding]::new($false))
            }
            $root
        }
        $script:csproj = '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFrameworks>net11.0;net8.0</TargetFrameworks></PropertyGroup></Project>'
    }

    It 'returns each declared output and skips a manifest without private data' {
        $root = New-TestBuildWorkspace "@{ Project = 'a/A.csproj'; Outputs = @{ 'net11.0' = 'lib/net11.0'; 'net8.0' = 'lib/net8.0' } }" @{ 'a/A.csproj' = $script:csproj }
        $bare = [IO.Path]::Combine($root,'src','Bare','src','Quietly.Bare')
        [void][IO.Directory]::CreateDirectory($bare)
        [IO.File]::WriteAllText([IO.Path]::Combine($bare,'Quietly.Bare.psd1'),"@{ ModuleVersion = '1.0.0' }")
        $outputs = @(& $projectsModule { param($r) Get-QuietWorkspaceBuildProjects $r } $root)
        $outputs.TargetFramework | Should -Be @('net11.0','net8.0')
        $outputs[0].Output | Should -BeExactly 'src/Tool/src/Quietly.Tool/lib/net11.0'
        $outputs[0].Project | Should -BeExactly 'src/Tool/src/Quietly.Tool/a/A.csproj'
    }

    It 'refuses <Name>' -ForEach @(
        @{ Name='a declaration without outputs'; Declarations="@{ Project = 'A.csproj' }"; Expected='WorkspaceBuildDeclarationInvalid*' }
        @{ Name='a project path that climbs'; Declarations="@{ Project = '../A.csproj'; Outputs = @{ 'net11.0' = 'lib/x' } }"; Expected='WorkspaceBuildProjectPathInvalid*' }
        @{ Name='a missing project'; Declarations="@{ Project = 'Missing.csproj'; Outputs = @{ 'net11.0' = 'lib/x' } }"; Expected='WorkspaceBuildProjectMissing: Missing.csproj' }
        @{ Name='a document type declaration'; Declarations="@{ Project = 'A.csproj'; Outputs = @{ 'net11.0' = 'lib/x' } }"; Text='<!DOCTYPE x><Project />'; Expected='WorkspaceBuildDtdRejected' }
        @{ Name='a framework that is not netN.N'; Declarations="@{ Project = 'A.csproj'; Outputs = @{ 'netstandard2.0' = 'lib/x' } }"; Expected='WorkspaceBuildFrameworkInvalid*' }
        @{ Name='a framework the project does not target'; Declarations="@{ Project = 'A.csproj'; Outputs = @{ 'net9.0' = 'lib/x' } }"; Expected='WorkspaceBuildFrameworkNotDeclared*' }
        @{ Name='an output outside lib'; Declarations="@{ Project = 'A.csproj'; Outputs = @{ 'net11.0' = 'out' } }"; Expected='WorkspaceBuildOutputPathInvalid*' }
        @{ Name='one output for two projects'; Declarations="@{ Project = 'A.csproj'; Outputs = @{ 'net11.0' = 'lib/x' } },@{ Project = 'B.csproj'; Outputs = @{ 'net11.0' = 'lib/x' } }"; Expected='WorkspaceBuildOutputCollision*' }
        @{ Name='nested outputs'; Declarations="@{ Project = 'A.csproj'; Outputs = @{ 'net11.0' = 'lib/x' } },@{ Project = 'B.csproj'; Outputs = @{ 'net11.0' = 'lib/x/y' } }"; Expected='WorkspaceBuildOutputCollision*' }
    ) {
        $text = if ($Text) { $Text } else { $script:csproj }
        $root = New-TestBuildWorkspace $Declarations @{ 'A.csproj' = $text; 'B.csproj' = $script:csproj }
        { & $projectsModule { param($r) Get-QuietWorkspaceBuildProjects $r } $root } | Should -Throw ('*'+$Expected)
    }

    It 'refuses <Name>' -ForEach @(
        @{ Name='a framework in another case'; Outputs="@{ 'NET11.0' = 'lib/x' }" }
        @{ Name='an output that climbs out of lib'; Outputs="@{ 'net11.0' = 'lib/../escape' }" }
        @{ Name='an absolute output'; Outputs="@{ 'net11.0' = 'C:/escape' }" }
        @{ Name='an empty output table'; Outputs='@{}' }
        @{ Name='an unexpected key'; Outputs="@{ 'net11.0' = 'lib/x' }; Unexpected = 1" }
        @{ Name='one output for two frameworks'; Outputs="@{ 'net11.0' = 'lib/same'; 'net8.0' = 'lib/same' }" }
        @{ Name='nested outputs of one project'; Outputs="@{ 'net11.0' = 'lib/parent'; 'net8.0' = 'lib/parent/child' }" }
    ) {
        $root = New-TestBuildWorkspace "@{ Project = 'A.csproj'; Outputs = $Outputs }" @{ 'A.csproj' = $script:csproj }
        { & $projectsModule { param($r) Get-QuietWorkspaceBuildProjects $r } $root } | Should -Throw '*WorkspaceBuild*'
    }

    It 'refuses a declaration that is not a table' {
        $root = New-TestBuildWorkspace "'garbage'" @{ 'A.csproj' = $script:csproj }
        { & $projectsModule { param($r) Get-QuietWorkspaceBuildProjects $r } $root } | Should -Throw '*WorkspaceBuild*'
    }

    It 'refuses a linked project file and a path that leaves the package' {
        $root = New-TestBuildWorkspace "@{ Project = 'A.csproj'; Outputs = @{ 'net11.0' = 'lib/x' } }" @{ 'A.csproj' = $script:csproj }
        $linked = @{ 'Get-Item' = { param([string]$LiteralPath)
            if ($LiteralPath.EndsWith('.csproj')) { return [pscustomobject]@{ FullName = $LiteralPath; Attributes = [IO.FileAttributes]::ReparsePoint } }
            Microsoft.PowerShell.Management\Get-Item -LiteralPath $LiteralPath } }
        Use-QuietTestFunctionDouble -Module $projectsModule -Doubles $linked -Action {
            { & $projectsModule { param($r) Get-QuietWorkspaceBuildProjects $r } $root } | Should -Throw '*WorkspaceBuildLinkRejected*'
        }
        $escaped = @{ 'Get-Item' = { param([string]$LiteralPath)
            # A directory without a parent: strict mode refuses to read a member that the double leaves out.
            if ($LiteralPath.EndsWith('.csproj')) { return [pscustomobject]@{ FullName = $LiteralPath; Attributes = [IO.FileAttributes]::Normal; Parent = $null } }
            Microsoft.PowerShell.Management\Get-Item -LiteralPath $LiteralPath } }
        Use-QuietTestFunctionDouble -Module $projectsModule -Doubles $escaped -Action {
            { & $projectsModule { param($r) Get-QuietWorkspaceBuildProjects $r } $root } | Should -Throw '*WorkspaceBuildPathEscapedPackage*'
        }
    }
}

Describe 'Get-QuietWorkspaceDotNetHost fixture declarations' {
    BeforeEach {
        $script:root = New-TestRoot
        New-TestWorkspaceProjects $script:root
        [IO.File]::WriteAllText([IO.Path]::Combine($script:root,'global.json'),'{"sdk":{"version":"11.0.100"}}',[Text.UTF8Encoding]::new($false))
        $script:sdkDirectory = [IO.Path]::Combine($script:root,'.dotnet','11.0.100')
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:sdkDirectory,'shared','Microsoft.NETCore.App','11.0.1'))
        foreach ($name in 'dotnet','dotnet.exe') { [IO.File]::WriteAllText([IO.Path]::Combine($script:sdkDirectory,$name),'') }
        $rid = [Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        [IO.File]::WriteAllText([IO.Path]::Combine($script:sdkDirectory,'frenchexdev-install.json'),(@{SdkVersion='11.0.100';Rid=$rid}|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
    }

    It 'names the host dotnet outside Windows' {
        $selected = Invoke-QuietTestAsPlatform -Module $projectsModule -Platform Linux -ScriptBlock { & $projectsModule { param($r) Get-QuietWorkspaceDotNetHost $r } $script:root }
        [IO.Path]::GetFileName($selected.Path) | Should -BeExactly 'dotnet'
    }

    It 'rejects a fixture with <Name>' -ForEach @(
        @{ Name='two output frameworks'; Outputs="@{ 'net11.0' = 'lib/a'; 'net8.0' = 'lib/b' }"; Expected='WorkspaceFixtureFrameworkAmbiguous' }
        @{ Name='a framework that is not netN.N'; Outputs="@{ 'netstandard2.0' = 'lib/a' }"; Expected='WorkspaceFixtureFrameworkInvalid' }
    ) {
        New-TestProjectManifest $script:root 'Core' 'Quietly.Tests' -Required @('Quietly') -Functions @('Invoke-QuietCoreTests') -Quiet "BuildProjects = @(@{ Project = 'fixture/QuietCli.Fixture.csproj'; Outputs = $Outputs })"
        { & $projectsModule { param($r) Get-QuietWorkspaceDotNetHost $r } $script:root } | Should -Throw ('*'+$Expected+'*')
    }
}

Describe 'Workspace selections with a companion catalogue' {
    BeforeAll {
        # Catalogue doubles: Core and Git are companions; Smoke runs from Core tests, Extra and Lost have no project.
        function New-TestCatalogue {
            param([string[]]$Companions=@('Core','Git'),[string[]]$Suites=@('Core','Git','Smoke','Extra'))
            $entries = @{
                Core = [pscustomobject]@{ Name='Core'; Group='Core'; TestsModule='Quietly.Tests'; Command='Invoke-QuietCoreTests'; TestsManifest='core.psd1' }
                Git = [pscustomobject]@{ Name='Git'; Group='Git'; TestsModule='Quietly.Git.Tests'; Command='Invoke-QuietGitTests'; TestsManifest='git.psd1' }
                Smoke = [pscustomobject]@{ Name='Smoke'; Group='Core'; TestsModule='Quietly.Tests'; Command='Invoke-QuietSmokeTests'; TestsManifest='core.psd1' }
                Extra = [pscustomobject]@{ Name='Extra'; Group='Git'; TestsModule='Quietly.Extra.Tests'; Command='Invoke-QuietExtraTests'; TestsManifest='extra.psd1' }
                Lost = [pscustomobject]@{ Name='Lost'; Group='Nope'; TestsModule='Quietly.Lost.Tests'; Command='Invoke-QuietLostTests'; TestsManifest='lost.psd1' }
            }
            $ordered = [ordered]@{}
            foreach ($name in $Suites) { $ordered[$name] = $entries[$name] }
            [pscustomobject]@{ Companions = [Collections.Generic.List[string]]$Companions; Suites = $ordered }
        }
    }

    BeforeEach {
        $script:root = New-TestRoot
        New-TestWorkspaceProjects $script:root
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'build'))
        [IO.File]::WriteAllText([IO.Path]::Combine($script:root,'build','companions.yaml'),'')
        $script:catalogue = New-TestCatalogue
        $script:selected = @('Core','Git','Smoke','Extra')
        $script:doubles = @{
            'Read-QuietCiCompanions' = { $script:catalogue }
            'Resolve-QuietCiCompanions' = { [pscustomobject]@{ Selected = $script:selected } }
            'Get-QuietCompanions' = { @('Git','Vagrant') }
        }
    }

    It 'builds a catalogued suite from its declared test modules' {
        $script:selected = @('Git')
        Use-QuietTestFunctionDouble -Module $projectsModule -Doubles $script:doubles -Action {
            $names = @(& $projectsModule { param($r) Get-QuietWorkspaceBuildSelection $r -Suite Git } $script:root)
            $names | Should -Contain 'Quietly.Git.Tests'
            $names | Should -Not -Contain 'Quietly.Tests'
            $script:catalogue = New-TestCatalogue -Companions @('Git') -Suites @('Git')
            $core = @(& $projectsModule { param($r) Get-QuietWorkspaceBuildSelection $r -Suite Core } $script:root)
            $core | Should -Contain 'Quietly.Tests'
        }
    }

    It 'lists catalogued suites and companions without duplicates' {
        Use-QuietTestFunctionDouble -Module $projectsModule -Doubles $script:doubles -Action {
            $names = @(& $projectsModule { param($r) Get-QuietWorkspaceSuiteNames $r } $script:root)
            @($names | Where-Object { $_ -ceq 'Git' }).Count | Should -Be 1
            $names | Should -Contain 'Vagrant'
            $names | Should -Contain 'Smoke'
        }
    }

    It 'maps each selected suite to its owning project' {
        Use-QuietTestFunctionDouble -Module $projectsModule -Doubles $script:doubles -Action {
            $selection = @(& $projectsModule { param($r) Get-QuietWorkspaceSuiteSelection $r } $script:root)
            @($selection.Name) | Should -Be @('Core','Git','Smoke','Extra')
            $selection[1].Project | Should -BeExactly 'Quietly.Git'
            $selection[2].Project | Should -BeExactly 'Quietly.Tests'
            $selection[3].ProjectDirectory | Should -BeExactly $selection[1].ProjectDirectory
            $selection[3].Command | Should -BeExactly 'Invoke-QuietExtraTests'
        }
    }

    It 'rejects a selected suite without an owning project' {
        $script:catalogue = New-TestCatalogue -Suites @('Core','Git','Lost')
        $script:selected = @('Lost')
        Use-QuietTestFunctionDouble -Module $projectsModule -Doubles $script:doubles -Action {
            { & $projectsModule { param($r) Get-QuietWorkspaceSuiteSelection $r -Suite Lost } $script:root } | Should -Throw '*WorkspaceSuiteProjectMissing: Quietly.Lost.Tests*'
        }
    }

    It 'rejects an owned suite that the catalogue does not qualify' {
        $script:catalogue = New-TestCatalogue -Companions @('Core') -Suites @('Core','Git')
        Use-QuietTestFunctionDouble -Module $projectsModule -Doubles $script:doubles -Action {
            { & $projectsModule { param($r) Get-QuietWorkspaceSuiteSelection $r } $script:root } | Should -Throw '*WorkspaceCompanionQualificationUndeclared: Git*'
        }
    }
}

Describe 'Workspace selections without a catalogue' {
    BeforeEach {
        $script:root = New-TestRoot
        New-TestWorkspaceProjects $script:root
    }

    It 'builds focused Core modes from the Core tests' {
        $names = @(& $projectsModule { param($r) Get-QuietWorkspaceBuildSelection $r -Suite Import } $script:root)
        $names | Should -Be @('Quietly','Quietly.Tests')
    }

    It 'visits a shared dependency once' {
        $names = @(& $projectsModule { param($r,$m) Get-QuietWorkspaceBuildSelection $r -Module $m } $script:root @('Quietly.Git.Tests','Quietly.Tests'))
        $names.Count | Should -Be 4
    }

    It 'rejects a test companion that does not depend on its product' {
        New-TestProjectManifest $script:root 'Vagrant' 'Quietly.Vagrant' -Quiet "TestsModule = 'Quietly.Vagrant.Tests'"
        New-TestProjectManifest $script:root 'Vagrant' 'Quietly.Vagrant.Tests' -Functions @('Invoke-QuietVagrantTests')
        { & $projectsModule { param($r) Get-QuietWorkspaceTestSuites $r } $script:root } | Should -Throw '*WorkspaceTestModuleInvalid: Quietly.Vagrant*'
    }

    It 'uses a declared catalogue runner and accepts a companion without private data' {
        New-TestProjectManifest $script:root 'Vagrant' 'Quietly.Vagrant' -Quiet "TestsModule = 'Quietly.Vagrant.Tests'"
        New-TestProjectManifest $script:root 'Vagrant' 'Quietly.Vagrant.Tests' -Required @('Quietly.Vagrant') -Functions @('Invoke-VagrantCatalogue') -Quiet "TestCatalogue = @{ Runner = 'Invoke-VagrantCatalogue' }"
        $gitTests = [IO.Path]::Combine($script:root,'src','Git','test','Quietly.Git.Tests','Quietly.Git.Tests.psd1')
        [IO.File]::WriteAllText($gitTests,"@{ ModuleVersion = '1.0.0'; RequiredModules = @('Quietly.Git'); FunctionsToExport = @('Invoke-QuietGitTests') }")
        $suites = @(& $projectsModule { param($r) Get-QuietWorkspaceTestSuites $r } $script:root)
        ($suites | Where-Object Name -EQ 'Vagrant').Command | Should -BeExactly 'Invoke-VagrantCatalogue'
        ($suites | Where-Object Name -EQ 'Git').Command | Should -BeExactly 'Invoke-QuietGitTests'
        $package = @(& $projectsModule { param($r) Get-QuietWorkspacePackages -WorkspaceRoot $r } $script:root) | Where-Object Name -EQ 'Quietly.Git.Tests'
        $package.Reason | Should -BeExactly 'TestProject'
    }
}

Describe 'Get-QuietWorkspaceProjects order' {
    It 'lists a project after its dependencies even when its directory comes first' {
        $root = New-TestRoot
        New-TestWorkspaceProjects $root
        New-TestProjectManifest $root 'Alpha' 'Quietly.Alpha' -Required @('Quietly.Git')
        $names = @(& $projectsModule { param($r) Get-QuietWorkspaceProjects $r } $root).Name
        $names | Should -Be @('Quietly','Quietly.Tests','Quietly.Git','Quietly.Git.Tests','Quietly.Alpha')
    }
}
