#requires -Version 7.6

BeforeAll {
    foreach ($helper in @('TestWorkspace', 'Generators', 'Property')) {
        Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', "$helper.psm1")) -DisableNameChecking -ErrorAction Stop
    }
    $null = Import-QuietTestLibrary -Name Sync-DocsCredits
    $null = Import-QuietTestLibrary -Name ResourceDocumentation
    $seed = Get-QuietTestSeed
}

Describe 'Credits for documentation files' {
    BeforeEach {
        $fixture = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $docs = [IO.Path]::Combine($fixture, 'docs')
        $null = [IO.Directory]::CreateDirectory($docs)
        $credits = New-QuietTestFile ([IO.Path]::Combine($fixture, 'CREDITS.md')) '# Credits'
        $arguments = @{ RootPath = $fixture; DocsPath = $docs; CreditsPath = $credits }
    }

    It 'covers Markdown throughout docs and ignores files outside docs and root README files' {
        $null = Invoke-QuietProperty -Name 'credits for docs Markdown' -Seed $seed -Count 8 -Generator {
            param($random)
            New-QuietRandomString $random -Alphabet 'abcxyz01234 -é' -MinLength 1 -MaxLength 16
        } -Property {
            param($name)
            $caseRoot = [IO.Path]::Combine($fixture, [guid]::NewGuid().ToString('N'))
            $caseDocs = [IO.Path]::Combine($caseRoot, 'docs')
            $null = [IO.Directory]::CreateDirectory($caseDocs)
            $caseCredits = New-QuietTestFile ([IO.Path]::Combine($caseRoot, 'CREDITS.md')) '# Credits'
            $caseArguments = @{ RootPath = $caseRoot; DocsPath = $caseDocs; CreditsPath = $caseCredits }
            $guide = New-QuietTestFile ([IO.Path]::Combine($caseDocs, 'nested', ($name + '.md'))) '# Guide'
            $rootReadme = New-QuietTestFile ([IO.Path]::Combine($caseRoot, 'README-guide.md')) '# Root README'
            $excluded = @(
                New-QuietTestFile ([IO.Path]::Combine($caseRoot, 'notes.md')) '# Other root Markdown'
                New-QuietTestFile ([IO.Path]::Combine($caseRoot, 'readmes', 'README-legacy.md')) '# Legacy'
                New-QuietTestFile ([IO.Path]::Combine($caseDocs, 'nested', 'notes.txt')) '# Not Markdown'
            )

            { Invoke-QuietScriptSyncDocsCredits @caseArguments -Apply -WhatIf } | Should -Throw '*DocsCreditsNonCompliant*'
            [IO.File]::ReadAllText($guide, [Text.Encoding]::UTF8) | Should -BeExactly '# Guide'

            $null = Invoke-QuietScriptSyncDocsCredits @caseArguments -Apply -Confirm:$false
            $report = @(Invoke-QuietScriptSyncDocsCredits @caseArguments -NoRecurse)
            $report.Count | Should -Be 1
            @($report | Where-Object Path -EQ $guide).Count | Should -Be 0
            ($report | Where-Object Path -EQ $rootReadme).State | Should -BeExactly 'UpToDate'
            $report = @(Invoke-QuietScriptSyncDocsCredits @caseArguments)
            $report.Count | Should -Be 2 -Because ($report.Path -join ', ')
            ($report | Where-Object Path -EQ $guide).State | Should -BeExactly 'UpToDate'
            ($report | Where-Object Path -EQ $rootReadme).State | Should -BeExactly 'UpToDate'
            @($report | Where-Object Path -In $excluded).Count | Should -Be 0
            [IO.File]::ReadAllText($guide, [Text.Encoding]::UTF8) | Should -Match '\[CREDITS\.md\]\(\.\./\.\./CREDITS\.md\)'
        }
    }

    It 'accepts a fixture without additional documents' {
        @(Invoke-QuietScriptSyncDocsCredits @arguments).Count | Should -Be 0
    }
}

Describe 'Resource inventory links' {
    It 'links to the relocated guide and root credits when the workspace declares Core resources' {
        $root = [IO.Path]::Combine($TestDrive, 'inventory')
        $module = [IO.Path]::Combine($root, 'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh')
        $null = New-QuietTestFile ([IO.Path]::Combine($module, 'resources/dependencies.lock.json')) '{"Files":[],"Packages":[]}'

        $body = Get-QuietResourceDocumentation -WorkspaceRoot $root
        $body.TrimEnd().Split("`n")[-1] | Should -BeExactly '[Resource contract](../README-resources.md) · [CREDITS.md](../../CREDITS.md).'
    }

    It 'states that a workspace without the Core module declares no payloads' {
        $root = [IO.Path]::Combine($TestDrive, 'no-core')
        [void][IO.Directory]::CreateDirectory($root)
        Get-QuietResourceDocumentation -WorkspaceRoot $root | Should -BeExactly "# Resource inventory and source dependencies`n`nThis workspace declares no Core resource payloads.`n"
    }

    It 'lists locked files with their origin and the sources that reference resources' {
        $root = [IO.Path]::Combine($TestDrive, 'inventory-' + [guid]::NewGuid().ToString('N'))
        $module = [IO.Path]::Combine($root, 'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh')
        $lock = @{
            Files = @(
                @{ Path = 'resources/b.dll'; Package = 'Receipt.Only'; Version = '2.0.0'; Bytes = 4; SHA256 = 'BB' }
                @{ Path = 'resources/a.dll'; Package = 'Pinned'; Version = '1.0.0'; Bytes = 3; SHA256 = 'AA' }
            )
            Packages = @(@{ Id = 'Pinned'; Source = 'https://api.nuget.org/v3-flatcontainer/pinned' })
        }
        $null = New-QuietTestFile ([IO.Path]::Combine($module, 'resources/dependencies.lock.json')) ($lock | ConvertTo-Json -Depth 4)
        $long = '# ' + ('x' * 200) + ' resources/a.dll'
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'scripts/Use.ps1')) "Ensure-QuietResource -RelativePath resources/a.dll | Out-Null`n$long`n"
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'scripts/Plain.ps1')) "Write-Output 1`n"
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'notes.md')) "resources/a.dll`n"
        # A scratch copy outside the source directories is never read.
        $null = New-QuietTestFile ([IO.Path]::Combine($root, '.claude_tmp/slots/0/scripts/Use.ps1')) "Ensure-QuietResource -RelativePath resources/a.dll`n"
        $body = Get-QuietResourceDocumentation -WorkspaceRoot $root
        @($body.Split("`n") | Where-Object { $_ -like '| .claude_tmp/*' }) | Should -BeNullOrEmpty
        $rows = @($body.Split("`n") | Where-Object { $_ -like '| resources/*' })
        $rows | Should -BeExactly @('| resources/a.dll | Pinned | 1.0.0 | 3 | AA | https://api.nuget.org/v3-flatcontainer/pinned |', '| resources/b.dll | Receipt.Only | 2.0.0 | 4 | BB | source receipt |')
        $sources = @($body.Split("`n") | Where-Object { $_ -like '| scripts/*' -or $_ -like '| notes.md*' })
        $sources.Count | Should -Be 1
        $sources[0] | Should -BeLike ('| scripts/Use.ps1 | # ' + ('x' * 178) + '…<br>Ensure-QuietResource -RelativePath resources/a.dll &#124; Out-Null | *')
    }

    It 'writes the source references, the scope and the footer after the payloads, cutting a reference past 180 characters' {
        $root = [IO.Path]::Combine($TestDrive, 'inventory-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/resources/dependencies.lock.json')) '{"Files":[],"Packages":[]}'
        $exact = ('a' * 170) + 'resources/'
        $over = ('b' * 171) + 'resources/'
        $source = New-QuietTestFile ([IO.Path]::Combine($root, 'scripts/Exact.ps1')) "$over`n$exact`n"
        # Only PowerShell and C# sources are searched, without the test projects and the generator itself.
        foreach ($relative in 'scripts/notes.md', 'src/Core/test/FrenchExDev2.QuietCli.Core.Tests.PoSh/Use.ps1', 'scripts/ResourceDocumentation.ps1') {
            $null = New-QuietTestFile ([IO.Path]::Combine($root, $relative)) "resources/a.dll`n"
        }
        $body = Get-QuietResourceDocumentation -WorkspaceRoot $root
        $expected = @(
            '| --- | --- | --- | ---: | --- | --- |'
            ''
            '## Direct source references'
            ''
            'References are extracted from PowerShell/C# source text. Dynamic module copies also transport resources: New-WorkspacePackage.ps1, Copy-QuietGalleryCoreModule in lib/Gallery.psm1, and Invoke-ContainerWorker.ps1. The source hashes below make edits to readers/writers visible to this gate.'
            ''
            '| Source | Resource-related code | Source SHA-256 |'
            '| --- | --- | --- |'
            '| scripts/Exact.ps1 | ' + $exact + '<br>' + ('b' * 171) + 'resources…' + ' | ' + (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash + ' |'
            ''
            '## Scope and verification'
            ''
            'The generated source-reference graph is an inventory, not complete static data-flow analysis. Locks define exact files; dynamic copy edges are explicitly listed. Test-Resources.ps1 validates this inventory. Resource payload readiness is verified by Ensure-QuietResource and the existing runtime verifier, not by source-only documentation checks.'
            ''
            '[Resource contract](../README-resources.md) · [CREDITS.md](../../CREDITS.md).'
            ''
        ) -join "`n"
        $body.Substring($body.IndexOf('| --- | --- | --- | ---: | --- | --- |', [StringComparison]::Ordinal)) | Should -BeExactly $expected
    }

    It 'reads the sources of the directories it is given only' {
        $root = [IO.Path]::Combine($TestDrive, 'inventory-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/resources/dependencies.lock.json')) '{"Files":[],"Packages":[]}'
        foreach ($relative in 'tools/Use.ps1', 'scripts/Use.ps1', 'test/Use.ps1') { $null = New-QuietTestFile ([IO.Path]::Combine($root, $relative)) "Ensure-QuietResource -RelativePath resources/a.dll`n" }
        $listed = { param($Body) @($Body.Split("`n") | Where-Object { $_ -like '| *Use.ps1 |*' } | ForEach-Object { $_.Split(' | ')[0].TrimStart('| ') }) }
        & $listed (Get-QuietResourceDocumentation -WorkspaceRoot $root) | Should -BeExactly @('scripts/Use.ps1', 'test/Use.ps1') -Because 'scripts, src and test are read by default'
        & $listed (Get-QuietResourceDocumentation -WorkspaceRoot $root -SourceDirectory @('tools')) | Should -BeExactly @('tools/Use.ps1')
    }
}
