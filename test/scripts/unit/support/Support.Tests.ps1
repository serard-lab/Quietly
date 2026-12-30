#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    foreach($name in @('TestWorkspace','Generators','Property','CiFixtures')){Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support',$name+'.psm1')) -Force -DisableNameChecking -ErrorAction Stop}
    $seed=Get-QuietTestSeed
}

Describe 'Generators' {
    It 'replays the same sequence for the same seed and differs for another seed' {
        $first=@(1..20|ForEach-Object -Begin {$random=New-QuietRandom 99} -Process {New-QuietFuzzPath $random})
        $again=@(1..20|ForEach-Object -Begin {$random=New-QuietRandom 99} -Process {New-QuietFuzzPath $random})
        $other=@(1..20|ForEach-Object -Begin {$random=New-QuietRandom 100} -Process {New-QuietFuzzPath $random})
        $again|Should -Be $first
        ($other -join '|')|Should -Not -Be ($first -join '|')
    }
    It 'reads a positive QUIETLY_TEST_SEED and falls back to the fixed seed otherwise' {
        $saved=$env:QUIETLY_TEST_SEED
        try{
            $env:QUIETLY_TEST_SEED='17';Get-QuietTestSeed|Should -Be 17
            foreach($value in @('','x','-3','0')){$env:QUIETLY_TEST_SEED=$value;Get-QuietTestSeed|Should -Be 61207}
        }finally{$env:QUIETLY_TEST_SEED=$saved}
    }
    It 'shuffles into a permutation and keeps subsets ordered' {
        $null=Invoke-QuietProperty -Name 'shuffle is a permutation' -Seed $seed -Count 100 -Generator {param($random)[pscustomobject]@{Random=$random;Items=@($count=$random.Next(0,12);if($count -gt 0){1..$count})}} -Property {param($case)
            $shuffled=Get-QuietShuffle $case.Random $case.Items
            $subset=Get-QuietRandomSubset $case.Random $case.Items
            (@($shuffled|Sort-Object) -join ',') -eq (@($case.Items) -join ',') -and (@($subset) -join ',') -eq (@($subset|Sort-Object) -join ',')
        }
    }
    It 'builds acyclic graphs rooted at Core' {
        $null=Invoke-QuietProperty -Name 'dag is acyclic' -Seed $seed -Count 100 -Generator {param($random)New-QuietRandomDag $random -Count $random.Next(1,9)} -Property {param($nodes)
            $nodes[0].Name -ceq 'Core' -and @($nodes[0].Requires).Count -eq 0 -and @(for($index=1;$index -lt $nodes.Count;$index++){
                $earlier=@($nodes[0..($index-1)].Name)
                if(@($nodes[$index].Requires|Where-Object {$earlier -notcontains $_}).Count -gt 0 -or $nodes[$index].Requires -notcontains 'Core'){'bad'}
            }).Count -eq 0
        }
    }
    It 'returns 64 hexadecimal characters for digests' {
        New-QuietRandomSha256 (New-QuietRandom 1)|Should -Match '^[0-9A-F]{64}$'
    }
    It 'rejects an empty candidate list' {
        {Get-QuietRandomItem (New-QuietRandom 1) @()}|Should -Throw -ExpectedMessage 'QuietRandomItemsEmpty'
    }
}

Describe 'Invoke-QuietProperty' {
    It 'returns the case count when the property holds' {
        Invoke-QuietProperty -Name 'holds' -Seed 1 -Count 25 -Generator {param($random)$random.Next()} -Property {param($value)$value -ge 0}|Should -Be 25
    }
    It 'shrinks to a minimal counterexample and names a replayable seed' {
        $failure={Invoke-QuietProperty -Name 'below 50' -Seed 3 -Count 200 -Generator {param($random)$random.Next(0,1000)} -Property {param($value)$value -lt 50} -Shrink {param($value)if($value -gt 0){$value-1}}}
        $failure|Should -Throw -ExpectedMessage '*PropertyFailed: below 50 seed=3 *counterexample=50:*'
    }
    It 'reports the same failing case for the same seed' {
        $capture={param($runSeed)try{Invoke-QuietProperty -Name 'odd' -Seed $runSeed -Count 50 -Generator {param($random)$random.Next(0,100)} -Property {param($value)$value % 7 -ne 3};'none'}catch{$_.Exception.Message}}
        (& $capture 11)|Should -BeExactly (& $capture 11)
    }
    It 'treats a thrown exception as a violation' {
        {Invoke-QuietProperty -Name 'throws' -Seed 1 -Count 1 -Generator {param($random)1} -Property {param($value)throw 'nope'}}|Should -Throw -ExpectedMessage '*: nope'
    }
}

Describe 'TestWorkspace' {
    It 'resolves the scripts root from QUIETLY_SCRIPTS_ROOT or the repository' {
        $saved=$env:QUIETLY_SCRIPTS_ROOT
        try{
            $env:QUIETLY_SCRIPTS_ROOT=$TestDrive;Get-QuietTestScriptsRoot|Should -Be ([IO.Path]::GetFullPath($TestDrive))
            $env:QUIETLY_SCRIPTS_ROOT=$null;[IO.File]::Exists([IO.Path]::Combine((Get-QuietTestScriptsRoot),'Invoke-ScriptsTests.ps1'))|Should -BeTrue
        }finally{$env:QUIETLY_SCRIPTS_ROOT=$saved}
    }
    It 'writes LF fixture files without a BOM' {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'a','b.txt')) "x`r`ny"
        [IO.File]::ReadAllBytes($path)|Should -Be ([byte[]]@(120,10,121))
    }
    It 'rejects an unsafe or missing library name' {
        {Import-QuietTestLibrary -Name '../Common'}|Should -Throw
        {Import-QuietTestLibrary -Name 'DoesNotExist'}|Should -Throw -ExpectedMessage 'QuietTestLibraryMissing: DoesNotExist'
    }
    It 'replaces a copy of the library in the scope of the caller, and keeps the functions of the tests themselves' {
        $scripts=[IO.Path]::Combine($TestDrive,'shadowed')
        $path=New-QuietTestFile ([IO.Path]::Combine($scripts,'lib','Shadow.psm1')) "function Get-Shadow{1}`nExport-ModuleMember -Function Get-Shadow"
        $saved=$env:QUIETLY_SCRIPTS_ROOT
        $import={param($command)(& $command -Name 'Shadow').Name}
        $command=Get-Command Import-QuietTestLibrary
        try{
            $env:QUIETLY_SCRIPTS_ROOT=$scripts
            $clean=New-Module -ScriptBlock {}
            & $clean $import $command|Should -BeExactly 'Shadow'
            & $clean $import $command|Should -BeExactly 'Shadow' -Because 'a repeated import replaces the previous one'
            $own=New-Module -ScriptBlock {function Get-Shadow{3}}
            & $own $import $command|Should -BeExactly 'Shadow'
            & $own {Get-Shadow}|Should -Be 3 -Because 'a function of the tests themselves is no copy of the library'
            # An argument completer that loads the library first leaves that copy in the scope all test files share.
            Get-Module Shadow -All|Remove-Module -Force
            $shared=New-Module -ScriptBlock {}
            & $shared {param($path)Import-Module $path -ErrorAction Stop} $path
            $stale=& $shared {Get-Command Get-Shadow}
            & $shared $import $command|Should -BeExactly 'Shadow'
            $visible=& $shared {Get-Command Get-Shadow}
            [object]::ReferenceEquals($visible.Module,$stale.Module)|Should -BeFalse
            [object]::ReferenceEquals($visible.Module,(Get-Module Shadow))|Should -BeTrue -Because 'doubles bound to the imported library must reach what the tests run'
        }finally{$env:QUIETLY_SCRIPTS_ROOT=$saved;Get-Module Shadow -All|Remove-Module -Force}
    }
    It 'removes a copy of the library that another checkout loaded into the scope of the caller' {
        # A checkout script that a test runs from a copy of the workspace imports its libraries from that copy.
        $scripts=[IO.Path]::Combine($TestDrive,'checkout')
        $text="function Get-Stray{1}`nExport-ModuleMember -Function Get-Stray"
        $null=New-QuietTestFile ([IO.Path]::Combine($scripts,'lib','Stray.psm1')) $text
        $copy=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'checkout-copy','scripts','lib','Stray.psm1')) $text
        $saved=$env:QUIETLY_SCRIPTS_ROOT
        try{
            $env:QUIETLY_SCRIPTS_ROOT=$scripts
            $shared=New-Module -ScriptBlock {}
            & $shared {param($path)Import-Module $path -ErrorAction Stop} $copy
            $library=& $shared {param($command)& $command -Name 'Stray'} (Get-Command Import-QuietTestLibrary)
            @(Get-Module -Name Stray -All|ForEach-Object {$_.Path})|Should -BeExactly @($library.Path) -Because 'a double bound by module name must find one copy'
            [object]::ReferenceEquals((& $shared {Get-Command Get-Stray}).Module,$library)|Should -BeTrue
        }finally{$env:QUIETLY_SCRIPTS_ROOT=$saved;Get-Module Stray -All|Remove-Module -Force}
    }
    It 'puts the library ahead of another library that re-exports its functions in the scope of the caller' {
        # A script that a test runs in this process imports Common into the scope all test files share, and Common
        # re-exports Start-CiProcess from its own copy of Ci.Process: doubles bound to Ci.Process would miss it.
        $scripts=[IO.Path]::Combine($TestDrive,'relayed')
        $null=New-QuietTestFile ([IO.Path]::Combine($scripts,'lib','Origin.psm1')) "function Get-Origin{1}`nfunction Get-Kept{2}`nExport-ModuleMember -Function Get-Origin,Get-Kept"
        $relay=New-QuietTestFile ([IO.Path]::Combine($scripts,'lib','Relay.psm1')) "Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'Origin.psm1')) -ErrorAction Stop`nExport-ModuleMember -Function Get-Origin"
        $saved=$env:QUIETLY_SCRIPTS_ROOT
        $import={param($command)& $command -Name 'Origin'}
        $command=Get-Command Import-QuietTestLibrary
        try{
            $env:QUIETLY_SCRIPTS_ROOT=$scripts
            $shared=New-Module -ScriptBlock {function Get-Kept{3}}
            & $shared {param($path)Import-Module $path -ErrorAction Stop} $relay
            (& $shared {Get-Command Get-Origin}).Module.Name|Should -BeExactly 'Relay' -Because 'the scope sees the function as one of the re-exporting library'
            $library=& $shared $import $command
            [object]::ReferenceEquals((& $shared {Get-Command Get-Origin}).Module,$library)|Should -BeTrue -Because 'doubles bound to the imported library must reach what the tests run'
            & $shared {Get-Kept}|Should -Be 3 -Because 'a function of the tests themselves is no copy of the library'
            # When that import cannot put the library first, the stale function is reported instead of run.
            Get-Module Origin,Relay -All|Remove-Module -Force
            $blocked=New-Module -ScriptBlock {}
            & $blocked {param($path)Import-Module $path -ErrorAction Stop} $relay
            & $blocked {function script:Import-Module{}}
            {& $blocked $import $command}|Should -Throw -ExpectedMessage 'QuietTestLibraryShadowed: Origin: Get-Origin'
        }finally{$env:QUIETLY_SCRIPTS_ROOT=$saved;Get-Module Origin,Relay -All|Remove-Module -Force}
    }
    It 'unloads the copy of the workspace when the scripts under test are another copy' {
        $workspace=[IO.Path]::Combine($TestDrive,'workspace-copy')
        $sandbox=[IO.Path]::Combine($TestDrive,'sandbox-copy')
        $text="function Get-Twin{1}`nExport-ModuleMember -Function Get-Twin"
        $workspaceLibrary=New-QuietTestFile ([IO.Path]::Combine($workspace,'scripts','lib','Twin.psm1')) $text
        $null=New-QuietTestFile ([IO.Path]::Combine($sandbox,'lib','Twin.psm1')) $text
        $savedScripts=$env:QUIETLY_SCRIPTS_ROOT;$savedWorkspace=$env:QUIETLY_WORKSPACE_ROOT
        try{
            $env:QUIETLY_WORKSPACE_ROOT=$workspace
            $env:QUIETLY_SCRIPTS_ROOT=$sandbox
            # A checkout script that a test runs imports the library of the workspace into the scope of another library.
            $null=New-Module -ScriptBlock {param($path)Import-Module $path -ErrorAction Stop} -ArgumentList $workspaceLibrary
            $library=Import-QuietTestLibrary -Name 'Twin'
            @(Get-Module -Name Twin -All|ForEach-Object {$_.Path})|Should -BeExactly @($library.Path) -Because 'a double bound by module name must find one copy'
        }finally{$env:QUIETLY_SCRIPTS_ROOT=$savedScripts;$env:QUIETLY_WORKSPACE_ROOT=$savedWorkspace;Get-Module Twin -All|Remove-Module -Force}
    }
    It 'keeps the functions of a scope that the requested library itself created to run the tests' {
        $scripts=[IO.Path]::Combine($TestDrive,'running')
        $runner=New-QuietTestFile ([IO.Path]::Combine($scripts,'lib','Runner.psm1')) "function New-RunnerScope{New-Module -Name RunnerScope -ScriptBlock {}}"
        $helper=New-QuietTestFile ([IO.Path]::Combine($scripts,'Helper.psm1')) "function Get-Helper{7}"
        $saved=$env:QUIETLY_SCRIPTS_ROOT
        try{
            $env:QUIETLY_SCRIPTS_ROOT=$scripts
            Import-Module $runner -Global -DisableNameChecking -ErrorAction Stop
            $running=Get-Module Runner
            $scope=New-RunnerScope
            $running.NestedModules|Should -Contain $scope
            & $scope {param($path)Import-Module $path -ErrorAction Stop} $helper
            $library=& $scope {param($command)& $command -Name 'Runner'} (Get-Command Import-QuietTestLibrary)
            [object]::ReferenceEquals($library,$running)|Should -BeFalse
            & $scope {Get-Helper}|Should -Be 7
        }finally{$env:QUIETLY_SCRIPTS_ROOT=$saved;Get-Module Runner,Helper -All|Remove-Module -Force}
    }
    It 'copies a fixture tree with its empty and read-only parts, and refuses a missing source or an existing destination' {
        $source=[IO.Path]::Combine($TestDrive,'copy-source')
        $null=New-QuietTestFile ([IO.Path]::Combine($source,'a','b.txt')) 'b'
        $null=New-QuietTestFile ([IO.Path]::Combine($source,'top.txt')) 'top'
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($source,'empty','inner'))
        $locked=[IO.Path]::Combine($source,'a','b.txt');[IO.File]::SetAttributes($locked,[IO.FileAttributes]::ReadOnly)
        $destination=[IO.Path]::Combine($TestDrive,'copy-destination')
        Copy-QuietTestDirectory -Source $source -Destination $destination|Should -BeExactly ([IO.Path]::GetFullPath($destination))
        [IO.File]::ReadAllText([IO.Path]::Combine($destination,'a','b.txt'))|Should -BeExactly 'b'
        [IO.File]::ReadAllText([IO.Path]::Combine($destination,'top.txt'))|Should -BeExactly 'top'
        [IO.Directory]::Exists([IO.Path]::Combine($destination,'empty','inner'))|Should -BeTrue
        [IO.File]::ReadAllText($locked)|Should -BeExactly 'b' -Because 'the source stays as it was'
        {Copy-QuietTestDirectory -Source $source -Destination $destination}|Should -Throw -ExpectedMessage ('QuietTestDirectoryExists: '+[IO.Path]::GetFullPath($destination))
        $missing=[IO.Path]::Combine($TestDrive,'copy-missing')
        {Copy-QuietTestDirectory -Source $missing -Destination ([IO.Path]::Combine($TestDrive,'copy-other'))}|Should -Throw -ExpectedMessage ('QuietTestDirectoryMissing: '+$missing)
        [IO.Directory]::Exists([IO.Path]::Combine($TestDrive,'copy-other'))|Should -BeFalse
    }
    It 'returns the child exit code and output' {
        $script=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'child.ps1')) 'param($Value) Write-Output "got $Value $env:QUIET_CHILD"; exit 3'
        $result=Invoke-QuietTestScript -ScriptPath $script -ArgumentList @('v') -Environment @{QUIET_CHILD='e'}
        $result.ExitCode|Should -Be 3
        $result.Output|Should -Match 'got v e'
        $result.TimedOut|Should -BeFalse
    }
}

Describe 'A child that exceeds its limit' {
    BeforeAll {
        # The child says something, then waits for a grandchild that never ends by itself.
        $script:slow=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'slow.ps1')) @"
[Console]::Out.WriteLine('last words')
& ([Environment]::ProcessPath) -NoProfile -NonInteractive -Command 'Start-Sleep 300 # grandchild'
"@
    }
    It 'lists its process tree and keeps its output' {
        $result=Invoke-QuietTestScript -ScriptPath $script:slow -TimeoutSeconds 8
        $result.TimedOut|Should -BeTrue
        $result.Output|Should -Match 'last words'
        $lines=$result.Processes -split "`n"
        $lines.Count|Should -Be 2
        $lines[0]|Should -Match 'slow\.ps1'
        $lines[1]|Should -Match ('^\d+ \(parent '+($lines[0] -split ' ')[0]+', \d+ s\) .*grandchild')
    }
    It 'fails an entry point with the tree and the last output' {
        $message=try{Invoke-QuietTestEntryPoint -ScriptPath $script:slow -Directory $TestDrive -TimeoutSeconds 8}catch{$_.Exception.Message}
        $message|Should -Match ('(?s)\AQuietTestEntryPointTimedOut: '+[regex]::Escape($script:slow)+'\nProcesses:\n.*grandchild.*\nLast output:\n.*last words')
    }
    It 'lists no process for a child that ends in time' {
        $quick=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'quick.ps1')) 'exit 0'
        (Invoke-QuietTestScript -ScriptPath $quick).Processes|Should -BeExactly ''
    }
}
Describe 'CiFixtures' {
    It 'builds catalogues with Core as the unique base, acyclic requirements and one suite and two projects per companion' {
        $null=Invoke-QuietProperty -Name 'ci-catalogue' -Seed $seed -Count 50 -Generator {param($random)New-QuietCiCatalogue $random} -Property {param($catalogue)
            $companions=$catalogue.Configuration.Companions
            if($catalogue.Configuration.Base -cne 'Core' -or @($companions.Values|Where-Object Image -CEQ base).Name -cne 'Core'){throw 'base'}
            $seen=[Collections.Generic.List[string]]::new()
            foreach($name in $companions.Keys){
                foreach($dependency in $companions[$name].requires){if($dependency -cnotin $seen){throw "forward edge $name>$dependency"}}
                if($name -cne 'Core' -and 'Core' -cnotin $companions[$name].requires){throw "core $name"}
                $seen.Add($name)
                if(@($catalogue.Configuration.Suites.Values|Where-Object Group -CEQ $name).Count -ne 1){throw "suite $name"}
                if(@($catalogue.Modules|Where-Object SolutionGroup -CEQ $name).Count -ne 2){throw "projects $name"}
            }
            if(@($catalogue.Modules).Count -ne 2*$companions.Count){throw 'only companion projects'}
            $true
        }
    }
    It 'returns owned paths under one project of the requested companion' {
        $random=New-QuietRandom 7;$catalogue=New-QuietCiCatalogue $random
        foreach($index in 1..30){
            $path=Get-QuietCiOwnedPath $random $catalogue 'Core'
            $path|Should -Match '\Asrc/Core/(src/Quietly|test/Quietly\.Tests)/[^/]'
        }
    }
    It 'replays the same catalogue for the same seed' {
        (ConvertTo-Json (New-QuietCiCatalogue (New-QuietRandom 11)) -Depth 6)|Should -BeExactly (ConvertTo-Json (New-QuietCiCatalogue (New-QuietRandom 11)) -Depth 6)
    }
}

Describe 'ScriptsTestRunnerFixture' {
    BeforeAll {
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','ScriptsTestRunnerFixture.psm1')) -Force -DisableNameChecking -ErrorAction Stop
        # Stands for the ScriptsTestWorkers library: a plan, a worker that reads its request, changes what a worker changes
        # and saves a status, and a worker that does not stop.
        $script:library=New-Module -Name QuietRunnerFixtureLibrary -ScriptBlock {
            function Get-QuietScriptsTestPlan{param($TestsRoot,$Kind,$Name)[pscustomobject]@{Files=@($TestsRoot);Kind=$Kind;Name=$Name}}
            function Invoke-FixtureWorker{
                param($RequestPath)
                $request=Get-Content -LiteralPath $RequestPath -Raw -ErrorAction Stop|ConvertFrom-Json
                $PSStyle.OutputRendering=if($PSStyle.OutputRendering -eq 'Ansi'){'PlainText'}else{'Ansi'}
                $env:QUIETLY_TEST_SEED='changed';$env:QUIETLY_SCRIPTS_ROOT='changed';$env:QUIETLY_WORKSPACE_ROOT='changed'
                Write-Host "seed $($request.Seed) of $($request.Label)"
                [IO.File]::WriteAllText([IO.Path]::Combine($request.RunDirectory,'status.json'),'{"State":"Success"}')
            }
            function Invoke-FixtureIdleWorker{param($RequestPath)}
        }
        # Stands for the same library once another one lists the failures for it, as ScriptsTestFailures does.
        $script:splitLibrary=New-Module -Name QuietRunnerFixtureSplitLibrary -ScriptBlock {
            $null=New-Module -Name QuietRunnerFixtureFailures -ScriptBlock {function Write-QuietScriptsTestFailures{param($Text) Write-Host "failure $Text"}}
            function Get-QuietScriptsTestPlan{param($TestsRoot,$Kind)[pscustomobject]@{Files=@($TestsRoot);Kind=$Kind}}
            function Invoke-FixtureWorker{param($RequestPath) Write-Host 'worker line';Write-QuietScriptsTestFailures -Text 'listed'}
        }
    }
    It 'creates a new workspace each time, with a unit test, an integration test and a library, and no run directory' {
        $first=New-QuietTestRunnerFixture -Root $TestDrive;$second=New-QuietTestRunnerFixture -Root $TestDrive
        $first.Root|Should -Not -BeExactly $second.Root
        [IO.Path]::GetDirectoryName($first.Root)|Should -BeExactly ([IO.Path]::GetFullPath($TestDrive))
        $first.Tests|Should -BeExactly ([IO.Path]::Combine($first.Root,'test','scripts'))
        foreach($file in @([IO.Path]::Combine($first.Tests,'unit','A.Tests.ps1'),[IO.Path]::Combine($first.Tests,'integration','B.Tests.ps1'),[IO.Path]::Combine($first.Scripts,'lib','Target.psm1'))){[IO.File]::Exists($file)|Should -BeTrue -Because $file}
        $first.Run|Should -BeExactly ([IO.Path]::Combine($first.Root,'run'))
        [IO.Directory]::Exists($first.Run)|Should -BeFalse
    }
    It 'names the symbol of each outcome' {
        $symbols=Get-QuietTestRunnerSymbols
        (@($symbols.Keys|Sort-Object) -join ',')|Should -BeExactly 'Failed,Inconclusive,Passed,Skipped'
        $symbols.Passed|Should -BeExactly ([string][char]0x2713)
    }
    It 'returns the lines of the library that lists the failures too' {
        $run=Invoke-QuietTestRunnerWorker -Module $splitLibrary -Root $TestDrive -Worker 'Invoke-FixtureWorker'
        $run.Lines|Should -Be @('worker line','failure listed')
        & $splitLibrary {(Get-Command Write-QuietScriptsTestFailures).Module}|ForEach-Object {& $_ {Get-Alias -Name Write-Host -Scope Script -ErrorAction Ignore}}|Should -BeNullOrEmpty -Because 'the double is removed'
    }
    It 'runs a worker over the default request and the given keys, returns what it saved and printed, and restores what it changed' {
        $saved=@{Rendering=$PSStyle.OutputRendering;Seed=$env:QUIETLY_TEST_SEED;Scripts=$env:QUIETLY_SCRIPTS_ROOT;Workspace=$env:QUIETLY_WORKSPACE_ROOT}
        $run=Invoke-QuietTestRunnerWorker -Module $library -Root $TestDrive -Worker 'Invoke-FixtureWorker' -Request @{Label='given'} -Filter @{Name='kept'}
        $run.Lines|Should -Be @('seed 77 of given')
        $run.Status.State|Should -BeExactly 'Success'
        $run.Summary|Should -BeNullOrEmpty
        $run.Plan.Kind,$run.Plan.Name|Should -Be @('All','kept')
        [IO.File]::Exists([IO.Path]::Combine($run.Run,'request.json'))|Should -BeTrue
        $PSStyle.OutputRendering|Should -Be $saved.Rendering
        $env:QUIETLY_TEST_SEED,$env:QUIETLY_SCRIPTS_ROOT,$env:QUIETLY_WORKSPACE_ROOT|Should -Be @($saved.Seed,$saved.Scripts,$saved.Workspace)
    }
    It 'gives the worker the doubles of the caller, which replace its own' {
        $script:printed=[Collections.Generic.List[string]]::new()
        $run=Invoke-QuietTestRunnerWorker -Module $library -Root $TestDrive -Worker 'Invoke-FixtureWorker' -Doubles @{'Write-Host'={param($Object)$script:printed.Add("own: $Object")}}
        $run.Lines|Should -BeNullOrEmpty
        $printed|Should -Be @('own: seed 77 of ')
    }
    It 'returns the error id of a worker that cannot read its request, and none for a worker that does not stop' {
        $rendering=$PSStyle.OutputRendering
        Get-QuietTestRunnerRequestError -Module $library -Root $TestDrive -Worker 'Invoke-FixtureWorker'|Should -BeExactly 'PathNotFound,Microsoft.PowerShell.Commands.GetContentCommand'
        Get-QuietTestRunnerRequestError -Module $library -Root $TestDrive -Worker 'Invoke-FixtureIdleWorker'|Should -BeExactly 'none'
        $PSStyle.OutputRendering|Should -Be $rendering
    }
}
