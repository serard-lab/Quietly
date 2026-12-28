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
        [IO.File]::WriteAllText([IO.Path]::Combine($project,'Proj.csproj'),'<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><AssemblyName>Quietly.Engine</AssemblyName><OutputType>Exe</OutputType></PropertyGroup><ItemGroup><Compile Include="Program.cs" /><PackageReference Include="Newtonsoft.Json" /></ItemGroup></Project>',[Text.UTF8Encoding]::new($false))
        [pscustomobject]@{ Root=$root; Project='src/Core/src/Quietly/Proj.csproj'; Directory=$project }
    }
    function Get-TextDigest([string]$Text) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))) }
}

Describe 'SourceIdentity' {
    It 'exports its functions and those of the project library that its callers use' {
        @($identityModule.ExportedFunctions.Keys | Sort-Object) | Should -BeExactly @(
            'Get-QuietBinaryInputs', 'Get-QuietListedSourcePaths', 'Get-QuietManifestDigest', 'Get-QuietPeMachine', 'Get-QuietProjectAssembly', 'Get-QuietSourceFiles'
            'Get-QuietWorkspaceBuildProjects', 'Get-QuietWorkspaceBuildSelection', 'Get-QuietWorkspaceDotNetHost', 'Get-QuietWorkspaceIdentity', 'Get-QuietWorkspacePackages'
            'Get-QuietWorkspaceProjects', 'Get-QuietWorkspaceSuiteNames', 'Get-QuietWorkspaceSuiteSelection', 'Get-QuietWorkspaceTestSuites', 'New-QuietWorkspaceSuiteParameter'
            'Read-QuietRepositoryValue', 'Test-QuietBuildManifest', 'Write-QuietBuildManifest'
        )
    }
}

Describe 'Get-QuietManifestDigest' {
    It 'is independent of record order and produces a 64-digit hex digest' {
        $a = [pscustomobject]@{Path='a.cs';SHA256='AA'}
        $b = [pscustomobject]@{Path='b.cs';SHA256='BB'}
        $forward = & $identityModule { param($files) Get-QuietManifestDigest $files } @($a,$b)
        $reverse = & $identityModule { param($files) Get-QuietManifestDigest $files } @($b,$a)
        $forward | Should -BeExactly $reverse
        $forward | Should -BeExactly (Get-TextDigest "a.cs AA`nb.cs BB")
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
        foreach ($dir in 'sub','scripts/lib','lib','.git','artifacts','bin','excluded','.dotnet','.cache','.vs','.profilers','obj') {
            [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:tree,$dir))
        }
        foreach ($file in 'a.txt','sub/b.json','scripts/lib/r.psm1','lib/q.psm1','.git/config','artifacts/y.txt','bin/z.dll','x.json.bak-1','excluded/e.txt','.dotnet/d.txt','.cache/c.txt','.vs/v.txt','.profilers/p.txt','obj/o.txt') {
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
        $refusal = 'SourceLinkNotAllowed: ' + [IO.Path]::GetFullPath([IO.Path]::Combine($script:tree,'link'))
        { & $identityModule { param($r) Get-QuietSourceFiles $r } $script:tree } | Should -Throw $refusal
        { & $identityModule { param($r) Get-QuietSourceFiles $r -Directory @('link') } $script:tree } | Should -Throw $refusal -Because 'a named directory that is a link is refused too'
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

    It 'hashes only the listed files and walks no directory that holds none, so an unlisted link is never refused' {
        # A link under an unlisted directory would be refused if the walk entered it.
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($script:tree,'scratch','deep'))
        New-Item -ItemType $(if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }) -Path ([IO.Path]::Combine($script:tree,'scratch','deep','link')) -Target ([IO.Path]::Combine($script:tree,'sub')) | Out-Null
        New-Item -ItemType $(if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }) -Path ([IO.Path]::Combine($script:tree,'top-link')) -Target ([IO.Path]::Combine($script:tree,'sub')) | Out-Null
        $listed = [Collections.Generic.HashSet[string]]::new([string[]]@('a.txt','sub/b.json','scripts/lib/r.psm1','gone/missing.txt'),[StringComparer]::Ordinal)
        $files = @(& $identityModule { param($r,$l) Get-QuietSourceFiles $r -Listed $l } $script:tree $listed)
        @($files.Path) | Should -Be @('a.txt','scripts/lib/r.psm1','sub/b.json') -Because 'a listed file that no longer exists adds nothing'
        $files[0].SHA256 | Should -Match '\A[0-9A-F]{64}\z'
        $listed.Add('top-link/b.json') | Should -BeTrue
        { & $identityModule { param($r,$l) Get-QuietSourceFiles $r -Listed $l } $script:tree $listed } | Should -Throw '*SourceLinkNotAllowed*' -Because 'a link Git lists something under is still refused'
    }

    It 'reads the listed paths below a prefix as relative to the root: <Case>' -ForEach @(
        @{ Case = 'a plain prefix'; Prefix = 'src/Child' }
        @{ Case = 'a prefix with separators around it'; Prefix = '/src\Child/' }
    ) {
        # excluded/e.txt would match only if the prefix were dropped.
        $listed = [Collections.Generic.HashSet[string]]::new([string[]]@('src/Child/sub/b.json','src/Child/a.txt','excluded/e.txt'),[StringComparer]::Ordinal)
        $files = @(& $identityModule { param($r,$l,$p) Get-QuietSourceFiles $r -Listed $l -ListedPrefix $p } $script:tree $listed $Prefix)
        @($files.Path) | Should -Be @('a.txt','sub/b.json')
    }

    It 'compares files and directories with the comparer of the listed set: <Case>' -ForEach @(
        @{ Case = 'by case, as Git lists them'; Comparer = [StringComparer]::Ordinal; Expected = @() }
        @{ Case = 'ignoring case'; Comparer = [StringComparer]::OrdinalIgnoreCase; Expected = @('a.txt','sub/b.json') }
    ) {
        $listed = [Collections.Generic.HashSet[string]]::new([string[]]@('A.txt','SUB/b.json'),$Comparer)
        (@((& $identityModule { param($r,$l) Get-QuietSourceFiles $r -Listed $l } $script:tree $listed) | ForEach-Object { $_.Path }) -join '|') | Should -BeExactly ($Expected -join '|')
    }

    It 'matches nothing with a listed path that starts with a separator' {
        $listed = [Collections.Generic.HashSet[string]]::new([string[]]@('/a.txt','/sub/b.json'),[StringComparer]::Ordinal)
        @(& $identityModule { param($r,$l) Get-QuietSourceFiles $r -Listed $l } $script:tree $listed) | Should -HaveCount 0
    }

    It 'walks a listed directory whose name is one letter' {
        $null = New-QuietTestFile ([IO.Path]::Combine($script:tree,'d','e.txt')) 'content'
        $listed = [Collections.Generic.HashSet[string]]::new([string[]]@('d/e.txt'),[StringComparer]::Ordinal)
        @((& $identityModule { param($r,$l) Get-QuietSourceFiles $r -Listed $l } $script:tree $listed).Path) | Should -Be @('d/e.txt')
    }

    It 'lists nothing for an empty list' {
        $listed = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        @(& $identityModule { param($r,$l) Get-QuietSourceFiles $r -Listed $l } $script:tree $listed) | Should -HaveCount 0
    }

    It 'keeps every directory above each listed file, however deep' {
        $deep = [IO.Path]::Combine($script:tree,'one','two','three')
        [void][IO.Directory]::CreateDirectory($deep)
        [IO.File]::WriteAllText([IO.Path]::Combine($deep,'d.txt'),'content')
        [IO.File]::WriteAllText([IO.Path]::Combine($script:tree,'one','o.txt'),'content')
        # Paths of every depth share their upper directories.
        $listed = [Collections.Generic.HashSet[string]]::new([string[]]@('one/two/three/d.txt','one/o.txt','one/two/t.txt'),[StringComparer]::Ordinal)
        @((& $identityModule { param($r,$l) Get-QuietSourceFiles $r -Listed $l } $script:tree $listed).Path) | Should -Be @('one/o.txt','one/two/three/d.txt')
    }
}

Describe 'Get-QuietListedSourcePaths' {
    It 'returns nothing outside a checkout' {
        $root = [IO.Path]::Combine($TestDrive,'plain-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($root)
        & $identityModule { param($r) Get-QuietListedSourcePaths $r } $root | Should -BeNullOrEmpty
    }

    It 'lists tracked files and untracked files no ignore rule excludes, as one set' {
        $root = [IO.Path]::Combine($TestDrive,'listed-'+[guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($root,'tracked.txt')) "t`n"
        $null = New-QuietTestFile ([IO.Path]::Combine($root,'.gitignore')) "scratch/`n"
        $null = New-QuietTestFile ([IO.Path]::Combine($root,'scratch','big.bin')) "ignored`n"
        $null = New-QuietTestFile ([IO.Path]::Combine($root,'new','é.txt')) "untracked`n"
        $identity = @('-c','user.name=quiet-test','-c','user.email=quiet-test@invalid','-c','commit.gpgsign=false','-c','core.autocrlf=false')
        $null = & git -C $root init -q -b main 2>&1
        $null = & git -C $root @identity add tracked.txt .gitignore 2>&1
        $null = & git -C $root @identity commit -q -m fixture 2>&1
        $listed = & $identityModule { param($r) Get-QuietListedSourcePaths $r } $root
        $listed.GetType().Name | Should -BeExactly 'HashSet`1' -Because 'the set arrives whole, not path by path'
        @($listed | Sort-Object -CaseSensitive) | Should -Be @('.gitignore','new/é.txt','tracked.txt')
        $listed.Contains('TRACKED.txt') | Should -BeFalse -Because 'paths compare by case'
    }

    It 'lists the paths of the standard output only' {
        $root = [IO.Path]::Combine($TestDrive,'streams-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'.git'))
        Mock Invoke-CiProcess -ModuleName 'SourceIdentity' {
            & $OnOutput @{Stream='stderr';Text='warning: a message'} $State
            & $OnOutput @{Stream='stdout';Text='a.txt'} $State
            [pscustomobject]@{ Outcome = 'Success' }
        }
        @(& $identityModule { param($r) Get-QuietListedSourcePaths $r } $root) | Should -Be @('a.txt')
    }

    It 'refuses a checkout whose list cannot be read' {
        $root = [IO.Path]::Combine($TestDrive,'broken-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'.git'))
        Mock Invoke-CiProcess -ModuleName 'SourceIdentity' { [pscustomobject]@{ Outcome = 'Failed' } }
        { & $identityModule { param($r) Get-QuietListedSourcePaths $r } $root } | Should -Throw 'MonorepoSourceListUnavailable'
        Should -Invoke Invoke-CiProcess -ModuleName 'SourceIdentity' -Times 1 -Exactly -ParameterFilter {
            $FilePath -ceq 'git' -and ($ArgumentList -join ' ') -ceq ('-c safe.directory=' + [IO.Path]::GetFullPath($root) + ' -c core.quotepath=false ls-files --cached --others --exclude-standard') -and $WorkingDirectory -ceq $root
        }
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

    It 'reads the standard output of a command that succeeds, and nothing of one that fails' {
        Mock Invoke-CiProcess -ModuleName 'SourceIdentity' {
            & $OnOutput @{Stream='stderr';Text='warning: a message'} $State
            & $OnOutput @{Stream='stdout';Text='abc123'} $State
            @{Outcome=$script:gitOutcome;ExitCode=0}
        }
        (& $identityModule { param($p) Read-QuietRepositoryValue $p @('rev-parse','HEAD') } $TestDrive) | Should -BeExactly 'abc123'
        $script:gitOutcome = 'Failed'
        (& $identityModule { param($p) Read-QuietRepositoryValue $p @('rev-parse','HEAD') } $TestDrive) | Should -BeNullOrEmpty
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
        { & $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project } | Should -Throw 'BinaryInputExpressionUnsupported: `*.cs'
    }

    It 'rejects a project reference that leaves the workspace' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Directory,'Proj.csproj'),'<Project Sdk="Microsoft.NET.Sdk"><ItemGroup><ProjectReference Include="..\..\..\..\..\..\..\..\..\outside.csproj" /></ItemGroup></Project>')
        { & $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project } | Should -Throw '*BinaryInputOutsideWorkspace*'
    }
}

Describe 'Get-QuietProjectAssembly' {
    BeforeEach {
        $script:ws = New-TestWorkspace
        $script:shapeOf = { param([string]$Xml) [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Directory,'Proj.csproj'),$Xml,[Text.UTF8Encoding]::new($false)); & $identityModule { param($w,$p) Get-QuietProjectAssembly $w $p } $script:ws.Root $script:ws.Project }
    }

    It 'names the assembly after <Label>' -ForEach @(
        @{Label='the project file without AssemblyName';Xml='<Project Sdk="Microsoft.NET.Sdk" />';Assembly='Proj.dll';Executable=$false}
        @{Label='the declared AssemblyName';Xml='<Project><PropertyGroup><AssemblyName>Quietly.Git.Parser</AssemblyName></PropertyGroup></Project>';Assembly='Quietly.Git.Parser.dll';Executable=$false}
        @{Label='the last AssemblyName';Xml='<Project><PropertyGroup><AssemblyName>First</AssemblyName></PropertyGroup><PropertyGroup><AssemblyName>Last</AssemblyName></PropertyGroup></Project>';Assembly='Last.dll';Executable=$false}
        @{Label='the project file when AssemblyName is blank';Xml='<Project><PropertyGroup><AssemblyName> </AssemblyName></PropertyGroup></Project>';Assembly='Proj.dll';Executable=$false}
        @{Label='an Exe output';Xml='<Project><PropertyGroup><OutputType>Exe</OutputType><AssemblyName>Quietly.Engine</AssemblyName></PropertyGroup></Project>';Assembly='Quietly.Engine.dll';Executable=$true}
        @{Label='a WinExe output';Xml='<Project><PropertyGroup><OutputType>WinExe</OutputType></PropertyGroup></Project>';Assembly='Proj.dll';Executable=$true}
        @{Label='a Library output';Xml='<Project><PropertyGroup><OutputType>Library</OutputType></PropertyGroup></Project>';Assembly='Proj.dll';Executable=$false}
        @{Label='the last OutputType';Xml='<Project><PropertyGroup><OutputType>Exe</OutputType></PropertyGroup><PropertyGroup><OutputType>Library</OutputType></PropertyGroup></Project>';Assembly='Proj.dll';Executable=$false}
        @{Label='a lowercase winexe, which is not the WinExe output kind';Xml='<Project><PropertyGroup><OutputType>winexe</OutputType></PropertyGroup></Project>';Assembly='Proj.dll';Executable=$false}
        @{Label='a lowercase exe, which is not the Exe output kind';Xml='<Project><PropertyGroup><OutputType>exe</OutputType></PropertyGroup></Project>';Assembly='Proj.dll';Executable=$false}
    ) {
        $shape = & $script:shapeOf $Xml
        $shape.Assembly | Should -BeExactly $Assembly
        $shape.Executable | Should -Be $Executable
    }

    It 'refuses <Label>' -ForEach @(
        @{Label='an AssemblyName that is a path';Xml='<Project><PropertyGroup><AssemblyName>..\escape</AssemblyName></PropertyGroup></Project>';Error='ProjectAssemblyNameInvalid: *Proj.csproj'}
        @{Label='an AssemblyName with a Kelvin sign, which a comparison without case takes for the letter K';Xml="<Project><PropertyGroup><AssemblyName>Quietly.$([char]0x212A)</AssemblyName></PropertyGroup></Project>";Error='ProjectAssemblyNameInvalid: *Proj.csproj'}
        @{Label='a DTD';Xml='<!DOCTYPE Project><Project />';Error='*ProjectDtdRejected*'}
    ) {
        { & $script:shapeOf $Xml } | Should -Throw $Error
    }
}

Describe 'Write-QuietBuildManifest and Test-QuietBuildManifest' {
    BeforeEach {
        $script:ws = New-TestWorkspace
        $script:output = 'src/Core/src/Quietly/lib/engine'
        $script:outputDirectory = [IO.Path]::Combine($script:ws.Root,'src','Core','src','Quietly','lib','engine')
        [void][IO.Directory]::CreateDirectory($script:outputDirectory)
        Copy-Item -LiteralPath $script:pesterAssembly -Destination ([IO.Path]::Combine($script:outputDirectory,'Quietly.Engine.dll'))
        $script:inputs = @(& $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project)
    }

    It 'records the source digest and the output binaries, then verifies them' {
        & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i } $script:ws.Root $script:ws.Project $script:output $script:inputs

        $manifest = & $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output
        $manifest.SchemaVersion | Should -Be 1
        $manifest.Project | Should -BeExactly $script:ws.Project
        $manifest.SourceSHA256 | Should -BeExactly (& $identityModule { param($i) Get-QuietManifestDigest $i } $script:inputs)
        @($manifest.Binaries.Path) | Should -Be @('Quietly.Engine.dll')
    }

    It 'leaves an older manifest out of the binaries it records' {
        foreach ($pass in 1, 2) { & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i } $script:ws.Root $script:ws.Project $script:output $script:inputs }
        @((& $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output).Binaries.Path) | Should -Be @('Quietly.Engine.dll')
    }

    It 'rejects a binary modified after the manifest was written' {
        & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i } $script:ws.Root $script:ws.Project $script:output $script:inputs
        [IO.File]::AppendAllText([IO.Path]::Combine($script:outputDirectory,'Quietly.Engine.dll'),'tamper')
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
            Should -Throw "SourcesChangedDuringBuild: $($script:ws.Project)"
    }

    It 'requires a ReadyToRun native header when ReadyToRun is declared' {
        { & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i -ReadyToRun } $script:ws.Root $script:ws.Project $script:output $script:inputs } |
            Should -Throw "ReadyToRunImageMissing: $($script:output)"
    }

    It 'looks for the ReadyToRun image under the assembly name the project declares, and reports it missing' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Directory,'Proj.csproj'),'<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><AssemblyName>Quietly.Git.Parser</AssemblyName></PropertyGroup><ItemGroup><Compile Include="Program.cs" /><PackageReference Include="Newtonsoft.Json" /></ItemGroup></Project>',[Text.UTF8Encoding]::new($false))
        $inputs = @(& $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project)
        { & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i -ReadyToRun } $script:ws.Root $script:ws.Project $script:output $inputs } |
            Should -Throw '*ReadyToRunImageMissing: src/Core/src/Quietly/lib/engine*'
        Copy-Item -LiteralPath ([object].Assembly.Location) -Destination ([IO.Path]::Combine($script:outputDirectory,'Quietly.Git.Parser.dll'))
        { & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i -ReadyToRun } $script:ws.Root $script:ws.Project $script:output $inputs } |
            Should -Not -Throw
        (& $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output).ReadyToRun | Should -BeTrue
    }

    It 'reports a missing manifest' {
        { & $identityModule { param($w,$o) Test-QuietBuildManifest $w $o } $script:ws.Root $script:output } | Should -Throw "BuildManifestMissing: $($script:output)"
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
        $script:packagesDigest = { ((& $script:inputsOf) | Where-Object Path -EQ 'Directory.Packages.props').SHA256 }
        $script:usedVersion = '<PackageVersion Include="Newtonsoft.Json" Version="13.0.3" />'
        $script:unusedVersion = '<PackageVersion Include="Unused.Package" Version="1.0.0" />'
        $script:unnamedVersion = '<PackageVersion Version="9.9.9" />'
    }

    It 'keeps the version that a reference names by <_>, and a version without a name' -ForEach @('Include', 'Update') {
        & $script:writePackages "<Project><ItemGroup>$usedVersion$unusedVersion$unnamedVersion</ItemGroup></Project>"
        & $script:writeProject "<Project><ItemGroup><PackageReference $_=`"Newtonsoft.Json`" /></ItemGroup></Project>"
        & $script:packagesDigest | Should -BeExactly (Get-TextDigest "<Project><ItemGroup>$usedVersion$unnamedVersion</ItemGroup></Project>")
    }

    It 'keeps every version for a project with <Label>' -ForEach @(
        @{ Label = 'a reference named by a property'; Content = '<ItemGroup><PackageReference Include="$(Dynamic)" /></ItemGroup>' }
        @{ Label = 'a reference without a name'; Content = '<ItemGroup><PackageReference Version="1.0.0" /></ItemGroup>' }
        @{ Label = 'an import'; Content = '<Import Project="$(Other).props" />' }
    ) {
        $text = "<Project><ItemGroup>$usedVersion$unusedVersion</ItemGroup></Project>"
        & $script:writePackages $text
        & $script:writeProject "<Project>$Content</Project>"
        & $script:packagesDigest | Should -BeExactly (Get-TextDigest $text)
    }

    It 'removes the unused versions when transitive pinning is turned off, whatever the case of the value' {
        $off = '<PropertyGroup><CentralPackageTransitivePinningEnabled>False</CentralPackageTransitivePinningEnabled></PropertyGroup>'
        & $script:writePackages "<Project>$off<ItemGroup>$usedVersion$unusedVersion</ItemGroup></Project>"
        & $script:packagesDigest | Should -BeExactly (Get-TextDigest "<Project>$off<ItemGroup>$usedVersion</ItemGroup></Project>")
    }

    It 'does not take an import with a property for a file name' {
        $null = New-QuietTestFile ([IO.Path]::Combine($script:ws.Root,'src','Core','src','$(Other).props')) '<Project />'
        & $script:writeProject '<Project><Import Project="..\$(Other).props" /></Project>'
        @((& $script:inputsOf).Path | Where-Object { $_ -like '*Other*' }) | Should -BeNullOrEmpty
    }

    It 'records the root policies, the inherited ones and the build scripts once each' {
        $contracts = @('scripts/Build-Workspace.ps1','scripts/lib/SourceIdentity.psm1','scripts/lib/WorkspaceProjects.psm1','scripts/lib/WorkspacePublication.psm1')
        $files = @('Directory.Build.props','src/Directory.Build.targets') + $contracts
        foreach ($file in $files) { $null = New-QuietTestFile ([IO.Path]::Combine($script:ws.Root,$file)) "<Project><!-- $file --></Project>" }
        $records = & $script:inputsOf
        @($records.Path | Group-Object | Where-Object Count -NE 1) | Should -BeNullOrEmpty
        foreach ($file in $files) { ($records | Where-Object Path -CEQ $file).SHA256 | Should -BeExactly (Get-TextDigest "<Project><!-- $file --></Project>") }
        @($records.Path) | Should -Be (@('src/Core/src/Quietly/Program.cs','src/Core/src/Quietly/Proj.csproj','global.json','Directory.Packages.props','Directory.Build.props','src/Directory.Build.targets') + $contracts)
    }

    It 'records the protocol for the project <Name>: <Recorded>' -ForEach @(@{ Name = 'Quietly.Engine.csproj'; Recorded = $true }, @{ Name = 'quietly.engine.csproj'; Recorded = $false }) {
        $null = New-QuietTestFile ([IO.Path]::Combine($script:ws.Directory,'protocol.json')) '{"Version":1}'
        $null = New-QuietTestFile ([IO.Path]::Combine($script:ws.Directory,'engine',$Name)) '<Project />'
        $records = @(& $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root "src/Core/src/Quietly/engine/$Name")
        $protocol = $records | Where-Object Path -CEQ 'src/Core/src/Quietly/protocol.json'
        if ($Recorded) { $protocol.SHA256 | Should -BeExactly (Get-TextDigest '{"Version":1}') } else { $protocol | Should -BeNullOrEmpty }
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
        $script:reads = [Collections.Generic.List[string]]::new()
        $records = Use-QuietTestFunctionDouble -Module $identityModule -Doubles @{ 'Get-Content' = { param($LiteralPath,[switch]$Raw,$Encoding) $script:reads.Add([IO.Path]::GetFileName($LiteralPath)); Microsoft.PowerShell.Management\Get-Content -LiteralPath $LiteralPath -Raw:$Raw -Encoding $Encoding } } -Action { & $script:inputsOf }
        @($records.Path | Where-Object { $_ -like '*/Lib/Lib.csproj' }) | Should -HaveCount 1
        $script:reads | Should -Be @('Proj.csproj','Lib.csproj')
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
        $script:output = 'src/Core/src/Quietly/lib/engine'
        $script:outputDirectory = [IO.Path]::Combine($script:ws.Root,'src','Core','src','Quietly','lib','engine')
        [void][IO.Directory]::CreateDirectory($script:outputDirectory)
        Copy-Item -LiteralPath $script:pesterAssembly -Destination ([IO.Path]::Combine($script:outputDirectory,'Quietly.Engine.dll'))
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
        & $script:editManifest { param($m) $m.Binaries[0].Path = 'sub/Quietly.Engine.dll' }
        { & $script:test } | Should -Throw '*BuildManifestUnsafePath*'
    }

    It 'refuses a <Label> digest in lower case, which this library never writes' -ForEach @(
        @{ Label = 'source'; Change = { param($m) $m.SourceSHA256 = $m.SourceSHA256.ToLowerInvariant() }; Error = 'StaleBuild: *' }
        @{ Label = 'binary'; Change = { param($m) $m.Binaries[0].SHA256 = $m.Binaries[0].SHA256.ToLowerInvariant() }; Error = 'BuildBinaryMismatch: *' }
    ) {
        & $script:editManifest $Change
        { & $script:test } | Should -Throw $Error
    }

    It 'refuses a declared ReadyToRun image without a native header' {
        & $script:editManifest { param($m) $m.ReadyToRun = $true }
        { & $script:test } | Should -Throw "ReadyToRunImageMissing: $($script:output)"
    }

    It 'refuses a runtime publication whose platform target <Case>' -ForEach @(
        @{ Case = 'is not catalogued'; Rid = 'linux-riscv64'; Platform = 'x64' }
        @{ Case = 'differs from the catalogue'; Rid = 'linux-x64'; Platform = 'arm64' }
        @{ Case = 'differs from the catalogue by case only'; Rid = 'linux-x64'; Platform = 'X64' }
    ) {
        & $script:editManifest { param($m) $m.RuntimeIdentifier = $Rid; $m.PlatformTarget = $Platform }
        { & $script:test } | Should -Throw '*EnginePublicationTargetInvalid*'
    }

    It 'checks a catalogued runtime publication' {
        & $script:editManifest { param($m) $m.RuntimeIdentifier = 'linux-x64'; $m.PlatformTarget = 'x64' }
        $script:checked = $null
        $manifest = Use-QuietTestFunctionDouble -Module $identityModule -Doubles @{ 'Assert-QuietRuntimePublication' = { param($Directory,$Target,$Assembly,[switch]$Library) $script:checked = '{0} {1} library={2}' -f $Target.Rid,$Assembly,[bool]$Library } } -Action { & $script:test }
        $manifest.RuntimeIdentifier | Should -BeExactly 'linux-x64'
        $script:checked | Should -BeExactly 'linux-x64 Quietly.Engine.dll library=False'
    }

    It 'checks the runtime publication of a library project without its apphost' {
        [IO.File]::WriteAllText([IO.Path]::Combine($script:ws.Directory,'Proj.csproj'),'<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><AssemblyName>Quietly.Engine</AssemblyName></PropertyGroup><ItemGroup><Compile Include="Program.cs" /><PackageReference Include="Newtonsoft.Json" /></ItemGroup></Project>',[Text.UTF8Encoding]::new($false))
        $inputs = @(& $identityModule { param($w,$p) Get-QuietBinaryInputs $w $p } $script:ws.Root $script:ws.Project)
        & $identityModule { param($w,$p,$o,$i) Write-QuietBuildManifest -WorkspaceRoot $w -Project $p -Output $o -Inputs $i } $script:ws.Root $script:ws.Project $script:output $inputs
        & $script:editManifest { param($m) $m.RuntimeIdentifier = 'linux-x64'; $m.PlatformTarget = 'x64' }
        $script:checked = $null
        $null = Use-QuietTestFunctionDouble -Module $identityModule -Doubles @{ 'Assert-QuietRuntimePublication' = { param($Directory,$Target,$Assembly,[switch]$Library) $script:checked = '{0} {1} library={2}' -f $Target.Rid,$Assembly,[bool]$Library } } -Action { & $script:test }
        $script:checked | Should -BeExactly 'linux-x64 Quietly.Engine.dll library=True'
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
        $identity.Repository.Revision | Should -Match '\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z'
        $identity.Repository.Tree | Should -Match '\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z'
        $identity.Repository.Dirty | Should -BeTrue -Because 'the transport origin is not committed'
        @($identity.Repository.Files.Path) | Should -Contain 'README.md'
        $identity.TransportOrigin.Source | Should -BeExactly 'fixture'
        @($identity.Builds) | Should -HaveCount 0
    }

    It 'asks Git for the revision, the tree, the remote and the state of a clean checkout' {
        $root = [IO.Path]::Combine($TestDrive,'asked-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'.git'))
        $script:asked = [Collections.Generic.List[string]]::new()
        $identity = & $script:identityOf $root @{
            'Read-QuietRepositoryValue' = { param($Path,$Arguments) $script:asked.Add($Arguments -join ' '); if ($Arguments[0] -cne 'status') { 'answer ' + $script:asked.Count } }
            'Get-QuietListedSourcePaths' = { ,[Collections.Generic.HashSet[string]]::new() }
        }
        $script:asked | Should -BeExactly @('rev-parse --verify HEAD','rev-parse --verify HEAD^{tree}','remote get-url origin','status --porcelain=v1')
        $identity.SchemaVersion | Should -Be 3
        $identity.Repository.Name | Should -BeExactly 'Quietly'
        $identity.Repository.Revision, $identity.Repository.Tree, $identity.Repository.Remote | Should -BeExactly @('answer 1','answer 2','answer 3')
        $identity.Repository.Dirty | Should -BeExactly $false
    }

    It 'records a plain directory without Git, builds or a transport origin' {
        $root = [IO.Path]::Combine($TestDrive,'plain-'+[guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($root,'README.md')) 'plain'
        $identity = & $script:identityOf $root @{
            'Invoke-CiProcess' = { throw 'UnexpectedGitCommand' }
            'Get-QuietWorkspaceBuildSelection' = { throw 'UnexpectedBuildSelection' }
            'Get-QuietRuntimeTargets' = { throw 'UnexpectedRuntimeTargets' }
        }
        $identity.Repository.Revision, $identity.Repository.Tree, $identity.Repository.Remote | Should -Be @($null,$null,$null)
        $identity.Repository.Dirty | Should -BeExactly $false
        @($identity.Repository.Files.Path) | Should -Be @('README.md')
        @($identity.Builds) | Should -HaveCount 0
        $identity.TransportOrigin | Should -BeNullOrEmpty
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

    It 'verifies the selected builds, the engine of each existing runtime and each announced ReadyToRun slot once' {
        $root = [IO.Path]::Combine($TestDrive,'plain-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'src','Core','src','Quietly','lib','engine','linux-x64'))
        $script:verified = [Collections.Generic.List[string]]::new()
        $doubles = @{
            'Get-QuietWorkspaceBuildSelection' = { @('Box') }
            'Get-QuietWorkspaceBuildProjects' = { @([pscustomobject]@{ Package = 'Box'; Output = 'out/box' }, [pscustomobject]@{ Package = 'Other'; Output = 'out/other' }) }
            'Get-QuietRuntimeTargets' = { @([pscustomobject]@{ Rid = 'linux-x64' }, [pscustomobject]@{ Rid = 'linux-arm64' }) }
            'Test-QuietBuildManifest' = { param($WorkspaceRoot,$Output) $script:verified.Add($Output); [pscustomobject]@{ Output = $Output; ReadyToRunTargets = @(if ($Output -ceq 'src/Core/src/Quietly/lib/engine') { 'linux-x64'; 'linux-arm64' }) } }
        }
        $identity = & $script:identityOf $root $doubles @{ IncludeBinaries = $true; Suite = 'Box' }
        # linux-x64 exists and is verified once; linux-arm64 is announced but missing, so it is verified anyway.
        @($script:verified) | Should -Be @('out/box','src/Core/src/Quietly/lib/engine/linux-x64','src/Core/src/Quietly/lib/engine','src/Core/src/Quietly/lib/engine/linux-arm64')
        @($identity.Builds.Output) | Should -Be @('out/box','src/Core/src/Quietly/lib/engine/linux-x64','src/Core/src/Quietly/lib/engine/linux-arm64')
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
