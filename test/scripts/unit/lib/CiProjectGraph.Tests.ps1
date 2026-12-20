#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $graphModule = Import-QuietTestLibrary -Name 'CiProjectGraph'
    $null = Import-QuietTestLibrary -Name 'Ci.Process'
}

Describe 'Read-QuietBuildXml' {
    It 'treats an empty baseline as an empty Project document' {
        $xml = & $graphModule { Read-QuietBuildXml '' }
        $xml.DocumentElement.LocalName | Should -BeExactly 'Project'
        $xml.DocumentElement.ChildNodes.Count | Should -Be 0
    }

    It 'parses a Project document with its children' {
        $xml = & $graphModule { Read-QuietBuildXml '<Project><PropertyGroup><A>1</A></PropertyGroup></Project>' }
        $xml.SelectSingleNode('//PropertyGroup/A').InnerText | Should -BeExactly '1'
    }

    It 'rejects DTD and entity declarations before parsing' {
        { & $graphModule { Read-QuietBuildXml '<!DOCTYPE Project [<!ENTITY x "y">]><Project/>' } } | Should -Throw '*CiBuildXmlDtdRejected*'
        { & $graphModule { Read-QuietBuildXml '<!ENTITY x "y"><Project/>' } } | Should -Throw '*CiBuildXmlDtdRejected*'
    }

    It 'rejects a document whose root is not Project' {
        { & $graphModule { Read-QuietBuildXml '<Other/>' } } | Should -Throw '*CiBuildXmlRootInvalid*'
    }
}

Describe 'Get-QuietPackageDeclarations' {
    It 'keys declarations case-insensitively and reads Include and Update identifiers' {
        $text = @'
<Project>
  <ItemGroup>
    <PackageVersion Include="Newtonsoft.Json" Version="13.0.3" />
    <PackageVersion Update="xunit" Version="2.9.0" />
  </ItemGroup>
</Project>
'@
        $map = & $graphModule { param($t) Get-QuietPackageDeclarations $t } $text
        @($map.Keys | Sort-Object) | Should -Be @('newtonsoft.json','xunit')
        $map['newtonsoft.json'][0] | Should -BeExactly '13.0.3|||'
        $map['xunit'][0] | Should -BeExactly '2.9.0|||'
    }

    It 'reads a version element, the item and parent conditions, and the referenced property values' {
        $text = @'
<Project>
  <PropertyGroup>
    <XunitVersion>2.9.0</XunitVersion>
  </PropertyGroup>
  <ItemGroup Condition="'$(Configuration)'=='Release'">
    <PackageVersion Include="xunit"><Version>$(XunitVersion)</Version></PackageVersion>
  </ItemGroup>
</Project>
'@
        $map = & $graphModule { param($t) Get-QuietPackageDeclarations $t } $text
        $value = $map['xunit'][0]
        $value | Should -BeExactly "`$(XunitVersion)||'`$(Configuration)'=='Release'|<XunitVersion>2.9.0</XunitVersion>"
    }

    It 'ignores entries without an identifier and keeps duplicate declarations' {
        $text = '<Project><ItemGroup><PackageVersion Version="1.0.0" /><PackageVersion Include="a" Version="1" /><PackageVersion Include="a" Version="2" /></ItemGroup></Project>'
        $map = & $graphModule { param($t) Get-QuietPackageDeclarations $t } $text
        @($map.Keys) | Should -Be @('a')
        $map['a'].Count | Should -Be 2
    }
}

Describe 'Get-QuietChangedPackages' {
    BeforeAll {
        $script:central = @'
<Project><ItemGroup>
  <PackageVersion Include="Alpha" Version="1.0.0" />
  <PackageVersion Include="Beta" Version="2.0.0" />
</ItemGroup></Project>
'@
    }

    It 'ignores whitespace and declaration order' {
        $reordered = '<Project><ItemGroup><PackageVersion Include="Beta" Version="2.0.0"/><PackageVersion Include="Alpha" Version="1.0.0"/></ItemGroup></Project>'
        @(& $graphModule { param($a,$b) Get-QuietChangedPackages $a $b } $script:central $reordered) | Should -BeNullOrEmpty
    }

    It 'reports a changed version, an added package and a removed package in sorted order' {
        $after = '<Project><ItemGroup><PackageVersion Include="Alpha" Version="1.1.0" /><PackageVersion Include="Gamma" Version="3.0.0" /></ItemGroup></Project>'
        @(& $graphModule { param($a,$b) Get-QuietChangedPackages $a $b } $script:central $after) | Should -Be @('alpha','beta','gamma')
    }

    It 'treats a missing side as an empty declaration set' {
        @(& $graphModule { param($a,$b) Get-QuietChangedPackages $a $b } '' $script:central) | Should -Be @('alpha','beta')
    }
}

Describe 'Get-QuietEvaluatedProjectInputs' {
    BeforeEach {
        $script:workspace = [IO.Path]::Combine($TestDrive,'workspace-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:workspace)
        $script:msbuildCalls = [Collections.Generic.List[object]]::new()
        $script:msbuildText = '{"Items":{"PackageReference":[]}}'
        $script:msbuildOutcome = 'Success'
        Mock Invoke-CiProcess -ModuleName 'CiProjectGraph' {
            $script:msbuildCalls.Add([pscustomobject]@{ FilePath=$FilePath; ArgumentList=@($ArgumentList); WorkingDirectory=$WorkingDirectory })
            & $OnOutput @{Stream='stdout';Text=$script:msbuildText} $State
            @{Outcome=$script:msbuildOutcome;ExitCode=0}
        }
    }

    It 'evaluates the project once per declared framework with dotnet msbuild and returns the parsed items' {
        $project = [pscustomobject]@{ Path='src/App/App.csproj'; Frameworks=@('net10.0','net11.0') }

        $results = @(& $graphModule { param($w,$p) Get-QuietEvaluatedProjectInputs -WorkspaceRoot $w -Project $p } $script:workspace $project)

        $results.Count | Should -Be 2
        $results[0].Items.PackageReference.Count | Should -Be 0
        $script:msbuildCalls.Count | Should -Be 2
        $script:msbuildCalls[0].FilePath | Should -BeExactly 'dotnet'
        $script:msbuildCalls[0].WorkingDirectory | Should -BeExactly $script:workspace
        $script:msbuildCalls[0].ArgumentList[0] | Should -BeExactly 'msbuild'
        $script:msbuildCalls[0].ArgumentList | Should -Contain '-p:Configuration=Release'
        $script:msbuildCalls[0].ArgumentList | Should -Contain '-p:TargetFramework=net10.0'
        $script:msbuildCalls[1].ArgumentList | Should -Contain '-p:TargetFramework=net11.0'
    }

    It 'evaluates once without a target framework when none is declared or the framework is a property' {
        $project = [pscustomobject]@{ Path='src/App/App.csproj'; Frameworks=@() }
        @(& $graphModule { param($w,$p) Get-QuietEvaluatedProjectInputs -WorkspaceRoot $w -Project $p } $script:workspace $project).Count | Should -Be 1
        $script:msbuildCalls[0].ArgumentList | Should -Not -Contain '-p:TargetFramework='

        $script:msbuildCalls.Clear()
        $property = [pscustomobject]@{ Path='src/App/App.csproj'; Frameworks=@('$(TargetFrameworks)') }
        @(& $graphModule { param($w,$p) Get-QuietEvaluatedProjectInputs -WorkspaceRoot $w -Project $p } $script:workspace $property).Count | Should -Be 1
        @($script:msbuildCalls[0].ArgumentList | Where-Object { $_ -like '-p:TargetFramework=*' }).Count | Should -Be 0
    }

    It 'fails with the project path when msbuild evaluation fails' {
        $script:msbuildOutcome = 'Failed'
        $project = [pscustomobject]@{ Path='src/App/App.csproj'; Frameworks=@() }
        { & $graphModule { param($w,$p) Get-QuietEvaluatedProjectInputs -WorkspaceRoot $w -Project $p } $script:workspace $project } |
            Should -Throw '*CiProjectEvaluationFailed: src/App/App.csproj*'
    }

    It 'stops when the evaluation output exceeds the 4 MiB budget' {
        $script:msbuildText = 'x' * 4194305
        $project = [pscustomobject]@{ Path='src/App/App.csproj'; Frameworks=@() }
        { & $graphModule { param($w,$p) Get-QuietEvaluatedProjectInputs -WorkspaceRoot $w -Project $p } $script:workspace $project } |
            Should -Throw '*CiEvaluationOutputBudget*'
    }
}

Describe 'Get-QuietCiProjectGraph' {
    BeforeAll {
        function Write-GraphFile {
            param([string]$Root,[string]$Path,[string]$Text)
            $full = [IO.Path]::Combine($Root,$Path)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($full))
            [IO.File]::WriteAllText($full,$Text,[Text.UTF8Encoding]::new($false))
        }
        # Core owns Native, which inherits group build files; the test companion owns a plain Fixture project.
        function New-GraphWorkspace {
            $root = [IO.Path]::Combine($TestDrive,'graph-' + [guid]::NewGuid().ToString('N'))
            $core = 'src/Core/src/Quietly'
            $tests = 'src/Core/test/Quietly.Tests'
            Write-GraphFile $root "$core/Quietly.psd1" "@{ ModuleVersion = '1.0.0' }"
            Write-GraphFile $root "$tests/Quietly.Tests.psd1" "@{ ModuleVersion = '1.0.0'; RequiredModules = @('Quietly') }"
            Write-GraphFile $root "$core/Native/Native.csproj" @'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFrameworks>net10.0;net8.0</TargetFrameworks></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Direct.Package" Version="2.0" Condition="'$(X)' == '1'" />
    <PackageReference Update="Direct.Updated" VersionOverride="3.0" />
    <ProjectReference Include="$(Root)/Other.csproj" />
    <ProjectReference Include="../Helper/Helper.csproj" />
  </ItemGroup>
  <Import Project="local.props" />
  <Import Project="$(Custom).props" />
</Project>
'@
            Write-GraphFile $root "$core/Native/local.props" '<Project />'
            Write-GraphFile $root "$core/Helper/Helper.csproj" '<Project />'
            Write-GraphFile $root 'src/Core/src/Directory.Build.props' @'
<Project>
  <ItemGroup><PackageReference Include="Shared.Analyzer" /></ItemGroup>
  <Import Project="../../../build/common.props" />
  <Import Project="../../../build/missing.props" />
</Project>
'@
            Write-GraphFile $root 'build/common.props' @'
<Project>
  <ItemGroup>
    <ProjectReference Include="../src/Core/src/Quietly/Helper/Helper.csproj" />
    <ProjectReference Include="$(Shared)/Any.csproj" />
  </ItemGroup>
  <Import Project="deeper.targets" />
  <Import Project="../src/Core/src/Directory.Build.props" />
</Project>
'@
            Write-GraphFile $root 'build/deeper.targets' '<Project><ItemGroup><PackageReference Update="Deep.Package" Version="1.0" /></ItemGroup></Project>'
            Write-GraphFile $root 'nuget.config' '<configuration />'
            Write-GraphFile $root "$tests/Fixture/Fixture.csproj" '<Project><PropertyGroup><TargetFramework>net10.0</TargetFramework></PropertyGroup></Project>'
            $root
        }
    }

    BeforeEach {
        $script:graphRoot = New-GraphWorkspace
    }

    It 'reads direct and inherited packages, references and imports without evaluating' {
        $records = @(& $graphModule { param($r) Get-QuietCiProjectGraph -WorkspaceRoot $r } $script:graphRoot)
        $records.Count | Should -Be 3
        $native = $records | Where-Object Path -Like '*Native.csproj'
        $native.Module | Should -BeExactly 'Quietly'
        $native.Group | Should -BeExactly 'Core'
        $native.IsTest | Should -BeFalse
        @($native.Packages.Name) | Should -Be @('Direct.Package','Direct.Updated','Shared.Analyzer','Deep.Package')
        $native.Packages[0].Condition | Should -BeExactly "'`$(X)' == '1'"
        $native.Packages[1].VersionOverride | Should -BeExactly '3.0'
        $native.References | Should -Be @('src/Core/src/Quietly/Helper/Helper.csproj')
        # A case-insensitive file system also finds NuGet.Config under the name nuget.config.
        @($native.Imports | Where-Object { $_ -cne 'NuGet.Config' }) | Should -Be @('build/common.props','build/deeper.targets','build/missing.props','nuget.config','src/Core/src/Directory.Build.props','src/Core/src/Quietly/Native/local.props')
        $native.Frameworks | Should -Be @('net10.0','net8.0')
        $native.RequiresEvaluation | Should -BeTrue
        $native.EvaluationFailure | Should -BeNullOrEmpty
        $fixture = $records | Where-Object Path -Like '*Fixture.csproj'
        $fixture.IsTest | Should -BeTrue
        @($fixture.Imports | Where-Object { $_ -cne 'NuGet.Config' }) | Should -Be @('nuget.config')
        $fixture.RequiresEvaluation | Should -BeFalse
    }

    It 'adds evaluated packages, references and workspace imports' {
        $script:graphOutside = [IO.Path]::Combine($TestDrive,'sdk','Sdk.targets')
        $doubles = @{ 'Get-QuietEvaluatedProjectInputs' = { param($WorkspaceRoot,$Project)
            $script:evaluated += @($Project.Path)
            @{ Items = @{ PackageReference = @(@{ Identity = 'Evaluated.Package'; Version = '4.0'; VersionOverride = '' },@{ Identity = '' }); ProjectReference = @(@{ Identity = '../Evaluated/Evaluated.csproj' }) }
               Properties = @{ MSBuildAllProjects = ([IO.Path]::Combine($WorkspaceRoot,'build','evaluated.props') + ';' + $script:graphOutside) } }
        } }
        $script:evaluated = @()
        Use-QuietTestFunctionDouble -Module $graphModule -Doubles $doubles -Action {
            $script:records = @(& $graphModule { param($r) Get-QuietCiProjectGraph -WorkspaceRoot $r -Evaluate } $script:graphRoot)
        }
        $script:evaluated.Count | Should -Be 2
        $native = $script:records | Where-Object Path -Like '*Native.csproj'
        $native.EvaluationFailure | Should -BeNullOrEmpty
        ($native.Packages | Where-Object Condition -EQ 'Evaluated').Name | Should -BeExactly 'Evaluated.Package'
        $native.References | Should -Contain 'src/Core/src/Quietly/Evaluated/Evaluated.csproj'
        $native.Imports | Should -Contain 'build/evaluated.props'
        $native.Imports | Should -Not -Contain ($script:graphOutside.Replace('\','/'))
    }

    It 'records an evaluation failure: <Name>' -ForEach @(
        @{ Name = 'no evaluation'; Mode = 'empty'; Expected = 'CiProjectEvaluationEmpty' }
        @{ Name = 'a reference outside the workspace'; Mode = 'outside'; Expected = 'CiProjectReferenceOutsideWorkspace' }
    ) {
        $script:evaluationMode = $Mode
        $script:outsideReference = [IO.Path]::Combine($TestDrive,'outside','Outside.csproj')
        $doubles = @{ 'Get-QuietEvaluatedProjectInputs' = { param($WorkspaceRoot,$Project)
            if ($script:evaluationMode -ceq 'outside') { @{ Items = @{ ProjectReference = @(@{ Identity = $script:outsideReference }) }; Properties = @{} } }
        } }
        Use-QuietTestFunctionDouble -Module $graphModule -Doubles $doubles -Action {
            $script:records = @(& $graphModule { param($r) Get-QuietCiProjectGraph -WorkspaceRoot $r -Evaluate } $script:graphRoot)
        }
        ($script:records | Where-Object Path -Like '*Native.csproj').EvaluationFailure | Should -BeExactly $Expected
    }

    It 'rejects an import outside the workspace from <Name>' -ForEach @(
        @{ Name = 'the project'; File = 'src/Core/src/Quietly/Native/local.props'; Project = $true }
        @{ Name = 'an inherited file'; File = 'build/deeper.targets'; Project = $false }
    ) {
        $outside = [IO.Path]::Combine($TestDrive,'outside.props')
        if ($Project) {
            $native = [IO.Path]::Combine($script:graphRoot,'src/Core/src/Quietly/Native/Native.csproj')
            [IO.File]::WriteAllText($native,"<Project><Import Project=`"$outside`" /></Project>")
        } else {
            [IO.File]::WriteAllText([IO.Path]::Combine($script:graphRoot,$File),"<Project><Import Project=`"$outside`" /></Project>")
        }
        { & $graphModule { param($r) Get-QuietCiProjectGraph -WorkspaceRoot $r } $script:graphRoot } | Should -Throw '*CiBuildImportOutsideWorkspace*'
    }
}
