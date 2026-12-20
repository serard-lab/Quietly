#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $identityModule = Import-QuietTestLibrary -Name 'SourceIdentity'
    $script:pesterAssembly = (Get-ChildItem -LiteralPath (Split-Path (Get-Module Pester).Path) -Recurse -Filter 'Pester.dll' -File |
        Where-Object { $_.FullName -match 'net8\.0' } | Select-Object -First 1).FullName

    function New-TestWorkspace {
        $root = [IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $project = [IO.Path]::Combine($root,'src','Core','src','Quietly')
        [void][IO.Directory]::CreateDirectory($project)
        [IO.File]::WriteAllText([IO.Path]::Combine($root,'global.json'),'{"sdk":{"version":"10.0.100"}}',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText([IO.Path]::Combine($root,'Directory.Packages.props'),'<Project><ItemGroup><PackageVersion Include="Newtonsoft.Json" Version="13.0.3" /></ItemGroup></Project>',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText([IO.Path]::Combine($project,'Program.cs'),'class Program {}',[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText([IO.Path]::Combine($project,'Proj.csproj'),'<Project Sdk="Microsoft.NET.Sdk"><ItemGroup><Compile Include="Program.cs" /><PackageReference Include="Newtonsoft.Json" /></ItemGroup></Project>',[Text.UTF8Encoding]::new($false))
        [pscustomobject]@{ Root=$root; Project='src/Core/src/Quietly/Proj.csproj'; Directory=$project }
    }
}

Describe 'Get-QuietManifestDigest' {
    It 'is independent of record order and produces a 64-digit hex digest' {
        $a = [pscustomobject]@{Path='a.cs';SHA256='AA'}
        $b = [pscustomobject]@{Path='b.cs';SHA256='BB'}
        $forward = & $identityModule { param($files) Get-QuietManifestDigest $files } @($a,$b)
        $reverse = & $identityModule { param($files) Get-QuietManifestDigest $files } @($b,$a)
        $forward | Should -BeExactly $reverse
        $forward | Should -Match '\A[0-9A-F]{64}\z'
    }

    It 'changes when a path or a content hash changes' {
        $base = @([pscustomobject]@{Path='a.cs';SHA256='AA'})
        $renamed = @([pscustomobject]@{Path='b.cs';SHA256='AA'})
        $edited = @([pscustomobject]@{Path='a.cs';SHA256='AB'})
        $digest = & $identityModule { param($f) Get-QuietManifestDigest $f } $base
        (& $identityModule { param($f) Get-QuietManifestDigest $f } $renamed) | Should -Not -BeExactly $digest
        (& $identityModule { param($f) Get-QuietManifestDigest $f } $edited) | Should -Not -BeExactly $digest
    }
}

Describe 'Get-QuietSourceFiles' {
    BeforeEach {
        $script:tree = [IO.Path]::Combine($TestDrive,'tree-'+[guid]::NewGuid().ToString('N'))
        foreach ($dir in 'sub','scripts/lib','lib','.git','artifacts','bin','excluded') {
            [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:tree,$dir))
        }
        foreach ($file in 'a.txt','sub/b.json','scripts/lib/r.psm1','lib/q.psm1','.git/config','artifacts/y.txt','bin/z.dll','x.json.bak-1','excluded/e.txt') {
            [IO.File]::WriteAllText([IO.Path]::Combine($script:tree,$file),'content')
        }
    }

    It 'lists source files in ordinal order with bytes and SHA-256, pruning generated and backup paths' {
        $files = @(& $identityModule { param($r) Get-QuietSourceFiles $r } $script:tree)
        @($files.Path) | Should -Be @('a.txt','excluded/e.txt','scripts/lib/r.psm1','sub/b.json')
        $files[0].Bytes | Should -Be 7
        $files[0].SHA256 | Should -Match '\A[0-9A-F]{64}\z'
    }

    It 'identifies every script helper, including non-ASCII names, and no generated library' {
        $root=[IO.Path]::Combine($TestDrive,'helpers-'+[guid]::NewGuid().ToString('N'))
        $expected=@(foreach($index in 1..16){'scripts/lib/module-é漢-'+$index+'.psm1'})
        foreach($relative in $expected+@('Core/lib/generated.dll','scripts/bin/generated.dll','scripts/obj/generated.dll','artifacts/result.json','.git/private')){
            $path=[IO.Path]::Combine($root,$relative)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
            [IO.File]::WriteAllText($path,"# $relative`n",[Text.UTF8Encoding]::new($false))
        }
        $files=@(& $identityModule { param($r) Get-QuietSourceFiles $r } $root)
        @($files.Path|Sort-Object)|Should -Be @($expected|Sort-Object)
        foreach($relative in $expected){
            $before=& $identityModule { param($r) Get-QuietManifestDigest @(Get-QuietSourceFiles $r) } $root
            [IO.File]::AppendAllText([IO.Path]::Combine($root,$relative),"# changed`n",[Text.UTF8Encoding]::new($false))
            (& $identityModule { param($r) Get-QuietManifestDigest @(Get-QuietSourceFiles $r) } $root)|Should -Not -BeExactly $before -Because $relative
        }
    }

    It 'excludes the named top-level children' {
        $files = @(& $identityModule { param($r) Get-QuietSourceFiles $r @('excluded') } $script:tree)
        @($files.Path) | Should -Not -Contain 'excluded/e.txt'
        @($files.Path) | Should -Contain 'a.txt'
    }

    It 'rejects a reparse point such as a directory junction or a symbolic link' {
        New-Item -ItemType $(if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }) -Path ([IO.Path]::Combine($script:tree,'link')) -Target ([IO.Path]::Combine($script:tree,'sub')) | Out-Null
        { & $identityModule { param($r) Get-QuietSourceFiles $r } $script:tree } | Should -Throw '*SourceLinkNotAllowed*'
        { & $identityModule { param($r) Get-QuietSourceFiles $r -Directory @('link') } $script:tree } | Should -Throw '*SourceLinkNotAllowed*' -Because 'a named directory that is a link is refused too'
    }

    It 'enumerates only the named directories, with paths relative to the root and the same pruning' {
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:tree,'sub','bin'))
        [IO.File]::WriteAllText([IO.Path]::Combine($script:tree,'sub','bin','g.dll'),'content')
        $files = @(& $identityModule { param($r) Get-QuietSourceFiles $r -Directory @('sub','scripts','missing') } $script:tree)
        @($files.Path) | Should -Be @('scripts/lib/r.psm1','sub/b.json') -Because 'a missing directory adds nothing and scripts/lib stays a source'
    }

    It 'rejects a directory outside the root: <Case>' -ForEach @(
        @{ Case = 'a parent'; Relative = '..' }
        @{ Case = 'a sibling whose name starts like the root'; Relative = 'SIBLING' }
        @{ Case = 'the root itself'; Relative = '.' }
    ) {
        $relative = if ($Relative -ceq 'SIBLING') { '../' + [IO.Path]::GetFileName($script:tree) + '-other' } else { $Relative }
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:tree, $relative))
        { & $identityModule { param($r, $d) Get-QuietSourceFiles $r -Directory @($d) } $script:tree $relative } | Should -Throw "SourceDirectoryOutsideRoot: $relative"
    }
}

Describe 'Read-QuietRepositoryValue' {
    BeforeEach {
        Mock Invoke-CiProcess -ModuleName 'SourceIdentity' {
            $script:gitArguments = @($ArgumentList)
            if ($script:gitOutcome -eq 'Success') { & $OnOutput @{Stream='stdout';Text="abc123`n"} $State }
            @{Outcome=$script:gitOutcome;ExitCode=0}
        }
        $script:gitOutcome = 'Success'
    }

    It 'returns the trimmed Git output and passes the checkout as safe.directory' {
        $value = & $identityModule { param($p) Read-QuietRepositoryValue $p @('rev-parse','--verify','HEAD') } $TestDrive
        $value | Should -BeExactly 'abc123'
        $script:gitArguments[0] | Should -BeExactly '-c'
        $script:gitArguments[1] | Should -Be ('safe.directory=' + [IO.Path]::GetFullPath($TestDrive))
        $script:gitArguments[2..4] -join ' ' | Should -BeExactly 'rev-parse --verify HEAD'
    }

    It 'returns null for an unborn or failed revision instead of a fabricated value' {
        $script:gitOutcome = 'Failed'
        (& $identityModule { param($p) Read-QuietRepositoryValue $p @('rev-parse','--verify','HEAD') } $TestDrive) | Should -BeNullOrEmpty
    }
}

Describe 'Get-QuietBinaryInputs' {
    BeforeEach {
        $script:ws = New-TestWorkspace
    }

    It 'lists the project sources, global.json and the effective package declarations' {
        $inputs = @(& $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project)
        $paths = @($inputs.Path)
        $paths | Should -Contain 'src/Core/src/Quietly/Program.cs'
        $paths | Should -Contain 'global.json'
        $packages = $inputs | Where-Object Path -EQ 'Directory.Packages.props'
        $packages.HashKind | Should -BeExactly 'EffectivePackageDeclarations'
        $packages.SHA256 | Should -Match '\A[0-9A-F]{64}\z'
    }

    It 'rejects a DTD before resolving any reference' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Directory,'Proj.csproj'),'<!DOCTYPE Project><Project Sdk="Microsoft.NET.Sdk" />')
        { & $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project } | Should -Throw '*BinaryInputDtdRejected*'
    }

    It 'rejects a compile item that uses a wildcard' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Directory,'Proj.csproj'),'<Project Sdk="Microsoft.NET.Sdk"><ItemGroup><Compile Include="*.cs" /></ItemGroup></Project>')
        { & $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project } | Should -Throw '*BinaryInputExpressionUnsupported*'
    }

    It 'rejects a project reference that leaves the workspace' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Directory,'Proj.csproj'),'<Project Sdk="Microsoft.NET.Sdk"><ItemGroup><ProjectReference Include="..\..\..\..\..\..\..\..\..\outside.csproj" /></ItemGroup></Project>')
        { & $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project } | Should -Throw '*BinaryInputOutsideWorkspace*'
    }
}

Describe 'Write-QuietBuildManifest and Test-QuietBuildManifest' {
    BeforeEach {
        $script:ws = New-TestWorkspace
        $script:output = 'src/Core/src/Quietly/lib/inprocess'
        $script:outputDirectory = [IO.Path]::Combine($script:ws.Root,'src','Core','src','Quietly','lib','inprocess')
        [void][IO.Directory]::CreateDirectory($script:outputDirectory)
        Copy-Item -LiteralPath $script:pesterAssembly -Destination ([IO.Path]::Combine($script:outputDirectory,'QuietCli.Engine.dll'))
        $script:inputs = @(& $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project)
    }

    It 'records the source digest and the output binaries, then verifies them' {
        & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i } $script:ws.Root $script:ws.Project $script:output $script:inputs

        $manifest = & $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output
        $manifest.SchemaVersion | Should -Be 1
        $manifest.Project | Should -BeExactly $script:ws.Project
        $manifest.SourceSHA256 | Should -BeExactly (& $identityModule { param($i) Get-QuietManifestDigest $i } $script:inputs)
        @($manifest.Binaries.Path) | Should -Be @('QuietCli.Engine.dll')
    }

    It 'rejects a binary modified after the manifest was written' {
        & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i } $script:ws.Root $script:ws.Project $script:output $script:inputs
        [IO.File]::AppendAllText([IO.Path]::Combine($script:outputDirectory,'QuietCli.Engine.dll'),'tamper')
        { & $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output } | Should -Throw '*BuildBinaryMismatch*'
    }

    It 'rejects output built from sources that changed since they were captured' {
        & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i } $script:ws.Root $script:ws.Project $script:output $script:inputs
        [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Directory,'Program.cs'),'class Changed {}')
        { & $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output } | Should -Throw '*StaleBuild*'
    }

    It 'treats a changed central package declaration as stale until it is restored' {
        & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i } $script:ws.Root $script:ws.Project $script:output $script:inputs
        $packages=[IO.Path]::Combine($script:ws.Root,'Directory.Packages.props')
        $original=[IO.File]::ReadAllBytes($packages)
        [IO.File]::WriteAllText($packages,'<Project><!-- changed dependency declaration --></Project>',[Text.UTF8Encoding]::new($false))
        { & $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output } | Should -Throw '*StaleBuild*'
        [IO.File]::WriteAllBytes($packages,$original)
        (& $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output).Project | Should -BeExactly $script:ws.Project
    }

    It 'refuses to record a manifest when the sources changed during the build' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Directory,'Program.cs'),'class Edited {}')
        { & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i } $script:ws.Root $script:ws.Project $script:output $script:inputs } |
            Should -Throw '*SourcesChangedDuringBuild*'
    }

    It 'requires a ReadyToRun native header when ReadyToRun is declared' {
        { & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i -ReadyToRun } $script:ws.Root $script:ws.Project $script:output $script:inputs } |
            Should -Throw '*ReadyToRunImageMissing*'
    }

    It 'reports a missing manifest' {
        { & $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output } | Should -Throw '*BuildManifestMissing*'
    }
}

Describe 'Get-QuietWorkspaceIdentity' {
    It 'requires discovered project manifests before recording an identity' {
        $root = [IO.Path]::Combine($TestDrive,'plain-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($root)
        [IO.File]::WriteAllText([IO.Path]::Combine($root,'README.md'),'# plain')

        { & $identityModule { param($w) Get-QuietWorkspaceIdentity -WorkspaceRoot $w } $root } | Should -Throw '*WorkspaceProjectsNotFound*'
    }
}

Describe 'Get-QuietBinaryInputs project forms' {
    BeforeEach {
        $script:ws = New-TestWorkspace
        $script:inputsOf = { @(& $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project) }
        $script:writeProject = { param([string]$Xml) [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Directory,'Proj.csproj'),$Xml,[Text.UTF8Encoding]::new($false)) }
        $script:writePackages = { param([string]$Xml) [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Root,'Directory.Packages.props'),$Xml,[Text.UTF8Encoding]::new($false)) }
    }

    It 'records imported files and ancestor policies, and keeps every package declaration after an import' {
        $null = New-QuietTestFile ([IO.Path]::Combine($script:ws.Root,'src','Core','src','shared.props')) '<Project />'
        $null = New-QuietTestFile ([IO.Path]::Combine($script:ws.Root,'src','Directory.Build.targets')) '<Project />'
        & $script:writeProject '<Project Sdk="Microsoft.NET.Sdk"><Import Project="..\shared.props" /><Import Project="..\absent.props" /><Import Project="$(Other).props" /><ItemGroup><Compile Include="Program.cs" /><PackageReference Update="Newtonsoft.Json" /><PackageReference Include="$(Dynamic)" /></ItemGroup></Project>'
        $paths = @((& $script:inputsOf).Path)
        $paths | Should -Contain 'src/Core/src/shared.props'
        $paths | Should -Contain 'src/Directory.Build.targets'
        $paths | Should -Not -Contain 'src/Core/src/absent.props'
    }

    It 'refuses an import that leaves the workspace' {
        & $script:writeProject '<Project Sdk="Microsoft.NET.Sdk"><Import Project="..\..\..\..\..\..\..\..\..\outside.props" /></Project>'
        { & $script:inputsOf } | Should -Throw '*BinaryInputOutsideWorkspace*'
    }

    It 'refuses a compile item that leaves the workspace' {
        & $script:writeProject '<Project Sdk="Microsoft.NET.Sdk"><ItemGroup><Compile Include="..\..\..\..\..\..\..\..\..\outside.cs" /></ItemGroup></Project>'
        { & $script:inputsOf } | Should -Throw '*BinaryInputOutsideWorkspace*'
    }

    It 'reads a project referenced twice once' {
        $null = New-QuietTestFile ([IO.Path]::Combine($script:ws.Directory,'Lib','Lib.csproj')) '<Project Sdk="Microsoft.NET.Sdk" />'
        & $script:writeProject '<Project Sdk="Microsoft.NET.Sdk"><ItemGroup><ProjectReference Include="Lib\Lib.csproj" /><ProjectReference Include="Lib\Lib.csproj" /></ItemGroup></Project>'
        @((& $script:inputsOf).Path | Where-Object { $_ -like '*/Lib/Lib.csproj' }) | Should -HaveCount 1
    }

    It 'keeps only the referenced package versions, whatever attribute names them' {
        & $script:writePackages '<Project><ItemGroup><PackageVersion Include="Newtonsoft.Json" Version="13.0.3" /><PackageVersion Update="Unused.Package" Version="1.0.0" /></ItemGroup></Project>'
        $withUnused = ((& $script:inputsOf) | Where-Object Path -EQ 'Directory.Packages.props').SHA256
        & $script:writePackages '<Project><ItemGroup><PackageVersion Include="Newtonsoft.Json" Version="13.0.3" /></ItemGroup></Project>'
        ((& $script:inputsOf) | Where-Object Path -EQ 'Directory.Packages.props').SHA256 | Should -BeExactly $withUnused
    }

    It 'keeps every package version under transitive pinning' {
        & $script:writePackages '<Project><PropertyGroup><CentralPackageTransitivePinningEnabled>true</CentralPackageTransitivePinningEnabled></PropertyGroup><ItemGroup><PackageVersion Include="Newtonsoft.Json" Version="13.0.3" /><PackageVersion Include="Unused.Package" Version="1.0.0" /></ItemGroup></Project>'
        $pinned = ((& $script:inputsOf) | Where-Object Path -EQ 'Directory.Packages.props').SHA256
        & $script:writePackages '<Project><PropertyGroup><CentralPackageTransitivePinningEnabled>true</CentralPackageTransitivePinningEnabled></PropertyGroup><ItemGroup><PackageVersion Include="Newtonsoft.Json" Version="13.0.3" /></ItemGroup></Project>'
        ((& $script:inputsOf) | Where-Object Path -EQ 'Directory.Packages.props').SHA256 | Should -Not -BeExactly $pinned
    }

    It 'refuses a DTD in the central package declarations' {
        & $script:writePackages '<!DOCTYPE Project><Project />'
        { & $script:inputsOf } | Should -Throw '*BinaryInputDtdRejected*'
    }
}

Describe 'Test-QuietBuildManifest declared outputs' {
    BeforeEach {
        $script:ws = New-TestWorkspace
        $script:output = 'src/Core/src/Quietly/lib/inprocess'
        $script:outputDirectory = [IO.Path]::Combine($script:ws.Root,'src','Core','src','Quietly','lib','inprocess')
        [void][IO.Directory]::CreateDirectory($script:outputDirectory)
        Copy-Item -LiteralPath $script:pesterAssembly -Destination ([IO.Path]::Combine($script:outputDirectory,'QuietCli.Engine.dll'))
        # The catalogue lies in the project directory, so it is a source input: write it before the manifest.
        $null = New-QuietTestFile ([IO.Path]::Combine($script:ws.Root,'src','Core','src','Quietly','runtime-targets.json')) '{"Targets":[{"Rid":"linux-x64","PlatformTarget":"x64"}]}'
        $inputs = @(& $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project)
        & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i } $script:ws.Root $script:ws.Project $script:output $inputs
        $script:editManifest = { param([scriptblock]$Change)
            $path = [IO.Path]::Combine($script:outputDirectory,'build-manifest.json')
            $manifest = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
            & $Change $manifest
            [IO.File]::WriteAllText($path,($manifest | ConvertTo-Json -Depth 8))
        }
        $script:test = { & $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output }
    }

    It 'refuses a binary path that is not a plain file name' {
        & $script:editManifest { param($m) $m.Binaries[0].Path = 'sub/QuietCli.Engine.dll' }
        { & $script:test } | Should -Throw '*BuildManifestUnsafePath*'
    }

    It 'refuses a declared ReadyToRun image without a native header' {
        & $script:editManifest { param($m) $m.ReadyToRun = $true }
        { & $script:test } | Should -Throw '*ReadyToRunImageMissing*'
    }

    It 'refuses a runtime publication whose platform target <Case>' -ForEach @(
        @{ Case = 'is not catalogued'; Rid = 'linux-riscv64'; Platform = 'x64' }
        @{ Case = 'differs from the catalogue'; Rid = 'linux-x64'; Platform = 'arm64' }
    ) {
        & $script:editManifest { param($m) $m.RuntimeIdentifier = $Rid; $m.PlatformTarget = $Platform }
        { & $script:test } | Should -Throw '*EnginePublicationTargetInvalid*'
    }

    It 'checks a catalogued runtime publication' {
        & $script:editManifest { param($m) $m.RuntimeIdentifier = 'linux-x64'; $m.PlatformTarget = 'x64' }
        $script:checked = $null
        $manifest = Use-QuietTestFunctionDouble -Module $identityModule -Doubles @{ 'Assert-QuietRuntimePublication' = { param($Directory,$Target) $script:checked = $Target.Rid } } -Action { & $script:test }
        $manifest.RuntimeIdentifier | Should -BeExactly 'linux-x64'
        $script:checked | Should -BeExactly 'linux-x64'
    }
}

Describe 'Get-QuietWorkspaceIdentity of a checkout' {
    BeforeAll {
        $script:identityOf = { param([string]$Root,[hashtable]$Doubles,[hashtable]$Parameters = @{})
            $all = @{ 'Get-QuietWorkspaceProjects' = { @() } }
            foreach ($name in $Doubles.Keys) { $all[$name] = $Doubles[$name] }
            Use-QuietTestFunctionDouble -Module $identityModule -Doubles $all -Action { & $identityModule { param($w,$p) Get-QuietWorkspaceIdentity -WorkspaceRoot $w @p } $Root $Parameters }
        }
        $script:newRepository = {
            $root = [IO.Path]::Combine($TestDrive,'repo-'+[guid]::NewGuid().ToString('N'))
            $null = New-QuietTestFile ([IO.Path]::Combine($root,'README.md')) "# fixture`n"
            $identity = @('-c','user.name=quiet-test','-c','user.email=quiet-test@invalid','-c','commit.gpgsign=false','-c','core.autocrlf=false')
            $null = & git -C $root init -q -b main 2>&1
            $null = & git -C $root @identity add README.md 2>&1
            $null = & git -C $root @identity commit -q -m fixture 2>&1
            $root
        }
    }
    AfterAll {
        if ([IO.Directory]::Exists($TestDrive)) { foreach ($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)) { [IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal) } }
    }

    It 'records the revision, tree and listed root files of a Git checkout and its transport origin' {
        $root = & $script:newRepository
        $null = New-QuietTestFile ([IO.Path]::Combine($root,'transport-origin.json')) '{"Source":"fixture"}'
        $identity = & $script:identityOf $root @{}
        $identity.Repository.Revision | Should -Match '\A[0-9a-f]{40}\z'
        $identity.Repository.Tree | Should -Match '\A[0-9a-f]{40}\z'
        $identity.Repository.Dirty | Should -BeTrue -Because 'the transport origin is not committed'
        @($identity.Repository.Files.Path) | Should -Contain 'README.md'
        $identity.TransportOrigin.Source | Should -BeExactly 'fixture'
        @($identity.Builds) | Should -HaveCount 0
    }

    It 'keeps only the listed files of each discovered project in a Git checkout' {
        $root = & $script:newRepository
        $child = [IO.Path]::Combine($root, 'src', 'Child')
        $null = New-QuietTestFile ([IO.Path]::Combine($child, 'Listed.ps1')) 'listed'
        $null = New-QuietTestFile ([IO.Path]::Combine($root, '.gitignore')) "src/Child/Ignored.ps1`n"
        $null = New-QuietTestFile ([IO.Path]::Combine($child, 'Ignored.ps1')) 'ignored'
        $script:childProject = [pscustomobject]@{ Name = 'Child'; Path = 'src/Child'; Directory = $child }
        $identity = & $script:identityOf $root @{ 'Get-QuietWorkspaceProjects' = { @($script:childProject) } }
        @($identity.Projects) | Should -HaveCount 1
        @($identity.Projects[0].Files.Path) | Should -Be @('Listed.ps1')
    }

    It 'refuses a checkout whose file list cannot be read' {
        $root = & $script:newRepository
        { & $script:identityOf $root @{ 'Invoke-CiProcess' = { [pscustomobject]@{ Outcome = 'Failed' } } } } | Should -Throw '*MonorepoSourceListUnavailable*'
    }

    It 'verifies the selected builds, the engine of each existing runtime and the ReadyToRun images' {
        $root = [IO.Path]::Combine($TestDrive,'plain-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'src','Core','src','Quietly','lib','engine','linux-x64'))
        $script:verified = [Collections.Generic.List[string]]::new()
        $doubles = @{
            'Get-QuietWorkspaceBuildSelection' = { @('Box') }
            'Get-QuietWorkspaceBuildProjects' = { @([pscustomobject]@{ Package = 'Box'; Output = 'out/box' }, [pscustomobject]@{ Package = 'Other'; Output = 'out/other' }) }
            'Get-QuietRuntimeTargets' = { @([pscustomobject]@{ Rid = 'linux-x64' }, [pscustomobject]@{ Rid = 'linux-arm64' }) }
            'Test-QuietBuildManifest' = { param($WorkspaceRoot,$Output) $script:verified.Add($Output); [pscustomobject]@{ Output = $Output; ReadyToRunTargets = @(if ($Output -like '*/inprocess') { 'linux-x64' }) } }
        }
        $identity = & $script:identityOf $root $doubles @{ IncludeBinaries = $true; Suite = 'Box' }
        @($script:verified) | Should -Be @('out/box','src/Core/src/Quietly/lib/engine/linux-x64','src/Core/src/Quietly/lib/inprocess','src/Core/src/Quietly/lib/inprocess/linux-x64')
        @($identity.Builds) | Should -HaveCount 3
        $identity.Repository.Revision | Should -BeNullOrEmpty -Because 'the fixture is not a Git checkout'
    }

    It 'refuses a ReadyToRun target outside the runtime catalogue' {
        $root = [IO.Path]::Combine($TestDrive,'plain-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($root)
        $doubles = @{
            'Get-QuietWorkspaceBuildSelection' = { @() }
            'Get-QuietWorkspaceBuildProjects' = { @() }
            'Get-QuietRuntimeTargets' = { @([pscustomobject]@{ Rid = 'linux-x64' }) }
            'Test-QuietBuildManifest' = { [pscustomobject]@{ ReadyToRunTargets = @('linux-riscv64') } }
        }
        { & $script:identityOf $root $doubles @{ IncludeBinaries = $true } } | Should -Throw '*ReadyToRunTargetInvalid*'
    }
}
