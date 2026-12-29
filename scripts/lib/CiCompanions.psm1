#requires -Version 7.7
Set-StrictMode -Version Latest
function Get-QuietCiCompanionOrder {
    <# .SYNOPSIS
    Topologically orders product dependencies and rejects cycles or unknown references.
    .PARAMETER Companions
    Validated companion map.
    .PARAMETER Roots
    Product roots required by the selected test suites.
    #>
    param([Collections.IDictionary]$Companions,[string[]]$Roots)
    $null = $Companions
    $visiting=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $visited=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $ordered=[Collections.Generic.List[string]]::new()
    function Invoke-CompanionVisit([string]$name) {
        if($name -cnotin $Companions.Keys){throw ('CiCompanionUnknown: '+$name)}
        if($visited.Contains($name)){return}
        if(!$visiting.Add($name)){throw ('CiCompanionCycle: '+$name)}
        foreach($dependency in $Companions[$name].requires){Invoke-CompanionVisit $dependency}
        [void]$visiting.Remove($name)
        [void]$visited.Add($name)
        $ordered.Add($name)
    }
    foreach($name in $Roots){Invoke-CompanionVisit $name}
    $ordered.ToArray()
}

function Get-QuietCiCompanionCataloguePath {
    <#
    .SYNOPSIS
    Finds the companion catalogue of a checkout, including legacy fixture layouts.
    .PARAMETER WorkspaceRoot
    Checkout whose companion declarations are requested.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $current=[IO.Path]::Combine($WorkspaceRoot,'build','companions.yaml')
    if([IO.File]::Exists($current)){return $current}
    $legacy=[IO.Path]::Combine($WorkspaceRoot,'build','companions.yml')
    if([IO.File]::Exists($legacy)){return $legacy}
}

function Read-QuietCiCompanions {
    <# .SYNOPSIS
    Reads the closed, duplicate-key-checked companion YAML without loading the product engine.
    .PARAMETER WorkspaceRoot
    Checkout owning the checksum-pinned YAML reader.
    .PARAMETER ConfigurationPath
    YAML declaration; defaults to build/companions.yaml in the selected checkout.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[string]$ConfigurationPath)
    if(!$ConfigurationPath){$ConfigurationPath=Get-QuietCiCompanionCataloguePath $WorkspaceRoot}
    if(!$ConfigurationPath){throw 'CiCompanionCatalogueMissing'}
    $file=Get-Item -LiteralPath $ConfigurationPath -Force -ErrorAction Stop
    if($file.Length -gt 262144 -or $file.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'CiCompanionsFileInvalid'}
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'Resources.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Ensure-QuietResource -WorkspaceRoot $WorkspaceRoot -RelativePath resources/yaml/YamlDotNet.dll -AssemblyType YamlDotNet.Serialization.DeserializerBuilder
    # Strict UTF-8: an invalid byte fails the read instead of decoding to U+FFFD.
    $strict=[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback)
    $text=[IO.File]::ReadAllText($file.FullName,$strict)
    $builder=[YamlDotNet.Serialization.DeserializerBuilder]::new().WithDuplicateKeyChecking().WithMaximumRecursion(32).WithAttemptingUnquotedStringTypeDeserialization()
    $document=$builder.Build().Deserialize($text)
    if($document -isnot [Collections.IDictionary] -or $document.Count -ne 3 -or $null -eq $document['schema'] -or $document['schema'].GetType() -notin @([byte],[int16],[int],[long],[uint16],[uint32],[uint64]) -or $document['schema'] -ne 1 -or $document['companions'] -isnot [Collections.IDictionary] -or !$document['companions'].Count -or $document['suites'] -isnot [Collections.IDictionary] -or !$document['suites'].Count){throw 'CiCompanionsSchemaInvalid'}
    $companions=[ordered]@{}
    foreach($name in $document['companions'].Keys){
        if($name -isnot [string] -or $name -cnotmatch '\A[A-Z][A-Za-z0-9]*\z' -or $name -ieq 'All'){throw 'CiCompanionNameInvalid'}
        $entry=$document['companions'][$name]
        if($entry -isnot [Collections.IDictionary]){throw ('CiCompanionDeclarationInvalid: '+$name)}
        foreach($key in $entry.Keys){if($key -cnotin @('src','test','requires','image','mutation','workstation')){throw ('CiCompanionFieldUnknown: '+$key)}}
        if($entry['requires'] -isnot [Collections.IList]){throw ('CiCompanionDependenciesInvalid: '+$name)}
        $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach($dependency in $entry['requires']){
            if($dependency -isnot [string] -or $dependency -ceq $name -or !$seen.Add($dependency)){throw ('CiCompanionDependenciesInvalid: '+$name)}
        }
        if($entry['image'] -cnotin @('base','overlay','none')){throw ('CiCompanionPolicyInvalid: '+$name)}
        $mutation=$entry['mutation']
        if($entry.ContainsKey('mutation')){
            if($mutation -isnot [Collections.IDictionary] -or $mutation.Count -ne 1){
                throw ('CiCompanionMutationInvalid: '+$name)
            }
            if($mutation['environment'] -is [Collections.IDictionary] -and $mutation['environment'].Count){
                foreach($key in $mutation['environment'].Keys){
                    # PSMutant-Equivalent: -cne -> -ne: The required value is the digit 1, which has no case variant.
                    if($key -cnotmatch '\AQUIETLY_[A-Z0-9_]+_MUTATION\z' -or [string]$mutation['environment'][$key] -cne '1'){
                        throw 'CiCompanionEnvironmentInvalid'
                    }
                }
            }else{throw ('CiCompanionMutationInvalid: '+$name)}
        }
        if($entry.ContainsKey('workstation') -and $entry['workstation'] -isnot [bool]){
            throw ('CiCompanionWorkstationInvalid: '+$name)
        }
        $paths=@{}
        foreach($kind in 'src','test'){
            if(!$entry.ContainsKey($kind)){continue}
            $relative=[string]$entry[$kind] -replace '\\','/'
            if($relative -cnotmatch '\Asrc/[A-Za-z0-9]+/'+$kind+'/[A-Za-z0-9][A-Za-z0-9.]*\z'){
                throw ('CiCompanionPathInvalid: '+$name+'/'+$kind)
            }
            $paths[$kind]=$relative
        }
        # An entry without src or test leaves its key absent: the indexer reads it as $null where strict mode refuses the member.
        $companions.Add($name,[pscustomobject]@{Name=$name;requires=@($entry['requires']);Image=$entry['image'];Mutation=$mutation;Workstation=[bool]$entry['workstation'];SourcePath=$paths['src'];TestPath=$paths['test']})
    }
    $base=$companions.Values|Where-Object Image -CEQ base
    if(@($base).Count -ne 1){throw 'CiCompanionBaseNotUnique'}
    if($base.Name -cne 'Core' -or $base.requires.Count){throw 'CiCompanionBaseInvalid'}
    $null=Get-QuietCiCompanionOrder $companions @($companions.Keys)
    $suites=[ordered]@{}
    foreach($name in $document['suites'].Keys){
        if($name -isnot [string] -or $name -cnotmatch '\A[A-Z][A-Za-z0-9]*\z' -or $name -ieq 'All'){throw 'CiSuiteNameInvalid'}
        $entry=$document['suites'][$name]
        if($entry -isnot [Collections.IDictionary]){throw 'CiSuiteDeclarationInvalid'}
        foreach($key in $entry.Keys){if($key -cnotin @('test_project','command','requires','core_evidence','qualification')){throw ('CiSuiteFieldUnknown: '+$key)}}
        if($entry['test_project'] -cnotmatch '\AQuietly(?:\.[A-Za-z0-9.]+)?\.Tests\z' -or $entry['command'] -cnotmatch '\AInvoke-Quiet[A-Za-z0-9]+Tests\z' -or $entry['requires'] -isnot [Collections.IList] -or !$entry['requires'].Count -or $entry['core_evidence'] -isnot [bool]){throw 'CiSuiteDeclarationInvalid'}
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
        $manifestPath=Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath ($entry['test_project']+'/'+$entry['test_project']+'.psd1')
        if(!(Test-Path -LiteralPath $manifestPath -PathType Leaf) -or (Get-Item -LiteralPath $manifestPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw ('CiSuiteTestProjectMissing: '+$name)}
        $null=[IO.File]::ReadAllText($manifestPath,$strict)
        $manifest=Import-PowerShellDataFile -LiteralPath $manifestPath
        if($manifest.FunctionsToExport -cnotcontains $entry['command']){throw ('CiSuiteCommandNotExported: '+$name)}
        $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach($dependency in $entry['requires']){if($dependency -isnot [string] -or $dependency -cnotin $companions.Keys -or !$seen.Add($dependency)){throw ('CiSuiteDependencyInvalid: '+$name)}}
        $policies=@()
        if($entry.ContainsKey('qualification')){
            if($entry['qualification'] -isnot [Collections.IList]){throw 'CiCompanionQualificationInvalid'}
            foreach($policy in $entry['qualification']){
                if($policy -isnot [Collections.IDictionary] -or $policy.Count -ne 3 -or $policy['rid'] -cnotmatch '\A(?:win|linux|linux-musl)-(?:x64|arm64)\z' -or $null -eq $policy['runtime_major'] -or $policy['runtime_major'].GetType() -notin @([byte],[int16],[int],[long],[uint16],[uint32],[uint64]) -or $policy['runtime_major'] -lt 11 -or $policy['runtime_major'] -gt 99 -or $policy['environment'] -isnot [Collections.IDictionary]){throw 'CiCompanionQualificationInvalid'}
                # PSMutant-Equivalent: -cne -> -ne: The required value is the digit 1, which has no case variant.
                foreach($key in $policy['environment'].Keys){if($key -cnotmatch '\AQUIETLY_[A-Z0-9_]+_MUTATION\z' -or [string]$policy['environment'][$key] -cne '1'){throw 'CiCompanionEnvironmentInvalid'}}
                $policies+=,$policy
            }
        }
        # A manifest without PrivateData.Quietly.SolutionGroup groups the suite under its own name; strict mode refuses an absent key read as a member.
        $declared=$manifest['PrivateData']?['Quietly']?['SolutionGroup']
        $group=if($declared){[string]$declared}else{$name}
        if($group -cnotmatch '\A[A-Z][A-Za-z0-9]*\z'){throw ('CiSuiteGroupInvalid: '+$group)}
        $suites.Add($name,[pscustomobject]@{Name=$name;Group=$group;Requires=@($entry['requires']);CoreEvidence=$entry['core_evidence'];Qualification=$policies;TestsModule=$entry['test_project'];TestsManifest=$manifestPath;Command=$entry['command']})
    }
    [pscustomobject]@{Path=$file.FullName;SHA256=(Get-FileHash -LiteralPath $file.FullName).Hash;Companions=$companions;Suites=$suites;Base=$base.Name}
}

function Resolve-QuietCiCompanions {
    <# .SYNOPSIS
    Separates selected test suites, product dependencies and test-only image requirements.
    .PARAMETER Configuration
    Validated YAML configuration.
    .PARAMETER Suite
    One declared suite or All; All automatically includes future companions.
    .PARAMETER RuntimeIdentifier
    Actual qualification target, used only for declared environment controls.
    .PARAMETER RuntimeMajor
    Selected PowerShell CLR major, never inferred from a module name.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Configuration,[string]$Suite='All',[string]$RuntimeIdentifier,[int]$RuntimeMajor=[Environment]::Version.Major)
    $map=$Configuration.Companions
    $suites=$Configuration.Suites
    $selected=@(
        if($Suite -ieq 'All'){$suites.Keys}
        elseif($Suite -iin $map.Keys){$suites.Keys|Where-Object {$suites[$_].Group -ieq $Suite}}
        # Suite names are the keys of a case-insensitive dictionary: at most one matches, and an unknown name, matching none, is refused below.
        else{$suites.Keys|Where-Object {$_ -ieq $Suite}}
    )
    if(!$selected.Count){throw ('CiCompanionSuiteUnknown: '+$Suite)}
    $roots=@(foreach($name in $selected){$suites[$name].Requires})
    $order=@(Get-QuietCiCompanionOrder $map $roots)
    if($order -cnotcontains $Configuration.Base){throw 'CiCompanionBaseDependencyMissing'}
    $images=@($order|Where-Object {$map[$_].Image -cne 'none'})
    if($images[0] -cne $Configuration.Base){throw 'CiCompanionOverlayBaseDependencyMissing'}
    $environment=[ordered]@{}
    foreach($entry in $suites.Values){foreach($policy in $entry.Qualification){foreach($key in $policy['environment'].Keys){$environment[$key]='0'}}}
    foreach($name in $selected){foreach($policy in $suites[$name].Qualification){
        if($policy['rid'] -ceq $RuntimeIdentifier -and $policy['runtime_major'] -eq $RuntimeMajor){foreach($key in $policy['environment'].Keys){$environment[$key]=[string]$policy['environment'][$key]}}
    }}
    [pscustomobject]@{Suite=$Suite;Selected=$selected;Dependencies=$order;Images=$images;HasCoreEvidence=(@($selected|Where-Object {$suites[$_].CoreEvidence}).Count -gt 0);Environment=$environment;ConfigurationSHA256=$Configuration.SHA256}
}

function Get-QuietCiSuiteImagePlan {
    <# .SYNOPSIS
    Composes declared image layers without building, querying a registry or reading credentials.
    .PARAMETER WorkspaceRoot
    Checkout containing generic image scripts and module-owned image declarations.
    .PARAMETER Selection
    Resolved companion selection.
    .PARAMETER RuntimeIdentifier
    Native Linux target.
    #>
    param([string]$WorkspaceRoot,$Selection,[string]$RuntimeIdentifier)
    $plan=& ([IO.Path]::Combine($PSScriptRoot,'../New-CiImage.ps1')) -WorkspaceRoot $WorkspaceRoot -RuntimeIdentifier $RuntimeIdentifier -PlanOnly
    foreach($name in @($Selection.Images|Select-Object -Skip 1)){
        $plan=& ([IO.Path]::Combine($PSScriptRoot,'../New-CiModuleImage.ps1')) -WorkspaceRoot $WorkspaceRoot -RuntimeIdentifier $RuntimeIdentifier -Module $name -ParentPlan $plan -PlanOnly
    }
    $plan
}

function Invoke-QuietCiImageScript {
    <# .SYNOPSIS
    Runs one image entry point of this checkout with named parameters and returns its output.
    .PARAMETER Name
    New-CiImage.ps1 or New-CiModuleImage.ps1.
    .PARAMETER Parameters
    Named parameters of the entry point. #>
    param([Parameter(Mandatory)][ValidateSet('New-CiImage.ps1','New-CiModuleImage.ps1')][string]$Name,[Parameter(Mandatory)][hashtable]$Parameters)
    & ([IO.Path]::Combine($PSScriptRoot,'..',$Name)) @Parameters
}

function Invoke-QuietCiSuiteImage {
    <# .SYNOPSIS
    Builds or reuses a base and its ordered overlays, preserving one ephemeral credential across layers.
    .PARAMETER WorkspaceRoot
    Selected checkout.
    .PARAMETER Selection
    Validated companion selection.
    .PARAMETER RuntimeIdentifier
    Native Linux target.
    .PARAMETER ContainerRuntime
    Explicit container adapter.
    .PARAMETER RegistryCache
    Requests verified registry reuse.
    .PARAMETER PublishCache
    Requests publication under the existing develop-only guard.
    .PARAMETER ResolveOnly
    Verifies an existing registry configuration without pulling layers; a miss still prepares the image.
    .PARAMETER ProbeOnly
    Returns final registry hit/miss without preparing images or contacting the container daemon.
    .PARAMETER PreparedLayers
    Images already prepared on this daemon for another chain in the same call.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$WorkspaceRoot,$Selection,[string]$RuntimeIdentifier,[string]$ContainerRuntime,[switch]$RegistryCache,[switch]$PublishCache,[switch]$ResolveOnly,[switch]$ProbeOnly,[hashtable]$PreparedLayers=@{})
    if(!$PSCmdlet.ShouldProcess($WorkspaceRoot,'Prepare declared companion image layers')){return}
    if(($ResolveOnly -or $ProbeOnly) -and !$RegistryCache){throw 'CiImageRegistryResolutionRequiresCache'}
    if($ProbeOnly -and $PublishCache){throw 'CiImageProbeCannotPublish'}
    $credential=$env:QUIETLY_REGISTRY_TOKEN
    try{
        if($RegistryCache){
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Common.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'CiImages.psm1')) -DisableNameChecking -ErrorAction Stop
            $finalPlan=Get-QuietCiSuiteImagePlan $WorkspaceRoot $Selection $RuntimeIdentifier
            if($ResolveOnly -or $ProbeOnly){
                $identity=Get-QuietCiRegistryDigest $finalPlan $credential $env:GITHUB_ACTOR -IncludeConfiguration
                if($identity){
                    $receipt=[pscustomobject]@{Image=$identity.Reference;RuntimeIdentifier=$RuntimeIdentifier;Fingerprint=$finalPlan.Fingerprint;RegistryDigest=$identity.Digest;CacheHit=$true;Published=$false;RegistryOnly=$true}
                    Write-WorkspaceJson ([IO.Path]::Combine($WorkspaceRoot,('artifacts/ci-images/resolved-'+$RuntimeIdentifier+'/image.json'))) $receipt
                    return $receipt
                }
            }
            if($ProbeOnly){return [pscustomobject]@{RuntimeIdentifier=$RuntimeIdentifier;Fingerprint=$finalPlan.Fingerprint;CacheHit=$false;Published=$false;RegistryOnly=$true}}
            $cached=Invoke-QuietCiImageBuild -Plan $finalPlan -ContextDirectory ([IO.Path]::Combine($WorkspaceRoot,'.github/containers')) -WorkspaceRoot $WorkspaceRoot -ArtifactPrefix ('suite-'+$RuntimeIdentifier) -RegistryCache -CacheOnly -PublishCache:$PublishCache -ContainerRuntime $ContainerRuntime
            $env:QUIETLY_REGISTRY_TOKEN=$credential
            if($cached){$PreparedLayers[($Selection.Images[-1]+'/'+$finalPlan.Fingerprint)]=$cached;return $cached}
        }
        # The final read-only cache was already checked. Parent layers can still use their own cache.
        $lastLayer=$Selection.Images[-1]
        $readBaseCache=$RegistryCache -and ($PublishCache -or $Selection.Images.Count -gt 1)
        $plan=Invoke-QuietCiImageScript 'New-CiImage.ps1' @{WorkspaceRoot=$WorkspaceRoot;RuntimeIdentifier=$RuntimeIdentifier;PlanOnly=$true}
        $baseKey='Core/'+$plan.Fingerprint
        $image=$PreparedLayers[$baseKey]
        if(!$image){
            $image=Invoke-QuietCiImageScript 'New-CiImage.ps1' @{WorkspaceRoot=$WorkspaceRoot;RuntimeIdentifier=$RuntimeIdentifier;RegistryCache=$readBaseCache;PublishCache=[bool]$PublishCache;ContainerRuntime=$ContainerRuntime}
            $PreparedLayers[$baseKey]=$image
        }
        foreach($name in @($Selection.Images|Select-Object -Skip 1)){
            $env:QUIETLY_REGISTRY_TOKEN=$credential
            $readLayerCache=$RegistryCache -and ($PublishCache -or $name -cne $lastLayer)
            $layerPlan=Invoke-QuietCiImageScript 'New-CiModuleImage.ps1' @{WorkspaceRoot=$WorkspaceRoot;RuntimeIdentifier=$RuntimeIdentifier;Module=$name;ParentPlan=$plan;PlanOnly=$true}
            $layerKey=$name+'/'+$layerPlan.Fingerprint
            $layerImage=$PreparedLayers[$layerKey]
            if(!$layerImage){
                $layerImage=Invoke-QuietCiImageScript 'New-CiModuleImage.ps1' @{WorkspaceRoot=$WorkspaceRoot;RuntimeIdentifier=$RuntimeIdentifier;Module=$name;ParentPlan=$plan;ParentImage=$image.Image;RegistryCache=$readLayerCache;PublishCache=[bool]$PublishCache;ContainerRuntime=$ContainerRuntime}
                $PreparedLayers[$layerKey]=$layerImage
            }
            $image=$layerImage
            $plan=$layerPlan
        }
        $image
    }finally{$credential=$null;$env:QUIETLY_REGISTRY_TOKEN=$null}
}

function Invoke-QuietCiSuiteImages {
    <# .SYNOPSIS
    Prepares the image chains of several suites for one RID, sequentially, shortest chain first, each distinct chain once.
    .DESCRIPTION
    Suites that resolve to the same ordered layers share one chain. Chains run one after the other, so a base
    or parent layer is published before any overlay that extends it is resolved, and a single job owns every
    registry write for the RID. Fingerprint aggregates the final RegistryPath@Fingerprint identity of every
    chain independently of the suite order; CacheHit is true only when every chain hit.
    .PARAMETER WorkspaceRoot
    Selected checkout.
    .PARAMETER Configuration
    Validated companion configuration.
    .PARAMETER Suite
    Declared suites or companions whose images are required.
    .PARAMETER RuntimeIdentifier
    Native Linux target.
    .PARAMETER ContainerRuntime
    Explicit container adapter.
    .PARAMETER RegistryCache
    Requests verified registry reuse.
    .PARAMETER PublishCache
    Requests publication under the existing develop-only guard.
    .PARAMETER ResolveOnly
    Verifies existing registry configurations without pulling layers; a miss still prepares the chain.
    .PARAMETER ProbeOnly
    Returns registry hit/miss per chain without preparing images or contacting the container daemon.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$WorkspaceRoot,[Parameter(Mandatory)]$Configuration,[Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Suite,[string]$RuntimeIdentifier,[string]$ContainerRuntime,[switch]$RegistryCache,[switch]$PublishCache,[switch]$ResolveOnly,[switch]$ProbeOnly)
    if(!$Suite.Count){throw 'CiSuiteImagesEmpty'}
    if(!$PSCmdlet.ShouldProcess($WorkspaceRoot,'Prepare the image chains of the selected suites')){return}
    $chains=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach($name in $Suite){
        $selection=Resolve-QuietCiCompanions $Configuration -Suite $name
        $key=@($selection.Images) -join '>'
        if(!$chains.ContainsKey($key)){$chains.Add($key,$selection)}
    }
    $ordered=@($chains.Keys|Sort-Object -Property @{Expression={$chains[$_].Images.Count}},@{Expression={$_}} -CaseSensitive)
    $results=[Collections.Generic.List[object]]::new()
    # Each chain consumes and clears the ephemeral registry credential; hand it to every chain, then clear it.
    $credential=$env:QUIETLY_REGISTRY_TOKEN
    $prepared=@{}
    try{
        foreach($key in $ordered){
            $selection=$chains[$key]
            $plan=Get-QuietCiSuiteImagePlan $WorkspaceRoot $selection $RuntimeIdentifier
            $env:QUIETLY_REGISTRY_TOKEN=$credential
            $receipt=Invoke-QuietCiSuiteImage -WorkspaceRoot $WorkspaceRoot -Selection $selection -RuntimeIdentifier $RuntimeIdentifier -ContainerRuntime $ContainerRuntime -RegistryCache:$RegistryCache -PublishCache:$PublishCache -ResolveOnly:$ResolveOnly -ProbeOnly:$ProbeOnly -PreparedLayers $prepared -Confirm:$false
            $results.Add([pscustomobject]@{Chain=$key;Images=@($selection.Images);Identity=($plan.RegistryPath+'@'+$plan.Fingerprint);CacheHit=($null -ne $receipt -and $receipt.CacheHit -eq $true);Receipt=$receipt})
        }
    }finally{$credential=$null;$env:QUIETLY_REGISTRY_TOKEN=$null}
    $identities=[string[]]@($results|ForEach-Object {$_.Identity}|Sort-Object -CaseSensitive -Unique)
    $bytes=[Text.Encoding]::UTF8.GetBytes(($identities -join "`n"))
    $fingerprint=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    [pscustomobject]@{RuntimeIdentifier=$RuntimeIdentifier;Suites=@($Suite);Chains=$results.ToArray();Fingerprint=$fingerprint;CacheHit=(@($results|Where-Object {!$_.CacheHit}).Count -eq 0)}
}

function Assert-QuietCiCompanionImages {
    <# .SYNOPSIS
    Requires a companion that ships a CI image declaration to be an overlay, and every overlay to ship its contract.
    .DESCRIPTION
    A companion without its own image (image: none) is legitimate and runs on its parent's image. A companion
    whose product module carries ci/Get-CiImageArguments.ps1 or a Dockerfile/Containerfile must extend the base
    as an overlay, so that the CI warm-up job prepares it before qualification. Test projects are not inspected:
    their container files are fixtures, not CI images. Returns one {Companion, Image, Contract, ContainerFiles}
    row per companion.
    .PARAMETER WorkspaceRoot
    Checkout owning the product modules.
    .PARAMETER Configuration
    Validated companion configuration.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)]$Configuration)
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
    foreach($companion in $Configuration.Companions.Values){
        $moduleRoot=Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath (Get-QuietModuleName $companion.Name)
        $contract=[IO.File]::Exists([IO.Path]::Combine($moduleRoot,'ci','Get-CiImageArguments.ps1'))
        $containerFiles=[string[]]@(if([IO.Directory]::Exists($moduleRoot)){
            # PSMutant-Equivalent: '*' -> '': Directory.EnumerateFiles normalizes the empty search pattern to * and returns all files in both cases.
            [IO.Directory]::EnumerateFiles($moduleRoot,'*',[IO.SearchOption]::AllDirectories)|Where-Object {[IO.Path]::GetFileName($_) -match '\A(?:Dockerfile|Containerfile)(?:\..+)?\z|\.(?:Dockerfile|Containerfile)\z'}|ForEach-Object {[IO.Path]::GetRelativePath($WorkspaceRoot,$_).Replace([IO.Path]::DirectorySeparatorChar,[char]'/')}|Sort-Object -CaseSensitive
        })
        if($companion.Image -ceq 'overlay' -and !$contract){throw ('CiCompanionOverlayContractMissing: '+$companion.Name)}
        if($companion.Image -ceq 'none' -and ($contract -or $containerFiles.Count)){throw ('CiCompanionImageMustBeOverlay: '+$companion.Name)}
        [pscustomobject]@{Companion=$companion.Name;Image=$companion.Image;Contract=$contract;ContainerFiles=$containerFiles}
    }
}

function Get-QuietCompanions {
    <#
    .SYNOPSIS
    Lists or validates companion names declared under companions in build/companions.yaml.
    .PARAMETER WorkspaceRoot
    Checkout owning build/companions.yaml when a parsed catalogue is not supplied.
    .PARAMETER Configuration
    Catalogue returned by Read-QuietCiCompanions.
    .PARAMETER Name
    Optional selection to validate. Omit to list all eligible names in catalogue order.
    .PARAMETER Capability
    Optional required mutation or workstation declaration.
    #>
    # PSMutant-Equivalent: 'Workspace' -> '': without a default, PowerShell still binds a call that names neither -WorkspaceRoot nor -Configuration to Workspace, the only set with no mandatory parameter.
    [CmdletBinding(DefaultParameterSetName='Workspace')]
    param(
        [Parameter(ParameterSetName='Workspace')][string]$WorkspaceRoot=[IO.Path]::GetFullPath('../..',$PSScriptRoot),
        [Parameter(Mandatory,ParameterSetName='Configuration')]$Configuration,
        [AllowEmptyCollection()][string[]]$Name,
        [ValidateSet('Companion','Mutation','Workstation')][string]$Capability='Companion'
    )
    # PSMutant-Equivalent: -ceq -> -eq: PowerShell supplies only the declared names Workspace and Configuration.
    if($PSCmdlet.ParameterSetName -ceq 'Workspace'){$Configuration=Read-QuietCiCompanions $WorkspaceRoot}
    $eligible=@($Configuration.Companions.Values | Where-Object {
        $Capability -eq 'Companion' -or [bool]$_.PSObject.Properties[$Capability]?.Value
    })
    # Strict mode refuses member enumeration on an empty list, so each eligible companion gives its own name.
    $names=@($eligible|ForEach-Object {$_.Name})
    if(!$PSBoundParameters.ContainsKey('Name')){return $names}
    foreach($requested in $Name){
        if($requested -notin $names){throw "CiCompanionNotAvailable: $requested ($Capability)"}
    }
    $eligible | Where-Object Name -In $Name | ForEach-Object {$_.Name}
}

function Test-QuietCiImageBundleSwitch {
    <#
    .SYNOPSIS
    Accepts a switch that selects a mode of Export-CiImageBundle.ps1 only when it is on.
    .DESCRIPTION
    CacheKey and ReuseArchive each select a parameter set: -CacheKey:$false would select one and turn it off.
    .PARAMETER Value
    Value given to the switch.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][bool]$Value)
    $Value
}

Export-ModuleMember -Function Get-QuietCiCompanionCataloguePath,Read-QuietCiCompanions,Resolve-QuietCiCompanions,Get-QuietCompanions,Get-QuietCiSuiteImagePlan,Invoke-QuietCiSuiteImage,Invoke-QuietCiSuiteImages,Assert-QuietCiCompanionImages,Test-QuietCiImageBundleSwitch
