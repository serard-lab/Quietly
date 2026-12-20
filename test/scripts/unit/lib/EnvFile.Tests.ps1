#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $envModule = Import-QuietTestLibrary -Name 'EnvFile'
    $script:newFile = {
        param([string]$Text,[switch]$Bytes)
        $path = [IO.Path]::Combine($TestDrive,'env-'+[guid]::NewGuid().ToString('N')+'.env')
        if ($Bytes) { [IO.File]::WriteAllBytes($path,$Text) } else { [IO.File]::WriteAllText($path,$Text,[Text.UTF8Encoding]::new($false)) }
        $path
    }
}

Describe 'EnvFile exports' {
    It 'exports its four dotenv commands and keeps its adapters private' {
        @($envModule.ExportedFunctions.Keys | Sort-Object) | Should -BeExactly @('ConvertFrom-QuietEnvLiteral', 'Get-QuietEnvValue', 'Read-QuietEnvText', 'Set-QuietEnvValue')
    }
}

Describe 'Publish-QuietEnvFile' {
    BeforeAll {
        # Both adapters are doubles: the mover fails its first $script:failures calls with $script:failure, the wait
        # records the delay it was asked for. The library sees the named platform, so the policy is judged on every host.
        $script:publish = {
            param([string]$Platform = 'Windows')
            $script:moves = [Collections.Generic.List[string]]::new()
            $script:delays = [Collections.Generic.List[int]]::new()
            Invoke-QuietTestAsPlatform -Module $envModule -Platform $Platform -ScriptBlock {
                & $envModule { Publish-QuietEnvFile -Temporary 'written.tmp' -Path 'settings.env' }
            }
        }
        # A Windows failure as .NET reports it: the facility of Win32 errors over the 16-bit error code.
        $script:win32Failure = { param([int]$Code) [IO.IOException]::new('fixture', (-2147024896 -bor $Code)) }
    }

    BeforeEach {
        Mock Move-QuietEnvTemporary -ModuleName $envModule.Name {
            $script:moves.Add($Temporary + ' > ' + $Path)
            if ($script:moves.Count -le $script:failures) { throw $script:failure }
        }
        Mock Wait-QuietEnvPublishRetry -ModuleName $envModule.Name { $script:delays.Add($Milliseconds) }
    }

    It 'moves the temporary file over the path once when nothing holds it' {
        $script:failures = 0
        & $script:publish
        $script:moves | Should -BeExactly @('written.tmp > settings.env')
        $script:delays | Should -HaveCount 0
    }

    It 'retries Win32 error <Code> 50 ms apart on Windows' -ForEach @(
        @{ Code = 5 }
        @{ Code = 32 }
        @{ Code = 33 }
        @{ Code = 1175 }
    ) {
        $script:failures = 2
        $script:failure = & $script:win32Failure $Code
        & $script:publish
        $script:moves | Should -HaveCount 3
        $script:delays | Should -Be @(50, 50)
    }

    It 'retries the access refusal that .NET raises as UnauthorizedAccessException' {
        $script:failures = 1
        $script:failure = [UnauthorizedAccessException]::new('fixture')
        & $script:publish
        $script:delays | Should -Be @(50)
    }

    It 'publishes on the tenth attempt' {
        $script:failures = 9
        $script:failure = & $script:win32Failure 32
        & $script:publish
        $script:moves | Should -HaveCount 10
        $script:delays | Should -Be (@(50) * 9)
    }

    It 'raises the tenth failure after nine waits' {
        $script:failures = 100
        $script:failure = & $script:win32Failure 32
        { & $script:publish } | Should -Throw -ExpectedMessage 'fixture'
        $script:moves | Should -HaveCount 10
        $script:delays | Should -Be (@(50) * 9)
    }

    It 'raises Win32 error <Code> at once: only 5, 32, 33 and 1175 are retried' -ForEach @(
        @{ Code = 0 }
        @{ Code = 4 }
        @{ Code = 6 }
        @{ Code = 31 }
        @{ Code = 34 }
        @{ Code = 1174 }
        @{ Code = 1176 }
    ) {
        $script:failures = 1
        $script:failure = & $script:win32Failure $Code
        { & $script:publish } | Should -Throw -ExpectedMessage 'fixture'
        $script:moves | Should -HaveCount 1
        $script:delays | Should -HaveCount 0
    }

    It 'raises a held destination at once on <Platform>' -ForEach @(
        @{ Platform = 'Linux' }
        @{ Platform = 'MacOS' }
    ) {
        $script:failures = 1
        $script:failure = & $script:win32Failure 32
        { & $script:publish $Platform } | Should -Throw -ExpectedMessage 'fixture'
        $script:moves | Should -HaveCount 1
        $script:delays | Should -HaveCount 0
    }
}

Describe 'Read-QuietEnvText' {
    It 'returns null for an absent file' {
        (& $envModule { param($p) Read-QuietEnvText $p } ([IO.Path]::Combine($TestDrive,'missing.env'))) | Should -BeNullOrEmpty
    }

    It 'strips a BOM and normalizes CR and CRLF line endings by default' {
        $path = & $script:newFile ("`u{FEFF}A=1`r`nB=2`rC=3`n")
        $text = & $envModule { param($p) Read-QuietEnvText $p } $path
        # Culture-aware -ceq ignores U+FEFF, so only an ordinal comparison proves the mark is gone.
        [string]::Equals($text, "A=1`nB=2`nC=3`n", [StringComparison]::Ordinal) | Should -BeTrue
    }

    It 'releases the file once read' {
        $path = & $script:newFile "A=1`n"
        $null = & $envModule { param($p) Read-QuietEnvText $p } $path
        # An exclusive open fails while a reader still holds the file (a share mode on Windows, a file lock elsewhere).
        [IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None).Dispose()
    }

    It 'keeps the BOM and original line endings with -Raw' {
        $path = & $script:newFile ("`u{FEFF}A=1`r`n")
        $raw = & $envModule { param($p) Read-QuietEnvText $p -Raw } $path
        $raw | Should -BeExactly ("`u{FEFF}A=1`r`n")
    }

    It 'rejects bytes that are not valid UTF-8' {
        $path = [IO.Path]::Combine($TestDrive,'invalid-utf8.env')
        [IO.File]::WriteAllBytes($path,[byte[]](0x41,0x3D,0xFF,0xFE))
        { & $envModule { param($p) Read-QuietEnvText $p } $path } | Should -Throw
    }

    It 'accepts exactly one MiB and rejects one byte more' {
        $exact = [IO.Path]::Combine($TestDrive,'exact.env')
        [IO.File]::WriteAllBytes($exact,[Text.Encoding]::ASCII.GetBytes('A='+('x'*(1048576-3))+"`n"))
        ([IO.FileInfo]::new($exact)).Length | Should -Be 1048576
        (& $envModule { param($p) Read-QuietEnvText $p } $exact).Length | Should -BeGreaterThan 1000000

        $oversized = [IO.Path]::Combine($TestDrive,'oversized.env')
        [IO.File]::WriteAllBytes($oversized,[byte[]]::new(1048577))
        { & $envModule { param($p) Read-QuietEnvText $p } $oversized } | Should -Throw '*EnvFileSizeLimit*'
    }
}

Describe 'ConvertFrom-QuietEnvLiteral' {
    It 'returns an empty value for blank input and full-line comments' {
        (& $envModule { ConvertFrom-QuietEnvLiteral '' }) | Should -BeExactly ''
        (& $envModule { ConvertFrom-QuietEnvLiteral '   ' }) | Should -BeExactly ''
        (& $envModule { ConvertFrom-QuietEnvLiteral '# note' }) | Should -BeExactly ''
    }

    It 'strips a trailing comment from an unquoted value without evaluating it' {
        (& $envModule { ConvertFrom-QuietEnvLiteral 'podman   # preferred' }) | Should -BeExactly 'podman'
        (& $envModule { ConvertFrom-QuietEnvLiteral '$(Get-Date) # text' }) | Should -BeExactly '$(Get-Date)'
    }

    It 'decodes escaped quotes and backslashes inside double quotes' {
        (& $envModule { ConvertFrom-QuietEnvLiteral '"a\"b\\c"' }) | Should -BeExactly 'a"b\c'
        (& $envModule { ConvertFrom-QuietEnvLiteral '"keep\n"' }) | Should -BeExactly 'keep\n'
    }

    It 'keeps every character of a single-quoted value literally' {
        (& $envModule { ConvertFrom-QuietEnvLiteral '''a\\b"c''' }) | Should -BeExactly 'a\\b"c'
    }

    It 'allows a trailing comment after a closing quote' {
        (& $envModule { ConvertFrom-QuietEnvLiteral '"x"  # note' }) | Should -BeExactly 'x'
    }

    It 'rejects <Reason>' -ForEach @(
        @{Reason='trailing content after a closing quote'; Text='"x" y'; Error='EnvValueTrailingContent'}
        @{Reason='an unclosed double quote'; Text='"abc'; Error='EnvValueUnclosedQuote'}
        @{Reason='an unclosed single quote'; Text="'abc"; Error='EnvValueUnclosedQuote'}
        @{Reason='a double quote closed only by an escaped quote'; Text='"a\"'; Error='EnvValueUnclosedQuote'}
        @{Reason='a double-quoted value that ends with a backslash'; Text='"a\'; Error='EnvValueUnclosedQuote'}
    ) {
        { & $envModule { param($t) ConvertFrom-QuietEnvLiteral $t } $Text } | Should -Throw "*$Error*"
    }
}

Describe 'Get-QuietEnvValue' {
    It 'returns null for an absent file or key, distinct from an assigned empty value' {
        $path = & $script:newFile "EMPTY=`"`"`nOTHER=1`n"
        (& $envModule { param($p) Get-QuietEnvValue $p 'EMPTY' } $path) | Should -BeExactly ''
        (& $envModule { param($p) Get-QuietEnvValue $p 'ABSENT' } $path) | Should -BeNullOrEmpty
        (& $envModule { param($p) Get-QuietEnvValue $p 'ABSENT' } ([IO.Path]::Combine($TestDrive,'none.env'))) | Should -BeNullOrEmpty
    }

    It 'reads an exported assignment and matches the key case-sensitively' {
        $path = & $script:newFile "export QUIET_CONTAINER_RUNTIME=podman`nquiet_container_runtime=docker`n"
        (& $envModule { param($p) Get-QuietEnvValue $p 'QUIET_CONTAINER_RUNTIME' } $path) | Should -BeExactly 'podman'
        (& $envModule { param($p) Get-QuietEnvValue $p 'quiet_container_runtime' } $path) | Should -BeExactly 'docker'
    }

    It 'rejects a duplicate assignment of the requested key' {
        $path = & $script:newFile "KEY=a`nKEY=b`n"
        { & $envModule { param($p) Get-QuietEnvValue $p 'KEY' } $path } | Should -Throw '*EnvKeyDuplicate: KEY*'
    }

    It 'rejects an identifier that is not a plain name' {
        $path = & $script:newFile "KEY=a`n"
        { & $envModule { param($p) Get-QuietEnvValue $p 'BAD-NAME' } $path } | Should -Throw
    }
}

Describe 'Set-QuietEnvValue' {
    It 'creates a missing file as UTF-8 without BOM and LF line endings' {
        $path = [IO.Path]::Combine($TestDrive,'new-'+[guid]::NewGuid().ToString('N')+'.env')
        $result = & $envModule { param($p) Set-QuietEnvValue -Path $p -Key 'QUIET_CONTAINER_RUNTIME' -Value 'podman' -Confirm:$false } $path
        $result.Changed | Should -BeTrue
        $bytes = [IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Not -Be 0xEF
        [Text.Encoding]::UTF8.GetString($bytes) | Should -BeExactly "QUIET_CONTAINER_RUNTIME=`"podman`"`n"
    }

    It 'restricts the published file to its owner on a Unix host' {
        $path = [IO.Path]::Combine($TestDrive,'unix-'+[guid]::NewGuid().ToString('N')+'.env')
        $failure = Invoke-QuietTestAsPlatform -Module $envModule -Platform Linux -ScriptBlock {
            try { $null = & $envModule { param($p) Set-QuietEnvValue -Path $p -Key 'KEY' -Value 'v' -Confirm:$false } $path } catch { $_ }
        }
        if ($IsWindows) {
            # Windows has no Unix file mode: the Unix branch runs and the platform refuses it before publishing.
            $failure.Exception.GetBaseException() | Should -BeOfType ([PlatformNotSupportedException])
            Test-Path -LiteralPath $path | Should -BeFalse
        }
        else {
            $failure | Should -BeNullOrEmpty
            [IO.File]::GetUnixFileMode($path) | Should -Be ([IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite)
        }
        @([IO.Directory]::GetFiles($TestDrive, ([IO.Path]::GetFileName($path) + '.*.tmp'))).Count | Should -Be 0
    }

    # A Unix host runs as Windows here: a real Windows host has no Unix file mode to read.
    It 'leaves the file mode to the platform when the host runs as Windows' -Skip:$IsWindows {
        $path = [IO.Path]::Combine($TestDrive,'windows-'+[guid]::NewGuid().ToString('N')+'.env')
        $null = Invoke-QuietTestAsPlatform -Module $envModule -Platform Windows -ScriptBlock {
            & $envModule { param($p) Set-QuietEnvValue -Path $p -Key 'KEY' -Value 'v' -Confirm:$false } $path
        }
        [IO.File]::GetUnixFileMode($path) | Should -Not -Be ([IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite) -Because 'only a Unix host restricts the file to its owner'
    }

    It 'waits between publication attempts for the duration it is given' {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        & $envModule { Wait-QuietEnvPublishRetry -Milliseconds 60 }
        $clock.ElapsedMilliseconds | Should -BeGreaterOrEqual 45
    }

    It 'rewrites a value that differs only by case' {
        $path = & $script:newFile "KEY=`"same`"`n"
        $result = & $envModule { param($p) Set-QuietEnvValue -Path $p -Key 'KEY' -Value 'SAME' -Confirm:$false } $path
        $result.Changed | Should -BeTrue
        [IO.File]::ReadAllText($path) | Should -BeExactly "KEY=`"SAME`"`n"
    }

    It 'preserves unrelated lines and consolidates duplicates into the first position' {
        $path = & $script:newFile "# keep me`nOTHER=1`nKEY=old`nTAIL=2`nKEY=older`n"
        & $envModule { param($p) Set-QuietEnvValue -Path $p -Key 'KEY' -Value 'new' -Confirm:$false } $path | Out-Null
        [IO.File]::ReadAllText($path) | Should -BeExactly "# keep me`nOTHER=1`nKEY=`"new`"`nTAIL=2`n"
    }

    It 'round-trips quotes and backslashes through Get-QuietEnvValue' {
        $path = & $script:newFile ''
        $value = 'a"b\c $(not-evaluated) #hash'
        & $envModule { param($p,$v) Set-QuietEnvValue -Path $p -Key 'VALUE' -Value $v -Confirm:$false } $path $value | Out-Null
        (& $envModule { param($p) Get-QuietEnvValue $p 'VALUE' } $path) | Should -BeExactly $value
    }

    It 'reports no change and writes nothing when the value is already set' {
        $path = & $script:newFile "KEY=`"same`"`n"
        $before = [IO.File]::GetLastWriteTimeUtc($path)
        $result = & $envModule { param($p) Set-QuietEnvValue -Path $p -Key 'KEY' -Value 'same' -Confirm:$false } $path
        $result.Changed | Should -BeFalse
        [IO.File]::ReadAllText($path) | Should -BeExactly "KEY=`"same`"`n"
        [IO.File]::GetLastWriteTimeUtc($path) | Should -Be $before
    }

    It 'changes nothing under WhatIf' {
        $path = & $script:newFile "KEY=`"old`"`n"
        & $envModule { param($p) Set-QuietEnvValue -Path $p -Key 'KEY' -Value 'new' -WhatIf } $path | Out-Null
        [IO.File]::ReadAllText($path) | Should -BeExactly "KEY=`"old`"`n"
    }

    It 'rejects a value that spans lines' {
        $path = & $script:newFile ''
        { & $envModule { param($p) Set-QuietEnvValue -Path $p -Key 'KEY' -Value "a`nb" -Confirm:$false } $path } | Should -Throw '*EnvValueMustBeSingleLine*'
    }

    It 'rejects an invalid key identifier before touching the file' {
        $path = & $script:newFile "KEEP=1`n"
        { & $envModule { param($p) Set-QuietEnvValue -Path $p -Key '1BAD' -Value 'x' -Confirm:$false } $path } | Should -Throw
        [IO.File]::ReadAllText($path) | Should -BeExactly "KEEP=1`n"
    }
}

Describe 'dotenv round trips' {
    BeforeAll {
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    }

    It 'round-trips generated Unicode literals idempotently without touching or exposing other lines' {
        $path = & $script:newFile "# retained comment`nSECRET=`"private-fixture-0123`"`nkey=`"case-sensitive`"`nKEY=old`n`n"
        $null = Invoke-QuietProperty -Name 'dotenv-round-trip' -Seed (Get-QuietTestSeed) -Count 64 -Generator {
            param($random)
            -join @(for ($index = 0; $index -lt $random.Next(0, 40); $index++) { Get-QuietRandomItem $random @('a','é','漢','🙂',' ','#','$','\','"',"'",'=',':',';','(',')') })
        } -Property {
            param($value)
            $result = & $envModule { param($p,$v) Set-QuietEnvValue -Path $p -Key 'KEY' -Value $v -Confirm:$false } $path $value
            $text = [IO.File]::ReadAllText($path,[Text.UTF8Encoding]::new($false,$true))
            $hash = (Get-FileHash $path).Hash
            $again = & $envModule { param($p,$v) Set-QuietEnvValue -Path $p -Key 'KEY' -Value $v -Confirm:$false } $path $value
            (& $envModule { param($p) Get-QuietEnvValue $p 'KEY' } $path) -ceq $value -and
                (& $envModule { param($p) Get-QuietEnvValue $p 'key' } $path) -ceq 'case-sensitive' -and
                $text.Contains('SECRET="private-fixture-0123"') -and $text.StartsWith('# retained comment') -and $text.EndsWith("`n`n") -and
                !$text.Contains("`r") -and !($result | ConvertTo-Json -Compress).Contains('private-fixture-0123') -and
                !$again.Changed -and (Get-FileHash $path).Hash -ceq $hash
        }
    }

    It 'reads <Text> literally without evaluating it' -ForEach @(
        @{ Text = 'KEY=podman # note'; Value = 'podman' }
        @{ Text = 'export KEY = "docker" # note'; Value = 'docker' }
        @{ Text = "KEY='é漢 # literal'"; Value = 'é漢 # literal' }
        @{ Text = 'KEY="a\\b\"c"'; Value = 'a\b"c' }
        @{ Text = 'KEY=$(throw "never execute")'; Value = '$(throw "never execute")' }
        @{ Text = 'KEY=""'; Value = '' }
    ) {
        $path = & $script:newFile $Text
        & $envModule { param($p) Get-QuietEnvValue $p 'KEY' } $path | Should -BeExactly $Value
    }

    It 'rejects the malformed assignment <Text>' -ForEach @(
        @{ Text = 'KEY="unclosed' }
        @{ Text = "KEY='unclosed" }
        @{ Text = 'KEY="closed" unexpected' }
        @{ Text = "KEY=a`nKEY=b" }
    ) {
        $path = & $script:newFile $Text
        { & $envModule { param($p) Get-QuietEnvValue $p 'KEY' } $path } | Should -Throw
    }

    It 'rejects a carriage return or a NUL in a written value' -ForEach @(
        @{ Value = "line`rnext" }
        @{ Value = 'a' + [char]0 + 'b' }
    ) {
        $path = & $script:newFile ''
        { & $envModule { param($p,$v) Set-QuietEnvValue $p 'KEY' $v -Confirm:$false } $path $Value } | Should -Throw '*EnvValueMustBeSingleLine*'
    }

    It 'repairs a duplicated key on write' {
        $path = & $script:newFile "KEY=a`nKEY=b"
        $null = & $envModule { param($p) Set-QuietEnvValue $p 'KEY' 'repaired' -Confirm:$false } $path
        & $envModule { param($p) Get-QuietEnvValue $p 'KEY' } $path | Should -BeExactly 'repaired'
    }

    It 'normalizes a BOM and CRLF file once written, but not under WhatIf' {
        $path = [IO.Path]::Combine($TestDrive,'bom-'+[guid]::NewGuid().ToString('N')+'.env')
        [IO.File]::WriteAllText($path,"KEY=`"same`"`r`nOTHER=retained`r`n",[Text.UTF8Encoding]::new($true))
        $hash = (Get-FileHash $path).Hash
        $null = & $envModule { param($p) Set-QuietEnvValue $p 'KEY' 'same' -WhatIf } $path
        (Get-FileHash $path).Hash | Should -BeExactly $hash
        (& $envModule { param($p) Set-QuietEnvValue $p 'KEY' 'same' -Confirm:$false } $path).Changed | Should -BeTrue
        [IO.File]::ReadAllBytes($path)[0] | Should -Not -Be 0xEF
        [IO.File]::ReadAllText($path) | Should -BeExactly "KEY=`"same`"`nOTHER=retained`n"
    }
}

Describe 'dotenv edits at their boundaries' {
    BeforeAll {
        $script:set = { param($p,$k,$v) & $envModule { param($p,$k,$v) Set-QuietEnvValue -Path $p -Key $k -Value $v -Confirm:$false } $p $k $v }
        $script:transcribe = {
            param([scriptblock]$Action)
            $transcript = [IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
            $null = Start-Transcript -LiteralPath $transcript
            try { $null = & $Action } finally { $null = Stop-Transcript }
            ([IO.File]::ReadAllText($transcript)) -replace '\s+',' '
        }
    }

    It 'reads only whole assignments of the key, not a longer name ending with it' {
        $path = & $script:newFile "MY_KEY=1`n# KEY=0`nKEY=2`n"
        (& $envModule { param($p) Get-QuietEnvValue $p 'KEY' } $path) | Should -BeExactly '2'
    }

    It 'leaves keys that only contain or extend the written key untouched' {
        $path = & $script:newFile "MY_KEY=1`nKEYS=3`n"
        $null = & $script:set $path 'KEY' 'v'
        [IO.File]::ReadAllText($path) | Should -BeExactly "MY_KEY=1`nKEYS=3`nKEY=`"v`"`n"
    }

    It 'rejects a value whose first character is <Name>' -ForEach @(
        @{ Name = 'a line feed'; Value = "`nX" }
        @{ Name = 'a carriage return'; Value = "`rX" }
        @{ Name = 'NUL'; Value = "`0X" }
    ) {
        $path = & $script:newFile "KEEP=1`n"
        { & $script:set $path 'KEY' $Value } | Should -Throw '*EnvValueMustBeSingleLine*'
        [IO.File]::ReadAllText($path) | Should -BeExactly "KEEP=1`n"
    }

    It 'writes a single assignment into an existing empty file' {
        $path = & $script:newFile ''
        $null = & $script:set $path 'K' 'v'
        [IO.File]::ReadAllText($path) | Should -BeExactly "K=`"v`"`n"
    }

    It 'keeps a last line that had no line feed' {
        $path = & $script:newFile 'A=1'
        $null = & $script:set $path 'B' 'v'
        [IO.File]::ReadAllText($path) | Should -BeExactly "A=1`nB=`"v`"`n"
    }

    It 'writes exactly one MiB and refuses one byte more' {
        # K="<value>" and its line feed add five bytes to the value.
        $path = [IO.Path]::Combine($TestDrive,'limit-'+[guid]::NewGuid().ToString('N')+'.env')
        $null = & $script:set $path 'K' ('x' * 1048571)
        ([IO.FileInfo]::new($path)).Length | Should -Be 1048576
        $over = [IO.Path]::Combine($TestDrive,'over-'+[guid]::NewGuid().ToString('N')+'.env')
        { & $script:set $over 'K' ('x' * 1048572) } | Should -Throw '*EnvFileSizeLimit*'
        [IO.File]::Exists($over) | Should -BeFalse
    }

    It 'refuses a value that is not valid UTF-16 before writing' {
        $path = & $script:newFile "KEEP=1`n"
        { & $script:set $path 'KEY' ('a' + [char]0xD800 + 'b') } | Should -Throw
        [IO.File]::ReadAllText($path) | Should -BeExactly "KEEP=1`n"
    }

    It 'describes an unchanged key without writing' {
        $path = & $script:newFile "KEY=`"same`"`n"
        $result = & $script:set $path 'KEY' 'same'
        $result.Changed | Should -BeExactly $false
        $result.Key | Should -BeExactly 'KEY'
        $result.Path | Should -BeExactly $path
    }

    It 'names the file and the key in its WhatIf message' {
        $path = & $script:newFile "KEY=`"old`"`n"
        & $script:transcribe { & $envModule { param($p) Set-QuietEnvValue -Path $p -Key 'KEY' -Value 'new' -WhatIf } $path } |
            Should -BeLike ('*What if: Performing the operation "Set dotenv key KEY" on target "'+$path+'"*')
    }

    It 'writes through one temporary sibling named <file>.<32 hex>.tmp' {
        $directory = [IO.Path]::Combine($TestDrive,'watch-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($directory)
        $path = [IO.Path]::Combine($directory,'settings.env')
        $watcher = [IO.FileSystemWatcher]::new($directory)
        $source = 'env-'+[guid]::NewGuid().ToString('N')
        $null = Register-ObjectEvent -InputObject $watcher -EventName Created -SourceIdentifier $source
        $watcher.EnableRaisingEvents = $true
        $created = [Collections.Generic.List[string]]::new()
        try {
            $null = & $script:set $path 'KEY' 'v'
            while ($raised = Wait-Event -SourceIdentifier $source -Timeout 2) { $created.Add($raised.SourceEventArgs.Name); Remove-Event -EventIdentifier $raised.EventIdentifier }
        } finally { Unregister-Event -SourceIdentifier $source; $watcher.Dispose() }
        @($created | Where-Object { $_ -cne 'settings.env' }) | Should -HaveCount 1
        @($created | Where-Object { $_ -cne 'settings.env' })[0] | Should -Match '\Asettings\.env\.[0-9a-f]{32}\.tmp\z'
        @([IO.Directory]::GetFiles($directory) | ForEach-Object { [IO.Path]::GetFileName($_) }) | Should -Be @('settings.env')
    }

    It 'replaces a destination another process holds once it is released, waiting between attempts' {
        $path = & $script:newFile "KEY=`"old`"`nOTHER=1`n"
        $script:hold = [IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        $script:waits = 0
        Mock Wait-QuietEnvPublishRetry -ModuleName $envModule.Name { $script:waits++; if ($script:waits -eq 2) { $script:hold.Dispose() } }
        try { $result = & $script:set $path 'KEY' 'new' } finally { $script:hold.Dispose() }
        $result.Changed | Should -BeTrue
        [IO.File]::ReadAllText($path) | Should -BeExactly "KEY=`"new`"`nOTHER=1`n"
        $script:waits | Should -Be $(if ($IsWindows) { 2 } else { 0 })
        @([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($path),[IO.Path]::GetFileName($path)+'.*.tmp')) | Should -HaveCount 0
    }

    It 'raises a held destination at once off Windows' -Skip:(!$IsWindows) {
        $path = & $script:newFile "KEY=`"old`"`n"
        $temporary = [IO.Path]::Combine([IO.Path]::GetDirectoryName($path),'publish-'+[guid]::NewGuid().ToString('N')+'.tmp')
        [IO.File]::WriteAllText($temporary,"KEY=`"new`"`n")
        $script:waits = 0
        Mock Wait-QuietEnvPublishRetry -ModuleName $envModule.Name { $script:waits++ }
        $hold = [IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        try { { Invoke-QuietTestAsPlatform -Module $envModule -Platform Linux -ScriptBlock { & $envModule { param($t,$p) Publish-QuietEnvFile -Temporary $t -Path $p } $temporary $path } } | Should -Throw }
        finally { $hold.Dispose(); [IO.File]::Delete($temporary) }
        $script:waits | Should -Be 0
    }

    It 'gives up after nine waits on a destination that stays held, keeping its content and no temporary file' -Skip:(!$IsWindows) {
        $path = & $script:newFile "KEY=`"old`"`n"
        $script:waits = 0
        Mock Wait-QuietEnvPublishRetry -ModuleName $envModule.Name { $script:waits++ }
        $hold = [IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        try { { & $script:set $path 'KEY' 'new' } | Should -Throw '*used by another process*' } finally { $hold.Dispose() }
        $script:waits | Should -Be 9
        [IO.File]::ReadAllText($path) | Should -BeExactly "KEY=`"old`"`n"
        @([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($path),[IO.Path]::GetFileName($path)+'.*.tmp')) | Should -HaveCount 0
    }

    It 'raises a failure that is not a held file without waiting' {
        $directory = [IO.Path]::Combine($TestDrive,'blocked-'+[guid]::NewGuid().ToString('N'))
        $path = [IO.Path]::Combine($directory,'settings.env')
        [void][IO.Directory]::CreateDirectory($path)
        $script:waits = 0
        Mock Wait-QuietEnvPublishRetry -ModuleName $envModule.Name { $script:waits++ }
        { & $script:set $path 'KEY' 'v' } | Should -Throw
        $script:waits | Should -Be 0
    }

    It 'removes its temporary file when the destination cannot be created' {
        $directory = [IO.Path]::Combine($TestDrive,'blocked-'+[guid]::NewGuid().ToString('N'))
        $path = [IO.Path]::Combine($directory,'settings.env')
        [void][IO.Directory]::CreateDirectory($path)
        { & $script:set $path 'KEY' 'v' } | Should -Throw
        @([IO.Directory]::GetFiles($directory)) | Should -HaveCount 0
    }

    It 'refuses to write through a symbolic link' {
        $directory = [IO.Path]::Combine($TestDrive,'link-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($directory)
        $target = [IO.Path]::Combine($directory,'target.env')
        [IO.File]::WriteAllText($target,"KEY=`"old`"`n")
        $link = [IO.Path]::Combine($directory,'link.env')
        try { $null = [IO.File]::CreateSymbolicLink($link,$target) } catch {
            Set-ItResult -Skipped -Because ('this account cannot create symbolic links: '+$_.Exception.Message)
            return
        }
        { & $script:set $link 'KEY' 'new' } | Should -Throw '*EnvFileWriteLinkRejected*'
        [IO.File]::ReadAllText($target) | Should -BeExactly "KEY=`"old`"`n"
    }

    It 'refuses a directory link in place of the file' -Skip:(!$IsWindows) {
        # A junction needs no privilege on Windows, unlike a file symbolic link.
        $directory = [IO.Path]::Combine($TestDrive,'junction-'+[guid]::NewGuid().ToString('N'))
        $target = [IO.Path]::Combine($directory,'target')
        [void][IO.Directory]::CreateDirectory($target)
        $link = [IO.Path]::Combine($directory,'link.env')
        $null = New-Item -ItemType Junction -Path $link -Target $target
        { & $script:set $link 'KEY' 'new' } | Should -Throw '*EnvFileWriteLinkRejected*'
        @([IO.Directory]::GetFileSystemEntries($target)).Count | Should -Be 0
        @([IO.Directory]::GetFileSystemEntries($directory) | Sort-Object) | Should -Be @($link,$target)
    }
}
