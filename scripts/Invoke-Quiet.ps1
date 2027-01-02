#requires -Version 7.7
#requires -PSEdition Core
<#
.SYNOPSIS
Runs a PowerShell block with the checkout's local Quietly Core and selected companion modules.
.DESCRIPTION
Imports the exact local Core manifest into script scope without rebuilding. ForceReload
optionally forces module reimport; imports otherwise reuse loaded modules. Selected local
companion manifests are imported after Core. An interactive console selects the built local Git companion by default.
The block runs in the current process, can call quiet, and receives a local
orchestration context with fresh Data and State hashtables unless Runtime is supplied.
Its Bootstrap member describes the build that was imported: WorkspaceRoot, Script, Companion,
Modules, Quiet (the Invoke-Quietly command of that Core), ConsoleAssembly and Source. A supplied
Runtime receives it only when it declares a settable Bootstrap property.
This context is separate from the native runtime passed to OnOutput/OnComplete callbacks.
Pipeline output and terminating errors from Code are passed to the caller unchanged.
WhatIf skips both module import and block execution.
.PARAMETER Code
PowerShell block invoked once with Runtime as its first positional argument.
.PARAMETER Runtime
Optional non-null caller-owned context, passed by reference without serialization.
.PARAMETER Companion
Local business companions loaded after Core. Omit to include built Git in an interactive console.
Pass an empty array to select only Core.
.PARAMETER ForceReload
Passes Force to each selected local module import. Does not replace loaded assemblies.
.EXAMPLE
./scripts/Invoke-Quiet.ps1 -Code {
    param($runtime)
    $runtime.Data.Result = quiet -AsObject -OnComplete { param($native) $native.Data } dotnet --version
    $runtime.Data.Result
}
Returns the native result object. Supply an OnOutput callback to analyze native output.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateNotNull()][scriptblock]$Code,
    [ValidateNotNull()][object]$Runtime = [pscustomobject]@{ Data = @{}; State = @{}; Bootstrap = $null },
    [ArgumentCompleter({
        param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
        Get-QuietWorkspaceCompanionCompletion -WorkspaceRoot ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Argument $PSBoundParameters
    })][string[]]$Companion = @(),
    [switch]$ForceReload
)
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
$ErrorActionPreference = 'Stop'
$workspaceRoot = Split-Path $PSScriptRoot -Parent
$moduleNames = [Collections.Generic.List[string]]::new()
$moduleNames.Add('Quietly')
$consoleDefaults = !$PSBoundParameters.ContainsKey('Companion') -and $Host.Name -eq 'ConsoleHost' -and
    ![Console]::IsInputRedirected -and ![Console]::IsOutputRedirected
if($Companion.Count -or $consoleDefaults){
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
    $available=@(Get-QuietWorkspaceProjects $workspaceRoot | Where-Object { !$_.IsTest -and $_.Suite -cne 'Core' })
    if($consoleDefaults){
        $git = $available | Where-Object Suite -CEQ 'Git'
        if($git){
            $framework = 'net{0}.0' -f [Math]::Min(11,[Environment]::Version.Major)
            $gitBuilds = Get-QuietWorkspaceBuildProjects $workspaceRoot |
                Where-Object { $_.Package -ceq $git.Name -and $_.TargetFramework -ceq $framework }
            foreach($build in $gitBuilds){
                $receipt = [IO.Path]::Combine($workspaceRoot,$build.Output,'build-manifest.json')
                if(Test-Path -LiteralPath $receipt -PathType Leaf){$Companion=@($git.Suite);break}
            }
        }
    }
    foreach($name in $Companion){
        $match=@($available | Where-Object Suite -IEQ $name)
        if($match.Count -ne 1){throw ('QuietLocalCompanionUnknown: '+$name)}
        if(!$moduleNames.Contains($match[0].Name)){$moduleNames.Add($match[0].Name)}
    }
}
if (!$PSCmdlet.ShouldProcess($PSCommandPath, ('Import local Quietly Core{0} and execute Code' -f $(if($Companion.Count){' with '+($Companion -join ', ')}else{''})))) { return }
$introduced=[Collections.Generic.List[string]]::new()
$reloaded=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$bootstrapModules=[Collections.Generic.List[object]]::new()
if($ForceReload){
    $loadedModules=@{}
    foreach($moduleName in $moduleNames){
        $expectedPath=[IO.Path]::GetFullPath([IO.Path]::Combine((Resolve-QuietWorkspacePath -WorkspaceRoot $workspaceRoot -RelativePath $moduleName),($moduleName+'.psm1')))
        $loadedModules[$moduleName]=@(Get-Module -Name $moduleName -All)
        foreach($loaded in $loadedModules[$moduleName]){
            if($loaded.Path -ne $expectedPath){throw "QuietLocalModuleConflict: start a fresh PowerShell session; loaded $($loaded.Path), expected $expectedPath"}
        }
    }
    # Remove dependents before Core; explicit removal also clears nested binary-module exports.
    for($index=$moduleNames.Count-1;$index -ge 0;$index--){
        foreach($loaded in $loadedModules[$moduleNames[$index]]){
            Remove-Module -ModuleInfo $loaded -Force -ErrorAction Stop
            [void]$reloaded.Add($moduleNames[$index])
        }
    }
}
try{
    # A module that a selected companion requires must be visible from that companion's own scope.
    $requiredByCompanion=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if($Companion.Count){
        [void]$requiredByCompanion.Add('Quietly')
        foreach($moduleName in $moduleNames){
            $manifest=Import-PowerShellDataFile -LiteralPath ([IO.Path]::Combine((Resolve-QuietWorkspacePath -WorkspaceRoot $workspaceRoot -RelativePath $moduleName),($moduleName+'.psd1')))
            foreach($requirement in @($manifest['RequiredModules'])){
                if($requirement -is [hashtable]){[void]$requiredByCompanion.Add([string]$requirement['ModuleName'])}
                elseif($requirement){[void]$requiredByCompanion.Add([string]$requirement)}
            }
        }
    }
    foreach($moduleName in $moduleNames){
        $moduleDirectory = (Resolve-QuietWorkspacePath -WorkspaceRoot $workspaceRoot -RelativePath $moduleName)
        $expectedPath = [IO.Path]::GetFullPath(([IO.Path]::Combine($moduleDirectory,($moduleName + '.psm1'))))
        $existing=@(Get-Module -Name $moduleName -All)
        foreach ($loaded in $existing) {
            if ($loaded.Path -ne $expectedPath) {
                throw "QuietLocalModuleConflict: start a fresh PowerShell session; loaded $($loaded.Path), expected $expectedPath"
            }
        }
        # Companion RequiredModules resolve exported commands from the process-global scope: Core, and a
        # companion that another selected one requires. Core-only use preserves the original local-scope behavior.
        $scope=if($requiredByCompanion.Contains($moduleName)){'Global'}else{'Local'}
        $imported=@(Import-Module ([IO.Path]::Combine($moduleDirectory,($moduleName + '.psd1'))) -Scope $scope -Force:$ForceReload -PassThru -DisableNameChecking -ErrorAction Stop)
        $localModule=@($imported|Where-Object Name -CEQ $moduleName)
        if ($localModule.Count -ne 1 -or $localModule[0].Path -ne $expectedPath) { throw ('QuietLocalModulePathMismatch: '+$moduleName) }
        if(!$existing.Count -and !$reloaded.Contains($moduleName)){$introduced.Add($moduleName)}
        $bootstrapModules.Add($localModule[0])
    }
    # The build in use travels in the context: a caller-owned object receives it only when it declares Bootstrap.
    $bootstrapProperty=$Runtime.PSObject.Properties['Bootstrap']
    if($bootstrapProperty -and $bootstrapProperty.IsSettable){
        $consoleAssembly=[IO.Path]::Combine($bootstrapModules[0].ModuleBase,'lib','engine','Spectre.Console.dll')
        $Runtime.Bootstrap=[pscustomobject]@{
            WorkspaceRoot=[IO.Path]::GetFullPath($workspaceRoot)
            Script=$PSCommandPath
            Companion=@($Companion)
            Modules=@($bootstrapModules | ForEach-Object {
                [pscustomobject]@{Name=$_.Name;Version=$_.Version;Path=$_.Path;ManifestPath=[IO.Path]::Combine($_.ModuleBase,($_.Name+'.psd1'))}
            })
            Quiet=$bootstrapModules[0].ExportedFunctions['Invoke-Quietly']
            ConsoleAssembly=$(if(Test-Path -LiteralPath $consoleAssembly -PathType Leaf){$consoleAssembly}else{$null})
            Source='Checkout'
        }
    }
    & $Code $Runtime
}finally{
    if($Companion.Count){
        for($index=$introduced.Count-1;$index -ge 0;$index--){
            Remove-Module -Name $introduced[$index] -Force -ErrorAction SilentlyContinue
        }
    }
}
