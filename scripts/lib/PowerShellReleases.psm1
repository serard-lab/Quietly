#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop

function Invoke-QuietPowerShellReleaseHttp {
    <# .SYNOPSIS Reads bounded official release evidence from trusted HTTPS hosts without retries or certificate bypasses.
    .PARAMETER Uri HTTPS GitHub or NuGet resource.
    .PARAMETER Method GET metadata or HEAD availability probe.
    #>
    param([uri]$Uri,[ValidateSet('GET','HEAD')][string]$Method='GET')
    # PSMutant-Equivalent: -cne -> -ne: System.Uri canonicalizes the scheme to lowercase before this check.
    # PSMutant-Equivalent: -cnotin -> -notin: System.Uri normalizes the DNS host of an HTTPS URL to lowercase before comparison with these ASCII names.
    if($Uri.Scheme -cne 'https' -or $Uri.Host -cnotin @('api.github.com','github.com','raw.githubusercontent.com','api.nuget.org')){throw 'PowerShellReleaseSourceUntrusted'}
    Send-QuietPowerShellReleaseRequest -Uri $Uri -Method $Method
}

function Send-QuietPowerShellReleaseRequest {
    <# .SYNOPSIS Sends one bounded request to a source Invoke-QuietPowerShellReleaseHttp already trusted and returns its status, body and length.
    .PARAMETER Uri Trusted absolute resource.
    .PARAMETER Method GET reads the body; HEAD reads only the status and length.
    #>
    param([Parameter(Mandatory)][uri]$Uri,[Parameter(Mandatory)][ValidateSet('GET','HEAD')][string]$Method)
    $client=New-QuietPowerShellReleaseClient
    try{
        $request=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::new($Method),$Uri)
        try{
            [void]$request.Headers.TryAddWithoutValidation('User-Agent','QuietCli-PowerShell-Release-Readiness')
            $response=$client.SendAsync($request).GetAwaiter().GetResult()
            try{
                [byte[]]$bytes=@()
                if($Method -ceq 'GET'){$bytes=$response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()}
                [pscustomobject]@{Status=[int]$response.StatusCode;Bytes=$bytes;Length=$response.Content.Headers.ContentLength}
            }finally{$response.Dispose()}
        }finally{$request.Dispose()}
    }finally{$client.Dispose()}
}

function New-QuietPowerShellReleaseClient {
    <#
    .SYNOPSIS
    Creates the bounded client for a single release metadata request.
    #>
    [CmdletBinding()]
    [OutputType([Net.Http.HttpClient])]
    param()
    $client=[Net.Http.HttpClient]::new()
    $client.Timeout=[TimeSpan]::FromSeconds(30)
    # The source archive of a release, about 13 MiB, is the largest response.
    $client.MaxResponseContentBufferSize=32MB
    $client
}

function Get-QuietPowerShellReleaseResources {
    <# .SYNOPSIS Resolves GA and next-preview resources, exact hashes and the SHA-512 of the stable source archive.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()
    if(!$PSCmdlet.ShouldProcess('Official PowerShell resources','Read release metadata, probe archive availability and hash the source archive')){return}
    $metadataResponse=Invoke-QuietPowerShellReleaseHttp 'https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json'
    $releaseResponse=Invoke-QuietPowerShellReleaseHttp 'https://api.github.com/repos/PowerShell/PowerShell/releases/latest'
    if($metadataResponse.Status -ne 200 -or $releaseResponse.Status -ne 200){throw 'PowerShellReleaseMetadataUnavailable'}
    $metadata=[Text.Encoding]::UTF8.GetString($metadataResponse.Bytes)|ConvertFrom-Json
    $release=[Text.Encoding]::UTF8.GetString($releaseResponse.Bytes)|ConvertFrom-Json
    if($release.draft -or $release.prerelease -or $release.tag_name -cne $metadata.StableReleaseTag -or $release.tag_name -cnotmatch '\Av(7\.\d+\.\d+)\z'){throw 'PowerShellStableReleaseInvalid'}
    $version=$Matches[1]
    $sdkResponse=Invoke-QuietPowerShellReleaseHttp "https://raw.githubusercontent.com/PowerShell/PowerShell/v$version/global.json"
    if($sdkResponse.Status -ne 200){throw 'PowerShellReleaseSdkIdentityUnavailable'}
    $sdk=[Text.Encoding]::UTF8.GetString($sdkResponse.Bytes)|ConvertFrom-Json
    $runtimeMajor=([Management.Automation.SemanticVersion]$sdk.sdk.version).Major
    $assets=@(foreach($name in @("PowerShell-$version-win-x64.zip","PowerShell-$version-win-arm64.zip","powershell-$version-linux-x64.tar.gz","powershell-$version-linux-arm64.tar.gz","powershell-$version-linux-musl-x64.tar.gz","powershell-$version-linux-musl-arm64.tar.gz")){
        $asset=$release.assets|Where-Object name -CEQ $name
        if(!$asset){[pscustomobject]@{Name=$name;Available=$false;Status='NotPublished';SHA256=$null;Url=$null};continue}
        if(@($asset).Count -ne 1 -or $asset.digest -cnotmatch '\Asha256:([a-f0-9]{64})\z'){throw 'PowerShellReleaseDigestInvalid'}
        $sha=$Matches[1];$url="https://github.com/PowerShell/PowerShell/releases/download/v$version/$name"
        if($asset.browser_download_url -cne $url){throw 'PowerShellReleaseAssetUrlInvalid'}
        $probe=Invoke-QuietPowerShellReleaseHttp $url -Method HEAD
        [pscustomobject]@{Name=$name;Available=($probe.Status -eq 200);Status=$probe.Status;SHA256=$sha;Url=$url}
    })
    $listingResponse=Invoke-QuietPowerShellReleaseHttp 'https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=50'
    if($listingResponse.Status -ne 200){throw 'PowerShellPreviewListingUnavailable'}
    $listing=@([Text.Encoding]::UTF8.GetString($listingResponse.Bytes)|ConvertFrom-Json)
    # PSMutant-Equivalent: -gt -> -ge: The accepted preview and rc versions always have a prerelease label, so none can equal the stable version.
    $published=@($listing|Where-Object {!$_.draft -and $_.prerelease -and $_.tag_name -cmatch '\Av7\.\d+\.\d+-(?:preview|rc)\.\d+\z' -and [Management.Automation.SemanticVersion]$_.tag_name.Substring(1) -gt [Management.Automation.SemanticVersion]$version}|Sort-Object {[Management.Automation.SemanticVersion]$_.tag_name.Substring(1)} -Descending)
    $next=if($published.Count){[string]$published[0].tag_name}else{[string]$metadata.NextReleaseTag}
    # PSMutant-Equivalent: -le -> -lt: The prerelease grammar requires a label and the stable grammar excludes one, so equality cannot occur.
    if($next -cnotmatch '\Av7\.\d+\.\d+-(?:preview|rc)\.\d+\z' -or [Management.Automation.SemanticVersion]$next.Substring(1) -le [Management.Automation.SemanticVersion]$version){throw 'PowerShellNextPreviewInvalid'}
    $previewResponse=Invoke-QuietPowerShellReleaseHttp ('https://api.github.com/repos/PowerShell/PowerShell/releases/tags/'+$next)
    if($previewResponse.Status -notin @(200,404)){throw 'PowerShellNextPreviewAvailabilityUnknown'}
    $preview=if($previewResponse.Status -eq 200){[Text.Encoding]::UTF8.GetString($previewResponse.Bytes)|ConvertFrom-Json}
    if($preview -and ($preview.draft -or !$preview.prerelease -or $preview.tag_name -cne $next)){throw 'PowerShellNextPreviewReleaseInvalid'}
    $previewRuntime=$null
    if($preview){
        $previewSdkResponse=Invoke-QuietPowerShellReleaseHttp "https://raw.githubusercontent.com/PowerShell/PowerShell/$next/global.json"
        if($previewSdkResponse.Status -ne 200){throw 'PowerShellPreviewSdkIdentityUnavailable'}
        $previewSdk=[Text.Encoding]::UTF8.GetString($previewSdkResponse.Bytes)|ConvertFrom-Json
        $previewRuntime=([Management.Automation.SemanticVersion]$previewSdk.sdk.version).Major
        foreach($rid in @('win-x64','win-arm64')){
            $asset=$preview.assets|Where-Object name -CEQ "PowerShell-$($next.Substring(1))-$rid.zip"
            if(@($asset).Count -ne 1 -or $asset.browser_download_url -cne "https://github.com/PowerShell/PowerShell/releases/download/$next/PowerShell-$($next.Substring(1))-$rid.zip" -or (Invoke-QuietPowerShellReleaseHttp $asset.browser_download_url -Method HEAD).Status -ne 200){throw 'PowerShellPreviewAssetUnavailable'}
        }
    }
    # No archive is published for linux-musl-arm64: its image builds PowerShell from this source archive.
    $sourceUrl="https://github.com/PowerShell/PowerShell/archive/refs/tags/v$version.tar.gz"
    $sourceResponse=Invoke-QuietPowerShellReleaseHttp $sourceUrl
    if($sourceResponse.Status -ne 200){throw 'PowerShellReleaseSourceUnavailable'}
    $source=@{Url=$sourceUrl;SHA512=[Convert]::ToHexString([Security.Cryptography.SHA512]::HashData([byte[]]$sourceResponse.Bytes)).ToLowerInvariant()}
    $nugetUrl="https://api.nuget.org/v3-flatcontainer/system.management.automation/$version/system.management.automation.$version.nupkg"
    $nuget=Invoke-QuietPowerShellReleaseHttp $nugetUrl -Method HEAD
    [pscustomobject]@{Stable=$version;RuntimeMajor=$runtimeMajor;PublishedAt=$release.published_at;Assets=$assets;Source=$source;AutomationPackage=@{Version=$version;Available=($nuget.Status -eq 200);Status=$nuget.Status;Url=$nugetUrl};NextPreview=@{Version=$next.Substring(1);RuntimeMajor=$previewRuntime;Available=($null -ne $preview);Release=$preview};MetadataSource='https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json';ReleaseSource=$release.html_url}
}

function New-QuietPowerShellResourcePlan {
    <# .SYNOPSIS Builds reviewed lock documents only from available official assets and the verified source archive.
    .DESCRIPTION Every Linux image takes the stable archive of its RID. linux-musl-arm64, for which none is published,
    builds from the source archive instead, with the libpsl-native source that its image lock already pins by hand.
    .PARAMETER Availability Verified release evidence.
    .PARAMETER ImageLock Current image lock, schema 3; unrelated SDK and OS pins are preserved.
    #>
    param($Availability,$ImageLock)
    $version=[string]$Availability.Stable
    # PSMutant-Equivalent: -cnotmatch -> -notmatch: This stable version pattern matches only digits and periods.
    # PSMutant-Equivalent: -cne -> -ne: The required stable version contains only decimal digits and periods, which have no case.
    if($version -cnotmatch '\A7\.\d+\.\d+\z' -or !$Availability.AutomationPackage.Available -or $Availability.AutomationPackage.Status -ne 200 -or $Availability.AutomationPackage.Version -cne $version -or $Availability.RuntimeMajor -lt 10){throw 'PowerShellProductionResourcesUnavailable'}
    $hosts=[Collections.Generic.List[object]]::new()
    foreach($rid in @('win-x64','win-arm64','linux-x64','linux-arm64')){
        $name=if($rid.StartsWith('win-')){"PowerShell-$version-$rid.zip"}else{"powershell-$version-$rid.tar.gz"}
        $asset=$Availability.Assets|Where-Object Name -CEQ $name
        if(@($asset).Count -ne 1 -or !$asset.Available -or $asset.Status -ne 200 -or $asset.SHA256 -cnotmatch '\A[a-f0-9]{64}\z' -or $asset.Url -cne "https://github.com/PowerShell/PowerShell/releases/download/v$version/$name"){throw ('PowerShellProductionAssetUnavailable: '+$name)}
        $hosts.Add([ordered]@{Channel='stable';Version=$version;RuntimeMajor=$Availability.RuntimeMajor;Rid=$rid;SHA256=$asset.SHA256.ToUpperInvariant()})
    }
    $next=[string]$Availability.NextPreview.Version
    # PSMutant-Equivalent: -le -> -lt: The prerelease grammar requires a label and the stable grammar excludes one, so equality cannot occur.
    if($next -cnotmatch '\A7\.\d+\.\d+-(?:preview|rc)\.\d+\z' -or [Management.Automation.SemanticVersion]$next -le [Management.Automation.SemanticVersion]$version){throw 'PowerShellNextPreviewInvalid'}
    if($Availability.NextPreview.Available){
        foreach($rid in @('win-x64','win-arm64')){
            $name="PowerShell-$next-$rid.zip"
            $asset=$Availability.NextPreview.Release.assets|Where-Object name -CEQ $name
            if(@($asset).Count -ne 1 -or $asset.browser_download_url -cne "https://github.com/PowerShell/PowerShell/releases/download/v$next/$name" -or $asset.digest -cnotmatch '\Asha256:([a-f0-9]{64})\z'){throw 'PowerShellPreviewAssetUnavailable'}
            if($Availability.NextPreview.RuntimeMajor -lt 10){throw 'PowerShellPreviewRuntimeInvalid'}
            $hosts.Add([ordered]@{Channel='preview';Version=$next;RuntimeMajor=$Availability.NextPreview.RuntimeMajor;Rid=$rid;SHA256=$Matches[1].ToUpperInvariant()})
        }
    }
    $image=$ImageLock|ConvertTo-Json -Depth (Get-QuietPowerShellLockDepth)|ConvertFrom-Json -AsHashtable
    if($image['SchemaVersion'] -ne 3){throw 'PowerShellImageLockSchemaInvalid'}
    $sourceBuilt=[Collections.Generic.List[string]]::new()
    foreach($rid in @('linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')){
        # One record exactly: the pipeline unrolls to it.
        $target=$image.Platforms|Where-Object {$_['Rid'] -ceq $rid}
        if(@($target).Count -ne 1){throw 'PowerShellImageTargetInvalid'}
        $name="powershell-$version-$rid.tar.gz"
        $asset=$Availability.Assets|Where-Object Name -CEQ $name
        $target.PowerShell=$version
        if(@($asset).Count -eq 1 -and $asset.Available -and $asset.Status -eq 200 -and $asset.SHA256 -cmatch '\A[a-f0-9]{64}\z' -and $asset.Url -ceq "https://github.com/PowerShell/PowerShell/releases/download/v$version/$name"){
            $target.PowerShell_SHA256=$asset.SHA256
            foreach($key in @('PowerShellSource_SHA512','PowerShellNative','PowerShellNative_SHA512')){$null=$target.Remove($key)}
            continue
        }
        # PSMutant-Equivalent: -cne -> -ne: The RID comes from the lowercase literal list of this loop.
        if($rid -cne 'linux-musl-arm64'){throw ('PowerShellProductionAssetUnavailable: '+$name)}
        if($Availability.Source.SHA512 -cnotmatch '\A[a-f0-9]{128}\z'){throw 'PowerShellReleaseSourceUnavailable'}
        # PSMutant-Equivalent: -cnotmatch -> -notmatch: This pattern matches only digits and periods, which have no case.
        if("$($target['PowerShellNative'])" -cnotmatch '\A\d+\.\d+\.\d+\z'){throw 'PowerShellNativeSourceUnpinned'}
        if("$($target['PowerShellNative_SHA512'])" -cnotmatch '\A[a-f0-9]{128}\z'){throw 'PowerShellNativeSourceUnpinned'}
        $target.PowerShellSource_SHA512=$Availability.Source.SHA512
        $null=$target.Remove('PowerShell_SHA256')
        $sourceBuilt.Add($rid)
    }
    [pscustomobject]@{HostLock=[ordered]@{SchemaVersion=1;Source='https://github.com/PowerShell/PowerShell/releases';StableVersion=$version;Preview=[ordered]@{Version=$next;Available=[bool]$Availability.NextPreview.Available};Hosts=$hosts.ToArray()};ImageLock=$image;Stable=$version;PreviewAvailable=[bool]$Availability.NextPreview.Available;SourceBuilt=[string[]]$sourceBuilt.ToArray()}
}

function Update-QuietPowerShellCiLock {
    <# .SYNOPSIS Verifies current releases before writing only PowerShell locks and version-bound backups.
    .PARAMETER WorkspaceRoot Checkout owning the lock files.
    .PARAMETER PlanOnly Query availability and return the proposed documents without writes.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$WorkspaceRoot,[switch]$PlanOnly)
    if(!$PSCmdlet.ShouldProcess($WorkspaceRoot,'Verify published PowerShell resources and update selected locks')){return}
    $imagePath=[IO.Path]::Combine($WorkspaceRoot,'build/ci-images.lock.json')
    $hostPath=[IO.Path]::Combine($WorkspaceRoot,'build/powershell-hosts.lock.json')
    $image=Get-Content -LiteralPath $imagePath -Raw -Encoding utf8|ConvertFrom-Json
    $availability=Get-QuietPowerShellReleaseResources -Confirm:$false
    $plan=New-QuietPowerShellResourcePlan -Availability $availability -ImageLock $image
    if($PlanOnly){return $plan}
    foreach($item in @(@{Path=$hostPath;Data=$plan.HostLock},@{Path=$imagePath;Data=$plan.ImageLock})){
        $original=[IO.File]::ReadAllBytes($item.Path)
        $text=(ConvertTo-QuietLfText ($item.Data|ConvertTo-Json -Depth (Get-QuietPowerShellLockDepth)))+"`n"
        # GetBytes never emits a byte order mark.
        $bytes=[Text.Encoding]::UTF8.GetBytes($text)
        if([Linq.Enumerable]::SequenceEqual[byte]($original,$bytes)){continue}
        $backup=$item.Path+'.bak-'+[DateTimeOffset]::UtcNow.ToString('yyyyMMddHHmmssfff')
        [IO.File]::WriteAllBytes($backup,$original)
        $temporary=$item.Path+'.tmp-'+[guid]::NewGuid().ToString('N')
        # Deleting a temporary file that the move consumed is a no-op.
        try{[IO.File]::WriteAllBytes($temporary,$bytes);[IO.File]::Move($temporary,$item.Path,$true)}finally{[IO.File]::Delete($temporary)}
    }
    [pscustomobject]@{Stable=$plan.Stable;PreviewAvailable=$plan.PreviewAvailable;SourceBuilt=$plan.SourceBuilt;Updated=$true}
}

function Get-QuietPowerShellLockDepth {
    <#
    .SYNOPSIS
    Returns the common serialization depth for the cloned image lock and both output locks.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param()
    20
}

Export-ModuleMember -Function Get-QuietPowerShellReleaseResources,New-QuietPowerShellResourcePlan,Update-QuietPowerShellCiLock
