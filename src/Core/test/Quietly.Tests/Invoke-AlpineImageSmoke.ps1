#requires -Version 7.7
<#
.SYNOPSIS
Builds the declared Alpine image and verifies stable PowerShell, native assets and the pinned SDK with a visible monitor.
.DESCRIPTION
Builds locally without registry publication. Network access is required by the build. The image and
build caches are retained; runtime probes remove only their own containers. A remaining module RID
selection finding is recorded separately from image-bootstrap success.
.PARAMETER WorkspaceRoot
Selected QuietCli monorepo.
.PARAMETER RuntimeIdentifier
Alpine architecture to build on the matching native Podman backend.
.PARAMETER RunDirectory
New external evidence directory, generated when omitted.
.PARAMETER Worker
Internal background entry point. Use the normal launcher for local visible monitoring.
#>
[CmdletBinding()]
param([string]$WorkspaceRoot=([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'../../../..'))),
    [ValidateSet('linux-musl-x64','linux-musl-arm64')][string]$RuntimeIdentifier='linux-musl-x64',[string]$RunDirectory,[switch]$Worker)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
if(!$Worker){
    if(!$IsWindows){throw 'Launch the visible Alpine smoke monitor from Windows.'}
    if(!$RunDirectory){$RunDirectory=[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'alpine-image'),[guid]::NewGuid().ToString('N'))}
    if(Test-Path -LiteralPath $RunDirectory){throw 'AlpineSmokeRunExists'}
    [void][IO.Directory]::CreateDirectory($RunDirectory)
    $runner=[IO.Path]::Combine($PSHOME,'pwsh.exe')
    $process=Start-Process $runner -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile','-File',(ConvertTo-CiArgument $PSCommandPath),'-WorkspaceRoot',(ConvertTo-CiArgument $WorkspaceRoot),'-RuntimeIdentifier',$RuntimeIdentifier,'-RunDirectory',(ConvertTo-CiArgument $RunDirectory),'-Worker') -RedirectStandardOutput ([IO.Path]::Combine($RunDirectory,'worker.stdout.log')) -RedirectStandardError ([IO.Path]::Combine($RunDirectory,'worker.stderr.log'))
    $monitorPath=[IO.Path]::Combine($WorkspaceRoot,'scripts/Watch-Tests.ps1')
    $monitor=Start-Process $runner -WindowStyle Normal -PassThru -ArgumentList @('-NoProfile','-File',(ConvertTo-CiArgument $monitorPath),'-RunDirectory',(ConvertTo-CiArgument $RunDirectory)) -RedirectStandardError ([IO.Path]::Combine($RunDirectory,'monitor.stderr.log'))
    'Monitor: pwsh -NoProfile -File '+(ConvertTo-CiArgument $monitorPath)+' -RunDirectory '+(ConvertTo-CiArgument $RunDirectory)
    $summary=Wait-WorkspaceWorker -Worker $process -Monitor $monitor -Runner $runner -RunDirectory $RunDirectory -WorkspaceRoot $WorkspaceRoot -TimeoutSeconds 2400
    [pscustomobject]@{State=$summary.State.State;Passed=$summary.State.Passed;Failed=$summary.State.Failed;Image=$summary.Image.Image;RemainingDecision=$summary.Diagnosis.Decision;RunDirectory=$RunDirectory}
    if($summary.State.State -ne 'Success'){throw "Alpine image smoke failed: $RunDirectory"};return
}
$state=@{Project='Quietly';Task='Alpine image build and runtime smoke';Workspace=$WorkspaceRoot;ProjectDirectory=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly');Platform=$RuntimeIdentifier;State='Running';StartedUtc=[DateTimeOffset]::UtcNow.ToString('o');FinishedUtc=$null;ProcessId=$PID;Passed=0;Failed=0;Case='Native backend preflight';Error=$null;Cleanup='NotCreated'}
$status=[IO.Path]::Combine($RunDirectory,'status.json');Write-WorkspaceJson $status $state
$receipt=$null;$diagnosis=$null;$sdk=$null;$backend=$null;$sdkName='quietcli-sdk-'+[guid]::NewGuid().ToString('N').Substring(0,12);$sdkAttempted=$false
$checks=[Collections.Generic.List[object]]::new()
function Invoke-AlpineSmokeNative {
    <# .SYNOPSIS
    Runs one explicit Podman control with bounded selected stdout and diagnostics.
    .PARAMETER Arguments
    Exact argument vector.
    #>
    param([string[]]$Arguments)
    $data=@{Stdout=[Collections.Generic.List[string]]::new();Stderr=[Collections.Generic.List[string]]::new()}
    $result=Invoke-CiProcess -FilePath podman -ArgumentList $Arguments -TimeoutSeconds 60 -State $data -OnOutput {param($event,$value)$list=if($event.Stream -eq 'stdout'){,$value.Stdout}else{,$value.Stderr};if($list.Count -lt 20){$list.Add($event.Text)}}
    [pscustomobject]@{Outcome=$result.Outcome;ExitCode=$result.ExitCode;Stdout=$data.Stdout.ToArray();Stderr=$data.Stderr.ToArray()}
}
function Assert-AlpineSmoke {
    <# .SYNOPSIS
    Saves an independently observable image requirement before stopping on a failure.
    .PARAMETER Name
    Requirement being checked.
    .PARAMETER Condition
    Observed condition.
    #>
    param([string]$Name,[bool]$Condition)
    $checks.Add(@{Name=$Name;Passed=$Condition})
    if($Condition){$state.Passed++}else{$state.Failed++}
    Write-WorkspaceJson $status $state
    if(!$Condition){throw ('AlpineSmokeInvariantFailed: '+$Name)}
}
try{
    $backend=Invoke-AlpineSmokeNative @('info','--format','{{.Host.OS}} {{.Host.Arch}}')
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'backend.json')) $backend
    $architecture=if($RuntimeIdentifier.EndsWith('arm64')){'arm64'}else{'amd64'}
    Assert-AlpineSmoke 'The Podman backend is native Linux for the selected architecture' ($backend.Outcome -eq 'Success' -and ($backend.Stdout -join '').Trim() -ceq "linux $architecture")
    $state.Case='Build the declared image; detailed output is retained in worker.stdout.log and podman.log';Write-WorkspaceJson $status $state
    $receipt=& ([IO.Path]::Combine($WorkspaceRoot,'scripts/New-CiImage.ps1')) -RuntimeIdentifier $RuntimeIdentifier -WorkspaceRoot $WorkspaceRoot
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'image.json')) $receipt
    Assert-AlpineSmoke 'The builder returned a local image without publication' ($receipt.Image -cmatch '^(sha256:)?[a-f0-9]{64}$' -and !$receipt.Published)
    $state.Case='Run unchanged-default and explicit-root runtime controls';Write-WorkspaceJson $status $state
    $locked=Get-Content -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'build/ci-images.lock.json')) -Raw -Encoding utf8|ConvertFrom-Json
    $hosts=Get-Content -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'build/powershell-hosts.lock.json')) -Raw -Encoding utf8|ConvertFrom-Json
    # The CLR major of the locked stable PowerShell, which the image ships self-contained.
    $runtimeMajor=@($hosts.Hosts|Where-Object Channel -CEQ 'stable'|ForEach-Object {$_.RuntimeMajor}|Sort-Object -Unique)
    Assert-AlpineSmoke 'The host lock names one CLR major for stable PowerShell' ($runtimeMajor.Count -eq 1)
    $runtime=& ([IO.Path]::Combine($WorkspaceRoot,'scripts/Invoke-ContainerRuntimeDiagnosis.ps1')) -Image $receipt.Image -ExpectedRuntimeIdentifier $RuntimeIdentifier -ExpectedRuntimeMajor $runtimeMajor[0] -WorkspaceRoot $WorkspaceRoot -RunDirectory ([IO.Path]::Combine($RunDirectory,'runtime')) | Select-Object -Last 1
    $report=Get-Content -LiteralPath ([IO.Path]::Combine($runtime.RunDirectory,'summary.json')) -Raw -Encoding utf8|ConvertFrom-Json
    $diagnosis=$report.Diagnosis
    $default=@($report.Observations|Where-Object Name -eq Default)
    Assert-AlpineSmoke 'PowerShell starts with the unchanged image defaults' ($default.Count -eq 1 -and $default[0].Outcome -eq 'Success')
    $probe=$default[0].Probe
    $state.Platform=$probe.RuntimeIdentifier
    $target=@($locked.Platforms|Where-Object Rid -CEQ $RuntimeIdentifier)
    Assert-AlpineSmoke 'The installed PowerShell version matches the image lock' ($target.Count -eq 1 -and $probe.PowerShellVersion -ceq $target[0].PowerShell)
    Assert-AlpineSmoke 'Stable PowerShell runs on its own self-contained CLR' ($probe.FrameworkMajor -eq $runtimeMajor[0] -and $probe.RuntimeDirectory.StartsWith('/opt/powershell/'))
    Assert-AlpineSmoke 'The actual portable musl RID matches the selected native target' ($probe.RuntimeIdentifier -ceq $RuntimeIdentifier)
    Assert-AlpineSmoke 'The expected musl SQLite asset actually loads' ($probe.Libc -ceq 'Musl' -and $probe.ExpectedNative.Outcome -ceq 'Success' -and $probe.ExpectedNative.HashMatches)
    Assert-AlpineSmoke 'No runtime-root bootstrap correction is needed' (!$diagnosis.BootstrapConfigurationProblem)
    Assert-AlpineSmoke 'Runtime diagnostic container removal was confirmed' ($report.State.Cleanup -ceq 'RemovedOwnedContainer')
    $state.Case='Check the pinned SDK with the same image defaults';$state.ContainerId=$sdkName;Write-WorkspaceJson $status $state
    $sdkAttempted=$true
    $sdk=Invoke-AlpineSmokeNative @('run','--rm','--network=none','--name',$sdkName,'--label',('org.frenchexdev.quietcli2.owner='+$sdkName),'--entrypoint','dotnet',$receipt.Image,'--version')
    $expectedSdk=(Get-Content -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'global.json')) -Raw -Encoding utf8|ConvertFrom-Json).sdk.version
    Assert-AlpineSmoke 'The .NET CLI still starts the pinned SDK under the same defaults' ($sdk.Outcome -eq 'Success' -and ($sdk.Stdout -join '').Trim() -ceq $expectedSdk)
    $state.Case='Verify offline Gallery compression and hidden-file inspection';Write-WorkspaceJson $status $state
    $packageProbe=@'
$ErrorActionPreference='Stop'
$root='/tmp/QuietSmoke'
$null=New-Item -ItemType Directory -Path $root
New-ModuleManifest -Path "$root/QuietSmoke.psd1" -ModuleVersion '1.0.0' -Author 'QuietCli tests' -Description 'Offline packaging fixture'
[IO.File]::WriteAllText("$root/.gitattributes", "*.bin binary`n", [Text.UTF8Encoding]::new($false))
if((Get-Item -LiteralPath "$root/.gitattributes" -Force).Length -le 0){throw 'HiddenFileUnreadable'}
Compress-PSResource -Path $root -DestinationPath /tmp -ErrorAction Stop
if(!(Test-Path /tmp/QuietSmoke.1.0.0.nupkg)){throw 'OfflinePackageMissing'}
'OfflinePackageAndHiddenFileOK'
'@
    $package=Invoke-AlpineSmokeNative @('run','--rm','--network=none','--name',$sdkName,'--entrypoint','pwsh',$receipt.Image,'-NoProfile','-Command',$packageProbe)
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'packaging.json')) $package
    Assert-AlpineSmoke 'PSResourceGet creates a real nupkg without network and dotfiles remain readable' ($package.Outcome -eq 'Success' -and ($package.Stdout -contains 'OfflinePackageAndHiddenFileOK'))
    $state.State='Success'
}catch{$state.State='Failed';$state.Error=$_.ToString();if(!$state.Failed){$state.Failed++}}
finally{
    if($sdkAttempted){
        try{
            $exists=Invoke-AlpineSmokeNative @('container','exists',$sdkName)
            if($exists.ExitCode -eq 0){$null=Invoke-AlpineSmokeNative @('rm','--force',$sdkName);$exists=Invoke-AlpineSmokeNative @('container','exists',$sdkName)}
            $state.Cleanup=if($exists.ExitCode -eq 1){'OwnedProbeAbsent'}else{'Unconfirmed'}
            if($state.Cleanup -eq 'Unconfirmed'){$state.State='Failed';$state.Failed++;$state.Error+='; SDK probe cleanup unconfirmed'}
        }catch{$state.State='Failed';$state.Cleanup='Unconfirmed';$state.Error+='; '+$_.Exception.Message}
    }
    $state.FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o')
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'summary.json')) @{State=$state;Checks=$checks.ToArray();Image=$receipt;Diagnosis=$diagnosis;Sdk=$sdk;Backend=$backend;Qualification='ImageBootstrapSmokeOnly'}
    Write-WorkspaceJson $status $state
}
if($state.State -ne 'Success'){throw "Alpine image smoke failed: $RunDirectory"}
