#requires -Version 7.7
<#
.SYNOPSIS
Starts the configured Podman machine when needed and runs Vagrant against the shared fixture.
.DESCRIPTION
Requires podman, vagrant and a Docker-compatible CLI to be installed already. It does not install
tools or change machine-wide configuration. Use -WhatIf to preview without starting Podman or Vagrant.
.EXAMPLE
./src/Vagrant/test/Quietly.Vagrant.Tests/fixture/Invoke-Vagrant.ps1 -WhatIf
Previews the fixture run without starting the Podman machine or creating containers.
.PARAMETER Machine
Podman machine to use; empty takes 'machine' from .container.yaml, overridden by .container.local.yaml, else
podman-machine-default.
#>
[CmdletBinding(SupportsShouldProcess)]
param([AllowEmptyString()][string]$Machine='')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$workspaceRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..'))
$fixture = [IO.Path]::Combine(
    $workspaceRoot,
    'src',
    'Vagrant',
    'test',
    'Quietly.Vagrant.Tests',
    'fixture'
)

Import-Module ([IO.Path]::Combine($workspaceRoot, 'scripts', 'lib', 'Podman.psm1')) -DisableNameChecking -ErrorAction Stop
$machineName = Resolve-QuietPodmanMachineName -Name $Machine -WorkspaceRoot $workspaceRoot

if (!$PSCmdlet.ShouldProcess($fixture, "Start Podman machine $machineName if needed and run Vagrant up")) {
    return
}

Import-Module ([IO.Path]::Combine($workspaceRoot, 'src', 'Core', 'src', 'Quietly', 'Quietly.psd1')) -ErrorAction Stop
Import-Module ([IO.Path]::Combine($workspaceRoot, 'src', 'Vagrant', 'src', 'Quietly.Vagrant', 'Quietly.Vagrant.psd1')) -ErrorAction Stop

foreach ($command in 'podman', 'vagrant') {
    if (-not (Get-Command $command -CommandType Application -ErrorAction SilentlyContinue)) {
        throw "RequiredCommandNotFound: $command"
    }
}

function Get-PodmanMachineState {
    <#
    .SYNOPSIS
    Reads the requested Podman machine's running state.
    .PARAMETER Name
    Existing Podman machine to inspect.
    .OUTPUTS
    The matching object from `podman machine list --format json`.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $output = [Text.StringBuilder]::new()
    $result = quiet -AsObject -FilePath podman -ArgumentList @('machine', 'list', '--format', 'json') `
        -Data $output `
        -OnOutput { param($outputEvent, $runtime) if ($outputEvent.Stream -eq 'stdout') { [void]$runtime.Data.AppendLine($outputEvent.Text) } } `
        -OnComplete { param($runtime) $runtime.Data.ToString() } -TimeoutSeconds 30
    if ($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis -or $result.Error.Count) {
        $details = @($result.Error | ForEach-Object {$_.Message}) -join '; '
        throw "PodmanMachineListFailed: $($result.Outcome); $details"
    }

    $machines = @(ConvertFrom-Json -InputObject $result.Data)
    $matchingMachines = @($machines | Where-Object Name -CEQ $Name)
    if ($matchingMachines.Count -ne 1) {
        throw "PodmanMachineNotFoundOrAmbiguous: $Name"
    }

    return $matchingMachines[0]
}

$podmanMachine = Get-PodmanMachineState -Name $machineName
if ($podmanMachine.Running) {
    Write-Host "Podman machine $machineName is already running."
} elseif ($podmanMachine.Starting) {
    $deadline = [DateTimeOffset]::UtcNow.AddMinutes(2)
    while ($podmanMachine.Starting -and -not $podmanMachine.Running -and [DateTimeOffset]::UtcNow -lt $deadline) {
        Start-Sleep -Seconds 2
        $podmanMachine = Get-PodmanMachineState -Name $machineName
    }
    if (-not $podmanMachine.Running) {
        throw "PodmanMachineStartTimeout: $machineName did not reach the running state."
    }
} else {
    $podmanResult = quiet -AsObject -FilePath podman -ArgumentList @('machine', 'start', $machineName) `
        -OnOutput { param($outputEvent, $runtime) if ($outputEvent.Text) { Write-Host $outputEvent.Text } } `
        -OnComplete { param($runtime) $null } -TimeoutSeconds 120
    if ($podmanResult.Outcome -ne 'Success' -or !$podmanResult.Completeness.Source -or !$podmanResult.Completeness.Analysis -or $podmanResult.Error.Count) {
        $details = @($podmanResult.Error | ForEach-Object {$_.Message}) -join '; '
        $podmanMachine = Get-PodmanMachineState -Name $machineName
        if ($podmanMachine.Running) {
            Write-Host "Podman machine $machineName became ready while the start command was running."
        } else {
            throw "PodmanMachineStartFailed: $($podmanResult.Outcome); $details"
        }
    }
}

$connectionOutput = [Text.StringBuilder]::new()
$connectionResult = quiet -AsObject -FilePath podman `
    -ArgumentList @('machine', 'inspect', $machineName, '--format', '{{.ConnectionInfo.PodmanPipe.Path}}') `
    -Data $connectionOutput `
    -OnOutput { param($outputEvent, $runtime) if ($outputEvent.Stream -eq 'stdout') { [void]$runtime.Data.AppendLine($outputEvent.Text) } } `
    -OnComplete { param($runtime) $runtime.Data.ToString().Trim() } -TimeoutSeconds 30
if ($connectionResult.Outcome -ne 'Success' -or !$connectionResult.Completeness.Source -or !$connectionResult.Completeness.Analysis -or $connectionResult.Error.Count) {
    $details = @($connectionResult.Error | ForEach-Object {$_.Message}) -join '; '
    throw "PodmanMachineInspectFailed: $($connectionResult.Outcome); $details"
}

$pipePath = [string]$connectionResult.Data
if ([string]::IsNullOrWhiteSpace($pipePath)) {
    throw "PodmanMachinePipeUnavailable: Podman returned an empty Docker-compatible pipe path for $machineName."
}
$env:DOCKER_HOST = 'npipe://' + $pipePath.Replace('\', '/')
$env:VAGRANT_DEFAULT_PROVIDER = 'docker'
$engineDeadline = [DateTimeOffset]::UtcNow.AddSeconds(20)
do {
    $engineResult = quiet -AsObject -FilePath docker -ArgumentList @('info', '--format', '{{.ServerVersion}}') `
        -OnOutput { param($outputEvent, $runtime) if ($outputEvent.Text) { Write-Host $outputEvent.Text } } `
        -OnComplete { param($runtime) $null } -TimeoutSeconds 10
    if ($engineResult.Outcome -eq 'Success' -and $engineResult.Completeness.Source -and $engineResult.Completeness.Analysis -and !$engineResult.Error.Count) {
        break
    }
    if ([DateTimeOffset]::UtcNow -lt $engineDeadline) {
        Start-Sleep -Seconds 2
    }
} while ([DateTimeOffset]::UtcNow -lt $engineDeadline)
if ($engineResult.Outcome -ne 'Success' -or !$engineResult.Completeness.Source -or !$engineResult.Completeness.Analysis -or $engineResult.Error.Count) {
    $details = @($engineResult.Error | ForEach-Object {$_.Message}) -join '; '
    throw "DockerApiUnavailable: $($engineResult.Outcome); DOCKER_HOST=$env:DOCKER_HOST; $details. Podman reports $machineName as running, but its API pipe is unavailable. Restart it with 'podman machine stop $machineName' followed by 'podman machine start $machineName', then retry."
}

$env:QUIETLY_VAGRANT_PREFIX = 'quietly-sandbox-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
Push-Location -LiteralPath $fixture

$result = quiet -AsObject -UI vagrant up --provider=docker
if ($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis -or $result.Error.Count) {
    $details = @($result.Error | ForEach-Object {$_.Message}) -join '; '
    throw "VagrantRunIncomplete: $($result.Outcome); $details"
}

Pop-Location
