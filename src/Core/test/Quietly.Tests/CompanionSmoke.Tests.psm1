#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietCompanionSmokeTests {
    <#
    .SYNOPSIS
    Exercises local module imports and any dedicated companion smoke assertions.
    .PARAMETER WorkspaceRoot
    Selected source checkout.
    .PARAMETER Suites
    Explicit companion names selected by the impact graph.
    .PARAMETER RunDirectory
    Owned report directory.
    .PARAMETER OnProgress
    Actual smoke case progress.
    #>
    param([string]$WorkspaceRoot,[string[]]$Suites,[string]$RunDirectory,[scriptblock]$OnProgress)
    Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/CompanionWorkflows.psm1')) -DisableNameChecking -ErrorAction Stop
    $results=[Collections.Generic.List[object]]::new();$passed=0;$failed=0
    foreach($suite in $Suites){
        Assert-QuietCompanionProfile -WorkspaceRoot $WorkspaceRoot -Suite $suite
        $dedicatedSmoke=$suite -cin @('Core','Git','Vagrant')
        $caseName=$suite+$(if($dedicatedSmoke){' integration smoke'}else{' module-loading smoke'})
        if($OnProgress){& $OnProgress $caseName 'Running' $passed $failed}
        $errorText=$null
        try{
            $context=[pscustomobject]@{Root=$WorkspaceRoot;Suite=$suite;DedicatedSmoke=$dedicatedSmoke}
            $companions=@($suite|Where-Object {$_ -cne 'Core'})
            & ([IO.Path]::Combine($WorkspaceRoot,'scripts/Invoke-Quiet.ps1')) -Companion $companions -Runtime $context -Code {
                param($context)
                if(!$context.DedicatedSmoke){return}
                $fixture=[IO.Path]::Combine($context.Root,'src/Core/test/Quietly.Tests/lib/fixture/Quietly.Fixture.dll')
                $text='1700000000,web,ui,info,ready'+[char]10
                $result=quiet -AsObject -C companion-smoke -RecordDelimiter ([string][char]10) -Data @{Lines=0;Text=''} -OnOutput {
                    param($event,$runtime)
                    if($event.Stream -eq 'stdout'){$runtime.Data.Lines++;$runtime.Data.Text=$event.Text}
                } -OnComplete {param($runtime) $runtime.Data} -FilePath dotnet -ArgumentList @($fixture,'chunks','20261116',$text)
                if($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis -or $result.Error.Count -or $result.Data.Lines -ne 1 -or $result.Data.Text -cne $text.TrimEnd([char]10)){throw 'CompanionNativeSmokeFailed'}
                if($context.Suite -ceq 'Git'){
                    $result=quiet -AsObject -C git-smoke -WorkingDirectory $context.Root -FilePath git -ArgumentList @('-c',('safe.directory='+$context.Root),'status','--','README.md')
                    if($result.Outcome -ne 'Success' -or !$result.Completeness.Source -or !$result.Completeness.Analysis -or $result.Error.Count){throw 'GitStatusSmokeFailed'}
                }elseif($context.Suite -ceq 'Vagrant'){
                    $parsed=& (Get-Module Quietly.Vagrant) {ConvertFrom-QuietVagrantMachineReadableLine '1700000000,web,ui,info,ready'}
                    if(!$parsed -or $parsed.Machine -cne 'web' -or $parsed.Type -cne 'ui' -or ($parsed.Fields -join ',') -cne 'info,ready'){throw 'VagrantParserSmokeFailed'}
                }
            }
            $passed++;$caseState='Passed'
        }catch{$failed++;$caseState='Failed';$errorText=$_.ToString()}
        $results.Add([pscustomobject]@{Name=$caseName;State=$caseState;Error=$errorText;Companion=$suite;Mode='smoke'})
        if($OnProgress){& $OnProgress $caseName $caseState $passed $failed}
    }
    [pscustomobject]@{Project='CompanionSmoke';Passed=$passed;Failed=$failed;Partial=$false;Incomplete=$false;Skipped=0;QualificationMode='smoke';Cases=$results.ToArray()}
}
Export-ModuleMember -Function Invoke-QuietCompanionSmokeTests
