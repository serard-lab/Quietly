#requires -Version 7.7
function Send-QuietGitHubReleaseRequest {
    <#
    .SYNOPSIS
    Sends one authenticated GitHub request without retries or credential output.
    .PARAMETER Method
    REST method.
    .PARAMETER Uri
    GitHub API or release-upload endpoint selected by the caller.
    .PARAMETER Body
    Optional JSON request object.
    .PARAMETER InFile
    Optional verified asset streamed from disk.
    #>
    param([string]$Method,[string]$Uri,[object]$Body,[string]$InFile)
    if([string]::IsNullOrWhiteSpace($env:GH_TOKEN)){throw 'GitHubReleaseTokenRequired'}
    $options=@{Method=$Method;Uri=$Uri;Headers=@{Authorization='Bearer '+$env:GH_TOKEN;Accept='application/vnd.github+json';'X-GitHub-Api-Version'='2022-11-28'};ErrorAction='Stop';MaximumRetryCount=0;TimeoutSec=300}
    if($InFile){$options.InFile=$InFile;$options.ContentType='application/octet-stream'}
    elseif($null -ne $Body){$options.Body=[Text.Encoding]::UTF8.GetBytes(($Body|ConvertTo-Json -Depth 8 -Compress));$options.ContentType='application/json; charset=utf-8'}
    Invoke-RestMethod @options
}

function Publish-QuietGitHubRelease {
    <#
    .SYNOPSIS
    Publishes one tag-bound release only after all verified assets have been uploaded to a draft.
    .PARAMETER Tag
    Existing independently versioned module tag.
    .PARAMETER Revision
    Exact qualified commit to which the remote tag must peel.
    .PARAMETER Assets
    Verified local files to attach without rebuilding or replacing existing assets.
    .PARAMETER Version
    Exact package version determining prerelease status.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Tag,[Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{40}\z')][string]$Revision,
        [Parameter(Mandatory)][string[]]$Assets,[Parameter(Mandatory)][string]$Version)
    if($Tag -cnotmatch '\AQuietly(?:\.[A-Za-z0-9_.-]+)?/v(.+)\z' -or $Matches[1] -cne $Version){throw 'GitHubReleaseTagVersionMismatch'}
    $null=[semver]$Version
    if(!$Assets.Count -or $Assets.Count -gt 10){throw 'GitHubReleaseAssetsInvalid'}
    $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $files=@(foreach($path in $Assets){
        $file=Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if($file.PSIsContainer -or $file.Attributes -band [IO.FileAttributes]::ReparsePoint -or $file.Length -ge 2GB -or !$names.Add($file.Name)){throw 'GitHubReleaseAssetsInvalid'}
        [pscustomobject]@{Path=$file.FullName;Name=$file.Name;Size=$file.Length;Digest='sha256:'+(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}
    })
    if(!$PSCmdlet.ShouldProcess($Tag,'Create GitHub release with verified Gallery assets')){return}
    $api='https://api.github.com/repos/FrenchExDev2/Quietly'
    $escaped=[Uri]::EscapeDataString($Tag)
    $reference=Send-QuietGitHubReleaseRequest -Method GET -Uri "$api/git/ref/tags/$escaped"
    $target=$reference.object
    for($depth=0;$target.type -ceq 'tag' -and $depth -lt 4;$depth++){
        if($target.sha -cnotmatch '\A[a-f0-9]{40}\z'){throw 'GitHubReleaseTagInvalid'}
        $target=(Send-QuietGitHubReleaseRequest -Method GET -Uri "$api/git/tags/$($target.sha)").object
    }
    if($target.type -cne 'commit' -or $target.sha -cne $Revision){throw 'GitHubReleaseRevisionMismatch'}
    $release=$null
    try{$release=Send-QuietGitHubReleaseRequest -Method GET -Uri "$api/releases/tags/$escaped"}catch{
        if([int]$_.Exception.Response.StatusCode -ne 404){throw}
    }
    # Existing releases/drafts require deliberate recovery; never replace published bytes.
    if($null -ne $release){throw 'GitHubReleaseAlreadyExists'}
    $body="Verified PowerShell Gallery package for ``$Tag``.`n`nQualified revision: ``$Revision``.`n`nThe attached nupkg is the exact package published on PowerShell Gallery. package-set.json records its SHA-256; publication.json records successful publication."
    $release=Send-QuietGitHubReleaseRequest -Method POST -Uri "$api/releases" -Body @{
        tag_name=$Tag;target_commitish=$Revision;name=$Tag;body=$body;draft=$true;prerelease=$Version.Contains('-');make_latest='false'
    }
    if($release.id -isnot [long] -and $release.id -isnot [int] -or $release.id -le 0 -or !$release.draft -or $release.tag_name -cne $Tag){throw 'GitHubReleaseDraftInvalid'}
    foreach($file in $files){
        $asset=Send-QuietGitHubReleaseRequest -Method POST -Uri ('https://uploads.github.com/repos/FrenchExDev2/Quietly/releases/'+$release.id+'/assets?name='+[Uri]::EscapeDataString($file.Name)) -InFile $file.Path
        if($asset.name -cne $file.Name -or $asset.state -cne 'uploaded' -or $asset.size -ne $file.Size -or $asset.digest -cne $file.Digest){throw 'GitHubReleaseAssetMismatch'}
    }
    $published=Send-QuietGitHubReleaseRequest -Method PATCH -Uri "$api/releases/$($release.id)" -Body @{draft=$false;make_latest='false'}
    if($published.draft -or $published.tag_name -cne $Tag -or $published.prerelease -ne $Version.Contains('-')){throw 'GitHubReleasePublicationMismatch'}
    [pscustomobject]@{Tag=$Tag;Revision=$Revision;Url=$published.html_url;Assets=@($files.Name);State='Published'}
}
function Assert-QuietGitHubReleaseContext {
    <#
    .SYNOPSIS
    Requires the tag push of the canonical repository at the qualified revision.
    .PARAMETER TriggerTag
    Module tag that started the release workflow.
    .PARAMETER Revision
    Exact qualified commit that the workflow must have checked out.
    .PARAMETER Environment
    Variables of the run; the process environment by default.
    #>
    param([Parameter(Mandatory)][string]$TriggerTag,[Parameter(Mandatory)][string]$Revision,[Collections.IDictionary]$Environment=[Environment]::GetEnvironmentVariables())
    if($Environment['GITHUB_REPOSITORY'] -cne 'FrenchExDev2/Quietly' -or $Environment['GITHUB_EVENT_NAME'] -cne 'push' -or $Environment['GITHUB_REF'] -cne ('refs/tags/'+$TriggerTag) -or $Environment['GITHUB_SHA'] -cne $Revision){throw 'GitHubReleaseWorkflowContextRequired'}
}

function Assert-QuietGalleryPublicationReceipt {
    <#
    .SYNOPSIS
    Requires the Gallery publication receipt of exactly one published module package with the expected hash.
    .PARAMETER Path
    publication.json written by the Gallery publication job.
    .PARAMETER Module
    Module the release tag names.
    .PARAMETER Version
    Version the release tag names.
    .PARAMETER SHA256
    Hash of the verified package the release attaches.
    #>
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Module,[Parameter(Mandatory)][string]$Version,[Parameter(Mandatory)][string]$SHA256)
    $file=Get-Item -LiteralPath $Path -Force
    if($file.Length -gt 32768 -or $file.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'GitHubReleasePublicationReceiptInvalid'}
    $receipt=Get-Content -LiteralPath $Path -Encoding utf8 -Raw|ConvertFrom-Json
    if($receipt.SchemaVersion -ne 1 -or $receipt.Repository -cne 'PSGallery' -or $receipt.State -cne 'Published' -or $receipt.Version -cne $Version -or @($receipt.Modules).Count -ne 1 -or @($receipt.Modules|Where-Object {$_.Module -cne $Module -or $_.State -cne 'Published' -or $_.SHA256 -cne $SHA256}).Count){throw 'GitHubReleasePublicationReceiptInvalid'}
}
Set-StrictMode -Version Latest
Export-ModuleMember -Function Publish-QuietGitHubRelease,Assert-QuietGitHubReleaseContext,Assert-QuietGalleryPublicationReceipt
