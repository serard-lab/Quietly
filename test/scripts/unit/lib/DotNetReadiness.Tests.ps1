#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:readiness=Import-QuietTestLibrary -Name 'DotNetReadiness'
    # The checkout that owns the module under test supplies the process helper, as in production.
    $script:checkout=[IO.Path]::GetFullPath([IO.Path]::Combine((Split-Path $script:readiness.Path -Parent),'..','..'))
    & $script:readiness {param($root) Import-Module ([IO.Path]::Combine($root,'scripts','lib','Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop} $script:checkout
    $script:sdkFiles={
        param([string]$Version)
        @(foreach($rid in 'linux-x64','win-x64'){
            $extension=if($rid.StartsWith('win-')){'zip'}else{'tar.gz'}
            @{rid=$rid;name="dotnet-sdk-$rid.$extension";url="https://builds.dotnet.microsoft.com/dotnet/Sdk/$Version/dotnet-sdk-$Version-$rid.$extension";hash=('a'*128)}
            @{rid=$rid;name="dotnet-sdk-$rid.$extension.sha512";url="https://builds.dotnet.microsoft.com/dotnet/Sdk/$Version/x.sha512";hash=('a'*128)}
        })
    }
    $script:newMetadata={
        [ordered]@{'channel-version'='11.0';releases=@(
            [ordered]@{'release-version'='11.0.1';'release-date'='2026-11-11';sdks=@(@{version='11.0.101';files=(& $script:sdkFiles '11.0.101')},@{version='11.0.100';files=(& $script:sdkFiles '11.0.100')});runtime=@{version='11.0.1';files=@(@{rid='linux-x64';name='dotnet-runtime-linux-x64.tar.gz'})}}
            [ordered]@{'release-version'='11.0.2-preview.1';'release-date'='2026-12-01';sdk=@{version='11.0.200-preview.1';files=(& $script:sdkFiles '11.0.200-preview.1')};runtime=@{version='11.0.2-preview.1';files=@()}}
            [ordered]@{'release-version'='10.0.9';'release-date'='2026-10-01';sdks=@(@{version='10.0.300';files=@()})}
        )}
    }
    $script:index=([ordered]@{schemaVersion=2;manifests=@(
        @{digest='sha256:'+('1'*64);platform=@{os='linux';architecture='amd64'}}
        @{digest='sha256:'+('2'*64);platform=@{os='linux';architecture='arm64'}}
    )}|ConvertTo-Json -Depth 5)
    $script:whatIfText={
        param([scriptblock]$Action)
        $transcript=[IO.Path]::Combine($TestDrive,'whatif-'+[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=& $Action}finally{$null=Stop-Transcript}
        [IO.File]::ReadAllText($transcript)
    }
}

Describe 'Get-DotNetSdkRelease' {
    BeforeEach {
        $script:metadata=& $script:newMetadata
        $script:status=200
        Mock Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness {[pscustomobject]@{StatusCode=$script:status;Body=($script:metadata|ConvertTo-Json -Depth 10);Digest=$null}}
    }

    It 'selects the highest stable SDK of the channel with its runtime' {
        $release=Get-DotNetSdkRelease -Channel '11.0' -Confirm:$false
        $release.Version|Should -BeExactly '11.0.101'
        $release.RuntimeVersion|Should -BeExactly '11.0.1'
        $release.ReleaseDate|Should -BeExactly '2026-11-11'
        Should -Invoke Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness -Exactly 1 -ParameterFilter {$Uri.OriginalString -ceq 'https://builds.dotnet.microsoft.com/dotnet/release-metadata/11.0/releases.json'}
    }

    It 'reads the 11.0 channel by default' {
        $null=Get-DotNetSdkRelease -Confirm:$false
        Should -Invoke Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness -Exactly 1 -ParameterFilter {$Uri.OriginalString -ceq 'https://builds.dotnet.microsoft.com/dotnet/release-metadata/11.0/releases.json'}
    }

    It 'keeps only the requested SDK of a release that also lists a single sdk entry' {
        $script:metadata.releases[0]['sdk']=@{version='11.0.101';files=(& $script:sdkFiles '11.0.101')}
        (Get-DotNetSdkRelease -Channel '11.0' -Version '11.0.100' -Confirm:$false).Version|Should -BeExactly '11.0.100'
    }

    It 'names the channel and the operation under WhatIf' {
        $text=& $script:whatIfText {Get-DotNetSdkRelease -Channel '11.0' -WhatIf}
        $text|Should -Match ([regex]::Escape('"Read official SDK release metadata" on target ".NET 11.0"'))
    }

    It 'ignores an SDK of another channel listed in the metadata, even a higher one' {
        $script:metadata.releases[2].sdks[0].version='12.0.100'
        (Get-DotNetSdkRelease -Channel '11.0' -Confirm:$false).Version|Should -BeExactly '11.0.101'
    }

    It 'orders prereleases semantically with Preleases' {
        (Get-DotNetSdkRelease -Channel '11.0' -Preleases -Confirm:$false).Version|Should -BeExactly '11.0.200-preview.1'
    }

    It 'resolves an exact SDK version, including one listed under a single sdk entry' {
        (Get-DotNetSdkRelease -Channel '11.0' -Version '11.0.100' -Confirm:$false).Version|Should -BeExactly '11.0.100'
        (Get-DotNetSdkRelease -Channel '11.0' -Version '11.0.200-preview.1' -Preleases -Confirm:$false).RuntimeVersion|Should -BeExactly '11.0.2-preview.1'
    }

    It 'rejects <Case> before any request' -ForEach @(
        @{Case='a version of another channel';Arguments=@{Channel='11.0';Version='10.0.300'}}
        @{Case='a prerelease without Preleases';Arguments=@{Channel='11.0';Version='11.0.200-preview.1'}}
    ) {
        {Get-DotNetSdkRelease @Arguments -Confirm:$false}|Should -Throw -ExpectedMessage 'Version must belong to Channel and satisfy the prerelease policy.'
        Should -Invoke Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness -Exactly 0
    }

    It 'rejects an unpublished version, a failed request and foreign metadata' {
        {Get-DotNetSdkRelease -Channel '11.0' -Version '11.0.102' -Confirm:$false}|Should -Throw -ExpectedMessage 'No published SDK satisfies the requested version policy.'
        $script:metadata['channel-version']='10.0'
        {Get-DotNetSdkRelease -Channel '11.0' -Confirm:$false}|Should -Throw -ExpectedMessage 'Invalid release metadata channel or releases.'
        $script:status=503
        {Get-DotNetSdkRelease -Channel '11.0' -Confirm:$false}|Should -Throw -ExpectedMessage 'Release metadata returned HTTP 503.'
    }

    It 'rejects an SDK entry without a files array' {
        $script:metadata.releases[0].sdks[0].files='none'
        {Get-DotNetSdkRelease -Channel '11.0' -Confirm:$false}|Should -Throw -ExpectedMessage 'Invalid SDK files.'
    }

    It 'sends no request under WhatIf' {
        Get-DotNetSdkRelease -WhatIf|Should -BeNullOrEmpty
        Should -Invoke Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness -Exactly 0
    }
}

Describe 'Get-DotNetRuntimeRelease' {
    BeforeEach {
        $script:metadata=& $script:newMetadata
        $script:status=200
        Mock Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness {[pscustomobject]@{StatusCode=$script:status;Body=($script:metadata|ConvertTo-Json -Depth 10);Digest=$null}}
    }

    It 'returns the archives of exactly one published runtime' {
        $runtime=Get-DotNetRuntimeRelease -Version '11.0.1' -Confirm:$false
        $runtime.Version|Should -BeExactly '11.0.1'
        $runtime.Files[0].name|Should -BeExactly 'dotnet-runtime-linux-x64.tar.gz'
        Should -Invoke Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness -Exactly 1 -ParameterFilter {$Uri.OriginalString -ceq 'https://builds.dotnet.microsoft.com/dotnet/release-metadata/11.0/releases.json'}
    }

    It 'names the runtime and the operation under WhatIf' {
        $text=& $script:whatIfText {Get-DotNetRuntimeRelease -Version '11.0.1' -WhatIf}
        $text|Should -Match ([regex]::Escape('"Read official runtime metadata" on target "11.0.1"'))
    }

    It 'requires Preleases for a prerelease runtime' {
        {Get-DotNetRuntimeRelease -Version '11.0.2-preview.1' -Confirm:$false}|Should -Throw -ExpectedMessage 'Prerelease runtime requires -Preleases.'
        (Get-DotNetRuntimeRelease -Version '11.0.2-preview.1' -Preleases -Confirm:$false).Version|Should -BeExactly '11.0.2-preview.1'
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='an unpublished runtime';Error='Runtime version must resolve to one published release.';Edit={$script:version='11.0.9'}}
        @{Case='a duplicated runtime';Error='Runtime version must resolve to one published release.';Edit={$script:metadata.releases[1].runtime.version='11.0.1'}}
        @{Case='metadata of another channel';Error='Runtime metadata channel mismatch.';Edit={$script:metadata['channel-version']='10.0'}}
        @{Case='a failed request';Error='Runtime metadata returned HTTP 404.';Edit={$script:status=404}}
    ) {
        $script:version='11.0.1'
        & $Edit
        {Get-DotNetRuntimeRelease -Version $script:version -Preleases -Confirm:$false}|Should -Throw -ExpectedMessage $Error
    }

    It 'sends no request under WhatIf' {
        Get-DotNetRuntimeRelease -Version '11.0.1' -WhatIf|Should -BeNullOrEmpty
        Should -Invoke Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness -Exactly 0
    }
}

Describe 'Get-DotNetReadiness' {
    BeforeEach {
        $script:metadata=& $script:newMetadata
        $script:responses=@{}
        $script:requests=[Collections.Generic.List[string]]::new()
        Mock Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness {
            param($Uri,$Method)
            $url=$Uri.OriginalString
            $script:requests.Add("$Method $url")
            if($script:responses.ContainsKey($url)){return $script:responses[$url]}
            if($url -like '*/releases.json'){return [pscustomobject]@{StatusCode=200;Body=($script:metadata|ConvertTo-Json -Depth 10);Digest=$null}}
            if($url -like 'https://mcr.microsoft.com/*'){return [pscustomobject]@{StatusCode=200;Body=$script:index;Digest='sha256:'+('c'*64)}}
            [pscustomobject]@{StatusCode=200;Body='';Digest=$null}
        }
        $script:local=@{
            Sdk=[pscustomobject]@{Success=$true;Records=@([pscustomobject]@{Name='SDK';Version='11.0.100'});Outcome='Success'}
            Runtime=[pscustomobject]@{Success=$true;Records=@([pscustomobject]@{Name='Microsoft.AspNetCore.App';Version='11.0.1'},[pscustomobject]@{Name='Microsoft.NETCore.App';Version='11.0.1'});Outcome='Success'}
            Selected=[pscustomobject]@{Success=$true;Records=@([pscustomobject]@{Name='SDK';Version='11.0.100'});Outcome='Success'}
        }
        Mock Get-DotNetReadinessLocal -ModuleName DotNetReadiness {$script:local}
        $project=[IO.Path]::Combine($TestDrive,'project-'+[guid]::NewGuid().ToString('N'),'src')
        $null=New-QuietTestFile ([IO.Path]::Combine((Split-Path $project -Parent),'global.json')) '{"sdk":{"version":"11.0.100"}}'
        [void][IO.Directory]::CreateDirectory($project)
        $script:select={param($Report,[string]$Category,[string]$Target) @($Report.Checks|Where-Object {$_.Category -ceq $Category -and (!$Target -or $_.Target -ceq $Target)})}
    }

    It 'is ready when the SDK, its archives, all images and the local host are available' {
        $report=Get-DotNetReadiness -Channel '11.0' -Rid 'linux-x64','win-x64','linux-x64' -ProjectPath $project -QuietCliRoot $script:checkout -Confirm:$false
        $report.SelectedSdk|Should -BeExactly '11.0.101'
        $report.PublicationReady|Should -BeTrue
        $report.LocalReady|Should -BeTrue
        $report.Ready|Should -BeTrue
        $report.GlobalJson|Should -BeExactly ([IO.Path]::Combine((Split-Path $project -Parent),'global.json'))
        @(& $script:select $report 'SdkArchive')|Should -HaveCount 2
        (& $script:select $report 'SdkArchive' 'win-x64')[0].Evidence|Should -BeExactly 'https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-win-x64.zip'
        @(& $script:select $report 'Image').Target|Should -Be @('mcr.microsoft.com/dotnet/sdk:11.0','mcr.microsoft.com/dotnet/runtime:11.0','mcr.microsoft.com/dotnet/aspnet:11.0','mcr.microsoft.com/dotnet/runtime-deps:11.0')
        $script:requests|Should -Contain 'HEAD https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-linux-x64.tar.gz'
        (& $script:select $report 'Publication')[0].Detail|Should -BeExactly 'SDK 11.0.101, released 2026-11-11.'
        (& $script:select $report 'LocalRuntime')[0].Detail|Should -BeExactly 'Microsoft.AspNetCore.App 11.0.1; Microsoft.NETCore.App 11.0.1'
        @((& $script:select $report 'Image').Detail|Sort-Object -Unique)|Should -BeExactly @('All requested platforms are present in the manifest.')
        $report.CheckedAtUtc|Should -Match '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00$'
        $report.Scope|Should -BeLike 'Availability only. Local checks accept eligible channel versions*'
    }

    It 'checks the host RID and the checkout above the module by default' {
        $rid=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        $report=Get-DotNetReadiness -Confirm:$false
        @(& $script:select $report 'SdkArchive').Target|Should -Be @($rid)
        Should -Invoke Get-DotNetReadinessLocal -ModuleName DotNetReadiness -Exactly 1 -ParameterFilter {$ProjectPath -ceq $script:checkout -and [IO.Path]::GetFullPath($QuietCliRoot) -ceq $script:checkout}
    }

    It 'uses the nearest global.json' {
        $nearest=New-QuietTestFile ([IO.Path]::Combine($project,'global.json')) '{"sdk":{"version":"11.0.100"}}'
        (Get-DotNetReadiness -Rid 'linux-x64' -ProjectPath $project -QuietCliRoot $script:checkout -Confirm:$false).GlobalJson|Should -BeExactly $nearest
    }

    It 'accepts the platform <Platform>' -ForEach @(@{Platform='linux/amd64'},@{Platform='linux/arm64'},@{Platform='windows/amd64'},@{Platform='windows/arm64'}) {
        (Get-DotNetReadiness -Rid 'linux-x64' -Platform $Platform -SkipLocal -Confirm:$false).RequestedPlatforms|Should -Be @($Platform)
    }

    It 'is not ready when only the publication is ready' {
        $report=Get-DotNetReadiness -Rid 'linux-x64' -SkipLocal -Confirm:$false
        $report.PublicationReady|Should -BeTrue
        $report.Ready|Should -BeFalse
    }

    It 'selects the SDK archive itself among other files of the RID' {
        $script:metadata.releases[0].sdks[0].files+=@{rid='linux-x64';name='dotnet-sdk-linux-x64.pkg';url='https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/x.pkg';hash=('a'*128)}
        # A second archive of the RID: the first one by name is the only one checked.
        $script:metadata.releases[0].sdks[0].files+=@{rid='linux-x64';name='dotnet-sdk-linux-x64.zip';url='https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/x.zip';hash=('a'*128)}
        (& $script:select (Get-DotNetReadiness -Rid 'linux-x64' -SkipLocal -Confirm:$false) 'SdkArchive' 'linux-x64')[0].Evidence|Should -BeExactly 'https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-linux-x64.tar.gz'
    }

    It 'trusts the official archive host <ArchiveHost>' -ForEach @(@{ArchiveHost='download.visualstudio.microsoft.com'},@{ArchiveHost='ci.dot.net'},@{ArchiveHost='dotnetcli.azureedge.net'}) {
        $script:metadata.releases[0].sdks[0].files[0].url="https://$ArchiveHost/sdk.tar.gz"
        (& $script:select (Get-DotNetReadiness -Rid 'linux-x64' -SkipLocal -Confirm:$false) 'SdkArchive' 'linux-x64')[0].Status|Should -BeExactly 'Available'
    }

    It 'reads a relative report path from the current location' {
        $name='readiness-'+[guid]::NewGuid().ToString('N')+'.json'
        $null=Get-DotNetReadiness -Rid 'linux-x64' -SkipLocal -ReportPath "TestDrive:\$name" -Confirm:$false
        $bytes=[IO.File]::ReadAllBytes([IO.Path]::Combine($TestDrive,$name))
        $bytes[0]|Should -Be 0x7B
        $bytes[-1]|Should -Be 0x0A
    }

    It 'names every previewed operation' {
        $path=[IO.Path]::Combine($TestDrive,'whatif-report.json')
        $text=& $script:whatIfText {Get-DotNetReadiness -Channel '11.0' -ProjectPath $project -ReportPath $path -WhatIf}
        $text|Should -Match ([regex]::Escape('"Read release metadata, HEAD SDK archives and query MCR manifests" on target ".NET 11.0 (https://builds.dotnet.microsoft.com/dotnet/release-metadata/11.0/releases.json)"'))
        $text|Should -Match ([regex]::Escape("`"Read local dotnet SDK/runtime inventories and resolve the selected SDK`" on target `"$project`""))
        $text|Should -Match ([regex]::Escape("`"Write readiness JSON report (replace existing file)`" on target `"$path`""))
    }

    It 'queries preview images with the variant suffix for a prerelease SDK' {
        $report=Get-DotNetReadiness -Preleases -ImageVariant 'alpine' -Rid 'linux-x64' -SkipLocal -Confirm:$false
        $report.SelectedSdk|Should -BeExactly '11.0.200-preview.1'
        $report.IncludesPrereleases|Should -BeTrue
        (& $script:select $report 'Image')[0].Target|Should -BeExactly 'mcr.microsoft.com/dotnet/sdk:11.0-preview-alpine'
        $report.LocalReady|Should -BeFalse -Because 'skipped local checks are not evidence'
        (& $script:select $report 'Local')[0].Status|Should -BeExactly 'NotChecked'
    }

    It 'reports a channel without metadata as missing and probes nothing else' {
        $script:responses['https://builds.dotnet.microsoft.com/dotnet/release-metadata/12.0/releases.json']=[pscustomobject]@{StatusCode=404;Body='';Digest=$null}
        $report=Get-DotNetReadiness -Channel '12.0' -Rid 'linux-x64' -SkipLocal -Confirm:$false
        (& $script:select $report 'Publication')[0].Status|Should -BeExactly 'Missing'
        (& $script:select $report 'Publication')[0].Detail|Should -BeExactly 'Channel metadata returned HTTP 404.'
        $report.PublicationReady|Should -BeFalse
        $script:requests|Should -HaveCount 1
    }

    It 'reports an unreadable metadata response as Unknown, never Missing' {
        $script:responses['https://builds.dotnet.microsoft.com/dotnet/release-metadata/11.0/releases.json']=[pscustomobject]@{StatusCode=503;Body='';Digest=$null}
        $check=(& $script:select (Get-DotNetReadiness -Rid 'linux-x64' -SkipLocal -Confirm:$false) 'Publication')[0]
        $check.Status|Should -BeExactly 'Unknown'
        $check.Detail|Should -BeExactly 'Release metadata returned HTTP 503.'
    }

    It 'reports no eligible stable SDK as missing' {
        $script:metadata.releases=@($script:metadata.releases[1])
        $report=Get-DotNetReadiness -Rid 'linux-x64' -SkipLocal -Confirm:$false
        (& $script:select $report 'Publication')[0].Detail|Should -Match 'Use -Preleases'
        (& $script:select $report 'Publication')[0].Status|Should -BeExactly 'Missing'
        $report.SelectedSdk|Should -BeNullOrEmpty
    }

    It 'classifies the archive of <Rid> as <Status>' -ForEach @(
        @{Rid='osx-arm64';Status='Missing';Detail='No SDK archive published for this RID.';Edit={}}
        @{Rid='linux-x64';Status='Missing';Detail='Archive HEAD returned HTTP 404*';Edit={$script:responses['https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-linux-x64.tar.gz']=[pscustomobject]@{StatusCode=404}}}
        @{Rid='linux-x64';Status='Unknown';Detail='Archive HEAD returned HTTP 300*';Edit={$script:responses['https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-linux-x64.tar.gz']=[pscustomobject]@{StatusCode=300}}}
        @{Rid='linux-x64';Status='Unknown';Detail='Archive HEAD returned HTTP 199*';Edit={$script:responses['https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-linux-x64.tar.gz']=[pscustomobject]@{StatusCode=199}}}
        @{Rid='linux-x64';Status='Available';Detail='Archive HEAD returned HTTP 299*';Edit={$script:responses['https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-linux-x64.tar.gz']=[pscustomobject]@{StatusCode=299}}}
        @{Rid='linux-x64';Status='Unknown';Detail='Archive HEAD returned HTTP 403*';Edit={$script:responses['https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-linux-x64.tar.gz']=[pscustomobject]@{StatusCode=403}}}
        @{Rid='linux-x64';Status='Unknown';Detail='Untrusted SDK archive URL.';Edit={$script:metadata.releases[0].sdks[0].files[0].url='https://mirror.example/sdk.tar.gz'}}
        @{Rid='linux-x64';Status='Unknown';Detail='Missing or invalid published SHA-512.';Edit={$script:metadata.releases[0].sdks[0].files[0].hash='abc'}}
    ) {
        & $Edit
        $check=(& $script:select (Get-DotNetReadiness -Rid $Rid -SkipLocal -Confirm:$false) 'SdkArchive' $Rid)[0]
        $check.Status|Should -BeExactly $Status
        $check.Detail|Should -BeLike $Detail
    }

    It 'reads the platform of a single-architecture image from its config blob' {
        $config='sha256:'+('d'*64)
        $script:responses['https://mcr.microsoft.com/v2/dotnet/sdk/manifests/11.0']=[pscustomobject]@{StatusCode=200;Body=(@{schemaVersion=2;config=@{digest=$config}}|ConvertTo-Json);Digest=$null}
        $script:responses["https://mcr.microsoft.com/v2/dotnet/sdk/blobs/$config"]=[pscustomobject]@{StatusCode=200;Body='{"os":"linux","architecture":"amd64"}';Digest=$null}
        $check=(& $script:select (Get-DotNetReadiness -Rid 'linux-x64' -SkipLocal -Confirm:$false) 'Image' 'mcr.microsoft.com/dotnet/sdk:11.0')[0]
        $check.Status|Should -BeExactly 'Missing'
        $check.Detail|Should -BeExactly 'Missing platforms: linux/arm64'
        $check.Platforms|Should -Be @('linux/amd64')
    }

    It 'reports a config blob that <Case> as Unknown' -ForEach @(
        @{Case='fails';Blob=[pscustomobject]@{StatusCode=500;Body='';Digest=$null};Detail='Config returned HTTP 500.'}
        @{Case='has no platform';Blob=[pscustomobject]@{StatusCode=200;Body='{"os":"linux"}';Digest=$null};Detail='Missing image config platform.'}
    ) {
        $config='sha256:'+('d'*64)
        $script:responses['https://mcr.microsoft.com/v2/dotnet/sdk/manifests/11.0']=[pscustomobject]@{StatusCode=200;Body=(@{schemaVersion=2;config=@{digest=$config}}|ConvertTo-Json);Digest=$null}
        $script:responses["https://mcr.microsoft.com/v2/dotnet/sdk/blobs/$config"]=$Blob
        $check=(& $script:select (Get-DotNetReadiness -Rid 'linux-x64' -SkipLocal -Confirm:$false) 'Image' 'mcr.microsoft.com/dotnet/sdk:11.0')[0]
        $check.Status|Should -BeExactly 'Unknown'
        $check.Detail|Should -BeExactly $Detail
    }

    It 'classifies an image manifest that <Case> as <Status>' -ForEach @(
        @{Case='is absent';Status='Missing';Detail='Registry returned HTTP 404.';Response=[pscustomobject]@{StatusCode=404;Body='';Digest=$null}}
        @{Case='fails';Status='Unknown';Detail='Registry returned HTTP 500.';Response=[pscustomobject]@{StatusCode=500;Body='';Digest=$null}}
        @{Case='has another schema';Status='Unknown';Detail='Invalid manifest schema.';Response=[pscustomobject]@{StatusCode=200;Body='{"schemaVersion":1}';Digest=$null}}
        @{Case='has an invalid child digest';Status='Unknown';Detail='Invalid child manifest digest.';Response=[pscustomobject]@{StatusCode=200;Body='{"schemaVersion":2,"manifests":[{"digest":"md5:1"}]}';Digest=$null}}
        @{Case='has no platform';Status='Unknown';Detail='Manifest contains no platform evidence.';Response=[pscustomobject]@{StatusCode=200;Body='{"schemaVersion":2,"layers":[]}';Digest=$null}}
        @{Case='has a config with an invalid digest';Status='Unknown';Detail='Manifest contains no platform evidence.';Response=[pscustomobject]@{StatusCode=200;Body='{"schemaVersion":2,"config":{"digest":"md5:1"}}';Digest=$null}}
        @{Case='lists children without platforms';Status='Unknown';Detail='Manifest contains no platform evidence.';Response=[pscustomobject]@{StatusCode=200;Body=('{"schemaVersion":2,"manifests":[{"digest":"sha256:'+('e'*64)+'"}]}');Digest=$null}}
        @{Case='lists a child whose platform names no operating system';Status='Unknown';Detail='Manifest contains no platform evidence.';Response=[pscustomobject]@{StatusCode=200;Body=('{"schemaVersion":2,"manifests":[{"digest":"sha256:'+('e'*64)+'","platform":{"architecture":"amd64"}}]}');Digest=$null}}
        @{Case='lists a child whose platform names no architecture';Status='Unknown';Detail='Manifest contains no platform evidence.';Response=[pscustomobject]@{StatusCode=200;Body=('{"schemaVersion":2,"manifests":[{"digest":"sha256:'+('e'*64)+'","platform":{"os":"linux"}}]}');Digest=$null}}
        @{Case='lists other platforms only';Status='Missing';Detail='Missing platforms: linux/amd64, linux/arm64';Response=[pscustomobject]@{StatusCode=200;Body=('{"schemaVersion":2,"manifests":[{"digest":"sha256:'+('e'*64)+'","platform":{"os":"windows","architecture":"amd64"}}]}');Digest=$null}}
    ) {
        $script:responses['https://mcr.microsoft.com/v2/dotnet/aspnet/manifests/11.0']=$Response
        $report=Get-DotNetReadiness -Rid 'linux-x64' -SkipLocal -Confirm:$false
        (& $script:select $report 'Image' 'mcr.microsoft.com/dotnet/aspnet:11.0')[0].Detail|Should -BeExactly $Detail
        (& $script:select $report 'Image' 'mcr.microsoft.com/dotnet/aspnet:11.0')[0].Status|Should -BeExactly $Status
        $report.PublicationReady|Should -BeFalse
    }

    It 'reports local inventories that lack an eligible version as Missing, and failed discovery as Unknown' {
        $script:local.Runtime.Records=@([pscustomobject]@{Name='Microsoft.AspNetCore.App';Version='11.0.1'},[pscustomobject]@{Name='Microsoft.NETCore.App';Version='10.0.5'})
        $script:local.Selected=[pscustomobject]@{Success=$false;Records=@();Outcome='Failed'}
        $script:local.Sdk.Records=@([pscustomobject]@{Name='SDK';Version='11.0.200-preview.1'})
        $report=Get-DotNetReadiness -Rid 'linux-x64' -ProjectPath $project -QuietCliRoot $script:checkout -Confirm:$false
        (& $script:select $report 'LocalRuntime')[0].Status|Should -BeExactly 'Missing'
        (& $script:select $report 'LocalSelected')[0].Status|Should -BeExactly 'Unknown'
        (& $script:select $report 'LocalSelected')[0].Detail|Should -BeExactly 'dotnet Selected discovery failed or was incomplete.'
        (& $script:select $report 'LocalSdk')[0].Status|Should -BeExactly 'Missing' -Because 'a preview is not eligible without Preleases'
        (& $script:select $report 'LocalSdk')[0].Detail|Should -BeExactly 'SDK 11.0.200-preview.1'
        $report.LocalReady|Should -BeFalse
    }

    It 'reports a local discovery error as Unknown' {
        Mock Get-DotNetReadinessLocal -ModuleName DotNetReadiness {throw 'dotnet not found'}
        $check=(& $script:select (Get-DotNetReadiness -Rid 'linux-x64' -ProjectPath $project -QuietCliRoot $script:checkout -Confirm:$false) 'Local')[0]
        $check.Status|Should -BeExactly 'Unknown'
        $check.Detail|Should -BeExactly 'dotnet not found'
    }

    It 'writes the report as UTF-8 with LF line endings' {
        $path=[IO.Path]::Combine($TestDrive,'readiness-'+[guid]::NewGuid().ToString('N')+'.json')
        $null=Get-DotNetReadiness -Rid 'linux-x64' -SkipLocal -ReportPath $path -Confirm:$false
        $text=[IO.File]::ReadAllText($path)
        $text|Should -Not -Match "`r"
        $saved=$text|ConvertFrom-Json
        $saved.SchemaVersion|Should -Be 1
        $saved.Checks[0].Category|Should -BeExactly 'Publication'
        @($saved.Checks|Where-Object Category -ceq 'Image')[0].Platforms|Should -Be @('linux/amd64','linux/arm64') -Because 'the report is written down to the platforms of each image'
    }

    It 'rejects a missing project or report directory before probing' {
        {Get-DotNetReadiness -ProjectPath ([IO.Path]::Combine($TestDrive,'absent')) -Confirm:$false}|Should -Throw -ExpectedMessage 'ProjectPath must be an existing directory.'
        {Get-DotNetReadiness -SkipLocal -ReportPath ([IO.Path]::Combine($TestDrive,'absent','r.json')) -Confirm:$false}|Should -Throw -ExpectedMessage 'ReportPath parent must exist.'
        Should -Invoke Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness -Exactly 0
    }

    It 'probes and writes nothing under WhatIf' {
        $path=[IO.Path]::Combine($TestDrive,'whatif.json')
        $report=Get-DotNetReadiness -ProjectPath $project -ReportPath $path -WhatIf
        @($report.Checks.Status)|Should -Be @('NotChecked','NotChecked')
        @($report.Checks.Category)|Should -Be @('Publication','Local')
        @($report.Checks.Detail)|Should -Be @('Publication probes were declined or previewed.','Local probes were skipped, declined or previewed.')
        $report.Ready|Should -BeFalse
        Test-Path -LiteralPath $path|Should -BeFalse
        Should -Invoke Invoke-DotNetReadinessHttp -ModuleName DotNetReadiness -Exactly 0
        Should -Invoke Get-DotNetReadinessLocal -ModuleName DotNetReadiness -Exactly 0
    }
}

Describe 'Invoke-DotNetReadinessHttp' {
    It 'refuses a non-HTTPS URL before any connection' {
        {& $script:readiness {Invoke-DotNetReadinessHttp -Uri 'http://builds.dotnet.microsoft.com/x'}}|Should -Throw -ExpectedMessage 'Only HTTPS evidence is accepted.'
    }
}

Describe 'Get-DotNetInstallation' {
    BeforeEach {
        $script:output=@{
            '--list-sdks'=@("11.0.100 [C:\dotnet\sdk]`r","10.0.300 [C:\dotnet\sdk]",'')
            '--list-runtimes'=@('Microsoft.NETCore.App 11.0.1 [C:\dotnet\shared\Microsoft.NETCore.App]','Microsoft.WindowsDesktop.App 11.0.1-rc.1.25 [C:\dotnet\shared]')
        }
        $script:outcome='Success'
        Mock Invoke-CiProcess -ModuleName DotNetReadiness {
            foreach($line in $script:output[$ArgumentList[0]]){& $OnOutput ([pscustomobject]@{Stream='stdout';Text=$line}) $State}
            & $OnOutput ([pscustomobject]@{Stream='stderr';Text='ignored diagnostic'}) $State
            [pscustomobject]@{Outcome=$script:outcome;ExitCode=0}
        }
    }

    It 'parses the SDK and runtime inventories without resolving a selected SDK' {
        $inventory=Get-DotNetInstallation -DotNetPath 'dotnet' -ProjectPath $TestDrive -QuietCliRoot $script:checkout -Confirm:$false
        @($inventory.Keys|Sort-Object)|Should -Be @('Runtime','Sdk')
        $inventory.Sdk.Success|Should -BeTrue
        $inventory.Sdk.Records.Version|Should -Be @('11.0.100','10.0.300')
        $inventory.Sdk.Records.Count|Should -Be 2 -Because 'an empty line is no record'
        $inventory.Sdk.Records[0].Name|Should -BeExactly 'SDK'
        $inventory.Runtime.Records[1].Name|Should -BeExactly 'Microsoft.WindowsDesktop.App'
        $inventory.Runtime.Records[1].Version|Should -BeExactly '11.0.1-rc.1.25'
        Should -Invoke Invoke-CiProcess -ModuleName DotNetReadiness -Exactly 0 -ParameterFilter {$ArgumentList -ccontains '--version'}
        Should -Invoke Invoke-CiProcess -ModuleName DotNetReadiness -Exactly 2 -ParameterFilter {$FilePath -ceq 'dotnet' -and $WorkingDirectory -ceq $TestDrive -and $TimeoutSeconds -eq 30}
    }

    It 'resolves an explicit host path and reports an unsuccessful discovery' {
        $script:outcome='Timeout'
        $inventory=Get-DotNetInstallation -DotNetPath ([IO.Path]::Combine($TestDrive,'dotnet','dotnet.exe')) -ProjectPath $TestDrive -QuietCliRoot $script:checkout -Confirm:$false
        $inventory.Sdk.Success|Should -BeFalse
        $inventory.Sdk.Outcome|Should -BeExactly 'Timeout'
        Should -Invoke Invoke-CiProcess -ModuleName DotNetReadiness -ParameterFilter {$FilePath -ceq [IO.Path]::Combine($TestDrive,'dotnet','dotnet.exe')}
    }

    It 'uses the dotnet host on PATH and the checkout above the module by default' {
        $null=Get-DotNetInstallation -ProjectPath $TestDrive -Confirm:$false
        Should -Invoke Invoke-CiProcess -ModuleName DotNetReadiness -Exactly 2 -ParameterFilter {$FilePath -ceq 'dotnet'}
    }

    It 'resolves a relative host path from the current location' {
        Push-Location -LiteralPath $TestDrive
        try{$null=Get-DotNetInstallation -DotNetPath 'tools/dotnet.exe' -ProjectPath $TestDrive -QuietCliRoot $script:checkout -Confirm:$false}finally{Pop-Location}
        Should -Invoke Invoke-CiProcess -ModuleName DotNetReadiness -Exactly 2 -ParameterFilter {$FilePath -ceq [IO.Path]::Combine($TestDrive,'tools','dotnet.exe')}
    }

    It 'names the host and the operation under WhatIf' {
        $text=& $script:whatIfText {Get-DotNetInstallation -ProjectPath $TestDrive -WhatIf}
        $text|Should -Match ([regex]::Escape('"Read complete installed SDK and runtime inventories" on target "dotnet"'))
    }

    It 'rejects an unexpected inventory record' -ForEach @(
        @{Line='11.0.100'},@{Line='SDK 11.0.100 [C:\dotnet]'},@{Line='11.0 [C:\dotnet]'}
    ) {
        $script:output['--list-sdks']=@($Line)
        {Get-DotNetInstallation -ProjectPath $TestDrive -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage '*Unexpected dotnet Sdk record.*'
    }

    It 'runs nothing under WhatIf' {
        Get-DotNetInstallation -ProjectPath $TestDrive -QuietCliRoot $script:checkout -WhatIf|Should -BeNullOrEmpty
        Should -Invoke Invoke-CiProcess -ModuleName DotNetReadiness -Exactly 0
    }
}

Describe 'Get-DotNetReadinessLocal' {
    It 'also resolves the selected SDK unless InventoryOnly' {
        Mock Invoke-CiProcess -ModuleName DotNetReadiness {
            $line=switch($ArgumentList[0]){'--list-sdks'{'11.0.100 [C:\sdk]'};'--list-runtimes'{'Microsoft.NETCore.App 11.0.1 [C:\rt]'};'--version'{'11.0.100'}}
            & $OnOutput ([pscustomobject]@{Stream='stdout';Text=$line}) $State
            [pscustomobject]@{Outcome='Success';ExitCode=1}
        }
        $local=& $script:readiness {param($p,$r) Get-DotNetReadinessLocal -ProjectPath $p -QuietCliRoot $r} $TestDrive $script:checkout
        $local.Selected.Records[0].Version|Should -BeExactly '11.0.100'
        $local.Selected.Success|Should -BeFalse -Because 'a non-zero exit code is not a successful discovery'
    }
}

Describe 'Invoke-DotNetContainerPull' {
    BeforeEach {
        $script:result=[pscustomobject]@{Outcome='Success';ExitCode=0}
        Mock Invoke-CiProcess -ModuleName DotNetReadiness {
            & $OnOutput ([pscustomobject]@{Stream='stdout';Text='Pulling'}) $State
            & $OnOutput ([pscustomobject]@{Stream='stdout';Text=('sha256:'+('e'*64)+' ')}) $State
            & $OnOutput ([pscustomobject]@{Stream='stdout';Text='Done'}) $State
            $script:result
        }
    }

    It 'pulls one platform with <Runtime> and returns the reported digest' -ForEach @(
        @{Runtime='docker';Arguments=@('pull','--quiet','--platform','linux/arm64','mcr.microsoft.com/dotnet/sdk:11.0')}
        @{Runtime='podman';Arguments=@('pull','--quiet','--platform','linux/arm64','--retry=0','mcr.microsoft.com/dotnet/sdk:11.0')}
    ) {
        $pulled=Invoke-DotNetContainerPull -ContainerRuntime $Runtime -Image 'mcr.microsoft.com/dotnet/sdk:11.0' -Platform 'linux/arm64' -QuietCliRoot $script:checkout -Confirm:$false
        $pulled.Status|Should -BeExactly 'Pulled'
        $pulled.Digest|Should -BeExactly ('sha256:'+('e'*64))
        Should -Invoke Invoke-CiProcess -ModuleName DotNetReadiness -Exactly 1 -ParameterFilter {$FilePath -ceq $Runtime -and ($ArgumentList -join ' ') -ceq ($Arguments -join ' ') -and $TimeoutSeconds -eq 1800}
    }

    It 'throws when the pull fails' {
        $script:result=[pscustomobject]@{Outcome='Success';ExitCode=125}
        {Invoke-DotNetContainerPull -ContainerRuntime docker -Image 'mcr.microsoft.com/dotnet/runtime:11.0' -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage 'Image pull failed or was incomplete: mcr.microsoft.com/dotnet/runtime:11.0 (linux/amd64), outcome Success.'
    }

    It 'refuses an image outside the official dotnet repositories' -ForEach @(@{Image='docker.io/library/debian:12'},@{Image='mcr.microsoft.com/dotnet/sdk'},@{Image='mcr.microsoft.com/dotnet/sdk:11.0@sha256:x'}) {
        {Invoke-DotNetContainerPull -ContainerRuntime docker -Image $Image -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw
        Should -Invoke Invoke-CiProcess -ModuleName DotNetReadiness -Exactly 0
    }

    It 'pulls nothing under WhatIf' {
        Invoke-DotNetContainerPull -ContainerRuntime docker -Image 'mcr.microsoft.com/dotnet/sdk:11.0' -QuietCliRoot $script:checkout -WhatIf|Should -BeNullOrEmpty
        Should -Invoke Invoke-CiProcess -ModuleName DotNetReadiness -Exactly 0
    }

    It 'pulls with the process helper of the checkout above the module by default' {
        (Invoke-DotNetContainerPull -ContainerRuntime docker -Image 'mcr.microsoft.com/dotnet/sdk:11.0' -Confirm:$false).Status|Should -BeExactly 'Pulled'
    }

    It 'names the image, the platform and the runtime under WhatIf' {
        $text=& $script:whatIfText {Invoke-DotNetContainerPull -ContainerRuntime podman -Image 'mcr.microsoft.com/dotnet/sdk:11.0' -Platform 'linux/arm64' -WhatIf}
        $text|Should -Match ([regex]::Escape('"Pull image using podman" on target "mcr.microsoft.com/dotnet/sdk:11.0 (linux/arm64)"'))
    }
}

Describe 'DotNet readiness HTTP transport' {
    It 'refuses evidence that is not HTTPS before sending anything' {
        Mock Send-DotNetReadinessRequest -ModuleName DotNetReadiness {throw 'UnexpectedRequest'}
        {& $script:readiness {Invoke-DotNetReadinessHttp -Uri 'http://mcr.microsoft.com/v2/'}}|Should -Throw -ExpectedMessage 'Only HTTPS evidence is accepted.'
    }

    It 'forwards accepted evidence with its method and timeout' {
        Mock Send-DotNetReadinessRequest -ModuleName DotNetReadiness {[pscustomobject]@{Uri=[string]$Uri;Method=$Method;Timeout=$TimeoutSeconds}}
        $sent=& $script:readiness {Invoke-DotNetReadinessHttp -Uri 'https://mcr.microsoft.com/v2/' -Method HEAD -TimeoutSeconds 7}
        $sent.Uri|Should -BeExactly 'https://mcr.microsoft.com/v2/'
        $sent.Method|Should -BeExactly 'HEAD'
        $sent.Timeout|Should -Be 7
    }

    It 'reads evidence with GET by default' {
        Mock Send-DotNetReadinessRequest -ModuleName DotNetReadiness {$Method}
        & $script:readiness {Invoke-DotNetReadinessHttp -Uri 'https://mcr.microsoft.com/v2/'}|Should -BeExactly 'GET'
    }

    It 'returns the status, body and registry digest of a GET' {
        $responder=Start-QuietTestHttpResponder -StatusCode 200 -Body ([Text.Encoding]::UTF8.GetBytes('{"schemaVersion":2}')) -Headers @{'Docker-Content-Digest'=('sha256:'+('f'*64))}
        try{$response=& $script:readiness {param($value) Send-DotNetReadinessRequest -Uri $value -Method GET -TimeoutSeconds 20} ($responder.Uri+'manifest')}
        finally{Stop-QuietTestHttpResponder $responder}
        $response.StatusCode|Should -Be 200
        $response.Body|Should -BeExactly '{"schemaVersion":2}'
        $response.Digest|Should -BeExactly ('sha256:'+('f'*64))
        $head=$null
        $null=$responder.Received.TryDequeue([ref]$head)
        ($head -split "`n")[0]|Should -BeExactly 'GET /manifest HTTP/1.1'
        ($head -split "`n")|Should -Contain 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/json' -Because 'a registry answers a manifest list only to a client that accepts one'
    }

    It 'keeps the first registry digest of an answer that carries two' {
        # The responder writes its header value as given: the line break adds a second digest header.
        $responder=Start-QuietTestHttpResponder -Headers @{'Docker-Content-Digest'=('sha256:'+('1'*64)+"`r`nDocker-Content-Digest: sha256:"+('2'*64))}
        try{$response=& $script:readiness {param($value) Send-DotNetReadinessRequest -Uri $value -Method GET -TimeoutSeconds 20} ($responder.Uri+'manifest')}
        finally{Stop-QuietTestHttpResponder $responder}
        $response.Digest|Should -BeExactly ('sha256:'+('1'*64))
    }

    It 'reads a body of <Length> bytes: <Case>' -ForEach @(@{Length=8388608;Case='the 8 MiB limit';Accepted=$true},@{Length=8388609;Case='one byte more';Accepted=$false}) {
        $responder=Start-QuietTestHttpResponder -Body ([byte[]]::new($Length))
        $failure=$null;$response=$null
        try{$response=& $script:readiness {param($value) Send-DotNetReadinessRequest -Uri $value -Method GET -TimeoutSeconds 20} ($responder.Uri+'metadata')}catch{$failure=$_}
        finally{Stop-QuietTestHttpResponder $responder}
        if($Accepted){
            $failure|Should -BeNullOrEmpty
            $response.Body.Length|Should -Be $Length
        }else{
            $failure|Should -Not -BeNullOrEmpty
            $failure.Exception.ToString()|Should -Match 'HttpRequestException'
        }
    }

    It 'does not read the answer to a HEAD, which announces an archive larger than any buffer' {
        $responder=Start-QuietTestHttpResponder -ContentLength 3000000000
        try{$response=& $script:readiness {param($value) Send-DotNetReadinessRequest -Uri $value -Method HEAD -TimeoutSeconds 20} ($responder.Uri+'archive')}
        finally{Stop-QuietTestHttpResponder $responder}
        $response.StatusCode|Should -Be 200
        $response.Body|Should -BeExactly ''
    }

    It 'parses evidence nested 64 levels and refuses one level more' {
        $nested={param([int]$Levels) ('{"a":'*$Levels)+'1'+('}'*$Levels)}
        $parsed=& $script:readiness {param($text) ConvertFrom-DotNetReadinessJson -Text $text} (& $nested 64)
        $parsed|Should -BeOfType ([hashtable])
        $parsed['a']|Should -BeOfType ([hashtable])
        {& $script:readiness {param($text) ConvertFrom-DotNetReadinessJson -Text $text} (& $nested 65)}|Should -Throw
    }

    It 'reports the connection failure itself when no answer arrives' {
        $responder=Start-QuietTestHttpResponder
        Stop-QuietTestHttpResponder $responder
        $failure=$null
        try{$null=& $script:readiness {param($value) Send-DotNetReadinessRequest -Uri $value -Method GET -TimeoutSeconds 20} ($responder.Uri+'manifest')}catch{$failure=$_}
        $failure|Should -Not -BeNullOrEmpty
        $failure.Exception.ToString()|Should -Match 'HttpRequestException' -Because 'the cleanup of a request that never got a response must not replace its error'
    }

    It 'reads neither body nor digest from a HEAD without one' {
        $responder=Start-QuietTestHttpResponder -StatusCode 404
        try{$response=& $script:readiness {param($value) Send-DotNetReadinessRequest -Uri $value -Method HEAD -TimeoutSeconds 20} ($responder.Uri+'archive')}
        finally{Stop-QuietTestHttpResponder $responder}
        $response.StatusCode|Should -Be 404
        $response.Body|Should -BeExactly ''
        $response.Digest|Should -BeNullOrEmpty
    }
}
