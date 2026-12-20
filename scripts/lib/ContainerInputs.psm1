#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietContainerGroupScripts {
    <#
    .SYNOPSIS
    Selects existing script directories owned by discovered solution groups.
    .PARAMETER WorkspaceRoot
    Source checkout selected for staging.
    .PARAMETER Projects
    Projects whose manifests identify the owning solution groups.
    #>
  param([string]$WorkspaceRoot, [object[]]$Projects)
  foreach ($group in ($Projects | Select-Object -ExpandProperty SolutionGroup -Unique)) {
    $relative = "src/$group/scripts"
    if (Test-Path -LiteralPath ([IO.Path]::Combine($WorkspaceRoot, $relative)) -PathType Container) {
      $relative
    }
  }
}

function Copy-QuietContainerInputs {
    <#
    .SYNOPSIS
    Stages source, documentation, built modules and restored packages for networkless companion execution.
    .PARAMETER WorkspaceRoot
    Selected source checkout, already built and restored on the host.
    .PARAMETER Destination
    Owned staging directory, outside source inputs.
    .PARAMETER NativeOnly
    Copies only the independent native campaign sources and transport resources.
    .PARAMETER ContainerRuntime
    Effective transport selection; only this public key is forwarded into the staged dotenv file.
    #>
  [CmdletBinding(SupportsShouldProcess)]
  param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$Destination,[switch]$NativeOnly,[ValidateSet('','podman','docker')][string]$ContainerRuntime)
  if(!$PSCmdlet.ShouldProcess($Destination,'Copy explicit container inputs and restored NuGet packages')) {return}
  Import-Module ([IO.Path]::Combine($PSScriptRoot,'Common.psm1')) -DisableNameChecking -ErrorAction Stop
  $projects=if($NativeOnly) {@()}else {@(Get-QuietWorkspaceProjects $WorkspaceRoot)}
  $directories=if($NativeOnly) {@('src/Core/src/Quietly/native','src/Core/src/Quietly/resources/transport','src/Core/test/Quietly.Tests/native-tests')}else {
    @('scripts','build','docs','.github') +
    @($projects.Path) +
    @($(if(Test-Path -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'build-deps-powershell')) -PathType Container){'build-deps-powershell'})) +
    @(Get-QuietContainerGroupScripts -WorkspaceRoot $WorkspaceRoot -Projects $projects)
  }
  foreach($directory in $directories) {
    $source=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $directory)
    foreach($file in Get-ChildItem -LiteralPath $source -Recurse -File -Force) {
      $relative=[IO.Path]::GetRelativePath($source,$file.FullName)
      if($relative -match '(^|[\\/])(\.git|bin|obj|artifacts)[\\/]') {continue}
      if($file.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'ContainerInputLinkRejected'}
      $target=[IO.Path]::Combine(([IO.Path]::Combine($Destination,$directory)),$relative)
      [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
      Copy-Item -LiteralPath $file.FullName -Destination $target
    }
  }
  if($NativeOnly) {return}
  foreach($file in Get-ChildItem -LiteralPath $WorkspaceRoot -File -Force) {
    if($file.Extension -cne '.md' -and $file.Name -cnotin @('global.json','Directory.Build.props','Directory.Packages.props','Quietly.slnx','.gitattributes','.editorconfig','.gitignore','LICENSE')) {continue}
    Copy-Item -LiteralPath $file.FullName -Destination $Destination
  }
  # Only the files Git lists: an ignored scratch tree is neither walked nor hashed.
  foreach($file in Get-QuietSourceFiles $WorkspaceRoot -Listed (Get-QuietListedSourcePaths $WorkspaceRoot)) {
    if([IO.Path]::GetExtension($file.Path) -cnotin @('.slnx','.props','.targets') -and [IO.Path]::GetFileName($file.Path) -inotmatch '^NuGet\.Config$') {continue}
    $target=[IO.Path]::Combine($Destination,$file.Path)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    Copy-Item -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,$file.Path)) -Destination $target
  }
  $runtime=if($ContainerRuntime) {$ContainerRuntime}else {Get-QuietEnvValue -Path ([IO.Path]::Combine($WorkspaceRoot,'.env')) -Key QUIET_CONTAINER_RUNTIME}
  if($null -ne $runtime) {
    if($runtime -cnotin @('podman','docker')) {throw 'ContainerRuntimeConfigurationInvalid'}
    $null=Set-QuietEnvValue -Path ([IO.Path]::Combine($Destination,'.env')) -Key QUIET_CONTAINER_RUNTIME -Value $runtime -Confirm:$false
  }
  $packages=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
  foreach($project in $projects) {foreach($directory in Get-ChildItem -LiteralPath ((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $project.Path)) -Directory) {
      $assetsPath=[IO.Path]::Combine($directory.FullName,'obj/project.assets.json')
      if(!(Test-Path -LiteralPath $assetsPath)) {continue}
      $assets=Get-Content -LiteralPath $assetsPath -Raw -Encoding utf8|ConvertFrom-Json
      foreach($library in $assets.libraries.PSObject.Properties) {
        if($library.Value.type -cne 'package') {continue}
        $relative=[string]$library.Value.path
        # Two lower-case segments, neither of them '.' nor '..'.
        if($relative -cnotmatch '\A(?!\.{1,2}/)[a-z0-9_.-]+/(?!\.{1,2}\z)[a-z0-9_.+-]+\z') {throw 'ContainerNuGetPackagePathInvalid'}
        if($packages.ContainsKey($relative)) {continue}
        $cached=@(foreach($folder in $assets.packageFolders.PSObject.Properties.Name) {$candidate=[IO.Path]::Combine($folder,$relative);if(Test-Path -LiteralPath $candidate -PathType Container) {$candidate}})
        if(!$cached.Count) {throw ('ContainerRestoredPackageMissing: '+$relative)}
        if(!(Test-Path -LiteralPath ([IO.Path]::Combine($cached[0],'.nupkg.metadata')) -PathType Leaf)) {throw ('ContainerRestoredPackageMetadataMissing: '+$relative)}
        $packages.Add($relative,$cached[0])
      }
  }}
  foreach($package in $packages.GetEnumerator()) {
    $target=[IO.Path]::Combine($Destination,('artifacts/nuget-cache/'+$package.Key))
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    # NuGet treats a package without this hidden extraction marker as incomplete.
    # Linux Copy-Item omits dotfiles unless Force is explicit.
    Copy-Item -LiteralPath $package.Value -Destination $target -Recurse -Force
    if(!(Test-Path -LiteralPath ([IO.Path]::Combine($target,'.nupkg.metadata')) -PathType Leaf)) {throw ('ContainerStagedPackageMetadataMissing: '+$package.Key)}
  }
}

Export-ModuleMember -Function 'Copy-QuietContainerInputs'
