#requires -Version 7.7
Set-StrictMode -Version Latest
# Renders a synthetic three-environment bundle in-process and checks what a reader sees in MD, HTML and JSON.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name Common
    $null=Import-QuietTestLibrary -Name New-CorePerformanceReport
    $scripts=Get-QuietTestScriptsRoot
    $revision='d'*40
    # Explicitly synthetic: two runtime groups (musl on 7.7.1/.NET 11.0.1, the others on 7.7.0/.NET 11.0.0), so the runtime note names both.
    $targets=@(@('linux-musl-x64','7.7.1','InProcess','11.0.1'),@('linux-x64','7.7.0','InProcess','11.0.0'),@('win-x64','7.7.0','Process','11.0.0'))
    $newBundle={param([string]$Root,[scriptblock]$Edit={param($Index,$Summary,$Lines)})
        $random=[Random]::new(7)
        $n={param([double]$Base,[double]$Spread)[Math]::Round($Base+$random.NextDouble()*$Spread,3)}
        $inputRoot=[IO.Path]::Combine($Root,'input');$index=0
        foreach($target in $targets){
            $profiles=[IO.Path]::Combine($inputRoot,'job-'+$index,'profiling')
            [void][IO.Directory]::CreateDirectory($profiles)
            $bytes=[Text.Encoding]::UTF8.GetBytes('Explicit synthetic trace fixture '+$index)
            [IO.File]::WriteAllBytes([IO.Path]::Combine($profiles,'s.nettrace'),$bytes)
            Write-WorkspaceJson ([IO.Path]::Combine($profiles,'s.nettrace.speedscope.json')) @{SyntheticIntegrityFixture=$true}
            $collectors=@(foreach($number in 1..$(if($target[2] -ceq 'Process'){2}else{1})){@{TargetProcessId=100+$index*2+$number;Trace='s.nettrace';Speedscope='s.nettrace.speedscope.json';TraceBytes=$bytes.Length;SHA256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes));ObservedFrameNames=[ordered]@{CoreCSharp=3;OtherOrUnresolved=1}}})
            $profiling=@{SyntheticIntegrityFixture=$true;State='Success';ProfilerVersion='4.3.0';ClrProfilerVersion='10.0.750501';TargetIdentity=@{EngineMode=$target[2]};Collectors=$collectors}
            Write-WorkspaceJson ([IO.Path]::Combine($profiles,'summary.json')) $profiling
            $profiled=@(foreach($name in 'GitTransport','Framing','Metadata','Events'){
                Write-WorkspaceJson ([IO.Path]::Combine($profiles,'powershell.'+$name+'.speedscope.json')) @{SyntheticIntegrityFixture=$true}
                @{Name=$name;Scope='synthetic';Iterations=6;Speedscope='powershell.'+$name+'.speedscope.json';SamplesMs=@(1..6|ForEach-Object {& $n (20*$index+30) 15})}
            })
            $lines=@{SyntheticIntegrityFixture=$true;Instrumented=$true;Workloads=$profiled;Lines=@(
                @{Workload='Events';Category='CorePowerShellFacade';Path='synthetic<script>alert(1)</script>.ps1';Line=3;Hits=4;SelfMs=1.5;InclusiveMs=3}
                @{Workload='GitTransport';Category='UserCallbacksAndWorkload';Path='synthetic-workload.ps1';Line=9;Hits=8;SelfMs=0.75;InclusiveMs=1}
            )}
            $scenarios=@(foreach($s in 1..8){@{Name="S$s";Human=@{Samples=@(
                @{Kind='FirstCallWithColdEngine';InvocationMs=(& $n 90 40);ExecutionMs=(& $n 70 10);ReferenceMs=2;CallbackMs=1}
                @{Kind='WarmEngine';InvocationMs=(& $n 12 6);ExecutionMs=(& $n 9 3);ReferenceMs=2;CallbackMs=(& $n 0.4 0.3)}
                @{Kind='WarmEngine';InvocationMs=(& $n 12 6);ExecutionMs=(& $n 9 3);ReferenceMs=2;CallbackMs=(& $n 0.4 0.3)}
            )};Samples=@(1,2)}})
            $performance=@(
                @{Kind='FreshProcessStartup';Iterations=7;Samples=@(foreach($telemetry in @($false,$true)){foreach($timers in @($false,$true)){foreach($repeat in 1..7){
                    @{MeasurePhases=$timers;TelemetryEnabled=$telemetry;ImportMs=150;Calls=@(foreach($call in 0..3){
                        @{Stage=$(if($call){'WarmCall'}else{'FirstCall'});InvocationMs=20;ResultConstructionMs=1;MetadataProjectionMs=$(if($telemetry){1});SaveRoundTripMs=$(if($telemetry){8});QueueWaitMs=$(if($telemetry){2});WriteGateWaitMs=$(if($telemetry){0.5});ValidationMs=$(if($telemetry){1});WriterPreparationMs=$(if($telemetry){0.2});SqliteWriteMs=$(if($telemetry){3})}
                    })}
                }}})}
                @{Kind='FreshSessionImport';Samples=@(1..7|ForEach-Object {@{Mode='Import';ElapsedMs=(& $n 400 120)};@{Mode='Baseline';ElapsedMs=(& $n 250 40)}});Pairs=@(1..7|ForEach-Object {@{ElapsedMs=(& $n 150 60)}});Statistics=@{ElapsedMs=@{Import=@{Count=7;Median=450;P95=510;Max=510}};AllocatedBytes=@{PairedDelta=@{Median=4MB}}}}
                @{Kind='EngineStartup';Mode=$target[2];ElapsedMs=(& $n 60 10)}
                @(1..3|ForEach-Object {@{Kind='EngineTransport';Mode=$target[2];ElapsedMs=(& $n 180 40)}})
                @(foreach($implementation in 'PowerShell','CSharp'){foreach($width in 64,8192){1..3|ForEach-Object {@{Kind='RecordFraming';Implementation=$implementation;RecordWidth=$width;ElapsedMs=(& $n $(if($implementation -eq 'CSharp'){3}else{40}) 5)}}}})
                @(foreach($listeners in 0,1,4){foreach($collect in $false,$true){1..3|ForEach-Object {@{Kind='EventEmission';Listeners=$listeners;CollectEvents=$collect;Events=512;EmitMs=(& $n (2+$listeners*1.5+[int]$collect) 1)}}}})
            )
            $summary=@{SyntheticIntegrityFixture=$true;State=@{State='Success';Platform=$target[0];Passed=5;Failed=0};Suites=@(@{Project='Quietly';Performance=$performance;Integration=@(@{Kind='ControlledGitStatus';Scenarios=$scenarios})});Profiling=$profiling;EngineIdentity=@{Mode=$target[2]};PowerShellVersion=$target[1];HostRuntime=$target[3]}
            & $Edit $index $summary $lines
            Write-WorkspaceJson ([IO.Path]::Combine($profiles,'powershell-lines.json')) $lines
            Write-WorkspaceJson ([IO.Path]::Combine($inputRoot,'job-'+$index,'summary.json')) $summary
            $index++
        }
        $bundle=[IO.Path]::Combine($Root,'bundle')
        $null=& ([IO.Path]::Combine($scripts,'New-CoreEvidenceBundle.ps1')) -ReportRoot $inputRoot -OutputDirectory $bundle -Revision $revision -RequireProfiling -Confirm:$false
        $bundle
    }
    $render={param([string]$Bundle,[string]$Output,[string]$Suite='All',[int]$Expected=3)
        try { Invoke-QuietScriptNewCorePerformanceReport -EvidenceRoot $Bundle -OutputDirectory $Output -Revision $revision -ExpectedReports $Expected -Suite $Suite -Confirm:$false } catch { $diagnostic=[IO.Path]::Combine($Output,'PERFORMANCES_RESULTS.json'); if(Test-Path -LiteralPath $diagnostic){Write-Host ((Get-Content -LiteralPath $diagnostic -Raw -Encoding utf8|ConvertFrom-Json).EvidenceGaps -join '; ')}; throw }
    }
    $readText={param([string]$Path)[IO.File]::ReadAllText($Path,[Text.UTF8Encoding]::new($false))}
    $fingerprint={param([string]$Path)
        $text=(& $readText $Path) -replace 'Generated: [^ ]+\.','Generated: -.'
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.UTF8Encoding]::new($false).GetBytes($text)))
    }
    $script:call={param([string]$Name,[hashtable]$Arguments=@{}) & (Get-Module New-CorePerformanceReport) {param($n,$a) & $n @a} $Name $Arguments}
}

# Runs first on purpose: it checks the written records directly, with the JSON writer replaced by a double, so a
# broken record fails here in milliseconds instead of being serialized (a script block expands without bound).
Describe 'Report record writers' {
    BeforeEach {
        $script:written=@{}
        Mock Write-WorkspaceJson -ModuleName New-CorePerformanceReport {$script:written[[IO.Path]::GetFileName($Path)]=$Value}
    }

    It 'names the missing profiling according to the selected suite' {
        $summary=[pscustomobject]@{State=[pscustomobject]@{Platform='linux-x64';State='Success';Passed=1;Failed=0};PowerShellVersion='7.7.0';HostRuntime='11.0.0'}
        (& $script:call 'New-QuietPerformanceRow' @{Summary=$summary;Suite='Git'}).Profiling|Should -BeExactly 'Outside selected scope'
        (& $script:call 'New-QuietPerformanceRow' @{Summary=$summary;Suite='All'}).Profiling|Should -BeExactly 'Missing (phase not reached)'
        # The suite name is matched exactly: only the literal Git puts profiling outside the scope.
        (& $script:call 'New-QuietPerformanceRow' @{Summary=$summary;Suite='git'}).Profiling|Should -BeExactly 'Missing (phase not reached)'
    }

    It 'fills each chart slot once and records every workload with its statistics' {
        $output=[IO.Path]::Combine($TestDrive,'record-files')
        [void][IO.Directory]::CreateDirectory($output)
        $document=[pscustomobject]@{Source="a <!--quiet-chart:1--> b`n";Charts=@([pscustomobject]@{Mermaid='zero';Svg='<svg>0</svg>'},[pscustomobject]@{Mermaid='one';Svg='<svg>1</svg>'});RuntimeNote='note'}
        $evidence=& (Get-Module New-CorePerformanceReport) {New-QuietPerformanceEvidence}
        $evidence.Workloads.Add([pscustomobject]@{Host='h';Workload='W';Measure='M';Variant='V';Phase='P';Instrumented=$true;Source='S';Limits='L';Statistics=[pscustomobject]@{Count=2;Min=1;Q1=1;Median=1.5;Q3=2;Max=2;Iqr=1;P95=2;P95IsMax=$true}})
        $paths=& $script:call 'Write-QuietPerformanceReportFiles' @{OutputDirectory=$output;Document=$document;Evidence=$evidence;Revision='r'}
        [IO.File]::ReadAllText($paths.Markdown)|Should -BeExactly "a one b`n"
        [IO.File]::ReadAllText($paths.Html)|Should -Match '<p>a <figure class="qc-figure"><svg>1</svg></figure> b</p>'
        $records=@($script:written['PERFORMANCES_RESULTS.json'].Workloads)
        $records.Count|Should -Be 1
        $records[0]|Should -BeOfType System.Collections.Specialized.OrderedDictionary
        ($records[0].Keys -join ',')|Should -BeExactly 'Host,Workload,Measure,Variant,Phase,Instrumented,Source,Limits,Count,Min,Q1,Median,Q3,Max,Iqr,P95,P95IsMax'
        $records[0].Workload,$records[0].Count,$records[0].Median,$records[0].P95IsMax|Should -Be @('W',2,1.5,$true)
    }

    # Off Windows a name may hold a backslash; the manifest paths read it as a separator, as Windows would.
    It 'reads a backslash in a Linux name as a separator, in the manifest search and the recorded source paths' -Skip:$IsWindows {
        $output=[IO.Path]::Combine($TestDrive,'backslash-manifest')
        $root=[IO.Path]::Combine($output,'in')
        $nested=[IO.Path]::Combine($root,'job\x')
        [void][IO.Directory]::CreateDirectory($nested)
        $source=[IO.Path]::Combine($nested,'evidence-manifest.json')
        [IO.File]::WriteAllText($source,'{}')
        [IO.File]::WriteAllText([IO.Path]::Combine($root,'evidence-manifest.json'),'{}')
        @(& $script:call 'Get-QuietPerformanceManifestFiles' @{EvidenceRoot=$root}|ForEach-Object {$_.Name}).Count|Should -Be 1 -Because 'job\x/evidence-manifest.json lies two levels down'
        $paths=[pscustomobject]@{Markdown=[IO.Path]::Combine($output,'PERFORMANCES_RESULTS.md');Json=[IO.Path]::Combine($output,'PERFORMANCES_RESULTS.json');Html=[IO.Path]::Combine($output,'PERFORMANCES_RESULTS.html')}
        foreach($path in $paths.Markdown,$paths.Json,$paths.Html){[IO.File]::WriteAllText($path,'x')}
        & $script:call 'Write-QuietPerformanceReportManifest' @{OutputDirectory=$output;Paths=$paths;Revision='r';EvidenceRoot=$root;Manifests=@([IO.FileInfo]::new($source))}
        @($script:written['evidence-manifest.json'].SourceManifests|ForEach-Object {$_.Path})|Should -Be @('job/x/evidence-manifest.json')
    }

    It 'records the three reports and the source manifests as data' {
        $output=[IO.Path]::Combine($TestDrive,'record-manifest')
        $sources=[IO.Path]::Combine($output,'in','job')
        [void][IO.Directory]::CreateDirectory($sources)
        $paths=[pscustomobject]@{Markdown=[IO.Path]::Combine($output,'PERFORMANCES_RESULTS.md');Json=[IO.Path]::Combine($output,'PERFORMANCES_RESULTS.json');Html=[IO.Path]::Combine($output,'PERFORMANCES_RESULTS.html')}
        foreach($path in $paths.Markdown,$paths.Json,$paths.Html){[IO.File]::WriteAllText($path,'x')}
        $source=[IO.Path]::Combine($sources,'evidence-manifest.json')
        [IO.File]::WriteAllText($source,'{}')
        & $script:call 'Write-QuietPerformanceReportManifest' @{OutputDirectory=$output;Paths=$paths;Revision='r';EvidenceRoot=[IO.Path]::Combine($output,'in');Manifests=@([IO.FileInfo]::new($source))}
        $created=$script:written['evidence-manifest.json']
        foreach($record in @($created.Files)+@($created.SourceManifests)){$record|Should -BeOfType System.Collections.Specialized.OrderedDictionary}
        @($created.Files|ForEach-Object {$_.Path})|Should -Be @('PERFORMANCES_RESULTS.md','PERFORMANCES_RESULTS.json','PERFORMANCES_RESULTS.html')
        @($created.SourceManifests|ForEach-Object {$_.Path})|Should -Be @('job/evidence-manifest.json')
        # A bundle manifest already present keeps its own entries and replaces the report entries.
        [IO.File]::WriteAllText([IO.Path]::Combine($output,'evidence-manifest.json'),'{"Files":[{"Path":"job/summary.json"},{"Path":"PERFORMANCES_RESULTS.md"}]}')
        & $script:call 'Write-QuietPerformanceReportManifest' @{OutputDirectory=$output;Paths=$paths}
        $updated=@($script:written['evidence-manifest.json'].Files)
        $updated[0]|Should -BeOfType System.Management.Automation.PSCustomObject
        @($updated|ForEach-Object {$_.Path})|Should -Be @('job/summary.json','PERFORMANCES_RESULTS.md','PERFORMANCES_RESULTS.json','PERFORMANCES_RESULTS.html')
    }
}

Describe 'Invoke-QuietScriptNewCorePerformanceReport' {
    BeforeAll {
        $root=[IO.Path]::Combine($TestDrive,'complete')
        $bundle=& $newBundle $root
        $result=& $render $bundle ([IO.Path]::Combine($root,'out'))
        $md=& $readText $result.Markdown
        $html=& $readText $result.Html
        $data=Get-Content $result.Json -Raw -Encoding utf8|ConvertFrom-Json
        $mermaidCount=([regex]::Matches($md,'(?m)^```mermaid$')).Count
        # Reviewed reports of the synthetic bundles: complete, Git-only, and with gaps (one environment without
        # startup timers, one failed functional run). The generation time is the only volatile text.
        $gitGolden=& $render $bundle ([IO.Path]::Combine($root,'git-golden')) 'Git'
        $gapsRoot=[IO.Path]::Combine($TestDrive,'gaps-golden')
        $gapsBundle=& $newBundle $gapsRoot {param($Index,$Summary,$Lines)if($Index -eq 1){$Summary.Suites[0].Performance=@($Summary.Suites[0].Performance|Where-Object Kind -NE 'FreshProcessStartup')};if($Index -eq 2){$Summary.State.State='Failed'}}
        $gapsOutput=[IO.Path]::Combine($gapsRoot,'out')
        try{$null=Invoke-QuietScriptNewCorePerformanceReport -EvidenceRoot $gapsBundle -OutputDirectory $gapsOutput -Revision $revision -ExpectedReports 3 -Confirm:$false}catch{$gapsError=$_.Exception.Message}
    }

    It 'publishes separate diagnostic phase charts and states their inclusive boundaries' {
        foreach($measure in @('Result construction','Metadata projection','Save round-trip','Writer queue wait','Write gate wait','Metadata validation and JSON','Writer preparation','SQLite write')){
            $phase=@($data.Workloads|Where-Object {$_.Measure -ceq $measure -and $_.Variant -ceq 'telemetry=on, FirstCall'})
            $phase.Count|Should -Be 3
            @($phase|Where-Object {$_.Count -ne 7 -or !$_.Instrumented}).Count|Should -Be 0
            $md|Should -Match ([regex]::Escape($measure))
        }
        @($data.Workloads|Where-Object {$_.Measure -ceq 'SQLite write' -and $_.Variant -like 'telemetry=off*' -and $_.Count -gt 0}).Count|Should -Be 0
        $md|Should -Match 'never add it to those phases'
        $md|Should -Match 'Telemetry-off save timings stay unavailable, never zero'
    }

    It 'rejects a report without the new startup timers instead of claiming complete evidence' {
        $badRoot=[IO.Path]::Combine($TestDrive,'no-startup')
        $badBundle=& $newBundle $badRoot {param($Index,$Summary,$Lines)$Summary.Suites[0].Performance=@($Summary.Suites[0].Performance|Where-Object Kind -NE 'FreshProcessStartup')}
        {& $render $badBundle ([IO.Path]::Combine($badRoot,'out'))}|Should -Throw 'PerformanceReportEvidenceIncomplete'
    }

    It 'reads every environment of a complete synthetic bundle without gaps' {
        $result.Rows|Should -Be 3
        $result.Gaps|Should -Be 0
        @($data.EvidenceGaps).Count|Should -Be 0
    }

    It 'writes LF-only UTF-8 without BOM and leaves no chart slot behind' {
        foreach($path in $result.Markdown,$result.Html,$result.Json){
            $bytes=[IO.File]::ReadAllBytes($path)
            ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)|Should -BeFalse -Because $path
            ($bytes -contains 13)|Should -BeFalse -Because $path
        }
        $md|Should -Not -Match 'quiet-chart:'
        $html|Should -Not -Match 'quiet-chart:'
    }

    It 'separates the workloads and states phase, source and limits for each measure' {
        foreach($heading in '## Workloads','### Coverage at a glance','### Definitions','### Charts by workload','### Statistics by environment'){$md|Should -Match ('(?m)^'+[regex]::Escape($heading)+'$')}
        foreach($workload in 'ImportFirstCall','GitTransport','Framing','Metadata','Events'){$md|Should -Match ('<summary>'+$workload+' \(\d+ charts\)</summary>')}
        $names=@($data.Workloads|ForEach-Object {$_.Workload}|Select-Object -Unique)
        $names|Should -Be @('ImportFirstCall','GitTransport','Framing','Metadata','Events')
        @($data.Workloads|Where-Object {!$_.Phase -or !$_.Source -or !$_.Limits}).Count|Should -Be 0
    }

    It 'covers Emit with 0, 1 and many listeners, collection on and off, in every environment' {
        $emit=@($data.Workloads|Where-Object {$_.Workload -ceq 'Events' -and !$_.Instrumented})
        $variants=@($emit|ForEach-Object {$_.Variant}|Sort-Object -Unique)
        $variants|Should -Be @('listeners=0, collect=off','listeners=0, collect=on','listeners=1, collect=off','listeners=1, collect=on','listeners=4, collect=off','listeners=4, collect=on')
        $emit.Count|Should -Be 18
        @($emit|Where-Object Count -NE 3).Count|Should -Be 0
    }

    It 'gives N, median, quartiles and a p95 flagged as the maximum below 20 observations' {
        $md|Should -Match '\| Workload \| Measure \| Variant \| N \| Median ms \| Q1–Q3 ms \| Min–Max ms \| p95 ms \|'
        $md|Should -Match '\| 510\.00 \(max of 7\) \|'
        @($data.Workloads|Where-Object {$_.Count -gt 0 -and $_.Count -lt 20 -and !$_.P95IsMax}).Count|Should -Be 0
        @($data.Workloads|Where-Object {$_.Count -gt 0 -and ($_.Q1 -gt $_.Median -or $_.Median -gt $_.Q3 -or $_.P95 -gt $_.Max)}).Count|Should -Be 0
        $data.Statistics|Should -Match 'Nearest-rank'
    }

    It 'refuses an operating-system ranking and a causal reading across different runtimes' {
        $data.RuntimeNote|Should -BeLike 'Environments use different runtimes: *'
        $data.RuntimeNote|Should -Match 'PowerShell 7\.7\.1 on 11\.0\.1 \(linux-musl-x64\)'
        $data.RuntimeNote|Should -Match 'PowerShell 7\.7\.0 on 11\.0\.0 \(linux-x64, win-x64\)'
        $data.RuntimeNote|Should -Match 'not causal'
        $md.Contains($data.RuntimeNote)|Should -BeTrue
    }

    It 'says frame-name counts are not CPU shares and keeps workloads on hotspot lines' {
        $md|Should -Match 'not CPU percentages or time shares'
        $md|Should -Match '\| Workload \| Category \| Source \| Line \| Hits \| Self ms \| Inclusive ms \|'
        $md|Should -Match '\| Events \| CorePowerShellFacade \| synthetic&lt;script&gt;'
        @($data.ProfilingLines|ForEach-Object {$_.Workload}|Sort-Object -Unique)|Should -Be @('Events','GitTransport')
    }

    It 'puts a Mermaid chart in Markdown and the same chart as inline SVG in HTML' {
        $mermaidCount|Should -BeGreaterThan 10
        ([regex]::Matches($md,'(?m)^xychart-beta horizontal$')).Count|Should -Be ($mermaidCount-1)
        ([regex]::Matches($md,'(?m)^flowchart TD$')).Count|Should -Be 1
        ([regex]::Matches($html,'<svg ')).Count|Should -Be $mermaidCount
        $html|Should -Not -Match '```mermaid|xychart-beta'
        foreach($match in [regex]::Matches($html,'(?s)<svg .*?</svg>')){$null=[xml]$match.Value}
    }

    It 'keeps the HTML free of scripts and external resources under a strict policy' {
        $html|Should -Match "Content-Security-Policy"" content=""default-src 'none'; style-src 'unsafe-inline'"
        $html|Should -Not -Match '<(?:script|link|img|iframe|object|embed)\b'
        $html|Should -Not -Match '\son[a-z]+='
        $html|Should -Not -Match '(?:href|src)=["'']?(?:https?:|//|javascript:)'
        $html|Should -Match '&lt;script&gt;'
    }

    It 'renders the same bytes twice apart from the generation time' {
        $again=& $render $bundle ([IO.Path]::Combine($root,'again'))
        $strip={param([string]$Text)$Text -replace 'Generated: [^ ]+\.','Generated: -.'}
        (& $strip (& $readText $again.Markdown))|Should -BeExactly (& $strip $md)
        (& $strip (& $readText $again.Html))|Should -BeExactly (& $strip $html)
    }

    It 'leaves workload charts out of a Git-only report' {
        $git=& $render $bundle ([IO.Path]::Combine($root,'git')) 'Git'
        $text=& $readText $git.Markdown
        $text|Should -Match 'Scope: Git-only'
        $text|Should -Not -Match '## Workloads|```mermaid'
        (& $readText $git.Html)|Should -Not -Match '<svg '
    }

    It 'records a non-finite workload value as an evidence gap instead of plotting it' {
        $badRoot=[IO.Path]::Combine($TestDrive,'non-finite')
        $badBundle=& $newBundle $badRoot {param($Index,$Summary,$Lines)if($Index -eq 0){$Summary.Suites[0].Performance[-1].EmitMs='NaN'}}
        $output=[IO.Path]::Combine($badRoot,'out')
        {& $render $badBundle $output}|Should -Throw 'PerformanceReportEvidenceIncomplete'
        $badData=Get-Content ([IO.Path]::Combine($output,'PERFORMANCES_RESULTS.json')) -Raw -Encoding utf8|ConvertFrom-Json
        @($badData.EvidenceGaps)|Should -Contain 'Workload values that are not finite numbers: 1 in linux-musl-x64 / 7.7.1 / InProcess'
        (& $readText ([IO.Path]::Combine($output,'PERFORMANCES_RESULTS.md')))|Should -Match 'INCOMPLETE or FAILED'
    }

    It 'shows a missing workload as a dashed gap rather than a zero' {
        $gapRoot=[IO.Path]::Combine($TestDrive,'no-events')
        $gapBundle=& $newBundle $gapRoot {param($Index,$Summary,$Lines)$Summary.Suites[0].Performance=@($Summary.Suites[0].Performance|Where-Object Kind -NE 'EventEmission')}
        $gapResult=& $render $gapBundle ([IO.Path]::Combine($gapRoot,'out'))
        $gapResult.Gaps|Should -Be 0
        $text=& $readText $gapResult.Markdown
        $text|Should -Match 'class U\d gap'
        $text|Should -Not -Match 'listeners=0, collect=off'
        $text|Should -Match '<summary>Events \(\d+ charts\)</summary>'
    }

    # A deliberate wording or layout change updates these digests after reviewing the rendered report.
    It 'renders exactly the reviewed <Name>' -ForEach @(
        @{Name='complete Markdown';File={$result.Markdown};Digest='14D63AC8BF59776A3BFDE63CFE55B7780ABA3E1BAF803983BBB8B36FDE2B336A'}
        @{Name='complete JSON';File={$result.Json};Digest='64D54B6C26CDC6D3225D2D457D21B549F2295A58716A8EAFD23713933D66B8D8'}
        @{Name='Git-only Markdown';File={$gitGolden.Markdown};Digest='9F7316A787B65F014F77087CAC8F8608D23339B772A8112B4484E336A9B453FA'}
        @{Name='Git-only JSON';File={$gitGolden.Json};Digest='4F7448A5A8537A8F25B4DEE524FD528CE386205532F18393089D132002398D12'}
        @{Name='incomplete Markdown';File={[IO.Path]::Combine($gapsOutput,'PERFORMANCES_RESULTS.md')};Digest='A46B0E3A707ACD31C9C168576371712CBDE35C3437F4070A9E4731FB602210DA'}
        @{Name='incomplete JSON';File={[IO.Path]::Combine($gapsOutput,'PERFORMANCES_RESULTS.json')};Digest='A6198926758148A38BA997AA5348F35285FD399B1F309483D7A803758A8BCE25'}
    ) {
        $gapsError|Should -BeExactly 'PerformanceReportEvidenceIncomplete'
        & $fingerprint (& $File)|Should -BeExactly $Digest
    }

    It 'writes nothing under -WhatIf and names the entry point it previews' {
        $preview=[IO.Path]::Combine($TestDrive,'preview')
        $transcript=[IO.Path]::Combine($TestDrive,'preview-transcript.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=Invoke-QuietScriptNewCorePerformanceReport -EvidenceRoot $bundle -OutputDirectory $preview -Revision $revision -ExpectedReports 3 -WhatIf}finally{$null=Stop-Transcript}
        Test-Path $preview|Should -BeFalse
        $text=[IO.File]::ReadAllText($transcript) -replace '\s+',' '
        $entry=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName((Get-Module New-CorePerformanceReport).Path),'..','New-CorePerformanceReport.ps1'))
        $text|Should -BeLike '*Execute automation: New-CorePerformanceReport*'
        $text|Should -BeLike ('*'+$entry+'*')
    }

    It 'wraps every HTML chart in a figure and closes the document' {
        ([regex]::Matches($html,'<figure class="qc-figure"><svg')).Count|Should -Be $mermaidCount
        ([regex]::Matches($html,'</svg></figure>')).Count|Should -Be $mermaidCount
        $html.EndsWith("`n</main></body></html>`n")|Should -BeTrue
    }
}

Describe 'Report formatting helpers' {
    BeforeAll {
        $script:call={param([string]$Name,[hashtable]$Arguments=@{}) & (Get-Module New-CorePerformanceReport) {param($n,$a) & $n @a} $Name $Arguments}
    }

    It 'escapes a table cell and shows an absent value as a dash' {
        & $script:call 'ConvertTo-QuietReportCell' @{Value="a|b`r`nc<d>"}|Should -BeExactly 'a\|b  c&lt;d&gt;'
        & $script:call 'ConvertTo-QuietReportCell' @{Value=$null}|Should -BeExactly '-'
        & $script:call 'ConvertTo-QuietReportCell' @{Value=0}|Should -BeExactly '0'
        & $script:call 'Format-QuietReportRow' @{Cells=@('x|y',$null,3)}|Should -BeExactly '| x\|y | - | 3 |'
    }

    It 'formats only finite numbers, with two invariant decimals' {
        & $script:call 'Format-QuietReportNumber' @{Value=1234.567}|Should -BeExactly '1234.57'
        & $script:call 'Format-QuietReportNumber' @{Value=0}|Should -BeExactly '0.00'
        foreach($value in @($null,[double]::NaN,[double]::PositiveInfinity,'NaN')){& $script:call 'Format-QuietReportNumber' @{Value=$value}|Should -BeExactly '-'}
    }

    It 'takes the median of the present values' {
        & $script:call 'Get-QuietReportMedian' @{Values=@(5,$null,1,3)}|Should -Be 3
        & $script:call 'Get-QuietReportMedian' @{Values=@(4,1,3,2)}|Should -Be 2.5
        & $script:call 'Get-QuietReportMedian' @{Values=@(7)}|Should -Be 7
        & $script:call 'Get-QuietReportMedian' @{Values=@(1,2,10)}|Should -Be 2 -Because 'an odd count takes the middle value, not a mean'
        & $script:call 'Get-QuietReportMedian' @{Values=@(9,1,7,3,5)}|Should -Be 5 -Because 'the middle of five sorted values is the third'
        @(& $script:call 'Get-QuietReportMedian' @{Values=@($null)}).Count|Should -Be 0 -Because 'no value has no median'
    }

    It 'marks a p95 that is the largest observation and formats ranges' {
        & $script:call 'Format-QuietReportP95' @{Statistics=[pscustomobject]@{P95=9.5;P95IsMax=$true}}|Should -BeExactly '9.50 (max)'
        & $script:call 'Format-QuietReportP95' @{Statistics=[pscustomobject]@{P95=9.5;P95IsMax=$false}}|Should -BeExactly '9.50'
        & $script:call 'Format-QuietReportP95' @{Statistics=$null}|Should -BeExactly '-'
        & $script:call 'Format-QuietReportRange' @{Low=1;High=2.255}|Should -BeExactly '1.00 – 2.26'
        & $script:call 'Format-QuietReportRange' @{Low=$null;High=2}|Should -BeExactly '-'
        & $script:call 'Format-QuietReportRange' @{Low=1;High=$null}|Should -BeExactly '-'
    }
}

Describe 'Performance evidence reading' {
    BeforeAll {
        $script:call={param([string]$Name,[hashtable]$Arguments=@{}) & (Get-Module New-CorePerformanceReport) {param($n,$a) & $n @a} $Name $Arguments}
        # A Git-only functional summary: no Core integration or workloads are required.
        $script:gitSummary={param([string]$Platform='linux-x64',[string]$State='Success',[int]$Passed=2)
            [ordered]@{State=[ordered]@{State=$State;Platform=$Platform;Passed=$Passed;Failed=0};Suites=@();EngineIdentity=@{Mode='Process'};PowerShellVersion='7.7.0';HostRuntime='11.0.0'}}
        # Writes a bundle with the given files (relative path -> object or text) and a manifest that hashes them.
        $script:newSmallBundle={param([string]$Root,[System.Collections.IDictionary]$Files,[string]$Revision=('d'*40),[string[]]$Gaps=@(),[string[]]$Unlisted=@())
            $entries=foreach($name in $Files.Keys){
                $path=[IO.Path]::Combine($Root,$name)
                $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
                $content=if($Files[$name] -is [string]){$Files[$name]}else{ConvertTo-Json -InputObject $Files[$name] -Depth 12}
                [IO.File]::WriteAllText($path,$content)
                if($name -notin $Unlisted){[ordered]@{Path=$name;SHA256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash}}
            }
            [IO.File]::WriteAllText([IO.Path]::Combine($Root,'evidence-manifest.json'),(ConvertTo-Json -InputObject ([ordered]@{Revision=$Revision;Files=@($entries);EvidenceGaps=$Gaps}) -Depth 6))
            $Root
        }
        $script:renderSmall={param([string]$Bundle,[string]$Suite='Git',[int]$Expected=0,[string]$Reuse='')
            $output=[IO.Path]::Combine($TestDrive,'out-'+[guid]::NewGuid().ToString('N'))
            $failure=$null
            $options=@{EvidenceRoot=$Bundle;OutputDirectory=$output;Revision=('d'*40);ExpectedReports=$Expected;Suite=$Suite}
            if($Reuse){$options.ReuseDirectory=$Reuse}
            try{$null=Invoke-QuietScriptNewCorePerformanceReport @options -Confirm:$false}catch{$failure=$_.Exception.Message}
            [pscustomobject]@{Failure=$failure;Data=(Get-Content ([IO.Path]::Combine($output,'PERFORMANCES_RESULTS.json')) -Raw|ConvertFrom-Json);Output=$output}
        }
        # Writes the reuse receipt of one job, as a row that reused its result uploads it, and returns the directory.
        $script:newReceipt={param([string]$Directory,[string]$Job,[string]$Kind='product',[string]$Subject='Git',[string]$Revision=('e'*40))
            $receipt=[ordered]@{SchemaVersion=1;Kind=$Kind;Job=$Job;Digest=('a'*32);Revision=('d'*40);Results=@([ordered]@{Subject=$Subject;Revision=$Revision;RunId='7';RunAttempt='1'})}
            $null=New-QuietTestFile ([IO.Path]::Combine($Directory,$Job+'.json')) (ConvertTo-Json -InputObject $receipt -Depth 4)
            $Directory
        }
    }

    It 'completes a Git-only bundle without Core evidence' {
        $bundle=& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'git-only')) ([ordered]@{'job/summary.json'=(& $script:gitSummary)})
        $report=& $script:renderSmall $bundle
        $report.Failure|Should -BeNullOrEmpty
        @($report.Data.Rows).Count|Should -Be 1
        $report.Data.Rows[0].Label|Should -BeExactly 'linux-x64 / 7.7.0 / Process'
        $report.Data.Rows[0].Profiling|Should -BeExactly 'Outside selected scope'
        $report.Data.Rows[0].Source|Should -BeExactly 'job/summary.json'
        $report.Data.Rows[0].ControlledStates|Should -Be 0 -Because 'no controlled Git record was read'
        $report.Data.Rows[0].ClrCollectors|Should -Be 0 -Because 'no profile was read'
        $report.Data.ManifestCount|Should -Be 1
        [IO.File]::ReadAllText([IO.Path]::Combine($report.Output,'PERFORMANCES_RESULTS.md'))|Should -Not -Match '\(max of' -Because 'a row without imports has no p95 to qualify'
    }

    It 'reports an absent evidence root and a wrong report count' {
        $report=& $script:renderSmall ([IO.Path]::Combine($TestDrive,'absent-root')) 'Git' 2
        $report.Failure|Should -BeExactly 'PerformanceReportEvidenceIncomplete'
        @($report.Data.EvidenceGaps)|Should -Be @('No readable test result was produced or downloaded.','Expected 2 matrix reports, found 0.')
        $single=& $script:renderSmall ([IO.Path]::Combine($TestDrive,'absent-root')) 'Git' 1
        @($single.Data.EvidenceGaps)|Should -Be @('No readable test result was produced or downloaded.','Expected 1 matrix reports, found 0.') -Because 'one expected report is already a required count'
    }

    It 'accepts a run with a single passing test' {
        $report=& $script:renderSmall (& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'one-pass')) ([ordered]@{'job/summary.json'=(& $script:gitSummary 'linux-x64' 'Success' 1)})) 'Git' 1
        $report.Failure|Should -BeNullOrEmpty
        @($report.Data.EvidenceGaps)|Should -HaveCount 0
    }

    It 'compares the revision and the file hashes exactly' {
        $root=[IO.Path]::Combine($TestDrive,'exact')
        $upper=& $script:newSmallBundle ([IO.Path]::Combine($root,'upper')) ([ordered]@{'job/summary.json'=(& $script:gitSummary)}) ('D'*40)
        $lower=& $script:newSmallBundle ([IO.Path]::Combine($root,'lower')) ([ordered]@{'job/summary.json'=(& $script:gitSummary 'win-x64')})
        # Get-FileHash writes upper-case hexadecimal: a lower-case digest in the manifest is not the recorded one.
        $manifestPath=[IO.Path]::Combine($lower,'evidence-manifest.json')
        $manifest=[IO.File]::ReadAllText($manifestPath)|ConvertFrom-Json
        $manifest.Files[0].SHA256=$manifest.Files[0].SHA256.ToLowerInvariant()
        [IO.File]::WriteAllText($manifestPath,(ConvertTo-Json -InputObject $manifest -Depth 6))
        $gaps=@((& $script:renderSmall $root).Data.EvidenceGaps)
        $gaps|Should -Contain ('Revision mismatch: '+[IO.Path]::Combine($upper,'evidence-manifest.json'))
        $gaps|Should -Contain 'Missing/modified evidence: job/summary.json'
    }

    It 'reads only the first Core suite, fresh import and controlled Git record of a result' {
        $import={param($Median)[ordered]@{Kind='FreshSessionImport';Statistics=[ordered]@{ElapsedMs=[ordered]@{Import=[ordered]@{Count=7;Median=$Median;P95=9}};AllocatedBytes=[ordered]@{PairedDelta=[ordered]@{Median=1MB}}}}}
        $scenario=[ordered]@{Name='S';Human=[ordered]@{Samples=@([ordered]@{Kind='FirstCallWithColdEngine';InvocationMs=1;ReferenceMs=1;CallbackMs=1})};Samples=@(1)}
        $core={param($Performance,$Integration)[ordered]@{Project='Quietly';Performance=@($Performance);Integration=@($Integration)}}
        $twoSuites=& $script:gitSummary 'two-suites';$twoSuites.Suites=@((& $core @() @()),(& $core @((& $import 4)) @()))
        $twoImports=& $script:gitSummary 'two-imports';$twoImports.Suites=@((& $core @((& $import 4),(& $import 99)) @()))
        $twoControlled=& $script:gitSummary 'two-controlled';$twoControlled.Suites=@((& $core @() @([ordered]@{Kind='ControlledGitStatus';Scenarios=@()},[ordered]@{Kind='ControlledGitStatus';Scenarios=@($scenario)})))
        # The same, with the data in the first item only: two items read together would hold no member at all.
        $firstSuite=& $script:gitSummary 'first-suite';$firstSuite.Suites=@((& $core @((& $import 4)) @()),(& $core @() @()))
        $firstControlled=& $script:gitSummary 'first-controlled';$firstControlled.Suites=@((& $core @() @([ordered]@{Kind='ControlledGitStatus';Scenarios=@($scenario)},[ordered]@{Kind='ControlledGitStatus';Scenarios=@()})))
        $oneControlled=& $script:gitSummary 'one-controlled';$oneControlled.Suites=@((& $core @() @([ordered]@{Kind='ControlledGitStatus';Scenarios=@($scenario)})))
        $report=& $script:renderSmall (& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'firsts')) ([ordered]@{'a/summary.json'=$twoSuites;'b/summary.json'=$twoImports;'c/summary.json'=$twoControlled;'d/summary.json'=$firstSuite;'e/summary.json'=$firstControlled;'f/summary.json'=$oneControlled}))
        $report.Failure|Should -BeNullOrEmpty
        $rows=@{};foreach($row in $report.Data.Rows){$rows[$row.RID]=$row}
        $rows['two-suites'].ImportMedianMs|Should -BeNullOrEmpty -Because 'the first Core suite holds no fresh import'
        $rows['two-imports'].ImportMedianMs|Should -Be 4
        @($rows['two-imports'].ImportMedianMs)|Should -HaveCount 1
        $rows['two-controlled'].ControlledStates|Should -Be 0 -Because 'the first controlled record holds no scenario'
        $rows['first-suite'].ImportMedianMs|Should -Be 4 -Because 'the first Core suite holds the fresh import'
        $rows['one-controlled'].ControlledStates|Should -BeGreaterThan 0
        $rows['first-controlled'].ControlledStates|Should -Be $rows['one-controlled'].ControlledStates -Because 'the first controlled record holds the scenario'
    }

    It 'ignores a manifest nested deeper than one bundle directory' {
        $root=[IO.Path]::Combine($TestDrive,'nested')
        $null=& $script:newSmallBundle ([IO.Path]::Combine($root,'a','b')) ([ordered]@{'job/summary.json'=(& $script:gitSummary)})
        $null=& $script:newSmallBundle ([IO.Path]::Combine($root,'a')) ([ordered]@{'job/summary.json'=(& $script:gitSummary 'win-x64')})
        $report=& $script:renderSmall $root
        @($report.Data.Rows.RID)|Should -Be @('win-x64')
        $report.Data.ManifestCount|Should -Be 1
    }

    It 'records unreadable, foreign and altered evidence as gaps' {
        $root=[IO.Path]::Combine($TestDrive,'faulty')
        $unreadable=[IO.Path]::Combine($root,'broken','evidence-manifest.json')
        $null=New-QuietTestFile $unreadable '{'
        $foreign=& $script:newSmallBundle ([IO.Path]::Combine($root,'foreign')) ([ordered]@{'job/summary.json'=(& $script:gitSummary)}) ('e'*40)
        $altered=& $script:newSmallBundle ([IO.Path]::Combine($root,'altered')) ([ordered]@{'job/summary.json'=(& $script:gitSummary 'win-x64');'job/extra.txt'='x'}) -Gaps @('Upstream gap')
        [IO.File]::WriteAllText([IO.Path]::Combine($altered,'job','extra.txt'),'y')
        $missing=& $script:newSmallBundle ([IO.Path]::Combine($root,'missing')) ([ordered]@{'job/summary.json'=(& $script:gitSummary 'linux-arm64');'job/gone.txt'='x'})
        [IO.File]::Delete([IO.Path]::Combine($missing,'job','gone.txt'))
        $vanished=& $script:newSmallBundle ([IO.Path]::Combine($root,'vanished')) ([ordered]@{'run/summary.json'=(& $script:gitSummary 'vanished')})
        [IO.File]::Delete([IO.Path]::Combine($vanished,'run','summary.json'))
        $report=& $script:renderSmall $root
        $gaps=@($report.Data.EvidenceGaps)
        $gaps|Should -Contain ('Unreadable evidence manifest: '+$unreadable)
        $gaps|Should -Contain ('Revision mismatch: '+[IO.Path]::Combine($foreign,'evidence-manifest.json'))
        $gaps|Should -Contain 'Missing/modified evidence: job/extra.txt'
        $gaps|Should -Contain 'Missing/modified evidence: job/gone.txt'
        $gaps|Should -Contain 'Upstream gap'
        $gaps|Should -Contain 'Missing/modified evidence: run/summary.json'
        $gaps|Should -Contain 'Unreadable result JSON: run/summary.json' -Because 'a listed summary that cannot be read is a gap, not a silently skipped environment'
        @($report.Data.Rows.RID|Sort-Object)|Should -Be @('linux-arm64','win-x64')
    }

    It 'reads the bundle of a row that reused its result at the revision of that result, and says that it was not measured here' {
        $root=[IO.Path]::Combine($TestDrive,'reused')
        $null=& $script:newSmallBundle ([IO.Path]::Combine($root,'fresh')) ([ordered]@{'job/summary.json'=(& $script:gitSummary)})
        $null=& $script:newSmallBundle ([IO.Path]::Combine($root,'earlier')) ([ordered]@{'job/summary.json'=(& $script:gitSummary 'win-x64')}) ('e'*40)
        $receipts=& $script:newReceipt ([IO.Path]::Combine($TestDrive,'reused-receipts')) 'windows-win-x64'
        $report=& $script:renderSmall $root 'Git' 2 $receipts
        $report.Failure|Should -BeNullOrEmpty
        @($report.Data.EvidenceGaps)|Should -HaveCount 0
        @($report.Data.Rows.RID|Sort-Object)|Should -Be @('linux-x64','win-x64')
        $report.Data.ManifestCount|Should -Be 2
        $report.Data.ReusedManifestCount|Should -Be 1
        @($report.Data.ReusedRevisions)|Should -BeExactly @('e'*40)
        $markdown=[IO.File]::ReadAllText([IO.Path]::Combine($report.Output,'PERFORMANCES_RESULTS.md'))
        # A backtick escapes in a wildcard pattern, so the sentences are matched as escaped regular expressions.
        $markdown|Should -Match ([regex]::Escape('**Reused evidence: 1 evidence bundle(s) read here were not measured on this revision.** Their jobs reused'))
        $markdown|Should -Match ([regex]::Escape('taken at revision `'+('e'*40)+'`. The reuse receipts of the run name each job and the run it reused.'))
    }

    It 'names each revision of the reused bundles once, in ordinal order' {
        $root=[IO.Path]::Combine($TestDrive,'reused-many')
        $null=& $script:newSmallBundle ([IO.Path]::Combine($root,'a')) ([ordered]@{'job/summary.json'=(& $script:gitSummary 'a-rid')}) ('e'*40)
        $null=& $script:newSmallBundle ([IO.Path]::Combine($root,'b')) ([ordered]@{'job/summary.json'=(& $script:gitSummary 'b-rid')}) ('c'*40)
        $null=& $script:newSmallBundle ([IO.Path]::Combine($root,'c')) ([ordered]@{'job/summary.json'=(& $script:gitSummary 'c-rid')}) ('e'*40)
        $receipts=[IO.Path]::Combine($TestDrive,'reused-many-receipts')
        $null=& $script:newReceipt $receipts 'row-a'
        $null=& $script:newReceipt $receipts 'row-b' 'product' 'Git' ('c'*40)
        $report=& $script:renderSmall $root 'Git' 3 $receipts
        $report.Failure|Should -BeNullOrEmpty
        $report.Data.ReusedManifestCount|Should -Be 3
        @($report.Data.ReusedRevisions)|Should -BeExactly @(('c'*40),('e'*40))
        $markdown=[IO.File]::ReadAllText([IO.Path]::Combine($report.Output,'PERFORMANCES_RESULTS.md'))
        $markdown|Should -Match ([regex]::Escape('**Reused evidence: 3 evidence bundle(s) read here'))
        $markdown|Should -Match ([regex]::Escape('taken at revision `'+('c'*40)+'`, `'+('e'*40)+'`. The reuse receipts'))
    }

    It 'still verifies the files of a reused bundle' {
        $root=[IO.Path]::Combine($TestDrive,'reused-altered')
        $bundle=& $script:newSmallBundle ([IO.Path]::Combine($root,'earlier')) ([ordered]@{'job/summary.json'=(& $script:gitSummary);'job/extra.txt'='x'}) ('e'*40)
        [IO.File]::WriteAllText([IO.Path]::Combine($bundle,'job','extra.txt'),'y')
        $report=& $script:renderSmall $root 'Git' 0 (& $script:newReceipt ([IO.Path]::Combine($TestDrive,'reused-altered-receipts')) 'row')
        @($report.Data.EvidenceGaps)|Should -Contain 'Missing/modified evidence: job/extra.txt'
        $report.Data.ReusedManifestCount|Should -Be 1
    }

    It 'keeps the revision mismatch of a bundle of another revision <Case>' -ForEach @(
        @{Case='without reuse receipts';Receipt=$null}
        @{Case='when the receipts directory is missing';Receipt=@{Missing=$true}}
        @{Case='when the receipt is of another kind of job';Receipt=@{Kind='core-independence'}}
        @{Case='when the receipt is of another suite';Receipt=@{Subject='Core'}}
        @{Case='when the receipt names the suite in another case';Receipt=@{Subject='git'}}
        @{Case='when the receipt names another revision';Receipt=@{Revision=('f'*40)}}
    ) {
        $name=[guid]::NewGuid().ToString('N')
        $root=[IO.Path]::Combine($TestDrive,'foreign-'+$name)
        $foreign=& $script:newSmallBundle ([IO.Path]::Combine($root,'foreign')) ([ordered]@{'job/summary.json'=(& $script:gitSummary)}) ('e'*40)
        $receipts=''
        if($Receipt){
            $receipts=[IO.Path]::Combine($TestDrive,'receipts-'+$name)
            if(!$Receipt.ContainsKey('Missing')){$null=& $script:newReceipt $receipts 'row' ($Receipt['Kind'] ?? 'product') ($Receipt['Subject'] ?? 'Git') ($Receipt['Revision'] ?? ('e'*40))}
        }
        $report=& $script:renderSmall $root 'Git' 0 $receipts
        @($report.Data.EvidenceGaps)|Should -Contain ('Revision mismatch: '+[IO.Path]::Combine($foreign,'evidence-manifest.json'))
        @($report.Data.Rows).Count|Should -Be 0 -Because 'a bundle of another revision is not read'
        $report.Data.PSObject.Properties['ReusedManifestCount']|Should -BeNullOrEmpty
        $report.Data.PSObject.Properties['ReusedRevisions']|Should -BeNullOrEmpty
        [IO.File]::ReadAllText([IO.Path]::Combine($report.Output,'PERFORMANCES_RESULTS.md'))|Should -Not -Match 'Reused evidence'
    }

    It 'says nothing about reuse when every bundle read is of this revision, whatever the receipts' {
        $bundle=& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'fresh-only')) ([ordered]@{'job/summary.json'=(& $script:gitSummary)})
        $report=& $script:renderSmall $bundle 'Git' 1 (& $script:newReceipt ([IO.Path]::Combine($TestDrive,'fresh-only-receipts')) 'row')
        $report.Failure|Should -BeNullOrEmpty
        $report.Data.PSObject.Properties['ReusedManifestCount']|Should -BeNullOrEmpty
        $report.Data.PSObject.Properties['ReusedRevisions']|Should -BeNullOrEmpty
        [IO.File]::ReadAllText([IO.Path]::Combine($report.Output,'PERFORMANCES_RESULTS.md'))|Should -Not -Match 'Reused evidence'
    }

    It 'stops at a reuse receipt it cannot read, before any report' {
        $bundle=& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'bad-receipt')) ([ordered]@{'job/summary.json'=(& $script:gitSummary)})
        $receipts=[IO.Path]::Combine($TestDrive,'bad-receipts')
        $null=New-QuietTestFile ([IO.Path]::Combine($receipts,'row.json')) '{'
        $output=[IO.Path]::Combine($TestDrive,'bad-receipt-out')
        {Invoke-QuietScriptNewCorePerformanceReport -EvidenceRoot $bundle -OutputDirectory $output -Revision ('d'*40) -ExpectedReports 1 -Suite Git -ReuseDirectory $receipts -Confirm:$false}|Should -Throw -ExpectedMessage 'CiResultReuseReceiptInvalid: row.json'
        [IO.File]::Exists([IO.Path]::Combine($output,'PERFORMANCES_RESULTS.md'))|Should -BeFalse
    }

    It 'prefers the guest summaries of a container run and never reads profiling summaries as results' {
        $files=[ordered]@{'job/summary.json'=(& $script:gitSummary 'host-rid');'job/guest/summary.json'=(& $script:gitSummary 'linux-musl-x64');'profiling/summary.json'=(& $script:gitSummary 'profiler')}
        $report=& $script:renderSmall (& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'guest')) $files)
        @($report.Data.Rows.RID)|Should -Be @('linux-musl-x64')
        $plain=& $script:renderSmall (& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'plain')) ([ordered]@{'summary.json'=(& $script:gitSummary 'root-rid');'profiling/summary.json'=(& $script:gitSummary 'profiler')}))
        @($plain.Data.Rows.RID)|Should -Be @('root-rid')
    }

    It 'skips a summary without suites or with a textual state, and reports an unreadable one' {
        $noSuites=& $script:gitSummary 'no-suites';$noSuites.Remove('Suites')
        $textual=& $script:gitSummary 'textual';$textual.State='Crashed'
        $files=[ordered]@{'a/summary.json'=$noSuites;'b/summary.json'=$textual;'c/summary.json'='{';'d/summary.json'=(& $script:gitSummary 'kept')}
        $report=& $script:renderSmall (& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'skips')) $files)
        @($report.Data.Rows.RID)|Should -Be @('kept')
        @($report.Data.EvidenceGaps)|Should -Be @('Unreadable result JSON: c/summary.json')
    }

    It 'names the hosting from the profiled target, then the engine identity, otherwise a dash' {
        $profiled=& $script:gitSummary 'profiled';$profiled.Profiling=[ordered]@{State='Success';TargetIdentity=@{EngineMode='InProcess'}}
        $engine=& $script:gitSummary 'engine'
        $untargeted=& $script:gitSummary 'untargeted';$untargeted.Profiling=[ordered]@{State='Success'}
        $none=& $script:gitSummary 'none';$none.Remove('EngineIdentity')
        foreach($case in @(@($profiled,'InProcess'),@($engine,'Process'),@($untargeted,'Process'),@($none,'-'))){
            & $script:call 'Get-QuietPerformanceHostMode' @{Summary=(ConvertTo-Json $case[0] -Depth 6|ConvertFrom-Json)}|Should -BeExactly $case[1]
        }
    }

    It 'reports a duplicate environment, a failed run and a run without passing tests' {
        $files=[ordered]@{'a/summary.json'=(& $script:gitSummary 'same');'b/summary.json'=(& $script:gitSummary 'same');'c/summary.json'=(& $script:gitSummary 'failed' 'Failed');'d/summary.json'=(& $script:gitSummary 'empty' 'Success' 0)}
        $report=& $script:renderSmall (& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'duplicates')) $files) 'Git' 4
        @($report.Data.EvidenceGaps)|Should -Be @('Duplicate matrix environment: same / 7.7.0 / Process','Functional run did not succeed or contained no passing tests: failed / 7.7.0 / Process','Functional run did not succeed or contained no passing tests: empty / 7.7.0 / Process')
    }

    It 'requires Core integration, imports and profiling outside a Git-only report' {
        $report=& $script:renderSmall (& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'core-missing')) ([ordered]@{'job/summary.json'=(& $script:gitSummary)})) 'Core'
        $gaps=@($report.Data.EvidenceGaps)
        $gaps|Should -Contain 'Mandatory integration/profiling incomplete: linux-x64 / 7.7.0 / Process'
        $gaps|Should -Contain 'Fresh-process startup/timer evidence incomplete: linux-x64 / 7.7.0 / Process'
        $gaps|Should -Contain 'Required phase timer incomplete: Result construction / FirstCall in linux-x64 / 7.7.0 / Process'
        $gaps|Should -Contain 'Required phase timer incomplete: Result construction / WarmCall in linux-x64 / 7.7.0 / Process'
        $report.Data.Rows[0].Profiling|Should -BeExactly 'Missing (phase not reached)'
        $markdown=[IO.File]::ReadAllText([IO.Path]::Combine($report.Output,'PERFORMANCES_RESULTS.md'))
        $markdown|Should -Match '### Statistics by environment'
        $markdown|Should -Not -Match '### Charts by workload' -Because 'no measured series means no chart heading'
    }

    It 'requires each of the fresh import, the controlled Git states and a successful profile' {
        $coreSummary={param([string]$Platform,[bool]$Import=$true,[bool]$Controlled=$true,[string]$Profiling='Success')
            $summary=& $script:gitSummary $Platform
            $summary.Suites=@([ordered]@{Project='Quietly'
                Performance=@(if($Import){[ordered]@{Kind='FreshSessionImport';Statistics=[ordered]@{ElapsedMs=[ordered]@{Import=[ordered]@{Count=7;Median=4;P95=9}};AllocatedBytes=[ordered]@{PairedDelta=[ordered]@{Median=1MB}}}}})
                Integration=@(if($Controlled){[ordered]@{Kind='ControlledGitStatus';Scenarios=@()}})})
            $summary.Profiling=[ordered]@{State=$Profiling;Collectors=@()}
            $summary
        }
        $files=[ordered]@{'a/summary.json'=(& $coreSummary 'complete');'b/summary.json'=(& $coreSummary 'no-import' -Import $false);'c/summary.json'=(& $coreSummary 'no-git' -Controlled $false);'d/summary.json'=(& $coreSummary 'failed-profile' -Profiling 'Failed')}
        $gaps=@((& $script:renderSmall (& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'core-parts')) $files) 'Core').Data.EvidenceGaps|Where-Object {$_ -like 'Mandatory integration/profiling incomplete:*'})
        $gaps|Should -Be @('Mandatory integration/profiling incomplete: no-import / 7.7.0 / Process','Mandatory integration/profiling incomplete: no-git / 7.7.0 / Process','Mandatory integration/profiling incomplete: failed-profile / 7.7.0 / Process')
    }

    It 'requires one fresh-process startup record of 28 samples' -ForEach @(
        @{Case='a complete record';Records=1;Samples=28;Gap=$false}
        @{Case='two records';Records=2;Samples=28;Gap=$true}
        @{Case='27 samples';Records=1;Samples=27;Gap=$true}
    ) {
        $core=[pscustomobject]@{Performance=@(1..$Records|ForEach-Object {[pscustomobject]@{Kind='FreshProcessStartup';Samples=@(1..$Samples)}})}
        $script:phaseRows=@()
        Mock Get-QuietPerformanceWorkloadRows -ModuleName New-CorePerformanceReport {[pscustomobject]@{Rows=$script:phaseRows;Rejected=0}}
        $evidence=& $script:call 'New-QuietPerformanceEvidence'
        $evidence.Definitions=@()
        & $script:call 'Add-QuietPerformanceWorkloads' @{Evidence=$evidence;Label='env';Core=$core;ProfiledWorkloads=$null}
        $evidence.Gaps.Contains('Fresh-process startup/timer evidence incomplete: env')|Should -Be $Gap
    }

    It 'requires exactly one telemetry-on phase row with its full count: <Case>' -ForEach @(
        @{Case='complete';Edit={};Gap=$false}
        @{Case='a duplicated row';Edit={param($rows,$first) $rows.Add($first)};Gap=$true}
        @{Case='absent statistics';Edit={param($rows,$first) $first.Statistics=$null};Gap=$true}
        @{Case='a short count';Edit={param($rows,$first) $first.Statistics=[pscustomobject]@{Count=6}};Gap=$true}
        @{Case='another measure that differs only by case';Edit={param($rows,$first) $rows.Add([pscustomobject]@{Measure='probe measure';Variant=$first.Variant;Statistics=$first.Statistics})};Gap=$false}
        @{Case='another variant that differs only by case';Edit={param($rows,$first) $rows.Add([pscustomobject]@{Measure=$first.Measure;Variant='Telemetry=On, FirstCall';Statistics=$first.Statistics})};Gap=$false}
    ) {
        $evidence=& $script:call 'New-QuietPerformanceEvidence'
        $definition=[pscustomobject]@{Measure='Probe measure';Instrumented=$true}
        $evidence.Definitions=@($definition)
        $rows=[Collections.Generic.List[object]]::new()
        foreach($stage in @(@('FirstCall',7),@('WarmCall',21))){$rows.Add([pscustomobject]@{Measure='Probe measure';Variant='telemetry=on, '+$stage[0];Statistics=[pscustomobject]@{Count=$stage[1]}})}
        & $Edit $rows $rows[0]
        $script:phaseRows=$rows.ToArray()
        Mock Get-QuietPerformanceWorkloadRows -ModuleName New-CorePerformanceReport {[pscustomobject]@{Rows=$script:phaseRows;Rejected=0}}
        $core=[pscustomobject]@{Performance=@([pscustomobject]@{Kind='FreshProcessStartup';Samples=@(1..28)})}
        & $script:call 'Add-QuietPerformanceWorkloads' @{Evidence=$evidence;Label='env';Core=$core;ProfiledWorkloads=$null}
        @($evidence.Gaps)|Should -Be @(if($Gap){'Required phase timer incomplete: Probe measure / FirstCall in env'})
    }

    It 'records missing and unreadable PowerShell line evidence, except in a Git-only report' {
        $profiled=& $script:gitSummary 'no-lines';$profiled.Profiling=[ordered]@{State='Success';Collectors=@()}
        $unreadable=& $script:gitSummary 'bad-lines';$unreadable.Profiling=[ordered]@{State='Success'}
        $files=[ordered]@{'a/summary.json'=$profiled;'b/summary.json'=$unreadable;'b/profiling/powershell-lines.json'='{'}
        $bundle=& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'lines')) $files
        $core=@((& $script:renderSmall $bundle 'Core').Data.EvidenceGaps)
        $core|Should -Contain 'Missing PowerShell line evidence: no-lines / 7.7.0 / Process'
        $core|Should -Contain 'Unreadable PowerShell line evidence: bad-lines / 7.7.0 / Process'
        $git=@((& $script:renderSmall $bundle 'Git').Data.EvidenceGaps)
        $git|Should -Be @('Unreadable PowerShell line evidence: bad-lines / 7.7.0 / Process')
    }

    It 'keeps the 50 slowest profiled lines and attributes unnamed lines to All' {
        $summary=& $script:gitSummary;$summary.Profiling=[ordered]@{State='Success';Collectors=@([ordered]@{TargetProcessId=7;Trace='t.nettrace';Speedscope='t.json';TraceBytes=3;SHA256='AB';ObservedFrameNames=[ordered]@{CoreCSharp=2}})}
        $lines=[ordered]@{Workloads=@();Lines=@(foreach($index in 1..60){[ordered]@{Category='C';Path='p.ps1';Line=$index;Hits=1;SelfMs=$index;InclusiveMs=$index}})}
        $report=& $script:renderSmall (& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'hot')) ([ordered]@{'job/summary.json'=$summary;'job/profiling/powershell-lines.json'=$lines}))
        $report.Failure|Should -BeNullOrEmpty
        @($report.Data.ProfilingLines).Count|Should -Be 50
        @($report.Data.ProfilingLines.Line)[0]|Should -Be 60
        @($report.Data.ProfilingLines.Line)[-1]|Should -Be 11
        @($report.Data.ProfilingLines.Workload|Sort-Object -Unique)|Should -Be @('All')
        $report.Data.Rows[0].ClrCollectors|Should -Be 1
        $report.Data.Collectors[0].PID|Should -Be 7
        $markdown=[IO.File]::ReadAllText([IO.Path]::Combine($report.Output,'PERFORMANCES_RESULTS.md'))
        $markdown|Should -Match ([regex]::Escape('| linux-x64 / 7.7.0 / Process | PS lines | All / C | 1830.00 ms self wall time |'))
        $markdown|Should -Match ([regex]::Escape('| linux-x64 / 7.7.0 / Process | CLR PID 7 | CoreCSharp | 2 distinct frame names |'))
    }

    It 'counts imports only from a positive observation count' {
        $import={param($Count)[pscustomobject]@{Statistics=[pscustomobject]@{ElapsedMs=[pscustomobject]@{Import=[pscustomobject]@{Count=$Count;Median=4;P95=9}};AllocatedBytes=[pscustomobject]@{PairedDelta=[pscustomobject]@{Median=2MB}}}}}
        $summary=ConvertTo-Json (& $script:gitSummary) -Depth 6|ConvertFrom-Json
        $seven=& $script:call 'New-QuietPerformanceRow' @{Summary=$summary;Label='l';Mode='m';Import=(& $import 7);Suite='All';EntryPath='e'}
        $seven.ImportCount|Should -Be 7
        $seven.ImportP95IsMax|Should -BeTrue
        $seven.AllocatedMiB|Should -Be 2
        $seven.ImportMedianMs|Should -Be 4
        $seven.ImportP95Ms|Should -Be 9
        (& $script:call 'New-QuietPerformanceRow' @{Summary=$summary;Label='l';Mode='m';Import=(& $import 40);Suite='All';EntryPath='e'}).ImportP95IsMax|Should -BeFalse
        $one=& $script:call 'New-QuietPerformanceRow' @{Summary=$summary;Label='l';Mode='m';Import=(& $import 1);Suite='All';EntryPath='e'}
        $one.ImportCount|Should -Be 1 -Because 'a single observation is already a positive count'
        $one.ImportP95IsMax|Should -BeTrue
        foreach($count in @(0,$null)){
            $row=& $script:call 'New-QuietPerformanceRow' @{Summary=$summary;Label='l';Mode='m';Import=(& $import $count);Suite='All';EntryPath='e'}
            $null -eq $row.ImportCount -and $null -eq $row.ImportP95IsMax|Should -BeTrue
        }
        $absent=& $script:call 'New-QuietPerformanceRow' @{Summary=$summary;Label='l';Mode='m';Import=$null;Suite='All';EntryPath='e'}
        $null -eq $absent.AllocatedMiB -and $null -eq $absent.ImportMedianMs -and $null -eq $absent.ImportP95Ms|Should -BeTrue -Because 'without a fresh import every import value stays unavailable'
    }

    It 'updates the manifest of a bundle rendered in place and creates a combined manifest otherwise' {
        $bundle=& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'manifest-case','in-place')) ([ordered]@{'job/summary.json'=(& $script:gitSummary);'PERFORMANCES_RESULTS.md'='old';'PERFORMANCES_RESULTS.json'='{}';'PERFORMANCES_RESULTS.html'='old'})
        $null=Invoke-QuietScriptNewCorePerformanceReport -EvidenceRoot $bundle -OutputDirectory $bundle -Revision ('d'*40) -Suite Git -Confirm:$false
        $manifest=Get-Content ([IO.Path]::Combine($bundle,'evidence-manifest.json')) -Raw|ConvertFrom-Json
        @($manifest.Files.Path)|Should -Be @('job/summary.json','PERFORMANCES_RESULTS.md','PERFORMANCES_RESULTS.json','PERFORMANCES_RESULTS.html')
        $record=@($manifest.Files|Where-Object Path -EQ 'PERFORMANCES_RESULTS.html')[0]
        $record.SHA256|Should -BeExactly (Get-FileHash ([IO.Path]::Combine($bundle,'PERFORMANCES_RESULTS.html'))).Hash
        $record.Bytes|Should -Be ([IO.FileInfo]::new([IO.Path]::Combine($bundle,'PERFORMANCES_RESULTS.html')).Length)
        $saved=@{Repository=$env:GITHUB_REPOSITORY;RunId=$env:GITHUB_RUN_ID;RunAttempt=$env:GITHUB_RUN_ATTEMPT}
        $env:GITHUB_REPOSITORY='owner/repo';$env:GITHUB_RUN_ID='42';$env:GITHUB_RUN_ATTEMPT='2'
        try{$report=& $script:renderSmall ([IO.Path]::GetDirectoryName($bundle))}finally{$env:GITHUB_REPOSITORY=$saved.Repository;$env:GITHUB_RUN_ID=$saved.RunId;$env:GITHUB_RUN_ATTEMPT=$saved.RunAttempt}
        $combined=Get-Content ([IO.Path]::Combine($report.Output,'evidence-manifest.json')) -Raw|ConvertFrom-Json
        $combined.Revision|Should -BeExactly ('d'*40)
        $combined.Repository|Should -BeExactly 'owner/repo'
        $combined.RunId|Should -BeExactly '42'
        $combined.RunAttempt|Should -BeExactly '2'
        @($combined.EvidenceGaps).Count|Should -Be 0
        @($combined.SourceManifests.Path)|Should -Be @('in-place/evidence-manifest.json')
        $combined.SourceManifests[0].SHA256|Should -BeExactly (Get-FileHash ([IO.Path]::Combine($bundle,'evidence-manifest.json'))).Hash
        @($combined.Files.Path)|Should -Be @('PERFORMANCES_RESULTS.md','PERFORMANCES_RESULTS.json','PERFORMANCES_RESULTS.html')
    }

    It 'returns the written paths with the row and gap counts' {
        $bundle=& $script:newSmallBundle ([IO.Path]::Combine($TestDrive,'result')) ([ordered]@{'job/summary.json'=(& $script:gitSummary)})
        $output=[IO.Path]::Combine($TestDrive,'result-out')
        $result=Invoke-QuietScriptNewCorePerformanceReport -EvidenceRoot $bundle -OutputDirectory $output -Revision ('d'*40) -Suite Git -Confirm:$false
        $result.Markdown|Should -BeExactly ([IO.Path]::Combine($output,'PERFORMANCES_RESULTS.md'))
        $result.Html|Should -BeExactly ([IO.Path]::Combine($output,'PERFORMANCES_RESULTS.html'))
        $result.Json|Should -BeExactly ([IO.Path]::Combine($output,'PERFORMANCES_RESULTS.json'))
        $result.Rows|Should -Be 1
        $result.Gaps|Should -Be 0
    }
}
