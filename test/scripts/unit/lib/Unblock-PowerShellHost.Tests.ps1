#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:unblock = Import-QuietTestLibrary -Name 'Unblock-PowerShellHost'
    $script:newHost = {
        param([string]$Executable = 'pwsh.exe')
        $root = [IO.Path]::Combine($TestDrive, 'host-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, $Executable)) -Text 'binary'
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'Modules', 'Format.ps1xml')) -Text '<Configuration />'
        $root
    }
    $script:newLink = {
        param([string]$Link, [string]$Target)
        # A junction needs no privilege on Windows; a symbolic link needs none elsewhere.
        $null = New-Item -ItemType $(if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }) -Path $Link -Target $Target
    }
    $script:transcribe = {
        param([scriptblock]$Action)
        $transcript = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
        $null = Start-Transcript -LiteralPath $transcript
        try { $null = & $Action } finally { $null = Stop-Transcript }
        ([IO.File]::ReadAllText($transcript)) -replace '\s+', ' '
    }
    $script:resolve = { param([string]$Path) & $script:unblock { param($p) Resolve-QuietPowerShellHostDirectory -Path $p } $Path }
}

Describe 'Resolve-QuietPowerShellHostDirectory' {
    It 'resolves a relative directory holding <Executable>' -ForEach @(@{ Executable = 'pwsh.exe' }, @{ Executable = 'pwsh' }) {
        $root = & $script:newHost $Executable
        Push-Location -LiteralPath ([IO.Path]::GetDirectoryName($root))
        try { & $script:resolve ([IO.Path]::GetFileName($root)) | Should -BeExactly $root }
        finally { Pop-Location }
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'a missing directory'; Error = 'PowerShellHostDirectoryMissing'; Setup = { [IO.Path]::Combine($TestDrive, 'absent') } }
        @{ Case = 'a file'; Error = 'PowerShellHostDirectoryMissing'; Setup = { [IO.Path]::Combine((& $script:newHost), 'pwsh.exe') } }
        @{ Case = 'a directory without PowerShell'; Error = 'PowerShellHostExecutableMissing'; Setup = { $empty = [IO.Path]::Combine($TestDrive, 'empty-' + [guid]::NewGuid().ToString('N')); [void][IO.Directory]::CreateDirectory($empty); $empty } }
        @{ Case = 'an executable of another name'; Error = 'PowerShellHostExecutableMissing'; Setup = { & $script:newHost 'powershell.exe' } }
        @{ Case = 'a link to a PowerShell directory'; Error = 'PowerShellHostDirectoryIsLink'; Setup = { $link = [IO.Path]::Combine($TestDrive, 'link-' + [guid]::NewGuid().ToString('N')); & $script:newLink $link (& $script:newHost); $link } }
    ) {
        $path = & $Setup
        { & $script:resolve $path } | Should -Throw -ExpectedMessage $Error
    }
}

Describe 'Get-QuietMarkedHostFiles' {
    It 'lists the marked files, hidden ones included, without following links' {
        $root = & $script:newHost
        $outside = [IO.Path]::Combine($TestDrive, 'outside-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($outside, 'marked-outside.dll')) -Text 'x'
        & $script:newLink ([IO.Path]::Combine($root, 'linked')) $outside
        $hidden = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'sub', '.marked-hidden.dll')) -Text 'x'
        if ($IsWindows) { [IO.File]::SetAttributes($hidden, [IO.File]::GetAttributes($hidden) -bor [IO.FileAttributes]::Hidden) }
        $plain = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'sub', 'marked-plain.dll')) -Text 'x'
        Mock Test-QuietDownloadMark -ModuleName 'Unblock-PowerShellHost' { [IO.Path]::GetFileName($Path) -like '*marked*' }
        $scan = & $script:unblock { param($d) Get-QuietMarkedHostFiles -Directory $d } $root
        $scan.Scanned | Should -Be 4 -Because 'pwsh.exe, the format file and the two marked files are read; the linked directory is not'
        @($scan.Marked | Sort-Object) | Should -Be @(@($hidden, $plain) | Sort-Object)
    }

    It 'returns an empty list for an unmarked tree' {
        Mock Test-QuietDownloadMark -ModuleName 'Unblock-PowerShellHost' { $false }
        $scan = & $script:unblock { param($d) Get-QuietMarkedHostFiles -Directory $d } (& $script:newHost)
        $scan.Scanned | Should -Be 2
        , $scan.Marked | Should -BeOfType [string[]]
        $scan.Marked.Count | Should -Be 0
    }
}

Describe 'Invoke-QuietScriptUnblockPowerShellHost' {
    BeforeEach {
        $script:root = & $script:newHost
        $script:cleared = [Collections.Generic.List[string]]::new()
        Mock Clear-QuietDownloadMark -ModuleName 'Unblock-PowerShellHost' { $script:cleared.Add($Path) }
        Mock Test-QuietDownloadMark -ModuleName 'Unblock-PowerShellHost' { $false }
        Mock Get-QuietMarkedHostFiles -ModuleName 'Unblock-PowerShellHost' { [pscustomobject]@{ Scanned = 3; Marked = [string[]]@('a', 'b') } }
    }

    It 'previews without scanning or changing the directory' {
        $entry = [IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($script:unblock.Path), '..', 'Unblock-PowerShellHost.ps1'))
        $text = & $script:transcribe { Invoke-QuietScriptUnblockPowerShellHost -Path $script:root -WhatIf }
        $text | Should -BeLike '*Execute automation: Unblock-PowerShellHost*'
        $text | Should -BeLike ('*' + $entry + '*')
        Should -Invoke Get-QuietMarkedHostFiles -ModuleName 'Unblock-PowerShellHost' -Exactly 0
        Should -Invoke Clear-QuietDownloadMark -ModuleName 'Unblock-PowerShellHost' -Exactly 0
    }

    It 'clears every marked file of the validated directory and reports the scan' {
        $result = Invoke-QuietScriptUnblockPowerShellHost -Path $script:root
        $result.Directory | Should -BeExactly $script:root
        $result.Scanned | Should -Be 3
        $result.Unblocked | Should -Be 2
        $script:cleared.ToArray() | Should -Be @('a', 'b')
        Should -Invoke Get-QuietMarkedHostFiles -ModuleName 'Unblock-PowerShellHost' -Exactly 1 -ParameterFilter { $Directory -ceq $script:root }
        Should -Invoke Test-QuietDownloadMark -ModuleName 'Unblock-PowerShellHost' -Exactly 2
    }

    It 'reports an unmarked directory without clearing anything' {
        Mock Get-QuietMarkedHostFiles -ModuleName 'Unblock-PowerShellHost' { [pscustomobject]@{ Scanned = 2; Marked = [string[]]@() } }
        (Invoke-QuietScriptUnblockPowerShellHost -Path $script:root).Unblocked | Should -Be 0
        Should -Invoke Clear-QuietDownloadMark -ModuleName 'Unblock-PowerShellHost' -Exactly 0
    }

    It 'stops before scanning when directory resolution writes a non-terminating error' {
        { Use-QuietTestNonTerminatingError -Module $script:unblock -Command Resolve-QuietPowerShellHostDirectory -Action {
            Invoke-QuietScriptUnblockPowerShellHost -Path $script:root
        } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
        Should -Invoke Get-QuietMarkedHostFiles -ModuleName 'Unblock-PowerShellHost' -Exactly 0
    }

    It 'reports the first remaining mark when several files still have one' {
        Mock Test-QuietDownloadMark -ModuleName 'Unblock-PowerShellHost' { $true }
        { Invoke-QuietScriptUnblockPowerShellHost -Path $script:root } | Should -Throw -ExpectedMessage 'PowerShellHostUnblockIncomplete: a'
    }

    It 'fails when a mark remains after clearing' {
        Mock Test-QuietDownloadMark -ModuleName 'Unblock-PowerShellHost' { $Path -ceq 'b' }
        { Invoke-QuietScriptUnblockPowerShellHost -Path $script:root } | Should -Throw -ExpectedMessage 'PowerShellHostUnblockIncomplete: b'
    }

    It 'rejects an invalid directory before scanning it' {
        { Invoke-QuietScriptUnblockPowerShellHost -Path ([IO.Path]::Combine($TestDrive, 'absent')) } | Should -Throw -ExpectedMessage 'PowerShellHostDirectoryMissing'
        Should -Invoke Get-QuietMarkedHostFiles -ModuleName 'Unblock-PowerShellHost' -Exactly 0
    }
}

Describe 'Test-QuietDownloadMark' {
    It 'checks the Zone.Identifier stream on Windows with silent error handling' {
        $getItem = {
            [CmdletBinding()]
            param([string]$LiteralPath, [string]$Stream)
            $LiteralPath | Should -BeExactly 'marked.dll'
            $Stream | Should -BeExactly 'Zone.Identifier'
            $ErrorActionPreference | Should -Be 'SilentlyContinue'
            [pscustomobject]@{Stream=$Stream}
        }
        Use-QuietTestFunctionDouble -Module $script:unblock -Doubles @{'Get-Item'=$getItem} -Action {
            Invoke-QuietTestAsPlatform -Module $script:unblock -Platform Windows -ScriptBlock {
                & $script:unblock { Test-QuietDownloadMark -Path 'marked.dll' } | Should -BeTrue
            }
        }
    }

    It 'reports no mark off Windows, where alternate data streams do not exist' {
        # A mark that any read would find: only the platform test can answer false, on a Windows host too.
        $marked = { [CmdletBinding()]param([string]$LiteralPath, [string]$Stream) [pscustomobject]@{LiteralPath=$LiteralPath;Stream=$Stream} }
        Use-QuietTestFunctionDouble -Module $script:unblock -Doubles @{'Get-Item'=$marked} -Action {
            Invoke-QuietTestAsPlatform -Module $script:unblock -Platform Linux -ScriptBlock {
                & $script:unblock { Test-QuietDownloadMark -Path 'marked.dll' } | Should -BeExactly $false
            }
        }
    }
}

Describe 'Zone.Identifier streams' {
    It 'removes the mark of every file and keeps their content' -Skip:(!$IsWindows) {
        $root = & $script:newHost
        $files = @([IO.Path]::Combine($root, 'pwsh.exe'), [IO.Path]::Combine($root, 'Modules', 'Format.ps1xml'))
        foreach ($file in $files) { Set-Content -LiteralPath $file -Stream 'Zone.Identifier' -Value "[ZoneTransfer]`r`nZoneId=3" }
        $result = Invoke-QuietScriptUnblockPowerShellHost -Path $root -Confirm:$false
        $result.Unblocked | Should -Be 2
        foreach ($file in $files) { Get-Item -LiteralPath $file -Stream 'Zone.Identifier' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty }
        [IO.File]::ReadAllText($files[0]) | Should -BeExactly 'binary'
    }

    It 'keeps the marks under -WhatIf' -Skip:(!$IsWindows) {
        $root = & $script:newHost
        $file = [IO.Path]::Combine($root, 'pwsh.exe')
        Set-Content -LiteralPath $file -Stream 'Zone.Identifier' -Value "[ZoneTransfer]`r`nZoneId=3"
        Invoke-QuietScriptUnblockPowerShellHost -Path $root -WhatIf
        Get-Item -LiteralPath $file -Stream 'Zone.Identifier' | Should -Not -BeNullOrEmpty
    }

    It 'reports no mark outside Windows' -Skip:$IsWindows {
        & $script:unblock { param($p) Test-QuietDownloadMark -Path $p } ([IO.Path]::Combine((& $script:newHost), 'pwsh.exe')) | Should -BeFalse
    }
}
