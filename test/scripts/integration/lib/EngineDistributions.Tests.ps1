#requires -Version 7.7
#ScriptsImpact: RequiresBuild
# The six embedded engine publications of the built checkout: one per release RID, each with a matching build receipt,
# managed and native architectures that match the catalogue, and the runtime pinned by the engine project.
# RuntimeTargets.Tests.ps1 covers the architecture rules on synthetic images.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'Common'
    $script:root=Get-QuietTestWorkspaceRoot
    $script:targets=@(Get-QuietRuntimeTargets $script:root)
    [xml]$project=[IO.File]::ReadAllText([IO.Path]::Combine($script:root,'src','Core','src','Quietly','engine','QuietCli.Engine.csproj'))
    $script:frameworks=@($project.SelectNodes('//TargetFramework|//TargetFrameworks')|ForEach-Object {$_.InnerText})
    # One target framework, so one unconditional pin.
    $script:runtimePins=@($project.SelectNodes('//RuntimeFrameworkVersion')|Where-Object {!$_.GetAttribute('Condition')}|ForEach-Object {$_.InnerText})
}

Describe 'Embedded engine distributions' {
    It 'declares exactly the six release targets' {
        @($script:targets.Rid|Sort-Object)|Should -Be @('linux-arm64','linux-musl-arm64','linux-musl-x64','linux-x64','win-arm64','win-x64')
    }

    It 'builds the engine for net11.0 only' {
        $script:frameworks|Should -Be @('net11.0')
    }

    It 'publishes <Rid> with a matching receipt, architecture and runtime pin' -ForEach @(
        @{Rid='win-x64'},@{Rid='win-arm64'},@{Rid='linux-x64'},@{Rid='linux-arm64'},@{Rid='linux-musl-x64'},@{Rid='linux-musl-arm64'}
    ) {
        $target=$script:targets|Where-Object Rid -CEQ $Rid
        $output='src/Core/src/Quietly/lib/engine/'+$Rid
        $manifest=Test-QuietBuildManifest $script:root $output
        $manifest.RuntimeIdentifier|Should -BeExactly $Rid
        $manifest.PlatformTarget|Should -BeExactly $target.PlatformTarget
        {Assert-QuietRuntimePublication ([IO.Path]::Combine($script:root,$output)) $target}|Should -Not -Throw
        $script:runtimePins|Should -HaveCount 1
        $configuration=Get-Content -LiteralPath ([IO.Path]::Combine($script:root,$output,'QuietCli.Engine.runtimeconfig.json')) -Raw -Encoding utf8|ConvertFrom-Json
        $configuration.runtimeOptions.framework.version|Should -BeExactly $script:runtimePins[0]
    }
}
