#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:module=Import-QuietTestLibrary -Name 'WorkspaceLayout'
    $script:libraryRoot=[IO.Path]::GetDirectoryName($script:module.Path)
    # Both migration helpers import these lazily; preload them so module-scoped doubles can bind.
    & $script:module {
        $library=Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        Import-Module ([IO.Path]::Combine($library,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
        Import-Module ([IO.Path]::Combine($library,'SourceIdentity.psm1')) -DisableNameChecking -ErrorAction Stop
    }
    $script:newRoot={
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($root)
        $root
    }
    $script:mkdir={param([string]$Root,[string]$Relative) [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($Root,$Relative))}
    $script:read={param([string]$Path) [IO.File]::ReadAllText($Path)}
    $script:transcribe={
        param([scriptblock]$Action)
        $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=& $Action}finally{$null=Stop-Transcript}
        ([IO.File]::ReadAllText($transcript)) -replace '\s+',' '
    }
}

Describe 'Get-QuietModuleName' {
    It 'names the <Label> <Expected>' -ForEach @(
        @{Label='Core module';Group='Core';Test=$false;Expected='Quietly'}
        @{Label='Core test companion';Group='Core';Test=$true;Expected='Quietly.Tests'}
        @{Label='Git module';Group='Git';Test=$false;Expected='Quietly.Git'}
        @{Label='Git test companion';Group='Git';Test=$true;Expected='Quietly.Git.Tests'}
        @{Label='group that differs from Core by case';Group='core';Test=$false;Expected='Quietly.core'}
    ) {
        Get-QuietModuleName -Group $Group -Test:$Test|Should -BeExactly $Expected
    }
}

Describe 'ConvertFrom-QuietModuleName' {
    It 'reads <Name> as the group <Group>' -ForEach @(
        @{Name='Quietly';Group='Core';IsTest=$false}
        @{Name='Quietly.Tests';Group='Core';IsTest=$true}
        @{Name='Quietly.Git';Group='Git';IsTest=$false}
        @{Name='Quietly.Git.Tests';Group='Git';IsTest=$true}
        @{Name='Quietly.Tests.Tests';Group='Tests';IsTest=$true}
        @{Name='Quietly.Alpha.Beta';Group='Alpha.Beta';IsTest=$false}
        @{Name='Quietly.Git.tests';Group='Git.tests';IsTest=$false}
    ) {
        $identity=ConvertFrom-QuietModuleName -Name $Name
        $identity.Group|Should -BeExactly $Group
        $identity.IsTest|Should -BeExactly $IsTest
    }

    It 'returns nothing for <Label>' -ForEach @(
        @{Label='an empty name';Name=''}
        @{Label='a lower-case name';Name='quietly'}
        @{Label='an upper-case name';Name='QUIETLY.Git'}
        @{Label='a name with a prefix';Name='My.Quietly'}
        @{Label='a longer first word';Name='Quietlyx'}
        @{Label='a trailing dot';Name='Quietly.'}
        @{Label='a lower-case group';Name='Quietly.git'}
        @{Label='the root solution file';Name='Quietly.slnx'}
        @{Label='another separator';Name='Quietly-Git'}
        @{Label='a trailing line feed';Name="Quietly.Git`n"}
        @{Label='a foreign test companion';Name='Other.Tests'}
    ) {
        ConvertFrom-QuietModuleName -Name $Name|Should -BeNullOrEmpty
    }

    It 'reads back the name of <Group>' -ForEach @(@{Group='Core'},@{Group='Git'},@{Group='Vagrant'}) {
        foreach($test in $false,$true){
            $identity=ConvertFrom-QuietModuleName -Name (Get-QuietModuleName -Group $Group -Test:$test)
            $identity.Group|Should -BeExactly $Group
            $identity.IsTest|Should -BeExactly $test
        }
    }
}

Describe 'Resolve-QuietWorkspacePath' {
    BeforeEach {
        $root=& $script:newRoot
        $core='Quietly'
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='a rooted path';Relative=$null}
        @{Label='a parent segment';Relative='scripts/../../x'}
        @{Label='a backslash parent segment';Relative='scripts\..\x'}
    ) {
        $value=if($null -eq $Relative){[IO.Path]::Combine($TestDrive,'x')}else{$Relative}
        {Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $value}|Should -Throw -ExpectedMessage 'WorkspaceRelativePathInvalid'
    }

    It 'combines a path that names no module' {
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath 'scripts/lib'|Should -BeExactly ([IO.Path]::Combine($root,'scripts/lib'))
    }

    It 'resolves a module in its conventional group' {
        & $script:mkdir $root "src/Core/src/$core"
        & $script:mkdir $root 'src/Core/test/Quietly.Tests'
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $core|Should -BeExactly ([IO.Path]::Combine($root,'src','Core','src',$core))
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "$core/lib/engine"|Should -BeExactly ([IO.Path]::Combine($root,'src','Core','src',$core,'lib/engine'))
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath 'Quietly.Tests\run.ps1'|Should -BeExactly ([IO.Path]::Combine($root,'src','Core','test','Quietly.Tests','run.ps1'))
    }

    It 'finds a module declared in another solution group' {
        & $script:mkdir $root "src/Platform/src/$core"
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "$core/x.psd1"|Should -BeExactly ([IO.Path]::Combine($root,'src','Platform','src',$core,'x.psd1'))
    }

    It 'finds a module grouped directly under the checkout' {
        & $script:mkdir $root "Platform/src/$core"
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $core|Should -BeExactly ([IO.Path]::Combine($root,'Platform','src',$core))
    }

    It 'ignores directories that are not group names' {
        & $script:mkdir $root "lower/src/$core"
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $core|Should -BeExactly ([IO.Path]::Combine($root,'src','Core','src',$core))
    }

    It 'refuses a module present in two groups' {
        & $script:mkdir $root "src/One/src/$core"
        & $script:mkdir $root "src/Two/src/$core"
        {Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $core}|Should -Throw -ExpectedMessage "WorkspaceProjectNameCollision: $core"
    }

    It 'falls back to a flat legacy module directory' {
        & $script:mkdir $root $core
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "$core/a/b"|Should -BeExactly ([IO.Path]::Combine($root,$core,'a/b'))
    }

    It 'maps a grouped path to its legacy directory only when the grouped one is missing' {
        & $script:mkdir $root $core
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "src/Core/src/$core/README.md"|Should -BeExactly ([IO.Path]::Combine($root,$core,'README.md'))
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "src/Core/src/$core"|Should -BeExactly ([IO.Path]::Combine($root,$core))
        & $script:mkdir $root "src/Core/src/$core"
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "src/Core/src/$core/README.md"|Should -BeExactly ([IO.Path]::Combine($root,"src/Core/src/$core/README.md"))
    }

    It 'maps a backslash-separated grouped path to its legacy directory' {
        & $script:mkdir $root $core
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "src\Core\src\$core\README.md"|Should -BeExactly ([IO.Path]::Combine($root,$core,'README.md'))
    }

    It 'maps only a grouped path written in the exact case of the layout (<Relative>)' -ForEach @(
        @{Relative='SRC/Core/src/Quietly/README.md'}
        @{Relative='src/core/src/Quietly/README.md'}
        @{Relative='src/Core/SRC/Quietly/README.md'}
        @{Relative='src/Core/Test/Quietly/README.md'}
    ) {
        & $script:mkdir $root $core
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $Relative|Should -BeExactly ([IO.Path]::Combine($root,$Relative))
    }

    It 'takes only an identity written in its exact case for a module (<Relative>)' -ForEach @(
        @{Relative='quietly/x'}
        @{Relative='QUIETLY/x'}
        @{Relative='quietly.Git/x'}
        @{Relative='QUIETLY.Git.Tests/x'}
        @{Relative='Quietly.git/x'}
    ) {
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $Relative|Should -BeExactly ([IO.Path]::Combine($root,$Relative))
    }

    It 'looks for groups without an error in a checkout that has no src directory' {
        & $script:mkdir $root $core
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "$core/a" -ErrorAction Stop|Should -BeExactly ([IO.Path]::Combine($root,$core,'a'))
        & $script:mkdir $root "Platform/src/$core"
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "$core/a" -ErrorAction Stop|Should -BeExactly ([IO.Path]::Combine($root,'Platform','src',$core,'a'))
    }

    It 'prefers an existing grouped module directory over its legacy copy' {
        & $script:mkdir $root $core
        & $script:mkdir $root "src/Core/src/$core"
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "src/Core/src/$core"|Should -BeExactly ([IO.Path]::Combine($root,"src/Core/src/$core"))
    }

    It 'prefers the conventional src group over a same-named group at the checkout root' {
        & $script:mkdir $root "src/Core/src/$core"
        & $script:mkdir $root "Core/src/$core"
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $core|Should -BeExactly ([IO.Path]::Combine($root,'src','Core','src',$core))
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "$core/x"|Should -BeExactly ([IO.Path]::Combine($root,'src','Core','src',$core,'x'))
    }

    It 'counts only groups that actually contain the module' {
        & $script:mkdir $root 'src/Other/src'
        & $script:mkdir $root 'src/Empty'
        & $script:mkdir $root "src/Platform/src/$core"
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $core|Should -BeExactly ([IO.Path]::Combine($root,'src','Platform','src',$core))
    }

    It 'returns the conventional location of a module that does not exist yet' {
        Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath 'Quietly.New.Tests/x'|Should -BeExactly ([IO.Path]::Combine($root,'src','New','test','Quietly.New.Tests','x'))
    }
}

Describe 'Move-QuietWorkspaceProjects' {
    BeforeEach {
        $root=& $script:newRoot
        $name='Quietly.Box'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,$name,"$name.psd1")) "@{ ModuleVersion = '1.0.0'; PrivateData = @{ QuietCli = @{ Tests = 'x' } } }"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,$name,'README.md')) "[guide](../docs/guide.md#top) see ./$name/x"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'docs','guide.md')) "[box](../$name/README.md) and tag $name/v1.0.0`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'docs','audits','old.md')) "$name/x"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Build.ps1')) "`$p='$name/engine'"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'notes.bin')) "$name/x"
        $script:projects=@([pscustomobject]@{Name=$name;Path=$name;Directory=[IO.Path]::Combine($root,$name);SolutionGroup='Box';IsTest=$false})
        Mock Get-QuietWorkspaceProjects -ModuleName WorkspaceLayout {$script:projects}
        $target="src/Box/src/$name"
        $moved=[IO.Path]::Combine($root,'src','Box','src',$name)
    }

    It 'moves the module into its group and rewrites literal references' {
        $result=@(Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false)
        $result|Should -HaveCount 1
        $result[0].Source|Should -BeExactly $name
        $result[0].Destination|Should -BeExactly $target
        Test-Path -LiteralPath ([IO.Path]::Combine($root,$name))|Should -BeFalse
        & $script:read ([IO.Path]::Combine($moved,'README.md'))|Should -BeExactly "[guide](../../../../docs/guide.md#top) see ./$target/x"
        & $script:read ([IO.Path]::Combine($root,'docs','guide.md'))|Should -BeExactly "[box](../$target/README.md) and tag $name/v1.0.0`n"
        & $script:read ([IO.Path]::Combine($root,'scripts','Build.ps1'))|Should -BeExactly "`$p='$target/engine'"
        & $script:read ([IO.Path]::Combine($root,'docs','audits','old.md'))|Should -BeExactly "$name/x"
        & $script:read ([IO.Path]::Combine($root,'notes.bin'))|Should -BeExactly "$name/x"
        & $script:read ([IO.Path]::Combine($moved,"$name.psd1"))|Should -BeExactly "@{ ModuleVersion = '1.0.0'; PrivateData = @{ QuietCli=@{SolutionGroup='Box'; Tests = 'x' } } }"
    }

    It 'moves a module whose path matches its destination in another case only, and rewrites its references' {
        $script:projects[0].Path="SRC/Box/src/$name"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'cfg','case.txt')) "SRC/Box/src/$name/engine"
        # A reference by the bare module name is rewritten too, even though the module was not at the checkout root.
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'cfg','bare.txt')) "$name/engine and $name.psd1"
        $result=@(Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false)
        @($result.Destination)|Should -BeExactly @($target)
        Test-Path -LiteralPath ([IO.Path]::Combine($moved,"$name.psd1"))|Should -BeTrue
        & $script:read ([IO.Path]::Combine($root,'cfg','case.txt'))|Should -BeExactly "$target/engine"
        & $script:read ([IO.Path]::Combine($root,'cfg','bare.txt'))|Should -BeExactly "$target/engine and $name.psd1"
    }

    It 'declares the solution group in a manifest that writes QuietCli in another case' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,$name,"$name.psd1")) "@{ PrivateData = @{ quietcli = @{ Tests = 'x' } } }"
        $null=Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false
        & $script:read ([IO.Path]::Combine($moved,"$name.psd1"))|Should -BeExactly "@{ PrivateData = @{ QuietCli=@{SolutionGroup='Box'; Tests = 'x' } } }"
    }

    It 'rebases a markdown link with its whole fragment, and no link of a file whose extension is not exactly .md' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,$name,'guide','b.md')) '[guide](../../docs/guide.md#a#b)'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,$name,'NOTES.MD')) '[guide](../docs/guide.md)'
        $null=Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false
        & $script:read ([IO.Path]::Combine($moved,'guide','b.md'))|Should -BeExactly '[guide](../../../../../docs/guide.md#a#b)'
        & $script:read ([IO.Path]::Combine($moved,'NOTES.MD'))|Should -BeExactly '[guide](../docs/guide.md)'
    }

    It 'keeps an existing solution group declaration' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,$name,"$name.psd1")) "@{ PrivateData = @{ QuietCli = @{ SolutionGroup = 'Box' } } }"
        $null=Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false
        & $script:read ([IO.Path]::Combine($moved,"$name.psd1"))|Should -BeExactly "@{ PrivateData = @{ QuietCli = @{ SolutionGroup = 'Box' } } }"
    }

    It 'does nothing, without scanning or prompting, when every module is already in place' {
        $script:projects[0].Path=$target
        Mock Get-QuietSourceFiles -ModuleName WorkspaceLayout {throw 'SourceScanNotExpected'}
        @(Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false)|Should -HaveCount 0
        & $script:transcribe {Move-QuietWorkspaceProjects -WorkspaceRoot $root -WhatIf}|Should -Not -BeLike '*Migrate*'
        Test-Path -LiteralPath ([IO.Path]::Combine($root,$name))|Should -BeTrue
    }

    It 'routes a test companion into the test directory of its group' {
        $tests='Quietly.Box.Tests'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,$tests,"$tests.psd1")) "@{ PrivateData = @{ QuietCli = @{ } } }"
        $script:projects+=[pscustomobject]@{Name=$tests;Path=$tests;Directory=[IO.Path]::Combine($root,$tests);SolutionGroup='Box';IsTest=$true}
        $result=@(Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false)
        @($result.Destination)|Should -Be @($target,"src/Box/test/$tests")
        Test-Path -LiteralPath ([IO.Path]::Combine($root,'src','Box','test',$tests,"$tests.psd1"))|Should -BeTrue
    }

    It 'rewrites references in every reviewed text format' {
        $files=@('a.psm1','a.psd1','a.cs','a.csproj','a.json','a.yml','a.yaml','a.slnx','a.props','a.targets','a.code-workspace','.gitignore','.ignore','a.txt')
        foreach($file in $files){$null=New-QuietTestFile ([IO.Path]::Combine($root,'cfg',$file)) "$name/x"}
        $null=Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false
        foreach($file in $files){& $script:read ([IO.Path]::Combine($root,'cfg',$file))|Should -BeExactly "$target/x" -Because $file}
    }

    It 'writes rewritten files and manifests as LF UTF-8 without a byte-order mark and leaves untouched files byte for byte' {
        $crlf=[Text.Encoding]::UTF8.GetBytes("a`r`nb`r`n")
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'cfg','plain.txt')) ''
        [IO.File]::WriteAllBytes([IO.Path]::Combine($root,'cfg','plain.txt'),$crlf)
        $null=Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false
        [IO.File]::ReadAllBytes([IO.Path]::Combine($root,'cfg','plain.txt'))|Should -Be $crlf
        [IO.File]::ReadAllBytes([IO.Path]::Combine($root,'scripts','Build.ps1'))[0]|Should -Be ([byte][char]'$')
        [IO.File]::ReadAllBytes([IO.Path]::Combine($moved,"$name.psd1"))[0]|Should -Be ([byte][char]'@')
    }

    It 'refuses to rewrite a reviewed file that is not valid UTF-8' {
        $path=[IO.Path]::Combine($root,'cfg','bad.txt')
        $null=New-QuietTestFile $path ''
        $bytes=[byte[]](@(0xFF)+[Text.Encoding]::ASCII.GetBytes("$name/x"))
        [IO.File]::WriteAllBytes($path,$bytes)
        $failure=$null
        try{Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false}catch{$failure=$_}
        $failure.Exception.GetBaseException()|Should -BeOfType ([Text.DecoderFallbackException])
        [IO.File]::ReadAllBytes($path)|Should -Be $bytes
        Test-Path -LiteralPath ([IO.Path]::Combine($root,$name))|Should -BeTrue
    }

    It 'rebases only markdown links, from the new location of moved files' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,$name,'notes.txt')) '[guide](../docs/guide.md)'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,$name,'guide','a.md')) '[b](./b.md)'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,"$name.Extra",'README.md')) '[guide](../docs/guide.md)'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'docs','links.md')) '[b](../docs/guide.md#a/../..)'
        $null=Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false
        & $script:read ([IO.Path]::Combine($moved,'notes.txt'))|Should -BeExactly '[guide](../docs/guide.md)'
        & $script:read ([IO.Path]::Combine($moved,'guide','a.md'))|Should -BeExactly '[b](b.md)'
        & $script:read ([IO.Path]::Combine($root,"$name.Extra",'README.md'))|Should -BeExactly '[guide](../docs/guide.md)'
        & $script:read ([IO.Path]::Combine($root,'docs','links.md'))|Should -BeExactly '[b](guide.md#a/../..)'
    }

    It 'rewrites parent-relative references by the depth of the referring file, without touching name-prefixed siblings' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'cfg','rel.txt')) "'../$name/engine' '../$name.Extra/y'"
        $null=Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false
        & $script:read ([IO.Path]::Combine($root,'cfg','rel.txt'))|Should -BeExactly "'../$target/engine' '../$name.Extra/y'"
    }

    It 'rewrites the full previous path of a module that was not at the checkout root' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'old',$name,"$name.psd1")) "@{ PrivateData = @{ QuietCli = @{ SolutionGroup = 'Box' } } }"
        $script:projects[0].Path="old/$name"
        $script:projects[0].Directory=[IO.Path]::Combine($root,'old',$name)
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'cfg','ref.txt')) "old/$name/engine keep/old/$name/x old/$name.Extra/y"
        $null=Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false
        & $script:read ([IO.Path]::Combine($root,'cfg','ref.txt'))|Should -BeExactly "$target/engine keep/old/$name/x old/$name.Extra/y"
        Test-Path -LiteralPath ([IO.Path]::Combine($moved,"$name.psd1"))|Should -BeTrue
    }

    It 'refuses to overwrite an existing destination' {
        [void][IO.Directory]::CreateDirectory($moved)
        {Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage "WorkspaceMigrationDestinationExists: $target"
        & $script:read ([IO.Path]::Combine($root,'scripts','Build.ps1'))|Should -BeExactly "`$p='$name/engine'"
    }

    It 'refuses a destination outside the checkout' {
        $script:projects[0].SolutionGroup='..'
        $script:projects[0].Name='..'
        {Move-QuietWorkspaceProjects -WorkspaceRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage 'WorkspaceMigrationEscapedRoot'
    }

    It 'changes nothing under WhatIf' {
        $before=& $script:read ([IO.Path]::Combine($root,'docs','guide.md'))
        @(Move-QuietWorkspaceProjects -WorkspaceRoot $root -WhatIf)|Should -HaveCount 0
        & $script:transcribe {Move-QuietWorkspaceProjects -WorkspaceRoot $root -WhatIf}|Should -BeLike ('*Migrate 1 module directories and their literal path references*')
        Test-Path -LiteralPath ([IO.Path]::Combine($root,$name))|Should -BeTrue
        Test-Path -LiteralPath $moved|Should -BeFalse
        & $script:read ([IO.Path]::Combine($root,'docs','guide.md'))|Should -BeExactly $before
    }
}

Describe 'Repair-QuietWorkspaceReferences' {
    BeforeEach {
        $root=& $script:newRoot
        $name='Quietly.Box'
        $tests='Quietly.Box.Tests'
        $script:projects=@(
            [pscustomobject]@{Name=$name;Path="src/Box/src/$name";Directory=[IO.Path]::Combine($root,'src','Box','src',$name);SolutionGroup='Box';IsTest=$false}
            [pscustomobject]@{Name=$tests;Path="src/Box/test/$tests";Directory=[IO.Path]::Combine($root,'src','Box','test',$tests);SolutionGroup='Box';IsTest=$true}
        )
        Mock Get-QuietWorkspaceProjects -ModuleName WorkspaceLayout {$script:projects}
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'src'))
        $import="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop"
    }

    It 'routes module paths through the layout resolver and imports it after the parameter block' {
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-X.ps1')) (@(
            'param($WorkspaceRoot)'
            "`$a=[IO.Path]::Combine(`$WorkspaceRoot,'$name')"
            '$b=[IO.Path]::Combine($root,$moduleName)'
            '$c=[IO.Path]::Combine($root,$moduleName,"x")'
            '$d=[IO.Path]::Combine($root,"Quietly.Other/x")'
        ) -join "`n")
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        & $script:read $path|Should -BeExactly (@(
            'param($WorkspaceRoot)'
            $import
            ''
            "`$a=[IO.Path]::Combine(`$WorkspaceRoot,'src/Box/src/$name')"
            '$b=(Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $moduleName)'
            '$c=[IO.Path]::Combine((Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $moduleName),"x")'
            '$d=(Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath "Quietly.Other/x")'
        ) -join "`n")
    }

    It 'inserts the import after a requires line when there is no parameter block' {
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Tool.psm1')) "#requires -Version 7.6`n`$b=[IO.Path]::Combine(`$root,`$name)"
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        & $script:read $path|Should -BeExactly "#requires -Version 7.6`n`nImport-Module ([IO.Path]::Combine(`$PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop`n`$b=(Resolve-QuietWorkspacePath -WorkspaceRoot `$root -RelativePath `$name)"
    }

    It 'does not import the resolver twice' {
        $text="param()`nImport-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/WorkspaceLayout.psm1'))`n`$b=[IO.Path]::Combine(`$root,`$name)"
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Y.ps1')) $text
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        (& $script:read $path).Replace('[IO.Path]::Combine($root,$name)','(Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $name)')|Should -BeExactly $text.Replace('[IO.Path]::Combine($root,$name)','(Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $name)')
        ([regex]::Matches((& $script:read $path),'WorkspaceLayout\.psm1')).Count|Should -Be 1
    }

    It 'deepens script-root relative paths of moved test files by their new depth' {
        $direct=New-QuietTestFile ([IO.Path]::Combine($root,'src','Box','test',$tests,'Run.ps1')) "`$s=[IO.Path]::Combine(`$PSScriptRoot,'../scripts/lib')"
        $nested=New-QuietTestFile ([IO.Path]::Combine($root,'src','Box','test',$tests,'unit','Case.ps1')) "`$s=[IO.Path]::Combine(`$PSScriptRoot,'../../scripts/a'); `$t=[IO.Path]::Combine(`$PSScriptRoot,'../scripts/b')"
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        & $script:read $direct|Should -BeExactly "`$s=[IO.Path]::Combine(`$PSScriptRoot,'../../../../scripts/lib')"
        & $script:read $nested|Should -BeExactly "`$s=[IO.Path]::Combine(`$PSScriptRoot,'../../../../../scripts/a'); `$t=[IO.Path]::Combine(`$PSScriptRoot,'../scripts/b')"
    }

    It 'skips the layout library, build outputs and non-test sources' {
        $text='$b=[IO.Path]::Combine($root,$name)'
        $skipped=@(
            New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','WorkspaceLayout.psm1')) $text
            New-QuietTestFile ([IO.Path]::Combine($root,'src','Box','test',$tests,'bin','Out.ps1')) $text
            New-QuietTestFile ([IO.Path]::Combine($root,'src','Box','test',$tests,'lib','Out.ps1')) $text
            New-QuietTestFile ([IO.Path]::Combine($root,'src','Box','src',$name,'Product.ps1')) $text
            New-QuietTestFile ([IO.Path]::Combine($root,'scripts','notes.txt')) $text
        )
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        foreach($path in $skipped){& $script:read $path|Should -BeExactly $text}
    }

    It 'skips the layout library by its exact file name only' {
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','other','workspacelayout.psm1')) '$b=[IO.Path]::Combine($root,$name)'
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        & $script:read $path|Should -BeLike '*$b=(Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $name)'
    }

    It 'writes a file whose only change is the case of a module name' {
        $script:projects[0].Path=$name
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-J.ps1')) ("`$a=Join-Path `$root '"+$name.ToLowerInvariant()+"'")
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        & $script:read $path|Should -BeExactly "`$a=Join-Path `$root '$name'"
    }

    It 'migrates test helper modules but not scripts outside the source tree' {
        $text='$b=[IO.Path]::Combine($root,$name)'
        $helper=New-QuietTestFile ([IO.Path]::Combine($root,'src','Box','test',$tests,'Helper.psm1')) $text
        $outside=New-QuietTestFile ([IO.Path]::Combine($root,'other','test','Tool.ps1')) $text
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        & $script:read $helper|Should -BeLike '*$b=(Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $name)'
        & $script:read $outside|Should -BeExactly $text
    }

    It 'deepens script-root relative paths of test files nested two levels down' {
        $deep=New-QuietTestFile ([IO.Path]::Combine($root,'src','Box','test',$tests,'unit','deep','Case.ps1')) "`$s=[IO.Path]::Combine(`$PSScriptRoot,'../../../scripts/a')"
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        & $script:read $deep|Should -BeExactly ("`$s=[IO.Path]::Combine(`$PSScriptRoot,'"+('../'*6)+"scripts/a')")
    }

    It 'normalises the manifest module path comparison' {
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-M.ps1')) '$expected=[IO.Path]::ChangeExtension($manifest,''.psm1'')'
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        & $script:read $path|Should -BeExactly '$expected=[IO.Path]::GetFullPath([IO.Path]::ChangeExtension($manifest,''.psm1''))'
    }

    It 'leaves files without module paths byte for byte and writes changed ones without a byte-order mark' {
        $crlf=[Text.Encoding]::UTF8.GetBytes("`$a=1`r`n`$b=2`r`n")
        $untouched=[IO.Path]::Combine($root,'scripts','Get-C.ps1')
        $null=New-QuietTestFile $untouched ''
        [IO.File]::WriteAllBytes($untouched,$crlf)
        $changed=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-X.ps1')) '$b=[IO.Path]::Combine($root,$name)'
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        [IO.File]::ReadAllBytes($untouched)|Should -Be $crlf
        [IO.File]::ReadAllBytes($changed)[0]|Should -Not -Be 0xEF
    }

    It 'inserts the import after the parameter block even when a requires line precedes it' {
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-R.ps1')) "#requires -Version 7.6`nparam(`$root)`n`$b=[IO.Path]::Combine(`$root,`$name)"
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        & $script:read $path|Should -BeExactly ("#requires -Version 7.6`nparam(`$root)`n"+$import+"`n`n`$b=(Resolve-QuietWorkspacePath -WorkspaceRoot `$root -RelativePath `$name)")
    }

    It 'inserts the import at the top of a file with neither requires line nor parameter block' {
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-T.ps1')) "# tool`n`$b=[IO.Path]::Combine(`$root,`$name)"
        Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false
        & $script:read $path|Should -BeExactly ("`n"+$import+"`n# tool`n`$b=(Resolve-QuietWorkspacePath -WorkspaceRoot `$root -RelativePath `$name)")
    }

    It 'refuses to insert an import into a file that does not parse' {
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Broken.ps1')) "`$b=[IO.Path]::Combine(`$root,`$name)`nif ("
        {Repair-QuietWorkspaceReferences -WorkspaceRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage 'WorkspaceMigrationSyntaxInvalid: Get-Broken.ps1'
        & $script:read $path|Should -BeExactly "`$b=[IO.Path]::Combine(`$root,`$name)`nif ("
    }

    It 'writes nothing under WhatIf' {
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-X.ps1')) '$b=[IO.Path]::Combine($root,$name)'
        & $script:transcribe {Repair-QuietWorkspaceReferences -WorkspaceRoot $root -WhatIf}|Should -BeLike ('*Resolve module paths through the workspace catalogue*'+$path+'*')
        & $script:read $path|Should -BeExactly '$b=[IO.Path]::Combine($root,$name)'
    }

    It 'loads its own project catalogue when called on its own' {
        $script=[IO.Path]::Combine($TestDrive,'repair-alone-'+[guid]::NewGuid().ToString('N')+'.ps1')
        [IO.File]::WriteAllText($script,"param(`$Library,`$Root)`nImport-Module ([IO.Path]::Combine(`$Library,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop`ntry{Repair-QuietWorkspaceReferences -WorkspaceRoot `$Root -WhatIf;'none'}catch{`$_.FullyQualifiedErrorId+'|'+`$_.Exception.Message}")
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'scripts'))
        $output=& ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -NoProfile -NonInteractive -File $script $script:libraryRoot $root
        $output|Should -BeLike '*WorkspaceProjectsNotFound*'
        $output|Should -Not -BeLike '*CommandNotFound*'
    }
}
