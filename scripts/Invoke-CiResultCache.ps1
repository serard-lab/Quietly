#requires -Version 7.7
<#
.SYNOPSIS
Finds, applies and records the green job results that a pull request run may reuse instead of running them again.
.DESCRIPTION
Key writes the cache key of one job context: prefix (every entry of that context) and key (this run and attempt). The
context is the flat ContextJson object plus the runner image (ImageOS, ImageVersion) and RUNNER_OS, RUNNER_ARCH, read
from the environment, so a new runner image never reuses a result of the previous one.
Use reads entry.json from CacheDirectory and splits the subjects into those an earlier green result covers and those
that must run: a result is reused only when the change from its tree to this tree selects nothing it depends on, by
the pull request selection rules (CiResultReuse.psm1). A run of every script test (Subject all) measures the
coverage, which a run of some files cannot: it reuses every file and the coverage, or nothing. So does a script
mutation batch, whose one report judges its modules together. It restores the evidence of a reused product,
core-independence or script-mutation result into EvidenceDirectory, writes a reuse receipt <Job>.json into
ReuseDirectory and writes reused, tests, run, run_count and reused_count to OutputPath.
Save records the subjects that ran green in this run, with the results it reused, into CacheDirectory, and writes saved
to OutputPath. A run with nothing fresh saves nothing. The coverage of a run of every script test is recorded only
when its report says that the run succeeded and met its coverage target.
.PARAMETER Action
Key, Use or Save.
.PARAMETER Kind
product, core-independence, script-tests or script-mutation.
.PARAMETER ContextJson
Flat JSON object naming the job context: the job and its inputs.
.PARAMETER MatrixJson
Optional flat JSON object of the matrix row, kept in the context with each name prefixed by matrix_.
.PARAMETER Job
Name of the job in receipts and summaries: letters, digits, dot, underscore and hyphen.
.PARAMETER Subject
JSON array of subjects (a suite, core-independence, script test files relative to test/scripts, or the script mutation
targets of a batch), or all for every script test file and their coverage.
.PARAMETER CacheDirectory
Directory the result cache restores and saves: entry.json, and evidence/ for every kind but script-tests.
.PARAMETER EvidenceDirectory
Use: where reused evidence is restored. Save: the evidence of this run, kept with its result.
.PARAMETER ReuseDirectory
Use writes the reuse receipt there; Save reads it to carry the reused results on.
.PARAMETER ReportPath
Save, script-tests: report.json of Invoke-ScriptsTests.ps1 or Invoke-ContainerScriptsTests.ps1.
.PARAMETER Revision
Commit this run tests.
.PARAMETER RunId
This workflow run.
.PARAMETER RunAttempt
This workflow attempt.
.PARAMETER OutputPath
GitHub output file.
.PARAMETER SummaryPath
Optional GitHub step summary receiving the reuse table.
.PARAMETER WorkspaceRoot
Checkout of this run.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('Key','Use','Save')][string]$Action,
    [Parameter(Mandatory)][ValidateSet('product','core-independence','script-tests','script-mutation')][string]$Kind,
    [Parameter(Mandatory)][string]$ContextJson,
    [string]$MatrixJson='{}',
    [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z')][string]$Job,
    [string]$Subject,
    [string]$CacheDirectory,
    [string]$EvidenceDirectory,
    [string]$ReuseDirectory,
    [string]$ReportPath,
    [ValidatePattern('(?-i)\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z')][string]$Revision,
    [ValidatePattern('\A[1-9][0-9]*\z')][string]$RunId,
    [ValidatePattern('\A[1-9][0-9]*\z')][string]$RunAttempt,
    [string]$OutputPath,
    [string]$SummaryPath,
    [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot)
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$required=@{Key=@('RunId','RunAttempt','OutputPath');Use=@('Job','Subject','CacheDirectory','ReuseDirectory','Revision','OutputPath');Save=@('Job','Subject','CacheDirectory','ReuseDirectory','Revision','RunId','RunAttempt','OutputPath')}[$Action]
if($Kind -cne 'script-tests' -and $Action -cne 'Key'){$required+='EvidenceDirectory'}
if($Kind -ceq 'script-tests' -and $Action -ceq 'Save'){$required+='ReportPath'}
foreach($name in $required){if([string]::IsNullOrWhiteSpace([string]$PSBoundParameters[$name])){throw ('CiResultParameterRequired: '+$name)}}
$target=@{Key=$OutputPath;Use=$ReuseDirectory;Save=$CacheDirectory}[$Action]
$operation=@{Key='Write the result cache key of this job context';Use='Reuse the green results that no change since then reaches';Save='Record the green results of this run for later runs'}[$Action]
if(!$PSCmdlet.ShouldProcess($target,$operation)){return}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/CiResultReuse.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ScriptsImpact.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop
$WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot,$PWD.ProviderPath)
$utf8=[Text.UTF8Encoding]::new($false)
$context=ConvertFrom-Json -InputObject $ContextJson -AsHashtable
$matrix=ConvertFrom-Json -InputObject $MatrixJson -AsHashtable
if($context -isnot [Collections.IDictionary] -or $matrix -isnot [Collections.IDictionary]){throw 'CiResultContextInvalid'}
foreach($name in @($matrix.Keys)){$context['matrix_'+$name]=$matrix[$name]}
foreach($pair in @(@('image_os','ImageOS'),@('image_version','ImageVersion'),@('runner_os','RUNNER_OS'),@('runner_arch','RUNNER_ARCH'))){$context[$pair[0]]=[string][Environment]::GetEnvironmentVariable($pair[1])}
$identity=Get-QuietCiResultContext -Kind $Kind -Context $context
if($Action -ceq 'Key'){
    [IO.File]::AppendAllText($OutputPath,"prefix=$($identity.Prefix)`nkey=$($identity.Prefix)$RunId-$RunAttempt`ndigest=$($identity.Digest)`n",$utf8)
    Write-Host ("Result cache key ($Kind): $($identity.Prefix)$RunId-$RunAttempt")
    return $identity
}
# A run of every script test measures the coverage, which a run of some files cannot, and a mutation batch has one
# report for its modules: the subjects of both are reused together or not at all.
$everyTest=$Kind -ceq 'script-tests' -and $Subject -ceq 'all'
$whole=$everyTest -or $Kind -ceq 'script-mutation'
# An if statement unrolls a one-element array into its element: the cast keeps every list an array.
$subjects=[string[]]@(if($everyTest){Get-QuietScriptsTestFiles -TestsRoot ([IO.Path]::Combine($WorkspaceRoot,'test','scripts'));Get-QuietCiResultCoverageSubject}else{ConvertFrom-Json -InputObject $Subject})
$entryPath=[IO.Path]::Combine($CacheDirectory,'entry.json')
$entry=$null
if([IO.File]::Exists($entryPath)){
    # An unreadable entry reuses nothing: Get-QuietCiResultReuse rejects it as invalid.
    try{$entry=[IO.File]::ReadAllText($entryPath,[Text.UTF8Encoding]::new($false,$true))|ConvertFrom-Json}catch{$entry=[pscustomobject]@{SchemaVersion=0}}
}
$tree=Get-QuietCiTreeListing -WorkspaceRoot $WorkspaceRoot
$receiptPath=[IO.Path]::Combine($ReuseDirectory,$Job+'.json')
$cachedEvidence=[IO.Path]::Combine($CacheDirectory,'evidence')
if($Action -ceq 'Use'){
    $decision=Get-QuietCiResultReuse -WorkspaceRoot $WorkspaceRoot -Entry $entry -Kind $Kind -Digest $identity.Digest -Subject $subjects -CurrentTree $tree -Whole:$whole
    $reused=@($decision.Reused);$run=[string[]]@($decision.Run);$reason=$decision.Reason
    if($reused.Count -and $Kind -cne 'script-tests'){
        if([IO.Directory]::Exists($cachedEvidence)){
            [void][IO.Directory]::CreateDirectory($EvidenceDirectory)
            Copy-Item -Path ([IO.Path]::Combine($cachedEvidence,'*')) -Destination $EvidenceDirectory -Recurse -Force
        }else{$reused=@();$run=$subjects;$reason='EvidenceMissing'}
    }
    if($reused.Count){
        Write-WorkspaceJson $receiptPath ([ordered]@{SchemaVersion=1;Kind=$Kind;Job=$Job;Digest=$identity.Digest;Revision=$Revision;Results=@(foreach($result in $reused){[ordered]@{Subject=$result.Subject;Revision=$result.Revision;RunId=[string]$result.RunId;RunAttempt=[string]$result.RunAttempt}})})
    }
    $all=$subjects.Count -gt 0 -and $run.Count -eq 0
    # A run of every script test that reuses nothing stays one, with its coverage. A list is written on one line,
    # whatever the layout it came in: an output value cannot span lines.
    $tests=if($everyTest -and !$reused.Count){$Subject}else{ConvertTo-Json -InputObject $run -Compress}
    [IO.File]::AppendAllText($OutputPath,"reused=$($all.ToString().ToLowerInvariant())`ntests=$tests`nrun=$(ConvertTo-Json -InputObject $run -Compress)`nrun_count=$($run.Count)`nreused_count=$($reused.Count)`n",$utf8)
    Write-Host ("Result reuse ($Job): $($reused.Count) of $($subjects.Count) reused, $($run.Count) to run ($reason)")
    if($SummaryPath){
        $lines=[Collections.Generic.List[string]]::new()
        $lines.Add("### Result reuse: $Job");$lines.Add('')
        $lines.Add("$($reused.Count) of $($subjects.Count) reused from earlier green runs of this exact job context; $($run.Count) run now ($reason). Reuse never qualifies a delivery.")
        if($reused.Count){
            $lines.Add('');$lines.Add('| Subject | Run | Revision |');$lines.Add('| --- | --- | --- |')
            foreach($result in @($reused|Select-Object -First 50)){$lines.Add("| $($result.Subject) | $($result.RunId) (attempt $($result.RunAttempt)) | $($result.Revision.Substring(0,12)) |")}
            if($reused.Count -gt 50){$lines.Add("| and $($reused.Count-50) more | | |")}
        }
        [IO.File]::AppendAllText($SummaryPath,(($lines -join "`n")+"`n"),$utf8)
    }
    return $decision
}
$carried=[object[]]@(if([IO.File]::Exists($receiptPath)){([IO.File]::ReadAllText($receiptPath,$utf8)|ConvertFrom-Json).Results})
$carriedSubjects=[string[]]@($carried|ForEach-Object {$_.Subject})
$fresh=[string[]]@(if($Kind -ceq 'script-tests'){
    $report=if([IO.File]::Exists($ReportPath)){[IO.File]::ReadAllText($ReportPath,$utf8)|ConvertFrom-Json}
    # The green files come back as one array: name it before the pipeline, which would otherwise see a single item.
    $green=if($report){Get-QuietScriptTestGreenFiles -Report $report}else{[string[]]@()}
    $green|Where-Object {$_ -cin $subjects -and $_ -cnotin $carriedSubjects}
    # The coverage is green only for a run of every file that met its target: a later run never reuses a missed one.
    if($everyTest -and $report -and (Test-QuietScriptTestCoverageGreen -Report $report)){Get-QuietCiResultCoverageSubject}
}else{$subjects|Where-Object {$_ -cnotin $carriedSubjects}})
if(!$fresh.Count){
    [IO.File]::AppendAllText($OutputPath,"saved=false`n",$utf8)
    Write-Host "Result cache ($Job): nothing ran green in this run, nothing to record"
    return
}
$next=New-QuietCiResultEntry -Kind $Kind -Digest $identity.Digest -Context $identity.Context -Previous $entry -Carried $carried -Fresh $fresh -Revision $Revision -RunId $RunId -RunAttempt $RunAttempt -CurrentTree $tree -WorkspaceRoot $WorkspaceRoot
Write-WorkspaceJson $entryPath $next
if($Kind -cne 'script-tests'){
    if([IO.Directory]::Exists($cachedEvidence)){Remove-Item -LiteralPath $cachedEvidence -Recurse -Force}
    [void][IO.Directory]::CreateDirectory($cachedEvidence)
    Copy-Item -Path ([IO.Path]::Combine($EvidenceDirectory,'*')) -Destination $cachedEvidence -Recurse -Force
}
[IO.File]::AppendAllText($OutputPath,"saved=true`n",$utf8)
Write-Host ("Result cache ($Job): recorded $($fresh.Count) fresh and $($carried.Count) carried results")
