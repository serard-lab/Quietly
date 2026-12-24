#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $null = Import-QuietTestLibrary -Name 'ClaudeConfiguration'

    function Get-Bytes([string]$Text) { , [Text.UTF8Encoding]::new($false).GetBytes($Text) }
    function Read-Configuration([string]$Text) { ConvertFrom-QuietClaudeConfiguration -Bytes (Get-Bytes $Text) -Name 'x.json' }
    function New-ConfigurationFile([string]$Text) {
        $directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($directory)
        $path = [IO.Path]::Combine($directory, '.claude.json')
        [IO.File]::WriteAllText($path, $Text, [Text.UTF8Encoding]::new($false))
        $path
    }
    function Get-FileNames([string]$Path) {
        $names = [string[]]@([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($Path)) | ForEach-Object { [IO.Path]::GetFileName($_) })
        [Array]::Sort($names, [StringComparer]::Ordinal)
        $names
    }
    # Host output of -WhatIf cannot be redirected; a transcript records it.
    function Get-Transcript([scriptblock]$Action) {
        $transcript = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $transcript
        try { $null = & $Action } finally { $null = Stop-Transcript }
        ([IO.File]::ReadAllText($transcript)) -replace '\s+', ' '
    }
    $script:duplicated = "{`n  `"a`": `"\u2811 \ud83d`",`n  `"projects`": {`n    `"c:/one`": {`"t`": [1, {}]},`n    `"C:/one`": {`n      `"t`": [1,{}]`n    },`n    `"/two`": {}`n  },`n  `"z`": 1.0`n}"
    $script:cleaned = "{`n  `"a`": `"\u2811 \ud83d`",`n  `"projects`": {`n    `"c:/one`": {`"t`": [1, {}]},`n    `"/two`": {}`n  },`n  `"z`": 1.0`n}"
}

Describe 'ConvertFrom-QuietClaudeConfiguration' {
    It 'locates every project entry and joins the tokens of its value' {
        $text = '{"x":{"projects":{"no":1}},"projects" : { "c:/a" : {"k":[1, "}],"]} , "C:\\b":null,"\u0063":"v" },"y":[]}'
        $result = Read-Configuration $text
        $result.Text | Should -BeExactly $text
        $result.Projects.Count | Should -Be 3
        $result.Projects.Name | Should -BeExactly @('c:/a', 'C:\b', 'c')
        $result.Projects[0].Content | Should -BeExactly (@('{', '"k"', ':', '[', '1', ',', '"}],"', ']', '}') -join "`n")
        $result.Projects[1].Content | Should -BeExactly 'null'
        @($result.Projects | ForEach-Object { $text.Substring($_.Start, $_.End - $_.Start) }) | Should -BeExactly @('"c:/a" : {"k":[1, "}],"]}', '"C:\\b":null', '"\u0063":"v"')
    }

    It 'finds no project in <Text>' -ForEach @(@{ Text = '{}' }, @{ Text = '{"projects":{}}' }, @{ Text = '{"Projects":{"a":1}}' }, @{ Text = '{"a":{"projects":{"b":1}}}' }) {
        (Read-Configuration $Text).Projects.Count | Should -Be 0
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'an empty file'; Text = '' }
        @{ Case = 'an array'; Text = '[]' }
        @{ Case = 'a literal'; Text = 'null' }
        @{ Case = 'a truncated file'; Text = '{"projects":{' }
        @{ Case = 'text after the object'; Text = '{}{}' }
        @{ Case = 'a comment'; Text = '{/**/}' }
        @{ Case = 'a trailing comma'; Text = '{"a":1,}' }
        @{ Case = 'projects that are an array'; Text = '{"projects":[]}' }
        @{ Case = 'projects that are null'; Text = '{"projects":null}' }
        @{ Case = 'a repeated member'; Text = '{"projects":{"a":1,"a":1}}' }
        @{ Case = 'a member repeated under an escape'; Text = '{"projects":{"a":1,"\u0061":1}}' }
        @{ Case = 'half a surrogate pair in a name'; Text = '{"projects":{"a\ud83d":1}}' }
        @{ Case = 'a byte order mark'; Text = [string][char]0xFEFF + '{}' }
    ) {
        { Read-Configuration $Text } | Should -Throw -ExpectedMessage 'ClaudeConfigurationInvalid: x.json'
    }

    It 'rejects bytes that are not UTF-8' {
        { ConvertFrom-QuietClaudeConfiguration -Bytes ([byte[]]@(0x7B, 0x22, 0xFF, 0x22, 0x3A, 0x31, 0x7D)) -Name 'x.json' } | Should -Throw -ExpectedMessage 'ClaudeConfigurationInvalid: x.json'
    }

    It 'either reads arbitrary text or rejects it with its typed error' {
        $null = Invoke-QuietProperty -Name 'claude-configuration-fuzz' -Seed (Get-QuietTestSeed) -Count 300 -Generator { param($random)
            $parts = '{', '}', '[', ']', ':', ',', '"projects"', '"c:/a"', '"C:/a"', '"\ud83d"', '"', '\', '1', 'null', ' ', "`n"
            $body = -join @(for ($index = $random.Next(0, 12); $index -gt 0; $index--) { Get-QuietRandomItem -Random $random -Items $parts })
            if ($random.Next(0, 2)) { '{"projects":{' + $body + '}}' } else { $body }
        } -Property { param($text)
            try { $null = Read-Configuration $text; $true }
            catch { $_.Exception.Message -ceq 'ClaudeConfigurationInvalid: x.json' }
        }
    }
}

Describe 'Get-QuietClaudeDuplicateProject' {
    It 'pairs paths that differ by the case of the drive letter only' {
        $projects = (Read-Configuration '{"projects":{"C:/a":{"t": 1},"c:/a":{"t":1},"c:\\b":1,"C:\\b":2,"C:/c":"x","c:/c":"X"}}').Projects
        $pairs = @(Get-QuietClaudeDuplicateProject -Project $projects)
        $pairs.Lower | Should -BeExactly @('c:/a', 'c:\b', 'c:/c')
        $pairs.Upper | Should -BeExactly @('C:/a', 'C:\b', 'C:/c')
        $pairs.Identical | Should -Be @($true, $false, $false)
    }

    It 'finds no pair in <Case>' -ForEach @(
        @{ Case = 'no project'; Names = @() }
        @{ Case = 'lower-case drives alone'; Names = @('c:/a', 'd:/a') }
        @{ Case = 'an upper-case drive alone'; Names = @('C:/a', 'c:/b') }
        @{ Case = 'folders in another case'; Names = @('C:/a', 'c:/A') }
        @{ Case = 'separators that differ'; Names = @('C:/a', 'c:\a') }
        @{ Case = 'names without a drive'; Names = @('C', 'c', 'C:a', 'c:a', '/A:/x', '/a:/x', 'CC:/x', 'cC:/x') }
    ) {
        $projects = [object[]]@($Names | ForEach-Object { [pscustomobject]@{ Name = $_; Content = '1' } })
        @(Get-QuietClaudeDuplicateProject -Project $projects).Count | Should -Be 0
    }
}

Describe 'Get-QuietClaudeTextWithoutProject' {
    It 'leaves out <Remove>' -ForEach @(
        @{ Remove = @('a'); Expected = "{`"projects`":{`n `"b`":2 ,`n `"A`" : 3`n}, `"z`":0}" }
        @{ Remove = @('b'); Expected = "{`"projects`":{`n `"a`":1 ,`n `"A`" : 3`n}, `"z`":0}" }
        @{ Remove = @('A'); Expected = "{`"projects`":{`n `"a`":1, `"b`":2`n}, `"z`":0}" }
        @{ Remove = @('a', 'b'); Expected = "{`"projects`":{`n `"A`" : 3`n}, `"z`":0}" }
        @{ Remove = @('b', 'A'); Expected = "{`"projects`":{`n `"a`":1`n}, `"z`":0}" }
        @{ Remove = @('a', 'b', 'A'); Expected = "{`"projects`":{`n `n}, `"z`":0}" }
        @{ Remove = @('other'); Expected = "{`"projects`":{`n `"a`":1, `"b`":2 ,`n `"A`" : 3`n}, `"z`":0}" }
    ) {
        $configuration = Read-Configuration "{`"projects`":{`n `"a`":1, `"b`":2 ,`n `"A`" : 3`n}, `"z`":0}"
        Get-QuietClaudeTextWithoutProject -Configuration $configuration -Name $Remove | Should -BeExactly $Expected
    }

    It 'keeps the other entries, their order and the text around them' {
        $null = Invoke-QuietProperty -Name 'claude-remove-project' -Seed (Get-QuietTestSeed) -Count 150 -Generator { param($random)
            $space = { ' ' * $random.Next(0, 2) + "`n" * $random.Next(0, 2) }
            $values = '1', '"\ud83d"', '"},{"', '{ "k" : [ ] }', '[1,{"x":"\""}]', 'null'
            $names = @(0..$random.Next(0, 6) | ForEach-Object { 'p' + $_ })
            $members = $names | ForEach-Object { (& $space) + '"' + $_ + '"' + (& $space) + ':' + (& $space) + $values[$random.Next(0, $values.Count)] + (& $space) }
            [pscustomobject]@{
                Before = '{"a":"\u2811",' + (& $space) + '"projects":{'; Members = $members -join ','; After = '}' + (& $space) + ',"z":1.0}' + (& $space)
                Names = $names; Remove = [string[]]@($names | Where-Object { $random.Next(0, 2) }) + 'absent'
            }
        } -Property { param($case)
            $before = Read-Configuration ($case.Before + $case.Members + $case.After)
            $text = Get-QuietClaudeTextWithoutProject -Configuration $before -Name $case.Remove
            if (!$text.StartsWith($case.Before, [StringComparison]::Ordinal) -or !$text.EndsWith($case.After, [StringComparison]::Ordinal)) { return $false }
            $describe = { param($projects) @($projects | ForEach-Object { $_.Name + '=' + $_.Content }) -join '|' }
            (& $describe (Read-Configuration $text).Projects) -ceq (& $describe @($before.Projects | Where-Object { $case.Remove -cnotcontains $_.Name }))
        }
    }
}

Describe 'Get-QuietClaudeBackup' {
    It 'returns the newest backup of this file and ignores every other name' {
        $path = New-ConfigurationFile '{}'
        foreach ($suffix in '.20260102T030405006Z.bak', '.20260102T030405007Z.bak', '.20251231T235959999Z.bak',
            '.20270102T030405006Z.undone', '.20270102T030405Z.bak', '.20270102T030405006Z.BAK', '.20270102T030405006Z.bak.txt', '.20270102t030405006Z.bak', '.bak') {
            [IO.File]::WriteAllText($path + $suffix, '')
        }
        foreach ($name in 'x.claude.json.20280102T030405006Z.bak', '_claude.json.20280102T030405006Z.bak') { [IO.File]::WriteAllText([IO.Path]::Combine([IO.Path]::GetDirectoryName($path), $name), '') }
        Get-QuietClaudeBackup -Path $path | Should -BeExactly ($path + '.20260102T030405007Z.bak')
    }

    It 'returns nothing without a backup or without the folder' {
        Get-QuietClaudeBackup -Path (New-ConfigurationFile '{}') | Should -BeNullOrEmpty
        Get-QuietClaudeBackup -Path ([IO.Path]::Combine($TestDrive, 'missing', '.claude.json')) | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-QuietScriptRemoveDuplicateClaudeProject' {
    BeforeEach { Mock -ModuleName ClaudeConfiguration Get-Process {} }

    It 'removes the duplicate after a backup and changes no other byte' {
        $path = New-ConfigurationFile $duplicated
        $result = Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path
        $result.Path | Should -BeExactly $path
        $result.Outcome | Should -BeExactly 'Updated'
        $result.Removed | Should -BeExactly @('C:/one')
        $result.Source | Should -BeNullOrEmpty
        $result.Saved | Should -MatchExactly ('\A' + [regex]::Escape($path) + '\.[0-9]{8}T[0-9]{9}Z\.bak\z')
        [IO.File]::ReadAllBytes($path) | Should -Be (Get-Bytes $cleaned)
        [IO.File]::ReadAllBytes($result.Saved) | Should -Be (Get-Bytes $duplicated)
        Get-FileNames $path | Should -BeExactly @('.claude.json', [IO.Path]::GetFileName($result.Saved))
        Should -Invoke -ModuleName ClaudeConfiguration Get-Process -Times 1 -Exactly -ParameterFilter { $Name -ceq 'claude' }
    }

    It 'names the backup after the current UTC time' {
        $before = [DateTime]::UtcNow
        $saved = (Invoke-QuietScriptRemoveDuplicateClaudeProject -Path (New-ConfigurationFile $duplicated)).Saved
        $stamp = [DateTime]::ParseExact(($saved -split '\.')[-2], 'yyyyMMdd\THHmmssfff\Z', [Globalization.CultureInfo]::InvariantCulture)
        $stamp | Should -BeGreaterOrEqual $before.AddMilliseconds(-1)
        $stamp | Should -BeLessOrEqual ([DateTime]::UtcNow)
    }

    It 'keeps the upper-case entry with -Keep Upper' {
        $path = New-ConfigurationFile '{"projects":{"c:/a":1,"C:/a":1,"D:/b":2,"d:/b":2}}'
        (Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path -Keep Upper).Removed | Should -BeExactly @('c:/a', 'd:/b')
        [IO.File]::ReadAllText($path) | Should -BeExactly '{"projects":{"C:/a":1,"D:/b":2}}'
    }

    It 'keeps both entries of a pair that differs, with a warning, and still removes the others' {
        $path = New-ConfigurationFile '{"projects":{"c:/a":1,"C:/a":2,"c:/b":1,"C:/b":1}}'
        $result = Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path -WarningVariable warnings -WarningAction SilentlyContinue
        $result.Removed | Should -BeExactly @('C:/b')
        [string[]]@($warnings) | Should -BeExactly @('Both entries kept, their contents differ: c:/a')
        [IO.File]::ReadAllText($path) | Should -BeExactly '{"projects":{"c:/a":1,"C:/a":2,"c:/b":1}}'
    }

    It 'writes nothing without a duplicate, even while Claude runs' {
        Mock -ModuleName ClaudeConfiguration Get-Process { [pscustomobject]@{ Id = 1 } }
        $path = New-ConfigurationFile $cleaned
        $result = Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path
        $result.Path | Should -BeExactly $path
        $result.Outcome | Should -BeExactly 'Unchanged'
        $result.Removed.Count | Should -Be 0
        $result.Source | Should -BeNullOrEmpty
        $result.Saved | Should -BeNullOrEmpty
        Get-FileNames $path | Should -BeExactly @('.claude.json')
    }

    It 'refuses to write while Claude runs' {
        Mock -ModuleName ClaudeConfiguration Get-Process { [pscustomobject]@{ Id = 1 }; [pscustomobject]@{ Id = 2 } }
        $path = New-ConfigurationFile $duplicated
        { Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path } | Should -Throw -ExpectedMessage 'ClaudeStillRunning: 2 claude process(es); close every Claude session and the editors that host one'
        [IO.File]::ReadAllText($path) | Should -BeExactly $duplicated
        Get-FileNames $path | Should -BeExactly @('.claude.json')
    }

    It 'previews while Claude runs, with a warning, and writes nothing' {
        Mock -ModuleName ClaudeConfiguration Get-Process { [pscustomobject]@{ Id = 1 } }
        $path = New-ConfigurationFile '{"projects":{"c:/a":1,"C:/a":1,"c:/b":1,"C:/b":1}}'
        $state = @{}
        $text = Get-Transcript { $state.Result = Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path -WhatIf -WarningVariable warnings; $state.Warnings = [string[]]@($warnings) }
        $state.Result | Should -BeNullOrEmpty
        $state.Warnings | Should -BeExactly @('ClaudeStillRunning: 1 claude process(es); close every Claude session and the editors that host one')
        $text | Should -MatchExactly 'Remove C:/a, C:/b after a backup to .*Z\.bak'
        Get-FileNames $path | Should -BeExactly @('.claude.json')
    }

    It 'leaves alone a file that changes during the run, and drops its backup' {
        $path = New-ConfigurationFile $duplicated
        $script:changedPath = $path
        Mock -ModuleName ClaudeConfiguration Get-Process { [IO.File]::WriteAllText($changedPath, '{"new":1}') }
        { Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path } | Should -Throw -ExpectedMessage "ClaudeConfigurationChanged: $path"
        [IO.File]::ReadAllText($path) | Should -BeExactly '{"new":1}'
        Get-FileNames $path | Should -BeExactly @('.claude.json')
    }

    It 'leaves the file alone when the new one cannot be written beside it' {
        $path = New-ConfigurationFile $duplicated
        [void][IO.Directory]::CreateDirectory($path + '.quiet-new')
        { Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path } | Should -Throw
        [IO.File]::ReadAllText($path) | Should -BeExactly $duplicated
    }

    It 'fails without the file' {
        $path = [IO.Path]::Combine($TestDrive, 'absent.json')
        { Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path } | Should -Throw -ExpectedMessage "ClaudeConfigurationMissing: $path"
    }

    It 'names an invalid file and leaves it alone' {
        $path = New-ConfigurationFile '{"projects":'
        { Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path } | Should -Throw -ExpectedMessage "ClaudeConfigurationInvalid: $path"
        Get-FileNames $path | Should -BeExactly @('.claude.json')
    }

    It 'resolves a relative path against the current location' {
        $path = New-ConfigurationFile $duplicated
        Push-Location -LiteralPath ([IO.Path]::GetDirectoryName($path))
        try { $result = Invoke-QuietScriptRemoveDuplicateClaudeProject -Path '.claude.json' } finally { Pop-Location }
        [IO.File]::ReadAllText($path) | Should -BeExactly $cleaned
        [IO.Path]::GetFileName($result.Saved) | Should -BeIn (Get-FileNames $path)
    }

    It 'defaults to .claude.json in the user profile' {
        $ast = (Get-Command Invoke-QuietScriptRemoveDuplicateClaudeProject).ScriptBlock.Ast.Body.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -ceq 'Path' }
        & ([scriptblock]::Create($ast.DefaultValue.Extent.Text)) | Should -BeExactly ([IO.Path]::Combine([Environment]::GetFolderPath('UserProfile'), '.claude.json'))
    }

    It 'rejects a value of -Keep in another case, and -Keep with -Undo' {
        $path = New-ConfigurationFile $duplicated
        { Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path -Keep 'upper' } | Should -Throw -ErrorId 'ParameterArgumentValidationError,*'
        { Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path -Keep Upper -Undo } | Should -Throw -ErrorId 'AmbiguousParameterSet,*'
    }
}

Describe 'Undo' {
    BeforeEach { Mock -ModuleName ClaudeConfiguration Get-Process {} }

    It 'puts the original back byte for byte and keeps the replaced file' {
        $path = New-ConfigurationFile $duplicated
        $backup = (Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path).Saved
        $result = Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path -Undo
        $result.Path | Should -BeExactly $path
        $result.Outcome | Should -BeExactly 'Restored'
        $result.Removed.Count | Should -Be 0
        $result.Source | Should -BeExactly $backup
        $result.Saved | Should -MatchExactly ('\A' + [regex]::Escape($path) + '\.[0-9]{8}T[0-9]{9}Z\.undone\z')
        [IO.File]::ReadAllBytes($path) | Should -Be (Get-Bytes $duplicated)
        [IO.File]::ReadAllBytes($result.Saved) | Should -Be (Get-Bytes $cleaned)
        Get-FileNames $path | Should -BeExactly @('.claude.json', [IO.Path]::GetFileName($result.Saved))
    }

    It 'goes back one backup at a time, then fails' {
        $path = New-ConfigurationFile '{"n":3}'
        [IO.File]::WriteAllText($path + '.20260101T000000000Z.bak', '{"n":1}')
        [IO.File]::WriteAllText($path + '.20260102T000000000Z.bak', '{"n":2}')
        $null = Restore-QuietClaudeConfiguration -Path $path
        [IO.File]::ReadAllText($path) | Should -BeExactly '{"n":2}'
        Start-Sleep -Milliseconds 5
        $null = Restore-QuietClaudeConfiguration -Path $path
        [IO.File]::ReadAllText($path) | Should -BeExactly '{"n":1}'
        { Restore-QuietClaudeConfiguration -Path $path } | Should -Throw -ExpectedMessage "ClaudeBackupMissing: $path"
        [IO.File]::ReadAllText($path) | Should -BeExactly '{"n":1}'
    }

    It 'restores a missing file and saves nothing' {
        $path = New-ConfigurationFile '{}'
        [IO.File]::Move($path, $path + '.20260101T000000000Z.bak')
        $result = Restore-QuietClaudeConfiguration -Path $path
        $result.Saved | Should -BeNullOrEmpty
        Get-FileNames $path | Should -BeExactly @('.claude.json')
    }

    It 'refuses a damaged backup' {
        $path = New-ConfigurationFile '{}'
        $backup = $path + '.20260101T000000000Z.bak'
        [IO.File]::WriteAllText($backup, '{')
        { Restore-QuietClaudeConfiguration -Path $path } | Should -Throw -ExpectedMessage "ClaudeConfigurationInvalid: $backup"
        [IO.File]::ReadAllText($path) | Should -BeExactly '{}'
    }

    It 'refuses to restore while Claude runs' {
        $path = New-ConfigurationFile '{}'
        [IO.File]::WriteAllText($path + '.20260101T000000000Z.bak', '{"n":1}')
        Mock -ModuleName ClaudeConfiguration Get-Process { [pscustomobject]@{ Id = 1 } }
        { Restore-QuietClaudeConfiguration -Path $path } | Should -Throw -ExpectedMessage 'ClaudeStillRunning: 1 claude*'
        [IO.File]::ReadAllText($path) | Should -BeExactly '{}'
    }

    It 'previews the restoration of <Case> and writes nothing' -ForEach @(@{ Case = 'an existing file'; Exists = $true }, @{ Case = 'a missing file'; Exists = $false }) {
        $path = New-ConfigurationFile '{}'
        [IO.File]::Copy($path, $path + '.20260101T000000000Z.bak')
        if (!$Exists) { [IO.File]::Delete($path) }
        $names = Get-FileNames $path
        $state = @{}
        $text = Get-Transcript { $state.Result = Invoke-QuietScriptRemoveDuplicateClaudeProject -Path $path -Undo -WhatIf }
        $state.Result | Should -BeNullOrEmpty
        $text | Should -MatchExactly 'Restore .*\.20260101T000000000Z\.bak'
        ($text -cmatch 'Z\.bak after a copy to .*Z\.undone') | Should -Be $Exists
        # Without a file to replace, the prompt mentions no copy at all.
        ($text -cmatch 'after a copy to') | Should -Be $Exists
        Get-FileNames $path | Should -BeExactly $names
    }
}
