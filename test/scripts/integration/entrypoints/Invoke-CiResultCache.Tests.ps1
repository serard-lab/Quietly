#requires -Version 7.7
Set-StrictMode -Version Latest
# Invoke-CiResultCache.ps1 keys, reuses and records green job results on a fixture commit of this working tree, in
# a child pwsh per call, as a pull request job would between actions/cache restore and save.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Invoke-CiResultCache.ps1')
    $repository=Get-QuietTestWorkspaceRoot
    $yaml='src/Core/src/Quietly/resources/yaml/YamlDotNet.dll'
    $git={param([string[]]$Arguments)
        $output=& git -C $workspace @Arguments 2>&1
        if($LASTEXITCODE){throw ('git '+($Arguments -join ' ')+': '+($output -join "`n"))}
        ($output -join "`n").Trim()
    }
    # The fixture is the working tree of this repository committed into a fresh repository, so the impact rules read the
    # catalogue under review on shallow CI checkouts too.
    $workspace=[IO.Path]::Combine($TestDrive,'workspace')
    $listed=& git -C $repository ls-files -z --cached --others --exclude-standard
    if($LASTEXITCODE){throw 'git ls-files failed'}
    foreach($relative in @(($listed -join '').Split([char]0,[StringSplitOptions]::RemoveEmptyEntries)|Sort-Object -Unique)){
        $source=[IO.Path]::Combine($repository,$relative)
        if(![IO.File]::Exists($source)){continue}
        $target=[IO.Path]::Combine($workspace,$relative)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        [IO.File]::Copy($source,$target)
    }
    $null=& $git @('init','-q','-b','develop')
    $null=& $git @('config','--local','user.name','quiet-test')
    $null=& $git @('config','--local','user.email','quiet-test@invalid')
    $null=& $git @('config','--local','core.autocrlf','false')
    $null=& $git @('config','--local','commit.gpgsign','false')
    $null=& $git @('config','--local','core.longpaths','true')
    $null=& $git @('add','-A')
    $null=& $git @('commit','-q','-m','base')
    # The pinned YAML parser is a restored, ignored resource; copy it so the child never restores from the network.
    $parser=[IO.Path]::Combine($workspace,$yaml)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($parser))
    [IO.File]::Copy([IO.Path]::Combine($repository,$yaml),$parser)
    $runner=@{ImageOS='ubuntu24';ImageVersion='20261201.1';RUNNER_OS='Linux';RUNNER_ARCH='X64'}
    # Runs the entry point and returns its exit, its GitHub outputs as a dictionary and its text.
    $invoke={param([string[]]$Arguments,[hashtable]$Environment=$runner)
        $output=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.output')
        $run=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-WorkspaceRoot',$workspace,'-OutputPath',$output)+$Arguments) -Environment $Environment -TimeoutSeconds 300
        $values=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
        if([IO.File]::Exists($output)){foreach($line in [IO.File]::ReadAllLines($output)){$at=$line.IndexOf('=');$values[$line.Substring(0,$at)]=$line.Substring($at+1)}}
        [pscustomobject]@{ExitCode=$run.ExitCode;Outputs=$values;Text=$run.Output+$run.Error;OutputPath=$output}
    }
    $commit={param([string]$Path,[string]$Text)
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($workspace,$Path)) -Text $Text
        $null=& $git @('add','--',$Path)
        $null=& $git @('commit','-q','-m',"change $Path")
        & $git @('rev-parse','HEAD')
    }
    $product={param([string]$Action,[string]$Cache,[string]$Reuse,[string]$Evidence,[string]$Revision,[string[]]$Extra=@())
        @('-Action',$Action,'-Kind','product','-ContextJson','{"suite":"Git","rid":"linux-x64"}','-Job','linux-Git','-Subject','["Git"]',
            '-CacheDirectory',$Cache,'-ReuseDirectory',$Reuse,'-EvidenceDirectory',$Evidence,'-Revision',$Revision)+$Extra
    }
}

AfterAll {
    # Git writes its objects read-only on Windows; clear the flag so TestDrive can be removed.
    if($workspace -and [IO.Directory]::Exists($workspace)){
        foreach($file in [IO.Directory]::EnumerateFiles($workspace,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
    }
}

Describe 'Invoke-CiResultCache.ps1' {
    It 'keys a job context by its inputs and runner image, and one run attempt within it' {
        $key=& $invoke @('-Action','Key','-Kind','product','-ContextJson','{"suite":"Git"}','-RunId','71','-RunAttempt','2')
        $key.ExitCode|Should -Be 0 -Because $key.Text
        $key.Outputs['prefix']|Should -BeExactly ('serard-lab-quietly-results-v1-product-'+$key.Outputs['digest']+'-')
        $key.Outputs['key']|Should -BeExactly ($key.Outputs['prefix']+'71-2')
        $key.Outputs['digest']|Should -Match '\A[0-9a-f]{32}\z'
        $image=$runner.Clone();$image.ImageVersion='20261208.1'
        (& $invoke @('-Action','Key','-Kind','product','-ContextJson','{"suite":"Git"}','-RunId','71','-RunAttempt','2') $image).Outputs['digest']|Should -Not -Be $key.Outputs['digest']
        (& $invoke @('-Action','Key','-Kind','product','-ContextJson','{"suite":"Core"}','-RunId','71','-RunAttempt','2')).Outputs['digest']|Should -Not -Be $key.Outputs['digest']
        (& $invoke @('-Action','Key','-Kind','product','-ContextJson','{"suite":"Git"}','-RunId','72','-RunAttempt','1')).Outputs['digest']|Should -BeExactly $key.Outputs['digest']
        $row=& $invoke @('-Action','Key','-Kind','product','-ContextJson','{"suite":"Git"}','-MatrixJson','{"rid":"linux-x64"}','-RunId','71','-RunAttempt','2')
        $row.Outputs['digest']|Should -Not -Be $key.Outputs['digest']
        (& $invoke @('-Action','Key','-Kind','product','-ContextJson','{"suite":"Git","matrix_rid":"linux-x64"}','-RunId','71','-RunAttempt','2')).Outputs['digest']|Should -BeExactly $row.Outputs['digest']
        $nested=& $invoke @('-Action','Key','-Kind','product','-ContextJson','{"suite":"Git"}','-MatrixJson','[1]','-RunId','71','-RunAttempt','2')
        $nested.ExitCode|Should -Not -Be 0
        $nested.Text|Should -BeLike '*CiResultContextInvalid*'
    }

    It 'requires <Name> for <Action> of <Kind>' -ForEach @(
        @{Action='Key';Kind='product';Name='RunId';Arguments=@('-RunAttempt','1')}
        @{Action='Use';Kind='script-tests';Name='Job';Arguments=@('-Subject','all','-CacheDirectory','c','-ReuseDirectory','r','-Revision',('a'*40))}
        @{Action='Use';Kind='product';Name='EvidenceDirectory';Arguments=@('-Job','j','-Subject','["Git"]','-CacheDirectory','c','-ReuseDirectory','r','-Revision',('a'*40))}
        @{Action='Save';Kind='script-tests';Name='ReportPath';Arguments=@('-Job','j','-Subject','all','-CacheDirectory','c','-ReuseDirectory','r','-Revision',('a'*40),'-RunId','1','-RunAttempt','1')}
    ) {
        $run=& $invoke (@('-Action',$Action,'-Kind',$Kind,'-ContextJson','{}')+$Arguments)
        $run.ExitCode|Should -Not -Be 0
        $run.Text|Should -BeLike "*CiResultParameterRequired: $Name*"
        [IO.File]::Exists($run.OutputPath)|Should -BeFalse
    }

    It 'changes nothing under -WhatIf for <Action>' -ForEach @(@{Action='Key'},@{Action='Use'},@{Action='Save'}) {
        $root=[IO.Path]::Combine($TestDrive,'preview-'+$Action)
        $cache=[IO.Path]::Combine($root,'cache');$reuse=[IO.Path]::Combine($root,'reuse');$evidence=[IO.Path]::Combine($root,'evidence')
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($evidence,'run.json')) -Text '{}'
        $run=& $invoke (& $product $Action $cache $reuse $evidence ('a'*40) @('-RunId','3','-RunAttempt','1','-WhatIf'))
        $run.ExitCode|Should -Be 0 -Because $run.Text
        [IO.File]::Exists($run.OutputPath)|Should -BeFalse
        [IO.Directory]::Exists($cache)|Should -BeFalse
        [IO.Directory]::Exists($reuse)|Should -BeFalse
    }

    It 'records a green product, reuses it until a change reaches its suite, and carries it on without recording it again' {
        $root=[IO.Path]::Combine($TestDrive,'product')
        $cache=[IO.Path]::Combine($root,'cache');$reuse=[IO.Path]::Combine($root,'reuse');$evidence=[IO.Path]::Combine($root,'evidence')
        $base=& $git @('rev-parse','HEAD')

        $first=& $invoke (& $product 'Use' $cache $reuse $evidence $base)
        $first.ExitCode|Should -Be 0 -Because $first.Text
        $first.Outputs['reused']|Should -BeExactly 'false'
        $first.Outputs['tests']|Should -BeExactly '["Git"]'
        $first.Outputs['run_count']|Should -BeExactly '1'
        $first.Outputs['reused_count']|Should -BeExactly '0'
        $first.Text|Should -BeLike '*(NoPreviousResult)*'
        [IO.Directory]::Exists($reuse)|Should -BeFalse

        $null=New-QuietTestFile -Path ([IO.Path]::Combine($evidence,'linux','run.json')) -Text '{"Outcome":"Passed"}'
        $saved=& $invoke (& $product 'Save' $cache $reuse $evidence $base @('-RunId','40','-RunAttempt','1'))
        $saved.ExitCode|Should -Be 0 -Because $saved.Text
        $saved.Outputs['saved']|Should -BeExactly 'true'
        $recorded=[IO.File]::ReadAllText([IO.Path]::Combine($cache,'entry.json'))|ConvertFrom-Json
        $recorded.Kind|Should -BeExactly 'product'
        $recorded.Results.Count|Should -Be 1
        $recorded.Results[0].Subject|Should -BeExactly 'Git'
        $recorded.Results[0].Revision|Should -BeExactly $base
        $recorded.Results[0].RunId|Should -BeExactly '40'
        $recorded.Context.runner_os|Should -BeExactly 'Linux'
        [IO.File]::Exists([IO.Path]::Combine($cache,'evidence','linux','run.json'))|Should -BeTrue

        $docs=& $commit 'docs/result-cache-probe.md' 'A change no suite depends on.'
        $restored=[IO.Path]::Combine($root,'restored');$summary=[IO.Path]::Combine($root,'summary.md')
        $again=& $invoke (& $product 'Use' $cache $reuse $restored $docs @('-SummaryPath',$summary))
        $again.ExitCode|Should -Be 0 -Because $again.Text
        $again.Outputs['reused']|Should -BeExactly 'true'
        $again.Outputs['run']|Should -BeExactly '[]'
        $again.Outputs['run_count']|Should -BeExactly '0'
        $again.Outputs['reused_count']|Should -BeExactly '1'
        [IO.File]::ReadAllText([IO.Path]::Combine($restored,'linux','run.json'))|Should -BeExactly '{"Outcome":"Passed"}'
        $receipt=[IO.File]::ReadAllText([IO.Path]::Combine($reuse,'linux-Git.json'))|ConvertFrom-Json
        $receipt.Job|Should -BeExactly 'linux-Git'
        $receipt.Revision|Should -BeExactly $docs
        $receipt.Results[0].Revision|Should -BeExactly $base
        $receipt.Results[0].RunId|Should -BeExactly '40'
        $text=[IO.File]::ReadAllText($summary)
        $text|Should -BeLike '*1 of 1 reused*Reuse never qualifies a delivery.*'
        $text|Should -BeLike ('*| Git | 40 (attempt 1) | '+$base.Substring(0,12)+' |*')

        $carried=& $invoke (& $product 'Save' $cache $reuse $restored $docs @('-RunId','41','-RunAttempt','1'))
        $carried.ExitCode|Should -Be 0 -Because $carried.Text
        $carried.Outputs['saved']|Should -BeExactly 'false'

        # The probe lies in the Git module: a path of src/Git/ that no module owns falls under no impact rule.
        $git2=& $commit 'src/Git/src/Quietly.Git/result-cache-probe.txt' 'A change inside the Git companion.'
        $reached=& $invoke (& $product 'Use' $cache ([IO.Path]::Combine($root,'reuse-2')) ([IO.Path]::Combine($root,'restored-2')) $git2)
        $reached.ExitCode|Should -Be 0 -Because $reached.Text
        $reached.Outputs['reused']|Should -BeExactly 'false'
        $reached.Outputs['run']|Should -BeExactly '["Git"]'
        $reached.Text|Should -BeLike '*(Affected)*'
        [IO.Directory]::Exists([IO.Path]::Combine($root,'reuse-2'))|Should -BeFalse
    }

    It 'reuses nothing from an unreadable entry or without the evidence of the result' {
        $root=[IO.Path]::Combine($TestDrive,'broken')
        $cache=[IO.Path]::Combine($root,'cache');$reuse=[IO.Path]::Combine($root,'reuse');$evidence=[IO.Path]::Combine($root,'evidence')
        $head=& $git @('rev-parse','HEAD')
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($evidence,'run.json')) -Text '{}'
        (& $invoke (& $product 'Save' $cache $reuse $evidence $head @('-RunId','50','-RunAttempt','1'))).Outputs['saved']|Should -BeExactly 'true'
        Remove-Item -LiteralPath ([IO.Path]::Combine($cache,'evidence')) -Recurse -Force
        $missing=& $invoke (& $product 'Use' $cache $reuse ([IO.Path]::Combine($root,'restored')) $head)
        $missing.Outputs['reused']|Should -BeExactly 'false'
        $missing.Outputs['run']|Should -BeExactly '["Git"]'
        $missing.Text|Should -BeLike '*(EvidenceMissing)*'
        [IO.Directory]::Exists($reuse)|Should -BeFalse
        [IO.File]::WriteAllBytes([IO.Path]::Combine($cache,'entry.json'),[byte[]]@(0x7B,0xFF))
        $invalid=& $invoke (& $product 'Use' $cache $reuse ([IO.Path]::Combine($root,'restored')) $head)
        $invalid.Outputs['reused']|Should -BeExactly 'false'
        $invalid.Text|Should -BeLike '*(PreviousResultInvalid)*'
    }

    It 'records the script test files that ran green and runs only the others of a selection, never a part of a run of every file' {
        $root=[IO.Path]::Combine($TestDrive,'scripts')
        $cache=[IO.Path]::Combine($root,'cache');$reuse=[IO.Path]::Combine($root,'reuse')
        $head=& $git @('rev-parse','HEAD')
        $tests={param([string]$Action,[string]$Subject,[string[]]$Extra=@())
            @('-Action',$Action,'-Kind','script-tests','-ContextJson','{"os":"ubuntu-latest"}','-Job','script-tests-ubuntu','-Subject',$Subject,
                '-CacheDirectory',$cache,'-ReuseDirectory',$reuse,'-Revision',$head)+$Extra
        }
        $first=& $invoke (& $tests 'Use' 'all')
        $first.ExitCode|Should -Be 0 -Because $first.Text
        $first.Outputs['tests']|Should -BeExactly 'all'
        [int]$first.Outputs['run_count']|Should -BeGreaterThan 2
        $report=[IO.Path]::Combine($root,'report.json')
        $null=New-QuietTestFile -Path $report -Text (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{Incomplete=$false;Failures=@();Cases=@(
            @{File=([IO.Path]::Combine($workspace,'test','scripts','unit','lib','CiResultReuse.Tests.ps1'));Result='Passed'}
            @{File=([IO.Path]::Combine($workspace,'test','scripts','unit','lib','CiImpact.Tests.ps1'));Result='Failed'}
            @{File=([IO.Path]::Combine($workspace,'test','scripts','unit','lib','Outside.Tests.ps1'));Result='Passed'}
        )}))
        $saved=& $invoke (& $tests 'Save' '["unit/lib/CiResultReuse.Tests.ps1","unit/lib/CiImpact.Tests.ps1"]' @('-ReportPath',$report,'-RunId','60','-RunAttempt','1'))
        $saved.ExitCode|Should -Be 0 -Because $saved.Text
        $saved.Outputs['saved']|Should -BeExactly 'true'
        @(([IO.File]::ReadAllText([IO.Path]::Combine($cache,'entry.json'))|ConvertFrom-Json).Results|ForEach-Object {$_.Subject})|Should -BeExactly @('unit/lib/CiResultReuse.Tests.ps1')
        [IO.Directory]::Exists([IO.Path]::Combine($cache,'evidence'))|Should -BeFalse
        $coverage=& $invoke (& $tests 'Use' 'all')
        $coverage.ExitCode|Should -Be 0 -Because $coverage.Text
        $coverage.Outputs['reused_count']|Should -BeExactly '0' -Because 'only a run of every file measures the coverage'
        $coverage.Outputs['reused']|Should -BeExactly 'false'
        $coverage.Outputs['tests']|Should -BeExactly 'all'
        $coverage.Outputs['run_count']|Should -BeExactly $first.Outputs['run_count']
        $coverage.Text|Should -BeLike '*(RunsWhole)*'
        [IO.File]::Exists([IO.Path]::Combine($reuse,'script-tests-ubuntu.json'))|Should -BeFalse
        # A list keeps its own layout out of the output: a value cannot span lines.
        $again=& $invoke (& $tests 'Use' "[`n  `"unit/lib/CiResultReuse.Tests.ps1`",`n  `"unit/lib/CiImpact.Tests.ps1`"`n]")
        $again.ExitCode|Should -Be 0 -Because $again.Text
        $again.Outputs['reused']|Should -BeExactly 'false'
        $again.Outputs['reused_count']|Should -BeExactly '1'
        $again.Outputs['tests']|Should -BeExactly '["unit/lib/CiImpact.Tests.ps1"]'
        $again.Outputs['run_count']|Should -BeExactly '1'
        $again.Outputs.Count|Should -Be 5
    }

    It 'reuses a run of every script test with its coverage until a script changes, and only a run that met its coverage' {
        $root=[IO.Path]::Combine($TestDrive,'scripts-all')
        $cache=[IO.Path]::Combine($root,'cache');$report=[IO.Path]::Combine($root,'report.json')
        $tests={param([string]$Action,[string]$Reuse,[string]$Revision,[string[]]$Extra=@())
            @('-Action',$Action,'-Kind','script-tests','-ContextJson','{"os":"ubuntu-latest"}','-Job','script-tests-all','-Subject','all',
                '-CacheDirectory',$cache,'-ReuseDirectory',([IO.Path]::Combine($root,$Reuse)),'-Revision',$Revision)+$Extra
        }
        $head=& $git @('rev-parse','HEAD')
        $first=& $invoke (& $tests 'Use' 'reuse-1' $head)
        $first.ExitCode|Should -Be 0 -Because $first.Text
        $first.Outputs['tests']|Should -BeExactly 'all'
        $subjects=[string[]]@(ConvertFrom-Json -InputObject $first.Outputs['run'])
        $subjects[-1]|Should -BeExactly 'coverage' -Because 'the coverage follows the files'
        $files=[string[]]@($subjects|Where-Object {$_ -cne 'coverage'})
        $files.Count|Should -Be ($subjects.Count-1)
        $files|Should -Contain 'unit/lib/CiResultReuse.Tests.ps1'
        $write={param([string]$State,[bool]$Met,[string]$Failed='')
            $null=New-QuietTestFile -Path $report -Text (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{State=$State;Partial=$false;Incomplete=$false;Coverage=[ordered]@{Percent=99.5;Target=100;Met=$Met};Failures=@()
                Cases=@(foreach($file in $files){@{File=([IO.Path]::Combine($workspace,'test','scripts',$file));Result=$(if($file -ceq $Failed){'Failed'}else{'Passed'})}})}))
        }

        # Every file passed, below the coverage target: the files are recorded without the coverage.
        & $write 'Failed' $false
        $missed=& $invoke (& $tests 'Save' 'reuse-1' $head @('-ReportPath',$report,'-RunId','61','-RunAttempt','1'))
        $missed.ExitCode|Should -Be 0 -Because $missed.Text
        $missed.Outputs['saved']|Should -BeExactly 'true'
        $recorded=[string[]]@(([IO.File]::ReadAllText([IO.Path]::Combine($cache,'entry.json'))|ConvertFrom-Json).Results|ForEach-Object {$_.Subject})
        $recorded.Count|Should -Be $files.Count
        $recorded|Should -Not -Contain 'coverage'
        $below=& $invoke (& $tests 'Use' 'reuse-2' $head)
        $below.Outputs['reused']|Should -BeExactly 'false'
        $below.Outputs['tests']|Should -BeExactly 'all'
        $below.Outputs['reused_count']|Should -BeExactly '0'
        $below.Text|Should -BeLike '*(RunsWhole)*'

        # One file failed, so the run failed whatever its coverage: that file and the coverage are missing.
        & $write 'Failed' $true 'unit/lib/CiResultReuse.Tests.ps1'
        (& $invoke (& $tests 'Save' 'reuse-2' $head @('-ReportPath',$report,'-RunId','62','-RunAttempt','1'))).Outputs['saved']|Should -BeExactly 'true'
        $recorded=[string[]]@(([IO.File]::ReadAllText([IO.Path]::Combine($cache,'entry.json'))|ConvertFrom-Json).Results|ForEach-Object {$_.Subject})
        $recorded.Count|Should -Be ($files.Count-1)
        $recorded|Should -Not -Contain 'coverage'
        $recorded|Should -Not -Contain 'unit/lib/CiResultReuse.Tests.ps1'
        (& $invoke (& $tests 'Use' 'reuse-3' $head)).Text|Should -BeLike '*(RunsWhole)*'

        & $write 'Success' $true
        (& $invoke (& $tests 'Save' 'reuse-3' $head @('-ReportPath',$report,'-RunId','63','-RunAttempt','1'))).Outputs['saved']|Should -BeExactly 'true'
        $entryNow=[IO.File]::ReadAllText([IO.Path]::Combine($cache,'entry.json'))|ConvertFrom-Json
        @($entryNow.Results).Count|Should -Be $subjects.Count
        @($entryNow.Results|Where-Object Subject -CEQ 'coverage').RunId|Should -BeExactly '63'
        [IO.Directory]::Exists([IO.Path]::Combine($cache,'evidence'))|Should -BeFalse

        $docs=& $commit 'docs/result-cache-probe-tests.md' 'A change no script test reads.'
        $whole=& $invoke (& $tests 'Use' 'reuse-4' $docs)
        $whole.ExitCode|Should -Be 0 -Because $whole.Text
        $whole.Outputs['reused']|Should -BeExactly 'true'
        $whole.Outputs['tests']|Should -BeExactly '[]'
        $whole.Outputs['run']|Should -BeExactly '[]'
        $whole.Outputs['run_count']|Should -BeExactly '0'
        $whole.Outputs['reused_count']|Should -BeExactly ([string]$subjects.Count)
        $receipt=[IO.File]::ReadAllText([IO.Path]::Combine($root,'reuse-4','script-tests-all.json'))|ConvertFrom-Json
        $receipt.Kind|Should -BeExactly 'script-tests'
        $receipt.Revision|Should -BeExactly $docs
        @($receipt.Results).Count|Should -Be $subjects.Count
        @($receipt.Results|Where-Object Subject -CEQ 'coverage').Revision|Should -BeExactly $head
        # A run that reused everything ran nothing: it records nothing again.
        (& $invoke (& $tests 'Save' 'reuse-4' $docs @('-ReportPath',([IO.Path]::Combine($root,'none.json')),'-RunId','64','-RunAttempt','1'))).Outputs['saved']|Should -BeExactly 'false'

        $changed=& $commit 'test/scripts/unit/lib/CiResultReuse.Tests.ps1' '# A changed script test: its file and the coverage are measured again.'
        $affected=& $invoke (& $tests 'Use' 'reuse-5' $changed)
        $affected.ExitCode|Should -Be 0 -Because $affected.Text
        $affected.Outputs['reused']|Should -BeExactly 'false'
        $affected.Outputs['tests']|Should -BeExactly 'all' -Because 'the other files alone would measure no coverage'
        $affected.Outputs['reused_count']|Should -BeExactly '0'
        $affected.Outputs['run_count']|Should -BeExactly ([string]$subjects.Count)
        $affected.Text|Should -BeLike '*(RunsWhole)*'
        [IO.Directory]::Exists([IO.Path]::Combine($root,'reuse-5'))|Should -BeFalse
    }

    It 'carries complete coverage groups across a test edit and drops earlier hits of a changed script' {
        $root=[IO.Path]::Combine($TestDrive,'groups')
        $cache=[IO.Path]::Combine($root,'cache')
        $report=[IO.Path]::Combine($root,'report.json')
        $argsForTest=@('-Kind','script-tests','-ContextJson','{}','-MatrixJson','{"workers":0}','-Job','auto','-CacheDirectory',$cache,'-Subject','all','-ReuseDirectory',([IO.Path]::Combine($root,'reuse')))
        $head=& $git @('rev-parse','HEAD')
        $initial=& $invoke ($argsForTest+@('-Action','Use','-Revision',$head))
        $initial.ExitCode|Should -Be 0 -Because $initial.Text
        $inventory=[IO.File]::ReadAllText($initial.Outputs['coverage_plan'])|ConvertFrom-Json
        $kept='unit/lib/EnvFile.Tests.ps1'
        $dynamic='unit/lib/CiPlanResults.Tests.ps1'
        $fresh=@($inventory.Files|Where-Object {$_ -cnotin @($kept,$dynamic)})
        $proof=@{State='Success';Partial=$false;Incomplete=$false;Coverage=@{Met=$true};Failures=@()
            Cases=@(foreach($file in $inventory.Files){@{File=([IO.Path]::Combine($workspace,'test','scripts',$file));Result='Passed'}})
            CoverageGroups=@(@{Files=@($kept);Executed=@('a')},@{Files=@($dynamic);Executed=@('lib\Gallery.psm1:1:2:1:8')},@{Files=$fresh;Executed=@('b')})}
        $null=New-QuietTestFile $report (ConvertTo-Json $proof -Depth 6)
        $save=& $invoke ($argsForTest+@('-Action','Save','-ReportPath',$report,'-RunId','84','-RunAttempt','1','-Revision',$head))
        $save.ExitCode|Should -Be 0 -Because $save.Text
        $change=& $commit 'test/scripts/unit/lib/Gallery.Tests.ps1' '# changed gallery test'
        $plan=& $invoke ($argsForTest+@('-Action','Use','-Revision',$change))
        $plan.ExitCode|Should -Be 0 -Because $plan.Text
        $plan.Outputs['reused_count']|Should -BeExactly '2' -Because $plan.Text
        $plan.Outputs['run_count']|Should -BeExactly ([string]$fresh.Count)
        $saved=[IO.File]::ReadAllText($plan.Outputs['coverage_plan'])|ConvertFrom-Json
        $saved.Groups.Count|Should -Be 2
        $saved.Groups[0].Files|Should -Be @($kept)
        $saved.Groups[0].Executed|Should -Be @('a')
        $proof.Partial=$true
        $proof.ReusedGroups=2
        $proof.Cases=@(foreach($file in $fresh){@{File=([IO.Path]::Combine($workspace,'test','scripts',$file));Result='Passed'}})
        $null=New-QuietTestFile $report (ConvertTo-Json $proof -Depth 6)
        $merged=& $invoke ($argsForTest+@('-Action','Save','-ReportPath',$report,'-RunId','85','-RunAttempt','1','-Revision',$change))
        $merged.ExitCode|Should -Be 0 -Because $merged.Text
        $again=& $invoke ($argsForTest+@('-Action','Use','-Revision',$change))
        $again.Outputs['reused']|Should -BeExactly 'true' -Because $again.Text
        $receipt=[IO.File]::ReadAllText([IO.Path]::Combine($root,'reuse','auto.json'))|ConvertFrom-Json
        ($receipt.Results|Where-Object Subject -CEQ $kept).RunId|Should -BeExactly '84'
        ($receipt.Results|Where-Object Subject -CEQ 'unit/lib/Gallery.Tests.ps1').RunId|Should -BeExactly '85'
        $source='scripts/lib/Gallery.psm1'
        $edit=& $commit $source ([IO.File]::ReadAllText([IO.Path]::Combine($workspace,$source))+"`n# changed library`n")
        $after=& $invoke ($argsForTest+@('-Action','Use','-Revision',$edit))
        $after.ExitCode|Should -Be 0 -Because $after.Text
        $after.Outputs['reused_count']|Should -BeExactly '1' -Because $after.Text
        ($after.Outputs['run']|ConvertFrom-Json)|Should -Contain $dynamic
        @(([IO.File]::ReadAllText($after.Outputs['coverage_plan'])|ConvertFrom-Json).Groups).Count|Should -Be 1
        # An entry script is not measured: no recorded command can show which process ran it, so every file is measured.
        $unmeasured='scripts/Invoke-CiResultCache.ps1'
        $scriptEdit=& $commit $unmeasured ([IO.File]::ReadAllText([IO.Path]::Combine($workspace,$unmeasured))+"`n# changed entry script`n")
        $whole=& $invoke ($argsForTest+@('-Action','Use','-Revision',$scriptEdit))
        $whole.ExitCode|Should -Be 0 -Because $whole.Text
        $whole.Outputs['reused_count']|Should -BeExactly '0' -Because $whole.Text
        $whole.Outputs['tests']|Should -BeExactly 'all'
        $whole.Text|Should -BeLike "*every file is measured (CoverageGroupsUnavailable: CiCoverageSharedInputChanged: $unmeasured)*"
        $everyFile=[IO.File]::ReadAllText($whole.Outputs['coverage_plan'])|ConvertFrom-Json
        @($everyFile.Groups).Count|Should -Be 0
        $everyFile.Files.Count|Should -Be $inventory.Files.Count
    }

    It 'restores engine points with their origin and refuses a damaged host measurement' {
        $root=[IO.Path]::Combine($TestDrive,'host-coverage')
        $cache=[IO.Path]::Combine($root,'cache')
        $measured=[IO.Path]::Combine($root,'measured')
        $head=& $git @('rev-parse','HEAD')
        $options=@('-Kind','engine-coverage','-ContextJson','{}','-Job','host','-CacheDirectory',$cache,'-Subject','["Core"]','-ReuseDirectory',([IO.Path]::Combine($root,'reuse')))
        $proof=@{Revision=$head;Host=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier;Coverage=@{Outcome='Success';Points='coverage/points.json';Cobertura='old';Json='old'}}
        $null=New-QuietTestFile ([IO.Path]::Combine($measured,'engine-qualification.json')) (ConvertTo-Json $proof)
        $null=New-QuietTestFile ([IO.Path]::Combine($measured,'coverage','points.json')) '{"SchemaVersion":1}'
        $save=& $invoke ($options+@('-Action','Save','-Revision',$head,'-RunId','89','-RunAttempt','1','-EvidenceDirectory',$measured))
        $save.ExitCode|Should -Be 0 -Because $save.Text
        $docs=& $commit 'docs/engine-coverage-fixture.md' 'outside Core'
        $restored=[IO.Path]::Combine($root,'restored')
        $use=$options+@('-Action','Use','-Revision',$docs,'-EvidenceDirectory',$restored)
        $hit=& $invoke $use
        $hit.Outputs['reused']|Should -BeExactly 'true' -Because $hit.Text
        $merged=[IO.File]::ReadAllText([IO.Path]::Combine($restored,'engine-qualification.json'))|ConvertFrom-Json
        $merged.Revision|Should -BeExactly $docs
        $merged.Reused.Revision|Should -BeExactly $head
        $merged.Reused.RunId|Should -BeExactly '89'
        $null=New-QuietTestFile ([IO.Path]::Combine($cache,'evidence','coverage','points.json')) 'damaged'
        (& $invoke $use).Outputs['reused']|Should -BeExactly 'false'
    }

    It 'reuses a script mutation batch with its report as a whole, until a change reaches one of its modules' {
        $root=[IO.Path]::Combine($TestDrive,'mutation')
        $cache=[IO.Path]::Combine($root,'cache');$evidence=[IO.Path]::Combine($root,'batch-03')
        $batch={param([string]$Action,[string]$Reuse,[string]$Evidence,[string]$Revision,[string]$Subject='["CiImpact","CiResultReuse"]',[string[]]$Extra=@())
            @('-Action',$Action,'-Kind','script-mutation','-ContextJson','{"job":"script-mutation","batch":"batch-03","parallel":true}','-Job','script-mutation-batch-03','-Subject',$Subject,
                '-CacheDirectory',$cache,'-ReuseDirectory',([IO.Path]::Combine($root,$Reuse)),'-EvidenceDirectory',$Evidence,'-Revision',$Revision)+$Extra
        }
        $head=& $git @('rev-parse','HEAD')
        # The workflow passes the pretty-printed list of toJson.
        $first=& $invoke (& $batch 'Use' 'reuse-1' ([IO.Path]::Combine($root,'restored-1')) $head "[`n  `"CiImpact`",`n  `"CiResultReuse`"`n]")
        $first.ExitCode|Should -Be 0 -Because $first.Text
        $first.Outputs['reused']|Should -BeExactly 'false'
        $first.Outputs['tests']|Should -BeExactly '["CiImpact","CiResultReuse"]'
        $first.Text|Should -BeLike '*(NoPreviousResult)*'

        $null=New-QuietTestFile -Path ([IO.Path]::Combine($evidence,'result.json')) -Text '{"Passed":true}'
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($evidence,'report.md')) -Text 'batch-03'
        $saved=& $invoke (& $batch 'Save' 'reuse-1' $evidence $head -Extra @('-RunId','70','-RunAttempt','2'))
        $saved.ExitCode|Should -Be 0 -Because $saved.Text
        $saved.Outputs['saved']|Should -BeExactly 'true'
        $recorded=[IO.File]::ReadAllText([IO.Path]::Combine($cache,'entry.json'))|ConvertFrom-Json
        $recorded.Kind|Should -BeExactly 'script-mutation'
        $recorded.Context.batch|Should -BeExactly 'batch-03'
        @($recorded.Results|ForEach-Object {$_.Subject})|Should -BeExactly @('CiImpact','CiResultReuse')
        [IO.File]::Exists([IO.Path]::Combine($cache,'evidence','result.json'))|Should -BeTrue

        $docs=& $commit 'docs/result-cache-probe-mutation.md' 'A change no mutation target reads.'
        $rows='[{"name":"batch-03","os":"ubuntu","targets":["CiImpact","CiResultReuse"]},{"name":"batch-04","os":"ubuntu","targets":["Gallery"]},{"name":"windows-01","os":"windows","targets":["Common"]}]'
        $prefilter=@('-Action','Plan','-Kind','script-mutation','-ContextJson','{"job":"script-mutation","parallel":true}','-Job','ubuntu','-Subject',$rows,'-CacheDirectory',$evidence,'-EvidenceDirectory',($root+'-matrix'),'-ReuseDirectory',($root+'-receipts'),'-Revision',$docs)
        $planned=& $invoke $prefilter
        $planned.ExitCode|Should -Be 0 -Because $planned.Text
        $planned.Outputs['reused_count']|Should -BeExactly '1'
        ($planned.Outputs['pending_Linux']|ConvertFrom-Json).name|Should -BeExactly 'batch-04'
        [IO.File]::Exists([IO.Path]::Combine($root+'-matrix','batch-03','result.json'))|Should -BeTrue
        $other=$runner.Clone();$other.ImageVersion='new'
        (& $invoke $prefilter $other).Outputs['reused_count']|Should -BeExactly '0'
        $restored=[IO.Path]::Combine($root,'restored-2')
        $again=& $invoke (& $batch 'Use' 'reuse-2' $restored $docs)
        $again.ExitCode|Should -Be 0 -Because $again.Text
        $again.Outputs['reused']|Should -BeExactly 'true'
        $again.Outputs['run']|Should -BeExactly '[]'
        $again.Outputs['reused_count']|Should -BeExactly '2'
        [IO.File]::ReadAllText([IO.Path]::Combine($restored,'result.json'))|Should -BeExactly '{"Passed":true}'
        [IO.File]::ReadAllText([IO.Path]::Combine($restored,'report.md'))|Should -BeExactly 'batch-03'
        $receipt=[IO.File]::ReadAllText([IO.Path]::Combine($root,'reuse-2','script-mutation-batch-03.json'))|ConvertFrom-Json
        $receipt.Kind|Should -BeExactly 'script-mutation'
        $receipt.Results[0].Revision|Should -BeExactly $head
        $receipt.Results[0].RunId|Should -BeExactly '70'
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($cache,'evidence','result.json')) -Text '{}'
        $invalid=& $invoke (& $batch 'Use' 'reuse-damaged' $restored $docs)
        $invalid.ExitCode|Should -Be 0 -Because $invalid.Text
        $invalid.Outputs['reused']|Should -BeExactly 'false'
        $receipt.Results[0].RunAttempt|Should -BeExactly '2'

        # A batch of other modules has another report: the one recorded here judges CiResultReuse too.
        $smaller=& $invoke (& $batch 'Use' 'reuse-3' ([IO.Path]::Combine($root,'restored-3')) $docs '["CiImpact"]')
        $smaller.Outputs['reused']|Should -BeExactly 'false'
        $smaller.Outputs['run']|Should -BeExactly '["CiImpact"]'
        $smaller.Text|Should -BeLike '*(RunsWhole)*'
        [IO.Directory]::Exists([IO.Path]::Combine($root,'restored-3'))|Should -BeFalse

        $changed=& $commit 'test/scripts/unit/lib/CiResultReuse.Tests.ps1' '# A changed unit test of one module of the batch.'
        $reached=& $invoke (& $batch 'Use' 'reuse-4' ([IO.Path]::Combine($root,'restored-4')) $changed)
        $reached.ExitCode|Should -Be 0 -Because $reached.Text
        $reached.Outputs['reused']|Should -BeExactly 'false'
        $reached.Outputs['run']|Should -BeExactly '["CiImpact","CiResultReuse"]' -Because 'one report judges both modules'
        $reached.Outputs['reused_count']|Should -BeExactly '0'
        $reached.Text|Should -BeLike '*(RunsWhole)*'
        [IO.Directory]::Exists([IO.Path]::Combine($root,'restored-4'))|Should -BeFalse
        [IO.Directory]::Exists([IO.Path]::Combine($root,'reuse-4'))|Should -BeFalse
    }
}
