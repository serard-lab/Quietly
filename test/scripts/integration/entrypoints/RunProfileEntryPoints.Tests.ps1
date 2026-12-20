#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:scriptsRoot = Get-QuietTestScriptsRoot
    $script:create = [IO.Path]::Combine($scriptsRoot, 'New-RunProfile.ps1')
    $script:invoke = [IO.Path]::Combine($scriptsRoot, 'Invoke-RunProfile.ps1')
    $script:initializer = [IO.Path]::Combine($scriptsRoot, 'Initialize-Profilers.ps1')
    # Runs one entry point in a child pwsh with arguments that may hold hashtables, and returns its pipeline output as
    # strings. The JSON line escapes non-ASCII text, so it crosses the child's standard output whatever its encoding.
    # With -DoubleCache, an alias in the caller's scope replaces Initialize-RunToolCache: it only reports what it got.
    $script:harness = New-QuietTestFile ([IO.Path]::Combine($TestDrive, 'Invoke-EntryPoint.ps1')) @'
param([string]$EntryPoint,[string]$ArgumentsJson,[switch]$DoubleCache)
$ErrorActionPreference = 'Stop'
$arguments = ConvertFrom-Json $ArgumentsJson -AsHashtable
if ($DoubleCache) {
    function Invoke-FixtureCache {
        param([string]$OutputDirectory, [hashtable[]]$Packages, [switch]$Offline)
        'Directory=' + $OutputDirectory
        'Offline=' + [bool]$Offline
        foreach ($package in $Packages) { 'Package=' + $package.Name + '@' + $package.Version }
    }
    Set-Alias -Name Initialize-RunToolCache -Value Invoke-FixtureCache
}
# The outcome is one JSON line, so a long error message is never wrapped by the console width of standard error.
try { $outcome = @{ Output = @(& $EntryPoint @arguments | ForEach-Object { [string]$_ }); Error = $null } }
catch { $outcome = @{ Output = @(); Error = $_.Exception.Message } }
ConvertTo-Json -InputObject $outcome -Compress -EscapeHandling EscapeNonAscii
'@
    function Invoke-EntryPoint([string]$Path, [hashtable]$Arguments, [switch]$DoubleCache) {
        $list = @($Path, (ConvertTo-Json $Arguments -Compress -Depth 4))
        if ($DoubleCache) { $list += '-DoubleCache' }
        $run = Invoke-QuietTestScript -ScriptPath $harness -ArgumentList $list -TimeoutSeconds 120
        $run.ExitCode | Should -Be 0 -Because $run.Error
        # ShouldProcess previews precede the JSON line on the host stream.
        $outcome = ConvertFrom-Json @($run.Output.Trim() -split '\r?\n')[-1]
        [pscustomobject]@{ Output = [string[]]@($outcome.Output); Error = [string]$outcome.Error }
    }
    $script:targets = [IO.Path]::Combine($TestDrive, 'fixture-scripts')
    $null = New-QuietTestFile ([IO.Path]::Combine($targets, 'Fixture.Target.ps1')) @'
[CmdletBinding()]
param([int]$Count = 1, [string]$Word = 'x', [ValidateSet('Trace','Debug','Info','Warn','Error','Off')][string]$LogLevel = 'Info', [string]$LogPath, [switch]$Fail)
if ($Fail) { throw 'FixtureFailed' }
"$Count|$Word|$LogLevel"
'@
    $null = New-QuietTestFile ([IO.Path]::Combine($targets, 'Fixture.Plain.ps1')) "[CmdletBinding()]`nparam([int]`$Count = 1)`n`"plain|`$Count`"`n"
    # One profile directory per test: each creates the profiles it reads.
    function New-FixtureProfiles {
        $directory = [IO.Path]::Combine($TestDrive, 'profiles-' + [guid]::NewGuid().ToString('N'))
        foreach ($entry in @(@{ Name = 'fixture-a'; Script = 'Fixture.Target.ps1'; Parameters = @{ Count = 3; Word = 'é' } }, @{ Name = 'fixture-plain'; Script = 'Fixture.Plain.ps1'; Parameters = @{ Count = 4 } })) {
            $run = Invoke-EntryPoint $create @{ Name = $entry.Name; Script = $entry.Script; Parameters = $entry.Parameters; Description = 'fixture'; Directory = $directory; ScriptDirectory = $targets; LogLevel = 'Off' }
            $run.Error | Should -BeNullOrEmpty
        }
        $directory
    }
}

Describe 'New-RunProfile.ps1' {
    It 'writes the profile at the path it returns, data only, with its parameters sorted' {
        $directory = [IO.Path]::Combine($TestDrive, 'created')
        $run = Invoke-EntryPoint $create @{ Name = 'fixture-new'; Script = 'Fixture.Target.ps1'; Parameters = @{ Word = 'é'; Count = 3 }; Description = 'fixture'; Directory = $directory; ScriptDirectory = $targets; LogLevel = 'Off' }
        $run.Error | Should -BeNullOrEmpty
        $path = [IO.Path]::Combine($directory, 'fixture-new.profile.psd1')
        $run.Output | Should -BeExactly @($path)
        $text = [IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false, $true))
        $text | Should -Match "(?s)Count = 3\s*\n\s*Word = 'é'"
        $text.Contains("`r") | Should -BeFalse
    }

    It 'writes nothing under -WhatIf' {
        $directory = [IO.Path]::Combine($TestDrive, 'preview')
        $run = Invoke-EntryPoint $create @{ Name = 'fixture-preview'; Script = 'Fixture.Target.ps1'; Directory = $directory; ScriptDirectory = $targets; LogLevel = 'Off'; WhatIf = $true }
        $run.Error | Should -BeNullOrEmpty
        $run.Output.Count | Should -Be 0
        Test-Path -LiteralPath $directory | Should -BeFalse
    }

    It 'rejects <Case> with <Code>' -ForEach @(
        @{ Case = 'an argument the target does not declare'; Name = 'fixture-b'; Script = 'Fixture.Target.ps1'; Parameters = @{ Nope = 1 }; Code = 'RunProfileUnknownParameter: Nope' }
        @{ Case = 'an existing profile'; Name = 'fixture-a'; Script = 'Fixture.Target.ps1'; Parameters = @{}; Code = 'RunProfileExists: fixture-a' }
        @{ Case = 'a missing target script'; Name = 'fixture-c'; Script = 'Missing.ps1'; Parameters = @{}; Code = 'RunProfileTargetNotFound: Missing.ps1' }
    ) {
        $directory = New-FixtureProfiles
        $run = Invoke-EntryPoint $create @{ Name = $Name; Script = $Script; Parameters = $Parameters; Directory = $directory; ScriptDirectory = $targets; LogLevel = 'Off' }
        $run.Error | Should -Match ([regex]::Escape($Code))
        Test-Path -LiteralPath ([IO.Path]::Combine($directory, $Name + '.profile.psd1')) | Should -Be ($Name -ceq 'fixture-a')
    }
}

Describe 'Invoke-RunProfile.ps1' {
    BeforeAll { $script:profiles = New-FixtureProfiles }

    It 'runs the target with the profile parameters, overridden by the caller arguments' {
        (Invoke-EntryPoint $invoke @{ Name = 'fixture-a'; ProfilesDirectory = $profiles; ScriptDirectory = $targets; LogLevel = 'Off' }).Output | Should -BeExactly @('3|é|Off')
        (Invoke-EntryPoint $invoke @{ Name = 'fixture-a'; Arguments = @{ Count = 9 }; ProfilesDirectory = $profiles; ScriptDirectory = $targets; LogLevel = 'Off' }).Output | Should -BeExactly @('9|é|Off')
    }

    It 'forwards LogLevel only to a target that declares it, and an explicit argument wins' {
        (Invoke-EntryPoint $invoke @{ Name = 'fixture-a'; ProfilesDirectory = $profiles; ScriptDirectory = $targets; LogLevel = 'Debug' }).Output | Should -BeExactly @('3|é|Debug')
        (Invoke-EntryPoint $invoke @{ Name = 'fixture-plain'; ProfilesDirectory = $profiles; ScriptDirectory = $targets; LogLevel = 'Debug' }).Output | Should -BeExactly @('plain|4')
        (Invoke-EntryPoint $invoke @{ Name = 'fixture-a'; Arguments = @{ LogLevel = 'Warn' }; ProfilesDirectory = $profiles; ScriptDirectory = $targets; LogLevel = 'Debug' }).Output | Should -BeExactly @('3|é|Warn')
    }

    It 'does not run the target under -WhatIf' {
        $run = Invoke-EntryPoint $invoke @{ Name = 'fixture-a'; ProfilesDirectory = $profiles; ScriptDirectory = $targets; LogLevel = 'Off'; WhatIf = $true }
        $run.Error | Should -BeNullOrEmpty
        $run.Output.Count | Should -Be 0
    }

    It 'lists each profile with its script and its parameter count, even for a parameter named Count' {
        $run = Invoke-EntryPoint $invoke @{ List = $true; ProfilesDirectory = $profiles; LogLevel = 'Off' }
        $run.Error | Should -BeNullOrEmpty
        $listing = $run.Output -join "`n"
        $listing | Should -Match 'fixture-a\s+│ Fixture\.Target\.ps1\s+│\s+2 │'
        $listing | Should -Match 'fixture-plain\s+│ Fixture\.Plain\.ps1\s+│\s+1 │'
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'a missing profile'; Name = 'nope'; Arguments = @{}; Expected = 'nope.profile.psd1' }
        @{ Case = 'an argument the target does not declare'; Name = 'fixture-a'; Arguments = @{ Bogus = 1 }; Expected = 'RunProfileUnknownParameter: Bogus' }
        @{ Case = 'a failing target'; Name = 'fixture-a'; Arguments = @{ Fail = $true }; Expected = 'FixtureFailed' }
        @{ Case = 'a name that leaves the profile directory'; Name = '../x'; Arguments = @{}; Expected = "RunProfileInvalidName: '../x'" }
    ) {
        $run = Invoke-EntryPoint $invoke @{ Name = $Name; Arguments = $Arguments; ProfilesDirectory = $profiles; ScriptDirectory = $targets; LogLevel = 'Off' }
        $run.Error | Should -Match ([regex]::Escape($Expected))
    }
}

Describe 'Initialize-Profilers.ps1' {
    It 'hands the directory, the offline policy and the whole pinned catalogue to the tool cache' {
        $directory = [IO.Path]::Combine($TestDrive, 'initializer fixture')
        $run = Invoke-EntryPoint $initializer @{ OutputDirectory = $directory; Offline = $true } -DoubleCache
        $run.Error | Should -BeNullOrEmpty
        $run.Output | Should -BeExactly @("Directory=$directory", 'Offline=True', 'Package=Profiler@4.3.0', 'Package=dotnet-trace@10.0.750501')
        (Invoke-EntryPoint $initializer @{ OutputDirectory = $directory } -DoubleCache).Output[1] | Should -BeExactly 'Offline=False'
    }

    It 'hands only the selected tools, once each, in catalogue order: <Selection>' -ForEach @(
        @{ Selection = @('profiler'); Expected = @('Profiler') }
        @{ Selection = @('dottrace'); Expected = @('dotnet-trace') }
        @{ Selection = @('dottrace', 'profiler'); Expected = @('Profiler', 'dotnet-trace') }
        @{ Selection = @('PROFILER', 'profiler'); Expected = @('Profiler') }
    ) {
        $run = Invoke-EntryPoint $initializer @{ OutputDirectory = [IO.Path]::Combine($TestDrive, 'selection'); Module = $Selection; Offline = $true } -DoubleCache
        $run.Error | Should -BeNullOrEmpty
        @($run.Output | Where-Object { $_.StartsWith('Package=') } | ForEach-Object { $_.Substring(8).Split('@')[0] }) | Should -BeExactly $Expected
    }

    It 'rejects the module selection <Label>' -ForEach @(
        @{ Label = 'unknown'; Selection = @('unknown') }
        @{ Label = 'with one unknown tool'; Selection = @('profiler', 'bad') }
        @{ Label = 'of an empty name'; Selection = @('') }
        @{ Label = 'empty'; Selection = @() }
        @{ Label = 'of three tools'; Selection = @('profiler', 'dottrace', 'profiler') }
    ) {
        $run = Invoke-EntryPoint $initializer @{ OutputDirectory = [IO.Path]::Combine($TestDrive, 'rejected'); Module = $Selection; Offline = $true } -DoubleCache
        $run.Error | Should -Match 'Module'
    }

    It 'neither calls the tool cache nor creates the directory under -WhatIf' {
        $directory = [IO.Path]::Combine($TestDrive, 'initializer preview')
        $run = Invoke-EntryPoint $initializer @{ OutputDirectory = $directory; Module = @('profiler'); WhatIf = $true } -DoubleCache
        $run.Error | Should -BeNullOrEmpty
        $run.Output.Count | Should -Be 0
        Test-Path -LiteralPath $directory | Should -BeFalse
    }

    It 'fails closed offline on an empty cache with the real tool cache' {
        $directory = [IO.Path]::Combine($TestDrive, 'initializer cache miss')
        $run = Invoke-EntryPoint $initializer @{ OutputDirectory = $directory; Offline = $true }
        $run.Error | Should -Match 'ProfilerOfflineCacheMiss'
    }
}
