#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:library = Import-QuietTestLibrary -Name Sync-ScriptsReadme
    $script:utf8 = [Text.UTF8Encoding]::new($false)
    # A fixture of scripts with their documents, already synchronized unless -Raw keeps the documents as written.
    $script:newTree = {
        param([string[]]$Scripts, [switch]$Raw)
        $paths = & $newPaths
        foreach ($relative in $Scripts) {
            $null = New-QuietTestFile ([IO.Path]::Combine($paths.ScriptsPath, $relative)) '# Script'
            $stem = $relative.Substring(0, $relative.LastIndexOf('.'))
            $null = New-QuietTestFile ([IO.Path]::Combine($paths.DocsPath, ($stem + '.md'))) ("# Doc`n`nBody of $relative.`n")
        }
        if (!$Raw) { $null = Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false }
        $paths
    }
    $script:operations = { param($Output) @($Output | Where-Object { $_ -is [Management.Automation.VerboseRecord] -and $_.Message -like 'Performing the operation*' } | ForEach-Object {$_.Message}) }
    $newPaths = {
        $fixture = [IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        @{ ScriptsPath = [IO.Path]::Combine($fixture,'scripts'); DocsPath = [IO.Path]::Combine($fixture,'docs','scripts') }
    }
}

Describe 'Invoke-QuietScriptSyncScriptsReadme source links' {
    It 'synchronizes nested sources and profiles, preserves prose and is idempotent' {
        $paths = & $newPaths
        $null = New-QuietTestFile ([IO.Path]::Combine($paths.ScriptsPath,'lib/Foo.psm1')) '# Library'
        $null = New-QuietTestFile ([IO.Path]::Combine($paths.ScriptsPath,'RunProfiles/bench.profile.psd1')) '@{}'
        $original = "# Foo`r`n`r`n    Texte de référence.`r`n"
        $library = New-QuietTestFile ([IO.Path]::Combine($paths.DocsPath,'lib/Foo.md'))
        [IO.File]::WriteAllText($library,$original,[Text.UTF8Encoding]::new($false))
        $profileDoc = New-QuietTestFile ([IO.Path]::Combine($paths.DocsPath,'RunProfiles/bench.profile.md')) 'Profile body without a title.'
        { Invoke-QuietScriptSyncScriptsReadme @paths } | Should -Throw -ExpectedMessage 'ScriptsDocSourceLinksStale*'
        $preview = Invoke-QuietScriptSyncScriptsReadme @paths -Apply -WhatIf
        $preview.SourceLinksToSync | Should -Be 2
        [IO.File]::Exists($preview.Path) | Should -BeFalse
        [IO.File]::ReadAllText($library,[Text.Encoding]::UTF8) | Should -BeExactly $original
        $first = Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false
        $first.SourceLinksToSync | Should -Be 2
        $first.State | Should -BeExactly 'Missing (Applied)'
        $before = [IO.File]::ReadAllText($library,[Text.Encoding]::UTF8)
        $expected = @('# Foo','','<!-- script-source:begin -->','Source file: [`lib/Foo.psm1`](../../../scripts/lib/Foo.psm1)','<!-- script-source:end -->','','    Texte de référence.','') -join "`n"
        $before | Should -BeExactly $expected
        $expectedProfile = @('<!-- script-source:begin -->','Source file: [`RunProfiles/bench.profile.psd1`](../../../scripts/RunProfiles/bench.profile.psd1)','<!-- script-source:end -->','','Profile body without a title.') -join "`n"
        [IO.File]::ReadAllText($profileDoc,[Text.Encoding]::UTF8) | Should -BeExactly $expectedProfile
        (Invoke-QuietScriptSyncScriptsReadme @paths).SourceLinksToSync | Should -Be 0
        [IO.File]::WriteAllText($library,$before.Replace('scripts/lib/Foo.psm1)','scripts/lib/Old.psm1)'),[Text.UTF8Encoding]::new($false))
        (Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false).SourceLinksToSync | Should -Be 1
        [IO.File]::ReadAllText($library,[Text.Encoding]::UTF8) | Should -BeExactly $before
    }

    It 'refuses a missing scripts directory' {
        $paths = & $newPaths
        { Invoke-QuietScriptSyncScriptsReadme @paths } | Should -Throw -ExpectedMessage ('ScriptsPathMissing: ' + $paths.ScriptsPath)
    }

    It 'reports a missing README in check mode, then fails' {
        $paths = & $newPaths
        $null = New-QuietTestFile ([IO.Path]::Combine($paths.ScriptsPath,'Foo.ps1')) '# Script'
        $null = New-QuietTestFile ([IO.Path]::Combine($paths.DocsPath,'Foo.md')) "# Foo`n"
        (Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false).State | Should -BeExactly 'Missing (Applied)'
        $readme = [IO.Path]::Combine($paths.DocsPath, 'README.md')
        [IO.File]::Delete($readme)
        { Invoke-QuietScriptSyncScriptsReadme @paths } | Should -Throw -ExpectedMessage ('ScriptsReadmeNonCompliant: ' + $readme + ' (Missing)')
    }

    It 'fails without write for missing docs or malformed source markers' {
        $paths = & $newPaths
        $null = New-QuietTestFile ([IO.Path]::Combine($paths.ScriptsPath,'Foo.ps1')) '# Script'
        { Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false } | Should -Throw -ExpectedMessage 'ScriptsDocsMissing*'
        $original = "# Foo`n`n<!-- script-source:begin -->`n"
        $doc = New-QuietTestFile ([IO.Path]::Combine($paths.DocsPath,'Foo.md')) $original
        { Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false } | Should -Throw -ExpectedMessage 'ScriptsDocSourceBlockInvalid*'
        [IO.File]::ReadAllText($doc,[Text.Encoding]::UTF8) | Should -BeExactly $original
        $reversed = @('# Foo','','<!-- script-source:end -->','<!-- script-source:begin -->','') -join "`n"
        [IO.File]::WriteAllText($doc,$reversed,[Text.UTF8Encoding]::new($false))
        { Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false } | Should -Throw -ExpectedMessage 'ScriptsDocSourceBlockInvalid*'
        [IO.File]::ReadAllText($doc,[Text.Encoding]::UTF8) | Should -BeExactly $reversed
    }

    It 'reports and repairs non-LF documentation even when its source link is current' {
        $paths = & $newPaths
        $utf8 = [Text.UTF8Encoding]::new($false)
        $stem = 'Sync-DocsCredits'
        $null = New-QuietTestFile ([IO.Path]::Combine($paths.ScriptsPath,"$stem.ps1")) '# Script'
        $doc = New-QuietTestFile ([IO.Path]::Combine($paths.DocsPath,"$stem.md")) "# Test`n`nTexte é漢.`n"
        $initial = Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false
        $expectedDoc = [IO.File]::ReadAllText($doc,$utf8)
        $expectedIndex = [IO.File]::ReadAllText($initial.Path,$utf8)
        $nonLfIndex = $expectedIndex.Replace("`n","`r`n")

        foreach ($newline in @("`r`n","`r")) {
            $nonLfDoc = $expectedDoc.Replace("`n",$newline)
            [IO.File]::WriteAllText($doc,$nonLfDoc,$utf8)
            [IO.File]::WriteAllText($initial.Path,$nonLfIndex,$utf8)

            { Invoke-QuietScriptSyncScriptsReadme @paths } | Should -Throw -ExpectedMessage 'ScriptsDocLineEndingsStale: Sync-DocsCredits.md'
            $preview = Invoke-QuietScriptSyncScriptsReadme @paths -Apply -WhatIf
            $preview.SourceLinksToSync | Should -Be 0
            $preview.LineEndingsToSync | Should -Be 1
            $preview.State | Should -BeExactly 'Stale'
            [IO.File]::ReadAllText($doc,$utf8) | Should -BeExactly $nonLfDoc
            [IO.File]::ReadAllText($initial.Path,$utf8) | Should -BeExactly $nonLfIndex

            $result = Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false
            $result.State | Should -BeExactly 'Stale (Applied)'
            [IO.File]::ReadAllText($doc,$utf8) | Should -BeExactly $expectedDoc
            [IO.File]::ReadAllText($initial.Path,$utf8) | Should -BeExactly $expectedIndex
            (Invoke-QuietScriptSyncScriptsReadme @paths).LineEndingsToSync | Should -Be 0
        }
    }
}

Describe 'Invoke-QuietScriptSyncScriptsReadme index' {
    It 'writes the whole index: root scripts first, then each directory, then the credits, without a byte order mark' {
        $paths = & $script:newTree -Scripts 'Zeta.ps1', 'lib/Foo.psm1', '-legacy/Tool.ps1', 'Alpha.ps1'
        $readme = [IO.Path]::Combine($paths.DocsPath, 'README.md')
        $expected = @(
            '# Scripts documentation index'
            ''
            'Generated by [`Sync-ScriptsReadme.ps1`](../../scripts/Sync-ScriptsReadme.ps1): every script under'
            '`scripts/` must have a matching doc here before this index can be regenerated - that'
            'requirement is the gate the same script enforces. See'
            '[README-scripts-have-docs.md](../README-scripts-have-docs.md) for the why/how. Do not edit this'
            'file by hand, run:'
            ''
            '```powershell'
            './scripts/Sync-ScriptsReadme.ps1 -Apply'
            '```'
            ''
            '## Root scripts'
            ''
            '- [`Alpha.ps1`](../../scripts/Alpha.ps1) -> [documentation](Alpha.md)'
            '- [`Zeta.ps1`](../../scripts/Zeta.ps1) -> [documentation](Zeta.md)'
            ''
            '## `scripts/-legacy/`'
            ''
            '- [`-legacy/Tool.ps1`](../../scripts/-legacy/Tool.ps1) -> [documentation](-legacy/Tool.md)'
            ''
            '## `scripts/lib/`'
            ''
            '- [`lib/Foo.psm1`](../../scripts/lib/Foo.psm1) -> [documentation](lib/Foo.md)'
            ''
            '<!-- credits:begin -->'
            '## Credits'
            ''
            'This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions'
            '<!-- credits:end -->'
            ''
        ) -join "`n"
        [IO.File]::ReadAllText($readme, $script:utf8) | Should -BeExactly $expected
        [IO.File]::ReadAllBytes($readme)[0] | Should -Be 0x23 -Because 'the index starts with its title, not with a byte order mark'
        [IO.File]::ReadAllBytes([IO.Path]::Combine($paths.DocsPath, 'Alpha.md'))[0] | Should -Be 0x23 -Because 'a synchronized document starts with its title too'
    }

    It 'leaves a synchronized tree alone under -Apply' {
        $paths = & $script:newTree -Scripts 'Alpha.ps1', 'lib/Foo.psm1'
        $readme = [IO.Path]::Combine($paths.DocsPath, 'README.md')
        $stamp = [datetime]::new(2020, 1, 2, 3, 4, 5, [DateTimeKind]::Utc)
        [IO.File]::SetLastWriteTimeUtc($readme, $stamp)
        $output = @(Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false -Verbose 4>&1)
        $result = @($output | Where-Object { $_ -isnot [Management.Automation.VerboseRecord] })
        $result.Count | Should -Be 1
        $result[0].State | Should -BeExactly 'UpToDate'
        $result[0].Path | Should -BeExactly $readme
        $result[0].DocumentedScriptCount | Should -Be 2
        (& $script:operations $output).Count | Should -Be 0 -Because 'nothing needs a write'
        [IO.File]::GetLastWriteTimeUtc($readme) | Should -Be $stamp
    }

    It 'names each write it approves' {
        $paths = & $script:newTree -Scripts 'Alpha.ps1' -Raw
        $output = @(Invoke-QuietScriptSyncScriptsReadme @paths -Apply -Confirm:$false -Verbose 4>&1)
        & $script:operations $output | Should -BeExactly @(
            ('Performing the operation "Synchronize script source link and LF line endings" on target "' + [IO.Path]::Combine($paths.DocsPath, 'Alpha.md') + '".')
            ('Performing the operation "Write scripts README (Missing)" on target "' + [IO.Path]::Combine($paths.DocsPath, 'README.md') + '".')
        )
    }

    It 'lists every script without a document' {
        $paths = & $newPaths
        foreach ($relative in 'Alpha.ps1', 'lib/Foo.psm1', 'Zeta.ps1') { $null = New-QuietTestFile ([IO.Path]::Combine($paths.ScriptsPath, $relative)) '# Script' }
        $null = New-QuietTestFile ([IO.Path]::Combine($paths.DocsPath, 'Zeta.md')) "# Zeta`n"
        { Invoke-QuietScriptSyncScriptsReadme @paths } | Should -Throw -ExpectedMessage ('ScriptsDocsMissing: 2 script(s) have no doc under ' + $paths.DocsPath + ' -> Alpha.ps1; lib/Foo.psm1')
    }

    It 'lists every document whose source link is stale' {
        $paths = & $script:newTree -Scripts 'Alpha.ps1', 'lib/Foo.psm1', 'Zeta.ps1' -Raw
        $null = New-QuietTestFile ([IO.Path]::Combine($paths.DocsPath, 'Zeta.md')) (@('# Doc', '', '<!-- script-source:begin -->', 'Source file: [`Zeta.ps1`](../../scripts/Zeta.ps1)', '<!-- script-source:end -->', '', 'Body.', '') -join "`n")
        { Invoke-QuietScriptSyncScriptsReadme @paths } | Should -Throw -ExpectedMessage 'ScriptsDocSourceLinksStale: Alpha.md, lib/Foo.md'
    }

    It 'reports a source link that differs by case only' {
        $paths = & $script:newTree -Scripts 'Alpha.ps1'
        $doc = [IO.Path]::Combine($paths.DocsPath, 'Alpha.md')
        $current = [IO.File]::ReadAllText($doc, $script:utf8)
        $current.Contains('](../../scripts/Alpha.ps1)', [StringComparison]::Ordinal) | Should -BeTrue -Because 'the fixture holds the current link'
        [IO.File]::WriteAllText($doc, $current.Replace('scripts/Alpha.ps1)', 'scripts/ALPHA.ps1)'), $script:utf8)
        { Invoke-QuietScriptSyncScriptsReadme @paths } | Should -Throw -ExpectedMessage 'ScriptsDocSourceLinksStale: Alpha.md'
    }

    It 'lists every document whose line endings are stale' {
        $paths = & $script:newTree -Scripts 'Alpha.ps1', 'lib/Foo.psm1', 'Zeta.ps1'
        foreach ($relative in 'Alpha.md', 'lib/Foo.md') {
            $doc = [IO.Path]::Combine($paths.DocsPath, $relative)
            [IO.File]::WriteAllText($doc, [IO.File]::ReadAllText($doc, $script:utf8).Replace("`n", "`r`n"), $script:utf8)
        }
        { Invoke-QuietScriptSyncScriptsReadme @paths } | Should -Throw -ExpectedMessage 'ScriptsDocLineEndingsStale: Alpha.md, lib/Foo.md'
    }

    It 'stops at the first failed step' {
        $paths = & $script:newTree -Scripts 'Alpha.ps1'
        Use-QuietTestNonTerminatingError -Module $script:library -Command 'Test-Path' -Action {
            { Invoke-QuietScriptSyncScriptsReadme @paths } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
        }
    }
}
