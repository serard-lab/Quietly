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

    It 'records the script test files that ran green and runs only the others of a selection, never of a coverage run' {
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
        $coverage.Outputs['tests']|Should -BeExactly 'all'
        $coverage.Outputs['run_count']|Should -BeExactly $first.Outputs['run_count']
        $coverage.Text|Should -BeLike '*(CoverageRun)*'
        [IO.File]::Exists([IO.Path]::Combine($reuse,'script-tests-ubuntu.json'))|Should -BeFalse
        $again=& $invoke (& $tests 'Use' '["unit/lib/CiResultReuse.Tests.ps1","unit/lib/CiImpact.Tests.ps1"]')
        $again.ExitCode|Should -Be 0 -Because $again.Text
        $again.Outputs['reused']|Should -BeExactly 'false'
        $again.Outputs['reused_count']|Should -BeExactly '1'
        $again.Outputs['tests']|Should -BeExactly '["unit/lib/CiImpact.Tests.ps1"]'
        $again.Outputs['run_count']|Should -BeExactly '1'
    }
}
