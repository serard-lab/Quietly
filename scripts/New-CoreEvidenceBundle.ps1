#requires -Version 7.7
<#
.SYNOPSIS
Copies bounded report types into a CI evidence artifact with revision/run identity and SHA-256 checksums.
.PARAMETER ReportRoot
Owned test or container report tree. Staged workspaces, tool caches and Git internals are excluded.
.PARAMETER OutputDirectory
Separate artifact directory, outside ReportRoot.
.PARAMETER Revision
Exact workflow revision.
.PARAMETER RequireProfiling
Records missing successful profiling as an explicit evidence gap.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$ReportRoot,[string]$OutputDirectory,[string]$Revision,[switch]$RequireProfiling)
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: New-CoreEvidenceBundle')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
$source=[IO.Path]::GetFullPath($ReportRoot,$PWD.Path)
$destination=[IO.Path]::GetFullPath($OutputDirectory,$PWD.Path)
$relativeDestination=[IO.Path]::GetRelativePath($source,$destination)
if(![IO.Path]::IsPathRooted($relativeDestination) -and $relativeDestination -notmatch '^\.\.([\\/]|$)'){throw 'EvidenceDestinationMustBeOutsideReports'}
[void][IO.Directory]::CreateDirectory($destination)
$files=[Collections.Generic.List[object]]::new();$gaps=[Collections.Generic.List[string]]::new();$profileSuccess=0
$profileReports=[Collections.Generic.List[string]]::new()
$collectionFailures=0
if(Test-Path -LiteralPath $source){
    $pending=[Collections.Generic.Stack[string]]::new();$pending.Push($source)
    while($pending.Count){
        foreach($item in Get-ChildItem -LiteralPath $pending.Pop() -Force){
            if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){$gaps.Add('EvidenceSourceLinkRejected: '+[IO.Path]::GetRelativePath($source,$item.FullName));$collectionFailures++;continue}
            if($item.PSIsContainer){if($item.Name -notin @('workspace','.git','.profilers','bin','obj','lib')){$pending.Push($item.FullName)};continue}
            if($item.Extension -notin @('.json','.nettrace','.log','.txt','.xml','.csv')){continue}
            $relative=[IO.Path]::GetRelativePath($source,$item.FullName)
            $target=[IO.Path]::Combine($destination,$relative)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            try{
                $evidenceInputStream=[IO.FileStream]::new($item.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
                try{
                    $evidenceOutputStream=[IO.FileStream]::new($target,[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::None)
                    try{[void]$evidenceInputStream.CopyToAsync($evidenceOutputStream).GetAwaiter().GetResult()}finally{$evidenceOutputStream.Dispose()}
                }finally{$evidenceInputStream.Dispose()}
            }catch{$gaps.Add('EvidenceCopyFailed: '+$relative+'; '+$_.Exception.Message);$collectionFailures++;continue}
            $files.Add(@{Path=$relative.Replace('\','/');Bytes=(Get-Item -LiteralPath $target -Force).Length;SHA256=(Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash})
            if($relative.Replace('\','/') -match '^(?:[^/]+/)?(?:guest/)?profiling/summary\.json$'){
                $profileReports.Add($target)
            }
        }
    }
}else{$gaps.Add('No report directory was produced; inspect preceding failed CI steps.')}
foreach($path in $profileReports){
    try{$profileEvidence=Get-Content $path -Raw -Encoding utf8|ConvertFrom-Json}catch{$gaps.Add('Unreadable profiling evidence: '+[IO.Path]::GetRelativePath($destination,$path));$collectionFailures++;continue}
    if($profileEvidence.State -ne 'Success'){continue}
    $base=Split-Path $path -Parent
    $valid=$profileEvidence.ProfilerVersion -eq '4.3.0' -and $profileEvidence.ClrProfilerVersion -eq '10.0.750501'
    $linesPath=[IO.Path]::Combine($base,'powershell-lines.json')
    $speedscopes=@('powershell.speedscope.json')
    if(Test-Path $linesPath){
        # Per-workload traces replace the single legacy trace; every declared one must be present.
        try{$declared=@((Get-Content $linesPath -Raw -Encoding utf8|ConvertFrom-Json).PSObject.Properties['Workloads']?.Value|Where-Object {$null -ne $_}|ForEach-Object {[string]$_.Speedscope})}catch{$declared=@('')}
        if($declared.Count){$speedscopes=$declared}
    }else{$valid=$false}
    foreach($speedscope in $speedscopes){
        if(!$speedscope -or [IO.Path]::GetFileName($speedscope) -cne $speedscope -or !(Test-Path -LiteralPath ([IO.Path]::Combine($base,$speedscope)))){$valid=$false}
    }
    foreach($collector in $profileEvidence.Collectors){
        $trace=[IO.Path]::Combine($base,$collector.Trace)
        if(!(Test-Path $trace) -or !(Test-Path ([IO.Path]::Combine($base,$collector.Speedscope)))){$valid=$false;continue}
        if((Get-FileHash $trace -Algorithm SHA256).Hash -cne $collector.SHA256){$valid=$false}
    }
    $expected=if($profileEvidence.TargetIdentity.EngineMode -eq 'Process'){2}else{1}
    if($profileEvidence.Collectors.Count -ne $expected){$valid=$false}
    if($valid){$profileSuccess++}else{$gaps.Add('Incomplete or modified profiling artifacts: '+[IO.Path]::GetRelativePath($destination,$path))}
}
if($RequireProfiling -and !$profileSuccess){$gaps.Add('No successful mandatory PowerShell/CLR profiling report.')}
Write-WorkspaceJson ([IO.Path]::Combine($destination,'evidence-manifest.json')) @{
    SchemaVersion=1;Revision=$Revision;Repository=$env:GITHUB_REPOSITORY;RunId=$env:GITHUB_RUN_ID;RunAttempt=$env:GITHUB_RUN_ATTEMPT
    CreatedUtc=[DateTimeOffset]::UtcNow.ToString('o');RunnerOS=$env:RUNNER_OS;RunnerArchitecture=$env:RUNNER_ARCH
    SuccessfulProfilingReports=$profileSuccess;EvidenceGaps=$gaps.ToArray();Files=@($files|Sort-Object Path)
    Integrity='SHA-256 detects content changes; this manifest alone does not authenticate its author. GitHub artifact/run identity remains separate.'
}
[pscustomobject]@{Directory=$destination;Files=$files.Count;Gaps=$gaps.Count}
if($collectionFailures){throw 'EvidenceCollectionIncomplete'}
if($RequireProfiling -and $gaps.Count){throw 'MandatoryProfilingEvidenceMissing'}
