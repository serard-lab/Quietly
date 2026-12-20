#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Get-CompanionBuildKey.ps1')
    $module='src/Core/src/Quietly'
    $files=[ordered]@{
        'global.json'='{"sdk":{"version":"11.0.100"}}'
        'Directory.Packages.props'='<Project><ItemGroup><PackageVersion Include="Used" Version="1.0.0" /><PackageVersion Include="Unused" Version="1.0.0" /></ItemGroup></Project>'
        'docs/README.md'='# Fixture'
        'scripts/Build-Workspace.ps1'='# build recipe'
        'scripts/Other.ps1'='# unrelated automation'
        "$module/Quietly.psd1"="@{PrivateData=@{QuietCli=@{BuildProjects=@(@{Project='engine/Fixture.csproj';Outputs=@{'net11.0'='lib/engine'}})}}}"
        "$module/Quietly.psm1"='# module code, not compiled'
        "$module/protocol.json"='{}'
        "$module/engine/Fixture.csproj"='<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework></PropertyGroup><ItemGroup><PackageReference Include="Used" /></ItemGroup></Project>'
        "$module/engine/Engine.cs"='class Engine{}'
    }
    $invoke={param([string]$Workspace,[string[]]$Arguments=@('-Suite','All','-RuntimeIdentifier','win-x64'))
        $outputPath=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.output')
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-WorkspaceRoot',$Workspace,'-OutputPath',$outputPath)+$Arguments)
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $raw=[IO.File]::ReadAllText($outputPath,[Text.Encoding]::UTF8)
        $values=@{}
        foreach($line in $raw.TrimEnd("`n").Split("`n")){$name,$value=$line.Split('=',2);$values[$name]=$value}
        [pscustomobject]@{Raw=$raw;Key=$values['cache_key'];Prefix=$values['cache_prefix'];Digest=$values['cache_key'].Substring($values['cache_prefix'].Length);Printed=$result.Output.Trim()}
    }
}

Describe 'Get-CompanionBuildKey outputs' {
    BeforeAll {
        $workspace=[IO.Path]::Combine($TestDrive,'workspace')
        foreach($relative in $files.Keys){$null=New-QuietTestFile ([IO.Path]::Combine($workspace,$relative)) $files[$relative]}
        $baseline=& $invoke $workspace
    }

    It 'writes the key and its restore prefix, and prints the key' {
        $baseline.Raw|Should -MatchExactly '\Acache_key=serard-lab-quietcli-component-v3-win-x64-All-false-[0-9A-F]{64}\ncache_prefix=serard-lab-quietcli-component-v3-win-x64-All-false-\n\z'
        $baseline.Key.StartsWith($baseline.Prefix,[StringComparison]::Ordinal)|Should -BeTrue
        $baseline.Printed|Should -BeExactly $baseline.Key
    }

    It 'keeps the digest when <Path> changes outside the compile closure' -ForEach @(
        @{Path='docs/README.md';Text='# Rewritten'}
        @{Path='scripts/Other.ps1';Text='# rewritten automation'}
        @{Path='src/Core/src/Quietly/Quietly.psm1';Text='# rewritten module code'}
        @{Path='Directory.Packages.props';Text='<Project><ItemGroup><PackageVersion Include="Used" Version="1.0.0" /><PackageVersion Include="Unused" Version="2.0.0" /></ItemGroup></Project>'}
        @{Path='test/New.Tests.ps1';Text='# new test'}
    ) {
        $target=[IO.Path]::Combine($workspace,$Path)
        $original=if([IO.File]::Exists($target)){[IO.File]::ReadAllText($target,[Text.Encoding]::UTF8)}else{$null}
        try{
            $null=New-QuietTestFile $target $Text
            (& $invoke $workspace).Digest|Should -BeExactly $baseline.Digest
        }finally{if($null -ceq $original){[IO.File]::Delete($target)}else{$null=New-QuietTestFile $target $original}}
    }

    It 'changes the digest when <Path> changes inside the compile closure' -ForEach @(
        @{Path='src/Core/src/Quietly/engine/Engine.cs';Text='class Engine{int Changed;}'}
        @{Path='src/Core/src/Quietly/engine/Added.cs';Text='class Added{}'}
        @{Path='src/Core/src/Quietly/engine/Fixture.csproj';Text='<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><Nullable>enable</Nullable></PropertyGroup><ItemGroup><PackageReference Include="Used" /></ItemGroup></Project>'}
        @{Path='global.json';Text='{"sdk":{"version":"11.0.101"}}'}
        @{Path='Directory.Packages.props';Text='<Project><ItemGroup><PackageVersion Include="Used" Version="1.0.1" /><PackageVersion Include="Unused" Version="1.0.0" /></ItemGroup></Project>'}
        @{Path='scripts/Build-Workspace.ps1';Text='# changed build recipe'}
    ) {
        $target=[IO.Path]::Combine($workspace,$Path)
        $original=if([IO.File]::Exists($target)){[IO.File]::ReadAllText($target,[Text.Encoding]::UTF8)}else{$null}
        try{
            $null=New-QuietTestFile $target $Text
            $changed=& $invoke $workspace
            $changed.Digest|Should -Not -Be $baseline.Digest
            $changed.Prefix|Should -BeExactly $baseline.Prefix
        }finally{if($null -ceq $original){[IO.File]::Delete($target)}else{$null=New-QuietTestFile $target $original}}
        (& $invoke $workspace).Digest|Should -BeExactly $baseline.Digest -Because 'the restored workspace has its first digest again'
    }

    It 'separates ReadyToRun publications and target RIDs' {
        $readyToRun=& $invoke $workspace @('-Suite','All','-RuntimeIdentifier','win-x64','-ReadyToRun')
        $readyToRun.Prefix|Should -BeExactly 'serard-lab-quietcli-component-v3-win-x64-All-true-'
        $readyToRun.Digest|Should -Not -Be $baseline.Digest
        $linux=& $invoke $workspace @('-Suite','All','-RuntimeIdentifier','linux-x64')
        $linux.Prefix|Should -BeExactly 'serard-lab-quietcli-component-v3-linux-x64-All-false-'
        $linux.Digest|Should -Not -Be $baseline.Digest
    }

    It 'previews without writing the output file' {
        $outputPath=[IO.Path]::Combine($TestDrive,'preview.output')
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$workspace,'-OutputPath',$outputPath,'-Suite','All','-RuntimeIdentifier','win-x64','-WhatIf')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        [IO.File]::Exists($outputPath)|Should -BeFalse
        $result.Output|Should -Match ([regex]::Escape($baseline.Key))
    }

    It 'rejects a smoke batch without suites before writing anything' {
        $outputPath=[IO.Path]::Combine($TestDrive,'rejected.output')
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-WorkspaceRoot',$workspace,'-OutputPath',$outputPath,'-Suite','SmokeBatch','-RuntimeIdentifier','win-x64')
        $result.ExitCode|Should -Not -Be 0
        $result.Error|Should -Match 'ComponentBuildKeyRequiresSuites'
        [IO.File]::Exists($outputPath)|Should -BeFalse
    }
}
