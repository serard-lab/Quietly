#requires -Version 7.6

BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $module = Import-QuietTestLibrary -Name ContainerInputs
}

Describe 'Container group script inputs' {
    It 'copies only existing declared group directories once' {
        $root = [IO.Path]::Combine($TestDrive, 'workspace')
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'src/Git/scripts/Export-Reference.ps1')) '# fixture'
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'src/Core/scripts')) '# file, not a directory'
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'src/Unregistered/scripts/Ignored.ps1')) '# undiscovered group'
        $projects = @('Git', 'Core', 'Git', 'Vagrant') | ForEach-Object { [pscustomobject]@{ SolutionGroup = $_ } }
        $paths = @(& $module {
            param($workspace, $discoveredProjects)
            Get-QuietContainerGroupScripts -WorkspaceRoot $workspace -Projects $discoveredProjects
        } $root $projects)
        $paths.Count | Should -Be 1
        $paths[0] | Should -BeExactly 'src/Git/scripts'
    }
}

Describe 'Copy-QuietContainerInputs' {
    BeforeAll {
        # The function imports Common.psm1 on first use; loading it the same way first lets the doubles bind in the module scope.
        & $module { Import-Module ([IO.Path]::Combine((Split-Path $ExecutionContext.SessionState.Module.Path -Parent), 'Common.psm1')) -DisableNameChecking -ErrorAction Stop }
        $script:newWorkspace = {
            $root = [IO.Path]::Combine($TestDrive, 'ws-' + [guid]::NewGuid().ToString('N'))
            foreach ($file in @(
                'scripts/Build.ps1', 'scripts/lib/Lib.psm1', 'scripts/obj/Stale.txt', 'scripts/bin/Out.dll',
                'build/tool.lock.json', 'docs/README.md', 'docs/artifacts/report.txt', '.github/workflows/ci.yml',
                # Private holds no restore assets on every platform; .git is hidden from directory listings off Windows.
                'src/Core/src/Module/Module.psm1', 'src/Core/src/Module/.git/HEAD', 'src/Core/src/Module/Private/Helper.ps1', 'src/Core/scripts/Group.ps1',
                'README.md', 'global.json', 'Directory.Packages.props', 'LICENSE', 'notes.txt', '.env.example',
                'Directory.Build.props', 'Quietly.slnx', '.gitattributes', '.editorconfig', '.gitignore', 'CHANGES.MD',
                'src/Core/Core.slnx', 'src/Core/Directory.Build.targets', 'src/Core/nuget.config', 'src/Core/other.json',
                'src/Core/Directory.Build.props', 'src/Core/Legacy.PROPS',
                'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/native/pty.c',
                'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/native/obj/pty.o',
                'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/resources/transport/frame.bin',
                'src/Core/test/FrenchExDev2.QuietCli.Core.Tests.PoSh/native-tests/test.c',
                'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/Core.psm1')) {
                $null = New-QuietTestFile ([IO.Path]::Combine($root, $file)) ('content of ' + $file)
            }
            $root
        }
        $script:sources = @('src/Core/Core.slnx', 'src/Core/Directory.Build.targets', 'src/Core/nuget.config', 'src/Core/other.json', 'scripts/Build.ps1', 'src/Core/Directory.Build.props', 'src/Core/Legacy.PROPS') |
            ForEach-Object { [pscustomobject]@{ Path = $_; SHA256 = 'AA' } }
        $script:files = {
            param($Root)
            @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force | ForEach-Object { [IO.Path]::GetRelativePath($Root, $_.FullName).Replace('\', '/') } | Sort-Object)
        }
        $script:addAssets = {
            param($Root, [hashtable]$Libraries, [string]$Cache)
            $assets = [ordered]@{ libraries = $Libraries; packageFolders = @{ $Cache = @{} } }
            $null = New-QuietTestFile ([IO.Path]::Combine($Root, 'src/Core/src/Module/engine/obj/project.assets.json')) ($assets | ConvertTo-Json -Depth 5)
        }
    }

    BeforeEach {
        $root = & $script:newWorkspace
        $destination = [IO.Path]::Combine($TestDrive, 'stage-' + [guid]::NewGuid().ToString('N'))
        Mock Get-QuietWorkspaceProjects -ModuleName ContainerInputs { @([pscustomobject]@{ Path = 'src/Core/src/Module'; SolutionGroup = 'Core' }) }
        Mock Get-QuietSourceFiles -ModuleName ContainerInputs { $script:sources }
    }

    It 'writes nothing under WhatIf' {
        Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -ContainerRuntime docker -WhatIf
        Test-Path -LiteralPath $destination | Should -BeFalse
        Should -Invoke Get-QuietWorkspaceProjects -ModuleName ContainerInputs -Exactly 0
    }

    It 'stages only the native campaign sources with NativeOnly, without build outputs or dotenv' {
        Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -NativeOnly -ContainerRuntime podman -Confirm:$false
        & $script:files $destination | Should -Be @(
            'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/native/pty.c',
            'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/resources/transport/frame.bin',
            'src/Core/test/FrenchExDev2.QuietCli.Core.Tests.PoSh/native-tests/test.c')
        Should -Invoke Get-QuietWorkspaceProjects -ModuleName ContainerInputs -Exactly 0
    }

    It 'names the copy it approves' {
        $output = @(Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -NativeOnly -Confirm:$false -Verbose 4>&1)
        @($output | ForEach-Object { [string]$_ }) | Should -Contain ('Performing the operation "Copy explicit container inputs and restored NuGet packages" on target "' + $destination + '".')
    }

    It 'stages tooling, projects, group scripts, allowed root files and build declarations, without VCS or build outputs' {
        # Stop turns any error record into a failure: a checkout without build-deps-powershell, and a project
        # directory without restore assets, raise none.
        Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false -ErrorAction Stop
        $staged = & $script:files $destination
        foreach ($included in 'Directory.Build.props', 'Quietly.slnx', '.gitattributes', '.editorconfig', '.gitignore', 'src/Core/Directory.Build.props') {
            $staged | Should -Contain $included
        }
        foreach ($excluded in 'CHANGES.MD', 'src/Core/Legacy.PROPS', 'build-deps-powershell') {
            $staged | Should -Not -Contain $excluded
        }
        Test-Path -LiteralPath ([IO.Path]::Combine($destination, 'build-deps-powershell')) | Should -BeFalse
        $staged | Should -Contain 'scripts/Build.ps1'
        $staged | Should -Contain 'scripts/lib/Lib.psm1'
        $staged | Should -Contain 'build/tool.lock.json'
        $staged | Should -Contain 'docs/README.md'
        $staged | Should -Contain '.github/workflows/ci.yml'
        $staged | Should -Contain 'src/Core/src/Module/Module.psm1'
        $staged | Should -Contain 'src/Core/scripts/Group.ps1'
        $staged | Should -Contain 'README.md'
        $staged | Should -Contain 'global.json'
        $staged | Should -Contain 'Directory.Packages.props'
        $staged | Should -Contain 'LICENSE'
        $staged | Should -Contain 'src/Core/Core.slnx'
        $staged | Should -Contain 'src/Core/Directory.Build.targets'
        $staged | Should -Contain 'src/Core/nuget.config'
        foreach ($excluded in 'scripts/obj/Stale.txt', 'scripts/bin/Out.dll', 'docs/artifacts/report.txt', 'src/Core/src/Module/.git/HEAD', 'notes.txt', '.env.example', 'src/Core/other.json', '.env') {
            $staged | Should -Not -Contain $excluded
        }
        [IO.File]::ReadAllText([IO.Path]::Combine($destination, 'scripts/lib/Lib.psm1')) | Should -BeExactly 'content of scripts/lib/Lib.psm1'
    }

    It 'leaves out a root file whose allowed name is written in another case' {
        [IO.File]::Delete([IO.Path]::Combine($root, 'LICENSE'))
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'license')) 'lower-case name'
        Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false
        @(& $script:files $destination | Where-Object { $_ -ieq 'license' }).Count | Should -Be 0
    }

    It 'stages build-deps-powershell only when it exists' {
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'build-deps-powershell/deps.json')) '{}'
        Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false
        & $script:files $destination | Should -Contain 'build-deps-powershell/deps.json'
    }

    It 'forwards only the container runtime key into the staged dotenv' {
        [IO.File]::WriteAllText([IO.Path]::Combine($root, '.env'), "PSGALLERY_API_KEY=secret`nQUIET_CONTAINER_RUNTIME=podman`n")
        Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false
        [IO.File]::ReadAllText([IO.Path]::Combine($destination, '.env')) | Should -BeExactly "QUIET_CONTAINER_RUNTIME=`"podman`"`n"
    }

    It 'prefers the explicit runtime over the checkout dotenv' {
        [IO.File]::WriteAllText([IO.Path]::Combine($root, '.env'), "QUIET_CONTAINER_RUNTIME=podman`n")
        Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -ContainerRuntime docker -Confirm:$false
        [IO.File]::ReadAllText([IO.Path]::Combine($destination, '.env')) | Should -BeExactly "QUIET_CONTAINER_RUNTIME=`"docker`"`n"
    }

    It 'rejects the runtime <Runtime> in the checkout dotenv' -ForEach @(@{ Runtime = 'lxc' }, @{ Runtime = 'Podman' }) {
        [IO.File]::WriteAllText([IO.Path]::Combine($root, '.env'), "QUIET_CONTAINER_RUNTIME=$Runtime`n")
        { Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false } | Should -Throw '*ContainerRuntimeConfigurationInvalid*'
    }

    It 'stages each restored package once with its extraction marker, and ignores project references' {
        $cache = [IO.Path]::Combine($TestDrive, 'nuget-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($cache, 'spectre.console/0.57.2/.nupkg.metadata')) '{}'
        $null = New-QuietTestFile ([IO.Path]::Combine($cache, 'spectre.console/0.57.2/lib/Spectre.Console.dll')) 'dll'
        & $script:addAssets $root @{
            'Spectre.Console/0.57.2' = @{ type = 'package'; path = 'spectre.console/0.57.2' }
            'Engine' = @{ type = 'project'; path = '../Engine/Engine.csproj' }
            # Not a package: the type is compared with its case, so this absent library is not looked for.
            'Cased/1.0.0' = @{ type = 'Package'; path = 'cased/1.0.0' }
        } $cache
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'src/Core/src/Module/tests/obj/project.assets.json')) (([ordered]@{ libraries = @{ 'Spectre.Console/0.57.2' = @{ type = 'package'; path = 'spectre.console/0.57.2' } }; packageFolders = @{ $cache = @{} } }) | ConvertTo-Json -Depth 5)
        Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false
        $staged = & $script:files $destination
        $staged | Should -Contain 'artifacts/nuget-cache/spectre.console/0.57.2/.nupkg.metadata'
        $staged | Should -Contain 'artifacts/nuget-cache/spectre.console/0.57.2/lib/Spectre.Console.dll'
        @($staged | Where-Object { $_ -like 'artifacts/nuget-cache/*' }).Count | Should -Be 2
    }

    It 'stages a package from the first restore folder that holds it' {
        $first = [IO.Path]::Combine($TestDrive, 'first-' + [guid]::NewGuid().ToString('N'))
        $second = [IO.Path]::Combine($TestDrive, 'second-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($first, 'dup/1.0.0/.nupkg.metadata')) '{}'
        $null = New-QuietTestFile ([IO.Path]::Combine($first, 'dup/1.0.0/origin.txt')) 'first'
        # The second copy is incomplete: reading it instead of the first one fails.
        $null = New-QuietTestFile ([IO.Path]::Combine($second, 'dup/1.0.0/origin.txt')) 'second'
        $assets = [ordered]@{ libraries = @{ 'Dup/1.0.0' = @{ type = 'package'; path = 'dup/1.0.0' } }; packageFolders = [ordered]@{ $first = @{}; $second = @{} } }
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'src/Core/src/Module/engine/obj/project.assets.json')) ($assets | ConvertTo-Json -Depth 5)
        Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false
        [IO.File]::ReadAllText([IO.Path]::Combine($destination, 'artifacts/nuget-cache/dup/1.0.0/origin.txt')) | Should -BeExactly 'first'
    }

    It 'keeps a hidden extraction marker byte for byte' {
        $cache = [IO.Path]::Combine($TestDrive, 'hidden-' + [guid]::NewGuid().ToString('N'))
        $marker = New-QuietTestFile ([IO.Path]::Combine($cache, 'system.fixture/1.0.0/.nupkg.metadata')) '{"version":2,"source":"https://api.nuget.org/v3/index.json"}'
        $null = New-QuietTestFile ([IO.Path]::Combine($cache, 'system.fixture/1.0.0/content.txt')) 'restored-package'
        if ($IsWindows) { [IO.File]::SetAttributes($marker, [IO.FileAttributes]::Hidden) }
        & $script:addAssets $root @{ 'System.Fixture/1.0.0' = @{ type = 'package'; path = 'system.fixture/1.0.0' } } $cache
        Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false
        $staged = [IO.Path]::Combine($destination, 'artifacts/nuget-cache/system.fixture/1.0.0/.nupkg.metadata')
        (Get-FileHash -LiteralPath $staged).Hash | Should -BeExactly (Get-FileHash -LiteralPath $marker).Hash
        & $script:files $destination | Should -Not -Contain 'src/Core/src/Module/engine/obj/project.assets.json'
    }

    It 'rejects a package path that could leave the cache' -ForEach @(
        @{ Path = '../escape' }, @{ Path = 'Upper/1.0.0' }, @{ Path = 'one' }, @{ Path = 'a/b/c' }, @{ Path = './1.0.0' },
        @{ Path = 'x/../outside' }, @{ Path = 'x/..' }, @{ Path = 'x/.' }, @{ Path = '/root/private' }, @{ Path = 'C:\private' }, @{ Path = "x/1.0`n" }
    ) {
        & $script:addAssets $root @{ 'Bad/1.0.0' = @{ type = 'package'; path = $Path } } ([IO.Path]::Combine($TestDrive, 'cache'))
        { Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false } | Should -Throw '*ContainerNuGetPackagePathInvalid*'
    }

    It 'rejects a package missing from every restore folder' {
        & $script:addAssets $root @{ 'Gone/1.0.0' = @{ type = 'package'; path = 'gone/1.0.0' } } ([IO.Path]::Combine($TestDrive, 'empty-cache'))
        { Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false } | Should -Throw '*ContainerRestoredPackageMissing: gone/1.0.0*'
    }

    It 'rejects a linked file inside a staged directory' {
        Mock Get-ChildItem -ModuleName ContainerInputs { [pscustomobject]@{ FullName = [IO.Path]::Combine($LiteralPath, 'linked.ps1'); Attributes = [IO.FileAttributes]::ReparsePoint } } -ParameterFilter { $Recurse }
        { Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -NativeOnly -Confirm:$false } | Should -Throw '*ContainerInputLinkRejected*'
    }

    It 'rejects a staged package whose extraction marker did not arrive' {
        $cache = [IO.Path]::Combine($TestDrive, 'nuget-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($cache, 'lost/1.0.0/.nupkg.metadata')) '{}'
        & $script:addAssets $root @{ 'Lost/1.0.0' = @{ type = 'package'; path = 'lost/1.0.0' } } $cache
        # A copy that drops the hidden marker, as Linux Copy-Item does without Force.
        Mock Copy-Item -ModuleName ContainerInputs {
            if ($Recurse) { [void][IO.Directory]::CreateDirectory($Destination) }
            else { Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination }
        }
        { Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false } | Should -Throw '*ContainerStagedPackageMetadataMissing: lost/1.0.0*'
    }

    It 'rejects a restored package without its extraction marker' {
        $cache = [IO.Path]::Combine($TestDrive, 'partial-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($cache, 'half/1.0.0/lib/Half.dll')) 'dll'
        & $script:addAssets $root @{ 'Half/1.0.0' = @{ type = 'package'; path = 'half/1.0.0' } } $cache
        { Copy-QuietContainerInputs -WorkspaceRoot $root -Destination $destination -Confirm:$false } | Should -Throw '*ContainerRestoredPackageMetadataMissing: half/1.0.0*'
    }
}