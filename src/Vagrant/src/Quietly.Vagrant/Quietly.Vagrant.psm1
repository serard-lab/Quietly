#requires -Version 7.7
Set-StrictMode -Version Latest
# A named line ending (LF, CRLF) needs the Core that ships Quietly.TextFraming: an older one would split on the two letters.
if (-not [Quietly.Cmdlets.QuietRuntime].GetMethod('InvokeCompanionCommand') -or -not ('Quietly.TextFraming' -as [type])) {
    throw 'QuietCompanionCommandContractRequired: update Quietly before importing the Vagrant companion.'
}
$script:VagrantRoot = $PSScriptRoot
$script:VagrantModuleManifest = Import-PowerShellDataFile ([IO.Path]::Combine($PSScriptRoot,'Quietly.Vagrant.psd1'))
$script:VagrantModuleVersion = [string]$script:VagrantModuleManifest.ModuleVersion
if ($script:VagrantModuleManifest.PrivateData.PSData.ContainsKey('Prerelease') -and $script:VagrantModuleManifest.PrivateData.PSData.Prerelease) {
    $script:VagrantModuleVersion += '-' + $script:VagrantModuleManifest.PrivateData.PSData.Prerelease
}
. ([IO.Path]::Combine($PSScriptRoot,'src/Commands.ps1'))

# Shared by both handlers below (same binary, same supported version range) -- kept in one place rather than
# literally duplicated across the two Register-QuietHandler calls (DRY).
$script:VagrantProbeFactory = {
    param($runtime)
    $options = @{
        Role = 'Probe'
        WorkingDirectory = $runtime.Request.WorkingDirectory
        Environment = $runtime.Request.Environment
        TimeoutSeconds = $runtime.Request.TimeoutSeconds
        Data = [Text.StringBuilder]::new()
        OnOutput = { param($e, $r) if ($e.Stream -eq 'stdout') { if ($r.Data.Length + $e.Text.Length -gt 1024) { throw 'VersionProbeTooLarge' }; [void]$r.Data.Append($e.Text) } }
        OnComplete = { param($r) if ($r.Data.ToString().Trim() -cnotmatch '\AVagrant (\d+\.\d+\.\d+)\z') { throw 'UnexpectedVagrantVersion' }; $Matches[1] }
    }
    @{ Arguments = @('--version'); Options = $options }
}
$script:VagrantTestVersion = {
    param($version)
    if ($version -notmatch '^\d+\.\d+\.\d+$') { return $false }
    $numeric = $null
    if (![version]::TryParse($version, [ref]$numeric)) { return $false }
    $numeric -ge [version]'2.3.0' -and $numeric -lt [version]'2.5.0'
}

Register-QuietHandler -Id 'Quietly.Vagrant.Up' -Definition @{
    Binary = 'vagrant'; ModuleVersion = $script:VagrantModuleVersion; VersionRange = 'stable >=2.3.0 <2.5.0'; Qualification = 'Partial'
    Summary = 'Observed Vagrant up (--machine-readable).'
    SupportedForms = @('up'); Documentation = @('https://developer.hashicorp.com/vagrant/docs/cli/up', 'https://developer.hashicorp.com/vagrant/docs/cli/machine-readable')
    ProbeFactory = $script:VagrantProbeFactory
    TestVersion = $script:VagrantTestVersion
    Match = { param($request, $version) $request.ArgumentList.Count -gt 0 -and $request.ArgumentList[0] -ceq 'up' }
    CallbackFactory = { param($runtime) New-QuietVagrantMachineReadablePlan $runtime 'up' }
}
Register-QuietHandler -Id 'Quietly.Vagrant.Provision' -Definition @{
    Binary = 'vagrant'; ModuleVersion = $script:VagrantModuleVersion; VersionRange = 'stable >=2.3.0 <2.5.0'; Qualification = 'Partial'
    Summary = 'Observed Vagrant provision (--machine-readable).'
    SupportedForms = @('provision'); Documentation = @('https://developer.hashicorp.com/vagrant/docs/cli/provision', 'https://developer.hashicorp.com/vagrant/docs/cli/machine-readable')
    ProbeFactory = $script:VagrantProbeFactory
    TestVersion = $script:VagrantTestVersion
    Match = { param($request, $version) $request.ArgumentList.Count -gt 0 -and $request.ArgumentList[0] -ceq 'provision' }
    CallbackFactory = { param($runtime) New-QuietVagrantMachineReadablePlan $runtime 'provision' }
}
$ExecutionContext.SessionState.Module.OnRemove = {
    Unregister-QuietHandler -Id 'Quietly.Vagrant.Up'
    Unregister-QuietHandler -Id 'Quietly.Vagrant.Provision'
}
