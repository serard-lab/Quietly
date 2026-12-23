#requires -Version 7.7
Set-StrictMode -Version Latest
# Build-Workspace.ps1 on a copied scripts folder whose Common and WorkspacePublication libraries are stubs: each native
# call, publication, manifest and runtime check is appended to FIXTURE_LOG, and no dotnet process starts.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $source=Get-QuietTestScriptsRoot
    $allRids=@('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')
    $engine='src/Core/src/Quietly/engine/Quietly.Engine.csproj'
    $gitProject='src/Git/src/Quietly.Git/engine/Git.csproj'
    $testProject='src/Git/test/Quietly.Git.Tests/parser-tests/GitTests.csproj'
    $common=@'
function Write-QuietFixtureCall { param([string]$Kind,$Value) [IO.File]::AppendAllText($env:FIXTURE_LOG,(@{Kind=$Kind;Value=$Value}|ConvertTo-Json -Compress -Depth 6)+"`n") }
function Get-QuietWorkspaceBuildSelection { param($WorkspaceRoot,$Suite) @('Quietly','Quietly.Git','Quietly.Git.Tests') }
function Get-QuietWorkspaceBuildProjects {
    param($WorkspaceRoot)
    [pscustomobject]@{Package='Quietly';Project='src/Core/src/Quietly/engine/Quietly.Engine.csproj';Output='src/Core/src/Quietly/lib/engine';TargetFramework='net11.0'}
    [pscustomobject]@{Package='Quietly.Git';Project='src/Git/src/Quietly.Git/engine/Git.csproj';Output='src/Git/src/Quietly.Git/lib';TargetFramework='net11.0'}
    [pscustomobject]@{Package='Quietly.Git.Tests';Project='src/Git/test/Quietly.Git.Tests/parser-tests/GitTests.csproj';Output='src/Git/test/Quietly.Git.Tests/lib/parser-tests';TargetFramework='net11.0'}
}
function Get-QuietWorkspaceProjects {
    param($WorkspaceRoot)
    foreach($group in 'Core','Git'){$name=if($group -ceq 'Core'){'Quietly'}else{"Quietly.$group"};[pscustomobject]@{Name=$name;Path="src/$group/src/$name";IsTest=$false}}
    [pscustomobject]@{Name='Quietly.Git.Tests';Path='src/Git/test/Quietly.Git.Tests';IsTest=$true}
}
function Get-QuietReadyToRunTargets { param($WorkspaceRoot) if($env:FIXTURE_HOST_TARGETS){$env:FIXTURE_HOST_TARGETS.Split(',')}else{'win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64'} }
function Get-QuietProjectAssembly { param($WorkspaceRoot,$Project) [pscustomobject]@{Assembly=[IO.Path]::GetFileNameWithoutExtension($Project)+'.dll';Executable=$Project -clike '*Quietly.Engine.csproj'} }
function Assert-QuietPtyPublications { param($WorkspaceRoot) Write-QuietFixtureCall 'pty' $null }
function Get-QuietBinaryInputs { param($WorkspaceRoot,$Project) ,@(@{Path='fixture';SHA256='fixture'}) }
function Get-QuietRuntimeTargets { param($WorkspaceRoot) foreach($rid in 'win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64'){[pscustomobject]@{Rid=$rid;PlatformTarget=$(if($rid.EndsWith('arm64')){'ARM64'}else{'x64'})}} }
function Assert-QuietRuntimePublication { param($Directory,$Target,$Assembly='Quietly.Engine.dll',[switch]$Library) Write-QuietFixtureCall $(if($Library){'library'}else{'runtime'}) @{Rid=$Target.Rid;Assembly=$Assembly} }
function Write-QuietBuildManifest {
    param($WorkspaceRoot,$Project,$Output,$Inputs,$Configuration,$RuntimeIdentifier,$PlatformTarget,[switch]$ReadyToRun,$ReadyToRunTargets)
    Write-QuietFixtureCall 'manifest' @{Output=$Output;Configuration=$Configuration;Rid=$RuntimeIdentifier;ReadyToRun=[bool]$ReadyToRun;Targets=@($ReadyToRunTargets)}
}
function Invoke-WorkspaceNative {
    param($FilePath,$Arguments,$WorkingDirectory)
    Write-QuietFixtureCall 'native' @($Arguments)
    if($env:FIXTURE_FAIL_BUILD -and $Arguments[0] -ceq 'build'){throw 'FixtureSolutionBuildFailed'}
    if($env:FIXTURE_FAIL_RESTORE -and $Arguments[0] -ceq 'restore'){throw 'FixtureRestoreFailed'}
}
function Test-QuietBuildManifest {
    param($WorkspaceRoot,$Output)
    if($env:FIXTURE_STALE -and $Output -like $env:FIXTURE_STALE){throw 'FixtureManifestStale'}
    $targets=if($env:FIXTURE_UNLISTED -and $Output -like $env:FIXTURE_UNLISTED){@()}else{@('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')}
    [pscustomobject]@{Configuration='Release';ReadyToRun=$false;ReadyToRunTargets=$targets}
}
'@
    $publication='function Invoke-WorkspacePublication { param($Arguments,$WorkspaceRoot) Write-QuietFixtureCall ''publish'' @($Arguments) }'
    $cache='function Test-QuietReusableBuild { param($WorkspaceRoot,$Modules,$Configuration,$RuntimeIdentifier,$ReadyToRunRuntimeIdentifier) [bool]$env:FIXTURE_REUSE }'
    $runner=@'
param([string]$Entry,[string]$Arguments)
$splat=$Arguments|ConvertFrom-Json -AsHashtable
& $Entry @splat
'@
    $newCase={
        $case=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $scripts=[IO.Path]::Combine($case,'scripts')
        $checkout=[IO.Path]::Combine($case,'checkout')
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($scripts,'lib'))
        $null=[IO.Directory]::CreateDirectory($checkout)
        Copy-Item -LiteralPath ([IO.Path]::Combine($source,'Build-Workspace.ps1')) -Destination $scripts
        foreach($name in 'WorkspaceLayout.psm1','TextLines.psm1'){Copy-Item -LiteralPath ([IO.Path]::Combine($source,'lib',$name)) -Destination ([IO.Path]::Combine($scripts,'lib'))}
        foreach($entry in @{'lib/Common.psm1'=$common;'lib/WorkspacePublication.psm1'=$publication;'lib/CompanionBuildCache.psm1'=$cache;'run.ps1'=$runner}.GetEnumerator()){
            [IO.File]::WriteAllText([IO.Path]::Combine($scripts,$entry.Key),$entry.Value,[Text.UTF8Encoding]::new($false))
        }
        [IO.File]::WriteAllText([IO.Path]::Combine($checkout,'Quietly.slnx'),"<Solution><Project Path=`"$engine`" /><Project Path=`"$gitProject`" /><Project Path=`"$testProject`" /></Solution>",[Text.UTF8Encoding]::new($false))
        [pscustomobject]@{Scripts=$scripts;Checkout=$checkout;Log=[IO.Path]::Combine($case,'calls.log')}
    }
    $build={
        param($Case,[hashtable]$Arguments=@{},[hashtable]$Environment=@{})
        $Arguments.WorkspaceRoot=$Case.Checkout
        $Environment.NO_COLOR='1';$Environment.FIXTURE_LOG=$Case.Log
        $json=$Arguments|ConvertTo-Json -Compress
        Invoke-QuietTestScript -ScriptPath ([IO.Path]::Combine($Case.Scripts,'run.ps1')) -ArgumentList @([IO.Path]::Combine($Case.Scripts,'Build-Workspace.ps1'),$json) -Environment $Environment -TimeoutSeconds 120
    }
    $calls={param($Case) if([IO.File]::Exists($Case.Log)){@([IO.File]::ReadAllLines($Case.Log)|ForEach-Object {$_|ConvertFrom-Json})}else{@()}}
    $optionOf={param($Arguments,[string]$Name) $Arguments[[Array]::IndexOf($Arguments,$Name)+1]}
}

Describe 'Build-Workspace.ps1' {
    It 'compiles once and precompiles exactly <Label>' -ForEach @(
        @{Label='nothing with NoReadyToRun';Arguments=@{NoReadyToRun=$true};Selected=@()}
        @{Label='every RID by default';Arguments=@{};Selected=@('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')}
        @{Label='every RID with the explicit switch';Arguments=@{ReadyToRun=$true};Selected=@('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')}
        @{Label='one RID';Arguments=@{ReadyToRunRuntimeIdentifier=@('linux-x64')};Selected=@('linux-x64')}
        @{Label='two RIDs of different families';Arguments=@{ReadyToRun=$true;ReadyToRunRuntimeIdentifier=@('win-arm64','linux-musl-x64')};Selected=@('win-arm64','linux-musl-x64')}
    ) {
        $case=& $newCase
        $result=& $build $case $Arguments.Clone()
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $log=& $calls $case
        $native=@($log|Where-Object Kind -CEQ 'native')
        $native.Count|Should -Be 1
        @($native[0].Value)|Should -Be @('build',[IO.Path]::Combine($case.Checkout,'Quietly.slnx'),'-c','Release','--nologo')
        $published=@($log|Where-Object Kind -CEQ 'publish'|ForEach-Object {,@($_.Value)})
        $portable=@($published|Where-Object {$_ -contains '--no-build'})
        $portable.Count|Should -Be 3 -Because 'each declared distribution is copied once from the solution outputs'
        foreach($project in $engine,$gitProject,$testProject){
            @($portable|Where-Object {[IO.Path]::GetFullPath($_[1]) -ceq [IO.Path]::GetFullPath([IO.Path]::Combine($case.Checkout,$project)) -and (& $optionOf $_ '-f') -ceq 'net11.0'}).Count|Should -Be 1
        }
        $precompiled=@($published|Where-Object {$_ -contains '-p:PublishReadyToRun=true'})
        $precompiled.Count|Should -Be (2*$Selected.Count) -Because 'each selected RID gets one engine and one slot of the shipped library, and none for a test runner'
        foreach($command in $precompiled){
            (& $optionOf $command '-r')|Should -BeIn $Selected
            (& $optionOf $command '-c')|Should -BeExactly 'Release'
            (& $optionOf $command '-f')|Should -BeExactly 'net11.0'
        }
        @($precompiled|Where-Object {[IO.Path]::GetFullPath($_[1]) -ceq [IO.Path]::GetFullPath([IO.Path]::Combine($case.Checkout,$testProject))})|Should -BeNullOrEmpty
        $slots=@($precompiled|Where-Object {[IO.Path]::GetFullPath($_[1]) -ceq [IO.Path]::GetFullPath([IO.Path]::Combine($case.Checkout,$gitProject))})
        @($slots|ForEach-Object {& $optionOf $_ '-o'})|Should -Be @($Selected|ForEach-Object {[IO.Path]::Combine($case.Checkout,'src/Git/src/Quietly.Git/lib/'+$_)})
        $engines=@($published|Where-Object {$_ -notcontains '--no-build' -and [IO.Path]::GetFullPath($_[1]) -ceq [IO.Path]::GetFullPath([IO.Path]::Combine($case.Checkout,$engine))})
        @($engines|ForEach-Object {& $optionOf $_ '-r'})|Should -Be $allRids
        @($engines|ForEach-Object {& $optionOf $_ '-f'}|Select-Object -Unique)|Should -Be @('net11.0')
        @($engines|Where-Object {$_ -contains '-p:PublishReadyToRun=true'}|ForEach-Object {& $optionOf $_ '-r'})|Should -Be $Selected
        @($log|Where-Object Kind -CEQ 'runtime'|ForEach-Object {$_.Value.Rid})|Should -Be $allRids
        @($log|Where-Object Kind -CEQ 'library'|ForEach-Object {$_.Value.Rid})|Should -Be $Selected
        @($log|Where-Object Kind -CEQ 'library'|ForEach-Object {$_.Value.Assembly}|Select-Object -Unique)|Should -Be @($(if($Selected.Count){'Git.dll'}))
        $manifests=@($log|Where-Object Kind -CEQ 'manifest'|ForEach-Object {$_.Value})
        @(@($manifests|Where-Object Output -CEQ 'src/Core/src/Quietly/lib/engine')[0].Targets)|Should -Be $Selected
        @(@($manifests|Where-Object Output -CEQ 'src/Git/src/Quietly.Git/lib')[0].Targets)|Should -Be $Selected
        @(@($manifests|Where-Object Output -CEQ 'src/Git/test/Quietly.Git.Tests/lib/parser-tests')[0].Targets)|Should -BeNullOrEmpty -Because 'a test runner is never precompiled'
        @($manifests|Where-Object {$_.Output -like 'src/Git/src/Quietly.Git/lib/*'}|ForEach-Object {'{0}={1}' -f $_.Rid,$_.ReadyToRun})|Should -Be @($Selected|ForEach-Object {$_+'=True'})
    }

    It 'precompiles by default only the published RIDs this host can compile, and honours an explicit list' {
        $case=& $newCase
        $result=& $build $case @{RuntimeIdentifier=@('win-x64','linux-x64','linux-arm64')} @{FIXTURE_HOST_TARGETS='linux-x64,linux-arm64,linux-musl-x64,linux-musl-arm64'}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $precompiled=@(& $calls $case|Where-Object Kind -CEQ 'publish'|ForEach-Object {,@($_.Value)}|Where-Object {$_ -contains '-p:PublishReadyToRun=true'})
        @($precompiled|ForEach-Object {& $optionOf $_ '-r'}|Select-Object -Unique)|Should -Be @('linux-x64','linux-arm64') -Because 'a Linux host cannot compile Windows targets, and a RID that is not published is never precompiled'
        $case=& $newCase
        $result=& $build $case @{ReadyToRunRuntimeIdentifier=@('win-arm64')} @{FIXTURE_HOST_TARGETS='linux-x64'}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        @(& $calls $case|Where-Object Kind -CEQ 'publish'|ForEach-Object {,@($_.Value)}|Where-Object {$_ -contains '-p:PublishReadyToRun=true'}|ForEach-Object {& $optionOf $_ '-r'}|Select-Object -Unique)|Should -Be @('win-arm64')
    }

    It 'republishes a valid portable build whose manifest does not name every requested slot' {
        $case=& $newCase
        $result=& $build $case @{ReuseVerifiedBuild=$true} @{FIXTURE_UNLISTED='src/Git/src/Quietly.Git/lib'}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $published=@(& $calls $case|Where-Object Kind -CEQ 'publish'|ForEach-Object {,@($_.Value)}|Where-Object {$_ -contains '--no-build'})
        @($published|ForEach-Object {[IO.Path]::GetFullPath($_[1])})|Should -Be @([IO.Path]::GetFullPath([IO.Path]::Combine($case.Checkout,$gitProject))) -Because 'only the shipped portable build with an incomplete slot list is stale; a test runner names no slot'
    }

    It 'restores the whole selection once and stops when the verified build is complete' {
        $case=& $newCase
        $result=& $build $case @{ReuseVerifiedBuild=$true} @{FIXTURE_REUSE='1'}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $log=& $calls $case
        $native=@($log|Where-Object Kind -CEQ 'native')
        $native.Count|Should -Be 1
        @($native[0].Value)|Should -Be @('restore',[IO.Path]::Combine($case.Checkout,'Quietly.slnx'),'-p:Configuration=Release','--nologo')
        @($log|Where-Object Kind -CEQ 'publish')|Should -BeNullOrEmpty
    }

    It 'restores the whole selection, then builds and republishes only the stale distribution' {
        $case=& $newCase
        $result=& $build $case @{ReuseVerifiedBuild=$true} @{FIXTURE_STALE='*Quietly.Git/lib'}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $log=& $calls $case
        $native=@($log|Where-Object Kind -CEQ 'native')
        @($native|ForEach-Object {@($_.Value)[0]})|Should -Be @('restore','build')
        @($native[0].Value)[1]|Should -BeExactly ([IO.Path]::Combine($case.Checkout,'Quietly.slnx')) -Because 'binary caches carry no project.assets.json'
        $stale=[xml][IO.File]::ReadAllText(@($native[1].Value)[1])
        @($stale.SelectNodes('//Project')|ForEach-Object {$_.GetAttribute('Path')})|Should -Be @([IO.Path]::GetFullPath($gitProject,$case.Checkout))
        $published=@($log|Where-Object Kind -CEQ 'publish'|ForEach-Object {,@($_.Value)}|Where-Object {$_ -contains '--no-build'})
        $published.Count|Should -Be 1
        [IO.Path]::GetFullPath($published[0][1])|Should -BeExactly ([IO.Path]::GetFullPath([IO.Path]::Combine($case.Checkout,$gitProject)))
    }

    It 'stops at a failed restore before any build' {
        $case=& $newCase
        $result=& $build $case @{ReuseVerifiedBuild=$true} @{FIXTURE_FAIL_RESTORE='1';FIXTURE_STALE='*'}
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'FixtureRestoreFailed'
        @(& $calls $case|Where-Object {$_.Kind -ceq 'native' -and @($_.Value)[0] -ceq 'build'})|Should -BeNullOrEmpty
    }

    It 'invokes no tool under WhatIf' {
        $case=& $newCase
        $result=& $build $case @{WhatIf=$true}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        @(& $calls $case).Count|Should -Be 0
    }

    It 'builds only the solution with SolutionOnly' {
        $case=& $newCase
        $result=& $build $case @{SolutionOnly=$true}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $log=& $calls $case
        $log.Count|Should -Be 1
        $log[0].Kind|Should -BeExactly 'native'
        $log[0].Value[0]|Should -BeExactly 'build'
    }

    It 'stops after a failed solution build' {
        $case=& $newCase
        $result=& $build $case @{} @{FIXTURE_FAIL_BUILD='1'}
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'FixtureSolutionBuildFailed'
        @(& $calls $case|Where-Object Kind -CNE 'pty').Count|Should -Be 1
    }

    It 'publishes an IL baseline beside each precompiled engine' {
        $case=& $newCase
        $result=& $build $case @{ReadyToRun=$true;ReadyToRunRuntimeIdentifier=@('linux-x64');ReadyToRunBaselineDirectory='artifacts/r2r-baseline'}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $baseline=@(& $calls $case|Where-Object Kind -CEQ 'publish'|ForEach-Object {,@($_.Value)}|Where-Object {(& $optionOf $_ '-o') -like '*r2r-baseline*'})
        $baseline.Count|Should -Be 1
        (& $optionOf $baseline[0] '-o')|Should -BeExactly ([IO.Path]::Combine($case.Checkout,'artifacts/r2r-baseline/linux-x64'))
        $baseline[0][-1]|Should -BeExactly '-p:PublishReadyToRun=false'
    }

    It 'refuses <Label>' -ForEach @(
        @{Label='a verified build with SolutionOnly';Arguments=@{RequireVerifiedBuild=$true;SolutionOnly=$true};Error='RequireVerifiedBuildIncompatibleOptions'}
        @{Label='a baseline with NoReadyToRun';Arguments=@{NoReadyToRun=$true;ReadyToRunBaselineDirectory='artifacts/base'};Error='ReadyToRunBaselineDirectoryInvalid'}
        @{Label='a baseline outside artifacts';Arguments=@{ReadyToRun=$true;ReadyToRunBaselineDirectory='base'};Error='ReadyToRunBaselineDirectoryInvalid'}
        @{Label='a baseline that climbs out';Arguments=@{ReadyToRun=$true;ReadyToRunBaselineDirectory='artifacts/../base'};Error='ReadyToRunBaselineDirectoryInvalid'}
        @{Label='a precompiled RID that is not published';Arguments=@{ReadyToRun=$true;RuntimeIdentifier=@('win-x64');ReadyToRunRuntimeIdentifier=@('linux-x64')};Error='ReadyToRunTargetNotPublished: linux-x64'}
        @{Label='precompiled RIDs with NoReadyToRun';Arguments=@{NoReadyToRun=$true;ReadyToRunRuntimeIdentifier=@('linux-x64')};Error='ReadyToRunSwitchConflict'}
        @{Label='ReadyToRun with NoReadyToRun';Arguments=@{ReadyToRun=$true;NoReadyToRun=$true};Error='ReadyToRunSwitchConflict'}
        @{Label='NoReadyToRun with SolutionOnly';Arguments=@{SolutionOnly=$true;NoReadyToRun=$true};Error='SolutionOnlyDoesNotPublishRuntimeTargets'}
        @{Label='ReadyToRun with SolutionOnly';Arguments=@{SolutionOnly=$true;ReadyToRun=$true};Error='SolutionOnlyDoesNotPublishRuntimeTargets'}
        @{Label='runtime targets with SolutionOnly';Arguments=@{SolutionOnly=$true;RuntimeIdentifier=@('win-x64')};Error='SolutionOnlyDoesNotPublishRuntimeTargets'}
        @{Label='a project outside the solution';Arguments=@{Project=@('src/Other/Other.csproj')};Error='WorkspaceRequestedProjectOutsideSelection: src/Other/Other.csproj'}
    ) {
        $case=& $newCase
        $result=& $build $case $Arguments
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match ([regex]::Escape($Error))
        @(& $calls $case|Where-Object Kind -CEQ 'native').Count|Should -Be 0
    }

    It 'refuses a baseline directory that already exists' {
        $case=& $newCase
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($case.Checkout,'artifacts','base'))
        $result=& $build $case @{ReadyToRun=$true;ReadyToRunBaselineDirectory='artifacts/base'}
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'ReadyToRunBaselineDirectoryExists'
    }
}
