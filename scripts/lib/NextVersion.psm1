#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Gallery.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietNextVersionPlan {
    <#
    .SYNOPSIS
    Finds the business modules that require one module and the minimum each would declare at its next version; writes nothing.
    .PARAMETER Module
    Business module alias or full module name.
    .PARAMETER Version
    Next version, with its optional prerelease label.
    .PARAMETER Minimum
    Three-part minimum for every dependent. Empty keeps each declared minimum, lowered to the next version when it is above.
    .PARAMETER OutputDirectory
    New directory for the test, or empty for a unique directory under .tmp in the workspace.
    .PARAMETER WorkspaceRoot
    Checkout whose manifests are discovered.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Module,[Parameter(Mandatory)][string]$Version,[string]$Minimum,[string]$OutputDirectory,[Parameter(Mandatory)][string]$WorkspaceRoot)
    $next=Get-QuietGalleryVersion $Version
    if($Minimum -and (Get-QuietGalleryVersion $Minimum).Prerelease){throw "NextVersionMinimumInvalid: $Minimum"}
    $business=@(Get-QuietWorkspaceProjects -WorkspaceRoot $WorkspaceRoot|Where-Object {$_.Suite})
    $target=$business|Where-Object {$_.Suite -ieq $Module -or $_.Name -ieq $Module}
    if(!$target){throw "NextVersionUnknownModule: $Module"}
    $dependents=@(foreach($project in $business){
        foreach($entry in $project.Manifest['RequiredModules']){
            $table=$entry -is [Collections.IDictionary]
            if(($table ? $entry['ModuleName'] : $entry) -ine $target.Name){continue}
            $declared=$table ? [string]$entry['ModuleVersion'] : ''
            if(!$declared){throw "NextVersionMinimumMissing: $($project.Name)"}
            $effective=if($Minimum){$Minimum}elseif([version]$declared -gt [version]$next.BaseVersion){$next.BaseVersion}else{$declared}
            [pscustomobject]@{Name=$project.Name;Declared=$declared;Minimum=$effective}
        }
    })
    if(!$dependents.Count){throw "NextVersionWithoutDependent: $($target.Name)"}
    $root=[IO.Path]::GetFullPath($WorkspaceRoot,$PWD.ProviderPath)
    $directory=if($OutputDirectory){[IO.Path]::GetFullPath($OutputDirectory,$PWD.ProviderPath)}else{[IO.Path]::Combine($root,'.tmp','next-version-'+[guid]::NewGuid().ToString('N'))}
    [pscustomobject]@{Module=$target.Name;Version=$Version;BaseVersion=$next.BaseVersion;Prerelease=$next.Prerelease;Dependents=$dependents;OutputDirectory=$directory
        Description="Test $($target.Name) $Version with stand-ins for "+[string]::Join(', ',@($dependents|ForEach-Object {"$($_.Name) (requires $($_.Minimum))"}))}
}

function New-QuietNextVersionStandIn {
    <#
    .SYNOPSIS
    Writes an empty script module that carries only a name, a version and at most one requirement.
    .PARAMETER Directory
    Existing module root that receives the stand-in.
    .PARAMETER Name
    Name of the stand-in.
    .PARAMETER Version
    Three-part version.
    .PARAMETER Prerelease
    Prerelease label, or empty.
    .PARAMETER Requires
    Name of the required stand-in, or empty.
    .PARAMETER Minimum
    Minimum version of the required stand-in.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Directory,[Parameter(Mandatory)][string]$Name,[Parameter(Mandatory)][string]$Version,[string]$Prerelease,[string]$Requires,[string]$Minimum)
    $path=[IO.Path]::Combine($Directory,$Name)
    $null=[IO.Directory]::CreateDirectory($path)
    $required=if($Requires){"RequiredModules=@(@{ModuleName='$Requires';ModuleVersion='$Minimum'})`n"}
    $label=if($Prerelease){"PrivateData=@{PSData=@{Prerelease='$Prerelease'}}`n"}
    $text="@{`nRootModule='$Name.psm1'`nModuleVersion='$Version'`nGUID='$([guid]::NewGuid())'`nAuthor='Quietly'`nDescription='Stand-in of Test-NextVersion.ps1'`nFunctionsToExport=@()`n$required$label}`n"
    [IO.File]::WriteAllText([IO.Path]::Combine($path,"$Name.psm1"),"#requires -Version 7.0`n",[Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText([IO.Path]::Combine($path,"$Name.psd1"),$text,[Text.UTF8Encoding]::new($false))
    $path
}

function Test-QuietNextVersion {
    <#
    .SYNOPSIS
    Installs the stand-in of each dependent from a local folder, then loads what was installed.
    .DESCRIPTION
    The client never compares a dependency with its declared minimum: it can install a set that PowerShell refuses to
    load. Only the load proves the minimum. Registers a uniquely named local PSResource repository for the duration of
    the test. Saves packages in the output directory, installs none for the user.
    .PARAMETER Plan
    Result of Get-QuietNextVersionPlan.
    .OUTPUTS
    One record per dependent: Module, Version, Dependent, Declared, Minimum, Installs, Loads and the Reason of a refusal.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Plan)
    $ErrorActionPreference='Stop'
    if([IO.Directory]::Exists($Plan.OutputDirectory)){throw "NextVersionOutputExists: $($Plan.OutputDirectory)"}
    # A prefix keeps the stand-ins apart from the real modules, which may be loaded or installed on this host.
    $prefix='NextVersion.'
    $target=$prefix+$Plan.Module
    $modules=[IO.Path]::Combine($Plan.OutputDirectory,'modules')
    $feed=[IO.Path]::Combine($Plan.OutputDirectory,'feed')
    $null=[IO.Directory]::CreateDirectory($feed)
    $repository='QuietlyNextVersion'+[guid]::NewGuid().ToString('N')
    $modulePath=$env:PSModulePath
    Register-PSResourceRepository -Name $repository -Uri $feed -Trusted
    try{
        $path=New-QuietNextVersionStandIn -Directory $modules -Name $target -Version $Plan.BaseVersion -Prerelease $Plan.Prerelease
        Publish-PSResource -Path $path -Repository $repository
        foreach($dependent in $Plan.Dependents){
            $name=$prefix+$dependent.Name
            $path=New-QuietNextVersionStandIn -Directory $modules -Name $name -Version '1.0.0' -Requires $target -Minimum $dependent.Minimum
            # Validation would load the manifest and refuse the package before the client could resolve it.
            Publish-PSResource -Path $path -Repository $repository -SkipDependenciesCheck -SkipModuleManifestValidate
            $saved=[IO.Path]::Combine($Plan.OutputDirectory,'installed',$dependent.Name)
            $null=[IO.Directory]::CreateDirectory($saved)
            $installs=$loads=$false
            $reason=''
            try{
                Save-PSResource -Name $name -Prerelease -Repository $repository -Path $saved
                if(![IO.Directory]::Exists([IO.Path]::Combine($saved,$target))){throw "NextVersionNotInstalled: $($Plan.Module)"}
                $installs=$true
                $env:PSModulePath=$saved+[IO.Path]::PathSeparator+$modulePath
                Import-Module ([IO.Path]::Combine($saved,$name)) -DisableNameChecking -ErrorAction Stop
                $loads=$true
            }catch{$reason=$_.Exception.Message}
            finally{
                $env:PSModulePath=$modulePath
                Remove-Module -Name $name,$target -ErrorAction Ignore
            }
            [pscustomobject]@{Module=$Plan.Module;Version=$Plan.Version;Dependent=$dependent.Name;Declared=$dependent.Declared;Minimum=$dependent.Minimum;Installs=$installs;Loads=$loads;Reason=$reason}
        }
    }finally{Unregister-PSResourceRepository -Name $repository}
}
function Assert-QuietNextVersion {
    <#
    .SYNOPSIS
    Fails when a dependent could not install and load the next version.
    .PARAMETER Result
    Records of Test-QuietNextVersion.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Result)
    $refused=@($Result|Where-Object {!$_.Loads}|ForEach-Object {"$($_.Dependent) requires $($_.Module) $($_.Minimum)"})
    if($refused.Count){throw "NextVersionRefused: $($Result[0].Version), "+[string]::Join(', ',$refused)}
}

Export-ModuleMember -Function 'Get-QuietNextVersionPlan','Test-QuietNextVersion','Assert-QuietNextVersion'
