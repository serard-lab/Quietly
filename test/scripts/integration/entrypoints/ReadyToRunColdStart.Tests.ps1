#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $scriptsRoot = Get-QuietTestScriptsRoot
    $workspace = [IO.Path]::Combine($TestDrive,'workspace')
    $fixtureScripts = [IO.Path]::Combine($workspace,'scripts')
    $fixtureLib = [IO.Path]::Combine($fixtureScripts,'lib')
    [void][IO.Directory]::CreateDirectory($fixtureLib)
    foreach ($script in 'New-IlCandidate.ps1','Invoke-ContainerColdStartWorker.ps1') {
        Copy-Item -LiteralPath ([IO.Path]::Combine($scriptsRoot,$script)) -Destination $fixtureScripts
    }
    foreach ($name in 'TextLines','WorkspaceLayout') { Copy-Item -LiteralPath ([IO.Path]::Combine($scriptsRoot,'lib',$name+'.psm1')) -Destination $fixtureLib }
    $candidateScript = [IO.Path]::Combine($fixtureScripts,'New-IlCandidate.ps1')
    $workerScript = [IO.Path]::Combine($fixtureScripts,'Invoke-ContainerColdStartWorker.ps1')
    $moduleName = 'Quietly'
    $moduleRelative = "src/Core/src/$moduleName"
    $baselineRoot = [IO.Path]::Combine($workspace,$moduleRelative)
    $baselineManifest = [IO.Path]::Combine($baselineRoot,$moduleName+'.psd1')
    $null = New-QuietTestFile $baselineManifest '@{}'
    $null = New-QuietTestFile ([IO.Path]::Combine($baselineRoot,'engine','Quietly.Engine.csproj')) '<Project />'
    foreach ($file in 'global.json','Directory.Build.props','Directory.Packages.props') {
        $null = New-QuietTestFile ([IO.Path]::Combine($workspace,$file)) $file
    }
    $null = New-QuietTestFile ([IO.Path]::Combine($baselineRoot,'lib/engine','build-manifest.json')) '{"ReadyToRunTargets":["linux-x64","linux-musl-arm64"]}'
    $baselineSlot = [IO.Path]::Combine($baselineRoot,'lib/engine','linux-musl-arm64')
    $null = New-QuietTestFile ([IO.Path]::Combine($baselineSlot,'precompiled.txt')) 'precompiled'
    Copy-Item -LiteralPath ([IO.Path]::Combine($PSScriptRoot,'..','..','support','ReadyToRunColdStart.Common.psm1')) -Destination ([IO.Path]::Combine($fixtureLib,'Common.psm1'))
}

Describe 'New-IlCandidate.ps1' {
    BeforeAll {
        $script:snapshot={ (Get-ChildItem -LiteralPath $baselineRoot -Recurse -File|Sort-Object FullName|ForEach-Object {[IO.Path]::GetRelativePath($baselineRoot,$_.FullName)+'='+(Get-FileHash -LiteralPath $_.FullName).Hash}) -join "`n" }
        $script:readJson={ param([string[]]$Path) Get-Content -LiteralPath ([IO.Path]::Combine($Path)) -Raw -Encoding utf8|ConvertFrom-Json }
        $script:il=[IO.Path]::Combine($workspace,'artifacts','ci-build-baseline','linux-musl-arm64')
        $null=New-QuietTestFile ([IO.Path]::Combine($script:il,'il.txt')) 'shared il'
        $script:slotManifest={ param([string]$Path,[hashtable]$Change=@{})
            $manifest=@{Configuration='Release';RuntimeIdentifier='linux-musl-arm64';ReadyToRun=$true}
            foreach($key in $Change.Keys){$manifest[$key]=$Change[$key]}
            $null=New-QuietTestFile ([IO.Path]::Combine($Path,'build-manifest.json')) ($manifest|ConvertTo-Json)
        }
        $script:newCandidate={ param([string]$Name,[string[]]$Extra=@())
            $destination=[IO.Path]::Combine($TestDrive,$Name)
            [pscustomobject]@{Destination=$destination;Module=[IO.Path]::Combine($destination,$moduleRelative)
                Run=Invoke-QuietTestScript -ScriptPath $candidateScript -ArgumentList (@('-WorkspaceRoot',$workspace,'-CandidateRoot',$destination,'-RuntimeIdentifier','linux-musl-arm64')+$Extra)}
        }
    }
    BeforeEach {
        & $script:slotManifest $baselineSlot
        & $script:slotManifest $script:il @{ReadyToRun=$false}
    }

    It 'publishes the slot of the requested RID as IL in the copy and leaves the precompiled baseline untouched' {
        $before=& $script:snapshot
        $candidate=& $script:newCandidate 'candidate'
        $candidate.Run.ExitCode | Should -Be 0 -Because ($candidate.Run.Output+$candidate.Run.Error)
        $candidate.Run.Output.Trim() | Should -BeExactly ([IO.Path]::Combine($candidate.Module,$moduleName+'.psd1'))
        $slot=[IO.Path]::Combine($candidate.Module,'lib/engine/linux-musl-arm64')
        $publish=& $script:readJson $slot,'publish.json'
        $publish.Arguments[1] | Should -BeExactly ([IO.Path]::Combine($candidate.Destination,"$moduleRelative/engine/Quietly.Engine.csproj"))
        $publish.Arguments[3] | Should -BeExactly 'net11.0'
        $publish.Arguments | Should -Contain '-p:PlatformTarget=ARM64'
        $publish.Arguments | Should -Contain '-p:PublishReadyToRun=false'
        (& $script:readJson $slot,'build-manifest.json').ReadyToRun | Should -BeFalse
        [IO.Path]::Combine($slot,'precompiled.txt') | Should -Not -Exist -Because 'no precompiled file stays beside the IL ones'
        (& $script:readJson $candidate.Module,'lib/engine/build-manifest.json').ReadyToRunTargets -join ',' | Should -BeExactly 'linux-x64' -Because 'the loader falls back to the portable IL engine for this RID only'
        [IO.Path]::Combine($candidate.Destination,'global.json') | Should -Exist
        & $script:snapshot | Should -BeExactly $before
    }

    It 'takes the IL slot of the shared build without compiling or changing the checkout' {
        $before=& $script:snapshot
        $candidate=& $script:newCandidate 'shared' @('-SharedBuild')
        $candidate.Run.ExitCode | Should -Be 0 -Because ($candidate.Run.Output+$candidate.Run.Error)
        $candidate.Run.Output.Trim() | Should -BeExactly ([IO.Path]::Combine($candidate.Module,$moduleName+'.psd1'))
        $slot=[IO.Path]::Combine($candidate.Module,'lib/engine/linux-musl-arm64')
        (Get-ChildItem -LiteralPath $slot -File|Sort-Object Name).Name -join ',' | Should -BeExactly 'build-manifest.json,il.txt'
        (& $script:readJson $candidate.Module,'lib/engine/build-manifest.json').ReadyToRunTargets -join ',' | Should -BeExactly 'linux-x64'
        & $script:snapshot | Should -BeExactly $before
    }

    It 'refuses <Label> and creates nothing' -ForEach @(
        @{Label='an IL baseline slot';Baseline=@{ReadyToRun=$false};Shared=@{};Expected='IlCandidateBaselineNotReadyToRun: linux-musl-arm64'}
        @{Label='a baseline slot of another RID';Baseline=@{RuntimeIdentifier='linux-arm64'};Shared=@{};Expected='IlCandidateBaselineNotReadyToRun: linux-musl-arm64'}
        @{Label='a baseline of another configuration';Baseline=@{Configuration='Debug'};Shared=@{};Expected='IlCandidateBaselineNotReadyToRun: linux-musl-arm64'}
        @{Label='a precompiled shared slot';Baseline=@{};Shared=@{ReadyToRun=$true};Expected='IlCandidateSharedBuildInvalid: linux-musl-arm64'}
        @{Label='a shared slot of another RID';Baseline=@{};Shared=@{ReadyToRun=$false;RuntimeIdentifier='linux-arm64'};Expected='IlCandidateSharedBuildInvalid: linux-musl-arm64'}
        @{Label='a shared slot of another configuration';Baseline=@{};Shared=@{ReadyToRun=$false;Configuration='Debug'};Expected='IlCandidateSharedBuildInvalid: linux-musl-arm64'}
    ) {
        & $script:slotManifest $baselineSlot $Baseline
        if($Shared.Count){& $script:slotManifest $script:il $Shared}
        $candidate=& $script:newCandidate ('refused-'+[guid]::NewGuid().ToString('N')) @('-SharedBuild')
        $candidate.Run.ExitCode | Should -Not -Be 0
        $candidate.Run.Error | Should -Match ([regex]::Escape($Expected))
        $candidate.Destination | Should -Not -Exist
    }

    It 'refuses a baseline whose portable manifest does not route the RID to its slot' {
        $portable=[IO.Path]::Combine($baselineRoot,'lib/engine/build-manifest.json')
        $kept=[IO.File]::ReadAllText($portable)
        try{
            [IO.File]::WriteAllText($portable,'{"ReadyToRunTargets":["linux-x64"]}')
            $candidate=& $script:newCandidate 'unrouted'
        }finally{[IO.File]::WriteAllText($portable,$kept)}
        $candidate.Run.ExitCode | Should -Not -Be 0
        $candidate.Run.Error | Should -Match 'IlCandidateBaselineNotReadyToRun: linux-musl-arm64'
        $candidate.Destination | Should -Not -Exist
    }

    It 'previews without creating the destination' {
        $candidate=& $script:newCandidate 'preview' @('-WhatIf')
        $candidate.Run.ExitCode | Should -Be 0 -Because $candidate.Run.Error
        $candidate.Destination | Should -Not -Exist
    }
}

Describe 'Invoke-ContainerColdStartWorker.ps1' {
    It 'passes staged module paths and the expected A/A setting when direct A/B is <Direct>' -ForEach @(
        @{ Direct = $false }
        @{ Direct = $true }
    ) {
        $candidateManifest = [IO.Path]::Combine($TestDrive,'prebuilt',$moduleName+'.psd1')
        $null = New-QuietTestFile $candidateManifest '@{}'
        $runDirectory = [IO.Path]::Combine($workspace,"run-$Direct")
        [void][IO.Directory]::CreateDirectory($runDirectory)
        $arguments = @(
            '-WorkspaceRoot',$workspace,'-RunDirectory',$runDirectory,'-Image','fixture','-Platform','alpine',
            '-CandidateModule',$candidateManifest,'-ExpectedRuntimeIdentifier','linux-musl-arm64','-ContainerRuntime','docker'
        )
        if ($Direct) { $arguments += '-SkipAaControl' }
        $run = Invoke-QuietTestScript -ScriptPath $workerScript -ArgumentList $arguments -Environment @{
            FIXTURE_COLDSTART_RUN = [IO.Path]::GetFileName($runDirectory); FIXTURE_COLDSTART_DIRECT = [string]$Direct
        }
        $summary = Get-Content -LiteralPath ([IO.Path]::Combine($runDirectory,'summary.json')) -Raw -Encoding utf8 | ConvertFrom-Json
        $run.ExitCode | Should -Be 0 -Because ($summary.State.Error+$run.Error)
        $summary.State.State | Should -BeExactly 'Success'
        $summary.State.ReportFile | Should -BeExactly 'ab-fixture.json'
    }

    It 'fails a nonzero direct A/B guest exit with report present <HasReport>' -ForEach @(
        @{ HasReport = $false }
        @{ HasReport = $true }
    ) {
        $candidateManifest = New-QuietTestFile ([IO.Path]::Combine($TestDrive,'failure-candidate',$moduleName+'.psd1')) '@{}'
        $runDirectory = [IO.Path]::Combine($workspace,"failed-$HasReport")
        [void][IO.Directory]::CreateDirectory($runDirectory)
        $run = Invoke-QuietTestScript -ScriptPath $workerScript -ArgumentList @(
            '-WorkspaceRoot',$workspace,'-RunDirectory',$runDirectory,'-Image','fixture','-Platform','alpine',
            '-CandidateModule',$candidateManifest,'-ExpectedRuntimeIdentifier','linux-musl-arm64','-ContainerRuntime','docker','-SkipAaControl'
        ) -Environment @{
            FIXTURE_COLDSTART_RUN = [IO.Path]::GetFileName($runDirectory); FIXTURE_COLDSTART_DIRECT = 'True'
            FIXTURE_COLDSTART_EXIT = '1'; FIXTURE_COLDSTART_REPORT = [string]$HasReport
        }
        $summary = Get-Content -LiteralPath ([IO.Path]::Combine($runDirectory,'summary.json')) -Raw -Encoding utf8 | ConvertFrom-Json
        $run.ExitCode | Should -Be 1
        $summary.State.State | Should -BeExactly 'Crash'
        $summary.State.Error | Should -Match 'GuestColdStartFailed: exit=1'
    }
}
