#requires -Version 7.7
Set-StrictMode -Version Latest
# The script blocks of the entry points that PowerShell calls itself, called by PowerShell: each one imports its library
# and calls one function, whose decisions the unit tests cover. One child pwsh asks every question, since a completer
# imports its library into the process that completes. New-WslTemplate.ps1 -Distribution is left out: it would list the
# WSL distributions of the host. No question reaches a real Podman: each one names a double.
BeforeDiscovery {
    $podman='New-PodmanMachine.ps1','Restart-PodmanMachine.ps1','Set-PodmanMachine.ps1','Start-PodmanMachine.ps1','Stop-PodmanMachine.ps1','Switch-Podman.ps1'
    $launchers=@(
        @{Script='Invoke-ContainerCi.ps1';HostScope=$false}
        @{Script='Invoke-ContainerWorker.ps1';HostScope=$false}
        @{Script='Invoke-GitHubCi.ps1';HostScope=$true}
        @{Script='Invoke-TestWorker.ps1';HostScope=$true}
        @{Script='Invoke-WorkspaceCi.ps1';HostScope=$true}
    )
}

BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $scripts=Get-QuietTestScriptsRoot
    $listing='[{"Name":"podman-dev"},{"Name":"other"},{"Name":"Podman-machine-default"}]'
    if($IsWindows){
        $double=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'podman-double.cmd')) "@echo $listing`r`n"
    }else{
        $double=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'podman-double')) "#!/bin/sh`necho '$listing'`n"
        [IO.File]::SetUnixFileMode($double,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    }
    # A workspace whose only companion, Box, no launcher of the checkout knows.
    $workspace=[IO.Path]::Combine($TestDrive,'workspace')
    foreach($group in 'Core','Box'){
        $name=if($group -ceq 'Core'){'Quietly'}else{'Quietly.'+$group}
        $null=New-QuietTestFile ([IO.Path]::Combine($workspace,'src',$group,'src',$name,$name+'.psd1')) "@{RootModule='$name.psm1';ModuleVersion='1.0.0';GUID='$([guid]::NewGuid())';PrivateData=@{Quietly=@{TestsModule='$name.Tests'}}}"
        $null=New-QuietTestFile ([IO.Path]::Combine($workspace,'src',$group,'test',$name+'.Tests',$name+'.Tests.psd1')) "@{RootModule='$name.Tests.psm1';ModuleVersion='1.0.0';GUID='$([guid]::NewGuid())';RequiredModules=@('$name');FunctionsToExport=@('Invoke-Quiet$($group)Tests');PrivateData=@{Quietly=@{}}}"
    }
    $lines=@{'Invoke-Quiet.ps1'="& '$scripts/Invoke-Quiet.ps1' -Companion "}
    foreach($script in 'New-PodmanMachine.ps1','Restart-PodmanMachine.ps1','Set-PodmanMachine.ps1','Start-PodmanMachine.ps1','Stop-PodmanMachine.ps1','Switch-Podman.ps1'){
        $lines[$script]="& '$scripts/$script' -Podman '$double' -Name podman-"
    }
    foreach($script in 'Invoke-ContainerCi.ps1','Invoke-ContainerWorker.ps1','Invoke-GitHubCi.ps1','Invoke-TestWorker.ps1','Invoke-WorkspaceCi.ps1'){
        $lines[$script]="& '$scripts/$script' -Suite "
        $lines[$script+' named']="& '$scripts/$script' -WorkspaceRoot '$workspace' -Suite "
    }
    $driver=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'ask.ps1')) @'
param([string]$LinesPath,[string]$ExportScript,[string]$OutputPath)
$ErrorActionPreference='Stop'
$lines=ConvertFrom-Json ([IO.File]::ReadAllText($LinesPath)) -AsHashtable
$answers=@{}
foreach($name in $lines.Keys){$answers[$name]=[string[]]@((TabExpansion2 -inputScript $lines[$name] -cursorColumn $lines[$name].Length).CompletionMatches|ForEach-Object {$_.CompletionText})}
foreach($switch in 'CacheKey','ReuseArchive'){
    $bound=@{Suite='Core';RuntimeIdentifier='linux-x64';$switch=$false}
    if($switch -ceq 'ReuseArchive'){$bound+=@{OutputDirectory='x';Revision='a'*40;RunId='1'}}
    $answers[$switch]=[string[]]@(try{& $ExportScript @bound;'accepted'}catch{$_.FullyQualifiedErrorId})
}
[IO.File]::WriteAllText($OutputPath,(ConvertTo-Json $answers -Depth 4))
'@
    $answersPath=[IO.Path]::Combine($TestDrive,'answers.json')
    $questions=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'lines.json')) (ConvertTo-Json $lines)
    $child=Invoke-QuietTestScript -ScriptPath $driver -ArgumentList @('-LinesPath',$questions,'-ExportScript',[IO.Path]::Combine($scripts,'Export-CiImageBundle.ps1'),'-OutputPath',$answersPath) -TimeoutSeconds 180
    if($child.ExitCode -ne 0){throw ('HostCalledBlocksDriverFailed: '+$child.Output+$child.Error)}
    $script:answers=ConvertFrom-Json ([IO.File]::ReadAllText($answersPath)) -AsHashtable
}

Describe 'Script blocks of the entry points that PowerShell calls' {
    It 'completes -Name of <_> with the machines of -Podman' -ForEach $podman {
        $answers[$_]|Should -Be @('podman-dev','Podman-machine-default')
    }

    It 'completes -Companion of Invoke-Quiet.ps1 with the companions of the checkout' {
        $answers['Invoke-Quiet.ps1']|Should -Contain 'Git'
        $answers['Invoke-Quiet.ps1']|Should -Contain 'Vagrant'
        $answers['Invoke-Quiet.ps1']|Should -Not -Contain 'Core'
    }

    It 'offers -Suite of <Script> the suites of the checkout, or those of -WorkspaceRoot' -ForEach $launchers {
        $answers[$Script]|Should -Contain 'Git'
        $answers[$Script]|Should -Not -Contain 'Box'
        $answers[$Script+' named']|Should -Contain 'Box'
        $answers[$Script+' named']|Should -Not -Contain 'Git'
        foreach($suites in $answers[$Script],$answers[$Script+' named']){
            $suites|Should -Contain 'All'
            ($suites -ccontains 'RealStatus')|Should -Be $HostScope
        }
    }

    It 'refuses Export-CiImageBundle.ps1 -<_>:$false, which selects a mode and turns it off' -ForEach 'CacheKey','ReuseArchive' {
        $answers[$_]|Should -BeExactly 'ParameterArgumentValidationError,Export-CiImageBundle.ps1'
    }
}
