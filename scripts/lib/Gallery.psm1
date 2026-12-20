#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ModulePackage.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'GalleryRelease.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RuntimeTargets.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
function Get-QuietGalleryModuleIdentity {
    <#
    .SYNOPSIS
    Reads the shared package identity from a script module and its literal sibling manifest.
    .PARAMETER ModulePath
    Existing .psm1; package preparation requires its matching manifest.
    #>
    param([Parameter(Mandatory)][string]$ModulePath)
    Get-QuietModulePackageIdentity -Path $ModulePath -RequireManifest
}

function Copy-QuietGalleryCoreModule {
    <#
    .SYNOPSIS
    Copies Core into a package staging directory while preserving its existing Gallery identity and source bytes.
    .PARAMETER SourceDirectory
    Verified internal Core package directory produced by New-WorkspacePackage.ps1.
    .PARAMETER ModuleDirectory
    New staging directory whose leaf name must match the source script module's package name.
    #>
    param([Parameter(Mandatory)][string]$SourceDirectory,[Parameter(Mandatory)][string]$ModuleDirectory)
    $module=Get-ChildItem -LiteralPath $SourceDirectory -File -Filter '*.psm1'
    if(@($module).Count -ne 1){throw 'GallerySourceRootModuleInvalid'}
    $before=Get-QuietGalleryModuleIdentity $module.FullName
    if([IO.Path]::GetFileName([IO.Path]::TrimEndingDirectorySeparator($ModuleDirectory)) -cne $before.Name){throw 'GalleryStagingNameInvalid'}
    if(Test-Path -LiteralPath $ModuleDirectory){throw 'GalleryStagingAlreadyExists'}
    Copy-Item -LiteralPath $SourceDirectory -Destination $ModuleDirectory -Recurse
    $after=Get-QuietGalleryModuleIdentity ([IO.Path]::Combine($ModuleDirectory,($before.Name+'.psm1')))
    if($after.Name -cne $before.Name -or $after.GUID -cne $before.GUID -or $after.Version -cne $before.Version){throw 'GalleryStagedIdentityChanged'}
}

function Read-QuietGalleryEntryBytes {
    <#
    .SYNOPSIS
    Reads one archive entry into memory after checking that it exists and stays within its size limit.
    .PARAMETER Entry
    Archive entry, or null when the archive has no such entry.
    .PARAMETER MaximumBytes
    Largest accepted uncompressed size.
    .PARAMETER ErrorId
    Error thrown for a missing or oversized entry.
    #>
    param([IO.Compression.ZipArchiveEntry]$Entry,[long]$MaximumBytes,[string]$ErrorId)
    if(!$Entry -or $Entry.Length -gt $MaximumBytes){throw $ErrorId}
    $memory=[IO.MemoryStream]::new()
    $stream=$Entry.Open()
    try{[void]$stream.CopyToAsync($memory).GetAwaiter().GetResult()}finally{$stream.Dispose()}
    return ,$memory.ToArray()
}

function Read-QuietGalleryEntryText {
    <#
    .SYNOPSIS
    Reads one bounded archive entry as strict UTF-8 text; invalid bytes fail instead of being replaced.
    .PARAMETER Entry
    Archive entry, or null when the archive has no such entry.
    .PARAMETER MaximumBytes
    Largest accepted uncompressed size.
    .PARAMETER ErrorId
    Error thrown for a missing or oversized entry.
    #>
    param([IO.Compression.ZipArchiveEntry]$Entry,[long]$MaximumBytes,[string]$ErrorId)
    $bytes=Read-QuietGalleryEntryBytes $Entry $MaximumBytes $ErrorId
    # PSMutant-Equivalent: $false -> $true: The preamble setting affects encoding only. This StreamReader only decodes bytes.
    $reader=[IO.StreamReader]::new([IO.MemoryStream]::new($bytes),[Text.UTF8Encoding]::new($false,$true))
    try{return $reader.ReadToEnd()}finally{$reader.Dispose()}
}

function Get-QuietGalleryEntryHash {
    <#
    .SYNOPSIS
    Streams one archive entry through SHA-256 and returns the upper-case hexadecimal digest.
    .PARAMETER Entry
    Existing archive entry.
    #>
    param([IO.Compression.ZipArchiveEntry]$Entry)
    $stream=$Entry.Open()
    try{return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream))}finally{$stream.Dispose()}
}

function Read-QuietGalleryManifest {
    <#
    .SYNOPSIS
    Reads a bounded, data-only module manifest from an archive without importing its code.
    .PARAMETER Entry
    Exact public manifest entry.
    #>
    param([IO.Compression.ZipArchiveEntry]$Entry)
    $text=Read-QuietGalleryEntryText $Entry 65536 'GalleryModuleManifestInvalid'
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($text,[ref]$tokens,[ref]$errors)
    $statement=$($ast.EndBlock.Statements)
    # A manifest is exactly one pure hashtable expression: no command, pipeline, assignment or syntax error.
    $expression=if(!$errors.Count -and $statement -is [Management.Automation.Language.PipelineAst]){$statement.GetPureExpression()}
    if($expression -isnot [Management.Automation.Language.HashtableAst]){throw 'GalleryModuleManifestInvalid'}
    try{return $expression.SafeGetValue()}catch{throw 'GalleryModuleManifestInvalid'}
}

function Get-QuietGalleryVersion {
    <#
    .SYNOPSIS
    Validates a Gallery-compatible stable or prerelease version without losing its suffix.
    .PARAMETER Version
    Numeric three-part version with an optional alphanumeric/hyphen prerelease label.
    #>
    param([string]$Version)
    # PSMutant-Equivalent: -cnotmatch -> -notmatch: Both ASCII cases are present. The semver parser rejects non-ASCII case variants of the label.
    if($Version -cnotmatch '^(\d+\.\d+\.\d+)(?:-([A-Za-z][A-Za-z0-9-]*))?$'){throw 'GalleryReleaseVersionMismatch'}
    $base=$Matches[1];$label=if($Matches.ContainsKey(2)){$Matches[2]}else{''}
    try{$null=[semver]$Version}catch{throw 'GalleryReleaseVersionMismatch'}
    return @{Version=$Version;BaseVersion=$base;Prerelease=$label}
}
function New-QuietGalleryPreviewVersion {
    <#
    .SYNOPSIS
    Creates a Gallery-compatible, lexically ordered preview identity without changing the target release.
    .PARAMETER BaseVersion
    Three-part numeric target release, without a prerelease label.
    .PARAMETER BuildNumber
    Positive workflow run number, at most eight decimal digits.
    .PARAMETER Attempt
    Positive packaging attempt, at most four decimal digits; changes on a workflow rerun.
    #>
    param([string]$BaseVersion,[string]$BuildNumber,[string]$Attempt='1')
    $info=Get-QuietGalleryVersion $BaseVersion
    if($info.Prerelease){throw 'GalleryPreviewBaseVersionInvalid'}
    $build=[long]::new()
    $retry=[long]::new()
    # .NET number parsing accepts trailing NUL characters, so the digit pattern is checked first.
    # PSMutant-Equivalent: -cnotmatch -> -notmatch: Only ASCII digits are accepted. None has a case variant.
    if($BuildNumber -cnotmatch '^[0-9]+\z' -or ![long]::TryParse($BuildNumber,[Globalization.NumberStyles]::None,[Globalization.CultureInfo]::InvariantCulture,[ref]$build) -or $build -lt 1 -or $build -gt 99999999){throw 'GalleryPreviewCounterInvalid'}
    # PSMutant-Equivalent: -cnotmatch -> -notmatch: Only ASCII digits are accepted. None has a case variant.
    if($Attempt -cnotmatch '^[0-9]+\z' -or ![long]::TryParse($Attempt,[Globalization.NumberStyles]::None,[Globalization.CultureInfo]::InvariantCulture,[ref]$retry) -or $retry -lt 1 -or $retry -gt 9999){throw 'GalleryPreviewAttemptInvalid'}
    return '{0}-preview{1:D8}a{2:D4}' -f $BaseVersion,$build,$retry
}
function Set-QuietGalleryStagedPrerelease {
    <#
    .SYNOPSIS
    Changes only the prerelease identity of an explicitly staged module manifest, preserving its numeric version and GUID.
    .PARAMETER Path
    Manifest in the package staging directory; callers never pass a source manifest.
    .PARAMETER Prerelease
    Alphanumeric prerelease label, without a delimiter, dots or build metadata.
    #>
    param([string]$Path,[string]$Prerelease)
    if($Prerelease -cnotmatch '^[A-Za-z][A-Za-z0-9]*\z'){throw 'GalleryPreviewLabelInvalid'}
    $before=Import-PowerShellDataFile -LiteralPath $Path
    Update-ModuleManifest -Path $Path -Prerelease $Prerelease -ErrorAction Stop
    $text=[IO.File]::ReadAllTextAsync($Path,[Text.Encoding]::UTF8).GetAwaiter().GetResult()
    [void][IO.File]::WriteAllTextAsync($Path,(ConvertTo-QuietLfText $text),[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
    $after=Import-PowerShellDataFile -LiteralPath $Path
    if([string]$before.ModuleVersion -cne [string]$after.ModuleVersion -or [string]$before.GUID -cne [string]$after.GUID -or (Get-QuietGalleryModuleVersion $after) -cne ([string]$before.ModuleVersion+'-'+$Prerelease)){throw 'GalleryStagedIdentityChanged'}
}
function Get-QuietGalleryModuleVersion {
    <#
    .SYNOPSIS
    Combines ModuleVersion and PSData.Prerelease into the actual package identity.
    .PARAMETER Manifest
    Safely imported module data; never executable module code.
    #>
    param([Collections.IDictionary]$Manifest)
    # A manifest without ModuleVersion fails the version check below; strict mode refuses the absent key read as a member.
    $version=[string]$Manifest['ModuleVersion']
    if($version -notmatch '^\d+\.\d+\.\d+$'){throw 'GalleryReleaseVersionMismatch'}
    $data=$Manifest['PrivateData']
    $psData=if($data -is [Collections.IDictionary]){$data['PSData']}
    $suffix=if($psData -is [Collections.IDictionary]){[string]$psData['Prerelease']}
    if($suffix){$version+='-'+$suffix}
    return (Get-QuietGalleryVersion $version).Version
}
function Read-QuietGalleryXml {
    <#
    .SYNOPSIS
    Reads bounded package XML with external entities and DTDs disabled.
    .PARAMETER Entry
    The package nuspec entry.
    #>
    param([IO.Compression.ZipArchiveEntry]$Entry)
    if(!$Entry){throw 'GalleryNuspecMissing'}
    $text=Read-QuietGalleryEntryText $Entry 65536 'GalleryNuspecTooLarge'
    $settings=[Xml.XmlReaderSettings]::new();$settings.DtdProcessing=[Xml.DtdProcessing]::Prohibit;$settings.XmlResolver=$null;$settings.MaxCharactersInDocument=$text.Length
    $xmlReader=[Xml.XmlReader]::Create([IO.StringReader]::new($text),$settings)
    try{$xml=[Xml.XmlDocument]::new();$xml.XmlResolver=$null;$xml.Load($xmlReader);return ,$xml}
    catch{throw [IO.InvalidDataException]::new('GalleryNuspecUnsafeXml',$_.Exception)}
    finally{$xmlReader.Dispose()}
}

function Read-QuietGalleryPackagePlan {
    <#
    .SYNOPSIS
    Reads the bounded package-set.json of a prepared directory and checks its schema and release version.
    .PARAMETER Directory
    Full path of the prepared package directory.
    .PARAMETER Version
    Optional release version the plan must name exactly.
    #>
    param([string]$Directory,[string]$Version)
    $planPath=[IO.Path]::Combine($Directory,'package-set.json')
    if((Get-Item -LiteralPath $planPath).Length -gt 1MB){throw 'GalleryPlanTooLarge'}
    $plan=Get-Content -LiteralPath $planPath -Encoding utf8 -Raw|ConvertFrom-Json
    $release=Get-QuietGalleryVersion $plan.Version
    # PSMutant-Equivalent: -cne -> -ne: The base version extracted by Get-QuietGalleryVersion contains only digits and periods.
    if($plan.BaseVersion -cne $release.BaseVersion){throw 'GalleryReleaseVersionMismatch'}
    if($plan.SchemaVersion -ne 1 -or ($Version -and $plan.Version -cne $Version)){throw 'GalleryReleaseVersionMismatch'}
    $plan
}

function Assert-QuietGalleryTargetSet {
    <#
    .SYNOPSIS
    Requires the plan to list exactly the required runtime targets, each with its apphost and PTY policy.
    .PARAMETER Targets
    Runtime targets named by the plan.
    .PARAMETER Required
    Runtime targets the package must carry; empty for a business package.
    #>
    param([object[]]$Targets,[object[]]$Required)
    if($Targets.Count -ne $Required.Count){throw 'GalleryTargetSetIncomplete'}
    foreach($target in $Required){
        $actual=$Targets|Where-Object Rid -CEQ $target.Rid
        if(@($actual).Count -ne 1 -or $actual.Apphost -cne $target.Apphost -or $actual.Pty -ne $target.Pty){throw 'GalleryTargetSetInvalid'}
    }
}

function Get-QuietGalleryArchiveNames {
    <#
    .SYNOPSIS
    Checks every archive entry for unsafe paths, duplicates, size limits and development files, and returns the entry names.
    .PARAMETER Archive
    Open package archive.
    .PARAMETER MaximumEntries
    Largest accepted number of entries.
    .PARAMETER MaximumEntryBytes
    Largest accepted uncompressed size of one entry.
    .PARAMETER MaximumTotalBytes
    Largest accepted uncompressed size of all entries together.
    #>
    param([IO.Compression.ZipArchive]$Archive,[int]$MaximumEntries=10000,[long]$MaximumEntryBytes=128MB,[long]$MaximumTotalBytes=512MB)
    if($Archive.Entries.Count -gt $MaximumEntries){throw 'GalleryPackageEntryLimit'}
    $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase);$bytes=0L
    foreach($entry in $Archive.Entries){
        $name=[Uri]::UnescapeDataString($entry.FullName)
        $bytes+=$entry.Length
        if($name -match '(^/|\\|:|(^|/)\.\.(/|$)|[\x00-\x1f])' -or !$names.Add($name) -or $entry.Length -gt $MaximumEntryBytes -or $bytes -gt $MaximumTotalBytes){throw 'GalleryPackageUnsafeEntry'}
        if($name -match '(^|/)(engine|fixture|engine-tests|artifacts|\.git)/' -and $name -notlike 'lib/engine/*'){throw 'GalleryPackageContainsDevelopmentFiles'}
    }
    return ,$names
}

function ConvertTo-QuietGalleryDependency {
    <#
    .SYNOPSIS
    Normalizes a module dependency, given as a name or a ModuleName/ModuleVersion table, to its name and minimum version.
    .PARAMETER Dependency
    Declared or embedded RequiredModules item; pinned or bounded versions are not supported.
    #>
    param($Dependency)
    if($Dependency -is [string]){return [pscustomobject]@{Name=$Dependency;Minimum=''}}
    if($Dependency -isnot [Collections.IDictionary] -or $Dependency['RequiredVersion'] -or $Dependency['MaximumVersion']){throw 'GalleryDependencyFormatUnsupported'}
    [pscustomobject]@{Name=[string]$Dependency['ModuleName'];Minimum=[string]$Dependency['ModuleVersion']}
}

function Assert-QuietGalleryDependencies {
    <#
    .SYNOPSIS
    Requires the declared, embedded manifest and nuspec dependencies to name the same modules with the same minimum versions.
    .PARAMETER Declared
    Dependencies of the publication target in the workspace catalogue.
    .PARAMETER Embedded
    Non-null RequiredModules of the packaged manifest.
    .PARAMETER Nodes
    Nuspec dependency elements.
    #>
    param([object[]]$Declared,[object[]]$Embedded,[object[]]$Nodes)
    $expected=@($Declared|Where-Object {$null -ne $_}|ForEach-Object {ConvertTo-QuietGalleryDependency $_})
    $manifest=@($Embedded|ForEach-Object {ConvertTo-QuietGalleryDependency $_})
    if($expected.Count -ne $Nodes.Count -or $manifest.Count -ne $expected.Count){throw 'GalleryDependencyMismatch'}
    foreach($dependency in $expected){
        $actual=$Nodes|Where-Object {$_.GetAttribute('id') -ceq $dependency.Name}
        $values=$manifest|Where-Object Name -CEQ $dependency.Name
        if(@($actual).Count -ne 1 -or @($values).Count -ne 1 -or $values.Minimum -cne $dependency.Minimum){throw 'GalleryDependencyMismatch'}
        $range=$actual.GetAttribute('version').Replace(' ','')
        if($dependency.Minimum -and $range -cnotin @($dependency.Minimum,('['+$dependency.Minimum+',)'))){throw 'GalleryDependencyMismatch'}
    }
}

function Assert-QuietGalleryBuildOutputs {
    <#
    .SYNOPSIS
    Checks every declared build output of the package against its build receipt: source project, binary sizes and SHA-256.
    .PARAMETER Archive
    Open package archive.
    .PARAMETER Target
    Publication target, with its catalogue project and manifest BuildProjects.
    .PARAMETER Workspace
    Workspace root against which the source project path is expressed.
    #>
    param([IO.Compression.ZipArchive]$Archive,$Target,[string]$Workspace)
    $sourceProject=[IO.Path]::GetRelativePath($Workspace,(Resolve-QuietWorkspacePath $Workspace $Target.Project)).Replace([string][IO.Path]::DirectorySeparatorChar,'/')
    # A manifest may declare no BuildProjects: the indexers read it as $null, over which foreach does not iterate.
    foreach($buildProject in $Target.Manifest['PrivateData']?['QuietCli']?['BuildProjects']){
        foreach($output in $buildProject.Outputs.Values){
            $prefix=[string]$output+'/'
            $receipt=Read-QuietGalleryEntryText $Archive.GetEntry($prefix+'build-manifest.json') 1MB 'GalleryBusinessBuildManifestMissing'|ConvertFrom-Json
            if($receipt.Project -cne ($sourceProject+'/'+$buildProject.Project) -or !$receipt.Binaries.Count){throw 'GalleryBusinessBuildManifestInvalid'}
            foreach($binary in $receipt.Binaries){
                if($binary.Path -match '(^/|\\|:|(^|/)\.\.(/|$))'){throw 'GalleryBusinessBinaryPathInvalid'}
                $entry=$Archive.GetEntry($prefix+$binary.Path)
                if(!$entry -or $entry.Length -ne $binary.Bytes){throw 'GalleryBusinessBinaryMissing'}
                if((Get-QuietGalleryEntryHash $entry) -cne $binary.SHA256){throw 'GalleryBusinessBinaryIntegrityFailed'}
            }
        }
    }
}

function Assert-QuietGalleryReadyToRunImage {
    <#
    .SYNOPSIS
    Requires a bounded managed image whose CLR header points to a ReadyToRun native header with its RTR signature.
    .PARAMETER Entry
    Packaged QuietCli.Engine.dll of one runtime slot.
    #>
    param([IO.Compression.ZipArchiveEntry]$Entry)
    $bytes=Read-QuietGalleryEntryBytes $Entry 32MB 'GalleryReadyToRunImageMissing'
    $pe=[Reflection.PortableExecutable.PEReader]::new([IO.MemoryStream]::new($bytes))
    try{
        $header=$pe.PEHeaders.CorHeader
        if(!$header -or $header.ManagedNativeHeaderDirectory.Size -lt 16){throw 'GalleryReadyToRunHeaderMissing'}
        $native=$pe.GetSectionData($header.ManagedNativeHeaderDirectory.RelativeVirtualAddress).GetReader()
        if($native.ReadUInt32() -ne 0x00525452){throw 'GalleryReadyToRunSignatureInvalid'}
    }finally{$pe.Dispose()}
}

function Assert-QuietGalleryReadyToRun {
    <#
    .SYNOPSIS
    Requires a Release ReadyToRun receipt and image for one runtime identifier in the lib/engine slot.
    .PARAMETER Archive
    Open Core package archive.
    .PARAMETER Rid
    Runtime identifier the slot must have been compiled for.
    #>
    param([IO.Compression.ZipArchive]$Archive,[string]$Rid)
    $prefix='lib/engine/'+$Rid+'/'
    $build=Read-QuietGalleryEntryText $Archive.GetEntry($prefix+'build-manifest.json') 1MB 'GalleryReadyToRunManifestMissing'|ConvertFrom-Json
    if(!$build.ReadyToRun -or $build.RuntimeIdentifier -cne $Rid -or $build.Configuration -cne 'Release'){throw 'GalleryReadyToRunTargetMismatch'}
    Assert-QuietGalleryReadyToRunImage $Archive.GetEntry($prefix+'QuietCli.Engine.dll')
}

function Assert-QuietGalleryCorePayload {
    <#
    .SYNOPSIS
    Requires the Core engine files of the lib/engine slot, no file of the removed net10.0 slot lib/inprocess and, for every runtime target, its apphost, SQLite and PTY payloads.
    .PARAMETER Archive
    Open Core package archive.
    .PARAMETER Names
    Validated entry names of the archive.
    .PARAMETER Targets
    Runtime targets named by the plan.
    .PARAMETER ReadyToRun
    Also requires ReadyToRun receipts and images for every target.
    #>
    param([IO.Compression.ZipArchive]$Archive,[Collections.Generic.HashSet[string]]$Names,[object[]]$Targets,[switch]$ReadyToRun)
    foreach($file in @('QuietCli.Engine.dll','QuietCli.Engine.runtimeconfig.json','protocol.json','build-manifest.json')){
        if(!$Names.Contains('lib/engine/'+$file)){throw ('GalleryIntegratedEngineMissing: lib/engine/'+$file)}
    }
    # A stale local build of the removed net10.0 engine would otherwise ship beside the supported one.
    foreach($name in $Names){if($name.StartsWith('lib/inprocess/',[StringComparison]::Ordinal)){throw ('GalleryRemovedEngineSlotPresent: '+$name)}}
    foreach($target in $Targets){
        foreach($file in @('QuietCli.Engine.dll',$target.Apphost,'build-manifest.json')){
            if(!$Names.Contains('lib/engine/'+$target.Rid+'/'+$file)){throw ('GalleryRuntimeMissing: '+$target.Rid+'/'+$file)}
        }
        $sqlite=if($target.Rid -like 'win-*'){'e_sqlite3.dll'}else{'libe_sqlite3.so'}
        if(!$Names.Contains('resources/runtime/runtimes/'+$target.Rid+'/native/'+$sqlite)){throw 'GallerySqliteMissing'}
        if($target.Pty -and !$Names.Contains('resources/transport/'+$target.Rid+'/quietcli-pty')){throw 'GalleryPtyMissing'}
        if($ReadyToRun){Assert-QuietGalleryReadyToRun $Archive $target.Rid}
    }
}

function Test-QuietGalleryPackageSet {
    <#
    .SYNOPSIS
    Verifies the public Core nupkg, package identity, dependencies and architecture payloads without importing code.
    .PARAMETER PackageDirectory
    Prepared directory containing package-set.json and exactly one installable Core nupkg.
    .PARAMETER Version
    Optional release version required by the tag or manual workflow.
    #>
    param([string]$PackageDirectory,[string]$Version)
    $directory=[IO.Path]::GetFullPath($PackageDirectory,$PWD.Path)
    $plan=Read-QuietGalleryPackagePlan $directory $Version
    $workspace=[IO.Path]::GetFullPath(([IO.Path]::Combine($PSScriptRoot,'../..')))
    $selector=if($plan.PSObject.Properties['Module']){[string]$plan.Module}else{'Core'}
    $target=Select-QuietGalleryReleaseTargets -WorkspaceRoot $workspace -Module $selector
    if(@($target).Count -ne 1){throw 'GallerySinglePackageRequired'}
    $corePackage=$target.Component -ceq 'Core'
    Assert-QuietGalleryTargetSet $plan.Targets @(if($corePackage){Get-QuietRuntimeTargets $workspace})
    if($plan.Packages.Count -ne 1 -or @(Get-ChildItem -LiteralPath $directory -File -Filter '*.nupkg').Count -ne 1){throw 'GalleryPackageSetInvalid'}
    $package=$($plan.Packages)
    if($package.Module -cne $target.Module -or $package.File -cne ($package.Module+'.'+$plan.Version+'.nupkg')){throw 'GalleryPackageIdentityInvalid'}
    $path=[IO.Path]::Combine($directory,$package.File)
    if((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $package.SHA256){throw 'GalleryPackageIntegrityFailed'}
    $zip=[IO.Compression.ZipFile]::OpenRead($path)
    try{
        $names=Get-QuietGalleryArchiveNames $zip
        $metadata=Read-QuietGalleryXml $zip.GetEntry($package.Module+'.nuspec')
        $id=$metadata.SelectSingleNode("//*[local-name()='metadata']/*[local-name()='id']").InnerText
        $versionNode=$metadata.SelectSingleNode("//*[local-name()='metadata']/*[local-name()='version']").InnerText
        if($id -cne $package.Module -or $versionNode -cne $plan.Version){throw 'GalleryNuspecIdentityMismatch'}
        $nodes=@($metadata.SelectNodes("//*[local-name()='dependency']"))
        $manifest=Read-QuietGalleryManifest $zip.GetEntry($package.Module+'.psd1')
        if($manifest.RootModule -cne ($package.Module+'.psm1') -or !$names.Contains($package.Module+'.psm1') -or (Get-QuietGalleryModuleVersion $manifest) -cne $plan.Version -or [string]$manifest.GUID -cne [string]$target.Manifest.GUID -or $names.Contains('QuietCli.psd1') -or $names.Contains('QuietCli.psm1')){throw 'GalleryModuleIdentityMismatch'}
        $embedded=@($manifest['RequiredModules']|Where-Object {$null -ne $_})
        # Core is the root of the dependency graph, whatever the catalogue declares.
        if($corePackage -and ($nodes.Count -or $embedded.Count)){throw 'GalleryCoreDependencyUnexpected'}
        Assert-QuietGalleryDependencies $target.Dependencies $embedded $nodes
        Assert-QuietGalleryBuildOutputs $zip $target $workspace
        if($corePackage){Assert-QuietGalleryCorePayload $zip $names $plan.Targets -ReadyToRun:([bool]($plan.PSObject.Properties['ReadyToRun']?.Value))}
    }finally{$zip.Dispose()}
    $plan
}

function New-QuietGalleryClient {
    <#
    .SYNOPSIS
    Creates the HTTP client for a bounded Gallery identity lookup.
    #>
    [CmdletBinding()]
    [OutputType([Net.Http.HttpClient])]
    param()
    $client=[Net.Http.HttpClient]::new()
    $client.Timeout=[TimeSpan]::FromSeconds(30)
    $client
}

function Invoke-QuietGalleryHttpStatus {
    <#
    .SYNOPSIS
    Sends one bounded HTTP GET and returns only its status code; the network adapter of the remote identity lookup.
    .PARAMETER Uri
    Absolute request URI.
    #>
    param([string]$Uri)
    $client=New-QuietGalleryClient
    try{
        $response=$client.GetAsync($Uri,[Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        try{return [int]$response.StatusCode}finally{$response.Dispose()}
    }finally{$client.Dispose()}
}

function Get-QuietGalleryRemoteIdentity {
    <#
    .SYNOPSIS
    Reads only the public package identity; distinguishes an absent release from a network or service failure.
    .PARAMETER Module
    Validated public module name.
    .PARAMETER Version
    Validated release version.
    #>
    param([string]$Module,[string]$Version)
    $allowed=@(Get-QuietGalleryReleaseTargets ([IO.Path]::GetFullPath(([IO.Path]::Combine($PSScriptRoot,'../..'))))).Module
    if($Module -cnotin $allowed){throw 'InvalidGalleryRemoteIdentity'}
    $null=Get-QuietGalleryVersion $Version
    $status=Invoke-QuietGalleryHttpStatus "https://www.powershellgallery.com/api/v2/Packages(Id='$Module',Version='$Version')"
    if($status -eq 404){return $false}
    if($status -lt 200 -or $status -gt 299){throw ('GalleryPreflightHttpFailure: '+$status)}
    return $true
}

Export-ModuleMember -Function Get-QuietGalleryModuleIdentity,Copy-QuietGalleryCoreModule,Read-QuietGalleryManifest,Get-QuietGalleryVersion,New-QuietGalleryPreviewVersion,Set-QuietGalleryStagedPrerelease,Get-QuietGalleryModuleVersion,Read-QuietGalleryXml,Test-QuietGalleryPackageSet,Get-QuietGalleryRemoteIdentity
