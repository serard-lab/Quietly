#requires -Version 7.7
Set-StrictMode -Version Latest
# New-CoreEvidenceBundle.ps1 on synthetic report trees: what it copies byte for byte, what it leaves out, the profiling
# it accepts, and the gaps and failures it records. The bundle then feeds New-CorePerformanceReport.ps1.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $scripts=Get-QuietTestScriptsRoot
    $builder=[IO.Path]::Combine($scripts,'New-CoreEvidenceBundle.ps1')
    $renderer=[IO.Path]::Combine($scripts,'New-CorePerformanceReport.ps1')
    $revision='a'*40
    $utf8=[Text.UTF8Encoding]::new($false)
    $writeJson={param([string]$Path,$Value) $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path));[IO.File]::WriteAllText($Path,($Value|ConvertTo-Json -Depth 8),$utf8)}
    # One successful in-process profile: its trace, the speedscopes and the line evidence, under <Root>/<Prefix>profiling.
    $addProfile={
        param([string]$Root,[string]$Prefix='',[byte[]]$Trace=[Text.Encoding]::UTF8.GetBytes('synthetic trace'),[string]$Mode='InProcess',[int]$Collectors=1)
        $profiling=[IO.Path]::Combine($Root,$Prefix+'profiling')
        $null=[IO.Directory]::CreateDirectory($profiling)
        $entries=@(foreach($number in 1..$Collectors){
            $name="synthetic-$number.nettrace"
            [IO.File]::WriteAllBytes([IO.Path]::Combine($profiling,$name),$Trace)
            & $writeJson ([IO.Path]::Combine($profiling,"$name.speedscope.json")) @{SyntheticIntegrityFixture=$true}
            @{Trace=$name;Speedscope="$name.speedscope.json";SHA256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Trace))}
        })
        foreach($name in 'powershell-lines.json','powershell.speedscope.json'){& $writeJson ([IO.Path]::Combine($profiling,$name)) @{SyntheticIntegrityFixture=$true}}
        & $writeJson ([IO.Path]::Combine($profiling,'summary.json')) @{State='Success';ProfilerVersion='4.3.0';ClrProfilerVersion='10.0.750501';TargetIdentity=@{EngineMode=$Mode};Collectors=$entries}
        $profiling
    }
    $newReports={
        param([byte[]]$Trace=[Text.Encoding]::UTF8.GetBytes('synthetic trace'))
        $root=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'),'reports')
        $null=& $addProfile $root '' $Trace
        & $writeJson ([IO.Path]::Combine($root,'summary.json')) @{State=@{State='Success';Platform='synthetic-rid';Passed=1;Failed=0};Suites=@();Profiling=$null;EngineIdentity=@{Mode='InProcess'};PowerShellVersion='synthetic';HostRuntime='synthetic'}
        $root
    }
    $bundle={
        param([string]$Reports,[string]$Output,[string[]]$Extra=@(),[hashtable]$Environment=@{})
        $Environment.NO_COLOR='1'
        Invoke-QuietTestScript -ScriptPath $builder -ArgumentList (@('-ReportRoot',$Reports,'-OutputDirectory',$Output,'-Revision',$revision)+$Extra) -Environment $Environment -TimeoutSeconds 120
    }
    $manifestOf={param([string]$Output) [IO.File]::ReadAllText([IO.Path]::Combine($Output,'evidence-manifest.json'))|ConvertFrom-Json}
    $outputOf={param([string]$Reports,[string]$Name='bundle') [IO.Path]::Combine([IO.Path]::GetDirectoryName($Reports),$Name)}
}

Describe 'New-CoreEvidenceBundle.ps1' {
    It 'copies the bounded report types byte for byte, with literal names and owned hidden evidence' {
        $bytes=[byte[]]::new(4096);[Random]::new(73597).NextBytes($bytes)
        $reports=& $newReports $bytes
        $literal=@('[Content_Types].xml','nested [é]/[Content_Types].xml','.quietcli-evidence/owned/manifest.json','logs/run.log','notes.txt','table.csv')
        foreach($name in $literal){$path=[IO.Path]::Combine($reports,$name);$null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path));[IO.File]::WriteAllBytes($path,$bytes)}
        $output=& $outputOf $reports
        $result=& $bundle $reports $output @('-RequireProfiling') @{GITHUB_REPOSITORY='fixture/repo';GITHUB_RUN_ID='42';GITHUB_RUN_ATTEMPT='2'}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        [Convert]::ToHexString([IO.File]::ReadAllBytes([IO.Path]::Combine($output,'profiling','synthetic-1.nettrace')))|Should -BeExactly ([Convert]::ToHexString($bytes))
        $manifest=& $manifestOf $output
        @($manifest.EvidenceGaps).Count|Should -Be 0
        $manifest.SuccessfulProfilingReports|Should -Be 1
        $manifest.Revision|Should -BeExactly $revision
        $manifest.Repository|Should -BeExactly 'fixture/repo'
        $manifest.RunId|Should -BeExactly '42'
        $manifest.RunAttempt|Should -BeExactly '2'
        foreach($name in $literal){
            $entry=@($manifest.Files|Where-Object Path -CEQ $name)
            $entry.Count|Should -Be 1 -Because $name
            $entry[0].Bytes|Should -Be $bytes.Length
            $entry[0].SHA256|Should -BeExactly ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)))
        }
        foreach($file in $manifest.Files){(Get-FileHash -LiteralPath ([IO.Path]::Combine($output,$file.Path)) -Algorithm SHA256).Hash|Should -BeExactly $file.SHA256}
    }

    It 'leaves out <Label>' -ForEach @(
        @{Label='a staged workspace';Path='workspace/excluded.json'}
        @{Label='Git internals';Path='.git/config.json'}
        @{Label='profiler tools';Path='.profilers/tool.json'}
        @{Label='build outputs';Path='bin/out.json'}
        @{Label='intermediate outputs';Path='obj/project.assets.json'}
        @{Label='libraries';Path='lib/module.json'}
        @{Label='a binary';Path='native/engine.dll'}
        @{Label='a Markdown page';Path='README.md'}
    ) {
        $reports=& $newReports
        $null=New-QuietTestFile ([IO.Path]::Combine($reports,$Path)) '{"Sentinel":true}'
        $output=& $outputOf $reports
        (& $bundle $reports $output).ExitCode|Should -Be 0
        [IO.File]::Exists([IO.Path]::Combine($output,$Path))|Should -BeFalse
        @((& $manifestOf $output).Files.Path)|Should -Not -Contain $Path
    }

    It 'accepts the profile of a container guest and of an isolated host with two collectors' {
        $reports=& $newReports
        $null=& $addProfile $reports 'job-1/guest/' ([Text.Encoding]::UTF8.GetBytes('guest')) 'Process' 2
        $output=& $outputOf $reports
        (& $bundle $reports $output @('-RequireProfiling')).ExitCode|Should -Be 0
        (& $manifestOf $output).SuccessfulProfilingReports|Should -Be 2
    }

    It 'records <Label> as a gap and fails a run that requires profiling' -ForEach @(
        @{Label='a modified trace';Damage={param($p) $f=[IO.Path]::Combine($p,'synthetic-1.nettrace');$b=[IO.File]::ReadAllBytes($f);$b[0]=$b[0] -bxor 255;[IO.File]::WriteAllBytes($f,$b)}}
        @{Label='a missing trace';Damage={param($p) [IO.File]::Delete([IO.Path]::Combine($p,'synthetic-1.nettrace'))}}
        @{Label='a missing collector speedscope';Damage={param($p) [IO.File]::Delete([IO.Path]::Combine($p,'synthetic-1.nettrace.speedscope.json'))}}
        @{Label='missing line evidence';Damage={param($p) [IO.File]::Delete([IO.Path]::Combine($p,'powershell-lines.json'))}}
        @{Label='a missing PowerShell speedscope';Damage={param($p) [IO.File]::Delete([IO.Path]::Combine($p,'powershell.speedscope.json'))}}
        @{Label='another profiler version';Damage={param($p) $s=[IO.File]::ReadAllText([IO.Path]::Combine($p,'summary.json'))|ConvertFrom-Json;$s.ProfilerVersion='4.2.0';[IO.File]::WriteAllText([IO.Path]::Combine($p,'summary.json'),($s|ConvertTo-Json -Depth 8))}}
        @{Label='an isolated host with one collector';Damage={param($p) $s=[IO.File]::ReadAllText([IO.Path]::Combine($p,'summary.json'))|ConvertFrom-Json;$s.TargetIdentity.EngineMode='Process';[IO.File]::WriteAllText([IO.Path]::Combine($p,'summary.json'),($s|ConvertTo-Json -Depth 8))}}
        @{Label='a declared workload trace that is missing';Damage={param($p) [IO.File]::WriteAllText([IO.Path]::Combine($p,'powershell-lines.json'),'{"Workloads":[{"Speedscope":"status.speedscope.json"}]}')}}
        @{Label='a declared workload trace outside its directory';Damage={param($p) $null=New-QuietTestFile ([IO.Path]::Combine($p,'sub','w.speedscope.json')) '{}';[IO.File]::WriteAllText([IO.Path]::Combine($p,'powershell-lines.json'),'{"Workloads":[{"Speedscope":"sub/w.speedscope.json"}]}')}}
        @{Label='unreadable line evidence';Damage={param($p) [IO.File]::WriteAllText([IO.Path]::Combine($p,'powershell-lines.json'),'{')}}
    ) {
        $reports=& $newReports
        & $Damage ([IO.Path]::Combine($reports,'profiling'))
        $output=& $outputOf $reports
        $result=& $bundle $reports $output @('-RequireProfiling')
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'MandatoryProfilingEvidenceMissing'
        $manifest=& $manifestOf $output
        $manifest.SuccessfulProfilingReports|Should -Be 0
        @($manifest.EvidenceGaps)|Should -Contain 'Incomplete or modified profiling artifacts: profiling/summary.json'.Replace('/',[IO.Path]::DirectorySeparatorChar)
        @($manifest.EvidenceGaps)|Should -Contain 'No successful mandatory PowerShell/CLR profiling report.'
    }

    It 'accepts declared workload traces in place of the legacy one' {
        $reports=& $newReports
        $profiling=[IO.Path]::Combine($reports,'profiling')
        [IO.File]::Delete([IO.Path]::Combine($profiling,'powershell.speedscope.json'))
        $null=New-QuietTestFile ([IO.Path]::Combine($profiling,'status.speedscope.json')) '{}'
        [IO.File]::WriteAllText([IO.Path]::Combine($profiling,'powershell-lines.json'),'{"Workloads":[{"Speedscope":"status.speedscope.json"},null]}')
        $output=& $outputOf $reports
        (& $bundle $reports $output @('-RequireProfiling')).ExitCode|Should -Be 0
        (& $manifestOf $output).SuccessfulProfilingReports|Should -Be 1
    }

    It 'ignores a failed profile and records the missing mandatory one only when asked' {
        $reports=& $newReports
        $summary=[IO.Path]::Combine($reports,'profiling','summary.json')
        & $writeJson $summary @{State='Failed'}
        $output=& $outputOf $reports
        (& $bundle $reports $output).ExitCode|Should -Be 0
        @((& $manifestOf $output).EvidenceGaps).Count|Should -Be 0
        $required=& $bundle $reports (& $outputOf $reports 'required') @('-RequireProfiling')
        $required.ExitCode|Should -Not -Be 0
        @((& $manifestOf (& $outputOf $reports 'required')).EvidenceGaps)|Should -Be @('No successful mandatory PowerShell/CLR profiling report.')
    }

    It 'records a missing report directory' {
        $reports=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'),'never-created')
        $output=& $outputOf $reports
        (& $bundle $reports $output).ExitCode|Should -Be 0
        @((& $manifestOf $output).EvidenceGaps)|Should -Be @('No report directory was produced; inspect preceding failed CI steps.')
    }

    It 'rejects a linked directory, keeps the partial manifest and never follows the link' {
        $reports=& $newReports
        $outside=[IO.Path]::Combine([IO.Path]::GetDirectoryName($reports),'outside')
        $null=New-QuietTestFile ([IO.Path]::Combine($outside,'secret.json')) '{"MustNotBeCollected":true}'
        $link=[IO.Path]::Combine($reports,'unsafe-link')
        $null=New-Item -ItemType $(if($IsWindows){'Junction'}else{'SymbolicLink'}) -Path $link -Target $outside
        try{
            $output=& $outputOf $reports
            $result=& $bundle $reports $output
            $result.ExitCode|Should -Not -Be 0
            ($result.Output+$result.Error)|Should -Match 'EvidenceCollectionIncomplete'
            $manifest=& $manifestOf $output
            @($manifest.EvidenceGaps)|Should -Contain 'EvidenceSourceLinkRejected: unsafe-link'
            @($manifest.Files.Path)|Should -Contain 'summary.json'
            [IO.File]::Exists([IO.Path]::Combine($output,'unsafe-link','secret.json'))|Should -BeFalse
        }finally{[IO.Directory]::Delete($link)}
    }

    It 'refuses a destination inside the reports' {
        $reports=& $newReports
        $result=& $bundle $reports ([IO.Path]::Combine($reports,'nested-output'))
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'EvidenceDestinationMustBeOutsideReports'
        [IO.Directory]::Exists([IO.Path]::Combine($reports,'nested-output'))|Should -BeFalse
    }

    It 'writes nothing with WhatIf' {
        $reports=& $newReports
        $output=& $outputOf $reports
        (& $bundle $reports $output @('-WhatIf')).ExitCode|Should -Be 0
        [IO.Directory]::Exists($output)|Should -BeFalse
    }

    It 'gives the performance report a bundle it reads as complete, and a published failure when a report is missing' {
        $reports=& $newReports
        $output=& $outputOf $reports
        (& $bundle $reports $output @('-RequireProfiling')).ExitCode|Should -Be 0
        $result=Invoke-QuietTestScript -ScriptPath $renderer -ArgumentList @('-EvidenceRoot',$output,'-OutputDirectory',$output,'-Revision',$revision,'-ExpectedReports','1','-Suite','Git') -Environment @{NO_COLOR='1'} -TimeoutSeconds 120
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $markdown=[IO.File]::ReadAllText([IO.Path]::Combine($output,'PERFORMANCES_RESULTS.md'))
        foreach($needle in 'COMPLETE','synthetic-rid','Git-only'){$markdown|Should -Match ([regex]::Escape($needle))}
        $html=[IO.Path]::Combine($output,'PERFORMANCES_RESULTS.html')
        [IO.File]::ReadAllText($html)|Should -Match 'Content-Security-Policy'
        @((& $manifestOf $output).Files|Where-Object Path -CEQ 'PERFORMANCES_RESULTS.html'|ForEach-Object {$_.SHA256})|Should -Be @((Get-FileHash -LiteralPath $html).Hash)
        $missing=[IO.Path]::Combine([IO.Path]::GetDirectoryName($reports),'missing-report')
        $failed=Invoke-QuietTestScript -ScriptPath $renderer -ArgumentList @('-EvidenceRoot',$output,'-OutputDirectory',$missing,'-Revision',$revision,'-ExpectedReports','2','-Suite','Git') -Environment @{NO_COLOR='1'} -TimeoutSeconds 120
        $failed.ExitCode|Should -Not -Be 0
        ($failed.Output+$failed.Error)|Should -Match 'PerformanceReportEvidenceIncomplete'
        foreach($name in 'PERFORMANCES_RESULTS.md','PERFORMANCES_RESULTS.html'){[IO.File]::Exists([IO.Path]::Combine($missing,$name))|Should -BeTrue}
    }
}
