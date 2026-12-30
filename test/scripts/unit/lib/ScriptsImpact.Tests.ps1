#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name ScriptsImpact
    $seed=Get-QuietTestSeed
    # The PSMutant configuration of the given modules: Name, Tests (relative to test/scripts), and optional Inputs, Minutes,
    # Windows and Equivalent. Extra replaces top-level keys; Compress writes it on one line.
    $configJson={param([object[]]$Modules,[hashtable]$Extra=@{},[switch]$Compress)
        $document=[ordered]@{
            '_comment'='fixture';mutate=@($Modules|ForEach-Object {"scripts/lib/$($_.Name).psm1"});tests=[ordered]@{}
            operators=@('ArithmeticOperator','BinaryOperator','BitwiseOperator','BooleanLiteral','CaseSensitivity','ComparisonOperator','ConditionalBoundary','ConditionForcing','NegationRemoval','NumberBoundary','NumberLiteral','ReturnValue','StringLiteral','StringOperatorRemoval')
            sandboxSubtrees=@('scripts','test/scripts','.wsl');coveredLinesOnly=$true;thresholds=[ordered]@{high=100;low=100;break=100}
            equivalents=[ordered]@{};'_minutes'=[ordered]@{};'_inputs'=[ordered]@{}
            '_windows'=@($Modules|Where-Object {$_['Windows']}|ForEach-Object {"scripts/lib/$($_.Name).psm1"})
        }
        foreach($module in $Modules){
            $file="scripts/lib/$($module.Name).psm1"
            $document.tests[$file]=@($module.Tests|ForEach-Object {"test/scripts/$_"})
            if($module.Minutes){$document['_minutes'][$file]=$module.Minutes}
            if($module.Inputs){$document['_inputs'][$file]=@($module.Inputs)}
            if($module.Equivalent){$document.equivalents["${file}:Get-$($module.Name):1 -> 2"]='The value never reaches any caller of it.'}
        }
        foreach($key in $Extra.Keys){$document[$key]=$Extra[$key]}
        ConvertTo-Json -InputObject $document -Depth 6 -Compress:$Compress
    }
    $moduleA=@{Name='A';Tests=@('unit/A.Tests.ps1');Inputs=@('scripts/lib/C.psm1')}
    $moduleC=@{Name='C';Tests=@('unit/C.Tests.ps1')}
    # A fixture repository: a test runner and a mutation engine with their own libraries, two targets (A reads C as an
    # input), an entry point, a script data file, and tests that reach them directly, through imports, or by header.
    $files=[ordered]@{
        'scripts/Invoke-ScriptsTests.ps1'="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Runner.psm1'))"
        'scripts/Invoke-ScriptsMutation.ps1'="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Engine.psm1'))"
        'scripts/Entry.ps1'="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib','C.psm1'))"
        'scripts/data.json'='{}'
        'scripts/lib/Runner.psm1'='function Invoke-R { }'
        'scripts/lib/Engine.psm1'='function Invoke-E { }'
        'scripts/lib/A.psm1'="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'B.psm1'))`nfunction Get-A { }"
        'scripts/lib/B.psm1'='function Get-B { }'
        'scripts/lib/C.psm1'='function Get-C { }'
        'scripts/lib/Unused.psm1'='function Get-U { }'
        'scripts/lib/README.md'='# libs'
        'test/scripts/psmutant.config.json'=(& $configJson @($moduleA,$moduleC))
        'test/scripts/README.md'='# tests'
        'test/scripts/support/Helper.psm1'='function Get-H { }'
        'test/scripts/unit/A.Tests.ps1'="Import-QuietTestLibrary -Name A`nDescribe a { }"
        # D is reached only through C's unit test, not through C's module.
        'scripts/lib/D.psm1'='function Get-D { }'
        'test/scripts/unit/C.Tests.ps1'="`$null=Import-QuietTestLibrary 'C'`n`$null=Import-QuietTestLibrary 'D'`nDescribe c { }"
        'test/scripts/unit/All.Tests.ps1'="#requires -Version 7.6`n#ScriptsImpact: AllScripts`nDescribe all { }"
        'test/scripts/unit/Helper.ps1'='function Get-L { }'
        'test/scripts/unit/Quoted.Tests.ps1'="Describe q { It r { '#ScriptsImpact: AllScripts' } }"
        'test/scripts/integration/Entry.Tests.ps1'="#ScriptsImpact: RequiresBuild`nDescribe e { It r { & ([IO.Path]::Combine(`$root,'Entry.ps1')) } }"
    }
    $newFixture={
        $root=[IO.Path]::Combine($TestDrive,'repo-'+[guid]::NewGuid().ToString('N'))
        foreach($entry in $files.GetEnumerator()){$null=New-QuietTestFile ([IO.Path]::Combine([string[]](@($root)+$entry.Key.Split('/')))) $entry.Value}
        $root
    }
    # Runs a script in a new runspace with no enclosing try, optionally while a file is held without sharing. A .NET read
    # failure then ends the library call only when the library itself stops on errors; otherwise the call goes on and
    # returns a result built without that file. Returns the call's output.
    $withoutTry={param([string]$Locked,[string]$Script,[string]$Root)
        $lock=if($Locked){[IO.File]::Open($Locked,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)}
        $shell=[powershell]::Create()
        try{
            $null=$shell.AddScript($Script).AddArgument((Get-Module ScriptsImpact).Path).AddArgument($Root)
            $output=try{@($shell.Invoke())}catch{@()}
            ,[object[]]$output
        }finally{$shell.Dispose();if($lock){$lock.Dispose()}}
    }
    $allTests=@('integration/Entry.Tests.ps1','unit/A.Tests.ps1','unit/All.Tests.ps1','unit/C.Tests.ps1','unit/Quoted.Tests.ps1')
    # Paths whose change is decided by what reaches them, so the selection grows with the changed set.
    $selective=@('scripts/Entry.ps1','scripts/lib/A.psm1','scripts/lib/B.psm1','scripts/lib/C.psm1','scripts/lib/Unused.psm1','scripts/lib/README.md','test/scripts/unit/A.Tests.ps1','test/scripts/unit/C.Tests.ps1','test/scripts/integration/Entry.Tests.ps1','test/scripts/README.md')
}

Describe 'Get-QuietScriptsTestFiles' {
    It 'lists the unit and integration test files relative to the tests root, in ordinal order' {
        $root=& $newFixture
        Get-QuietScriptsTestFiles ([IO.Path]::Combine($root,'test','scripts'))|Should -Be $allTests
    }

    It 'returns nothing for a tests root without unit or integration directory' {
        @(Get-QuietScriptsTestFiles ([IO.Path]::Combine($TestDrive,'missing-'+[guid]::NewGuid().ToString('N')))).Count|Should -Be 0
    }
}

Describe 'Get-QuietScriptsImpact' {
    BeforeAll {$root=& $newFixture}

    It 'for <Path>, selects tests <Tests> and targets <Targets>' -ForEach @(
        @{Path='scripts/lib/B.psm1';Tests='unit/A.Tests.ps1,unit/All.Tests.ps1';Targets='A'}
        @{Path='scripts/lib/C.psm1';Tests='integration/Entry.Tests.ps1,unit/All.Tests.ps1,unit/C.Tests.ps1';Targets='A,C'}
        @{Path='scripts/lib/A.psm1';Tests='unit/A.Tests.ps1,unit/All.Tests.ps1';Targets='A'}
        @{Path='scripts/Entry.ps1';Tests='integration/Entry.Tests.ps1,unit/All.Tests.ps1';Targets=''}
        @{Path='scripts/lib/Unused.psm1';Tests='unit/All.Tests.ps1';Targets=''}
        @{Path='scripts/lib/D.psm1';Tests='unit/All.Tests.ps1,unit/C.Tests.ps1';Targets='C'}
        @{Path='test/scripts/unit/A.Tests.ps1';Tests='unit/A.Tests.ps1,unit/All.Tests.ps1';Targets='A'}
        @{Path='test/scripts/integration/Entry.Tests.ps1';Tests='integration/Entry.Tests.ps1,unit/All.Tests.ps1';Targets=''}
        @{Path='scripts/lib/README.md';Tests='';Targets=''}
        @{Path='test/scripts/README.md';Tests='';Targets=''}
    ) {
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @($Path)
        $impact.SchemaVersion|Should -Be 1
        $impact.AllTests|Should -BeFalse
        $impact.AllTargets|Should -BeFalse
        $impact.TestFiles -join ','|Should -BeExactly $Tests
        $impact.MutationTargets -join ','|Should -BeExactly $Targets
        ,$impact.TestFiles|Should -BeOfType [string[]]
        ,$impact.MutationTargets|Should -BeOfType [string[]]
    }

    It 'names one reason per selection, each starting with the changed path: <Path> is <Why>' -ForEach @(
        @{Path='scripts/lib/B.psm1';Name='unit/A.Tests.ps1';Selection='script-test';Why='ReachesScript'}
        @{Path='scripts/lib/B.psm1';Name='unit/All.Tests.ps1';Selection='script-test';Why='ReadsEveryScript'}
        @{Path='test/scripts/unit/C.Tests.ps1';Name='unit/C.Tests.ps1';Selection='script-test';Why='TestChanged'}
        @{Path='scripts/lib/C.psm1';Name='A';Selection='script-mutation';Why='ReachesTarget'}
    ) {
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @($Path)
        @($impact.Reasons).Count|Should -Be ($impact.TestFiles.Count+$impact.MutationTargets.Count)
        $rows=@($impact.Reasons|Where-Object {$_.Name -ceq $Name})
        $rows.Count|Should -Be 1
        $rows[0].Selection|Should -BeExactly $Selection
        $rows[0].Reason|Should -BeExactly ($Path+': '+$Why)
    }

    It 'does not take a quoted header for a declaration of its own' {
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('scripts/lib/Unused.psm1')
        $impact.TestFiles|Should -Not -Contain 'unit/Quoted.Tests.ps1'
    }

    It 'selects every test and every target when <Path> changes (<Why>)' -ForEach @(
        @{Path='scripts/data.json';Why='ScriptData'}
        @{Path='scripts/lib/Gone.psm1';Why='DeletedScriptInput'}
        @{Path='test/scripts/unit/Gone.Tests.ps1';Why='DeletedScriptInput'}
        @{Path='test/scripts/support/Helper.psm1';Why='SharedTestInput'}
        @{Path='test/scripts/psmutant.config.json';Why='SharedTestInput'}
        @{Path='test/scripts/unit/Helper.ps1';Why='SharedTestInput'}
        @{Path='scripts/lib/Runner.psm1';Why='TestRunnerChanged'}
        @{Path='scripts/Invoke-ScriptsTests.ps1';Why='TestRunnerChanged'}
    ) {
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('scripts/lib/B.psm1',$Path)
        $impact.AllTests|Should -BeTrue
        $impact.AllTargets|Should -BeTrue
        $impact.TestFiles|Should -Be $allTests
        $impact.MutationTargets -join ','|Should -BeExactly 'A,C'
        @($impact.Reasons|Where-Object {$_.Reason -cne ($Path+': '+$Why)}).Count|Should -Be 0 -Because 'the first reason that selects everything explains every selection'
    }

    It 'selects every target, and only the tests that reach it, when <Path> changes the mutation engine' -ForEach @(
        @{Path='scripts/lib/Engine.psm1'}
        @{Path='scripts/Invoke-ScriptsMutation.ps1'}
    ) {
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @($Path)
        $impact.AllTests|Should -BeFalse
        $impact.AllTargets|Should -BeTrue
        $impact.TestFiles -join ','|Should -BeExactly 'unit/All.Tests.ps1'
        $impact.MutationTargets -join ','|Should -BeExactly 'A,C'
        @($impact.Reasons|Where-Object Selection -CEQ 'script-mutation'|ForEach-Object {$_.Reason}|Sort-Object -Unique)|Should -Be @($Path+': MutationEngineChanged')
    }

    It 'selects only the added or edited modules of the configuration and their tests (<Action>)' -ForEach @(
        @{Action='addition';Expected='C'}
        @{Action='minutes';Expected='A'}
        @{Action='equivalent';Expected='A'}
        @{Action='inputs';Expected='A'}
        @{Action='Windows run';Expected='A'}
        @{Action='tests';Expected='C'}
        @{Action='tests in another case';Expected='A'}
        @{Action='formatting';Expected=''}
        @{Action='module order';Expected=''}
        @{Action='comment';Expected=''}
    ) {
        $path='test/scripts/psmutant.config.json'
        $baseline=switch($Action){
            'tests in another case' {& $configJson @(@{Name='A';Tests=@('unit/a.Tests.ps1');Inputs=@('scripts/lib/C.psm1')},$moduleC)}
            'comment' {& $configJson @($moduleA,$moduleC) @{'_comment'='another fixture'}}
            'addition' {& $configJson @($moduleA)}
            'minutes' {& $configJson @(($moduleA+@{Minutes=3}),$moduleC)}
            'equivalent' {& $configJson @(($moduleA+@{Equivalent=$true}),$moduleC)}
            'Windows run' {& $configJson @(($moduleA+@{Windows=$true}),$moduleC)}
            'inputs' {& $configJson @(@{Name='A';Tests=@('unit/A.Tests.ps1')},$moduleC)}
            'tests' {& $configJson @($moduleA,@{Name='C';Tests=@('unit/C.Tests.ps1','unit/A.Tests.ps1')})}
            'formatting' {& $configJson @($moduleA,$moduleC) -Compress}
            'module order' {& $configJson @($moduleC,$moduleA)}
        }
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @($path) -PreviousMutationConfig $baseline
        $impact.AllTests | Should -BeFalse
        $impact.AllTargets | Should -BeFalse
        ($impact.MutationTargets -join ',') | Should -BeExactly $Expected
        $expectedTest=if($Expected){"unit/$Expected.Tests.ps1"}else{''}
        ($impact.TestFiles -join ',') | Should -BeExactly $expectedTest
        foreach($reason in $impact.Reasons){$reason.Reason | Should -BeExactly "${path}: MutationTargetChanged"}
    }

    It 'keeps the shared-input fallback for <Case>' -ForEach @(
        @{Case='a removed module';Baseline={& $configJson @($moduleA,$moduleC,@{Name='Removed';Tests=@('unit/A.Tests.ps1')})}}
        @{Case='other operators';Baseline={& $configJson @($moduleA,$moduleC) @{operators=@('BooleanLiteral')}}}
        @{Case='another threshold';Baseline={& $configJson @($moduleA,$moduleC) @{thresholds=[ordered]@{high=100;low=100;break=90}}}}
        @{Case='a key of PSMutant that the current configuration drops';Baseline={& $configJson @($moduleA,$moduleC) @{timeoutFactor=6}}}
        @{Case='a baseline that is not JSON';Baseline={'@{Targets=@()}'}}
        @{Case='a baseline that is a JSON list';Baseline={'[1,2]'}}
        @{Case='a baseline that is a JSON number';Baseline={'1'}}
        @{Case='a baseline that is the JSON null';Baseline={'null'}}
        @{Case='a removed module whose path differs by case from a current one';Baseline={& $configJson @(@{Name='a';Tests=@('unit/A.Tests.ps1');Inputs=@('scripts/lib/C.psm1')},$moduleC)}}
        @{Case='a key that differs by case from a module key';Baseline={'{"Mutate":[],'+(& $configJson @($moduleA,$moduleC) -Compress).Substring(1)}}
        @{Case='a shared value in another case';Baseline={& $configJson @($moduleA,$moduleC) @{sandboxSubtrees=@('Scripts','test/scripts','.wsl')}}}
    ) {
        $path='test/scripts/psmutant.config.json'
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @($path) -PreviousMutationConfig (& $Baseline)
        $impact.AllTests | Should -BeTrue
        $impact.AllTargets | Should -BeTrue
        @($impact.Reasons|ForEach-Object {$_.Reason}|Sort-Object -Unique)|Should -Be @("${path}: SharedTestInput")
    }

    It 'compares a baseline that has no equivalents, _minutes or _windows section' {
        $baseline=(& $configJson @($moduleA,$moduleC) -Compress).Replace('"equivalents":{},"_minutes":{},','').Replace(',"_windows":[]','')
        $baseline|Should -Not -Match 'equivalents|_minutes|_windows'
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('test/scripts/psmutant.config.json') -PreviousMutationConfig $baseline
        $impact.AllTests -or $impact.AllTargets|Should -BeFalse
        $impact.TestFiles.Count+$impact.MutationTargets.Count|Should -Be 0
    }

    It 'reads a baseline of <Depth> nested containers: <Outcome>' -ForEach @(
        @{Depth=10;All=$false;Outcome='compared'}
        @{Depth=11;All=$true;Outcome='not comparable'}
    ) {
        $baseline=(& $configJson @($moduleA,$moduleC) -Compress).Replace('"_comment":"fixture"','"_comment":'+('['*($Depth-1))+'1'+(']'*($Depth-1)))
        $baseline|Should -Match '"_comment":\['
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('test/scripts/psmutant.config.json') -PreviousMutationConfig $baseline
        $impact.AllTests|Should -Be $All
        $impact.AllTargets|Should -Be $All
    }

    It 'takes the configuration path written in another case for a shared input' {
        $baseline=[IO.File]::ReadAllText([IO.Path]::Combine($root,'test','scripts','psmutant.config.json'))
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('test/scripts/PSMutant.config.json') -PreviousMutationConfig $baseline
        $impact.AllTests|Should -BeTrue
        $impact.AllTargets|Should -BeTrue
    }

    It 'tells the target and the tests of an edited module from those whose name differs by case' {
        $text='{"mutate":["scripts/lib/A.psm1","scripts/lib/a.psm1"],"_minutes":{}}'
        $current=[pscustomobject]@{
            Document=(ConvertFrom-Json -InputObject $text -AsHashtable)
            Modules=@(
                [pscustomobject]@{Name='A';Path='scripts/lib/A.psm1';Module='lib/A.psm1';UnitTestFiles=@('unit/A.Tests.ps1');Inputs=@();Minutes=1}
                [pscustomobject]@{Name='a';Path='scripts/lib/a.psm1';Module='lib/C.psm1';UnitTestFiles=@('unit/C.Tests.ps1');Inputs=@();Minutes=1}
            )
        }
        Mock -ModuleName ScriptsImpact Read-QuietScriptMutationConfig {$current}
        Mock -ModuleName ScriptsImpact Get-QuietScriptsTestFiles {'unit/A.Tests.ps1','unit/C.Tests.ps1','unit/c.Tests.ps1'}
        $baseline=$text.Replace('"_minutes":{}','"_minutes":{"scripts/lib/a.psm1":3}')
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('test/scripts/psmutant.config.json') -PreviousMutationConfig $baseline
        ($impact.TestFiles -join ',')|Should -BeExactly 'unit/C.Tests.ps1'
        ($impact.MutationTargets -join ',')|Should -BeExactly 'a'
    }

    It 'combines configuration targets with the tests and targets reached by changed scripts' {
        $path='test/scripts/psmutant.config.json'
        $baseline=& $configJson @(($moduleA+@{Minutes=3}),$moduleC)
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @($path,'scripts/lib/D.psm1') -PreviousMutationConfig $baseline
        ($impact.TestFiles -join ',') | Should -BeExactly 'unit/A.Tests.ps1,unit/All.Tests.ps1,unit/C.Tests.ps1'
        ($impact.MutationTargets -join ',') | Should -BeExactly 'A,C'
    }

    It 'selects nothing for no change' {
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @()
        $impact.TestFiles.Count+$impact.MutationTargets.Count+@($impact.Reasons).Count|Should -Be 0
        $impact.AllTests -or $impact.AllTargets|Should -BeFalse
        $empty=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @() -InputPaths @()
        $empty.TestFiles.Count+$empty.MutationTargets.Count|Should -Be 0
    }

    It 'selects every test and no target for an input path that no target declares' {
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @() -InputPaths @('.github/dependabot.yml')
        $impact.AllTests|Should -BeTrue
        $impact.AllTargets|Should -BeFalse
        $impact.TestFiles|Should -Be $allTests
        $impact.MutationTargets.Count|Should -Be 0
        @($impact.Reasons|ForEach-Object {$_.Selection+'|'+$_.Reason}|Sort-Object -Unique)|Should -Be @('script-test|.github/dependabot.yml: ScriptInputChanged')
    }

    It 'adds every test to what a changed script selects when an input path changes with it' {
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('scripts/lib/B.psm1') -InputPaths @('.github/dependabot.yml')
        $impact.TestFiles|Should -Be $allTests
        $impact.MutationTargets -join ','|Should -BeExactly 'A'
        @($impact.Reasons|Where-Object Selection -CEQ 'script-test'|ForEach-Object {$_.Reason}|Sort-Object -Unique)|Should -Be @('.github/dependabot.yml: ScriptInputChanged')
    }

    It 'keeps the reason of a script change that already selects everything when an input path changes with it' {
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('scripts/data.json') -InputPaths @('.github/dependabot.yml')
        $impact.AllTargets|Should -BeTrue
        @($impact.Reasons|ForEach-Object {$_.Reason}|Sort-Object -Unique)|Should -Be @('scripts/data.json: ScriptData')
    }

    It 'rejects the unsafe input path <Case>' -ForEach @(
        @{Case='empty';Path=''}
        @{Case='rooted';Path='/build/x.json'}
        @{Case='backslash';Path='build\x.json'}
        @{Case='parent';Path='build/../x.json'}
        @{Case='NUL';Path="build/x.json$([char]0)"}
    ) {
        {Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @() -InputPaths @('build/x.json',$Path)}|Should -Throw -ExpectedMessage 'ScriptsImpactPathInvalid'
    }

    It 'keeps the first reason that selects everything when <Later> follows it' -ForEach @(
        @{Later='test/scripts/support/Helper.psm1'}
        @{Later='scripts/lib/Runner.psm1'}
    ) {
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('scripts/data.json',$Later)
        $impact.TestFiles|Should -Be $allTests
        $impact.MutationTargets -join ','|Should -BeExactly 'A,C'
        @($impact.Reasons|ForEach-Object {$_.Reason}|Sort-Object -Unique)|Should -Be @('scripts/data.json: ScriptData')
    }

    It 'reads no reference and matches no input when no script changed' {
        Mock -ModuleName ScriptsImpact Get-QuietScriptReferences {throw 'ReferencesRead'}
        Mock -ModuleName ScriptsImpact Test-QuietScriptMutationInputMatch {throw 'InputsMatched'}
        $none=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @()
        $docs=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('scripts/lib/README.md','test/scripts/README.md')
        $none.TestFiles.Count+$none.MutationTargets.Count+$docs.TestFiles.Count+$docs.MutationTargets.Count|Should -Be 0
        Should -Invoke -ModuleName ScriptsImpact Get-QuietScriptReferences -Times 0 -Exactly
        Should -Invoke -ModuleName ScriptsImpact Test-QuietScriptMutationInputMatch -Times 0 -Exactly
    }

    It 'scans each file once for the whole selection' {
        $scanned=[Collections.Generic.List[string]]::new()
        $real=& (Get-Module ScriptsImpact) {Get-Command Get-QuietScriptReferences}
        Mock -ModuleName ScriptsImpact Get-QuietScriptReferences {$scanned.Add($Path);& $real -ScriptsRoot $ScriptsRoot -Path $Path}
        $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('scripts/lib/B.psm1','scripts/lib/D.psm1')
        $impact.TestFiles -join ','|Should -BeExactly 'unit/A.Tests.ps1,unit/All.Tests.ps1,unit/C.Tests.ps1'
        @($scanned|Group-Object|Where-Object Count -GT 1).Count|Should -Be 0
        $scanned|Should -Contain ([IO.Path]::GetFullPath([IO.Path]::Combine($root,'scripts','lib','B.psm1'))) -Because 'a file reached from a start is scanned too'
    }

    Context 'on a variant of the fixture' {
        BeforeAll {
            # The fixture with some files replaced, added or, for a null value, left out.
            $variant={param([hashtable]$Changes)
                $variantRoot=[IO.Path]::Combine($TestDrive,'variant-'+[guid]::NewGuid().ToString('N'))
                $merged=[ordered]@{};foreach($entry in $files.GetEnumerator()){$merged[$entry.Key]=$entry.Value}
                foreach($entry in $Changes.GetEnumerator()){$merged[$entry.Key]=$entry.Value}
                foreach($entry in $merged.GetEnumerator()){if($null -ne $entry.Value){$null=New-QuietTestFile ([IO.Path]::Combine([string[]](@($variantRoot)+$entry.Key.Split('/')))) $entry.Value}}
                $variantRoot
            }
            $reasonOf={param($Impact,[string]$Name)@($Impact.Reasons|Where-Object Name -CEQ $Name|ForEach-Object {$_.Reason}) -join '|'}
        }

        It 'selects, for a script that a support module names, the tests that hold the name of that module: <Case>' -ForEach @(
            @{Case='its file name';Holder="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'..','support','Helper.psm1'))";Reached=$true}
            @{Case='its name without the extension, for a path built at run time';Holder="foreach(`$name in 'Helper'){Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'..','support',`$name+'.psm1'))}";Reached=$true}
            @{Case='the name of a support module that holds it';Holder="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'..','support','Relay.psm1'))";Reached=$true}
            @{Case='the name of another support module';Holder="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'..','support','Apart.psm1'))";Reached=$false}
            @{Case='its name in another case';Holder="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'..','support','helper.psm1'))";Reached=$false}
            @{Case='no name of a support module';Holder='';Reached=$false}
        ) {
            $variantRoot=& $variant @{
                # The module holds its own name too.
                'test/scripts/support/Helper.psm1'="# Helper`nImport-QuietTestLibrary -Name Unused`nfunction Get-H { }"
                'test/scripts/support/Relay.psm1'="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'Helper.psm1'))"
                'test/scripts/support/Apart.psm1'='function Get-P { }'
                'test/scripts/unit/C.Tests.ps1'=$Holder+"`n`$null=Import-QuietTestLibrary 'C'`nDescribe c { }"
            }
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('scripts/lib/Unused.psm1')
            $impact.AllTests|Should -BeFalse -Because 'a support module is not the test runner'
            $impact.AllTargets|Should -BeFalse
            $impact.TestFiles -join ','|Should -BeExactly $(if($Reached){'unit/All.Tests.ps1,unit/C.Tests.ps1'}else{'unit/All.Tests.ps1'})
            $impact.MutationTargets -join ','|Should -BeExactly $(if($Reached){'C'}else{''}) -Because 'a target follows its unit tests'
            & $reasonOf $impact 'unit/C.Tests.ps1'|Should -BeExactly $(if($Reached){'scripts/lib/Unused.psm1: ReachesScript'}else{''})
            & $reasonOf $impact 'C'|Should -BeExactly $(if($Reached){'scripts/lib/Unused.psm1: ReachesTarget'}else{''})
        }

        It 'takes no test file that another test names for a support module' {
            $variantRoot=& $variant @{'test/scripts/unit/A.Tests.ps1'="# The same cases as C.Tests.ps1.`nImport-QuietTestLibrary -Name A`nDescribe a { }"}
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('scripts/lib/D.psm1')
            $impact.TestFiles -join ','|Should -BeExactly 'unit/All.Tests.ps1,unit/C.Tests.ps1' -Because 'only the modules of support/ are reached by their name'
            $impact.MutationTargets -join ','|Should -BeExactly 'C'
        }

        It 'selects every test that holds the name of the support module, and no other' {
            $load="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'..','support','Helper.psm1'))`n"
            $variantRoot=& $variant @{
                'test/scripts/support/Helper.psm1'="Import-QuietTestLibrary -Name Unused`nfunction Get-H { }"
                'test/scripts/unit/A.Tests.ps1'=$load+"Import-QuietTestLibrary -Name A`nDescribe a { }"
                'test/scripts/integration/Entry.Tests.ps1'=$load+'Describe e { }'
            }
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('scripts/lib/Unused.psm1')
            $impact.TestFiles -join ','|Should -BeExactly 'integration/Entry.Tests.ps1,unit/A.Tests.ps1,unit/All.Tests.ps1'
            $impact.MutationTargets -join ','|Should -BeExactly 'A'
        }

        It 'selects a target whose module alone reaches the changed script' {
            $variantRoot=& $variant @{
                'scripts/lib/E.psm1'="Import-QuietTestLibrary -Name Unused`nfunction Get-E { }"
                'test/scripts/unit/E.Tests.ps1'='Describe e { }'
                'test/scripts/psmutant.config.json'=(& $configJson @(@{Name='E';Tests=@('unit/E.Tests.ps1')}))
            }
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('scripts/lib/Unused.psm1')
            $impact.MutationTargets -join ','|Should -BeExactly 'E'
            & $reasonOf $impact 'E'|Should -BeExactly 'scripts/lib/Unused.psm1: ReachesTarget'
            $impact.TestFiles -join ','|Should -BeExactly 'unit/All.Tests.ps1' -Because 'the unit test of E names nothing'
        }

        It 'selects a target when its second unit test file changes' {
            $variantRoot=& $variant @{'test/scripts/psmutant.config.json'=(& $configJson @(@{Name='A';Tests=@('unit/C.Tests.ps1','unit/A.Tests.ps1')}))}
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('test/scripts/unit/A.Tests.ps1')
            & $reasonOf $impact 'A'|Should -BeExactly 'test/scripts/unit/A.Tests.ps1: ReachesTarget'
        }

        It 'names the first changed path that one of the Inputs globs matches' {
            $variantRoot=& $variant @{
                'scripts/tools/One.ps1'='# one'
                'scripts/tools/Two.ps1'='# two'
                'test/scripts/psmutant.config.json'=(& $configJson @(@{Name='C';Tests=@('unit/C.Tests.ps1');Inputs=@('scripts/tools/*.ps1')}))
            }
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('scripts/tools/Two.ps1','scripts/tools/One.ps1')
            & $reasonOf $impact 'C'|Should -BeExactly 'scripts/tools/Two.ps1: ReachesTarget'
        }

        It 'selects every test, and only the targets whose Inputs match, for input paths outside the scripts' {
            $variantRoot=& $variant @{'test/scripts/psmutant.config.json'=(& $configJson @($moduleA,@{Name='C';Tests=@('unit/C.Tests.ps1');Inputs=@('.wsl/*.conf')}))}
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @() -InputPaths @('.github/workflows/release.yml','.wsl/machine.conf','.wsl/other.conf')
            $impact.AllTests|Should -BeTrue
            $impact.AllTargets|Should -BeFalse
            $impact.TestFiles|Should -Be $allTests
            $impact.MutationTargets -join ','|Should -BeExactly 'C'
            & $reasonOf $impact 'C'|Should -BeExactly '.wsl/machine.conf: ReachesTarget'
            @($impact.Reasons|Where-Object Selection -CEQ 'script-test'|ForEach-Object {$_.Reason}|Sort-Object -Unique)|Should -Be @('.github/workflows/release.yml: ScriptInputChanged')
        }

        It 'matches the Inputs of a target against the changed scripts before the input paths' {
            $variantRoot=& $variant @{
                'scripts/tools/One.ps1'='# one'
                'test/scripts/psmutant.config.json'=(& $configJson @(@{Name='C';Tests=@('unit/C.Tests.ps1');Inputs=@('scripts/tools/*.ps1','.wsl/*.conf')}))
            }
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('scripts/tools/One.ps1') -InputPaths @('.wsl/machine.conf')
            & $reasonOf $impact 'C'|Should -BeExactly 'scripts/tools/One.ps1: ReachesTarget'
            & $reasonOf $impact 'unit/A.Tests.ps1'|Should -BeExactly '.wsl/machine.conf: ScriptInputChanged'
        }

        It 'takes <Path>, whose extension is written in another case, for <Why>' -ForEach @(
            @{Path='test/scripts/unit/Lower.tests.ps1';Why='SharedTestInput'}
            @{Path='scripts/lib/Upper.PSM1';Why='ScriptData'}
            @{Path='scripts/Upper.PS1';Why='ScriptData'}
        ) {
            $variantRoot=& $variant @{$Path='# another case'}
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @($Path)
            $impact.AllTests|Should -BeTrue
            & $reasonOf $impact 'unit/C.Tests.ps1'|Should -BeExactly ($Path+': '+$Why)
            & $reasonOf $impact 'C'|Should -BeExactly ($Path+': '+$Why)
        }

        It 'does not take a changed script for the module of a target whose path differs by case' {
            $variantRoot=& $variant @{}
            $lower=[IO.Path]::Combine($variantRoot,'scripts','lib','a.psm1')
            # A file system that ignores case already answers with A.psm1.
            if(![IO.File]::Exists($lower)){$null=New-QuietTestFile $lower 'function Get-Lower { }'}
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('scripts/lib/a.psm1')
            $impact.MutationTargets -join ','|Should -BeExactly ''
            $impact.TestFiles -join ','|Should -BeExactly 'unit/All.Tests.ps1'
        }

        It 'does not take a header written in another case for the declaration' {
            $variantRoot=& $variant @{'test/scripts/unit/LowerHeader.Tests.ps1'="#scriptsimpact: allscripts`nDescribe l { }"}
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('scripts/lib/Unused.psm1')
            $impact.TestFiles -join ','|Should -BeExactly 'unit/All.Tests.ps1'
        }

        It 'names the first changed path for a test that reads every script' {
            $impact=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('scripts/lib/Unused.psm1','scripts/lib/B.psm1')
            & $reasonOf $impact 'unit/All.Tests.ps1'|Should -BeExactly 'scripts/lib/Unused.psm1: ReadsEveryScript'
        }

        It 'reports a missing <Name> only when a script changed' -ForEach @(
            @{Name='Invoke-ScriptsTests.ps1'}
            @{Name='Invoke-ScriptsMutation.ps1'}
        ) {
            $variantRoot=& $variant @{('scripts/'+$Name)=$null}
            {Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('scripts/lib/B.psm1')}|Should -Throw -ExpectedMessage ('ScriptsImpactEntryPointMissing: '+$Name)
            (Get-QuietScriptsImpact -WorkspaceRoot $variantRoot -ChangedPaths @('scripts/lib/README.md')).TestFiles.Count|Should -Be 0
        }
    }

    It 'stops at an unreadable test file instead of returning a partial selection' {
        $script='param($Module,$Root) Import-Module $Module -DisableNameChecking; Get-QuietScriptsImpact -WorkspaceRoot $Root -ChangedPaths @(''scripts/lib/Unused.psm1'')'
        $readable=& $withoutTry '' $script $root
        $readable.Count|Should -Be 1
        $readable[0].TestFiles -join ','|Should -BeExactly 'unit/All.Tests.ps1'
        (& $withoutTry ([IO.Path]::Combine($root,'test','scripts','unit','Quoted.Tests.ps1')) $script $root).Count|Should -Be 0
    }

    It 'rejects the unsafe path <Case>' -ForEach @(
        @{Case='empty';Path=''}
        @{Case='rooted';Path='/scripts/lib/A.psm1'}
        @{Case='backslash';Path='scripts\lib\A.psm1'}
        @{Case='parent';Path='scripts/../src/x.ps1'}
        @{Case='NUL';Path="scripts/lib/A.psm1$([char]0)"}
    ) {
        {Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @('scripts/lib/B.psm1',$Path)}|Should -Throw -ExpectedMessage 'ScriptsImpactPathInvalid'
    }

    It 'rejects <Path>, outside scripts/ and test/scripts/' -ForEach @(
        @{Path='src/Core/x.ps1'}
        @{Path='test/other/x.Tests.ps1'}
        @{Path='Scripts/lib/A.psm1'}
        @{Path='scriptsx/A.psm1'}
    ) {
        {Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @($Path)}|Should -Throw -ExpectedMessage ('ScriptsImpactPathOutsideScripts: '+$Path)
    }

    It 'only grows when a change is added, whatever the order of the changes' {
        Invoke-QuietProperty -Name 'scripts impact is monotonic and order invariant' -Seed $seed -Count 25 -Generator {
            param([Random]$Random)
            $first=[string[]](Get-QuietRandomSubset -Random $Random -Items $selective)
            [pscustomobject]@{First=$first;Added=(Get-QuietRandomItem -Random $Random -Items $selective);Shuffled=[string[]](Get-QuietShuffle -Random $Random -Items (@($first)+@('scripts/lib/B.psm1')))}
        } -Property {
            param($Case)
            $before=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @($Case.First)
            $after=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths (@($Case.First)+@($Case.Added))
            foreach($name in $before.TestFiles){if($name -cnotin $after.TestFiles){throw "test $name lost"}}
            foreach($name in $before.MutationTargets){if($name -cnotin $after.MutationTargets){throw "target $name lost"}}
            $ordered=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths (@($Case.First)+@('scripts/lib/B.psm1'))
            $shuffled=Get-QuietScriptsImpact -WorkspaceRoot $root -ChangedPaths @($Case.Shuffled)
            ($ordered.TestFiles -join ',') -ceq ($shuffled.TestFiles -join ',') -and ($ordered.MutationTargets -join ',') -ceq ($shuffled.MutationTargets -join ',')
        }|Should -Be 25
    }
}

Describe 'Compare-QuietScriptMutationConfig' {
    BeforeAll {
        # Compares a baseline text with a current configuration made of the given document alone.
        $compare={param([string]$Previous,[Collections.IDictionary]$Document)
            $modules=@($Document['mutate']|ForEach-Object {[pscustomobject]@{Path=$_;Name=[IO.Path]::GetFileNameWithoutExtension($_)}})
            & (Get-Module ScriptsImpact) {param($Previous,$Current) Compare-QuietScriptMutationConfig -Previous $Previous -Current $Current} $Previous ([pscustomobject]@{Document=$Document;Modules=$modules})
        }
    }

    It 'takes a module for added when the baseline holds only a path that differs by case' {
        $document=@{mutate=@('scripts/lib/A.psm1','scripts/lib/a.psm1')}
        (& $compare '{"mutate":["scripts/lib/a.psm1"]}' $document).ChangedNames -join ','|Should -BeExactly 'A'
    }

    It 'keeps the equivalents of a module apart from those of a module whose path starts with its own' {
        $document=@{mutate=@('scripts/lib/A.psm1','scripts/lib/A.psm1.psm1');equivalents=@{'scripts/lib/A.psm1.psm1:Get-A:1 -> 2'='The value never reaches any caller of it.'}}
        $previous='{"mutate":["scripts/lib/A.psm1","scripts/lib/A.psm1.psm1"],"equivalents":{}}'
        (& $compare $previous $document).ChangedNames -join ','|Should -BeExactly 'A.psm1'
    }

    It 'returns a typed empty list when no module changed' {
        $result=& $compare '{"mutate":["scripts/lib/A.psm1"]}' @{mutate=@('scripts/lib/A.psm1')}
        ,$result.ChangedNames|Should -BeOfType [string[]]
        $result.ChangedNames.Count|Should -Be 0
    }
}

Describe 'Test-QuietScriptsTestsRequireBuild' {
    BeforeAll {
        $testsRoot=[IO.Path]::Combine((& $newFixture),'test','scripts')
        # A header in another case declares nothing.
        $null=New-QuietTestFile ([IO.Path]::Combine($testsRoot,'unit','LowerHeader.Tests.ps1')) "#scriptsimpact: requiresbuild`nDescribe l { }"
    }

    It 'requires the build for <Case>: <Expected>' -ForEach @(
        @{Case='every test';Kind='All';Path=@();Expected=$true}
        @{Case='every test, the kind in lower case';Kind='all';Path=@();Expected=$true}
        @{Case='the declaring file named in another case';Kind='All';Path=@('integration/entry.tests.ps1');Expected=$false}
        @{Case='the unit tests';Kind='Unit';Path=@();Expected=$false}
        @{Case='the integration tests';Kind='Integration';Path=@();Expected=$true}
        @{Case='a kind in lower case';Kind='integration';Path=@();Expected=$true}
        @{Case='the directory that holds the declaring file';Kind='All';Path=@('integration');Expected=$true}
        @{Case='a directory with separators';Kind='All';Path=@('\integration\');Expected=$true}
        @{Case='a file with a Windows separator';Kind='All';Path=@('integration\Entry.Tests.ps1');Expected=$true}
        @{Case='the declaring file';Kind='All';Path=@('integration/Entry.Tests.ps1');Expected=$true}
        @{Case='a partial directory name';Kind='All';Path=@('integ');Expected=$false}
        @{Case='other files';Kind='All';Path=@('unit','unit/A.Tests.ps1');Expected=$false}
        @{Case='a declaring file outside the kind';Kind='Unit';Path=@('integration/Entry.Tests.ps1');Expected=$false}
        @{Case='a path that names no test';Kind='All';Path=@('unit/Missing.Tests.ps1');Expected=$false}
    ) {
        Test-QuietScriptsTestsRequireBuild -TestsRoot $testsRoot -Kind $Kind -Path $Path|Should -BeExactly $Expected
    }

    It 'requires the build for every test by default' {
        Test-QuietScriptsTestsRequireBuild -TestsRoot $testsRoot|Should -BeTrue
    }

    It 'ignores a quoted header' {
        Test-QuietScriptsTestsRequireBuild -TestsRoot $testsRoot -Path @('unit/Quoted.Tests.ps1')|Should -BeFalse
    }
}

Describe 'Resolve-QuietScriptsCiSelection' {
    BeforeAll {$root=& $newFixture}

    It 'expands the full scope to every test, kept as all, and every target in catalogue order' {
        $selection=Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope full -Tests all -Targets all
        $selection.AllTests|Should -BeTrue
        $selection.TestFiles|Should -Be $allTests
        $selection.MutationTargets -join ','|Should -BeExactly 'A,C'
        $selection.RequiresBuild|Should -BeTrue -Because 'integration/Entry.Tests.ps1 declares the build'
    }
    It 'deals the selected targets <Targets> into <Count> batches on its Minutes: <Expected>' -ForEach @(
        @{Targets='all';Count=8;Expected='batch-01=A;batch-02=C'}
        @{Targets='all';Count=1;Expected='batch-01=A,C'}
        @{Targets='["C"]';Count=2;Expected='batch-02=C'}
        @{Targets='[]';Count=8;Expected=''}
    ) {
        $selection=Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope scripts -Tests '[]' -Targets $Targets -MutationBatchCount $Count
        (@($selection.MutationBatches|ForEach-Object {$_.Name+'='+($_.Targets -join ',')}) -join ';')|Should -BeExactly $Expected
        ,$selection.MutationBatches|Should -BeOfType [object[]] -Because 'one batch still serializes as a JSON array'
    }

    It 'deals on the declared minutes, into sixteen batches by default' {
        $path=[IO.Path]::Combine($root,'test','scripts','psmutant.config.json')
        $original=[IO.File]::ReadAllText($path)
        try{
            [IO.File]::WriteAllText($path,(& $configJson @($moduleA,($moduleC+@{Minutes=2}))))
            $selection=Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope full -Tests all -Targets all
            (@($selection.MutationBatches|ForEach-Object {$_.Name+'='+($_.Targets -join ',')}) -join ';')|Should -BeExactly 'batch-01=C;batch-02=A' -Because 'the longest target is dealt first'
            $names=1..17|ForEach-Object {'T'+$_}
            foreach($name in $names){$null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib',"$name.psm1")) "function Get-$name { }"}
            [IO.File]::WriteAllText($path,(& $configJson @($names|ForEach-Object {@{Name=$_;Tests=@('unit/A.Tests.ps1')}})))
            $selection=Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope full -Tests all -Targets all
            $selection.MutationBatches.Count|Should -Be 16
            $selection.MutationBatches[0].Targets -join ','|Should -BeExactly 'T1,T17'
        }
        finally{[IO.File]::WriteAllText($path,$original)}
    }

    It 'keeps the scripts selection <Tests> / <Targets> in catalogue order, building only for a test that declares it' -ForEach @(
        @{Tests='["unit/C.Tests.ps1","unit/A.Tests.ps1"]';Targets='["C","A"]';Files='unit/A.Tests.ps1,unit/C.Tests.ps1';Names='A,C';Build=$false}
        @{Tests='["integration/Entry.Tests.ps1"]';Targets='[]';Files='integration/Entry.Tests.ps1';Names='';Build=$true}
        @{Tests='[]';Targets='["C"]';Files='';Names='C';Build=$false}
        @{Tests='[]';Targets='all';Files='';Names='A,C';Build=$false}
    ) {
        $selection=Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope scripts -Tests $Tests -Targets $Targets
        $selection.AllTests|Should -BeFalse
        $selection.TestFiles -join ','|Should -BeExactly $Files
        $selection.MutationTargets -join ','|Should -BeExactly $Names
        $selection.RequiresBuild|Should -Be $Build
        ,$selection.TestFiles|Should -BeOfType [string[]]
        ,$selection.MutationTargets|Should -BeOfType [string[]]
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='an unknown scope';Scope='Full';Tests='all';Targets='all';Message='ToolingScopeInvalid'}
        @{Case='a full scope with selected tests';Scope='full';Tests='[]';Targets='all';Message='ToolingFullScopeSelectsAll'}
        @{Case='a full scope with selected targets';Scope='full';Tests='all';Targets='["A"]';Message='ToolingFullScopeSelectsAll'}
        @{Case='a value that is not JSON';Scope='scripts';Tests='All';Targets='all';Message='ScriptsCiSelectionInvalid'}
        @{Case='a JSON string';Scope='scripts';Tests='"unit/A.Tests.ps1"';Targets='all';Message='ScriptsCiSelectionInvalid'}
        @{Case='a JSON object';Scope='scripts';Tests='all';Targets='{"A":1}';Message='ScriptsCiSelectionInvalid'}
        @{Case='a number in the list';Scope='scripts';Tests='[1]';Targets='all';Message='ScriptsCiSelectionInvalid'}
        @{Case='an empty name';Scope='scripts';Tests='all';Targets='[""]';Message='ScriptsCiSelectionInvalid'}
        @{Case='an unknown test file';Scope='scripts';Tests='["unit/Helper.ps1"]';Targets='all';Message='ScriptsCiTestUnknown: unit/Helper.ps1'}
        @{Case='a test name of another case';Scope='scripts';Tests='["unit/a.Tests.ps1"]';Targets='all';Message='ScriptsCiTestUnknown: unit/a.Tests.ps1'}
        @{Case='an unknown target';Scope='scripts';Tests='all';Targets='["A","B"]';Message='ScriptsCiTargetUnknown: B'}
        @{Case='a target name of another case';Scope='scripts';Tests='all';Targets='["a"]';Message='ScriptsCiTargetUnknown: a'}
        @{Case='a full scope with tests selected in another case';Scope='full';Tests='All';Targets='all';Message='ToolingFullScopeSelectsAll'}
        @{Case='a full scope with targets selected in another case';Scope='full';Tests='all';Targets='All';Message='ToolingFullScopeSelectsAll'}
    ) {
        {Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope $Scope -Tests $Tests -Targets $Targets}|Should -Throw -ExpectedMessage $Message
    }

    It 'selects a test file and a target apart from those whose name differs by case' {
        Mock -ModuleName ScriptsImpact Get-QuietScriptsTestFiles {'unit/A.Tests.ps1','unit/a.Tests.ps1'}
        Mock -ModuleName ScriptsImpact Read-QuietScriptMutationConfig {[pscustomobject]@{Modules=@([pscustomobject]@{Name='A';Minutes=1;Windows=$true},[pscustomobject]@{Name='a';Minutes=1;Windows=$true})}}
        $selection=Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope scripts -Tests '["unit/A.Tests.ps1"]' -Targets '["a"]'
        $selection.TestFiles -join ','|Should -BeExactly 'unit/A.Tests.ps1'
        $selection.MutationTargets -join ','|Should -BeExactly 'a'
        $selection.WindowsMutationTargets -join ','|Should -BeExactly 'a'
    }

    It 'deals the Windows modules of the selection <Targets>: <Batches>' -ForEach @(
        @{Targets='all';Names='T1,T3,T4';Batches='windows-01=T3;windows-02=T1,T4'}
        @{Targets='["T4","T2"]';Names='T4';Batches='windows-02=T4'}
        @{Targets='["T2"]';Names='';Batches=''}
        @{Targets='[]';Names='';Batches=''}
    ) {
        $own=& $newFixture
        foreach($name in 'T1','T2','T3','T4'){$null=New-QuietTestFile ([IO.Path]::Combine($own,'scripts','lib',"$name.psm1")) "function Get-$name { }"}
        $modules=@(
            @{Name='T1';Tests=@('unit/A.Tests.ps1');Windows=$true}
            @{Name='T2';Tests=@('unit/A.Tests.ps1');Minutes=9}
            @{Name='T3';Tests=@('unit/A.Tests.ps1');Minutes=5;Windows=$true}
            @{Name='T4';Tests=@('unit/A.Tests.ps1');Windows=$true}
        )
        [IO.File]::WriteAllText([IO.Path]::Combine($own,'test','scripts','psmutant.config.json'),(& $configJson $modules))
        $selection=Resolve-QuietScriptsCiSelection -WorkspaceRoot $own -Scope scripts -Tests '[]' -Targets $Targets
        $selection.WindowsMutationTargets -join ','|Should -BeExactly $Names
        ,$selection.WindowsMutationTargets|Should -BeOfType [string[]]
        (@($selection.WindowsMutationBatches|ForEach-Object {$_.Name+'='+($_.Targets -join ',')}) -join ';')|Should -BeExactly $Batches
        ,$selection.WindowsMutationBatches|Should -BeOfType [object[]] -Because 'one batch still serializes as a JSON array'
        $single=Resolve-QuietScriptsCiSelection -WorkspaceRoot $own -Scope scripts -Tests '[]' -Targets $Targets -WindowsMutationBatchCount 1
        (@($single.WindowsMutationBatches|ForEach-Object {$_.Name+'='+($_.Targets -join ',')}) -join ';')|Should -BeExactly $(if($Names){"windows-01=$Names"}else{''})
    }

    It 'deals no Windows batch when the configuration lists no Windows module' {
        $selection=Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope full -Tests all -Targets all
        $selection.WindowsMutationTargets.Count+$selection.WindowsMutationBatches.Count|Should -Be 0
    }

    It 'runs the tests with the worker counts <Workers>: <Expected>' -ForEach @(
        @{Workers='[]';Expected='0'}
        @{Workers='[1]';Expected='1'}
        @{Workers='[11,1,64]';Expected='11,1,64'}
    ) {
        $selection=Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope full -Tests all -Targets all -Workers $Workers
        $selection.TestWorkers -join ','|Should -BeExactly $Expected
        ,$selection.TestWorkers|Should -BeOfType [int[]]
        (Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope full -Tests all -Targets all).TestWorkers|Should -BeExactly @(0) -Because 'the runner then derives the count from its processors'
    }

    It 'rejects the worker counts <Workers>' -ForEach @(
        @{Workers='three'},@{Workers='3'},@{Workers='{"a":1}'},@{Workers='["3"]'},@{Workers='[1.5]'},@{Workers='[0]'},@{Workers='[65]'},@{Workers='[3,0]'},@{Workers='[3,3]'},@{Workers='[null]'}
    ) {
        {Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope full -Tests all -Targets all -Workers $Workers}|Should -Throw -ExpectedMessage 'ScriptsCiWorkersInvalid'
    }

    It 'stops at an unreadable selected test file instead of guessing the build' {
        $script='param($Module,$Root) Import-Module $Module -DisableNameChecking; Resolve-QuietScriptsCiSelection -WorkspaceRoot $Root -Scope scripts -Tests ''["integration/Entry.Tests.ps1"]'' -Targets ''[]'''
        $readable=& $withoutTry '' $script $root
        $readable.Count|Should -Be 1
        $readable[0].RequiresBuild|Should -BeTrue
        (& $withoutTry ([IO.Path]::Combine($root,'test','scripts','integration','Entry.Tests.ps1')) $script $root).Count|Should -Be 0
    }

    It 'fails only with a typed error on fuzzed selections' {
        Invoke-QuietProperty -Name 'fuzzed CI selections fail typed' -Seed $seed -Count 60 -Generator {
            param([Random]$Random)
            $pieces=@('[',']','"','unit/A.Tests.ps1','A',',','{','}','null','1','all',' ',"`n",'\u0000','..')
            -join @(1..($Random.Next(1,8))|ForEach-Object {Get-QuietRandomItem -Random $Random -Items $pieces})
        } -Property {
            param([string]$Case)
            foreach($pair in @(@($Case,'all'),@('all',$Case))){
                try{$null=Resolve-QuietScriptsCiSelection -WorkspaceRoot $root -Scope scripts -Tests $pair[0] -Targets $pair[1]}
                catch{if($_.Exception.Message -cnotmatch '^(ScriptsCiSelectionInvalid|ScriptsCiTestUnknown: |ScriptsCiTargetUnknown: )'){throw $_}}
            }
            $true
        }|Should -Be 60
    }
}

Describe 'Get-QuietScriptMutationBatches' {
    BeforeAll {
        # 'T01=5,T02' declares T01 with 5 minutes and T02 with the default of 1.
        $parse={param([string]$Text)foreach($item in $Text.Split(',')){$name,$minutes=$item.Split('=');[pscustomobject]@{Name=$name;Minutes=if($minutes){[int]$minutes}else{1}}}}
        $equal='T01,T02,T03,T04,T05,T06,T07,T08,T09,T10,T11'
        $format={param([object[]]$Batches)(@($Batches|ForEach-Object {$_.Name+'='+($_.Targets -join ',')}) -join ';')}
    }

    It 'deals <Case>' -ForEach @(
        @{Case='equal targets in their order, one batch after the other';Selected='*';Count=3;Expected='batch-01=T01,T04,T07,T10;batch-02=T02,T05,T08,T11;batch-03=T03,T06,T09'}
        @{Case='every target into one batch';Selected='*';Count=1;Expected='batch-01=T01,T02,T03,T04,T05,T06,T07,T08,T09,T10,T11'}
        @{Case='more batches than targets without an empty batch';Selected='T01,T02';Count=99;Expected='batch-01=T01;batch-02=T02'}
        @{Case='a selection without moving a target to another batch';Selected='T11,T03,T04';Count=3;Expected='batch-01=T04;batch-02=T11;batch-03=T03'}
        @{Case='a two-digit batch name in ordinal order';Selected='T10,T11';Count=11;Expected='batch-10=T10;batch-11=T11'}
        @{Case='no batch for an empty selection';Selected='';Count=3;Expected=''}
        @{Case='the longest target first and the next ones into the lightest batch';Catalogue='A,B=2,C=5,D=3,E';Selected='*';Count=2;Expected='batch-01=A,C;batch-02=B,D,E'}
        @{Case='a long target into a batch of its own';Catalogue='A,B,C=9,D,E';Selected='*';Count=3;Expected='batch-01=C;batch-02=A,D;batch-03=B,E'}
        @{Case='on the minutes of the whole catalogue, whatever is selected';Catalogue='A,B=2,C=5,D=3,E';Selected='A,B';Count=2;Expected='batch-01=A;batch-02=B'}
        @{Case='equal long targets in catalogue order';Catalogue='D=4,A=4,C=4,B=4';Selected='*';Count=4;Expected='batch-01=D;batch-02=A;batch-03=C;batch-04=B'}
    ) {
        $targets=@(& $parse $(if($Catalogue){$Catalogue}else{$equal}))
        $names=[string[]]@(if($Selected -ceq '*'){$targets.Name}else{$Selected.Split(',',[StringSplitOptions]::RemoveEmptyEntries)})
        & $format @(Get-QuietScriptMutationBatches -Catalogue $targets -Selected $names -Count $Count)|Should -BeExactly $Expected
    }

    It 'deals into sixteen batches by default' {
        $targets=@(& $parse ($equal+',T12,T13,T14,T15,T16,T17'))
        $batches=@(Get-QuietScriptMutationBatches -Catalogue $targets -Selected $targets.Name)
        $batches.Count|Should -Be 16
        $batches[0].Targets -join ','|Should -BeExactly 'T01,T17'
    }

    It 'names the batches after the given prefix, a lower-case word' {
        & $format @(Get-QuietScriptMutationBatches -Catalogue (& $parse 'A,B') -Selected @('A','B') -Count 2 -Prefix windows)|Should -BeExactly 'windows-01=A;windows-02=B'
        foreach($prefix in '','Windows','a-b',"a
"){{Get-QuietScriptMutationBatches -Catalogue (& $parse 'A') -Selected @('A') -Prefix $prefix}|Should -Throw -ErrorId 'ParameterArgumentValidationError*'}
    }

    It 'returns typed names and targets, a single target included' {
        $batches=@(Get-QuietScriptMutationBatches -Catalogue (& $parse $equal) -Selected @('T05') -Count 3)
        $batches.Count|Should -Be 1
        $batches[0].Name|Should -BeOfType [string]
        ,$batches[0].Targets|Should -BeOfType [string[]]
        ($batches[0].PSObject.Properties.Name -join ',')|Should -BeExactly 'Name,Targets'
        (ConvertTo-Json -InputObject $batches -Compress)|Should -BeExactly '[{"Name":"batch-02","Targets":["T05"]}]'
    }

    It 'tells names apart by case' {
        & $format @(Get-QuietScriptMutationBatches -Catalogue (& $parse 'a,A=3,b') -Selected @('A') -Count 2)|Should -BeExactly 'batch-01=A'
        & $format @(Get-QuietScriptMutationBatches -Catalogue (& $parse 'a,A=3,b') -Selected @('a') -Count 2)|Should -BeExactly 'batch-02=a'
        {Get-QuietScriptMutationBatches -Catalogue (& $parse 'a,b') -Selected @('A') -Count 2}|Should -Throw -ExpectedMessage 'ScriptMutationBatchTargetUnknown: A'
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='a catalogue name given twice';Catalogue='A,B,A';Selected=@('A');Message='ScriptMutationBatchTargetDuplicate'}
        @{Case='a selected name given twice';Catalogue='A,B';Selected=@('B','B');Message='ScriptMutationBatchTargetDuplicate'}
        @{Case='a selected name outside the catalogue';Catalogue='A,B';Selected=@('C');Message='ScriptMutationBatchTargetUnknown: C'}
    ) {
        {Get-QuietScriptMutationBatches -Catalogue (& $parse $Catalogue) -Selected $Selected -Count 2}|Should -Throw -ExpectedMessage $Message
    }

    It 'rejects <Count> batches' -ForEach @(@{Count=0},@{Count=100}) {
        {Get-QuietScriptMutationBatches -Catalogue (& $parse 'A') -Selected @('A') -Count $Count}|Should -Throw
    }

    It 'balances the minutes, keeps every target in its batch whatever is selected, and moves none when a target of 1 minute is appended' {
        Invoke-QuietProperty -Name 'stable mutation batches' -Seed $seed -Count 60 -Generator {
            param([Random]$Random)
            $all=@(1..$Random.Next(1,30)|ForEach-Object {[pscustomobject]@{Name='N{0:00}' -f $_;Minutes=if($Random.Next(0,3)){1}else{$Random.Next(1,40)}}})
            [pscustomobject]@{All=$all;Count=$Random.Next(1,10);Selected=[string[]]@($all.Name|Where-Object {$Random.Next(0,2) -eq 0})}
        } -Property {
            param($Case)
            $whole=@(Get-QuietScriptMutationBatches -Catalogue $Case.All -Selected $Case.All.Name -Count $Case.Count)
            $minutes=@{};foreach($target in $Case.All){$minutes[$target.Name]=$target.Minutes}
            $batchOfTarget=@{};foreach($batch in $whole){foreach($name in $batch.Targets){$batchOfTarget[$name]=$batch.Name}}
            if($batchOfTarget.Count -ne $Case.All.Count -or @($whole|ForEach-Object {$_.Targets}).Count -ne $Case.All.Count){throw 'a target is missing or dealt twice'}
            # The target that ends a batch joined it while it was the lightest, so no batch exceeds another by more than its shortest target.
            $loads=@($whole|ForEach-Object {($_.Targets|ForEach-Object {$minutes[$_]}|Measure-Object -Sum).Sum})
            $lightest=if($whole.Count -lt $Case.Count){0}else{($loads|Measure-Object -Minimum).Minimum}
            for($index=0;$index -lt $whole.Count;$index++){
                $shortest=($whole[$index].Targets|ForEach-Object {$minutes[$_]}|Measure-Object -Minimum).Minimum
                if($loads[$index]-$shortest -gt $lightest){throw 'the batches are not balanced'}
            }
            $seen=[Collections.Generic.List[string]]::new()
            foreach($batch in @(Get-QuietScriptMutationBatches -Catalogue $Case.All -Selected $Case.Selected -Count $Case.Count)){
                foreach($name in $batch.Targets){if($batchOfTarget[$name] -cne $batch.Name){throw 'the selection moved a target'};$seen.Add($name)}
            }
            if((@($seen|Sort-Object) -join ',') -cne (@($Case.Selected|Sort-Object) -join ',')){throw 'the selection is not dealt exactly'}
            foreach($batch in @(Get-QuietScriptMutationBatches -Catalogue ($Case.All+[pscustomobject]@{Name='Z99';Minutes=1}) -Selected $Case.All.Name -Count $Case.Count)){
                foreach($name in $batch.Targets){if($batchOfTarget[$name] -cne $batch.Name){throw 'an appended target moved another'}}
            }
            $true
        }|Should -Be 60
    }
}
