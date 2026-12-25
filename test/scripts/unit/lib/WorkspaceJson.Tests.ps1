#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:module = Import-QuietTestLibrary -Name 'WorkspaceJson'
    # The mutation worker loads its own WorkspaceJson too, so Mock -ModuleName would be ambiguous: the double replaces the retry
    # adapter inside the imported module itself, counts its calls and is restored after the test.
    # The double and the counted call both run inside this imported instance. The global name Write-WorkspaceJson can
    # designate another one (a support module defines its own, other files mock it in their libraries), and Get-Command
    # -CommandType Function ignores the aliases the call resolves first: a double put elsewhere would count nothing.
    $script:countWaits = { & $script:module { $script:waits = 0; $script:realWait = ${function:script:Wait-QuietWorkspaceJsonRetry}; ${function:script:Wait-QuietWorkspaceJsonRetry} = { $script:waits++ } } }
    $script:restoreWaits = { & $script:module { ${function:script:Wait-QuietWorkspaceJsonRetry} = $script:realWait; $script:waits } }
    $script:writeCounted = { param([string]$Path, $Value) & $script:module { param($Path, $Value) Write-WorkspaceJson -Path $Path -Value $Value } $Path $Value }
    $script:read = { param([string]$Path) [IO.File]::ReadAllBytes($Path) }
    $script:leftovers = { param([string]$Directory) @([IO.Directory]::GetFiles($Directory, '*.tmp')) }
}

Describe 'Write-WorkspaceJson' {
    BeforeEach {
        $script:directory = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
    }

    It 'creates missing directories and writes BOM-free UTF-8 JSON with LF line endings' {
        $path = [IO.Path]::Combine($directory, 'a', 'b', 'state.json')
        Write-WorkspaceJson -Path $path -Value ([ordered]@{ Name = 'é'; Items = @(1, 2) })
        $bytes = & $script:read $path
        $bytes[0] | Should -Be ([byte][char]'{')
        $bytes | Should -Not -Contain ([byte]13)
        $text = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
        $text | Should -BeExactly ("{`n  ""Name"": ""é"",`n  ""Items"": [`n    1,`n    2`n  ]`n}")
        & $script:leftovers ([IO.Path]::GetDirectoryName($path)) | Should -HaveCount 0
    }

    It 'escapes carriage returns inside values, so the file keeps LF and the values read back unchanged' {
        $path = [IO.Path]::Combine($directory, 'state.json')
        $value = "é漢 1`r`nvalue`rnext"
        & $script:writeCounted $path @{ Value = $value; Empty = ''; Items = @(1, 2) }
        $bytes = & $script:read $path
        $bytes | Should -Not -Contain ([byte]13)
        $read = [Text.UTF8Encoding]::new($false, $true).GetString($bytes) | ConvertFrom-Json
        $read.Value | Should -BeExactly $value
        $read.Empty | Should -BeExactly ''
        @($read.Items) | Should -Be @(1, 2)
    }

    It 'writes through one temporary sibling named <file>.<32 hex>.tmp' {
        [void][IO.Directory]::CreateDirectory($directory)
        $path = [IO.Path]::Combine($directory, 'state.json')
        $watcher = [IO.FileSystemWatcher]::new($directory)
        $source = 'workspace-json-' + [guid]::NewGuid().ToString('N')
        $null = Register-ObjectEvent -InputObject $watcher -EventName Created -SourceIdentifier $source
        $watcher.EnableRaisingEvents = $true
        $created = [Collections.Generic.List[string]]::new()
        try {
            Write-WorkspaceJson -Path $path -Value 1
            while ($raised = Wait-Event -SourceIdentifier $source -Timeout 2) { $created.Add($raised.SourceEventArgs.Name); Remove-Event -EventIdentifier $raised.EventIdentifier }
        } finally { Unregister-Event -SourceIdentifier $source; $watcher.Dispose() }
        @($created | Where-Object { $_ -cne 'state.json' }) | Should -HaveCount 1
        @($created | Where-Object { $_ -cne 'state.json' })[0] | Should -MatchExactly '\Astate\.json\.[0-9a-f]{32}\.tmp\z'
        @([IO.Directory]::GetFiles($directory) | ForEach-Object { [IO.Path]::GetFileName($_) }) | Should -Be @('state.json')
    }

    It 'resolves a relative path against the current location' {
        [void][IO.Directory]::CreateDirectory($directory)
        Push-Location -LiteralPath $directory
        try { Write-WorkspaceJson -Path 'relative.json' -Value 1 } finally { Pop-Location }
        [IO.File]::ReadAllText([IO.Path]::Combine($directory, 'relative.json')) | Should -BeExactly '1'
    }

    It 'keeps 32 levels below the root object' {
        $value = 'leaf'
        foreach ($level in 0..32) { $value = @{ N = $value } }
        $path = [IO.Path]::Combine($directory, 'deep.json')
        Write-WorkspaceJson -Path $path -Value $value
        $read = [IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable -Depth 64
        foreach ($level in 0..32) { $read = $read.N }
        $read | Should -BeExactly 'leaf'
    }

    It 'writes an object nested below the 32nd level as its type name, not as an object' {
        $value = @{ Leaf = 1 }
        foreach ($level in 0..32) { $value = @{ N = $value } }
        $path = [IO.Path]::Combine($directory, 'too-deep.json')
        Write-WorkspaceJson -Path $path -Value $value -WarningAction SilentlyContinue
        $read = [IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable -Depth 64
        foreach ($level in 0..32) { $read = $read.N }
        $read | Should -BeExactly 'System.Collections.Hashtable'
    }

    It 'replaces an existing file in one move' {
        $path = [IO.Path]::Combine($directory, 'state.json')
        Write-WorkspaceJson -Path $path -Value @{ A = 1 }
        Write-WorkspaceJson -Path $path -Value 'second'
        [IO.File]::ReadAllText($path) | Should -BeExactly '"second"'
        & $script:leftovers $directory | Should -HaveCount 0
    }

    It 'refuses a parent path that is a file, and leaves that file intact' {
        [void][IO.Directory]::CreateDirectory($directory)
        $blocked = [IO.Path]::Combine($directory, 'blocked')
        [IO.File]::WriteAllText($blocked, 'preserve', [Text.UTF8Encoding]::new($false))
        { Write-WorkspaceJson -Path ([IO.Path]::Combine($blocked, 'nested', 'state.json')) -Value 1 } | Should -Throw
        [IO.File]::ReadAllText($blocked) | Should -BeExactly 'preserve'
        & $script:leftovers $directory | Should -HaveCount 0
    }

    It 'returns nothing to the pipeline, on creation and on replacement' {
        $path = [IO.Path]::Combine($directory, 'é漢', 'state.json')
        @(Write-WorkspaceJson -Path $path -Value @{ Message = "é漢`nsecond line" }) | Should -HaveCount 0
        @(Write-WorkspaceJson -Path $path -Value @{ Message = 'é漢' }) | Should -HaveCount 0
        ([IO.File]::ReadAllText($path) | ConvertFrom-Json).Message | Should -BeExactly 'é漢'
    }

    It 'removes its temporary file when the destination cannot be replaced' {
        $path = [IO.Path]::Combine($directory, 'state.json')
        [void][IO.Directory]::CreateDirectory($path)
        { Write-WorkspaceJson -Path $path -Value 1 } | Should -Throw
        & $script:leftovers $directory | Should -HaveCount 0
        [IO.Directory]::Exists($path) | Should -BeTrue
    }

    Context 'a destination that is held for a moment' {
        BeforeAll {
            # Both adapters of the imported instance are replaced: the mover fails its first $script:failures calls with
            # $script:failure and then moves for real, the wait records the delay it was asked for. The library sees
            # the named platform, so the retry policy is judged on every host.
            $script:writeHeld = {
                param([string]$Path, [string]$Platform = 'Windows')
                $script:moves = 0
                $script:delays = [Collections.Generic.List[int]]::new()
                Use-QuietTestFunctionDouble -Module $script:module -Doubles @{
                    'Move-QuietWorkspaceJsonTemporary' = {
                        param([string]$Source, [string]$Destination)
                        $script:moves++
                        if ($script:moves -le $script:failures) { throw $script:failure }
                        [IO.File]::Move($Source, $Destination, $true)
                    }
                    'Wait-QuietWorkspaceJsonRetry'     = {
                        param([int]$Milliseconds)
                        $script:delays.Add($Milliseconds)
                    }
                } -Action {
                    Invoke-QuietTestAsPlatform -Module $script:module -Platform $Platform -ScriptBlock {
                        & $script:module { param($Path) Write-WorkspaceJson -Path $Path -Value 'second' } $Path
                    }
                }
            }
            # A Windows failure as .NET reports it: the facility of Win32 errors over the 16-bit error code.
            $script:win32Failure = { param([int]$Code) [IO.IOException]::new('fixture', (-2147024896 -bor $Code)) }
        }

        BeforeEach {
            $script:path = [IO.Path]::Combine($directory, 'state.json')
            Write-WorkspaceJson -Path $script:path -Value 'first'
        }

        It 'retries Win32 error <Code> after growing waits, then replaces the destination' -ForEach @(
            @{ Code = 5 }
            @{ Code = 32 }
            @{ Code = 33 }
        ) {
            $script:failures = 2
            $script:failure = & $script:win32Failure $Code
            & $script:writeHeld $script:path
            $script:moves | Should -Be 3
            $script:delays | Should -Be @(20, 40)
            [IO.File]::ReadAllText($script:path) | Should -BeExactly '"second"'
            & $script:leftovers $directory | Should -HaveCount 0
        }

        It 'retries the access refusal that .NET raises as UnauthorizedAccessException' {
            $script:failures = 1
            $script:failure = [UnauthorizedAccessException]::new('fixture')
            & $script:writeHeld $script:path
            $script:delays | Should -Be @(20)
            [IO.File]::ReadAllText($script:path) | Should -BeExactly '"second"'
        }

        It 'replaces the destination on the eighth attempt' {
            $script:failures = 7
            $script:failure = & $script:win32Failure 32
            & $script:writeHeld $script:path
            $script:moves | Should -Be 8
            $script:delays | Should -Be @(20, 40, 80, 160, 320, 640, 740)
            [IO.File]::ReadAllText($script:path) | Should -BeExactly '"second"'
        }

        It 'raises the eighth failure after seven waits, keeping the destination and no temporary file' {
            $script:failures = 100
            $script:failure = & $script:win32Failure 32
            { & $script:writeHeld $script:path } | Should -Throw -ExpectedMessage 'fixture'
            $script:moves | Should -Be 8
            $script:delays | Should -Be @(20, 40, 80, 160, 320, 640, 740)
            [IO.File]::ReadAllText($script:path) | Should -BeExactly '"first"'
            & $script:leftovers $directory | Should -HaveCount 0
        }

        It 'raises Win32 error <Code> at once: only 5, 32 and 33 are retried' -ForEach @(
            @{ Code = 0 }
            @{ Code = 4 }
            @{ Code = 6 }
            @{ Code = 31 }
            @{ Code = 34 }
        ) {
            $script:failures = 1
            $script:failure = & $script:win32Failure $Code
            { & $script:writeHeld $script:path } | Should -Throw -ExpectedMessage 'fixture'
            $script:moves | Should -Be 1
            $script:delays | Should -HaveCount 0
            [IO.File]::ReadAllText($script:path) | Should -BeExactly '"first"'
        }

        It 'raises a refusal at once when the destination does not exist' {
            [IO.File]::Delete($script:path)
            $script:failures = 1
            $script:failure = & $script:win32Failure 5
            { & $script:writeHeld $script:path } | Should -Throw -ExpectedMessage 'fixture'
            $script:delays | Should -HaveCount 0
            & $script:leftovers $directory | Should -HaveCount 0
        }

        It 'raises a held destination at once on <Platform>' -ForEach @(
            @{ Platform = 'Linux' }
            @{ Platform = 'MacOS' }
        ) {
            $script:failures = 1
            $script:failure = & $script:win32Failure 32
            { & $script:writeHeld $script:path $Platform } | Should -Throw -ExpectedMessage 'fixture'
            $script:moves | Should -Be 1
            $script:delays | Should -HaveCount 0
            [IO.File]::ReadAllText($script:path) | Should -BeExactly '"first"'
        }

        It 'waits for the duration it is given' {
            $clock = [Diagnostics.Stopwatch]::StartNew()
            & $script:module { Wait-QuietWorkspaceJsonRetry -Milliseconds 60 }
            $clock.ElapsedMilliseconds | Should -BeGreaterOrEqual 45
        }
    }

    It 'retries on Windows while the destination is <Case>, then replaces it' -Skip:(!$IsWindows) -ForEach @(
        @{ Case = 'opened without sharing'; ReadOnly = $false; Holder = { param($p, $ready) $h = [IO.File]::Open($p, 'Open', 'Read', 'None'); $ready.Set(); Start-Sleep -Milliseconds 40; $h.Dispose() } }
        @{ Case = 'read-only'; ReadOnly = $true; Holder = { param($p, $ready) $ready.Set(); Start-Sleep -Milliseconds 40; [IO.File]::SetAttributes($p, [IO.FileAttributes]::Normal) } }
    ) {
        $path = [IO.Path]::Combine($directory, 'state.json')
        Write-WorkspaceJson -Path $path -Value 'first'
        if ($ReadOnly) { [IO.File]::SetAttributes($path, [IO.FileAttributes]::ReadOnly) }
        # Another runspace holds the destination and releases it after 40 ms, well inside the two seconds of retries.
        $ready = [Threading.ManualResetEventSlim]::new($false)
        $runner = [powershell]::Create()
        try {
            $async = $runner.AddScript($Holder).AddArgument($path).AddArgument($ready).BeginInvoke()
            $ready.Wait(10000) | Should -BeTrue
            Write-WorkspaceJson -Path $path -Value 'second'
            $null = $runner.EndInvoke($async)
        } finally { $runner.Dispose(); $ready.Dispose(); [IO.File]::SetAttributes($path, [IO.FileAttributes]::Normal) }
        [IO.File]::ReadAllText($path) | Should -BeExactly '"second"'
        & $script:leftovers $directory | Should -HaveCount 0
    }

    It 'gives up on Windows after its retries when the destination stays locked' -Skip:(!$IsWindows) {
        $path = [IO.Path]::Combine($directory, 'state.json')
        Write-WorkspaceJson -Path $path -Value 'first'
        $handle = [IO.File]::Open($path, 'Open', 'Read', 'None')
        $clock = [Diagnostics.Stopwatch]::StartNew()
        try { { Write-WorkspaceJson -Path $path -Value 'second' } | Should -Throw } finally { $handle.Dispose() }
        # Seven real waits, two seconds in all, separate the eight attempts.
        $clock.ElapsedMilliseconds | Should -BeGreaterOrEqual 1900
        & $script:countWaits
        $handle = [IO.File]::Open($path, 'Open', 'Read', 'None')
        try { { & $script:writeCounted $path 'third' } | Should -Throw } finally { $handle.Dispose(); $waits = & $script:restoreWaits }
        $waits | Should -Be 7
        [IO.File]::ReadAllText($path) | Should -BeExactly '"first"'
        & $script:leftovers $directory | Should -HaveCount 0
    }

    It 'does not retry when the destination does not exist yet' -Skip:(!$IsWindows) {
        # A missing parent is recreated, so an absent destination can only fail for another reason: a directory in its place.
        $path = [IO.Path]::Combine($directory, 'state.json')
        [void][IO.Directory]::CreateDirectory($path)
        & $script:countWaits
        try { { & $script:writeCounted $path 1 } | Should -Throw } finally { $waits = & $script:restoreWaits }
        # Counted rather than timed: a busy machine can take longer than one wait without any retry.
        $waits | Should -Be 0
    }
}
