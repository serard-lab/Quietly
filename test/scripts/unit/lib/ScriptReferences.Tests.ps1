#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name ScriptReferences
    # Scripts that name each other in every form the scan reads, and tests that name libraries.
    $newFixture={
        $root=[IO.Path]::Combine($TestDrive,'repo-'+[guid]::NewGuid().ToString('N'))
        $files=[ordered]@{
            'scripts/lib/A.psm1'="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'B.psm1'))`nImport-Module ""`$PSScriptRoot/Pathed.psm1""`nfunction Get-A { 1 }"
            'scripts/lib/B.psm1'="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,`"Transitive.psm1`"))`nfunction Get-B { 2 }"
            'scripts/lib/Transitive.psm1'="# uses 'A.psm1'`nfunction Get-T { 3 }"
            'scripts/lib/Pathed.psm1'='function Get-P { & ([IO.Path]::Combine($PSScriptRoot,''../Up.ps1'')); Import-Module "$PSScriptRoot\Slashed.psm1" }'
            'scripts/lib/Slashed.psm1'='function Get-S { 8 }'
            'scripts/lib/Helper.psm1'='function Get-H { 4 }'
            'scripts/Up.ps1'='param() 7'
            'scripts/Entry.ps1'='param() 6'
            'test/unit/A.Tests.ps1'="Import-QuietTestLibrary -Name A`n& ([IO.Path]::Combine(`$root,'Entry.ps1'))`n`$null=Import-QuietTestLibrary 'Helper'`nImport-QuietTestLibrary -Name `$dynamic`n'Missing.psm1'`nDescribe a { It b { } }"
        }
        foreach($entry in $files.GetEnumerator()){$null=New-QuietTestFile ([IO.Path]::Combine([string[]](@($root)+$entry.Key.Split('/')))) $entry.Value}
        [pscustomobject]@{Root=$root;Scripts=[IO.Path]::Combine($root,'scripts');Tests=[IO.Path]::Combine($root,'test')}
    }
    $relative={param($Fixture,[string[]]$Paths) @($Paths|ForEach-Object {[IO.Path]::GetRelativePath($Fixture.Scripts,$_).Replace('\','/')})}
}

Describe 'Get-QuietScriptTreeFiles' {
    It 'lists the files of every subdirectory and skips a linked directory' {
        $root=[IO.Path]::Combine($TestDrive,'tree-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'in','top.txt')) 'a'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'in','deep','down.txt')) 'b'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'outside','linked.txt')) 'c'
        $link=[IO.Path]::Combine($root,'in','link')
        try{
            if($IsWindows){$null=New-Item -ItemType Junction -Path $link -Target ([IO.Path]::Combine($root,'outside')) -ErrorAction Stop}
            else{$null=[IO.Directory]::CreateSymbolicLink($link,[IO.Path]::Combine($root,'outside'))}
        }catch{Set-ItResult -Skipped -Because "a directory link cannot be created here: $($_.Exception.Message)";return}
        @(Get-QuietScriptTreeFiles ([IO.Path]::Combine($root,'in'))|ForEach-Object {[IO.Path]::GetRelativePath($root,$_).Replace('\','/')}|Sort-Object -CaseSensitive) -join ','|
            Should -BeExactly 'in/deep/down.txt,in/top.txt'
    }

    It 'returns full paths' {
        $root=[IO.Path]::Combine($TestDrive,'tree-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'one.txt')) 'a'
        Get-QuietScriptTreeFiles $root|Should -BeExactly ([IO.Path]::Combine($root,'one.txt'))
    }

    It 'returns nothing for a missing directory' {
        @(Get-QuietScriptTreeFiles ([IO.Path]::Combine($TestDrive,'missing-tree'))).Count|Should -Be 0
    }
}

Describe 'Get-QuietScriptReferences' {
    BeforeAll {$fixture=& $newFixture}

    It 'for <File>, finds <Expected>' -ForEach @(
        @{File='scripts/lib/A.psm1';Expected='lib/B.psm1,lib/Pathed.psm1'}
        @{File='scripts/lib/B.psm1';Expected='lib/Transitive.psm1'}
        @{File='scripts/lib/Transitive.psm1';Expected='lib/A.psm1'}
        @{File='scripts/lib/Pathed.psm1';Expected='Up.ps1,lib/Slashed.psm1'}
        @{File='scripts/lib/Helper.psm1';Expected=''}
        @{File='test/unit/A.Tests.ps1';Expected='lib/A.psm1,Entry.ps1,lib/Helper.psm1'}
    ) {
        $found=@(Get-QuietScriptReferences -ScriptsRoot $fixture.Scripts -Path ([IO.Path]::Combine([string[]](@($fixture.Root)+$File.Split('/')))))
        foreach($path in $found){[IO.Path]::IsPathFullyQualified($path)|Should -BeTrue;[IO.File]::Exists($path)|Should -BeTrue}
        (& $relative $fixture $found) -join ','|Should -BeExactly $Expected
    }

    It 'returns both files when the name exists under lib/ and at the root' {
        $root=[IO.Path]::Combine($TestDrive,'twin-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Twin.ps1')) '1'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Twin.ps1')) '2'
        $caller=New-QuietTestFile ([IO.Path]::Combine($root,'caller.ps1')) "& 'Twin.ps1'"
        $twins=[pscustomobject]@{Scripts=[IO.Path]::Combine($root,'scripts')}
        (& $relative $twins @(Get-QuietScriptReferences -ScriptsRoot $twins.Scripts -Path $caller)) -join ','|Should -BeExactly 'lib/Twin.ps1,Twin.ps1'
    }

    It 'fills then reuses a shared cache' {
        $test=[IO.Path]::Combine($fixture.Tests,'unit','A.Tests.ps1')
        $direct=@(Get-QuietScriptReferences -ScriptsRoot $fixture.Scripts -Path $test)
        $cache=[Collections.Generic.Dictionary[string,string[]]]::new([StringComparer]::Ordinal)
        (Get-QuietScriptReferences -ScriptsRoot $fixture.Scripts -Path $test -ReferenceCache $cache) -join '|'|Should -BeExactly ($direct -join '|')
        $cache[$test] -join '|'|Should -BeExactly ($direct -join '|')
        # A cached file is not read again: a missing file answers from the cache.
        $gone=[IO.Path]::Combine($fixture.Tests,'unit','Gone.Tests.ps1')
        $cache[$gone]=[string[]]@('cached')
        Get-QuietScriptReferences -ScriptsRoot $fixture.Scripts -Path $gone -ReferenceCache $cache|Should -BeExactly 'cached'
        {Get-QuietScriptReferences -ScriptsRoot $fixture.Scripts -Path $gone}|Should -Throw
    }

    It 'caches an empty result too' {
        $cache=[Collections.Generic.Dictionary[string,string[]]]::new([StringComparer]::Ordinal)
        $helper=[IO.Path]::Combine($fixture.Scripts,'lib','Helper.psm1')
        @(Get-QuietScriptReferences -ScriptsRoot $fixture.Scripts -Path $helper -ReferenceCache $cache).Count|Should -Be 0
        $cache.ContainsKey($helper)|Should -BeTrue
    }
}
