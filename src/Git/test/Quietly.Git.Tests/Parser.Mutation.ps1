#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietGitParserMutation {
    <#
    .SYNOPSIS
    Builds source-checked parser mutants in owned artifact directories and requires assertion failures.
    .PARAMETER WorkspaceRoot
    Monorepo root containing the production parser and its independent tests.
    .PARAMETER Catalogue
    Source-checked parser mutation catalogue selected for the changed domain.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[ValidateSet('Push','Repository','Query','Attribution','PathQuery','Revision','Invocation','Schema','ArgumentFilter','Status')][string]$Catalogue='Push')
    $ErrorActionPreference='Stop'
    Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/ReportPaths.psm1')) -DisableNameChecking -ErrorAction Stop
    $run=[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot ('git-'+$Catalogue.ToLowerInvariant()+'-mutation')),[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($run)
    $staging=[IO.Path]::Combine([IO.Path]::GetTempPath(),'qgpm-'+[guid]::NewGuid().ToString('N').Substring(0,8))
    [void][IO.Directory]::CreateDirectory($staging)
    # Preserve SDK selection, centrally pinned packages and the production warning policy.
    foreach($name in @('global.json','Directory.Build.props','Directory.Packages.props')){
        Copy-Item -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,$name)) -Destination $staging
    }
    $production=[IO.Path]::Combine($WorkspaceRoot,'src/Git/src/Quietly.Git/engine')
    $tests=[IO.Path]::Combine($WorkspaceRoot,'src/Git/test/Quietly.Git.Tests/parser-tests')

    $definitions=Get-Content -LiteralPath ([IO.Path]::Combine($PSScriptRoot,'mutation/catalogues.json')) -Encoding utf8 -Raw|ConvertFrom-Json -AsHashtable
    $definition=$definitions.Catalogues[$Catalogue]
    $mutants=@($definition.Mutants)
    if(!$mutants.Count -or !$definition.CasePrefix){throw 'InvalidParserMutationCatalogue'}
    $results=[Collections.Generic.List[object]]::new()
    # Reuse only restored package assets in this catalogue's owned tree.
    # Every iteration resets pristine sources and forces fresh compilation.
    $stage=[IO.Path]::Combine($staging,'build')
    $engine=[IO.Path]::Combine($stage,'src/Git/src/Quietly.Git/engine')
    $testDirectory=[IO.Path]::Combine($stage,'src/Git/test/Quietly.Git.Tests/parser-tests')
    [void][IO.Directory]::CreateDirectory($engine)
    [void][IO.Directory]::CreateDirectory($testDirectory)
    $buildCount=0;$restoreCount=0
    try {
        foreach($mutation in @(@{Name='baseline';From=$null;To=$null})+$mutants){
            $directory=[IO.Path]::Combine($run,$mutation.Name)
            [void][IO.Directory]::CreateDirectory($directory)
            foreach($file in Get-ChildItem -LiteralPath $production -File | Where-Object Extension -In @('.cs','.csproj')){Copy-Item -LiteralPath $file.FullName -Destination $engine}
            foreach($file in Get-ChildItem -LiteralPath $tests -File | Where-Object Extension -In @('.cs','.csproj')){Copy-Item -LiteralPath $file.FullName -Destination $testDirectory}
            if($mutation.From){
                $source=[IO.File]::ReadAllTextAsync([IO.Path]::Combine($production,$mutation.File),[Text.Encoding]::UTF8).GetAwaiter().GetResult()
                if(([regex]::Matches($source,[regex]::Escape($mutation.From))).Count -ne 1){throw ('MutationSourceMismatch: '+$mutation.Name)}
                [void][IO.File]::WriteAllTextAsync([IO.Path]::Combine($engine,$mutation.File),$source.Replace($mutation.From,$mutation.To),[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
            }
            $log=[Collections.Generic.List[string]]::new()
            $observer={param($record,$state)$state.Add($record.Text)}
            $buildArguments=@('build',([IO.Path]::Combine($testDirectory,'QuietCli.Git.Parser.Tests.csproj')),'-c','Release','-o',([IO.Path]::Combine($stage,'out')),'--nologo','--no-incremental')
            if($buildCount){$buildArguments+='--no-restore'}else{$restoreCount++}
            $build=Invoke-CiProcess dotnet $buildArguments -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 120 -OnOutput $observer -State $log
            $buildCount++
            [void][IO.File]::WriteAllLinesAsync([IO.Path]::Combine($directory,'build.log'),$log,[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
            if($build.ExitCode -ne 0){
                $diagnostic=(@($log | Where-Object {$_ -match '(?i)\berror\s+[A-Z]+[0-9]+'} | Select-Object -Unique -First 3) -join ' | ')
                if($diagnostic.Length -gt 1200){$diagnostic=$diagnostic.Substring(0,1200)+'…'}
                throw ('InvalidMutationBuild: '+$mutation.Name+'; log='+[IO.Path]::Combine($directory,'build.log')+'; '+$diagnostic)
            }
            $log.Clear()
            $execution=Invoke-CiProcess dotnet @(([IO.Path]::Combine($stage,'out/QuietCli.Git.Parser.Tests.dll')),([IO.Path]::Combine($WorkspaceRoot,'src/Git/src/Quietly.Git/metadata/Git.ArgumentSchema.json'))) -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 60 -OnOutput $observer -State $log
            [void][IO.File]::WriteAllLinesAsync([IO.Path]::Combine($directory,'tests.log'),$log,[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
            if($execution.Outcome -eq 'Timeout'){throw ('MutationTimeout: '+$mutation.Name)}
            $report=($log -join "`n") | ConvertFrom-Json -ErrorAction Stop
            $pushFailures=@($report.Cases | Where-Object {$_.State -eq 'Failed' -and $_.Name.StartsWith($definition.CasePrefix)})
            if($mutation.Name -eq 'baseline'){
                if($execution.ExitCode -ne 0 -or $report.Failed -ne 0 -or $report.Passed -ne $definitions.ExpectedCases){throw 'MutationBaselineFailed'}
                $state='BaselinePassed'
            }else{
                if($execution.ExitCode -ne 1 -or $pushFailures.Count -eq 0){throw ('MutationSurvivedOrCrashed: '+$mutation.Name)}
                $state='Killed'
            }
            $results.Add([pscustomobject]@{Name=$mutation.Name;State=$state;FailedCases=@($pushFailures|ForEach-Object {$_.Name});ExitCode=$execution.ExitCode})
        }
    }catch{
        $message=$_.Exception.Message
        $failureState=if($message.StartsWith('InvalidMutationBuild:')){'Invalid'}elseif($message.StartsWith('MutationTimeout:')){'Timeout'}elseif($message.StartsWith('MutationSurvivedOrCrashed:') -and $execution.ExitCode -eq 0){'Survived'}else{'InfrastructureError'}
        $results.Add([pscustomobject]@{Name=$mutation.Name;State=$failureState;Error=$message})
        throw
    }finally{
        $summary=[ordered]@{Catalogue=$Catalogue;StagingDirectory=$staging;BuildCount=$buildCount;RestoreCount=$restoreCount;ForcedCompilation=$true;Sources=@(foreach($file in @($mutants.File|Sort-Object -Unique)){@{File=$file;SHA256=(Get-FileHash -LiteralPath ([IO.Path]::Combine($production,$file))).Hash}});Selected=$mutants.Count;Killed=@($results|Where-Object State -EQ Killed).Count;Completed=$results.Count;Survived=@($results|Where-Object State -EQ Survived).Count;Invalid=@($results|Where-Object State -EQ Invalid).Count;Timeout=@($results|Where-Object State -EQ Timeout).Count;InfrastructureError=@($results|Where-Object State -EQ InfrastructureError).Count;Results=$results.ToArray()}
        [void][IO.File]::WriteAllTextAsync([IO.Path]::Combine($run,'summary.json'),($summary|ConvertTo-Json -Depth 6),[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
        if($env:QUIETCLI_CAMPAIGN_REPORT_ROOT){
            [void][IO.Directory]::CreateDirectory($env:QUIETCLI_CAMPAIGN_REPORT_ROOT)
            [IO.File]::Copy([IO.Path]::Combine($run,'summary.json'),[IO.Path]::Combine($env:QUIETCLI_CAMPAIGN_REPORT_ROOT,"git-$Catalogue.json"))
        }
    }
    return $run
}
