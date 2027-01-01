#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $releaseTagsModule = Import-QuietTestLibrary -Name ReleaseTags
    & $releaseTagsModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        Import-Module ([IO.Path]::Combine($library, 'GalleryRelease.psm1')) -DisableNameChecking -ErrorAction Stop
    }
    $manifestPath = [IO.Path]::Combine($TestDrive,'module.psd1')
    $script:commitA = 'a' * 40
    $script:commitB = 'b' * 40
    $script:core = 'Quietly'
    $script:gitModule = 'Quietly.Git'
    # Strict Git double: it accepts only the exact argument vectors the library is expected to send.
    $script:git = {
        param([string[]]$Arguments)
        $w = $script:world
        $joined = @($Arguments) -join [char]0x1F
        $w.Calls.Add(@($Arguments) -join ' ')
        $lines = @()
        $f = '[^\x1F]'
        if ($joined -cmatch "\Afor-each-ref\x1F--format=%\(refname\)%09%\(objecttype\)\x1Frefs/tags/($f+)\z") {
            $tag = $null
            if ($w.Tags.TryGetValue($Matches[1], [ref]$tag)) { $lines = @("refs/tags/$($Matches[1])`t$($tag.Type)") }
        } elseif ($joined -cmatch "\Afor-each-ref\x1F--format=%\(contents\)\x1Frefs/tags/($f+)\z") {
            $lines = @($w.Tags[$Matches[1]].Contents -split "`n")
        } elseif ($joined -cmatch "\Arev-parse\x1F--verify\x1FHEAD\^\{commit\}\z") {
            $lines = @($w.Head)
        } elseif ($joined -cmatch "\Arev-parse\x1F--abbrev-ref\x1FHEAD\z") {
            $lines = @($w.Branch)
        } elseif ($joined -cmatch "\Arev-parse\x1F--verify\x1FFETCH_HEAD\^\{commit\}\z") {
            $lines = @($w.Tip)
        } elseif ($joined -cmatch "\Arev-parse\x1F--verify\x1Frefs/tags/($f+)\^\{commit\}\z") {
            $lines = @($w.Tags[$Matches[1]].Commit)
        } elseif ($joined -cmatch "\Astatus\x1F--porcelain=v1\x1F--untracked-files=normal\z") {
            $w.StatusCalls++
            if ($w.Dirty -or $w.StatusCalls -gt $w.DirtyAfter) { $lines = @(' M module.psd1') }
        } elseif ($joined -cmatch "\Atag\x1F--list\z") {
            $lines = @($w.Tags.Keys)
        } elseif ($joined -cmatch "\A-c\x1Ftag\.gpgSign=false\x1Ftag\x1F--annotate\x1F--message\x1F($f*)\x1F--\x1F($f+)\x1F([0-9a-f]{40})\z") {
            $commit = if ($w.TagCommit) { $w.TagCommit } else { $Matches[3] }
            $w.Tags[$Matches[2]] = [pscustomobject]@{ Type = 'tag'; Commit = $commit; Contents = $Matches[1] }
        } elseif ($joined -cmatch "\Als-remote\x1F--tags\x1F--refs\x1F($f+)\z") {
            $lines = @($w.Remote | ForEach-Object { ('0' * 40) + "`t$($w.RemotePrefix)$_" })
        } elseif ($joined -cmatch "\Afetch\x1F--no-tags\x1F--quiet\x1F($f+)\x1Frefs/heads/($f+)\z") {
            $w.Fetched = "$($Matches[1]) $($Matches[2])"
        } elseif ($joined -cmatch "\Arev-list\x1F--max-count=1\x1F([0-9a-f]{40})\x1F\^([0-9a-f]{40})\x1F--\z") {
            if ($Matches[2] -cne $w.Tip) { throw 'rev-list must exclude the fetched delivery tip' }
            if (!$w.Contained) { $lines = @($Matches[1]) }
        } elseif ($joined -cmatch "\Apush\x1F--atomic\x1F($f+)((?:\x1F$f+)+)\z") {
            $specs = @($Matches[2].Substring(1) -split [char]0x1F)
            foreach ($spec in $specs) { if ($spec -cnotmatch '\Arefs/tags/([^:]+):refs/tags/([^:]+)\z' -or $Matches[1] -cne $Matches[2]) { throw "Unexpected push refspec: $spec" } }
            if ($w.PushFails) { throw 'remote rejected the push' }
            foreach ($spec in $specs) { $w.Remote.Add(($spec -split ':')[0].Substring(10)) }
        } else {
            throw ('Unexpected git call: ' + (@($Arguments) -join ' '))
        }
        $lines = @($lines | Where-Object { $null -ne $_ })
        [pscustomobject]@{ Value = ($lines -join "`n"); HasOutput = [bool]$lines.Count; Lines = $lines }
    }
    function Get-ReleaseTagsHostText([scriptblock]$Action) {
        $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $path -UseMinimalHeader
        try { $null = & $Action } finally { $null = Stop-Transcript }
        [IO.File]::ReadAllText($path) -replace '\r?\n', ''
    }
    function New-ReleaseTagsWorld {
        $script:world = [pscustomobject]@{
            Head = $script:commitA; Branch = 'feature/release'; Dirty = $false; DirtyAfter = [int]::MaxValue; StatusCalls = 0
            Tags = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
            Remote = [Collections.Generic.List[string]]::new(); RemotePrefix = 'refs/tags/'; Tip = 'f' * 40; Contained = $true; PushFails = $false
            Advance = $true; TagCommit = $null; Fetched = $null
            Calls = [Collections.Generic.List[string]]::new()
        }
    }
    function Add-ReleaseTagsTag([string]$Name, [string]$Commit, [string]$Type = 'tag', [string]$Contents = 'release') {
        $script:world.Tags[$Name] = [pscustomobject]@{ Type = $Type; Commit = $Commit; Contents = $Contents }
    }
    function Get-ReleaseTagsBatch([string]$Revision, [string[]]$Tags) {
        "release`n`nQuietly-Release-Batch: " + (@{ SchemaVersion = 1; Revision = $Revision; Tags = $Tags } | ConvertTo-Json -Compress)
    }
}

Describe 'Get-QuietReleaseManifestText' {
    It 'changes only the two selected value spans' {
        $text = @'
@{
    ModuleVersion = "1.2.3" # previous version — kept
    RequiredModules = @(@{ ModuleName='Other'; ModuleVersion='1.2.3' })
    PrivateData = @{
        PSData = @{ Prerelease = "beta2"; ReleaseNotes = 'beta2' }
    }
}
'@
        $expected = $text.Replace('"1.2.3"',"'2.0.0'").Replace('"beta2"',"'preview3'")
        Get-QuietReleaseManifestText -Text $text -Version 2.0.0-preview3 | Should -BeExactly $expected
    }

    It 'adds a prerelease within <Layout> without corrupting the literal data file' -ForEach @(
        @{ Layout = 'the root'; Metadata = '' }
        @{ Layout = 'an empty PrivateData map'; Metadata = 'PrivateData=@{}' }
        @{ Layout = 'an empty PSData map'; Metadata = 'PrivateData=@{ PSData=@{} }' }
        @{ Layout = 'PSData with a trailing comment'; Metadata = "PrivateData=@{ PSData=@{ Tags=@('Quietly') # keep me`n } }" }
    ) {
        $text = "@{ ModuleVersion='1.2.3'; $Metadata }"
        $updated = Get-QuietReleaseManifestText -Text $text -Version 1.2.3-preview3
        $null = New-QuietTestFile -Path $manifestPath -Text $updated
        $data = Import-PowerShellDataFile -LiteralPath $manifestPath
        $data.ModuleVersion | Should -BeExactly '1.2.3'
        $data.PrivateData.PSData.Prerelease | Should -BeExactly 'preview3'
        if ($Layout -like '*comment*') {
            $updated | Should -Match '# keep me'
            $data.PrivateData.PSData.Tags | Should -Be @('Quietly')
        }
    }

    It 'reads the keys of a manifest whatever their case' {
        $text = '@{ moduleversion="1.2.3"; privatedata=@{ psdata=@{ prerelease="beta2" } } }'
        $expected = $text.Replace('"1.2.3"', "'2.0.0'").Replace('"beta2"', "'preview3'")
        Get-QuietReleaseManifestText -Text $text -Version 2.0.0-preview3 | Should -BeExactly $expected
    }

    It 'rewrites a prerelease label that differs by case only' {
        $text = "@{ ModuleVersion='1.2.3'; PrivateData=@{ PSData=@{ Prerelease='Preview3' } } }"
        Get-QuietReleaseManifestText -Text $text -Version 1.2.3-preview3 | Should -BeExactly $text.Replace('Preview3', 'preview3')
    }

    It 'adds the prerelease right after the opening brace of the root' {
        Get-QuietReleaseManifestText -Text "@{ModuleVersion='1.2.3'}" -Version 1.2.3-preview3 |
            Should -BeExactly "@{PrivateData=@{PSData=@{Prerelease='preview3'}};ModuleVersion='1.2.3'}"
    }

    It 'clears a prerelease for a stable version and preserves other PSData' {
        $text = "@{ ModuleVersion='1.2.3'; PrivateData=@{ PSData=@{ Prerelease='preview3'; Tags=@('Quietly') } } }"
        $expected = $text.Replace("'1.2.3'","'1.2.4'").Replace("'preview3'","''")
        Get-QuietReleaseManifestText -Text $text -Version 1.2.4 | Should -BeExactly $expected
    }

    It 'keeps an absent prerelease absent when selecting a stable version' -ForEach @(
        @{ Metadata = '' }
        @{ Metadata = 'PrivateData=@{}' }
        @{ Metadata = 'PrivateData=@{ PSData=@{} }' }
    ) {
        $text = "@{ ModuleVersion='1.2.3'; $Metadata }"
        Get-QuietReleaseManifestText -Text $text -Version 1.2.4 | Should -BeExactly ($text.Replace('1.2.3','1.2.4'))
    }

    It 'leaves an empty prerelease label untouched, whatever its quotes, when selecting a stable version' {
        # A stable version has an empty suffix, equal to the empty label: rewriting "" as '' would be a spurious edit.
        $text = "@{ ModuleVersion='1.2.3'; PrivateData=@{ PSData=@{ Prerelease=`"`" } } }"
        Get-QuietReleaseManifestText -Text $text -Version 1.2.3 | Should -BeExactly $text
    }

    It 'keeps formatting when the version already matches and normalizes repository line endings' {
        $text = "@{`r`nModuleVersion=`"1.2.3`"; PrivateData=@{PSData=@{Prerelease=`"preview3`"}}`r}"
        $expected = $text.Replace("`r`n","`n").Replace("`r","`n")
        Get-QuietReleaseManifestText -Text $text -Version '1.2.3-preview3' | Should -BeExactly $expected
    }

    It 'rejects invalid manifest layout <Case>' -ForEach @(
        @{ Case = 'broken syntax'; Source = '@{'; ErrorCode = 'ReleaseManifestInvalid' }
        @{ Case = 'multiple statements'; Source = "@{ModuleVersion='1.2.3'}; 0"; ErrorCode = 'ReleaseManifestInvalid' }
        @{ Case = 'a statement after the data'; Source = '@{ModuleVersion=''1.2.3''}; if ($true) { }'; ErrorCode = 'ReleaseManifestInvalid' }
        @{ Case = 'a pipeline'; Source = "@{ModuleVersion='1.2.3'} | Out-Null"; ErrorCode = 'ReleaseManifestInvalid' }
        @{ Case = 'control flow'; Source = 'if ($true) { @{} }'; ErrorCode = 'ReleaseManifestInvalid' }
        @{ Case = 'a scalar'; Source = '42'; ErrorCode = 'ReleaseManifestInvalid' }
        @{ Case = 'dynamic data'; Source = "@{ModuleVersion=(Get-Date)}"; ErrorCode = 'ReleaseManifestMustBeLiteral' }
        @{ Case = 'a missing version'; Source = '@{}'; ErrorCode = 'ReleaseManifestPublicationMetadataRequired' }
        @{ Case = 'scalar PrivateData'; Source = "@{ModuleVersion='1.2.3'; PrivateData='text'}"; ErrorCode = 'ReleaseManifestPublicationMetadataRequired' }
        @{ Case = 'scalar PSData'; Source = "@{ModuleVersion='1.2.3'; PrivateData=@{PSData='text'}}"; ErrorCode = 'ReleaseManifestPublicationMetadataRequired' }
    ) {
        { Get-QuietReleaseManifestText -Text $Source -Version 2.0.0-preview3 } | Should -Throw -ExpectedMessage $ErrorCode
    }

    It 'rejects invalid version <Version>' -ForEach @(
        @{ Version = '01.2.3' }
        @{ Version = '1.2' }
        @{ Version = '1.2.3.4' }
        @{ Version = '1.2.3-preview.3' }
        @{ Version = '1.2.3+build' }
        @{ Version = '1.2.2147483648' }
    ) {
        { Get-QuietReleaseManifestText -Text "@{ModuleVersion='1.2.3'}" -Version $Version } |
            Should -Throw -ExpectedMessage 'ReleaseVersionInvalid'
    }

    It 'rejects generated malformed version suffixes and trailing content' {
        $null = Invoke-QuietProperty -Name 'module-version-invalid-input' -Seed (Get-QuietTestSeed) -Count 90 -Generator { param($random)
            $version = "$($random.Next(100)).$($random.Next(100)).$($random.Next(100))"
            $separator = Get-QuietRandomItem $random @('-preview.','+build',' ',[string][char]10)
            $version + $separator + (New-QuietRandomString $random -Alphabet 'abc0123-_' -MinLength 1 -MaxLength 15)
        } -Property { param($case)
            try { $null = Get-QuietReleaseManifestText -Text "@{ModuleVersion='1.2.3'}" -Version $case }
            catch {
                if ($_.Exception.Message -ceq 'ReleaseVersionInvalid') { return $true }
                throw
            }
            return $false
        }
    }
}

Describe 'Get-QuietDependencyManifestText' {
    It 'refuses a manifest with <Case>' -ForEach @(
        @{ Case = 'no requirement'; Required = '' }
        @{ Case = 'a bare name'; Required = "RequiredModules=@('Quietly')" }
        @{ Case = 'an exact version'; Required = "RequiredModules=@(@{ModuleName='Quietly';RequiredVersion='1.0.0'})" }
        @{ Case = 'another module'; Required = "RequiredModules=@(@{ModuleName='Other';ModuleVersion='1.0.0'})" }
        @{ Case = 'two minimums'; Required = "RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='1.0.0'},@{ModuleName='Quietly';ModuleVersion='1.1.0'})" }
    ) {
        { Get-QuietDependencyManifestText -Text "@{ModuleVersion='4.5.6';$Required}" -Name Quietly -Version 1.2.0 } | Should -Throw -ExpectedMessage 'CoreDependencyNotDeclared: Quietly'
    }

    It 'refuses the text <Text>, which is no manifest' -ForEach @(@{ Text = '' }, @{ Text = "'text'" }, @{ Text = "@{ModuleVersion='1.0.0'" }, @{ Text = "& { @{RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='1.0.0'})} }" }) {
        { Get-QuietDependencyManifestText -Text $Text -Name Quietly -Version 1.0.0 } | Should -Throw -ExpectedMessage 'CoreDependencyManifestInvalid'
    }

    It 'reads names and keys whatever their case' {
        Get-QuietDependencyManifestText -Text "@{requiredmodules=@(@{modulename='QUIETLY';moduleversion='1.0.0'})}" -Name Quietly -Version 0.0.1 |
            Should -BeExactly "@{requiredmodules=@(@{modulename='QUIETLY';moduleversion='0.0.1'})}"
    }

    It 'keeps every other character for generated manifests' {
        $seed = 20261231
        $null = Invoke-QuietProperty -Name 'dependency-edit' -Seed $seed -Count 60 -Generator { param($random)
            @{ Old = "$($random.Next(0,50)).$($random.Next(0,50)).$($random.Next(0,50))"; New = "$($random.Next(0,50)).$($random.Next(0,50)).$($random.Next(0,50))"; Pad = ' ' * $random.Next(0,5); Quote = @("'",'"')[$random.Next(0,2)] }
        } -Property { param($case)
            $before = "@{$($case.Pad)ModuleVersion='$($case.Old)';RequiredModules=@($($case.Pad)@{ModuleName='Quietly';ModuleVersion="
            $after = "$($case.Pad)});Description='$($case.Old)'}"
            $result = Get-QuietDependencyManifestText -Text ($before + $case.Quote + $case.Old + $case.Quote + $after) -Name Quietly -Version $case.New
            $result -ceq ($before + "'" + $case.New + "'" + $after)
        }
    }
}

Describe 'Get-QuietNextPreviewNumber' {
    BeforeAll { $module = 'Quietly.Git' }

    It 'starts at one without matching tags' {
        Get-QuietNextPreviewNumber -Module $module -Version 1.2.3 | Should -Be 1
        Get-QuietNextPreviewNumber -Module $module -Version 1.2.3 -Tags @("$module/v1.2.3", "$module/v1.2.4-preview9") | Should -Be 1
    }

    It 'orders previews numerically and reads local names, refs and ls-remote records' {
        $tags = @("$module/v1.2.3-preview9", "refs/tags/$module/v1.2.3-preview10", ("0"*40)+"`trefs/tags/$module/v1.2.3-preview2")
        Get-QuietNextPreviewNumber -Module $module -Version 1.2.3 -Tags $tags | Should -Be 11
        $tags = @("$module/v1.2.3-preview2", ("0"*40)+"`trefs/tags/$module/v1.2.3-preview12")
        Get-QuietNextPreviewNumber -Module $module -Version 1.2.3 -Tags $tags | Should -Be 13
    }

    It 'ignores <Case>' -ForEach @(
        @{ Case = 'another package sharing the prefix'; Tag = 'Quietly.GitX/v1.2.3-preview7' }
        @{ Case = 'another package ending with the name'; Tag = 'Other.Quietly.Git/v1.2.3-preview7' }
        @{ Case = 'an unescaped dot match'; Tag = 'QuietlyxGit/v1.2.3-preview7' }
        @{ Case = 'another base version'; Tag = 'Quietly.Git/v1.2.30-preview7' }
        @{ Case = 'a zero preview'; Tag = 'Quietly.Git/v1.2.3-preview0' }
        @{ Case = 'a leading zero'; Tag = 'Quietly.Git/v1.2.3-preview07' }
        @{ Case = 'a dotted label'; Tag = 'Quietly.Git/v1.2.3-preview.7' }
        @{ Case = 'another case'; Tag = 'Quietly.Git/v1.2.3-Preview7' }
        @{ Case = 'trailing content'; Tag = 'Quietly.Git/v1.2.3-preview7^{}' }
        @{ Case = 'a ref prefix in another case'; Tag = 'Refs/Tags/Quietly.Git/v1.2.3-preview7' }
    ) {
        Get-QuietNextPreviewNumber -Module $module -Version 1.2.3 -Tags @($Tag) | Should -Be 1
    }

    It 'rejects a counter that cannot be incremented within Int32 (<Number>)' -ForEach @(
        @{ Number = '2147483647' }
        @{ Number = '99999999999999999999' }
    ) {
        { Get-QuietNextPreviewNumber -Module $module -Version 1.2.3 -Tags @("$module/v1.2.3-preview$Number") } |
            Should -Throw -ExpectedMessage 'ReleasePreviewNumberOverflow'
    }

    It 'returns the maximum plus one whatever the tag order' {
        $null = Invoke-QuietProperty -Name 'release-next-preview' -Seed (Get-QuietTestSeed) -Count 60 -Generator { param($random)
            $numbers = @(1..($random.Next(1, 12)) | ForEach-Object { $random.Next(1, 5000) })
            [pscustomobject]@{ Numbers = $numbers; Noise = $random.Next(0, 4) }
        } -Property { param($case)
            $tags = [Collections.Generic.List[string]]::new()
            foreach ($number in $case.Numbers) { $tags.Add("$module/v1.2.3-preview$number") }
            for ($index = 0; $index -lt $case.Noise; $index++) { $tags.Add("$module/v9.9.9-preview99999") }
            $shuffled = @($tags | Sort-Object { [guid]::NewGuid() })
            (Get-QuietNextPreviewNumber -Module $module -Version 1.2.3 -Tags $shuffled) -eq (($case.Numbers | Measure-Object -Maximum).Maximum + 1)
        }
    }
}

Describe 'Release tag Git operations' {
    BeforeEach {
        New-ReleaseTagsWorld
        Mock Write-Warning -ModuleName ReleaseTags {}
    }

    Context 'Assert-QuietReleaseTagSet' {
        It 'returns the commit of one annotated tag without a batch record' {
            Add-ReleaseTagsTag "$core/v1.2.3" $commitA
            Assert-QuietReleaseTagSet -Tag "$core/v1.2.3" -GitCommand $git | Should -BeExactly $commitA
        }

        It 'accepts a batch whose every member records the same revision and tag set in any order' {
            $tags = @("$core/v1.2.3", "$gitModule/v1.2.3")
            Add-ReleaseTagsTag $tags[0] $commitA -Contents (Get-ReleaseTagsBatch $commitA $tags)
            Add-ReleaseTagsTag $tags[1] $commitA -Contents (Get-ReleaseTagsBatch $commitA @($tags[1], $tags[0]))
            Assert-QuietReleaseTagSet -Tag $tags -GitCommand $git | Should -BeExactly $commitA
        }

        It 'accepts a batch of exactly 32 tags' {
            $tags = @(1..32 | ForEach-Object { "Module$_/v1.2.3" })
            foreach ($name in $tags) { Add-ReleaseTagsTag $name $commitA -Contents (Get-ReleaseTagsBatch $commitA $tags) }
            Assert-QuietReleaseTagSet -Tag $tags -GitCommand $git | Should -BeExactly $commitA
        }

        It 'rejects an unusable selection (<Case>)' -ForEach @(
            @{ Case = 'duplicates'; Count = 0; Duplicate = $true }
            @{ Case = 'more than 32 tags'; Count = 33; Duplicate = $false }
        ) {
            $tags = if ($Duplicate) { @("$core/v1.2.3", "$core/v1.2.3") } else { @(1..$Count | ForEach-Object { "$core/v1.2.$_" }) }
            { Assert-QuietReleaseTagSet -Tag $tags -GitCommand $git } | Should -Throw -ExpectedMessage 'ReleaseTagSetInvalid'
            $world.Calls.Count | Should -Be 0
        }

        It 'rejects the tag name <Name> before reading refs' -ForEach @(
            @{ Name = 'v1.2.3' }
            @{ Name = '-Core/v1.2.3' }
            @{ Name = 'Core/1.2.3' }
            @{ Name = 'Core/v1.2.3 ' }
            @{ Name = 'Core/vx' }
            @{ Name = 'Core/V1.2.3' }
            @{ Name = 'Core/v1.2.3:refs/heads/develop' }
        ) {
            { Assert-QuietReleaseTagSet -Tag $Name -GitCommand $git } | Should -Throw -ExpectedMessage "ReleaseTagNameInvalid: $Name"
            $world.Calls.Count | Should -Be 0
        }

        It 'rejects a missing, lightweight or mismatching tag (<Case>)' -ForEach @(
            @{ Case = 'missing'; Expected = 'ReleaseTagMissingLocally' }
            @{ Case = 'lightweight'; Expected = 'ReleaseTagNotAnnotated' }
            @{ Case = 'two revisions'; Expected = 'ReleaseTagRevisionMismatch' }
            @{ Case = 'an object type in another case'; Expected = 'ReleaseTagNotAnnotated' }
            @{ Case = 'a revision in another case'; Expected = 'ReleaseTagRevisionMismatch' }
        ) {
            $tags = @("$core/v1.2.3", "$gitModule/v1.2.3")
            $batch = Get-ReleaseTagsBatch $commitA $tags
            Add-ReleaseTagsTag $tags[0] $commitA -Contents $batch
            switch ($Case) {
                'lightweight' { Add-ReleaseTagsTag $tags[1] $commitA -Type 'commit' -Contents $batch }
                'two revisions' { Add-ReleaseTagsTag $tags[1] $commitB -Contents $batch }
                'an object type in another case' { Add-ReleaseTagsTag $tags[1] $commitA -Type 'TAG' -Contents $batch }
                'a revision in another case' { Add-ReleaseTagsTag $tags[1] $commitA.ToUpperInvariant() -Contents $batch }
            }
            { Assert-QuietReleaseTagSet -Tag $tags -GitCommand $git } | Should -Throw -ExpectedMessage "$Expected*$($tags[1])"
        }

        It 'ignores a listed ref whose name differs by case only' {
            $lines = @("refs/tags/$($core.ToUpperInvariant())/v1.2.3`ttag")
            $listing = { [pscustomobject]@{ Value = $lines -join "`n"; HasOutput = $true; Lines = $lines } }.GetNewClosure()
            { Assert-QuietReleaseTagSet -Tag "$core/v1.2.3" -GitCommand $listing } | Should -Throw -ExpectedMessage "ReleaseTagMissingLocally: $core/v1.2.3"
        }

        It 'rejects a batch record that does not describe the selection (<Case>)' -ForEach @(
            @{ Case = 'a missing member'; Kind = 'members' }
            @{ Case = 'another revision'; Kind = 'revision' }
            @{ Case = 'the revision in another case'; Kind = 'revision-case' }
            @{ Case = 'a member in another case'; Kind = 'members-case' }
            @{ Case = 'two records'; Kind = 'twice' }
            @{ Case = 'no record in a multi-tag set'; Kind = 'none' }
        ) {
            $tags = @("$core/v1.2.3", "$gitModule/v1.2.3")
            $contents = switch ($Kind) {
                'members' { Get-ReleaseTagsBatch $commitA @($tags[0]) }
                'revision' { Get-ReleaseTagsBatch $commitB $tags }
                'revision-case' { Get-ReleaseTagsBatch $commitA.ToUpperInvariant() $tags }
                'members-case' { Get-ReleaseTagsBatch $commitA @($tags[0].Replace('/v', '/V'), $tags[1]) }
                'twice' { (Get-ReleaseTagsBatch $commitA $tags) + "`n" + ((Get-ReleaseTagsBatch $commitA $tags) -split "`n")[-1] }
                'none' { 'release without batch' }
            }
            Add-ReleaseTagsTag $tags[0] $commitA -Contents $contents
            Add-ReleaseTagsTag $tags[1] $commitA -Contents $contents
            { Assert-QuietReleaseTagSet -Tag $tags -GitCommand $git } | Should -Throw -ExpectedMessage "ReleaseTagBatchMismatch: $($tags[0])"
        }
    }

    Context 'Assert-QuietReleaseDelivery' {
        It 'fetches only the delivery branch and returns its tip when the revision is merged' {
            Assert-QuietReleaseDelivery -Tag "$core/v1.2.3" -Revision $commitA -Remote origin -DeliveryBranch develop -GitCommand $git |
                Should -BeExactly $world.Tip
            $world.Calls | Should -Contain 'fetch --no-tags --quiet origin refs/heads/develop'
            $world.Calls | Should -Contain "rev-list --max-count=1 $commitA ^$($world.Tip) --"
        }

        It 'rejects a tag that already exists remotely before fetching' {
            $world.Remote.Add("$gitModule/v1.2.3")
            { Assert-QuietReleaseDelivery -Tag @("$core/v1.2.3", "$gitModule/v1.2.3") -Revision $commitA -Remote origin -DeliveryBranch develop -GitCommand $git } |
                Should -Throw -ExpectedMessage "ReleaseTagAlreadyExists: $gitModule/v1.2.3"
            @($world.Calls | Where-Object { $_ -like 'fetch*' }).Count | Should -Be 0
        }

        It 'accepts a tag that the remote holds <Case> only' -ForEach @(
            @{ Case = 'in another case'; Name = 'Quietly/V1.2.3'; Prefix = 'refs/tags/' }
            @{ Case = 'under a prefix of another case'; Name = 'Quietly/v1.2.3'; Prefix = 'Refs/Tags/' }
        ) {
            $world.Remote.Add($Name)
            $world.RemotePrefix = $Prefix
            Assert-QuietReleaseDelivery -Tag "$core/v1.2.3" -Revision $commitA -Remote origin -DeliveryBranch develop -GitCommand $git |
                Should -BeExactly $world.Tip
        }

        It 'rejects a revision outside the remote delivery branch' {
            $world.Contained = $false
            { Assert-QuietReleaseDelivery -Tag "$core/v1.2.3" -Revision $commitA -Remote upstream -DeliveryBranch release/main -GitCommand $git } |
                Should -Throw -ExpectedMessage "ReleaseRevisionNotOnDeliveryBranch: $commitA is not contained in upstream/release/main; merge its pull request first."
            $world.Fetched | Should -BeExactly 'upstream release/main'
        }

        It 'validates <Parameter> before any Git call' -ForEach @(
            @{ Parameter = 'Revision'; Value = 'HEAD' }
            @{ Parameter = 'Remote'; Value = '--upload-pack=x' }
            @{ Parameter = 'DeliveryBranch'; Value = '-develop' }
        ) {
            $arguments = @{ Tag = "$core/v1.2.3"; Revision = $commitA; Remote = 'origin'; DeliveryBranch = 'develop'; GitCommand = $git }
            $arguments[$Parameter] = $Value
            { Assert-QuietReleaseDelivery @arguments } | Should -Throw
            $world.Calls.Count | Should -Be 0
        }
    }

    Context 'Push-QuietReleaseTags' {
        BeforeEach {
            $script:tags = @("$core/v1.2.3", "$gitModule/v1.2.3")
            foreach ($name in $tags) { Add-ReleaseTagsTag $name $commitA -Contents (Get-ReleaseTagsBatch $commitA $tags) }
        }

        It 'previews without fetching or pushing' {
            $result = Push-QuietReleaseTags -Tag $tags -GitCommand $git -WhatIf
            $result.Tags | Should -Be $tags
            $result.Revision | Should -BeExactly $commitA
            $result.DeliveryChecked | Should -BeFalse
            $result.Pushed | Should -BeFalse
            $result.TagPushState | Should -BeExactly 'NotRequested'
            @($world.Calls | Where-Object { $_ -match '\A(fetch|push|ls-remote)' }).Count | Should -Be 0
        }

        It 'describes the push and its delivery check in the preview' {
            $text = Get-ReleaseTagsHostText { Push-QuietReleaseTags -Tag $tags -Remote upstream -DeliveryBranch release/main -GitCommand $git -WhatIf }
            $text | Should -BeLike ('*What if: Performing the operation "Push release tags ' + $tags[0] + ', ' + $tags[1] + ' after checking upstream/release/main" on target "upstream @ ' + $commitA + '".*')
        }

        It 'pushes the whole batch atomically after the delivery check' {
            $result = Push-QuietReleaseTags -Tag $tags -Remote upstream -DeliveryBranch main -GitCommand $git -Confirm:$false
            $result.DeliveryChecked | Should -BeTrue
            $result.Pushed | Should -BeTrue
            $result.TagPushState | Should -BeExactly 'Confirmed'
            $result.Remote | Should -BeExactly 'upstream'
            $world.Calls[-1] | Should -BeExactly ("push --atomic upstream refs/tags/$($tags[0]):refs/tags/$($tags[0]) refs/tags/$($tags[1]):refs/tags/$($tags[1])")
            $world.Remote | Should -Be $tags
        }

        It 'does not push a revision missing from the delivery branch' {
            $world.Contained = $false
            { Push-QuietReleaseTags -Tag $tags -GitCommand $git -Confirm:$false } | Should -Throw -ExpectedMessage 'ReleaseRevisionNotOnDeliveryBranch*'
            @($world.Calls | Where-Object { $_ -like 'push*' }).Count | Should -Be 0
        }

        It 'warns that the outcome is unknown when the push fails' {
            $world.PushFails = $true
            $failure = $null
            try { $null = Push-QuietReleaseTags -Tag $tags -GitCommand $git -Confirm:$false } catch { $failure = $_ }
            $failure.Exception.Message | Should -BeExactly 'remote rejected the push'
            $state = $failure.Exception.Data['ReleaseTagPush']
            $state.TagPushState | Should -BeExactly 'Unknown'
            $state.DeliveryChecked | Should -Be $true
            $state.Pushed | Should -Be $false
            Should -Invoke Write-Warning -ModuleName ReleaseTags -Times 1 -Exactly -ParameterFilter { $Message -like '*outcome is unknown*' }
        }

        It 'rejects an incomplete batch before any remote access' {
            { Push-QuietReleaseTags -Tag $tags[0] -GitCommand $git -Confirm:$false } | Should -Throw -ExpectedMessage "ReleaseTagBatchMismatch: $($tags[0])"
            @($world.Calls | Where-Object { $_ -match '\A(fetch|push|ls-remote)' }).Count | Should -Be 0
        }
    }
}

Describe 'Release selection and orchestration' {
    BeforeAll {
        $script:core = 'Quietly'
        $script:gitModule = 'Quietly.Git'
        function New-ReleaseTagsWorkspace([string]$CoreVersion = '1.2.3', [string]$GitVersion = '1.2.3') {
            $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
            $script:targets = foreach ($entry in @(@($core, 'Core', $CoreVersion), @($gitModule, 'Git', $GitVersion))) {
                $path = [IO.Path]::Combine($root, 'src', $entry[1], "$($entry[0]).psd1")
                $null = New-QuietTestFile -Path $path -Text "@{`n    ModuleVersion = '$($entry[2])'`n    GUID = '00000000-0000-0000-0000-000000000001'`n}`n"
                [pscustomobject]@{ Module = $entry[0]; Component = $entry[1]; Version = $entry[2]; ManifestPath = $path }
            }
            $root
        }
    }
    BeforeEach {
        Mock Select-QuietGalleryReleaseTargets -ModuleName ReleaseTags { @($script:targets | Where-Object { 'All' -in $Module -or $_.Component -in $Module -or $_.Module -in $Module }) }
        Mock Write-Warning -ModuleName ReleaseTags {}
        $script:projects = @()
        Mock Get-QuietWorkspaceProjects -ModuleName ReleaseTags { $script:projects }
    }
    BeforeAll {
        function New-ReleaseTagsProject([string]$Name, [object[]]$Required) {
            [pscustomobject]@{ Name = $Name; Directory = "$TestDrive/$Name"; ManifestPath = "$TestDrive/$Name/$Name.psd1"; Manifest = @{ RequiredModules = $Required } }
        }
        function New-ReleaseTagsRelease([string]$Module, [string]$Version) { [pscustomobject]@{ Module = $Module; Version = $Version } }
        # A workspace whose Git manifest and engine both declare a minimum of Core 1.2.3.
        function New-ReleaseTagsDependentWorkspace([string]$CoreVersion = '1.2.3', [string]$GitVersion = '1.2.3') {
            $root = New-ReleaseTagsWorkspace -CoreVersion $CoreVersion -GitVersion $GitVersion
            $gitPath = $script:targets[1].ManifestPath
            $null = New-QuietTestFile -Path $gitPath -Text "@{`n    ModuleVersion = '$GitVersion' # own`n    RequiredModules = @(@{ ModuleName = '$core'; ModuleVersion = '1.2.3' })`n}`n"
            $directory = [IO.Path]::Combine($root, 'src', 'Core')
            $script:enginePath = [IO.Path]::Combine($directory, 'engine', 'QuietSession.cs')
            $null = New-QuietTestFile -Path $script:enginePath -Text "    public const string MinimumVersion = `"1.2.3`"; // 1.2.3`n"
            $script:projects = @(
                [pscustomobject]@{ Name = $core; Directory = $directory; ManifestPath = $script:targets[0].ManifestPath; Manifest = @{} }
                [pscustomobject]@{ Name = $gitModule; Directory = [IO.Path]::Combine($root, 'src', 'Git'); ManifestPath = $gitPath; Manifest = @{ RequiredModules = @(@{ ModuleName = $core; ModuleVersion = '1.2.3' }) } }
            )
            $root
        }
    }

    Context 'Get-QuietReleaseMinimumConflict and Get-QuietReleaseLoweredMinimum' {
        It 'describes each declared minimum above the release, the engine included' {
            $root = New-ReleaseTagsDependentWorkspace
            $conflicts = @(Get-QuietReleaseMinimumConflict -WorkspaceRoot $root -Release (New-ReleaseTagsRelease $core '1.0.0-preview'))
            $conflicts.Count | Should -Be 2
            $conflicts.Declarer | Should -BeExactly @('QuietSession.MinimumVersion', $gitModule)
            $conflicts.Package | Should -BeExactly @($core, $core)
            $conflicts.Minimum | Should -BeExactly @('1.2.3', '1.2.3')
            $conflicts.Version | Should -BeExactly @('1.0.0', '1.0.0')
            $conflicts.Path | Should -BeExactly @($enginePath, $targets[1].ManifestPath)
            $conflicts[1].Change | Should -BeExactly 'Quietly.Git requires Quietly 1.0.0 (was 1.2.3)'
        }

        It 'reports nothing for a release that satisfies every minimum' {
            $root = New-ReleaseTagsDependentWorkspace
            @(Get-QuietReleaseMinimumConflict -WorkspaceRoot $root -Release (New-ReleaseTagsRelease $core '1.2.3-preview1')).Count | Should -Be 0
        }

        It 'finds the minimums of a package named in another case' {
            $root = New-ReleaseTagsDependentWorkspace
            $conflicts = @(Get-QuietReleaseMinimumConflict -WorkspaceRoot $root -Release (New-ReleaseTagsRelease $core.ToUpperInvariant() '1.0.0'))
            $conflicts.Declarer | Should -BeExactly @('QuietSession.MinimumVersion', $gitModule)
            $conflicts.Engine | Should -BeExactly @($true, $false)
        }

        It 'reads the engine minimum of the released package only' {
            $root = New-ReleaseTagsDependentWorkspace
            @(Get-QuietReleaseMinimumConflict -WorkspaceRoot $root -Release (New-ReleaseTagsRelease $gitModule '0.0.1')).Count | Should -Be 0
        }

        It 'refuses an engine source without one readable minimum (<Text>)' -ForEach @(
            @{ Text = 'class QuietSession {}' }
            @{ Text = 'const string MinimumVersion = "1.2.3"; const string MinimumVersion = "1.2.3";' }
        ) {
            $root = New-ReleaseTagsDependentWorkspace
            $null = New-QuietTestFile -Path $enginePath -Text $Text
            { Get-QuietReleaseMinimumConflict -WorkspaceRoot $root -Release (New-ReleaseTagsRelease $core '1.0.0') } | Should -Throw -ExpectedMessage 'ReleaseEngineMinimumInvalid'
        }

        It 'refuses the version <Version>' -ForEach @(@{ Version = 'latest' }, @{ Version = '1' }) {
            { Get-QuietReleaseMinimumConflict -WorkspaceRoot root -Release (New-ReleaseTagsRelease $core $Version) } | Should -Throw -ExpectedMessage 'ReleaseVersionInvalid'
        }

        It 'describes the change of the requested components, also under WhatIf' {
            $root = New-ReleaseTagsDependentWorkspace
            $expected = @('QuietSession.MinimumVersion requires Quietly 1.0.0 (was 1.2.3)', 'Quietly.Git requires Quietly 1.0.0 (was 1.2.3)')
            Get-QuietReleaseLoweredMinimum -WorkspaceRoot $root -Module Core -Version 1.0.0 | Should -BeExactly $expected
            Get-QuietReleaseLoweredMinimum -WorkspaceRoot $root -Module Git -Version 1.0.0 | Should -BeNullOrEmpty
            & $releaseTagsModule { param($path) $WhatIfPreference = $true; $null = $WhatIfPreference; Get-QuietReleaseLoweredMinimum -WorkspaceRoot $path -Module Core -Version 1.0.0 } $root | Should -BeExactly $expected
        }
    }

    Context 'Assert-QuietReleaseDeclaredMinimum' {

        It 'names every module whose minimum is above the release, test companions included' {
            $script:projects = @(
                (New-ReleaseTagsProject $gitModule @(@{ ModuleName = $core; ModuleVersion = '0.2.0' }))
                (New-ReleaseTagsProject 'Quietly.Other' @(@{ ModuleName = $core; ModuleVersion = '0.0.1' }))
                (New-ReleaseTagsProject 'Quietly.Tests' @(@{ ModuleName = $core.ToUpperInvariant(); ModuleVersion = '0.1.0' }))
            )
            { Assert-QuietReleaseDeclaredMinimum -WorkspaceRoot root -Release (New-ReleaseTagsRelease $core '0.0.1-preview') } |
                Should -Throw -ExpectedMessage 'ReleaseVersionBelowDeclaredMinimum: Quietly 0.0.1-preview; Quietly.Git requires 0.2.0, Quietly.Tests requires 0.1.0'
            Should -Invoke Get-QuietWorkspaceProjects -ModuleName ReleaseTags -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq 'root' }
        }

        It 'accepts <Version> for a declared minimum of 0.2.0' -ForEach @(
            @{ Version = '0.2.0' }
            @{ Version = '0.2.0-preview1' }
            @{ Version = '0.10.0' }
        ) {
            $script:projects = @(New-ReleaseTagsProject $gitModule @(@{ ModuleName = $core; ModuleVersion = '0.2.0' }))
            { Assert-QuietReleaseDeclaredMinimum -WorkspaceRoot root -Release (New-ReleaseTagsRelease $core $Version) } | Should -Not -Throw
        }

        It 'skips a manifest without requirement, a bare name, another module and an entry without minimum, then reads the next entry' {
            $script:projects = @(
                [pscustomobject]@{ Name = 'None'; Directory = "$TestDrive/None"; ManifestPath = 'none.psd1'; Manifest = @{} }
                (New-ReleaseTagsProject 'Mixed' @($core, @{ ModuleName = 'Other'; ModuleVersion = '9.0.0' }, @{ ModuleName = $core; RequiredVersion = '9.0.0' }))
            )
            { Assert-QuietReleaseDeclaredMinimum -WorkspaceRoot root -Release (New-ReleaseTagsRelease $core '0.0.1') } | Should -Not -Throw
            $script:projects[1].Manifest.RequiredModules += @{ ModuleName = $core; ModuleVersion = '1.0.0' }
            { Assert-QuietReleaseDeclaredMinimum -WorkspaceRoot root -Release (New-ReleaseTagsRelease $core '0.0.1') } |
                Should -Throw -ExpectedMessage 'ReleaseVersionBelowDeclaredMinimum: Quietly 0.0.1; Mixed requires 1.0.0'
        }

        It 'checks every selected release' {
            $script:projects = @(New-ReleaseTagsProject 'Quietly.Git.Tests' @(@{ ModuleName = $gitModule; ModuleVersion = '0.1.0' }))
            { Assert-QuietReleaseDeclaredMinimum -WorkspaceRoot root -Release (New-ReleaseTagsRelease $core '0.0.1'), (New-ReleaseTagsRelease $gitModule '0.0.1') } |
                Should -Throw -ExpectedMessage 'ReleaseVersionBelowDeclaredMinimum: Quietly.Git 0.0.1; Quietly.Git.Tests requires 0.1.0'
        }
    }

    Context 'Get-QuietModuleReleaseSelection' {
        It 'accepts a version below a declared minimum with LowerMinimum only until it is committed' {
            $root = New-ReleaseTagsDependentWorkspace -CoreVersion 1.0.0
            (Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.0.0 -LowerMinimum).Version | Should -BeExactly '1.0.0'
            { Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.0.0 -LowerMinimum -NoCommit } |
                Should -Throw -ExpectedMessage 'ReleaseVersionBelowDeclaredMinimum: Quietly 1.0.0; QuietSession.MinimumVersion requires 1.2.3, Quietly.Git requires 1.2.3'
        }

        It 'refuses a version below a declared minimum' {
            $root = New-ReleaseTagsWorkspace
            $script:projects = @(New-ReleaseTagsProject $gitModule @(@{ ModuleName = $core; ModuleVersion = '1.2.3' }))
            { Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.2.2 } | Should -Throw -ExpectedMessage 'ReleaseVersionBelowDeclaredMinimum: Quietly 1.2.2; Quietly.Git requires 1.2.3'
            Should -Invoke Get-QuietWorkspaceProjects -ModuleName ReleaseTags -Times 1 -Exactly -ParameterFilter { $WorkspaceRoot -ceq $root }
        }

        It 'plans a stable release with literal manifest edits and without touching files' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            $before = [IO.File]::ReadAllText($targets[0].ManifestPath)
            $release = @(Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Module Core -Version 1.3.0)
            $release.Count | Should -Be 1
            $release[0].Tag | Should -BeExactly "$core/v1.3.0"
            $release[0].Preview | Should -BeNullOrEmpty
            $release[0].VersionChanged | Should -BeTrue
            $release[0].OriginalText | Should -BeExactly $before
            $release[0].UpdatedText | Should -BeExactly $before.Replace("'1.2.2'", "'1.3.0'")
            [IO.File]::ReadAllText($targets[0].ManifestPath) | Should -BeExactly $before
        }

        It 'computes preview counters independently for each package' {
            $root = New-ReleaseTagsWorkspace
            $known = @("$core/v1.3.0-preview2", ('0' * 40) + "`trefs/tags/$core/v1.3.0-preview5", "$gitModule/v1.2.9-preview8")
            $releases = @(Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Module All -Version 1.3.0 -NextPreview -KnownTags $known)
            $releases.Tag | Should -Be @("$core/v1.3.0-preview6", "$gitModule/v1.3.0-preview1")
            $releases.Preview | Should -Be @(6, 1)
            $releases[0].UpdatedText | Should -Match "Prerelease='preview6'"
        }

        It 'uses an explicit preview number, or the next one for an explicit null' {
            $root = New-ReleaseTagsWorkspace
            (Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.3.0 -Preview 7 -PreviewSpecified).Version | Should -BeExactly '1.3.0-preview7'
            (Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.3.0 -Preview $null -PreviewSpecified -KnownTags "$core/v1.3.0-preview1").Version |
                Should -BeExactly '1.3.0-preview2'
        }

        It 'accepts the first preview number' {
            $root = New-ReleaseTagsWorkspace
            (Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.3.0 -Preview 1 -PreviewSpecified).Version | Should -BeExactly '1.3.0-preview1'
        }

        It 'tells a known tag from one that differs by case only' {
            $root = New-ReleaseTagsWorkspace
            $known = @("$core/V1.3.0", ('0' * 40) + "`tRefs/Tags/$core/v1.3.0")
            (Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.3.0 -KnownTags $known).Tag | Should -BeExactly "$core/v1.3.0"
        }

        It 'tells the committed version from one that differs by case only' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.3.0-RC1
            (Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.3.0-rc1).VersionChanged | Should -BeTrue
            { Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.3.0-rc1 -NoCommit } | Should -Throw -ExpectedMessage 'ReleaseNoCommitRequiresCommittedVersions'
        }

        It 'rejects an out-of-range version before looking up its tag' {
            $root = New-ReleaseTagsWorkspace
            { Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.3.2147483648 -KnownTags "$core/v1.3.2147483648" } | Should -Throw -ExpectedMessage 'ReleaseVersionInvalid'
        }

        It 'accepts already committed versions with NoCommit' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.3.0-preview4
            $release = Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.3.0 -Preview 4 -PreviewSpecified -NoCommit
            $release.VersionChanged | Should -BeFalse
        }

        It 'rejects <Case>' -ForEach @(
            @{ Case = 'an invalid version'; Arguments = @{ Version = '1.3' }; Expected = 'ReleaseVersionInvalid' }
            @{ Case = 'an overflowing version'; Arguments = @{ Version = '1.3.2147483648' }; Expected = 'ReleaseVersionInvalid' }
            @{ Case = 'a preview request with a full version'; Arguments = @{ Version = '1.3.0-beta1'; NextPreview = $true }; Expected = 'ReleasePreviewVersionConflict' }
            @{ Case = 'an explicit preview with a full version'; Arguments = @{ Version = '1.3.0-beta1'; PreviewSpecified = $true; Preview = 2 }; Expected = 'ReleasePreviewVersionConflict' }
            @{ Case = 'a zero preview'; Arguments = @{ Version = '1.3.0'; PreviewSpecified = $true; Preview = 0 }; Expected = 'ReleasePreviewNumberInvalid' }
            @{ Case = 'an explicit and an automatic preview'; Arguments = @{ Version = '1.3.0'; NextPreview = $true; PreviewSpecified = $true; Preview = 3 }; Expected = 'ReleasePreviewSelectionConflict' }
            @{ Case = 'an existing tag'; Arguments = @{ Version = '1.3.0'; KnownTags = @(('0' * 40) + "`trefs/tags/Quietly/v1.3.0") }; Expected = 'ReleaseTagAlreadyExists: Quietly/v1.3.0' }
            @{ Case = 'NoCommit with an uncommitted version'; Arguments = @{ Version = '1.3.0'; NoCommit = $true }; Expected = 'ReleaseNoCommitRequiresCommittedVersions' }
        ) {
            $root = New-ReleaseTagsWorkspace
            { Get-QuietModuleReleaseSelection -WorkspaceRoot $root @Arguments } | Should -Throw -ExpectedMessage $Expected
        }

        It 'refuses a manifest that is not valid UTF-8' {
            $root = New-ReleaseTagsWorkspace
            [IO.File]::WriteAllBytes($targets[0].ManifestPath, [byte[]](0x40, 0x7B, 0xC3, 0x28, 0x7D))
            $failure = $null
            try { $null = Get-QuietModuleReleaseSelection -WorkspaceRoot $root -Version 1.3.0 } catch { $failure = $_ }
            $failure | Should -Not -BeNullOrEmpty
            $failure.Exception.GetBaseException() | Should -BeOfType ([Text.DecoderFallbackException])
        }
    }

    Context 'Invoke-QuietModuleRelease' {
        BeforeAll {
            $script:commit = {
                param($Root, $Message, $Paths)
                $script:commits.Add([pscustomobject]@{ Root = $Root; Message = $Message; Paths = @($Paths) })
                if ($script:world.Advance) { $script:world.Head = $script:commitB }
            }
            function Get-ReleaseTagsReceipt([string]$Root) {
                $files = @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($Root, 'artifacts', 'releases')) -Recurse -Filter release.json -ErrorAction SilentlyContinue)
                $files.Count | Should -Be 1
                $files[0].Directory.Name | Should -Match '\A[0-9a-f]{32}\z'
                $bytes = [IO.File]::ReadAllBytes($files[0].FullName)
                $bytes[0] | Should -Be ([byte][char]'{')
                $text = [Text.Encoding]::UTF8.GetString($bytes)
                $text | Should -Not -Match "`r"
                $text | Should -Match '\A\{\n  "Mode": '
                $text | Should -Match '\n\}\n\z'
                $text | ConvertFrom-Json
            }
        }
        BeforeEach {
            New-ReleaseTagsWorld
            $script:commits = [Collections.Generic.List[object]]::new()
            Mock Resolve-QuietGalleryReleaseTag -ModuleName ReleaseTags {
                $null = $Tag -cmatch '\A(.+)/v(.+)\z'
                [pscustomobject]@{ Module = $Matches[1]; Version = $Matches[2] }
            }
        }

        It 'commits changed manifests on the work branch without tagging or pushing' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2 -GitVersion 1.2.2
            $result = Invoke-QuietModuleRelease -WorkspaceRoot $root -Module Core, Git -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false
            $result.Mode | Should -BeExactly 'Commit'
            $result.Committed | Should -BeTrue
            $result.Revision | Should -BeExactly $commitB
            $result.Created.Count | Should -Be 0
            $commits.Count | Should -Be 1
            $commits[0].Message | Should -BeExactly "Release $core 1.2.3, $gitModule 1.2.3"
            $commits[0].Paths | Should -Be @("src/Core/$core.psd1", "src/Git/$gitModule.psd1")
            [IO.File]::ReadAllText($targets[0].ManifestPath) | Should -Match "ModuleVersion = '1.2.3'"
            [IO.File]::ReadAllBytes($targets[0].ManifestPath)[0] | Should -Be ([byte][char]'@')
            $world.Tags.Count | Should -Be 0
            @($world.Calls | Where-Object { $_ -match '\A(fetch|push)' }).Count | Should -Be 0
            (Get-ReleaseTagsReceipt $root).Committed | Should -BeTrue
            Should -Invoke Write-Warning -ModuleName ReleaseTags -Times 1 -Exactly -ParameterFilter { $Message -ceq 'Release versions committed on feature/release. Merge its pull request into develop, then rerun with -NoCommit on the updated develop to create and push the tags.' }
        }

        It 'lowers every minimum in the commit of the version' {
            $root = New-ReleaseTagsDependentWorkspace
            $result = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.0.0-preview -LowerMinimum -GitCommand $git -CommitCommand $commit -Confirm:$false
            $result.LoweredMinimums | Should -BeExactly @('QuietSession.MinimumVersion requires Quietly 1.0.0 (was 1.2.3)', 'Quietly.Git requires Quietly 1.0.0 (was 1.2.3)')
            $commits.Count | Should -Be 1
            $commits[0].Message | Should -BeExactly "Release $core 1.0.0-preview"
            $commits[0].Paths | Should -BeExactly @("src/Core/$core.psd1", 'src/Core/engine/QuietSession.cs', "src/Git/$gitModule.psd1")
            [IO.File]::ReadAllText($enginePath) | Should -BeExactly "    public const string MinimumVersion = `"1.0.0`"; // 1.2.3`n"
            [IO.File]::ReadAllText($targets[1].ManifestPath) | Should -BeExactly "@{`n    ModuleVersion = '1.2.3' # own`n    RequiredModules = @(@{ ModuleName = '$core'; ModuleVersion = '1.0.0' })`n}`n"
            (Import-PowerShellDataFile -LiteralPath $targets[0].ManifestPath).PrivateData.PSData.Prerelease | Should -BeExactly 'preview'
            (Get-ReleaseTagsReceipt $root).LoweredMinimums | Should -BeExactly $result.LoweredMinimums
        }

        It 'writes a manifest once when its version and its minimum both change' {
            $root = New-ReleaseTagsDependentWorkspace
            $null = Invoke-QuietModuleRelease -WorkspaceRoot $root -Module Core, Git -Version 1.0.0 -LowerMinimum -GitCommand $git -CommitCommand $commit -Confirm:$false
            $commits[0].Paths | Should -BeExactly @("src/Core/$core.psd1", "src/Git/$gitModule.psd1", 'src/Core/engine/QuietSession.cs')
            [IO.File]::ReadAllText($targets[1].ManifestPath) | Should -BeExactly "@{`n    ModuleVersion = '1.0.0' # own`n    RequiredModules = @(@{ ModuleName = '$core'; ModuleVersion = '1.0.0' })`n}`n"
        }

        It 'commits the minimums alone when the version is already committed' {
            $root = New-ReleaseTagsDependentWorkspace -CoreVersion 1.0.0
            $result = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.0.0 -LowerMinimum -GitCommand $git -CommitCommand $commit -Confirm:$false
            $result.Mode | Should -BeExactly 'Commit'
            $commits[0].Paths | Should -BeExactly @('src/Core/engine/QuietSession.cs', "src/Git/$gitModule.psd1")
        }

        It 'tags as usual with LowerMinimum when no minimum is above the version' {
            $root = New-ReleaseTagsDependentWorkspace
            $result = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -LowerMinimum -NoPush -GitCommand $git -CommitCommand $commit -Confirm:$false
            $result.Mode | Should -BeExactly 'Tag'
            $result.LoweredMinimums.Count | Should -Be 0
            $commits.Count | Should -Be 0
        }

        It 'names the lowered minimums in the preview and writes nothing' {
            $root = New-ReleaseTagsDependentWorkspace
            $before = [IO.File]::ReadAllText($enginePath)
            $text = Get-ReleaseTagsHostText { Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.0.0 -LowerMinimum -GitCommand $git -CommitCommand $commit -WhatIf }
            $text | Should -Match ([regex]::Escape('on feature/release; QuietSession.MinimumVersion requires Quietly 1.0.0 (was 1.2.3), Quietly.Git requires Quietly 1.0.0 (was 1.2.3); tags follow the merge into develop'))
            [IO.File]::ReadAllText($enginePath) | Should -BeExactly $before
            $commits.Count | Should -Be 0
        }

        It 'uses an explicit commit message' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            $null = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -Message 'Ship Core' -GitCommand $git -CommitCommand $commit -Confirm:$false
            $commits[0].Message | Should -BeExactly 'Ship Core'
            $commits[0].Paths | Should -Be @("src/Core/$core.psd1")
        }

        It 'refuses to commit on <Branch>' -ForEach @(
            @{ Branch = 'develop' }
            @{ Branch = 'HEAD' }
        ) {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            $world.Branch = $Branch
            { Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } |
                Should -Throw -ExpectedMessage 'ReleaseCommitRequiresWorkBranch: create a fix/*, feature/* or release/* branch (Invoke-QuietRelease.ps1 creates one); develop only receives pull requests.'
            $commits.Count | Should -Be 0
            Test-Path -LiteralPath ([IO.Path]::Combine($root, 'artifacts')) | Should -BeFalse
        }

        It 'commits on the work branch <Branch>, another name than the refused one' -ForEach @(
            @{ Branch = 'Develop' }
            @{ Branch = 'head' }
        ) {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            $world.Branch = $Branch
            $result = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false
            $result.Committed | Should -BeTrue
            $commits.Count | Should -Be 1
        }

        It 'takes a revision that differs by case only for an advanced HEAD' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            $upper = { $script:world.Head = $script:commitA.ToUpperInvariant() }
            $result = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $upper -Confirm:$false
            $result.Revision | Should -BeExactly $commitA.ToUpperInvariant()
        }

        It 'refuses to overwrite a manifest whose text changed by case only after planning' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            Mock Get-QuietModuleReleaseSelection -ModuleName ReleaseTags {
                [pscustomobject]@{ Module = $script:core; Component = 'Core'; Version = '1.2.3'; Preview = $null; Tag = "$($script:core)/v1.2.3"
                    ManifestPath = $script:targets[0].ManifestPath; OriginalText = [IO.File]::ReadAllText($script:targets[0].ManifestPath).ToUpperInvariant(); UpdatedText = 'replacement'; VersionChanged = $true }
            }
            { Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } |
                Should -Throw -ExpectedMessage 'ReleaseManifestChangedDuringPlanning'
            [IO.File]::ReadAllText($targets[0].ManifestPath) | Should -Not -BeExactly 'replacement'
        }

        It 'rejects a dirty checkout before reading remote tags' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            $world.Dirty = $true
            { Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } |
                Should -Throw -ExpectedMessage 'ReleaseRequiresCleanCheckout'
            @($world.Calls | Where-Object { $_ -like 'ls-remote*' }).Count | Should -Be 0
        }

        It 'previews a dirty checkout locally without remote access or writes' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            $world.Dirty = $true
            $before = [IO.File]::ReadAllText($targets[0].ManifestPath)
            $result = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -WhatIf
            $result.Mode | Should -BeExactly 'Commit'
            $result.RemoteChecked | Should -BeFalse
            $result.Committed | Should -Be $false
            $result.Receipt | Should -BeNullOrEmpty
            @($world.Calls | Where-Object { $_ -like 'ls-remote*' }).Count | Should -Be 0
            [IO.File]::ReadAllText($targets[0].ManifestPath) | Should -BeExactly $before
            Test-Path -LiteralPath ([IO.Path]::Combine($root, 'artifacts')) | Should -BeFalse
            $commits.Count | Should -Be 0
        }

        It 'describes the <Mode> action in the preview' -ForEach @(
            @{ Mode = 'commit'; CoreVersion = '1.2.2'; Switches = @{} ; Action = 'Commit version edits for Quietly/v1.2.3, Quietly.Git/v1.2.3 on feature/release; tags follow the merge into develop' }
            @{ Mode = 'tag and push'; CoreVersion = '1.2.3'; Switches = @{}; Action = 'Tag Quietly/v1.2.3, Quietly.Git/v1.2.3; push=True' }
            @{ Mode = 'local tag'; CoreVersion = '1.2.3'; Switches = @{ NoPush = $true }; Action = 'Tag Quietly/v1.2.3, Quietly.Git/v1.2.3; push=False' }
        ) {
            $root = New-ReleaseTagsWorkspace -CoreVersion $CoreVersion -GitVersion $CoreVersion
            $switches = $Switches
            $text = Get-ReleaseTagsHostText { Invoke-QuietModuleRelease -WorkspaceRoot $root -Module All -Version 1.2.3 -GitCommand $git -CommitCommand $commit @switches -WhatIf }
            $text | Should -BeLike ('*What if: Performing the operation "' + $Action + '" on target "' + $root + ' @ ' + $commitA + '".*')
        }

        It 'rejects a version already tagged locally' {
            $root = New-ReleaseTagsWorkspace
            Add-ReleaseTagsTag "$core/v1.2.3" $commitA
            { Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } |
                Should -Throw -ExpectedMessage "ReleaseTagAlreadyExists: $core/v1.2.3"
        }

        It 'fails and keeps a receipt when the commit does not advance HEAD' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            $world.Advance = $false
            $failure = $null
            try { $null = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } catch { $failure = $_ }
            $failure.Exception.Message | Should -BeExactly 'ReleaseCommitDidNotAdvanceHead'
            $failure.Exception.Data['ReleaseReceipt'] | Should -Not -BeNullOrEmpty
            (Get-ReleaseTagsReceipt $root).Committed | Should -BeTrue
        }

        It 'refuses to overwrite a manifest changed after planning' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            Mock Get-QuietModuleReleaseSelection -ModuleName ReleaseTags {
                [pscustomobject]@{ Module = $script:core; Component = 'Core'; Version = '1.2.3'; Preview = $null; Tag = "$($script:core)/v1.2.3"
                    ManifestPath = $script:targets[0].ManifestPath; OriginalText = 'stale'; UpdatedText = 'replacement'; VersionChanged = $true }
            }
            { Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } |
                Should -Throw -ExpectedMessage 'ReleaseManifestChangedDuringPlanning'
            [IO.File]::ReadAllText($targets[0].ManifestPath) | Should -Not -BeExactly 'replacement'
            $commits.Count | Should -Be 0
        }

        It 'refuses to rewrite a manifest that became invalid UTF-8 after planning' {
            $root = New-ReleaseTagsWorkspace -CoreVersion 1.2.2
            Mock Get-QuietModuleReleaseSelection -ModuleName ReleaseTags {
                [pscustomobject]@{ Module = $script:core; Component = 'Core'; Version = '1.2.3'; Preview = $null; Tag = "$($script:core)/v1.2.3"
                    ManifestPath = $script:targets[0].ManifestPath; OriginalText = 'stale'; UpdatedText = 'replacement'; VersionChanged = $true }
            }
            [IO.File]::WriteAllBytes($targets[0].ManifestPath, [byte[]](0x40, 0x7B, 0xC3, 0x28, 0x7D))
            $failure = $null
            try { $null = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } catch { $failure = $_ }
            $failure.Exception.GetBaseException() | Should -BeOfType ([Text.DecoderFallbackException])
        }

        It 'stops before pushing when a created tag points elsewhere' {
            $root = New-ReleaseTagsWorkspace
            $world.TagCommit = $commitB
            { Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } |
                Should -Throw -ExpectedMessage "ReleaseTagBatchMismatch: $core/v1.2.3"
            $world.Remote.Count | Should -Be 0
            $receipt = Get-ReleaseTagsReceipt $root
            $receipt.Created | Should -Be @("$core/v1.2.3")
            $receipt.TagPushState | Should -BeExactly 'NotRequested'
        }

        It 'tags committed versions as one batch and pushes them atomically' {
            $root = New-ReleaseTagsWorkspace
            $world.Branch = 'develop'
            $result = Invoke-QuietModuleRelease -WorkspaceRoot $root -Module All -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false
            $tags = @("$core/v1.2.3", "$gitModule/v1.2.3")
            $result.Mode | Should -BeExactly 'Tag'
            $result.Created | Should -Be $tags
            $result.DeliveryChecked | Should -BeTrue
            $result.TagPushState | Should -BeExactly 'Confirmed'
            $world.Remote | Should -Be $tags
            $commits.Count | Should -Be 0
            Assert-QuietReleaseTagSet -Tag $tags -GitCommand $git | Should -BeExactly $commitA
            $world.Tags[$tags[0]].Contents | Should -BeLike "$core 1.2.3 release*Quietly-Release-Batch: *"
            $null = $world.Tags[$tags[0]].Contents -cmatch '(?m)^Quietly-Release-Batch: (.+)$'
            ($Matches[1] | ConvertFrom-Json).SchemaVersion | Should -Be 1
            $receipt = Get-ReleaseTagsReceipt $root
            $receipt.Pushed | Should -BeTrue
            $receipt.Releases.Tag | Should -Be $tags
        }

        It 'creates local tags only with NoPush while still rejecting remote collisions' {
            $root = New-ReleaseTagsWorkspace
            $result = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -NoCommit -NoPush -GitCommand $git -CommitCommand $commit -Confirm:$false
            $result.Created | Should -Be @("$core/v1.2.3")
            $result.DeliveryChecked | Should -BeFalse
            $result.TagPushState | Should -BeExactly 'NotRequested'
            @($world.Calls | Where-Object { $_ -match '\A(fetch|push)' }).Count | Should -Be 0
            @($world.Calls | Where-Object { $_ -like 'ls-remote*' }).Count | Should -Be 1

            New-ReleaseTagsWorld
            $world.Remote.Add("$core/v1.2.3")
            { Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -NoCommit -NoPush -GitCommand $git -CommitCommand $commit -Confirm:$false } |
                Should -Throw -ExpectedMessage "ReleaseTagAlreadyExists: $core/v1.2.3"
        }

        It 'creates no tag when the revision is not on the delivery branch' {
            $root = New-ReleaseTagsWorkspace
            $world.Contained = $false
            { Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } |
                Should -Throw -ExpectedMessage 'ReleaseRevisionNotOnDeliveryBranch*'
            $world.Tags.Count | Should -Be 0
            (Get-ReleaseTagsReceipt $root).TagPushState | Should -BeExactly 'NotRequested'
        }

        It 'creates no tag when the checkout changes before tagging' {
            $root = New-ReleaseTagsWorkspace
            $world.DirtyAfter = 1
            { Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } |
                Should -Throw -ExpectedMessage 'ReleaseCheckoutChangedBeforeTagging'
            $world.Tags.Count | Should -Be 0
        }

        It 'records an unknown push outcome and keeps the local tags' {
            $root = New-ReleaseTagsWorkspace
            $world.PushFails = $true
            $failure = $null
            try { $null = Invoke-QuietModuleRelease -WorkspaceRoot $root -Version 1.2.3 -GitCommand $git -CommitCommand $commit -Confirm:$false } catch { $failure = $_ }
            $failure.Exception.Message | Should -BeExactly 'remote rejected the push'
            $receipt = Get-ReleaseTagsReceipt $root
            $receipt.TagPushState | Should -BeExactly 'Unknown'
            $receipt.Pushed | Should -BeFalse
            $world.Tags.ContainsKey("$core/v1.2.3") | Should -BeTrue
            $failure.Exception.Data['ReleaseReceipt'] | Should -BeLike '*release.json'
            Should -Invoke Write-Warning -ModuleName ReleaseTags -Times 1 -Exactly -ParameterFilter { $Message -ceq ('Release stopped; retained local changes/tags and receipt: ' + $failure.Exception.Data['ReleaseReceipt']) }
        }
    }
}
