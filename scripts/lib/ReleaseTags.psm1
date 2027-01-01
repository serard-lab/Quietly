#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
function Get-QuietNextPreviewNumber {
    <#
    .SYNOPSIS
    Computes the next numeric preview from exact package/version tag names, independently of lexical ordering.
    .PARAMETER Module
    Full package name.
    .PARAMETER Version
    Numeric three-part release version.
    .PARAMETER Tags
    Local tag names or ls-remote tag records; no Git or network operation occurs here.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Module,[Parameter(Mandatory)][string]$Version,[string[]]$Tags=@())
    $expression='\A'+[regex]::Escape($Module)+'/v'+[regex]::Escape($Version)+'-preview([1-9][0-9]*)\z'
    $maximum=0L
    foreach($record in $Tags){
        $tag=($record -split "`t")[-1] -creplace '\Arefs/tags/',''
        $match=[regex]::Match($tag,$expression,[Text.RegularExpressions.RegexOptions]::CultureInvariant)
        if(!$match.Success){continue}
        $number=[long]::MinValue
        if(![long]::TryParse($match.Groups[1].Value,[ref]$number) -or $number -ge [int]::MaxValue){throw 'ReleasePreviewNumberOverflow'}
        $maximum=[Math]::Max($maximum,$number)
    }
    [int]($maximum+1)
}

function Get-QuietReleaseManifestText {
    <#
    .SYNOPSIS
    Produces a literal manifest version edit while preserving GUIDs, dependencies and unrelated text.
    .PARAMETER Text
    Original manifest text.
    .PARAMETER Version
    Full stable or Gallery-compatible prerelease version.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text,[Parameter(Mandatory)][string]$Version)
    # PSMutant-Equivalent: -cnotmatch -> -notmatch: the pattern names no letter outside its two-case classes, and [semver] below refuses the only non-ASCII letters a caseless class adds.
    if($Version -cnotmatch '\A((?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))(?:-([A-Za-z][A-Za-z0-9-]*))?\z'){throw 'ReleaseVersionInvalid'}
    $base=$Matches[1];$suffix=if($Matches.ContainsKey(2)){$Matches[2]}else{''}
    try{$null=[semver]$Version}catch{throw 'ReleaseVersionInvalid'}
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    # A manifest is one statement of one element: the pipeline gives several of either as an array, which is neither.
    $statement=$ast.EndBlock.Statements|Write-Output
    if($errors.Count -or $statement -isnot [Management.Automation.Language.PipelineAst]){throw 'ReleaseManifestInvalid'}
    $element=$statement.PipelineElements|Write-Output
    if($element -isnot [Management.Automation.Language.CommandExpressionAst] -or $element.Expression -isnot [Management.Automation.Language.HashtableAst]){throw 'ReleaseManifestInvalid'}
    $root=$element.Expression
    try{$manifest=$root.SafeGetValue()}catch{throw 'ReleaseManifestMustBeLiteral'}
    # The parser refuses a key written twice in any case, and SafeGetValue a value that is not one literal expression:
    # each key below names at most one pair, whose value holds one element.
    $versionPair=$root.KeyValuePairs|Where-Object {$_.Item1.Value -ieq 'ModuleVersion'}
    $privatePair=$root.KeyValuePairs|Where-Object {$_.Item1.Value -ieq 'PrivateData'}
    if(!$versionPair){throw 'ReleaseManifestPublicationMetadataRequired'}
    $edits=[Collections.Generic.List[object]]::new()
    # PSMutant-Equivalent: -cne -> -ne: the base version holds digits and dots only, which have no case.
    if([string]$manifest.ModuleVersion -cne $base){
        $extent=$versionPair.Item2.Extent
        $edits.Add(@{Start=$extent.StartOffset;End=$extent.EndOffset;Value="'$base'"})
    }
    if(!$privatePair){
        if($suffix){
            $position=$root.Extent.StartOffset+2
            $edits.Add(@{Start=$position;End=$position;Value="PrivateData=@{PSData=@{Prerelease='$suffix'}};"})
        }
    }else{
        $private=$privatePair.Item2.PipelineElements.Expression
        if($private -isnot [Management.Automation.Language.HashtableAst]){throw 'ReleaseManifestPublicationMetadataRequired'}
        $psDataPair=$private.KeyValuePairs|Where-Object {$_.Item1.Value -ieq 'PSData'}
        if(!$psDataPair){
            if($suffix){
                $position=$private.Extent.StartOffset+2
                $edits.Add(@{Start=$position;End=$position;Value="PSData=@{Prerelease='$suffix'};"})
            }
        }else{
            $psData=$psDataPair.Item2.PipelineElements.Expression
            if($psData -isnot [Management.Automation.Language.HashtableAst]){throw 'ReleaseManifestPublicationMetadataRequired'}
            $labelPair=$psData.KeyValuePairs|Where-Object {$_.Item1.Value -ieq 'Prerelease'}
            if($labelPair){
                if([string]$manifest.PrivateData.PSData.Prerelease -cne $suffix){
                    $extent=$labelPair.Item2.Extent
                    $edits.Add(@{Start=$extent.StartOffset;End=$extent.EndOffset;Value="'$suffix'"})
                }
            }elseif($suffix){
                $position=$psData.Extent.StartOffset+2
                $edits.Add(@{Start=$position;End=$position;Value="Prerelease='$suffix';"})
            }
        }
    }
    foreach($edit in $edits|Sort-Object Start -Descending){$Text=$Text.Substring(0,$edit.Start)+$edit.Value+$Text.Substring($edit.End)}
    ConvertTo-QuietLfText $Text
}

function Assert-QuietReleaseTagSet {
    <#
    .SYNOPSIS
    Verifies local annotated release tags share one commit and match their declared batch; reads local refs only.
    .PARAMETER Tag
    Exact release tag names to deliver together.
    .PARAMETER GitCommand
    Operator's exact-argument quiet Git callback, returning Value, HasOutput and Lines.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Tag,[Parameter(Mandatory)][scriptblock]$GitCommand)
    $selected=@($Tag)
    if(!$selected.Count -or $selected.Count -gt 32 -or @($selected|Select-Object -Unique).Count -ne $selected.Count){throw 'ReleaseTagSetInvalid'}
    $revision=$null
    foreach($name in $selected){
        if($name -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*/v[0-9][0-9A-Za-z.-]*\z'){throw ('ReleaseTagNameInvalid: '+$name)}
        # The pattern also lists the refs under a directory of that name: only the ref of that exact name is the tag.
        $ref=(& $GitCommand @('for-each-ref','--format=%(refname)%09%(objecttype)',('refs/tags/'+$name))).Lines|Where-Object {($_ -split "`t")[0] -ceq ('refs/tags/'+$name)}
        if(!$ref){throw ('ReleaseTagMissingLocally: '+$name)}
        if(($ref -split "`t")[-1] -cne 'tag'){throw ('ReleaseTagNotAnnotated: '+$name)}
        $commit=(& $GitCommand @('rev-parse','--verify',('refs/tags/'+$name+'^{commit}'))).Value
        if($null -eq $revision){$revision=$commit}elseif($commit -cne $revision){throw ('ReleaseTagRevisionMismatch: '+$name)}
        $annotation=(& $GitCommand @('for-each-ref','--format=%(contents)',('refs/tags/'+$name))).Lines -join "`n"
        $record=[regex]::Match($annotation,'(?m)^Quietly-Release-Batch: (.+)$')
        if($record.NextMatch().Success){throw ('ReleaseTagBatchMismatch: '+$name)}
        if($record.Success){
            $batch=$record.Groups[1].Value|ConvertFrom-Json
            $members=@($batch.Tags|ForEach-Object {[string]$_}|Sort-Object -CaseSensitive)
            $expected=@($selected|Sort-Object -CaseSensitive)
            if($batch.Revision -cne $revision -or ($members -join "`n") -cne ($expected -join "`n")){throw ('ReleaseTagBatchMismatch: '+$name)}
        }elseif($selected.Count -ne 1){throw ('ReleaseTagBatchMismatch: '+$name)}
    }
    $revision
}

function Assert-QuietReleaseDelivery {
    <#
    .SYNOPSIS
    Fetches the remote delivery branch and requires the release commit on it and the selected tags absent remotely.
    .PARAMETER Tag
    Exact release tag names that will be pushed.
    .PARAMETER Revision
    Release commit the tags designate.
    .PARAMETER Remote
    Configured Git remote name.
    .PARAMETER DeliveryBranch
    Protected branch that must already contain Revision, develop by default.
    .PARAMETER GitCommand
    Operator's exact-argument quiet Git callback, returning Value, HasOutput and Lines.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Tag,[Parameter(Mandatory)][ValidatePattern('\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z')][string]$Revision,
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Remote,
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._/-]*\z')][string]$DeliveryBranch,[Parameter(Mandatory)][scriptblock]$GitCommand)
    $remoteTags=@((& $GitCommand @('ls-remote','--tags','--refs',$Remote)).Lines|ForEach-Object {($_ -split "`t")[-1] -creplace '\Arefs/tags/',''})
    foreach($name in $Tag){if($name -cin $remoteTags){throw ('ReleaseTagAlreadyExists: '+$name)}}
    $null=& $GitCommand @('fetch','--no-tags','--quiet',$Remote,('refs/heads/'+$DeliveryBranch))
    $tip=(& $GitCommand @('rev-parse','--verify','FETCH_HEAD^{commit}')).Value
    if((& $GitCommand @('rev-list','--max-count=1',$Revision,('^'+$tip),'--')).HasOutput){throw ('ReleaseRevisionNotOnDeliveryBranch: '+$Revision+' is not contained in '+$Remote+'/'+$DeliveryBranch+'; merge its pull request first.')}
    $tip
}

function Push-QuietReleaseTags {
    <#
    .SYNOPSIS
    Atomically pushes existing local release tags once their commit is merged on the remote delivery branch.
    .PARAMETER Tag
    Exact release tag names, including every member of an annotated batch.
    .PARAMETER Remote
    Configured Git remote name.
    .PARAMETER DeliveryBranch
    Protected branch that must already contain the tagged commit.
    .PARAMETER GitCommand
    Operator's exact-argument quiet Git callback, returning Value, HasOutput and Lines.
    #>
    [CmdletBinding(SupportsShouldProcess,ConfirmImpact='Medium')]
    param([Parameter(Mandatory)][string[]]$Tag,[ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Remote='origin',
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._/-]*\z')][string]$DeliveryBranch='develop',[Parameter(Mandatory)][scriptblock]$GitCommand)
    $revision=Assert-QuietReleaseTagSet -Tag $Tag -GitCommand $GitCommand
    $result=[pscustomobject]@{Tags=@($Tag);Revision=$revision;Remote=$Remote;DeliveryBranch=$DeliveryBranch;DeliveryChecked=$false;Pushed=$false;TagPushState='NotRequested'}
    if(!$PSCmdlet.ShouldProcess(($Remote+' @ '+$revision),('Push release tags '+(@($Tag) -join ', ')+' after checking '+$Remote+'/'+$DeliveryBranch))){return $result}
    $null=Assert-QuietReleaseDelivery -Tag $Tag -Revision $revision -Remote $Remote -DeliveryBranch $DeliveryBranch -GitCommand $GitCommand
    $result.DeliveryChecked=$true
    try{
        $null=& $GitCommand (@('push','--atomic',$Remote)+@($Tag|ForEach-Object {'refs/tags/'+$_+':refs/tags/'+$_}))
    }catch{
        # A client failure does not prove the server rejected the push: the caller receives the Unknown state.
        $result.TagPushState='Unknown'
        $_.Exception.Data['ReleaseTagPush']=$result
        Write-Warning 'Tag push failed or its outcome is unknown; inspect remote tags before any retry.'
        throw
    }
    $result.Pushed=$true
    $result.TagPushState='Confirmed'
    $result
}

function Read-QuietReleaseManifest {
    <#
    .SYNOPSIS
    Reads a module manifest as strict UTF-8: malformed bytes throw instead of becoming replacement characters.
    .PARAMETER Path
    Manifest file to read.
    #>
    param([Parameter(Mandatory)][string]$Path)
    [IO.File]::ReadAllText($Path,[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback))
}
function Get-QuietDependencyManifestText {
    <#
    .SYNOPSIS
    Replaces the minimum version of one RequiredModules entry and keeps every other character of the manifest.
    .PARAMETER Text
    Original manifest text.
    .PARAMETER Name
    Required module whose minimum is replaced.
    .PARAMETER Version
    New three-part minimum version.
    #>
    param([string]$Text,[string]$Name,[string]$Version)
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$errors)
    $root = $ast.Find({ param($node) $node -is [Management.Automation.Language.HashtableAst] },$false)
    if ($errors.Count -or !$root) { throw 'CoreDependencyManifestInvalid' }
    $required = $root.KeyValuePairs | Where-Object { $_.Item1.Value -ieq 'RequiredModules' }
    if (!$required) { throw "CoreDependencyNotDeclared: $Name" }
    $values = @(foreach ($entry in $required.Item2.FindAll({ param($node) $node -is [Management.Automation.Language.HashtableAst] },$true)) {
        if ($entry.SafeGetValue()['ModuleName'] -ine $Name) { continue }
        $entry.KeyValuePairs | Where-Object { $_.Item1.Value -ieq 'ModuleVersion' } | ForEach-Object { $_.Item2.Extent }
    })
    # A module required by name alone, with an exact version or twice has no single minimum to move.
    if ($values.Count -ne 1) { throw "CoreDependencyNotDeclared: $Name" }
    $Text.Substring(0,$values.StartOffset) + "'$Version'" + $Text.Substring($values.EndOffset)
}

function Set-QuietEngineMinimumText {
    <#
    .SYNOPSIS
    Replaces the minimum version that the engine writes into generated scripts and scaffolded modules.
    .PARAMETER Text
    Source text of engine/QuietSession.cs.
    .PARAMETER Version
    New three-part minimum version, or nothing to read the current one.
    .OUTPUTS
    The updated text, or the current minimum when Version is omitted.
    #>
    param([Parameter(Mandatory)][string]$Text,[string]$Version)
    $found=[regex]::Match($Text,'(?<=\bconst string MinimumVersion = ")[0-9]+\.[0-9]+\.[0-9]+(?=";)')
    if(!$found.Success -or $found.NextMatch().Success){throw 'ReleaseEngineMinimumInvalid'}
    if(!$Version){return $found.Value}
    $Text.Substring(0,$found.Index)+$Version+$Text.Substring($found.Index+$found.Length)
}

function Get-QuietReleaseMinimumConflict {
    <#
    .SYNOPSIS
    Finds every declared minimum above a selected release; changes nothing.
    .DESCRIPTION
    Reads the RequiredModules of every discovered manifest, test companions included, and the minimum that the engine of
    a released package writes into generated code. A minimum is numeric, so a prerelease of the declared version
    satisfies it, as it does for PowerShell.
    .PARAMETER WorkspaceRoot
    Source checkout whose files declare the minimums.
    .PARAMETER Release
    Selected releases, each with its Module and Version.
    .OUTPUTS
    One record per conflict: Declarer, Package, Minimum, Version, Path, whether the Engine declares it, and the Change text.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][object[]]$Release)
    $projects=@(Get-QuietWorkspaceProjects $WorkspaceRoot)
    foreach($selected in $Release){
        $base=($selected.Version -split '-')[0]
        $version=$null
        if(![version]::TryParse($base,[ref]$version)){throw 'ReleaseVersionInvalid'}
        $declared=foreach($project in $projects){
            foreach($entry in $project.Manifest['RequiredModules']){
                if($entry -isnot [Collections.IDictionary] -or $entry['ModuleName'] -ine $selected.Module -or !$entry['ModuleVersion']){continue}
                @{Declarer=$project.Name;Minimum=[string]$entry['ModuleVersion'];Path=$project.ManifestPath;Engine=$false}
            }
            if($project.Name -ine $selected.Module){continue}
            $engine=[IO.Path]::Combine($project.Directory,'engine','QuietSession.cs')
            if([IO.File]::Exists($engine)){@{Declarer='QuietSession.MinimumVersion';Minimum=(Set-QuietEngineMinimumText -Text (Read-QuietReleaseManifest $engine));Path=$engine;Engine=$true}}
        }
        foreach($item in $declared){
            if([version]$item.Minimum -le $version){continue}
            [pscustomobject]@{Declarer=$item.Declarer;Package=$selected.Module;Minimum=$item.Minimum;Version=$base;Path=$item.Path;Engine=$item.Engine
                Change=($item.Declarer+' requires '+$selected.Module+' '+$base+' (was '+$item.Minimum+')')}
        }
    }
}

function Get-QuietReleaseLoweredMinimum {
    <#
    .SYNOPSIS
    Describes the minimums that a release with LowerMinimum lowers in the current checkout; changes nothing.
    .PARAMETER WorkspaceRoot
    Source checkout whose files declare the minimums.
    .PARAMETER Module
    Discovered component aliases, full package names or All.
    .PARAMETER Version
    Requested base or full version.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string[]]$Module,[Parameter(Mandatory)][string]$Version)
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'GalleryRelease.psm1')) -DisableNameChecking -ErrorAction Stop
    $releases=@(Select-QuietGalleryReleaseTargets $WorkspaceRoot -Module $Module|ForEach-Object {[pscustomobject]@{Module=$_.Module;Version=$Version}})
    Get-QuietReleaseMinimumConflict -WorkspaceRoot $WorkspaceRoot -Release $releases|ForEach-Object {$_.Change}
}

function Get-QuietReleaseEdit {
    <#
    .SYNOPSIS
    Merges version edits and lowered minimums into one original and updated text for each file; writes nothing.
    .PARAMETER Release
    Selected releases whose manifest version changes.
    .PARAMETER Conflict
    Records of Get-QuietReleaseMinimumConflict to lower.
    #>
    [CmdletBinding()]
    param([object[]]$Release=@(),[object[]]$Conflict=@())
    $edits=[ordered]@{}
    foreach($item in $Release){$edits[$item.ManifestPath]=[pscustomobject]@{Path=$item.ManifestPath;OriginalText=$item.OriginalText;UpdatedText=$item.UpdatedText}}
    foreach($item in $Conflict){
        if(!$edits.Contains($item.Path)){
            $text=Read-QuietReleaseManifest $item.Path
            $edits[$item.Path]=[pscustomobject]@{Path=$item.Path;OriginalText=$text;UpdatedText=$text}
        }
        $edit=$edits[$item.Path]
        $edit.UpdatedText=if($item.Engine){Set-QuietEngineMinimumText -Text $edit.UpdatedText -Version $item.Version}
        else{Get-QuietDependencyManifestText -Text $edit.UpdatedText -Name $item.Package -Version $item.Version}
    }
    $edits.Values
}

function Assert-QuietReleaseDeclaredMinimum {
    <#
    .SYNOPSIS
    Refuses a release version below the minimum that a workspace module or the engine declares for the released package.
    .PARAMETER WorkspaceRoot
    Source checkout whose manifests declare the minimums.
    .PARAMETER Release
    Selected releases, each with its Module and Version.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][object[]]$Release)
    $conflicts=@(Get-QuietReleaseMinimumConflict -WorkspaceRoot $WorkspaceRoot -Release $Release)
    foreach($selected in $Release){
        $blocking=@($conflicts|Where-Object Package -CEQ $selected.Module|ForEach-Object {$_.Declarer+' requires '+$_.Minimum})
        if($blocking.Count){throw ('ReleaseVersionBelowDeclaredMinimum: '+$selected.Module+' '+$selected.Version+'; '+($blocking -join ', '))}
    }
}
function Get-QuietModuleReleaseSelection {
    <#
    .SYNOPSIS
    Selects per-package release versions and tags from already observed tag names; reads manifests only, without Git or network access.
    .PARAMETER WorkspaceRoot
    Source checkout whose business package manifests are discovered.
    .PARAMETER Module
    Discovered component aliases, full package names or All.
    .PARAMETER Version
    Common requested base or full version; preview counters remain independent per package.
    .PARAMETER Preview
    Explicit positive preview number, or null for the next available number.
    .PARAMETER PreviewSpecified
    Distinguishes omitted Preview from an explicitly supplied null.
    .PARAMETER NextPreview
    Requests automatic numeric preview selection.
    .PARAMETER NoCommit
    Requires every selected version to already match its manifest.
    .PARAMETER KnownTags
    Local tag names and remote ls-remote tag records; every selected tag must be absent from them.
    .PARAMETER LowerMinimum
    Accepts a version below a declared minimum, which the release commit then lowers. NoCommit still refuses it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[string[]]$Module=@('Core'),[Parameter(Mandatory)][string]$Version,
        [Nullable[int]]$Preview,[switch]$PreviewSpecified,[switch]$NextPreview,[switch]$NoCommit,[string[]]$KnownTags=@(),[switch]$LowerMinimum)
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'GalleryRelease.psm1')) -DisableNameChecking -ErrorAction Stop
    $targets=@(Select-QuietGalleryReleaseTargets $WorkspaceRoot -Module $Module)
    # PSMutant-Equivalent: -cnotmatch -> -notmatch: the pattern names no letter outside its two-case classes, and [semver] below refuses the only non-ASCII letters a caseless class adds.
    if($Version -cnotmatch '\A((?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))(?:-([A-Za-z][A-Za-z0-9-]*))?\z'){throw 'ReleaseVersionInvalid'}
    $hasSuffix=$Matches.ContainsKey(2)
    try{$null=[semver]$Version}catch{throw 'ReleaseVersionInvalid'}
    if(($NextPreview -or $PreviewSpecified) -and $hasSuffix){throw 'ReleasePreviewVersionConflict'}
    if($null -ne $Preview -and $Preview -lt 1){throw 'ReleasePreviewNumberInvalid'}
    if($NextPreview -and $PreviewSpecified -and $null -ne $Preview){throw 'ReleasePreviewSelectionConflict'}
    $known=@($KnownTags|ForEach-Object {($_ -split "`t")[-1] -creplace '\Arefs/tags/',''})
    $releases=[Collections.Generic.List[object]]::new()
    foreach($target in $targets){
        $number=$null;$selectedVersion=$Version
        if($NextPreview -or $PreviewSpecified){
            # A preview request carries no suffix: Version is the base version.
            $number=if($null -ne $Preview){[int]$Preview}else{Get-QuietNextPreviewNumber -Module $target.Module -Version $Version -Tags $known}
            $selectedVersion=$Version+'-preview'+$number
        }
        $tag=$target.Module+'/v'+$selectedVersion
        if($tag -cin $known){throw ('ReleaseTagAlreadyExists: '+$tag)}
        if($NoCommit -and $target.Version -cne $selectedVersion){throw 'ReleaseNoCommitRequiresCommittedVersions'}
        $text=Read-QuietReleaseManifest $target.ManifestPath
        $updated=Get-QuietReleaseManifestText -Text $text -Version $selectedVersion
        $releases.Add([pscustomobject]@{Module=$target.Module;Component=$target.Component;Version=$selectedVersion;Preview=$number;Tag=$tag;ManifestPath=$target.ManifestPath;OriginalText=$text;UpdatedText=$updated;VersionChanged=($target.Version -cne $selectedVersion)})
    }
    if(!$LowerMinimum -or $NoCommit){Assert-QuietReleaseDeclaredMinimum -WorkspaceRoot $WorkspaceRoot -Release $releases.ToArray()}
    $releases.ToArray()
}

function Invoke-QuietModuleRelease {
    <#
    .SYNOPSIS
    Plans selected releases: commits version edits on a work branch, or tags a merged commit and pushes only those tags.
    .DESCRIPTION
    No branch is ever pushed. When selected versions differ from HEAD, the edits are committed on the current work
    branch without tags; deliver that commit through a pull request. When versions already match HEAD (or NoCommit),
    annotated tags are created and, unless NoPush, pushed atomically only once HEAD is contained in the remote
    delivery branch.
    .PARAMETER WorkspaceRoot
    Clean Git source checkout.
    .PARAMETER Module
    Discovered component aliases, full package names or All.
    .PARAMETER Version
    Common requested base or full version; preview counters remain independent per package.
    .PARAMETER Preview
    Explicit positive preview number, or null for the next available number.
    .PARAMETER PreviewSpecified
    Distinguishes omitted Preview from an explicitly supplied null.
    .PARAMETER NextPreview
    Requests automatic numeric preview selection.
    .PARAMETER NoCommit
    Requires versions already committed; never creates mismatching tags on an older commit.
    .PARAMETER NoPush
    Creates local tags only; remote tags are still read to reject collisions before edits.
    .PARAMETER Remote
    Configured Git remote name.
    .PARAMETER DeliveryBranch
    Protected branch that receives release commits through pull requests and must contain tagged commits.
    .PARAMETER Message
    Optional release commit message.
    .PARAMETER GitCommand
    Operator's exact-argument quiet Git callback, returning Value, HasOutput and Lines.
    .PARAMETER CommitCommand
    Existing checked commit orchestration callback.
    .PARAMETER LowerMinimum
    Lowers every declared minimum above a selected version, in the same commit as the version edits.
    #>
    [CmdletBinding(SupportsShouldProcess,ConfirmImpact='Medium')]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[string[]]$Module=@('Core'),[Parameter(Mandatory)][string]$Version,
        [Nullable[int]]$Preview,[switch]$PreviewSpecified,[switch]$NextPreview,[switch]$NoCommit,[switch]$NoPush,
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Remote='origin',
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._/-]*\z')][string]$DeliveryBranch='develop',[string]$Message,
        [Parameter(Mandatory)][scriptblock]$GitCommand,[Parameter(Mandatory)][scriptblock]$CommitCommand,[switch]$LowerMinimum)
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'GalleryRelease.psm1')) -DisableNameChecking -ErrorAction Stop
    $revision=(& $GitCommand @('rev-parse','--verify','HEAD^{commit}')).Value
    $branch=(& $GitCommand @('rev-parse','--abbrev-ref','HEAD')).Value
    $dirty=(& $GitCommand @('status','--porcelain=v1','--untracked-files=normal')).HasOutput
    if(!$WhatIfPreference -and $dirty){throw 'ReleaseRequiresCleanCheckout'}
    $local=@((& $GitCommand @('tag','--list')).Lines)
    $remoteTags=@()
    $remoteChecked=!$WhatIfPreference
    if($remoteChecked){$remoteTags=@((& $GitCommand @('ls-remote','--tags','--refs',$Remote)).Lines)}
    $selection=@{WorkspaceRoot=$WorkspaceRoot;Module=$Module;Version=$Version;Preview=$Preview;PreviewSpecified=$PreviewSpecified;NextPreview=$NextPreview;NoCommit=$NoCommit;KnownTags=(@($local)+@($remoteTags));LowerMinimum=$LowerMinimum}
    $releases=@(Get-QuietModuleReleaseSelection @selection)
    $changed=@($releases|Where-Object VersionChanged)
    # Without LowerMinimum, or with NoCommit, the selection above already refused every conflict.
    $lowered=@(Get-QuietReleaseMinimumConflict -WorkspaceRoot $WorkspaceRoot -Release $releases)
    $commitEdits=!$NoCommit -and ($changed.Count -or $lowered.Count)
    $mode=if($commitEdits){'Commit'}else{'Tag'}
    if($commitEdits -and ($branch -ceq 'HEAD' -or $branch -ceq $DeliveryBranch)){throw ('ReleaseCommitRequiresWorkBranch: create a fix/*, feature/* or release/* branch (Invoke-QuietRelease.ps1 creates one); '+$DeliveryBranch+' only receives pull requests.')}
    $result=[pscustomobject]@{Mode=$mode;Revision=$revision;Branch=$branch;Remote=$Remote;DeliveryBranch=$DeliveryBranch;RemoteChecked=$remoteChecked;Committed=$false;Created=@();DeliveryChecked=$false;Pushed=$false;TagPushState='NotRequested';Releases=@($releases|Select-Object Module,Component,Version,Preview,Tag,VersionChanged);LoweredMinimums=@($lowered|ForEach-Object {$_.Change});Receipt=$null}
    $description=($result.Releases|ForEach-Object {$_.Tag}) -join ', '
    $action=if($commitEdits){'Commit version edits for '+$description+' on '+$branch+$(if($lowered.Count){'; '+($result.LoweredMinimums -join ', ')})+'; tags follow the merge into '+$DeliveryBranch}else{'Tag '+$description+'; push='+(!$NoPush)}
    if(!$PSCmdlet.ShouldProcess(($WorkspaceRoot+' @ '+$revision),$action)){return $result}
    $reportDirectory=[IO.Path]::Combine($WorkspaceRoot,('artifacts/releases/'+[guid]::NewGuid().ToString('N')))
    [void][IO.Directory]::CreateDirectory($reportDirectory)
    $result.Receipt=[IO.Path]::Combine($reportDirectory,'release.json')
    try{
        if($commitEdits){
            $edits=@(Get-QuietReleaseEdit -Release $changed -Conflict $lowered)
            foreach($edit in $edits){
                if((Read-QuietReleaseManifest $edit.Path) -cne $edit.OriginalText){throw 'ReleaseManifestChangedDuringPlanning'}
                [IO.File]::WriteAllText($edit.Path,$edit.UpdatedText,[Text.UTF8Encoding]::new($false))
            }
            if(!$Message){$Message='Release '+(($result.Releases|ForEach-Object {$_.Module+' '+$_.Version}) -join ', ')}
            $paths=@($edits|ForEach-Object {[IO.Path]::GetRelativePath($WorkspaceRoot,$_.Path).Replace([string][IO.Path]::DirectorySeparatorChar,'/')})
            $null=& $CommitCommand $WorkspaceRoot $Message $paths
            $result.Committed=$true
            $revision=(& $GitCommand @('rev-parse','--verify','HEAD^{commit}')).Value
            if($revision -ceq $result.Revision){throw 'ReleaseCommitDidNotAdvanceHead'}
            $result.Revision=$revision
            Write-Warning ('Release versions committed on '+$branch+'. Merge its pull request into '+$DeliveryBranch+', then rerun with -NoCommit on the updated '+$DeliveryBranch+' to create and push the tags.')
            return $result
        }
        if(!$NoPush){
            $null=Assert-QuietReleaseDelivery -Tag @($releases.Tag) -Revision $revision -Remote $Remote -DeliveryBranch $DeliveryBranch -GitCommand $GitCommand
            $result.DeliveryChecked=$true
        }
        if((& $GitCommand @('status','--porcelain=v1','--untracked-files=normal')).HasOutput){throw 'ReleaseCheckoutChangedBeforeTagging'}
        $batch=@{SchemaVersion=1;Revision=$revision;Tags=@($releases.Tag)}|ConvertTo-Json -Compress
        foreach($release in $releases){
            $plan=Resolve-QuietGalleryReleaseTag -WorkspaceRoot $WorkspaceRoot -Tag $release.Tag
            $annotation=$plan.Module+' '+$plan.Version+" release`n`nQuietly-Release-Batch: "+$batch
            $null=& $GitCommand @('-c','tag.gpgSign=false','tag','--annotate','--message',$annotation,'--',$release.Tag,$revision)
            $result.Created+=@($release.Tag)
        }
        if(!$NoPush){
            # Every created tag records $revision in its batch, so the set check also rejects a tag that points elsewhere.
            $null=Assert-QuietReleaseTagSet -Tag $result.Created -GitCommand $GitCommand
            $result.TagPushState='Pending'
            $null=& $GitCommand (@('push','--atomic',$Remote)+@($result.Created|ForEach-Object {'refs/tags/'+$_+':refs/tags/'+$_}))
            $result.Pushed=$true
            $result.TagPushState='Confirmed'
        }
        $result
    }catch{
        # PSMutant-Equivalent: -ceq -> -eq: the state is one of three names this function writes, and no other is Pending in another case.
        if($result.TagPushState -ceq 'Pending'){$result.TagPushState='Unknown'}
        $_.Exception.Data['ReleaseReceipt']=$result.Receipt
        Write-Warning ('Release stopped; retained local changes/tags and receipt: '+$result.Receipt)
        throw
    }finally{
        # The receipt nests three levels: the result, its releases and their values.
        # PSMutant-Equivalent: 8 -> 7: the receipt nests three levels only, which any depth from three writes whole.
        # PSMutant-Equivalent: 8 -> 9: the receipt nests three levels only, which any depth from three writes whole.
        $json=ConvertTo-QuietLfText ($result|ConvertTo-Json -Depth 8)
        [IO.File]::WriteAllText($result.Receipt,$json+"`n",[Text.UTF8Encoding]::new($false))
    }
}
Export-ModuleMember -Function Get-QuietNextPreviewNumber,Get-QuietReleaseManifestText,Get-QuietDependencyManifestText,Get-QuietReleaseMinimumConflict,Get-QuietReleaseLoweredMinimum,Assert-QuietReleaseDeclaredMinimum,Get-QuietModuleReleaseSelection,Assert-QuietReleaseTagSet,Assert-QuietReleaseDelivery,Push-QuietReleaseTags,Invoke-QuietModuleRelease
