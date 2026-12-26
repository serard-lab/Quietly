#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:readinessModule = Import-QuietTestLibrary -Name 'Test-SdkReadiness'
    $script:paths = & $readinessModule {
        $library = Split-Path $ExecutionContext.SessionState.Module.Path -Parent
        Import-Module ([IO.Path]::Combine($library, 'Common.psm1')) -DisableNameChecking -ErrorAction Stop
        [pscustomobject]@{
            Entry = [IO.Path]::GetFullPath([IO.Path]::Combine($library, '../Test-SdkReadiness.ps1'))
            Workspace = Split-Path ([IO.Path]::GetDirectoryName($library)) -Parent
            Library = $library
        }
    }
    $script:releasesUri = 'https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/releases-index.json'
    $script:allRids = @('win-x64', 'win-arm64', 'linux-x64', 'linux-arm64', 'linux-musl-x64', 'linux-musl-arm64')

    function New-ReadinessWorkspace([string]$GlobalJson = '{"sdk":{"version":"11.0.100","rollForward":"latestFeature","allowPrerelease":true}}') {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile -Path ([IO.Path]::Combine($root, 'global.json')) -Text $GlobalJson
        $root
    }

    function Invoke-Readiness {
        param([hashtable]$Parameters = @{})
        $arguments = @{ WorkspaceRoot = $workspace; RuntimeIdentifier = @('linux-x64', 'linux-musl-arm64'); Confirm = $false }
        foreach ($key in $Parameters.Keys) { $arguments[$key] = $Parameters[$key] }
        Invoke-QuietScriptTestSdkReadiness @arguments
    }
}

Describe 'Invoke-QuietScriptTestSdkReadiness' {
    BeforeEach {
        $script:workspace = New-ReadinessWorkspace
        $script:world = @{
            Sdks = @('9.0.100 [C:\dotnet\sdk]', '11.0.100 [C:\dotnet\sdk]')
            Version = @('11.0.100')
            Runtimes = @(
                'Microsoft.NETCore.App 9.0.5 [C:\dotnet\shared\Microsoft.NETCore.App]'
                'Microsoft.NETCore.App 9.0.12 [C:\dotnet\shared\Microsoft.NETCore.App]'
                'Microsoft.NETCore.App 11.0.0-preview.3.25 [C:\dotnet\shared\Microsoft.NETCore.App]'
                'Microsoft.AspNetCore.App 11.0.9 [C:\dotnet\shared\Microsoft.AspNetCore.App]'
                'Microsoft.NETCore.App invalid [C:\dotnet\shared\Microsoft.NETCore.App]'
            )
            Failed = @()
            Index = @{ 'releases-index' = @(@{ 'channel-version' = '9.0'; 'latest-sdk' = '9.0.300'; 'support-phase' = 'active' }, @{ 'channel-version' = '11.0'; 'latest-sdk' = '11.0.100'; 'support-phase' = 'preview' }) }
            Crossgen = @{}
            Unreachable = @()
        }
        foreach ($target in $allRids) { $world.Crossgen[$target] = @('9.0.12', '11.0.0-preview.3.25') }
        $script:dotnet = [Collections.Generic.List[object]]::new()
        Mock Invoke-CiProcess -ModuleName 'Test-SdkReadiness' {
            $key = @($ArgumentList) -join ' '
            $script:dotnet.Add([pscustomobject]@{ FilePath = $FilePath; Key = $key; WorkingDirectory = $WorkingDirectory })
            $lines = switch ($key) { '--list-sdks' { $world.Sdks } '--version' { $world.Version } '--list-runtimes' { $world.Runtimes } }
            & $OnOutput ([pscustomobject]@{ Stream = 'stderr'; Text = 'warning' }) $State
            & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = '   ' }) $State
            foreach ($line in @($lines)) { & $OnOutput ([pscustomobject]@{ Stream = 'stdout'; Text = "  $line  " }) $State }
            [pscustomobject]@{ Outcome = $(if ($world.Failed -contains $key) { 'Failed' } else { 'Success' }) }
        }
        $script:requests = [Collections.Generic.List[object]]::new()
        Mock Invoke-RestMethod -ModuleName 'Test-SdkReadiness' {
            $script:requests.Add([pscustomobject]@{ Uri = [string]$Uri; TimeoutSec = $PesterBoundParameters['ConnectionTimeoutSeconds'] })  # -TimeoutSec is an alias of ConnectionTimeoutSeconds
            if ($world.Unreachable -contains [string]$Uri) { throw 'unreachable' }
            if ([string]$Uri -ceq $releasesUri) { return [pscustomobject]$world.Index | ConvertTo-Json -Depth 5 | ConvertFrom-Json }
            $package = ([string]$Uri) -replace '\Ahttps://api\.nuget\.org/v3-flatcontainer/microsoft\.netcore\.app\.crossgen2\.(.+)/index\.json\z', '$1'
            [pscustomobject]@{ versions = @($world.Crossgen[$package]) }
        }
        Mock Import-Module -ModuleName 'Test-SdkReadiness' {}
        $script:hostLines = [Collections.Generic.List[string]]::new()
        Mock Write-Host -ModuleName 'Test-SdkReadiness' { $script:hostLines.Add([string]$Object) }
        $script:interactive = $false
        Mock Test-QuietReadinessInteractive -ModuleName 'Test-SdkReadiness' { $script:interactive }
    }

    Context 'preview and parameters' {
        It 'previews the entry point without querying anything' {
            $path = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N') + '.txt')
            $null = Start-Transcript -LiteralPath $path -UseMinimalHeader
            try { $result = Invoke-QuietScriptTestSdkReadiness -WorkspaceRoot $workspace -WhatIf } finally { $null = Stop-Transcript }
            ([IO.File]::ReadAllText($path) -replace '\r?\n', '') | Should -Match ([regex]::Escape('"Execute automation: Test-SdkReadiness" on target "' + $paths.Entry + '"'))
            Should -Invoke Import-Module -ModuleName 'Test-SdkReadiness' -Times 0 -Exactly
            $result | Should -BeNullOrEmpty
            $dotnet.Count | Should -Be 0
            $requests.Count | Should -Be 0
        }

        It 'rejects the runtime identifier <Rid>' -ForEach @(@{ Rid = 'osx-x64' }, @{ Rid = 'linux-x86' }) {
            { Invoke-QuietScriptTestSdkReadiness -WorkspaceRoot $workspace -RuntimeIdentifier $Rid -Confirm:$false } | Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietScriptTestSdkReadiness'
        }

        It 'accepts every distributed RID given by name' {
            $report = Invoke-Readiness -Parameters @{ RuntimeIdentifier = $allRids; Offline = $true }
            @($report.ReadyToRun.Rid) | Should -BeExactly $allRids
        }

        It 'no longer offers the net10.0 local runtime identifier' {
            (Get-Command Invoke-QuietScriptTestSdkReadiness).Parameters.ContainsKey('LocalRuntimeIdentifier') | Should -BeFalse
        }

        It 'defaults to every distributed RID and this checkout' {
            # The default root is the library's own checkout; a mutation slot copy has no global.json,
            # so the pin is answered for whatever root the function resolves.
            Mock Get-QuietPinnedSdk -ModuleName 'Test-SdkReadiness' {
                [pscustomobject]@{ Path = [IO.Path]::Combine($WorkspaceRoot, 'global.json'); Version = '11.0.100'; RollForward = 'latestFeature'; AllowPrerelease = $true; Channel = '11.0' }
            }
            $report = Invoke-QuietScriptTestSdkReadiness -Offline -Confirm:$false
            $report.WorkspaceRoot | Should -BeExactly $paths.Workspace
            $report.Sdk.Pinned.Path | Should -BeExactly ([IO.Path]::Combine($paths.Workspace, 'global.json'))
            @($report.ReadyToRun.Rid) | Should -BeExactly $allRids
            @($report.ReadyToRun.Framework) | Should -BeExactly (@('net11.0') * 6)
            @($dotnet.WorkingDirectory | Select-Object -Unique) | Should -BeExactly @($paths.Workspace)
            Should -Invoke Import-Module -ModuleName 'Test-SdkReadiness' -ParameterFilter { $Name -ceq [IO.Path]::Combine($paths.Library, 'Common.psm1') } -Times 1 -Exactly
        }

        It 'requires global.json' {
            [IO.File]::Delete([IO.Path]::Combine($workspace, 'global.json'))
            { Invoke-Readiness } | Should -Throw -ExpectedMessage 'GlobalJsonMissing'
        }
    }

    Context 'report' {
        It 'reports a ready pinned SDK with published Crossgen2 packages' {
            $report = Invoke-Readiness
            @($dotnet.Key) | Should -BeExactly @('--list-sdks', '--version', '--list-runtimes')
            @($dotnet | Where-Object { $_.FilePath -cne 'dotnet' -or $_.WorkingDirectory -cne $workspace }).Count | Should -Be 0
            @($requests.Uri) | Should -BeExactly @(
                $releasesUri
                'https://api.nuget.org/v3-flatcontainer/microsoft.netcore.app.crossgen2.linux-x64/index.json'
                'https://api.nuget.org/v3-flatcontainer/microsoft.netcore.app.crossgen2.linux-musl-arm64/index.json'
            )
            @($requests.TimeoutSec | Select-Object -Unique) | Should -BeExactly @(15)
            $report.SchemaVersion | Should -Be 1
            [DateTimeOffset]::ParseExact($report.GeneratedUtc, 'o', [Globalization.CultureInfo]::InvariantCulture).Offset | Should -Be ([TimeSpan]::Zero)
            $report.WorkspaceRoot | Should -BeExactly $workspace
            $report.Offline | Should -BeExactly $false
            $report.Sdk.Pinned.Version | Should -BeExactly '11.0.100'
            $report.Sdk.Pinned.RollForward | Should -BeExactly 'latestFeature'
            $report.Sdk.Pinned.AllowPrerelease | Should -BeExactly $true
            $report.Sdk.Pinned.Channel | Should -BeExactly '11.0'
            @($report.Sdk.InstalledSdks.Version) | Should -BeExactly @('9.0.100', '11.0.100')
            @($report.Sdk.InstalledSdks.Path) | Should -BeExactly @('C:\dotnet\sdk', 'C:\dotnet\sdk')
            $report.Sdk.EffectiveVersion | Should -BeExactly '11.0.100'
            $report.Sdk.EffectiveMatchesPinned | Should -BeExactly $true
            $report.Sdk.Channel.Channel | Should -BeExactly '11.0'
            $report.Sdk.Channel.LatestSdk | Should -BeExactly '11.0.100'
            $report.Sdk.Channel.SupportPhase | Should -BeExactly 'preview'
            $report.Sdk.Channel.Queried | Should -BeExactly $true
            $report.Sdk.IsPinnedLatestInChannel | Should -BeExactly $true
            @($report.ReadyToRun.Framework) | Should -BeExactly @('net11.0', 'net11.0')
            @($report.ReadyToRun.Rid) | Should -BeExactly @('linux-x64', 'linux-musl-arm64')
            @($report.ReadyToRun.LocalRuntimeVersion) | Should -BeExactly @('11.0.0-preview.3.25', '11.0.0-preview.3.25')
            @($report.ReadyToRun.Crossgen2PackageId) | Should -BeExactly @('microsoft.netcore.app.crossgen2.linux-x64', 'microsoft.netcore.app.crossgen2.linux-musl-arm64')
            @($report.ReadyToRun.Status) | Should -BeExactly @('Published', 'Published')
            $report.Gaps.Count | Should -Be 0
            $report.ReadyToRunFeasible | Should -BeExactly $true
        }

        It 'lists every SDK and runtime gap in order' {
            $world.Sdks = @('11.0.101 [C:\dotnet\sdk]', 'not an sdk line')
            $world.Version = @('11.0.101')
            $world.Index['releases-index'][1]['latest-sdk'] = '11.0.200'
            $world.Crossgen['linux-x64'] = @('11.0.0-preview.3.24', '11.0.0-PREVIEW.3.25')
            $world.Runtimes = @('Microsoft.NETCore.App 11.0.0-preview.3.25 [C:\dotnet]')
            $report = Invoke-Readiness
            @($report.Gaps) | Should -BeExactly @(
                'PinnedSdkNotInstalled: 11.0.100'
                'EffectiveSdkMismatch: resolved 11.0.101 vs pinned 11.0.100'
                'ChannelAheadOfPin: latest 11.0.200 vs pinned 11.0.100'
                'Crossgen2NotPublished: net11.0/linux-x64 runtime 11.0.0-preview.3.25'
            )
            @($report.ReadyToRun.Status) | Should -BeExactly @('NotPublished', 'Published')
            $report.Sdk.EffectiveMatchesPinned | Should -BeExactly $false
            $report.Sdk.IsPinnedLatestInChannel | Should -BeExactly $false
            $report.ReadyToRunFeasible | Should -BeExactly $false
        }

        It 'reports a missing net11.0 runtime for every target' {
            $world.Runtimes = @('Microsoft.NETCore.App 9.0.12 [C:\dotnet]')
            $report = Invoke-Readiness
            @($report.Gaps) | Should -BeExactly @('RuntimeNotInstalled: net11.0 needed for linux-x64', 'RuntimeNotInstalled: net11.0 needed for linux-musl-arm64')
            @($report.ReadyToRun.Status) | Should -BeExactly @('RuntimeNotInstalled', 'RuntimeNotInstalled')
            $report.ReadyToRun[0].LocalRuntimeVersion | Should -BeNullOrEmpty
        }

        It 'is infeasible with only <Status> rows' -ForEach @(@{ Status = 'NotPublished' }, @{ Status = 'RuntimeNotInstalled' }) {
            if ($Status -eq 'NotPublished') { foreach ($target in $allRids) { $world.Crossgen[$target] = @() } }
            else { $world.Runtimes = @() }
            $report = Invoke-Readiness
            @($report.ReadyToRun.Status | Select-Object -Unique) | Should -BeExactly @($Status)
            $report.ReadyToRunFeasible | Should -BeExactly $false
        }

        It 'reports a failed dotnet query as missing information' {
            $world.Failed = @('--list-sdks', '--version', '--list-runtimes')
            $report = Invoke-Readiness
            $report.Sdk.InstalledSdks.Count | Should -Be 0
            $report.Sdk.EffectiveVersion | Should -BeNullOrEmpty
            @($report.Gaps)[0..1] | Should -BeExactly @('PinnedSdkNotInstalled: 11.0.100', 'EffectiveSdkMismatch: resolved  vs pinned 11.0.100')
        }

        It 'keeps the last line of the resolved SDK version' {
            $world.Version = @('first', '11.0.100')
            (Invoke-Readiness).Sdk.EffectiveVersion | Should -BeExactly '11.0.100'
        }

        It 'tells the pinned version from one that differs by case only' {
            $script:workspace = New-ReadinessWorkspace '{"sdk":{"version":"11.0.100-rc.1"}}'
            $world.Sdks = @('11.0.100-RC.1 [C:\dotnet\sdk]')
            $world.Version = @('11.0.100-RC.1')
            $world.Index['releases-index'][1]['latest-sdk'] = '11.0.100-RC.1'
            $report = Invoke-Readiness
            @($report.Gaps) | Should -BeExactly @(
                'PinnedSdkNotInstalled: 11.0.100-rc.1'
                'EffectiveSdkMismatch: resolved 11.0.100-RC.1 vs pinned 11.0.100-rc.1'
                'ChannelAheadOfPin: latest 11.0.100-RC.1 vs pinned 11.0.100-rc.1'
            )
            $report.Sdk.EffectiveMatchesPinned | Should -BeExactly $false
            $report.Sdk.IsPinnedLatestInChannel | Should -BeExactly $false
        }

        It 'stops at the first failed step' {
            { Use-QuietTestNonTerminatingError -Module $readinessModule -Command 'Get-QuietPinnedSdk' -Action { Invoke-Readiness } } | Should -Throw -ExpectedMessage 'QuietTestNonTerminatingError'
        }

        It 'reads a global.json without optional settings' {
            $script:workspace = New-ReadinessWorkspace '{"sdk":{"version":"9.0.100"}}'
            $report = Invoke-Readiness -Parameters @{ Offline = $true }
            $report.Sdk.Pinned.RollForward | Should -BeExactly ''
            $report.Sdk.Pinned.AllowPrerelease | Should -BeExactly $false
            $report.Sdk.Pinned.Channel | Should -BeExactly '9.0'
        }

        It 'reports offline checks as unknown without network calls' {
            $report = Invoke-Readiness -Parameters @{ Offline = $true }
            $requests.Count | Should -Be 0
            $report.Offline | Should -BeExactly $true
            $report.Sdk.Channel.Queried | Should -BeExactly $false
            $report.Sdk.Channel.Channel | Should -BeExactly '11.0'
            $report.Sdk.Channel.LatestSdk | Should -BeNullOrEmpty
            $report.Sdk.IsPinnedLatestInChannel | Should -BeExactly $false
            @($report.ReadyToRun.Status | Select-Object -Unique) | Should -BeExactly @('Unknown')
            @($report.ReadyToRun.LocalRuntimeVersion) | Should -BeExactly @('11.0.0-preview.3.25', '11.0.0-preview.3.25')
            @($report.Gaps) | Should -BeExactly @('Crossgen2Unverified: net11.0/linux-x64 (offline)', 'Crossgen2Unverified: net11.0/linux-musl-arm64 (offline)')
            # Feasibility needs positive evidence: an unverified target never counts as publishable.
            $report.ReadyToRunFeasible | Should -BeExactly $false
        }

        It 'reports unreachable services as unknown' {
            $world.Unreachable = @($releasesUri, 'https://api.nuget.org/v3-flatcontainer/microsoft.netcore.app.crossgen2.linux-x64/index.json')
            $report = Invoke-Readiness
            $report.Sdk.Channel.Queried | Should -BeExactly $false
            $report.Sdk.Channel.LatestSdk | Should -BeNullOrEmpty
            $report.Sdk.Channel.SupportPhase | Should -BeNullOrEmpty
            @($report.ReadyToRun.Status) | Should -BeExactly @('Unknown', 'Published')
            @($report.Gaps) | Should -BeExactly @('Crossgen2Unverified: net11.0/linux-x64 (nuget.org unreachable)')
            $report.ReadyToRunFeasible | Should -BeExactly $false
        }

        It 'reports a channel absent from the index as queried without a latest SDK' {
            $world.Index['releases-index'] = @(@{ 'channel-version' = '9.0'; 'latest-sdk' = '9.0.1' })
            $report = Invoke-Readiness
            $report.Sdk.Channel.Queried | Should -BeExactly $true
            $report.Sdk.Channel.LatestSdk | Should -BeNullOrEmpty
            $report.Sdk.Channel.SupportPhase | Should -BeNullOrEmpty
            $report.Sdk.IsPinnedLatestInChannel | Should -BeExactly $false
            $report.Gaps.Count | Should -Be 0
        }

        It 'picks the highest runtime numerically within the framework major' {
            $world.Runtimes = @('Microsoft.NETCore.App 11.0.9 [x]', 'Microsoft.NETCore.App 11.0.10 [x]', 'Microsoft.NETCore.App 111.0.1 [x]', 'Microsoft.NETCore.App 1.0.99 [x]')
            (Invoke-Readiness).ReadyToRun[0].LocalRuntimeVersion | Should -BeExactly '11.0.10'
        }
    }

    Context 'console output' {
        It 'writes nothing to a non-interactive console without Update' {
            $null = Invoke-Readiness
            $hostLines.Count | Should -Be 0
        }

        It 'renders aligned tables on an interactive console' {
            $script:interactive = $true
            $world.Index['releases-index'][1]['latest-sdk'] = '11.0.200'
            $world.Runtimes = @('Microsoft.NETCore.App 11.0.0-preview.3.25 [x]')
            $world.Crossgen['linux-x64'] = @()
            $null = Invoke-Readiness
            @($hostLines) | Should -BeExactly @(
                ('┌' + ('─' * 78) + '┐')
                ('│ Pinned SDK  : ' + '11.0.100'.PadRight(63) + '│')
                ('│ RollForward : ' + 'latestFeature (allowPrerelease=True)'.PadRight(63) + '│')
                ('│ Effective   : ' + '11.0.100'.PadRight(63) + '│')
                ('│ Latest in channel 11.0: 11.0.200 (preview)'.PadRight(79) + '│')
                ('└' + ('─' * 78) + '┘')
                ('┌' + ('─' * 18) + '┬' + ('─' * 18) + '┬' + ('─' * 24) + '┬' + ('─' * 21) + '┐')
                ('│ Framework        │ Rid              │ RuntimeVersion         │ Status              │')
                ('├' + ('─' * 18) + '┼' + ('─' * 18) + '┼' + ('─' * 24) + '┼' + ('─' * 21) + '┤')
                ('│ net11.0          │ linux-x64        │ 11.0.0-preview.3.25    │ NotPublished        │')
                ('│ net11.0          │ linux-musl-arm64 │ 11.0.0-preview.3.25    │ Published           │')
                ('└' + ('─' * 18) + '┴' + ('─' * 18) + '┴' + ('─' * 24) + '┴' + ('─' * 21) + '┘')
                'Gaps:'
                '  - ChannelAheadOfPin: latest 11.0.200 vs pinned 11.0.100'
                '  - Crossgen2NotPublished: net11.0/linux-x64 runtime 11.0.0-preview.3.25'
            )
            @($hostLines[0..11] | ForEach-Object { $_.Length } | Select-Object -Unique) | Should -BeExactly @(80, 86) -Because 'every border and row of a box spans its border width'
        }

        It 'renders a missing runtime as a dash' {
            $script:interactive = $true
            $world.Runtimes = @()
            $null = Invoke-Readiness
            $hostLines[9] | Should -BeExactly '│ net11.0          │ linux-x64        │ -                      │ RuntimeNotInstalled │'
            $hostLines[9].Length | Should -Be 86
        }

        It 'reports an unknown channel and every unverified target as a gap' {
            $script:interactive = $true
            $null = Invoke-Readiness -Parameters @{ Offline = $true }
            $hostLines[4] | Should -BeExactly ('│ Latest in channel 11.0: Unknown (offline or unreachable)'.PadRight(79) + '│')
            $hostLines[-3] | Should -BeExactly 'Gaps:'
            $hostLines[-2] | Should -BeExactly '  - Crossgen2Unverified: net11.0/linux-x64 (offline)'
            $hostLines[-1] | Should -BeExactly '  - Crossgen2Unverified: net11.0/linux-musl-arm64 (offline)'
        }

        It 'prints the table and one proposal per gap with Update' {
            $world.Sdks = @()
            $world.Version = @('11.0.101')
            $world.Index['releases-index'][1]['latest-sdk'] = '11.0.200'
            $world.Crossgen['linux-x64'] = @()
            $world.Runtimes = @('Microsoft.NETCore.App 11.0.0-preview.3.25 [x]')
            $null = Invoke-Readiness -Parameters @{ Update = $true }
            $proposals = @($hostLines[($hostLines.IndexOf('Proposed actions (nothing is run automatically):'))..($hostLines.Count - 1)])
            $proposals | Should -BeExactly @(
                'Proposed actions (nothing is run automatically):'
                '  - Install the pinned SDK 11.0.100: winget install Microsoft.DotNet.SDK.Preview --version 11.0.100'
                '  - Install the pinned SDK 11.0.100: winget install Microsoft.DotNet.SDK.Preview --version 11.0.100'
                ('  - Consider moving the pin to 11.0.200 in ' + [IO.Path]::Combine($workspace, 'global.json') + ' (review the changelog before changing the pinned version).')
                '  - Crossgen2NotPublished: net11.0/linux-x64 runtime 11.0.0-preview.3.25: do not enable -ReadyToRun for this target until this package/runtime is available; recheck with ./scripts/Test-SdkReadiness.ps1 after updating.'
            )
            $hostLines[0] | Should -BeExactly ('┌' + ('─' * 78) + '┐')
        }

        It 'proposes nothing without gaps' {
            $null = Invoke-Readiness -Parameters @{ Update = $true }
            $hostLines[-1] | Should -BeExactly 'No action proposed: no gap detected.'
            $hostLines[-2] | Should -BeExactly 'No gap detected.'
        }

        It 'prints an unrecognised gap as is' {
            & $readinessModule { Write-QuietReadinessProposals ([pscustomobject]@{ Gaps = @('Other: x'); Sdk = $null }) }
            @($hostLines) | Should -BeExactly @('Proposed actions (nothing is run automatically):', '  - Other: x')
        }

        It 'proposes to wait for a missing runtime' {
            & $readinessModule { Write-QuietReadinessProposals ([pscustomobject]@{ Gaps = @('RuntimeNotInstalled: net11.0 needed for linux-x64'); Sdk = $null }) }
            @($hostLines) | Should -BeExactly @('Proposed actions (nothing is run automatically):', '  - RuntimeNotInstalled: net11.0 needed for linux-x64: do not enable -ReadyToRun for this target until this package/runtime is available; recheck with ./scripts/Test-SdkReadiness.ps1 after updating.')
        }

        It 'proposes an online recheck for an unverified target' {
            & $readinessModule { Write-QuietReadinessProposals ([pscustomobject]@{ Gaps = @('Crossgen2Unverified: net11.0/linux-x64 (offline)'); Sdk = $null }) }
            @($hostLines) | Should -BeExactly @('Proposed actions (nothing is run automatically):', '  - Crossgen2Unverified: net11.0/linux-x64 (offline): ReadyToRun stays unconfirmed for this target; rerun ./scripts/Test-SdkReadiness.ps1 without -Offline once nuget.org is reachable.')
        }

        It 'detects interactivity from the console' {
            $expected = [Environment]::UserInteractive -and ![Console]::IsOutputRedirected
            & $readinessModule { & (Get-Command Test-QuietReadinessInteractive -CommandType Function) } | Should -BeExactly $expected
        }
    }

    Context 'helpers' {
        It 'keeps only the trimmed non-blank stdout lines of a dotnet query' {
            & $readinessModule { Invoke-QuietDotnetQuery 'C:\root' @('--list-sdks') } | Should -BeExactly $world.Sdks
            $dotnet[0].WorkingDirectory | Should -BeExactly 'C:\root'
            $dotnet[0].Key | Should -BeExactly '--list-sdks'
        }

        It 'returns no line from a failed dotnet query' {
            $world.Failed = @('--version')
            @(& $readinessModule { Invoke-QuietDotnetQuery 'C:\root' @('--version') }).Count | Should -Be 0
        }

        It 'reads a global.json without an sdk section as an empty pin, without an error' {
            $root = New-ReadinessWorkspace '{}'
            $output = @(& $readinessModule { param($r) Get-QuietPinnedSdk $r 2>&1 } $root)
            @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] }) | Should -BeNullOrEmpty
            $output.Version | Should -BeNullOrEmpty
            $output.RollForward | Should -BeNullOrEmpty
            $output.AllowPrerelease | Should -BeExactly $false
        }

        It 'parses each installed runtime with its name, version and path' {
            Mock Invoke-QuietDotnetQuery -ModuleName 'Test-SdkReadiness' { 'Microsoft.NETCore.App 9.0.5 [C:\dotnet\shared\Microsoft.NETCore.App]'; 'not a runtime line' }
            $runtimes = @(& $readinessModule { Get-QuietInstalledRuntimes 'C:\root' })
            $runtimes.Count | Should -Be 1
            $runtimes[0].Name | Should -BeExactly 'Microsoft.NETCore.App'
            $runtimes[0].Version | Should -BeExactly '9.0.5'
            $runtimes[0].Path | Should -BeExactly 'C:\dotnet\shared\Microsoft.NETCore.App'
        }

        It 'picks the highest runtime of the framework major for <Framework>' -ForEach @(
            @{ Framework = 'net9.0-windows'; Expected = '9.0.12' }
            @{ Framework = 'net11.0'; Expected = '11.0.0-preview.3.25' }
            @{ Framework = 'net8.0'; Expected = $null }
        ) {
            $runtimes = @(
                [pscustomobject]@{ Name = 'Microsoft.NETCore.App'; Version = '9.0.5' }
                [pscustomobject]@{ Name = 'Microsoft.NETCore.App'; Version = '9.0.12' }
                [pscustomobject]@{ Name = 'Microsoft.NETCore.App'; Version = '11.0.0-preview.3.25' }
                [pscustomobject]@{ Name = 'Microsoft.AspNetCore.App'; Version = '9.0.99' }
                [pscustomobject]@{ Name = 'Microsoft.NETCore.App'; Version = 'invalid' }
                [pscustomobject]@{ Name = 'Microsoft.NETCore.App'; Version = '8' }
            )
            $result = & $readinessModule { param($r, $f) Get-QuietLocalRuntimeVersion $r $f } $runtimes $Framework
            if ($null -eq $Expected) { $null -eq $result | Should -BeTrue } else { $result | Should -BeExactly $Expected }
        }

        It 'reads a channel from the releases index' {
            $result = & $readinessModule { Get-QuietChannelLatestSdk '9.0' }
            $result.Channel | Should -BeExactly '9.0'
            $result.LatestSdk | Should -BeExactly '9.0.300'
            $result.SupportPhase | Should -BeExactly 'active'
            $result.Queried | Should -BeExactly $true
        }

        It 'reports an absent channel as queried with no SDK' {
            $result = & $readinessModule { Get-QuietChannelLatestSdk '12.0' }
            $result.Channel | Should -BeExactly '12.0'
            $null -eq $result.LatestSdk | Should -BeTrue
            $null -eq $result.SupportPhase | Should -BeTrue
            $result.Queried | Should -BeExactly $true
        }

        It 'reports an unreachable releases index as not queried' {
            $world.Unreachable = @($releasesUri)
            $result = & $readinessModule { Get-QuietChannelLatestSdk '9.0' }
            $null -eq $result.LatestSdk | Should -BeTrue
            $result.Queried | Should -BeExactly $false
        }

        It 'reports an unreachable Crossgen2 index as not queried' {
            $world.Unreachable = @('https://api.nuget.org/v3-flatcontainer/microsoft.netcore.app.crossgen2.linux-x64/index.json')
            $result = & $readinessModule { Get-QuietCrossgen2Versions 'linux-x64' }
            $result.Rid | Should -BeExactly 'linux-x64'
            @($result.Versions).Count | Should -Be 0
            $result.Queried | Should -BeExactly $false
            $requests[0].TimeoutSec | Should -Be 15
        }

        It 'matches the runtime <Runtime> against <Versions> as <Expected>' -ForEach @(
            @{ Runtime = ''; Versions = @('', '9.0.1'); Expected = $false }
            @{ Runtime = $null; Versions = @(''); Expected = $false }
            @{ Runtime = '9.0.1'; Versions = @('9.0.0', '9.0.1'); Expected = $true }
            @{ Runtime = '9.0.1'; Versions = @('9.0.1.0'); Expected = $false }
            @{ Runtime = '11.0.0-RC.1'; Versions = @('11.0.0-rc.1'); Expected = $false }
        ) {
            & $readinessModule { param($v, $r) Test-QuietCrossgen2Match $v $r } $Versions $Runtime | Should -BeExactly $Expected
        }
    }
}
