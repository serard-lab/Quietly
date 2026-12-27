#requires -Version 7.7
Set-StrictMode -Version Latest

Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'BinaryHeaders.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RuntimeTargets.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
function Get-QuietSourceFiles {
    <#
    .SYNOPSIS
    Enumerates source files while pruning generated directories and rejecting filesystem links.
    .PARAMETER Root
    Repository or project directory.
    .PARAMETER ExcludeChildren
    Top-level child repositories excluded from orchestration sources.
    .PARAMETER Directory
    Directories relative to Root to enumerate instead of the whole Root; paths stay relative to Root and the same
    pruning applies. A missing directory contributes nothing; Root itself or a directory outside it fails with
    SourceDirectoryOutsideRoot, and one that is a link with SourceLinkNotAllowed.
    .PARAMETER Listed
    Optional set of the paths Git lists ('/'-separated, relative to the repository). Only those files are hashed, and a
    directory that holds none of them is not walked, so an ignored scratch tree costs nothing and its links are not
    refused. Without it, every walked file is hashed.
    .PARAMETER ListedPrefix
    Path of Root relative to the repository that Listed is relative to; empty when Root is the repository.
    #>
    param([string]$Root,[string[]]$ExcludeChildren=@(),[string[]]$Directory=@(),[Collections.Generic.HashSet[string]]$Listed,[string]$ListedPrefix='')
    $rootPath=[IO.Path]::GetFullPath($Root)
    # Every directory above a listed file, keyed like Listed, so the walk enters only those.
    $listedDirectories=$null
    if($null -ne $Listed){
        $listedDirectories=[Collections.Generic.HashSet[string]]::new($Listed.Comparer)
        foreach($path in $Listed){for($cut=$path.LastIndexOf([char]'/');$cut -gt 0;$cut=$path.LastIndexOf([char]'/',$cut-1)){[void]$listedDirectories.Add($path.Substring(0,$cut))}}
    }
    $prefix=if($ListedPrefix){$ListedPrefix.Replace('\','/').Trim('/')+'/'}else{''}
    $pending=[Collections.Generic.Stack[string]]::new()
    if($Directory.Count -eq 0){$pending.Push($rootPath)}
    foreach($relative in $Directory){
        $full=[IO.Path]::GetFullPath([IO.Path]::Combine($rootPath,$relative))
        if(!$full.StartsWith($rootPath.TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){throw ('SourceDirectoryOutsideRoot: '+$relative)}
        if(![IO.Directory]::Exists($full)){continue}
        if([IO.File]::GetAttributes($full) -band [IO.FileAttributes]::ReparsePoint){throw ('SourceLinkNotAllowed: '+$full)}
        $pending.Push($full)
    }
    $files=[Collections.Generic.List[string]]::new()
    while($pending.Count){
        $directory=$pending.Pop()
        foreach($item in Get-ChildItem -LiteralPath $directory -Force){
            if($item.Name -in @('.git','.dotnet','.cache','bin','obj','artifacts','.vs','.profilers')){continue}
            if(!$item.PSIsContainer -and $item.Name -match '\.(json|csproj|props)\.bak-'){continue}
            if($item.Name -eq 'lib' -and $item.FullName -ne [IO.Path]::GetFullPath([IO.Path]::Combine($rootPath,'scripts/lib'))){continue}
            if($directory -eq $rootPath -and $item.Name -in $ExcludeChildren){continue}
            if($null -ne $Listed){
                $key=$prefix+([IO.Path]::GetRelativePath($rootPath,$item.FullName).Split([IO.Path]::DirectorySeparatorChar) -join '/')
                if(!$(if($item.PSIsContainer){$listedDirectories.Contains($key)}else{$Listed.Contains($key)})){continue}
            }
            if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw ('SourceLinkNotAllowed: '+$item.FullName)}
            if($item.PSIsContainer){$pending.Push($item.FullName)}else{$files.Add($item.FullName)}
        }
    }
    $sorted=$files.ToArray();[Array]::Sort($sorted,[StringComparer]::Ordinal)
    foreach($path in $sorted){[pscustomobject]@{Path=[IO.Path]::GetRelativePath($rootPath,$path).Split([IO.Path]::DirectorySeparatorChar) -join '/';Bytes=(Get-Item -LiteralPath $path -Force).Length;SHA256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash}}
}

function Get-QuietManifestDigest {
    <#
    .SYNOPSIS
    Hashes ordered portable paths and content hashes, independent from timestamps.
    .PARAMETER Files
    Source-file manifest records.
    #>
    param([object[]]$Files)
    [string[]]$lines=@($Files|ForEach-Object{([string]$_.Path)+' '+([string]$_.SHA256)})
    [Array]::Sort($lines,[StringComparer]::Ordinal)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($lines -join "`n"))))
}
function Get-QuietBinaryInputs {
    <#
    .SYNOPSIS
    Lists the actual source inputs for one compiled project and its engine reference.
    .PARAMETER WorkspaceRoot
    Quietly workspace.
    .PARAMETER Project
    Relative project path.
    #>
    param([string]$WorkspaceRoot,[string]$Project)
    $workspace=[IO.Path]::GetFullPath($WorkspaceRoot).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    $pending=[Collections.Generic.Stack[string]]::new();$pending.Push(((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $Project)))
    $visited=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $roots=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $packageNames=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $inherited=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $unknownPackages=$false
    while($pending.Count){
        $path=[IO.Path]::GetFullPath($pending.Pop())
        if(!$path.StartsWith($workspace,[StringComparison]::OrdinalIgnoreCase)){throw 'BinaryInputOutsideWorkspace'}
        if(!$visited.Add($path)){continue}
        $directory=Split-Path $path -Parent;[void]$roots.Add($directory)
        $ancestor=$directory
        while($ancestor -and ($ancestor+[IO.Path]::DirectorySeparatorChar).StartsWith($workspace,[StringComparison]::OrdinalIgnoreCase)){
            foreach($name in @('Directory.Build.props','Directory.Build.targets','Directory.Packages.props','NuGet.Config','nuget.config')){
                $policyPath=[IO.Path]::Combine($ancestor,$name)
                if(Test-Path -LiteralPath $policyPath){[void]$inherited.Add($policyPath)}
            }
            $ancestor=[IO.Path]::GetDirectoryName($ancestor)
        }
        $text=Get-Content -LiteralPath $path -Raw -Encoding utf8
        if($text -match '<!DOCTYPE'){throw 'BinaryInputDtdRejected'}
        $document=[xml]::new();$document.XmlResolver=$null;$document.LoadXml($text)
        foreach($reference in $document.SelectNodes('//PackageReference')){
            $name=if($reference.HasAttribute('Include')){$reference.GetAttribute('Include')}else{$reference.GetAttribute('Update')}
            if($name -match '[$*?;]' -or !$name){$unknownPackages=$true}else{[void]$packageNames.Add($name)}
        }
        if($document.SelectNodes('//Import').Count){$unknownPackages=$true}
        foreach($import in $document.SelectNodes('//Import[@Project]')){
            # MSBuild separates with a backslash and reads it as a separator on every host, as here.
            $include=$import.GetAttribute('Project').Replace('\','/')
            if($include -notmatch '[$*?;]'){
                $imported=[IO.Path]::GetFullPath($include,$directory)
                if(!$imported.StartsWith($workspace,[StringComparison]::OrdinalIgnoreCase)){throw 'BinaryInputOutsideWorkspace'}
                if(Test-Path -LiteralPath $imported){[void]$inherited.Add($imported)}
            }
        }
        foreach($reference in $document.SelectNodes('//ProjectReference[@Include]|//Compile[@Include]')){
            $include=$reference.GetAttribute('Include').Replace('\','/')
            if($include -match '[$*?;]'){throw ('BinaryInputExpressionUnsupported: '+$include)}
            $dependency=[IO.Path]::GetFullPath(([IO.Path]::Combine($directory,$include)))
            # A referenced project is checked when it is taken from the stack, like the selected project.
            # PSMutant-Equivalent: -ceq -> -eq: XPath compares names in exact case, so it selects only the elements ProjectReference and Compile.
            if($reference.Name -ceq 'ProjectReference'){$pending.Push($dependency);continue}
            if(!$dependency.StartsWith($workspace,[StringComparison]::OrdinalIgnoreCase)){throw 'BinaryInputOutsideWorkspace'}
            [void]$roots.Add((Split-Path $dependency -Parent))
        }
    }
    $files=foreach($root in $roots){foreach($file in Get-QuietSourceFiles $root){$file.Path=[IO.Path]::GetRelativePath($WorkspaceRoot,(Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $file.Path)).Split([IO.Path]::DirectorySeparatorChar) -join '/';$file}}
    $sdk=[IO.Path]::Combine($WorkspaceRoot,'global.json')
    $spec=Resolve-QuietWorkspacePath $WorkspaceRoot 'Quietly/protocol.json'
    $packages=[IO.Path]::Combine($WorkspaceRoot,'Directory.Packages.props')
    @($files)+@([pscustomobject]@{Path='global.json';Bytes=(Get-Item $sdk).Length;SHA256=(Get-FileHash $sdk -Algorithm SHA256).Hash})
    if(@($visited|Where-Object {[IO.Path]::GetFileName($_) -ceq 'Quietly.Engine.csproj'}).Count){
        [pscustomobject]@{Path='src/Core/src/Quietly/protocol.json';Bytes=(Get-Item $spec).Length;SHA256=(Get-FileHash $spec -Algorithm SHA256).Hash}
    }
    $packageText=[IO.File]::ReadAllText($packages,[Text.Encoding]::UTF8)
    if($packageText -match '<!DOCTYPE'){throw 'BinaryInputDtdRejected'}
    $packageXml=[xml]::new();$packageXml.XmlResolver=$null;$packageXml.LoadXml($packageText)
    if(@($packageXml.SelectNodes('//CentralPackageTransitivePinningEnabled')|Where-Object {$_.InnerText.Trim() -ine 'false'}).Count){$unknownPackages=$true}
    if(!$unknownPackages){
        foreach($entry in @($packageXml.SelectNodes('//PackageVersion'))){
            $name=if($entry.HasAttribute('Include')){$entry.GetAttribute('Include')}else{$entry.GetAttribute('Update')}
            if($name -and !$packageNames.Contains($name)){[void]$entry.ParentNode.RemoveChild($entry)}
        }
    }
    $semantic=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($packageXml.OuterXml)))
    [pscustomobject]@{Path='Directory.Packages.props';Bytes=(Get-Item $packages).Length;SHA256=$semantic;RawSHA256=(Get-FileHash $packages -Algorithm SHA256).Hash;HashKind='EffectivePackageDeclarations'}
    $policy=[IO.Path]::Combine($WorkspaceRoot,'Directory.Build.props')
    if(Test-Path -LiteralPath $policy){[pscustomobject]@{Path='Directory.Build.props';Bytes=(Get-Item $policy).Length;SHA256=(Get-FileHash $policy -Algorithm SHA256).Hash}}
    foreach($extra in $inherited|Sort-Object){
        if($extra -in $policy,$packages){continue}
        [pscustomobject]@{Path=[IO.Path]::GetRelativePath($WorkspaceRoot,$extra).Split([IO.Path]::DirectorySeparatorChar) -join '/';Bytes=(Get-Item $extra).Length;SHA256=(Get-FileHash $extra -Algorithm SHA256).Hash}
    }
    foreach($relative in @('scripts/Build-Workspace.ps1','scripts/lib/SourceIdentity.psm1','scripts/lib/WorkspaceProjects.psm1','scripts/lib/WorkspacePublication.psm1')){
        $contract=[IO.Path]::Combine($WorkspaceRoot,$relative)
        if(Test-Path -LiteralPath $contract){[pscustomobject]@{Path=$relative;Bytes=(Get-Item $contract).Length;SHA256=(Get-FileHash $contract -Algorithm SHA256).Hash}}
    }
}
function Get-QuietProjectAssembly {
    <#
    .SYNOPSIS
    Reads the assembly file name and output kind one project declares, as inert XML, without running MSBuild.
    .PARAMETER WorkspaceRoot
    Source workspace.
    .PARAMETER Project
    Relative project path; its file name is the assembly name unless the project declares AssemblyName.
    #>
    param([string]$WorkspaceRoot,[string]$Project)
    $path=Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $Project
    $text=[IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)
    if($text -match '<!DOCTYPE'){throw 'ProjectDtdRejected'}
    $document=[xml]::new();$document.XmlResolver=$null;$document.LoadXml($text)
    $name=@($document.SelectNodes('//AssemblyName')|ForEach-Object {$_.InnerText.Trim()}|Where-Object {$_})|Select-Object -Last 1
    if(!$name){$name=[IO.Path]::GetFileNameWithoutExtension($path)}
    if($name -cnotmatch '\A[A-Za-z0-9_.-]+\z'){throw ('ProjectAssemblyNameInvalid: '+$Project)}
    $kind=@($document.SelectNodes('//OutputType')|ForEach-Object {$_.InnerText.Trim()})|Select-Object -Last 1
    [pscustomobject]@{Assembly=$name+'.dll';Executable=($kind -ceq 'Exe' -or $kind -ceq 'WinExe')}
}
function Write-QuietBuildManifest {
    <#
    .SYNOPSIS
    Binds built files to their exact C# and SDK inputs; never includes business output.
    .PARAMETER WorkspaceRoot
    Source workspace.
    .PARAMETER Project
    Relative project path.
    .PARAMETER Output
    Relative compiled output directory.
    .PARAMETER Inputs
    Source snapshot captured before compilation.
    .PARAMETER Configuration
    Actual build configuration.
    .PARAMETER RuntimeIdentifier
    Published target RID or portable for the test/reference build.
    .PARAMETER PlatformTarget
    Actual compiler architecture, independently checked from PE headers for Windows publications.
    .PARAMETER ReadyToRun
    Requires a verified ReadyToRun native header before recording the publication.
    .PARAMETER ReadyToRunTargets
    RID slots selected by this build; portable manifests use this to exclude stale slots.
    #>
    param([string]$WorkspaceRoot,[string]$Project,[string]$Output,[Parameter(Mandatory)][object[]]$Inputs,[string]$Configuration='Release',[string]$RuntimeIdentifier='portable',[string]$PlatformTarget='AnyCPU',[switch]$ReadyToRun,[string[]]$ReadyToRunTargets=@())
    $after=@(Get-QuietBinaryInputs $WorkspaceRoot $Project)
    # PSMutant-Equivalent: -cne -> -ne: both digests are written by one function in upper-case hexadecimal, so they never differ by case only.
    if((Get-QuietManifestDigest $Inputs) -cne (Get-QuietManifestDigest $after)){throw ('SourcesChangedDuringBuild: '+$Project)}
    $directory=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $Output)
    if($ReadyToRun){
        $image=[IO.Path]::Combine($directory,(Get-QuietProjectAssembly $WorkspaceRoot $Project).Assembly)
        if(![IO.File]::Exists($image) -or !(Test-QuietReadyToRunImage $image)){throw ('ReadyToRunImageMissing: '+$Output)}
    }
    $binaries=@(Get-ChildItem -LiteralPath $directory -File|Where-Object Name -NE 'build-manifest.json'|Sort-Object Name|ForEach-Object{@{Path=$_.Name;Bytes=$_.Length;SHA256=(Get-FileHash $_.FullName -Algorithm SHA256).Hash}})
    Write-WorkspaceJson ([IO.Path]::Combine($directory,'build-manifest.json')) @{SchemaVersion=1;Project=$Project;Configuration=$Configuration;RuntimeIdentifier=$RuntimeIdentifier;PlatformTarget=$PlatformTarget;ReadyToRun=[bool]$ReadyToRun;ReadyToRunTargets=$ReadyToRunTargets;SourceSHA256=(Get-QuietManifestDigest $Inputs);Inputs=$Inputs;Binaries=$binaries}
}
function Test-QuietBuildManifest {
    <#
    .SYNOPSIS
    Rejects stale or modified compiled output before tests, including runs using SkipBuild.
    .PARAMETER WorkspaceRoot
    Current source checkout.
    .PARAMETER Output
    Relative compiled output directory.
    #>
    param([string]$WorkspaceRoot,[string]$Output)
    $directory=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $Output)
    $path=[IO.Path]::Combine($directory,'build-manifest.json')
    if(!(Test-Path -LiteralPath $path)){throw ('BuildManifestMissing: '+$Output)}
    $manifest=Get-Content -LiteralPath $path -Encoding utf8 -Raw|ConvertFrom-Json
    $inputs=@(Get-QuietBinaryInputs $WorkspaceRoot $manifest.Project)
    if((Get-QuietManifestDigest $inputs) -cne $manifest.SourceSHA256){throw ('StaleBuild: '+$manifest.Project)}
    foreach($file in $manifest.Binaries){
        # PSMutant-Equivalent: -cne -> -ne: the file name is the end of the same path, so it is shorter than the path or equal to it, case included.
        if([IO.Path]::GetFileName($file.Path) -cne $file.Path){throw 'BuildManifestUnsafePath'}
        $binary=[IO.Path]::Combine($directory,$file.Path)
        if(!(Test-Path -LiteralPath $binary) -or (Get-FileHash -LiteralPath $binary -Algorithm SHA256).Hash -cne $file.SHA256){throw ('BuildBinaryMismatch: '+$binary)}
    }
    $precompiled=$manifest.PSObject.Properties['ReadyToRun'] -and $manifest.ReadyToRun
    $published=$manifest.PSObject.Properties['RuntimeIdentifier'] -and $manifest.RuntimeIdentifier -ne 'portable'
    $shape=Get-QuietProjectAssembly $WorkspaceRoot $manifest.Project
    if($precompiled){
        $image=[IO.Path]::Combine($directory,$shape.Assembly)
        if(![IO.File]::Exists($image) -or !(Test-QuietReadyToRunImage $image)){throw ('ReadyToRunImageMissing: '+$Output)}
    }
    if($published){
        $target=Get-QuietRuntimeTargets $WorkspaceRoot|Where-Object Rid -CEQ $manifest.RuntimeIdentifier
        if(!$target -or $manifest.PlatformTarget -cne $target.PlatformTarget){throw 'EnginePublicationTargetInvalid'}
        # A library slot, such as a precompiled parser, has no apphost to check.
        Assert-QuietRuntimePublication $directory $target -Assembly $shape.Assembly -Library:(!$shape.Executable)
    }
    return $manifest
}
function Read-QuietRepositoryValue {
    <#
    .SYNOPSIS
    Reads one Git scalar without treating an unborn revision as a fabricated value.
    .PARAMETER Path
    Monorepo root.
    .PARAMETER Arguments
    Read-only Git argument vector.
    #>
    param([string]$Path,[string[]]$Arguments)
    $state=@{Value=[Text.StringBuilder]::new()}
    $result=Invoke-CiProcess -FilePath git -ArgumentList (@('-c',('safe.directory='+[IO.Path]::GetFullPath($Path)))+$Arguments) -WorkingDirectory $Path -State $state -OnOutput {param($e,$s)if($e.Stream -eq 'stdout'){[void]$s.Value.Append($e.Text)}}
    if($result.Outcome -eq 'Success'){return $state.Value.ToString().Trim()};return $null
}
function Get-QuietListedSourcePaths {
    <#
    .SYNOPSIS
    Returns the set of paths Git lists in a checkout: tracked files and untracked files no ignore rule excludes.
    .DESCRIPTION
    Returns $null when the root has no .git, so a caller then walks every file. The paths are relative to the root and
    '/'-separated, as Get-QuietSourceFiles -Listed expects. A failed listing throws MonorepoSourceListUnavailable.
    .PARAMETER WorkspaceRoot
    Repository root.
    #>
    param([string]$WorkspaceRoot)
    if(!(Test-Path -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'.git')))){return $null}
    $selection=@{Files=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)}
    $listed=Invoke-CiProcess -FilePath git -ArgumentList @('-c',('safe.directory='+[IO.Path]::GetFullPath($WorkspaceRoot)),'-c','core.quotepath=false','ls-files','--cached','--others','--exclude-standard') -WorkingDirectory $WorkspaceRoot -State $selection -OnOutput {param($e,$s)if($e.Stream -eq 'stdout'){[void]$s.Files.Add($e.Text)}}
    if($listed.Outcome -ne 'Success'){throw 'MonorepoSourceListUnavailable'}
    # The comma keeps the set whole: the pipeline would otherwise send its paths one by one.
    return ,$selection.Files
}
function Get-QuietWorkspaceIdentity {
    <#
    .SYNOPSIS
    Captures one repository, discovered project identities and the binaries actually tested.
    .PARAMETER WorkspaceRoot
    Quietly root.
    .PARAMETER IncludeBinaries
    Verifies build/source associations and records binary digests.
    .PARAMETER Suite
    Restricts binary verification to the selected dependency closure; source drift still covers the checkout.
    #>
    param([string]$WorkspaceRoot,[switch]$IncludeBinaries,[string]$Suite='All')
    $children=@(Get-QuietWorkspaceProjects $WorkspaceRoot)
    $revision=$null;$tree=$null;$remote=$null;$dirty=$false
    $allowedFiles=$null
    if(Test-Path -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'.git'))){
        $revision=Read-QuietRepositoryValue $WorkspaceRoot @('rev-parse','--verify','HEAD')
        $tree=Read-QuietRepositoryValue $WorkspaceRoot @('rev-parse','--verify','HEAD^{tree}')
        $remote=Read-QuietRepositoryValue $WorkspaceRoot @('remote','get-url','origin')
        $dirty=![string]::IsNullOrWhiteSpace((Read-QuietRepositoryValue $WorkspaceRoot @('status','--porcelain=v1')))
        $allowedFiles=Get-QuietListedSourcePaths $WorkspaceRoot
    }
    # In a checkout only the files Git lists are hashed: an ignored tree is neither read nor walked.
    $projects=@(foreach($child in $children){$files=@(Get-QuietSourceFiles $child.Directory -Listed $allowedFiles -ListedPrefix $child.Path);@{Name=$child.Name;Path=$child.Path;SourceSHA256=(Get-QuietManifestDigest $files);Files=$files}})
    $rootFiles=@(Get-QuietSourceFiles $WorkspaceRoot -Listed $allowedFiles)
    $repository=@{Name='Quietly';Revision=$revision;Tree=$tree;Remote=$remote;Dirty=$dirty;SourceSHA256=(Get-QuietManifestDigest $rootFiles);Files=$rootFiles}
    $binaries=@()
    if($IncludeBinaries){
        $selectedModules=@(Get-QuietWorkspaceBuildSelection $WorkspaceRoot -Suite $Suite)
        foreach($distribution in Get-QuietWorkspaceBuildProjects $WorkspaceRoot|Where-Object Package -CIn $selectedModules){$binaries+=Test-QuietBuildManifest $WorkspaceRoot $distribution.Output}
    }
    if($IncludeBinaries){
        $rids=@((Get-QuietRuntimeTargets $WorkspaceRoot).Rid)
        $verified=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach($rid in $rids){
            $output='src/Core/src/Quietly/lib/engine/'+$rid
            if(Test-Path -LiteralPath ((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $output))){$binaries+=Test-QuietBuildManifest $WorkspaceRoot $output;[void]$verified.Add($rid)}
        }
        # Every ReadyToRun slot the portable engine announces must exist, even one whose directory is missing.
        $portable=Test-QuietBuildManifest $WorkspaceRoot 'src/Core/src/Quietly/lib/engine'
        foreach($rid in @($(if($portable.PSObject.Properties['ReadyToRunTargets']){$portable.ReadyToRunTargets}))) {
            if($rid -notin $rids){throw 'ReadyToRunTargetInvalid'}
            if(!$verified.Contains($rid)){$binaries+=Test-QuietBuildManifest $WorkspaceRoot ('src/Core/src/Quietly/lib/engine/'+$rid)}
        }
    }
    $originPath=[IO.Path]::Combine($WorkspaceRoot,'transport-origin.json')
    $origin=if(Test-Path -LiteralPath $originPath){Get-Content -LiteralPath $originPath -Encoding utf8 -Raw -ErrorAction Stop|ConvertFrom-Json}else{$null}
    return @{SchemaVersion=3;Repository=$repository;Projects=$projects;Builds=$binaries;TransportOrigin=$origin}
}

Export-ModuleMember -Function 'Get-QuietBinaryInputs','Get-QuietListedSourcePaths','Get-QuietManifestDigest','Get-QuietPeMachine','Get-QuietProjectAssembly','Get-QuietSourceFiles','Get-QuietWorkspaceBuildProjects','Get-QuietWorkspaceBuildSelection','Get-QuietWorkspaceDotNetHost','Get-QuietWorkspaceIdentity','Get-QuietWorkspacePackages','Get-QuietWorkspaceProjects','Get-QuietWorkspaceSuiteNames','Get-QuietWorkspaceSuiteSelection','Get-QuietWorkspaceTestSuites','New-QuietWorkspaceSuiteParameter','Read-QuietRepositoryValue','Test-QuietBuildManifest','Write-QuietBuildManifest'
