#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'WorkspaceSolutions'
    # ShouldProcess writes its preview to the host only: a transcript keeps the text.
    $script:whatIfText={
        param([scriptblock]$Action)
        $transcript=[IO.Path]::Combine($TestDrive,'whatif-'+[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=& $Action}finally{$null=Stop-Transcript}
        [IO.File]::ReadAllText($transcript)
    }
}

Describe 'Workspace solutions' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $script:projects=@(
            [pscustomobject]@{Name='Core.Mod';Path='src/Core/src/Core.Mod';Directory=[IO.Path]::Combine($root,'src','Core','src','Core.Mod');SolutionGroup='Core';IsTest=$false}
            [pscustomobject]@{Name='Core.Tests';Path='src/Core/test/Core.Tests';Directory=[IO.Path]::Combine($root,'src','Core','test','Core.Tests');SolutionGroup='Core';IsTest=$true}
            [pscustomobject]@{Name='Git.Mod';Path='src/Git/src/Git.Mod';Directory=[IO.Path]::Combine($root,'src','Git','src','Git.Mod');SolutionGroup='Git';IsTest=$false}
        )
        $script:files=@{
            'Core.Mod'=@('Core.Mod.psd1','Core.Mod.psm1','engine/Engine.csproj','engine/Program.cs','README.md','notes & data.md','NOTES.MD')
            'Core.Tests'=@('Core.Tests.psd1','Run-Tests.ps1','fixture.json')
            'Git.Mod'=@('Git.Mod.psm1')
        }
        Mock Get-QuietWorkspaceProjects -ModuleName WorkspaceSolutions {$script:projects}
        Mock Get-QuietSourceFiles -ModuleName WorkspaceSolutions {param($Root) $name=Split-Path $Root -Leaf;$script:files[$name]|ForEach-Object {[pscustomobject]@{Path=$_;SHA256='AA'}}}
    }

    Context 'Get-QuietWorkspaceSolutions' {
        It 'generates the aggregate solution and one per group, in that order' {
            $solutions=@(Get-QuietWorkspaceSolutions -WorkspaceRoot $root)
            $solutions.Path|Should -Be @('Quietly.slnx','src/Core/Core.slnx','src/Git/Git.slnx')
        }

        It 'groups projects by solution group and category, with only buildable and documented files' {
            $aggregate=@(Get-QuietWorkspaceSolutions -WorkspaceRoot $root)[0].Content
            $aggregate|Should -BeExactly (@(
                '<Solution>'
                '  <Folder Name="/Core/" />'
                '  <Folder Name="/Core/src/" />'
                '  <Folder Name="/Core/src/Core.Mod/">'
                '    <File Path="src/Core/src/Core.Mod/Core.Mod.psd1" />'
                '    <File Path="src/Core/src/Core.Mod/Core.Mod.psm1" />'
                '    <Project Path="src/Core/src/Core.Mod/engine/Engine.csproj" />'
                '    <File Path="src/Core/src/Core.Mod/README.md" />'
                '    <File Path="src/Core/src/Core.Mod/notes &amp; data.md" />'
                '  </Folder>'
                '  <Folder Name="/Core/test/" />'
                '  <Folder Name="/Core/test/Core.Tests/">'
                '    <File Path="src/Core/test/Core.Tests/Core.Tests.psd1" />'
                '    <File Path="src/Core/test/Core.Tests/Run-Tests.ps1" />'
                '  </Folder>'
                '  <Folder Name="/Git/" />'
                '  <Folder Name="/Git/src/" />'
                '  <Folder Name="/Git/src/Git.Mod/">'
                '    <File Path="src/Git/src/Git.Mod/Git.Mod.psm1" />'
                '  </Folder>'
                '</Solution>'
                '') -join "`n")
        }

        It 'writes group solutions with paths relative to the group directory' {
            $core=@(Get-QuietWorkspaceSolutions -WorkspaceRoot $root)[1].Content
            $core|Should -Match ([regex]::Escape('  <Folder Name="/src/Core.Mod/">'))
            $core|Should -Match ([regex]::Escape('<Project Path="src/Core.Mod/engine/Engine.csproj" />'))
            $core|Should -Not -Match 'Git.Mod'
        }

        It 'writes the exact group solution, whose root is no folder of its own' {
            @(Get-QuietWorkspaceSolutions -WorkspaceRoot $root)[1].Content|Should -BeExactly (@(
                '<Solution>'
                '  <Folder Name="/src/" />'
                '  <Folder Name="/src/Core.Mod/">'
                '    <File Path="src/Core.Mod/Core.Mod.psd1" />'
                '    <File Path="src/Core.Mod/Core.Mod.psm1" />'
                '    <Project Path="src/Core.Mod/engine/Engine.csproj" />'
                '    <File Path="src/Core.Mod/README.md" />'
                '    <File Path="src/Core.Mod/notes &amp; data.md" />'
                '  </Folder>'
                '  <Folder Name="/test/" />'
                '  <Folder Name="/test/Core.Tests/">'
                '    <File Path="test/Core.Tests/Core.Tests.psd1" />'
                '    <File Path="test/Core.Tests/Run-Tests.ps1" />'
                '  </Folder>'
                '</Solution>'
                '') -join "`n")
        }

        It 'generates nothing for a workspace without grouped sources' {
            $script:projects=@([pscustomobject]@{Name='Legacy';Path='Legacy';Directory=[IO.Path]::Combine($root,'Legacy');SolutionGroup='Legacy';IsTest=$false})
            @(Get-QuietWorkspaceSolutions -WorkspaceRoot $root)|Should -HaveCount 0
        }
    }

    Context 'Sync-QuietWorkspaceSolutions' {
        It 'reports drift without writing in check mode' {
            {Sync-QuietWorkspaceSolutions -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'WorkspaceSolutionDrift: Quietly.slnx'
            Test-Path -LiteralPath ([IO.Path]::Combine($root,'Quietly.slnx'))|Should -BeFalse
        }

        It 'writes every stale solution with Apply, after which the check passes' {
            Sync-QuietWorkspaceSolutions -WorkspaceRoot $root -Apply -Confirm:$false
            [IO.File]::ReadAllText([IO.Path]::Combine($root,'src','Git','Git.slnx'))|Should -BeExactly (@(Get-QuietWorkspaceSolutions -WorkspaceRoot $root)[2].Content)
            {Sync-QuietWorkspaceSolutions -WorkspaceRoot $root}|Should -Not -Throw
            [IO.File]::AppendAllText([IO.Path]::Combine($root,'src','Core','Core.slnx'),' ')
            {Sync-QuietWorkspaceSolutions -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'WorkspaceSolutionDrift: src/Core/Core.slnx'
        }

        It 'reports a solution that differs by case only, and writes it back without a byte order mark' {
            Sync-QuietWorkspaceSolutions -WorkspaceRoot $root -Apply -Confirm:$false
            $path=[IO.Path]::Combine($root,'Quietly.slnx')
            [IO.File]::WriteAllText($path,[IO.File]::ReadAllText($path).Replace('Core.Mod.psd1','core.mod.psd1'))
            {Sync-QuietWorkspaceSolutions -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'WorkspaceSolutionDrift: Quietly.slnx'
            Sync-QuietWorkspaceSolutions -WorkspaceRoot $root -Apply -Confirm:$false
            [IO.File]::ReadAllBytes($path)[0]|Should -Be ([byte][char]'<')
        }

        It 'writes nothing under WhatIf' {
            & $script:whatIfText {Sync-QuietWorkspaceSolutions -WorkspaceRoot $root -Apply -WhatIf}|Should -Match 'Synchronize generated solution'
            Test-Path -LiteralPath ([IO.Path]::Combine($root,'Quietly.slnx'))|Should -BeFalse
        }
    }
}
