#requires -Version 7.7
Set-StrictMode -Version Latest
function Test-QuietGitMutationScheduling {
    <#
    .SYNOPSIS
    Verifies compiler-catalogue isolation and pristine forced builds through an independent process double.
    .PARAMETER WorkspaceRoot
    Checkout supplying the Git runner, catalogue and scheduling declarations.
    .PARAMETER RunDirectory
    Owned fixture and evidence directory.
    #>
    param([string]$WorkspaceRoot,[string]$RunDirectory)
    $manifest=[IO.Path]::Combine($WorkspaceRoot,'src/Git/test/Quietly.Git.Tests/Quietly.Git.Tests.psd1')
    $inventory=Get-QuietCompanionTestInventory -ManifestPath $manifest
    $policy=Get-QuietTestExecutionPolicy -ManifestPath $manifest -CaseNames $inventory.CaseNames
    $mutations=@('push targeted mutations are detected by independent assertions','repository command C# mutants are detected','query parser C# mutants are detected','attribution parser C# mutants are detected','pathquery parser C# mutants are detected','argument filter C# mutants are detected','schema parser C# mutants are detected','invocation parser C# mutants are detected','revision parser C# mutants are detected','status parser C# mutants are detected')
    $ordered=@($inventory.CaseNames|Where-Object {$_ -cnotin $mutations})+$mutations
    $plan=Get-QuietTestExecutionPlan -CaseNames $ordered -Policy $policy -MaxConcurrency 8
    Assert-QuietEqual $plan.MaxConcurrency 2
    $parallel=@($plan.Stages|Where-Object Mode -CEQ IsolatedProcess)
    Assert-QuietEqual $parallel.Count 1
    Assert-QuietEqual $parallel[0].Cases.Count 10
    Assert-QuietEqual $plan.Stages[-1].Mode IsolatedProcess
    $fixture=[IO.Path]::Combine($RunDirectory,'git-mutation-build-fixture')
    $engine='src/Git/src/Quietly.Git/engine';$tests='src/Git/test/Quietly.Git.Tests/parser-tests'
    foreach($path in @('scripts/lib',$engine,$tests)){[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($fixture,$path))}
    foreach($name in @('global.json','Directory.Build.props','Directory.Packages.props')){Copy-Item ([IO.Path]::Combine($WorkspaceRoot,$name)) $fixture}
    Copy-Item ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/ReportPaths.psm1')) ([IO.Path]::Combine($fixture,'scripts/lib'))
    Copy-Item ([IO.Path]::Combine($WorkspaceRoot,$engine+'/*')) ([IO.Path]::Combine($fixture,$engine)) -Include *.cs,*.csproj
    [IO.File]::WriteAllText([IO.Path]::Combine($fixture,$tests+'/QuietCli.Git.Parser.Tests.csproj'),'<Project />',[Text.UTF8Encoding]::new($false))
    $definitions=Get-Content ([IO.Path]::Combine($WorkspaceRoot,'src/Git/test/Quietly.Git.Tests/mutation/catalogues.json')) -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    Write-WorkspaceJson ([IO.Path]::Combine($fixture,'expected.json')) @{Mutants=$definitions.Catalogues.Query.Mutants;ExpectedCases=$definitions.ExpectedCases;Prefix=$definitions.Catalogues.Query.CasePrefix}
    $mock=@'
function Invoke-CiProcess {
    param($FilePath,$ArgumentList,$WorkingDirectory,$TimeoutSeconds,$OnOutput,$State)
    $root=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($PSScriptRoot))
    $spec=Get-Content ([IO.Path]::Combine($root,'expected.json')) -Raw -Encoding utf8|ConvertFrom-Json
    $ordinalPath=[IO.Path]::Combine($root,'ordinal.txt')
    $ordinal=if(Test-Path $ordinalPath){[int](Get-Content $ordinalPath -Raw -Encoding utf8)}else{0}
    if($ArgumentList[0] -ceq 'build'){
        if($ArgumentList -cnotcontains '--no-incremental' -or (($ArgumentList -ccontains '--no-restore') -ne ($ordinal -gt 0))){throw 'MutationBuildPolicyChanged'}
        $stage=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($ArgumentList[1]),'../../../src/Quietly.Git/engine'))
        foreach($original in Get-ChildItem ([IO.Path]::Combine($root,'src/Git/src/Quietly.Git/engine')) -Filter *.cs -File){
            $expected=[IO.File]::ReadAllText($original.FullName,[Text.Encoding]::UTF8)
            if($ordinal -gt 0){$m=$spec.Mutants[$ordinal-1];if($m.File -ceq $original.Name){$expected=$expected.Replace($m.From,$m.To)}}
            if([IO.File]::ReadAllText([IO.Path]::Combine($stage,$original.Name),[Text.Encoding]::UTF8) -cne $expected){throw 'MutationSourceLeakedAcrossBuilds'}
        }
        [IO.File]::WriteAllText($ordinalPath,[string]($ordinal+1),[Text.UTF8Encoding]::new($false))
        return [pscustomobject]@{Outcome='Success';ExitCode=0}
    }
    $failed=if($ordinal -eq 1){0}else{1}
    $report=@{Passed=($spec.ExpectedCases-$failed);Failed=$failed;Cases=@(@{Name=($spec.Prefix+'independent fixture assertion');State=$(if($failed){'Failed'}else{'Passed'})})}
    & $OnOutput ([pscustomobject]@{Text=($report|ConvertTo-Json -Depth 5 -Compress);Stream='stdout'}) $State
    [pscustomobject]@{Outcome=$(if($failed){'Failed'}else{'Success'});ExitCode=$failed}
}
'@
    [IO.File]::WriteAllText([IO.Path]::Combine($fixture,'scripts/lib/Ci.Process.psm1'),$mock+"`n",[Text.UTF8Encoding]::new($false))
    . ([IO.Path]::Combine($WorkspaceRoot,'src/Git/test/Quietly.Git.Tests/Parser.Mutation.ps1'))
    $reportRoot=Invoke-QuietGitParserMutation -WorkspaceRoot $fixture -Catalogue Query
    $report=Get-Content ([IO.Path]::Combine($reportRoot,'summary.json')) -Raw -Encoding utf8|ConvertFrom-Json
    Assert-QuietEqual $report.Killed 8
    Assert-QuietEqual $report.BuildCount 9
    Assert-QuietEqual $report.RestoreCount 1
    Assert-QuietEqual $report.ForcedCompilation $true
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'git-mutation-scheduling.json')) @{IsolatedCatalogues=10;WorkerCap=2;PristineBuilds=$report.BuildCount;Restores=$report.RestoreCount;NativeBuildExecuted=$false}
}
