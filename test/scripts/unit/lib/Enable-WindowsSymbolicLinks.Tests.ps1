#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null = Import-QuietTestLibrary -Name Enable-WindowsSymbolicLinks
}

Describe 'Invoke-QuietScriptEnableWindowsSymbolicLinks' {
    BeforeEach {
        # The registry the doubles share: the elevated write turns Value into Written.
        $script:registry = @{ Value = $null; Written = 1; ExitCode = 0 }
        $script:links = [Collections.Generic.List[string]]::new()
        Mock -ModuleName Enable-WindowsSymbolicLinks Get-ItemProperty {
            if ($null -ne $script:registry.Value) { [pscustomobject]@{ AllowDevelopmentWithoutDevLicense = $script:registry.Value } }
        }
        Mock -ModuleName Enable-WindowsSymbolicLinks Start-Process {
            $script:registry.Value = $script:registry.Written
            [pscustomobject]@{ ExitCode = $script:registry.ExitCode }
        }
        # A real file stands for the link, so the clean-up has something to delete.
        Mock -ModuleName Enable-WindowsSymbolicLinks New-Item {
            $script:links.Add([string]$Path)
            [IO.File]::WriteAllText([string]$Path, 'link')
        }
    }

    It 'elevates one exact registry write when the value is <Case>, then creates and deletes a link' -ForEach @(
        @{ Case = 'missing'; Value = $null }
        @{ Case = '0'; Value = 0 }
    ) {
        $script:registry.Value = $Value

        $result = @(Invoke-QuietScriptEnableWindowsSymbolicLinks -Confirm:$false)

        $result.Count | Should -Be 1
        $result[0].Changed | Should -BeTrue
        $result[0].SymbolicLinks | Should -BeTrue
        Should -Invoke -ModuleName Enable-WindowsSymbolicLinks Start-Process -Exactly -Times 1
        Should -Invoke -ModuleName Enable-WindowsSymbolicLinks Start-Process -Exactly -Times 1 -ParameterFilter {
            $FilePath -ceq [IO.Path]::Combine([Environment]::SystemDirectory, 'reg.exe') -and
                ($ArgumentList -join '|') -ceq 'add|HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock|/v|AllowDevelopmentWithoutDevLicense|/t|REG_DWORD|/d|1|/f' -and
                $Verb -ceq 'RunAs' -and $WindowStyle -eq 'Hidden' -and $Wait -and $PassThru -and
                $Confirm -eq $false -and $ErrorAction -eq 'Stop'
        }
        Should -Invoke -ModuleName Enable-WindowsSymbolicLinks Get-ItemProperty -Exactly -Times 2 -ParameterFilter {
            $LiteralPath -ceq 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' -and
                $Name -ceq 'AllowDevelopmentWithoutDevLicense' -and $ErrorAction -eq 'SilentlyContinue'
        }
        Should -Invoke -ModuleName Enable-WindowsSymbolicLinks New-Item -Exactly -Times 1 -ParameterFilter {
            $ItemType -ceq 'SymbolicLink' -and [string]$Path -ceq [IO.Path]::Combine([string]$Target, 'link') -and
                $Confirm -eq $false -and $ErrorAction -eq 'Stop'
        }
        $script:links.Count | Should -Be 1
        [IO.Directory]::Exists([IO.Path]::GetDirectoryName($script:links[0])) | Should -BeFalse
    }

    It 'asks for no elevation when Developer Mode is already on, and still creates a link' {
        $script:registry.Value = 1

        $result = Invoke-QuietScriptEnableWindowsSymbolicLinks -Confirm:$false

        $result.Changed | Should -BeFalse
        $result.SymbolicLinks | Should -BeTrue
        $script:links.Count | Should -Be 1
        Should -Invoke -ModuleName Enable-WindowsSymbolicLinks Start-Process -Exactly -Times 0
    }

    It 'reads, writes and creates nothing in preview' {
        $transcript = [IO.Path]::Combine($TestDrive, 'symbolic-links-preview.txt')
        Start-Transcript -LiteralPath $transcript -UseMinimalHeader | Out-Null
        try {
            @(Invoke-QuietScriptEnableWindowsSymbolicLinks -WhatIf).Count | Should -Be 0
        } finally {
            Stop-Transcript | Out-Null
        }

        $preview = Get-Content -LiteralPath $transcript -Raw -Encoding utf8
        $preview | Should -Match ([regex]::Escape('HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock\AllowDevelopmentWithoutDevLicense'))
        $preview | Should -Match 'Set DWORD to 1 through a Windows elevation prompt'
        $script:links.Count | Should -Be 0
        Should -Invoke -ModuleName Enable-WindowsSymbolicLinks Get-ItemProperty -Exactly -Times 0
        Should -Invoke -ModuleName Enable-WindowsSymbolicLinks Start-Process -Exactly -Times 0
    }

    It 'reports a declined elevation without creating a link' {
        Mock -ModuleName Enable-WindowsSymbolicLinks Start-Process { throw 'FixtureElevationDeclined' }

        { Invoke-QuietScriptEnableWindowsSymbolicLinks -Confirm:$false } |
            Should -Throw -ExpectedMessage 'DeveloperModeNotEnabled: FixtureElevationDeclined'
        $script:links.Count | Should -Be 0
    }

    It 'reports exit code <ExitCode> of reg.exe without creating a link' -ForEach @(@{ ExitCode = 1 }, @{ ExitCode = -1 }) {
        $script:registry.ExitCode = $ExitCode

        { Invoke-QuietScriptEnableWindowsSymbolicLinks -Confirm:$false } |
            Should -Throw -ExpectedMessage "DeveloperModeNotEnabled: reg.exe returned $ExitCode"
        $script:links.Count | Should -Be 0
    }

    It 'reports a write that leaves the value at <Case>' -ForEach @(
        @{ Case = 'missing'; Written = $null }
        @{ Case = '0'; Written = 0 }
        @{ Case = '2'; Written = 2 }
    ) {
        $script:registry.Written = $Written

        { Invoke-QuietScriptEnableWindowsSymbolicLinks -Confirm:$false } |
            Should -Throw -ExpectedMessage 'DeveloperModeNotEnabled: the registry value did not change'
        $script:links.Count | Should -Be 0
    }

    It 'reports a refused link and deletes its directory' {
        Mock -ModuleName Enable-WindowsSymbolicLinks New-Item {
            $script:links.Add([string]$Path)
            throw 'FixtureLinkRefused'
        }

        { Invoke-QuietScriptEnableWindowsSymbolicLinks -Confirm:$false } |
            Should -Throw -ExpectedMessage 'SymbolicLinkRefused: FixtureLinkRefused'
        [IO.Directory]::Exists([IO.Path]::GetDirectoryName($script:links[0])) | Should -BeFalse
    }
}
