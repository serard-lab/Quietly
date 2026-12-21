#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:library=Import-QuietTestLibrary -Name EngineQualification
    # Independent oracle: the documented Windows and .NET rules that split one command line into arguments.
    $script:splitCommandLine={param([string]$Line)
        $arguments=[Collections.Generic.List[string]]::new();$current=[Text.StringBuilder]::new();$quoted=$false;$started=$false;$index=0
        while($index -lt $Line.Length){
            $character=$Line[$index]
            if($character -eq '\'){
                $count=0;while($index -lt $Line.Length -and $Line[$index] -eq '\'){$count++;$index++}
                if($index -lt $Line.Length -and $Line[$index] -eq '"'){
                    [void]$current.Append('\',[math]::Floor($count/2));$started=$true
                    if($count%2){[void]$current.Append('"');$index++}
                }else{[void]$current.Append('\',$count);$started=$true}
                continue
            }
            if($character -eq '"'){$quoted=!$quoted;$started=$true;$index++;continue}
            if(!$quoted -and ($character -eq ' ' -or $character -eq "`t")){
                if($started){$arguments.Add($current.ToString());[void]$current.Clear();$started=$false}
                $index++;continue
            }
            [void]$current.Append($character);$started=$true;$index++
        }
        if($started){$arguments.Add($current.ToString())}
        ,$arguments.ToArray()
    }
    $script:summaryLine={param([int]$Passed,[int]$Failed,[object[]]$Cases=@())
        ConvertTo-Json -Compress -Depth 5 -InputObject ([ordered]@{Passed=$Passed;Failed=$Failed;Partial=$false;Incomplete=$false;StoppedAt=$null;Skipped=0;Cases=$Cases})
    }
    $script:cobertura={param([string]$Source,[string]$Classes,[string]$Header='lines-covered="0" lines-valid="0" branches-covered="0" branches-valid="0"')
        "<?xml version=`"1.0`" encoding=`"utf-8`"?>`n<coverage line-rate=`"0`" branch-rate=`"0`" $Header version=`"1.9`" timestamp=`"1`"><sources><source>$Source</source></sources><packages><package name=`"QuietCli.Engine`"><classes>$Classes</classes></package></packages></coverage>"
    }
    $script:mutant={param([string]$Id,[string]$Status,[int]$Line=1,[string]$Reason=$null,[string]$Mutator='String mutation',[string]$Replacement='""')
        $value=[ordered]@{id=$Id;mutatorName=$Mutator;replacement=$Replacement;location=[ordered]@{start=[ordered]@{line=$Line;column=3};end=[ordered]@{line=$Line;column=9}};status=$Status}
        if($Reason){$value['statusReason']=$Reason}
        $value
    }
    $script:writeReport={param([string]$Path,[hashtable]$Files,[string]$ProjectRoot)
        $report=[ordered]@{schemaVersion='1';thresholds=@{high=100;low=100};files=$Files}
        if($ProjectRoot){$report['projectRoot']=$ProjectRoot}
        New-QuietTestFile $Path (ConvertTo-Json -Depth 12 -InputObject $report)
    }
}

Describe 'Get-QuietEngineCaseModes' {
    It 'returns the four runner modes in run order with their arguments' {
        $root=[IO.Path]::Combine($TestDrive,'Quietly')
        $native=[IO.Path]::Combine($root,'resources','runtime','runtimes','linux-x64','native')
        $yaml=[IO.Path]::Combine($root,'resources','yaml','YamlDotNet.dll')
        $modes=@(Get-QuietEngineCaseModes -ModuleRoot $root -RuntimeIdentifier linux-x64)
        @($modes|ForEach-Object {$_.Name})|Should -Be @('default','configuration','recall','telemetry')
        $modes[0].Arguments|Should -Be @($native)
        $modes[1].Arguments|Should -Be @($native,'--configuration-delivery-only',$yaml)
        $modes[2].Arguments|Should -Be @('--recall-only')
        $modes[3].Arguments|Should -Be @($native,'--telemetry-only')
        $modes|ForEach-Object {,$_.Arguments|Should -BeOfType [string[]]}
    }

    It 'defaults to the host runtime identifier' {
        (@(Get-QuietEngineCaseModes -ModuleRoot $TestDrive)[0].Arguments[0])|Should -BeExactly ([IO.Path]::Combine($TestDrive,'resources','runtime','runtimes',[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier,'native'))
    }

    It 'rejects an empty module root' {
        {Get-QuietEngineCaseModes -ModuleRoot ''}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Get-QuietEngineCaseModes'
    }
}

Describe 'ConvertTo-QuietEngineCommandLine' {
    It 'writes <Case>' -ForEach @(
        @{Case='plain arguments bare';Arguments=@('a.dll','--recall-only');Expected='a.dll --recall-only'}
        @{Case='a space quoted';Arguments=@('C:\a b\c.dll');Expected='"C:\a b\c.dll"'}
        @{Case='a tab quoted';Arguments=@("a`tb");Expected="`"a`tb`""}
        @{Case='an empty argument as a pair of quotes';Arguments=@('x','');Expected='x ""'}
        @{Case='a quote escaped';Arguments=@('say "hi"');Expected='"say \"hi\""'}
        @{Case='backslashes before a quote doubled';Arguments=@('a\"b');Expected='"a\\\"b"'}
        @{Case='trailing backslashes of a quoted argument doubled';Arguments=@('C:\a b\');Expected='"C:\a b\\"'}
        @{Case='inner backslashes kept';Arguments=@('a\\b c');Expected='"a\\b c"'}
        @{Case='a bare argument with backslashes untouched';Arguments=@('C:\x\');Expected='C:\x\'}
        @{Case='no arguments as an empty line';Arguments=@();Expected=''}
    ) {
        ConvertTo-QuietEngineCommandLine -Arguments $Arguments|Should -BeExactly $Expected
    }

    It 'splits back into the same vector under the documented parsing rules (generated)' {
        $null=Invoke-QuietProperty -Name 'engine command line round trip' -Seed (Get-QuietTestSeed) -Count 300 -Generator {
            param($random)
            ,[string[]]@(1..$random.Next(0,6)|ForEach-Object {New-QuietRandomString $random -Alphabet 'ab \"\\	é' -MinLength 0 -MaxLength 8})
        } -Property {
            param($vector)
            $line=ConvertTo-QuietEngineCommandLine -Arguments $vector
            $back=& $script:splitCommandLine $line
            if($back.Count -ne $vector.Count){throw ('count '+$back.Count+' for '+$line)}
            for($index=0;$index -lt $vector.Count;$index++){if($back[$index] -cne $vector[$index]){throw ('argument '+$index+' of '+$line)}}
            $true
        }
    }
}

Describe 'ConvertFrom-QuietEngineCaseSummary' {
    It 'reads the last summary line among tool lines and lists the cases that did not pass' {
        $first=& $script:summaryLine 1 0 @(@{Name='old';State='Passed'})
        $last=& $script:summaryLine 2 1 @(@{Name='a';State='Passed'},@{Name='b';State='Passed'},@{Name='c';State='Failed';Error='boom'})
        $summary=ConvertFrom-QuietEngineCaseSummary -Lines @('Calculating coverage result...',$first,'| Module | Line |',$last,'')
        $summary.Passed|Should -Be 2
        $summary.Failed|Should -Be 1
        $summary.Partial|Should -BeFalse
        $summary.Incomplete|Should -BeFalse
        $summary.FailedCases|Should -Be @('c')
    }

    It 'keeps a partial or incomplete flag' {
        $line='{"Passed":0,"Failed":0,"Partial":true,"Incomplete":true,"StoppedAt":"x","Skipped":3,"Cases":[]}'
        $summary=ConvertFrom-QuietEngineCaseSummary -Lines @($line)
        $summary.Partial|Should -BeTrue
        $summary.Incomplete|Should -BeTrue
        $summary.FailedCases.Count|Should -Be 0
    }

    It 'fails with <Code> for <Case>' -ForEach @(
        @{Case='no summary';Lines=@('nothing','{"Other":1}');Code='EngineCasesSummaryMissing'}
        @{Case='no line at all';Lines=@();Code='EngineCasesSummaryMissing'}
        @{Case='a summary prefix inside a line';Lines=@(' {"Passed":1}');Code='EngineCasesSummaryMissing'}
        @{Case='truncated JSON';Lines=@('{"Passed":1,"Failed":0,"Cases":[{"Name":"a"');Code='EngineCasesSummaryMalformed'}
        @{Case='a missing count';Lines=@('{"Passed":1,"Partial":false,"Incomplete":false,"Cases":[]}');Code='EngineCasesSummaryMalformed: Failed'}
        @{Case='missing cases';Lines=@('{"Passed":1,"Failed":0,"Partial":false,"Incomplete":false}');Code='EngineCasesSummaryMalformed: Cases'}
        @{Case='a negative count';Lines=@('{"Passed":-1,"Failed":0,"Partial":false,"Incomplete":false,"Cases":[]}');Code='EngineCasesSummaryMalformed: counts'}
        @{Case='a text count';Lines=@('{"Passed":"1","Failed":0,"Partial":false,"Incomplete":false,"Cases":[]}');Code='EngineCasesSummaryMalformed: counts'}
        @{Case='a fractional count';Lines=@('{"Passed":1.5,"Failed":0,"Partial":false,"Incomplete":false,"Cases":[]}');Code='EngineCasesSummaryMalformed: counts'}
    ) {
        {ConvertFrom-QuietEngineCaseSummary -Lines $Lines}|Should -Throw -ExpectedMessage $Code
    }

    It 'raises only coded errors on malformed output (generated)' {
        $null=Invoke-QuietProperty -Name 'engine summary fuzz' -Seed (Get-QuietTestSeed) -Count 200 -Generator {
            param($random)
            $valid=& $script:summaryLine $random.Next(0,9) $random.Next(0,3)
            $cut=$valid.Substring(0,$random.Next(1,$valid.Length+1))
            ,[string[]]@((New-QuietRandomString $random -Alphabet '{}":,[]aP ' -MinLength 0 -MaxLength 20),$cut)
        } -Property {
            param($lines)
            try{$null=ConvertFrom-QuietEngineCaseSummary -Lines $lines;$true}
            catch{$_.Exception.Message -cmatch '\AEngineCasesSummary(Missing|Malformed)'}
        }
    }
}

Describe 'Get-QuietEngineCoverageArguments' {
    It 'instruments only the engine, excludes generated sources and writes both formats into the mode directory' {
        $arguments=Get-QuietEngineCoverageArguments -Coverlet 'c/coverlet.dll' -Assembly 'b/Tests.dll' -RunnerArguments @('n a','--recall-only') -OutputDirectory 'out/recall/'
        $separator=[IO.Path]::DirectorySeparatorChar
        $arguments|Should -Be @('c/coverlet.dll','b/Tests.dll','--target','dotnet','--targetargs','b/Tests.dll "n a" --recall-only','--include','[QuietCli.Engine]*','--exclude-by-file','**/obj/**','--format','json','--format','cobertura','--output',('out/recall'+$separator))
        ,$arguments|Should -BeOfType [string[]]
    }

    It 'merges with the previous mode when one is given' {
        $arguments=Get-QuietEngineCoverageArguments -Coverlet c -Assembly a -RunnerArguments @() -OutputDirectory o -MergeWith 'prev/coverage.json'
        $arguments[-2..-1]|Should -Be @('--merge-with','prev/coverage.json')
        $arguments[2..4]|Should -Be @('--target','dotnet','--targetargs')
        $arguments[5]|Should -BeExactly 'a'
    }
}

Describe 'ConvertFrom-QuietCoberturaReport' {
    BeforeAll {
        $script:sourceRoot=[IO.Path]::Combine($TestDrive,'ws','src','engine')
    }

    It 'counts each line once per file, keeps the best branch coverage and sorts the gaps' {
        $classes=@'
<class name="A" filename="A.cs"><lines><line number="1" hits="0"/><line number="2" hits="3" branch="True" condition-coverage="50% (1/2)"/></lines></class>
<class name="A+B" filename="A.cs"><lines><line number="2" hits="0" branch="True" condition-coverage="100% (2/2)"/><line number="3" hits="1"/></lines></class>
<class name="C" filename="Sub/C.cs"><lines><line number="5" hits="2"/><line number="6" hits="0" branch="True" condition-coverage="0% (0/4)"/></lines></class>
<class name="D" filename="D.cs"><lines><line number="1" hits="9"/></lines></class>
'@
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'one.xml')) (& $script:cobertura ($script:sourceRoot+[IO.Path]::DirectorySeparatorChar) $classes 'lines-covered="4" lines-valid="6" branches-covered="2" branches-valid="6"')
        $report=ConvertFrom-QuietCoberturaReport -Path $path -WorkspaceRoot ([IO.Path]::Combine($TestDrive,'ws'))
        $report.LinesValid|Should -Be 6
        $report.LinesCovered|Should -Be 4
        $report.LinePercent|Should -Be 66.67
        $report.BranchesValid|Should -Be 6
        $report.BranchesCovered|Should -Be 2
        $report.BranchPercent|Should -Be 33.33
        # Equal missed lines: the file with more missed branches comes first.
        @($report.Files|ForEach-Object {$_.File})|Should -Be @('src/engine/Sub/C.cs','src/engine/A.cs','src/engine/D.cs')
        $report.Files[1].Lines|Should -Be 3
        $report.Files[1].LinesMissed|Should -Be 1
        $report.Files[1].Branches|Should -Be 2
        $report.Files[1].BranchesMissed|Should -Be 0
        $report.Files[0].BranchesMissed|Should -Be 4
        $report.Files[2].LinesMissed|Should -Be 0
        $report.ToolTotals['lines-valid']|Should -Be 6
        $report.ToolTotals['branches-covered']|Should -Be 2
    }

    It 'orders files with equal missed lines by missed branches, then by name' {
        $classes='<class name="Z" filename="Z.cs"><lines><line number="1" hits="0"/></lines></class><class name="Y" filename="Y.cs"><lines><line number="1" hits="0" branch="True" condition-coverage="0% (0/2)"/></lines></class><class name="X" filename="X.cs"><lines><line number="1" hits="0"/></lines></class>'
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'order.xml')) (& $script:cobertura $script:sourceRoot $classes)
        @((ConvertFrom-QuietCoberturaReport -Path $path -WorkspaceRoot $TestDrive).Files|ForEach-Object {$_.File -replace '\A.*/',''})|Should -Be @('Y.cs','X.cs','Z.cs')
    }

    It 'accepts a rooted file name and reports no percentage for an empty scope' {
        $rooted=[IO.Path]::Combine($TestDrive,'elsewhere','R.cs')
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'rooted.xml')) (& $script:cobertura $script:sourceRoot "<class name=`"R`" filename=`"$rooted`"><lines/></class>")
        $report=ConvertFrom-QuietCoberturaReport -Path $path -WorkspaceRoot $TestDrive
        $report.Files[0].File|Should -BeExactly 'elsewhere/R.cs'
        $report.LinePercent|Should -BeNullOrEmpty
        $report.BranchPercent|Should -BeNullOrEmpty
        $report.ToolTotals['lines-valid']|Should -Be 0
    }

    It 'fails with <Code> for <Case>' -ForEach @(
        @{Case='a DTD';Text='<?xml version="1.0"?><!DOCTYPE coverage [<!ENTITY x "y">]><coverage/>';Code='CoberturaReportMalformed: *'}
        @{Case='broken XML';Text='<coverage><packages>';Code='CoberturaReportMalformed: *'}
        @{Case='another root';Text='<report/>';Code='CoberturaReportMalformed: root'}
        @{Case='a class without a file';Text='<coverage><sources><source>/s</source></sources><packages><package><classes><class name="A"/></classes></package></packages></coverage>';Code='CoberturaReportMalformed: filename'}
        @{Case='a relative file without a source';Text='<coverage><packages><package><classes><class name="A" filename="A.cs"/></classes></package></packages></coverage>';Code='CoberturaReportMalformed: sources'}
        @{Case='a line number of zero';Text='<coverage><sources><source>/s</source></sources><packages><package><classes><class name="A" filename="A.cs"><lines><line number="0" hits="1"/></lines></class></classes></package></packages></coverage>';Code='CoberturaReportMalformed: line'}
        @{Case='negative hits';Text='<coverage><sources><source>/s</source></sources><packages><package><classes><class name="A" filename="A.cs"><lines><line number="1" hits="-1"/></lines></class></classes></package></packages></coverage>';Code='CoberturaReportMalformed: line'}
        @{Case='text hits';Text='<coverage><sources><source>/s</source></sources><packages><package><classes><class name="A" filename="A.cs"><lines><line number="1" hits="x"/></lines></class></classes></package></packages></coverage>';Code='CoberturaReportMalformed: line'}
        @{Case='a branch without its coverage';Text='<coverage><sources><source>/s</source></sources><packages><package><classes><class name="A" filename="A.cs"><lines><line number="1" hits="1" branch="True"/></lines></class></classes></package></packages></coverage>';Code='CoberturaReportMalformed: condition-coverage'}
        @{Case='more branches covered than exist';Text='<coverage><sources><source>/s</source></sources><packages><package><classes><class name="A" filename="A.cs"><lines><line number="1" hits="1" branch="True" condition-coverage="100% (3/2)"/></lines></class></classes></package></packages></coverage>';Code='CoberturaReportMalformed: condition-coverage'}
        @{Case='a branch line of no branch';Text='<coverage><sources><source>/s</source></sources><packages><package><classes><class name="A" filename="A.cs"><lines><line number="1" hits="1" branch="True" condition-coverage="0% (0/0)"/></lines></class></classes></package></packages></coverage>';Code='CoberturaReportMalformed: condition-coverage'}
        @{Case='trailing text after the coverage';Text='<coverage><sources><source>/s</source></sources><packages><package><classes><class name="A" filename="A.cs"><lines><line number="1" hits="1" branch="True" condition-coverage="50% (1/2) x"/></lines></class></classes></package></packages></coverage>';Code='CoberturaReportMalformed: condition-coverage'}
    ) {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'bad-'+[guid]::NewGuid().ToString('N')+'.xml')) $Text
        {ConvertFrom-QuietCoberturaReport -Path $path -WorkspaceRoot $TestDrive}|Should -Throw -ExpectedMessage $Code
    }

    It 'totals equal the distinct lines and branches of the generated classes (generated)' {
        $null=Invoke-QuietProperty -Name 'cobertura totals' -Seed (Get-QuietTestSeed) -Count 60 -Generator {
            param($random)
            $classes=@(1..$random.Next(1,6)|ForEach-Object {
                [pscustomobject]@{File='F'+$random.Next(0,3)+'.cs';Lines=@(1..$random.Next(0,6)|ForEach-Object {
                    $total=$random.Next(0,4)
                    [pscustomobject]@{Number=$random.Next(1,9);Hits=$random.Next(0,3);Total=$total;Covered=if($total){$random.Next(0,$total+1)}else{0}}
                })}
            })
            ,$classes
        } -Property {
            param($classes)
            $xml=foreach($class in $classes){
                '<class name="C" filename="'+$class.File+'"><lines>'+(@($class.Lines|ForEach-Object {
                    if($_.Total){'<line number="{0}" hits="{1}" branch="True" condition-coverage="0% ({2}/{3})"/>' -f $_.Number,$_.Hits,$_.Covered,$_.Total}else{'<line number="{0}" hits="{1}"/>' -f $_.Number,$_.Hits}
                }) -join '')+'</lines></class>'
            }
            $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'p-'+[guid]::NewGuid().ToString('N')+'.xml')) (& $script:cobertura $script:sourceRoot (@($xml) -join ''))
            $report=ConvertFrom-QuietCoberturaReport -Path $path -WorkspaceRoot $TestDrive
            # Oracle: one entry per file and line, the highest hits, the branch pair of the most covered conditions.
            $lines=@{};$branches=@{}
            foreach($class in $classes){foreach($line in $class.Lines){
                $key=$class.File+':'+$line.Number
                if(!$lines.ContainsKey($key) -or $line.Hits -gt $lines[$key]){$lines[$key]=$line.Hits}
                if($line.Total -and (!$branches.ContainsKey($key) -or $line.Covered -gt $branches[$key][0])){$branches[$key]=@($line.Covered,$line.Total)}
            }}
            $covered=@($lines.Values|Where-Object {$_ -gt 0}).Count
            $branchValid=0;$branchCovered=0;foreach($pair in $branches.Values){$branchCovered+=$pair[0];$branchValid+=$pair[1]}
            $sumLines=0;foreach($file in $report.Files){$sumLines+=$file.Lines}
            $report.LinesValid -eq $lines.Count -and $report.LinesCovered -eq $covered -and $report.BranchesValid -eq $branchValid -and $report.BranchesCovered -eq $branchCovered -and $sumLines -eq $report.LinesValid -and $report.LinesCovered -le $report.LinesValid
        }
    }
}

Describe 'Invoke-QuietEngineEnvironment' {
    It 'sets the variables for the block and restores both a value and an absence' {
        $env:QUIET_ENGINE_TEST_SET='before'
        Remove-Item Env:QUIET_ENGINE_TEST_ABSENT -ErrorAction Ignore
        $seen=Invoke-QuietEngineEnvironment -Values @{QUIET_ENGINE_TEST_SET='during';QUIET_ENGINE_TEST_ABSENT='new'} -ScriptBlock {$env:QUIET_ENGINE_TEST_SET+'|'+$env:QUIET_ENGINE_TEST_ABSENT}
        $seen|Should -BeExactly 'during|new'
        $env:QUIET_ENGINE_TEST_SET|Should -BeExactly 'before'
        Test-Path Env:QUIET_ENGINE_TEST_ABSENT|Should -BeFalse
        Remove-Item Env:QUIET_ENGINE_TEST_SET
    }

    It 'restores the variables when the block throws' {
        Remove-Item Env:QUIET_ENGINE_TEST_THROW -ErrorAction Ignore
        {Invoke-QuietEngineEnvironment -Values @{QUIET_ENGINE_TEST_THROW='x'} -ScriptBlock {throw 'BlockFailed'}}|Should -Throw -ExpectedMessage 'BlockFailed'
        Test-Path Env:QUIET_ENGINE_TEST_THROW|Should -BeFalse
    }
}

Describe 'Invoke-QuietEngineCoverage' {
    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'cov-'+[guid]::NewGuid().ToString('N'))
        $script:built=[IO.Path]::Combine($script:workspace,'src','Core','test','Quietly.Tests','lib','engine-tests')
        $null=New-QuietTestFile ([IO.Path]::Combine($script:built,'QuietCli.Engine.Tests.dll')) 'runner'
        $null=New-QuietTestFile ([IO.Path]::Combine($script:built,'nested','x.json')) '{}'
        $script:run=[IO.Path]::Combine($script:workspace,'run')
        $script:calls=[Collections.Generic.List[object]]::new()
        $script:failMode=$null;$script:silentMode=$null;$script:noReportMode=$null
        Mock Invoke-CiProcess -ModuleName EngineQualification {
            $output=$ArgumentList[[array]::IndexOf($ArgumentList,'--output')+1]
            $mode=[IO.Path]::GetFileName($output.TrimEnd('\','/'))
            $script:calls.Add([pscustomobject]@{Mode=$mode;Arguments=$ArgumentList;WorkingDirectory=$WorkingDirectory;Timeout=$TimeoutSeconds;RecallRoot=$env:QUIETCLI_RECALL_TEST_ROOT})
            if($mode -cne $script:noReportMode){
                $null=New-QuietTestFile ([IO.Path]::Combine($output,'coverage.json')) '{}'
                $null=New-QuietTestFile ([IO.Path]::Combine($output,'coverage.cobertura.xml')) '<coverage><sources><source>/s</source></sources><packages><package><classes><class name="A" filename="A.cs"><lines><line number="1" hits="1"/><line number="2" hits="0"/></lines></class></classes></package></packages></coverage>'
            }
            if($mode -cne $script:silentMode){
                $failed=if($mode -ceq $script:failMode){1}else{0}
                $null=& $OnOutput ([pscustomobject]@{Stream='stdout';Text='Calculating coverage'}) $State
                $null=& $OnOutput ([pscustomobject]@{Stream='stderr';Text='{"Passed":99,"Failed":0,"Partial":false,"Incomplete":false,"Cases":[]}'}) $State
                $null=& $OnOutput ([pscustomobject]@{Stream='stdout';Text=('{"Passed":3,"Failed":'+$failed+',"Partial":false,"Incomplete":false,"Cases":[{"Name":"x","State":"'+$(if($failed){'Failed'}else{'Passed'})+'"}]}')}) $State
            }
            [pscustomobject]@{Outcome=$(if($mode -ceq $script:failMode){'Failed'}else{'Success'});ExitCode=0}
        }
    }

    It 'runs the four modes on a copy of the runner, chains their merges and reads the last report' {
        Remove-Item Env:QUIETCLI_RECALL_TEST_ROOT -ErrorAction Ignore
        $result=Invoke-QuietEngineCoverage -WorkspaceRoot $script:workspace -RunDirectory $script:run -Coverlet 'coverlet.dll' -TimeoutSeconds 45
        $result.Outcome|Should -BeExactly 'Success'
        @($script:calls|ForEach-Object {$_.Mode})|Should -Be @('default','configuration','recall','telemetry')
        $copy=[IO.Path]::Combine($script:run,'coverage','bin','QuietCli.Engine.Tests.dll')
        [IO.File]::ReadAllText($copy)|Should -BeExactly 'runner'
        [IO.File]::Exists([IO.Path]::Combine($script:run,'coverage','bin','nested','x.json'))|Should -BeTrue
        $script:calls|ForEach-Object {$_.Arguments[1]|Should -BeExactly $copy}
        $script:calls[0].Arguments|Should -Not -Contain '--merge-with'
        for($index=1;$index -lt 4;$index++){
            $arguments=$script:calls[$index].Arguments
            $arguments[[array]::IndexOf($arguments,'--merge-with')+1]|Should -BeExactly ([IO.Path]::Combine($script:run,'coverage',$script:calls[$index-1].Mode,'coverage.json'))
        }
        $script:calls|ForEach-Object {$_.Timeout|Should -Be 45;$_.WorkingDirectory|Should -BeExactly ([IO.Path]::Combine($script:run,'coverage'));$_.RecallRoot|Should -BeExactly ([IO.Path]::Combine($script:run,'coverage','recall-root'))}
        Test-Path Env:QUIETCLI_RECALL_TEST_ROOT|Should -BeFalse
        @($result.Modes|ForEach-Object {$_.Passed})|Should -Be @(3,3,3,3)
        $result.Coverage.LinesValid|Should -Be 2
        $result.Coverage.LinesCovered|Should -Be 1
        $result.Cobertura|Should -BeExactly ([IO.Path]::Combine($script:run,'coverage','telemetry','coverage.cobertura.xml'))
        $result.Json|Should -BeExactly ([IO.Path]::Combine($script:run,'coverage','telemetry','coverage.json'))
    }

    It 'fails the measurement when a mode fails or reports no summary, and keeps measuring' -ForEach @(
        @{Case='a failing case';Fail='recall';Silent=$null;Mode='recall';Failed=1;Summary=$true}
        @{Case='no summary';Fail=$null;Silent='configuration';Mode='configuration';Failed=0;Summary=$false}
    ) {
        $script:failMode=$Fail;$script:silentMode=$Silent
        $result=Invoke-QuietEngineCoverage -WorkspaceRoot $script:workspace -RunDirectory $script:run -Coverlet 'c'
        $result.Outcome|Should -BeExactly 'Failed'
        $script:calls.Count|Should -Be 4
        $entry=@($result.Modes|Where-Object {$_.Name -ceq $Mode})[0]
        $entry.Failed|Should -Be $Failed
        $entry.Summary|Should -Be $Summary
        if($Failed){$entry.FailedCases|Should -Be @('x');$entry.Outcome|Should -BeExactly 'Failed'}else{$entry.Passed|Should -Be 0}
    }

    It 'refuses an unbuilt runner before any process' {
        [IO.File]::Delete([IO.Path]::Combine($script:built,'QuietCli.Engine.Tests.dll'))
        {Invoke-QuietEngineCoverage -WorkspaceRoot $script:workspace -RunDirectory $script:run -Coverlet 'c'}|Should -Throw -ExpectedMessage 'EngineCasesNotBuilt*'
        $script:calls.Count|Should -Be 0
    }

    It 'fails with EngineCoverageReportMissing when a mode writes no report' {
        $script:noReportMode='configuration'
        {Invoke-QuietEngineCoverage -WorkspaceRoot $script:workspace -RunDirectory $script:run -Coverlet 'c'}|Should -Throw -ExpectedMessage 'EngineCoverageReportMissing: configuration'
        $script:calls.Count|Should -Be 2
    }
}

Describe 'Copy-QuietEngineMutationSources' {
    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'copy-'+[guid]::NewGuid().ToString('N'))
        foreach($file in @('src/Core/src/Quietly/engine/QuietCli.Engine.csproj','src/Core/src/Quietly/engine/A.cs','src/Core/src/Quietly/engine/Cmdlets/B.cs','src/Core/src/Quietly/engine/notes.md','src/Core/src/Quietly/engine/bin/Release/x.cs','src/Core/test/Quietly.Tests/engine-tests/Program.cs','src/Core/test/Quietly.Tests/engine-case-tests/QuietCli.Engine.CaseTests.csproj','src/Core/test/Quietly.Tests/engine-case-tests/adapter-build-manifest.json','src/Core/test/Quietly.Tests/recall-tools/RecallDevelopment.cs','src/Core/src/Quietly/protocol.json','Directory.Build.props','Directory.Packages.props','src/Core/src/Quietly/Quietly.psm1')){
            $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,$file)) ('content of '+$file)
        }
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'global.json')) '{"sdk":{"version":"11.0.100","paths":[".dotnet/11.0.100","$host$","/opt/dotnet"]},"other":1}'
        $script:destination=[IO.Path]::Combine($TestDrive,'dest-'+[guid]::NewGuid().ToString('N'))
        Mock Get-QuietListedSourcePaths -ModuleName EngineQualification {$null}
    }

    It 'copies the source closure only, and points the SDK paths at the checkout' {
        $files=@(Copy-QuietEngineMutationSources -WorkspaceRoot $script:workspace -Destination $script:destination)
        $copied=@(Get-ChildItem -LiteralPath $script:destination -Recurse -File|ForEach-Object {[IO.Path]::GetRelativePath($script:destination,$_.FullName).Replace('\','/')}|Sort-Object)
        $copied|Should -Be @('Directory.Build.props','Directory.Packages.props','global.json','src/Core/src/Quietly/engine/A.cs','src/Core/src/Quietly/engine/Cmdlets/B.cs','src/Core/src/Quietly/engine/QuietCli.Engine.csproj','src/Core/src/Quietly/protocol.json','src/Core/test/Quietly.Tests/engine-case-tests/adapter-build-manifest.json','src/Core/test/Quietly.Tests/engine-case-tests/QuietCli.Engine.CaseTests.csproj','src/Core/test/Quietly.Tests/engine-tests/Program.cs','src/Core/test/Quietly.Tests/recall-tools/RecallDevelopment.cs')
        @($files|ForEach-Object {$_.Path}|Sort-Object)|Should -Be $copied
        [IO.File]::ReadAllText([IO.Path]::Combine($script:destination,'src/Core/src/Quietly/engine/A.cs'))|Should -BeExactly 'content of src/Core/src/Quietly/engine/A.cs'
        @($files|Where-Object {$_.Path -ceq 'Directory.Build.props'})[0].SHA256|Should -BeExactly (Get-FileHash -LiteralPath ([IO.Path]::Combine($script:workspace,'Directory.Build.props')) -Algorithm SHA256).Hash
        $json=[IO.File]::ReadAllText([IO.Path]::Combine($script:destination,'global.json'))|ConvertFrom-Json -AsHashtable
        $json['sdk']['paths']|Should -Be @([IO.Path]::GetFullPath([IO.Path]::Combine($script:workspace,'.dotnet/11.0.100')),'$host$','/opt/dotnet')
        $json['sdk']['version']|Should -BeExactly '11.0.100'
        $json['other']|Should -Be 1
    }

    It 'keeps a global.json without SDK paths byte for byte' {
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'global.json')) '{"sdk":{"version":"11.0.100"}}'
        $null=Copy-QuietEngineMutationSources -WorkspaceRoot $script:workspace -Destination $script:destination
        [IO.File]::ReadAllText([IO.Path]::Combine($script:destination,'global.json'))|Should -BeExactly '{"sdk":{"version":"11.0.100"}}'
    }

    It 'copies only what Git lists when the checkout is a repository' {
        Mock Get-QuietListedSourcePaths -ModuleName EngineQualification {
            $set=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach($path in 'src/Core/src/Quietly/engine/A.cs','src/Core/test/Quietly.Tests/engine-case-tests/QuietCli.Engine.CaseTests.csproj'){[void]$set.Add($path)}
            ,$set
        }
        $files=@(Copy-QuietEngineMutationSources -WorkspaceRoot $script:workspace -Destination $script:destination)
        @($files|ForEach-Object {$_.Path})|Should -Contain 'src/Core/src/Quietly/engine/A.cs'
        @($files|ForEach-Object {$_.Path})|Should -Not -Contain 'src/Core/src/Quietly/engine/Cmdlets/B.cs'
    }

    It 'fails with EngineCaseAdapterMissing without the adapter project' {
        [IO.File]::Delete([IO.Path]::Combine($script:workspace,'src/Core/test/Quietly.Tests/engine-case-tests/QuietCli.Engine.CaseTests.csproj'))
        {Copy-QuietEngineMutationSources -WorkspaceRoot $script:workspace -Destination $script:destination}|Should -Throw -ExpectedMessage 'EngineCaseAdapterMissing'
        [IO.Directory]::Exists($script:destination)|Should -BeFalse
    }
}

Describe 'New-QuietEngineStrykerConfig' {
    It 'targets the engine through the adapter with the VSTest runner and a 100 % threshold' {
        $config=(New-QuietEngineStrykerConfig -Concurrency 3)['stryker-config']
        $config['project']|Should -BeExactly 'QuietCli.Engine.csproj'
        $config['test-projects']|Should -Be @('QuietCli.Engine.CaseTests.csproj')
        $config['configuration']|Should -BeExactly 'Release'
        $config['test-runner']|Should -BeExactly 'vstest'
        $config['mutation-level']|Should -BeExactly 'Standard'
        $config['coverage-analysis']|Should -BeExactly 'perTest'
        $config['concurrency']|Should -Be 3
        $config['additional-timeout']|Should -Be 5000
        $config['reporters']|Should -Be @('json','html','cleartext')
        $config['thresholds']['high']|Should -Be 100
        $config['thresholds']['low']|Should -Be 100
        $config['thresholds']['break']|Should -Be 0
        $config.Contains('mutate')|Should -BeFalse
    }

    It 'bounds the selection with the mutate globs' {
        (New-QuietEngineStrykerConfig -Mutate @('**/A.cs','!**/B.cs'))['stryker-config']['mutate']|Should -Be @('**/A.cs','!**/B.cs')
        (New-QuietEngineStrykerConfig)['stryker-config']['concurrency']|Should -Be 2
    }

    It 'rejects a concurrency of <Value>' -ForEach @(@{Value=0},@{Value=65}) {
        {New-QuietEngineStrykerConfig -Concurrency $Value}|Should -Throw -ErrorId 'ParameterArgumentValidationError,New-QuietEngineStrykerConfig'
    }
}

Describe 'ConvertFrom-QuietStrykerReport' {
    BeforeAll {
        $script:root=[IO.Path]::Combine($TestDrive,'scratch')
        $script:project=[IO.Path]::Combine($script:root,'src','engine')
    }

    It 'counts by status, scores timeouts apart and lists the undetected mutants' {
        $files=@{
            ([IO.Path]::Combine($script:project,'B.cs'))=@{language='cs';mutants=@((& $script:mutant '1' 'Killed'),(& $script:mutant '2' 'Survived' 9 $null 'Boolean mutation' 'false'),(& $script:mutant '3' 'Timeout' 4),(& $script:mutant '4' 'CompileError'),(& $script:mutant '5' 'Ignored' 1 'Removed by block already covered filter'))}
            'Sub/A.cs'=@{language='cs';mutants=@((& $script:mutant '6' 'Killed'),(& $script:mutant '7' 'NoCoverage' 2),(& $script:mutant '8' 'RuntimeError' 7),(& $script:mutant '9' 'Ignored' 1 'Removed by mutate filter'),(& $script:mutant '10' 'Pending'))}
        }
        $path=& $script:writeReport ([IO.Path]::Combine($TestDrive,'r1.json')) $files $script:project
        $report=ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root
        $report.Counts.Killed|Should -Be 2
        $report.Counts.Survived|Should -Be 1
        $report.Counts.NoCoverage|Should -Be 1
        $report.Counts.Timeout|Should -Be 1
        $report.Counts.CompileError|Should -Be 1
        $report.Counts.RuntimeError|Should -Be 1
        $report.Counts.Ignored|Should -Be 1
        $report.Counts.Pending|Should -Be 1
        $report.Total|Should -Be 9
        $report.OutOfSelection|Should -Be 1
        $report.StrykerScore|Should -Be 60
        $report.KilledPercent|Should -Be 33.33
        $report.Files|Should -Be @('src/engine/B.cs','src/engine/Sub/A.cs')
        @($report.Undetected|ForEach-Object {$_.File+':'+$_.Line+':'+$_.Status})|Should -Be @('src/engine/B.cs:4:Timeout','src/engine/B.cs:9:Survived','src/engine/Sub/A.cs:2:NoCoverage','src/engine/Sub/A.cs:7:RuntimeError')
        $survivor=@($report.Undetected|Where-Object {$_.Status -ceq 'Survived'})[0]
        $survivor.Mutator|Should -BeExactly 'Boolean mutation'
        $survivor.Replacement|Should -BeExactly 'false'
        $survivor.Column|Should -Be 3
        $survivor.Id|Should -BeExactly '2'
    }

    It 'leaves out, in a partial run, a file whose selected mutants never compiled and every mutant the filter removed' {
        $files=@{
            'In.cs'=@{mutants=@((& $script:mutant '1' 'Killed'),(& $script:mutant '2' 'CompileError'))}
            'Out.cs'=@{mutants=@((& $script:mutant '3' 'CompileError'),(& $script:mutant '4' 'Ignored' 1 'Removed by mutate filter'))}
            'Empty.cs'=@{mutants=@()}
        }
        $path=& $script:writeReport ([IO.Path]::Combine($TestDrive,'r2.json')) $files $script:project
        $partial=ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root -Partial
        $partial.Files|Should -Be @('src/engine/In.cs')
        $partial.Total|Should -Be 2
        $partial.Counts.CompileError|Should -Be 1
        $partial.OutOfSelection|Should -Be 2
        $whole=ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root
        $whole.Files|Should -Be @('src/engine/In.cs','src/engine/Out.cs')
        $whole.Counts.CompileError|Should -Be 2
        $whole.OutOfSelection|Should -Be 1
    }

    It 'reports no score when nothing was scored, and resolves files against the scratch root without a project root' {
        $path=& $script:writeReport ([IO.Path]::Combine($TestDrive,'r3.json')) @{'X.cs'=@{mutants=@((& $script:mutant '1' 'CompileError'))}} $null
        $report=ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root
        $report.StrykerScore|Should -BeNullOrEmpty
        $report.KilledPercent|Should -BeNullOrEmpty
        $report.Files|Should -Be @('X.cs')
    }

    It 'counts exactly the selected files of a batch, their compile errors included, and nothing of the others' {
        $files=@{
            'In.cs'=@{mutants=@((& $script:mutant '1' 'Killed'),(& $script:mutant '2' 'CompileError'))}
            'Broken.cs'=@{mutants=@((& $script:mutant '3' 'CompileError'))}
            'Out.cs'=@{mutants=@((& $script:mutant '4' 'CompileError'),(& $script:mutant '5' 'Ignored' 1 'Removed by mutate filter'))}
        }
        $path=& $script:writeReport ([IO.Path]::Combine($TestDrive,'r5.json')) $files $script:project
        $batch=ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root -Partial -Selected 'src/engine/In.cs','src/engine/Broken.cs'
        $batch.Files|Should -Be @('src/engine/Broken.cs','src/engine/In.cs')
        $batch.Counts.CompileError|Should -Be 2 -Because 'a selected file whose every mutant failed to compile still counts'
        $batch.Counts.Killed|Should -Be 1
        $batch.Total|Should -Be 3
        $batch.OutOfSelection|Should -Be 2
        $none=ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root -Selected @()
        @($none.Files).Count|Should -Be 0
        $none.Total|Should -Be 0
        $none.OutOfSelection|Should -Be 5
    }

    It 'scores a run with only runtime errors as no kill and no Stryker score' {
        $path=& $script:writeReport ([IO.Path]::Combine($TestDrive,'r4.json')) @{'X.cs'=@{mutants=@((& $script:mutant '1' 'RuntimeError'))}} $script:project
        $report=ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root
        $report.StrykerScore|Should -BeNullOrEmpty
        $report.KilledPercent|Should -Be 0
    }

    It 'fails with <Code> for <Case>' -ForEach @(
        @{Case='text that is not JSON';Text='{"files":';Code='StrykerReportMalformed: *'}
        @{Case='no files';Text='{"schemaVersion":"1"}';Code='StrykerReportMalformed: files'}
        @{Case='files as a list';Text='{"files":[]}';Code='StrykerReportMalformed: files'}
        @{Case='a file without mutants';Text='{"files":{"A.cs":{"language":"cs"}}}';Code='StrykerReportMalformed: A.cs'}
        @{Case='mutants as text';Text='{"files":{"A.cs":{"mutants":"x"}}}';Code='StrykerReportMalformed: A.cs'}
        @{Case='an unknown status';Text='{"files":{"A.cs":{"mutants":[{"id":"1","status":"Lost"}]}}}';Code='StrykerReportMalformed: status in A.cs'}
        @{Case='a lowercase status';Text='{"files":{"A.cs":{"mutants":[{"id":"1","status":"killed"}]}}}';Code='StrykerReportMalformed: status in A.cs'}
        @{Case='a mutant that is a number';Text='{"files":{"A.cs":{"mutants":[1]}}}';Code='StrykerReportMalformed: status in A.cs'}
    ) {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'bad-'+[guid]::NewGuid().ToString('N')+'.json')) $Text
        {ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root}|Should -Throw -ExpectedMessage $Code
    }

    It 'keeps every mutant in exactly one count and bounds the scores (generated)' {
        $statuses=@('Killed','Survived','NoCoverage','Timeout','CompileError','RuntimeError','Ignored','Pending')
        $null=Invoke-QuietProperty -Name 'stryker report counts' -Seed (Get-QuietTestSeed) -Count 80 -Generator {
            param($random)
            $files=@{}
            foreach($index in 1..$random.Next(1,5)){
                $files['F'+$index+'.cs']=@{mutants=@(1..$random.Next(0,8)|ForEach-Object {
                    $status=Get-QuietRandomItem $random $statuses
                    $reason=if($status -ceq 'Ignored' -and $random.Next(0,2)){'Removed by mutate filter'}else{$null}
                    & $script:mutant ([string]$_) $status $random.Next(1,50) $reason
                })}
            }
            @{Files=$files;Partial=[bool]$random.Next(0,2)}
        } -Property {
            param($case)
            $path=& $script:writeReport ([IO.Path]::Combine($TestDrive,'g-'+[guid]::NewGuid().ToString('N')+'.json')) $case.Files $script:project
            $report=ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root -Partial:$case.Partial
            $all=0;foreach($file in $case.Files.Values){$all+=@($file.mutants).Count}
            $sum=0;foreach($property in $report.Counts.PSObject.Properties){$sum+=$property.Value}
            $undetected=$report.Counts.Survived+$report.Counts.NoCoverage+$report.Counts.Timeout+$report.Counts.RuntimeError
            ($sum -eq $report.Total) -and ($report.Total+$report.OutOfSelection -eq $all) -and (@($report.Undetected).Count -eq $undetected) -and
                ($null -eq $report.KilledPercent -or ($report.KilledPercent -ge 0 -and $report.KilledPercent -le 100)) -and
                ($null -eq $report.StrykerScore -or $null -eq $report.KilledPercent -or $report.KilledPercent -le $report.StrykerScore)
        }
    }
}

Describe 'Invoke-QuietEngineMutation' {
    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'mut-'+[guid]::NewGuid().ToString('N'))
        $script:run=[IO.Path]::Combine($script:workspace,'run')
        $script:writeReportFile=$true
        $script:seen=$null
        Mock Copy-QuietEngineMutationSources -ModuleName EngineQualification {
            [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($Destination,'src','Core','test','Quietly.Tests','engine-case-tests'))
            @([pscustomobject]@{Path='src/Core/src/Quietly/engine/A.cs';Bytes=1;SHA256='AA'})
        }
        Mock Invoke-CiProcess -ModuleName EngineQualification {
            $script:seen=[pscustomobject]@{Arguments=$ArgumentList;WorkingDirectory=$WorkingDirectory;Timeout=$TimeoutSeconds;Module=$env:QUIETCLI_ENGINE_CASES_MODULE_ROOT;Recall=$env:QUIETCLI_RECALL_TEST_ROOT;Telemetry=$env:DOTNET_CLI_TELEMETRY_OPTOUT;Config=[IO.File]::ReadAllText([IO.Path]::Combine($WorkingDirectory,'stryker-config.json'))}
            foreach($index in 1..45){$null=& $OnOutput ([pscustomobject]@{Stream='stdout';Text=('line '+$index)}) $State}
            if($script:writeReportFile){
                $output=$ArgumentList[[array]::IndexOf($ArgumentList,'--output')+1]
                $null=New-QuietTestFile ([IO.Path]::Combine($output,'2026-12-21','reports','mutation-report.json')) '{"files":{"src/Core/src/Quietly/engine/A.cs":{"mutants":[{"id":"1","status":"Killed"},{"id":"2","status":"Survived","location":{"start":{"line":3,"column":1}}}]}}}'
            }
            [pscustomobject]@{Outcome='Success';ExitCode=0}
        }
        Mock Write-Host -ModuleName EngineQualification {}
    }

    It 'runs Stryker from the adapter copy with its configuration and environment, then reads its report' {
        $result=Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory $script:run -Stryker 'stryker.dll' -Mutate @('**/A.cs') -Concurrency 3 -TimeoutSeconds 120
        $adapter=[IO.Path]::Combine($script:run,'mutation','src','src','Core','test','Quietly.Tests','engine-case-tests')
        $script:seen.WorkingDirectory|Should -BeExactly $adapter
        $script:seen.Arguments|Should -Be @('stryker.dll','--output',[IO.Path]::Combine($script:run,'mutation','stryker'),'--skip-version-check')
        $script:seen.Timeout|Should -Be 120
        $script:seen.Module|Should -BeExactly ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly'))
        $script:seen.Recall|Should -BeExactly ([IO.Path]::Combine($script:run,'mutation','recall-root'))
        $script:seen.Telemetry|Should -BeExactly '1'
        $config=($script:seen.Config|ConvertFrom-Json -AsHashtable)['stryker-config']
        $config['mutate']|Should -Be @('**/A.cs')
        $config['concurrency']|Should -Be 3
        $result.Outcome|Should -BeExactly 'Success'
        $result.Partial|Should -BeTrue
        $result.Mutate|Should -Be @('**/A.cs')
        $result.Concurrency|Should -Be 3
        $result.SourceFiles[0].Path|Should -BeExactly 'src/Core/src/Quietly/engine/A.cs'
        $result.Mutation.Counts.Killed|Should -Be 1
        $result.Mutation.Undetected[0].File|Should -BeExactly 'src/Core/src/Quietly/engine/A.cs'
        $result.Tail.Count|Should -Be 40
        $result.Tail[-1]|Should -BeExactly 'line 45'
        Should -Invoke Write-Host -ModuleName EngineQualification -ParameterFilter {$Object -ceq 'line 45'} -Times 1 -Exactly
    }

    It 'reads the report with the batch selection when one is given' {
        $counted=Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory $script:run -Stryker 's' -Mutate '**/engine/A.cs' -Selected 'src/Core/src/Quietly/engine/A.cs'
        $counted.Mutation.Total|Should -Be 2
        $other=Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory ([IO.Path]::Combine($script:workspace,'run2')) -Stryker 's' -Mutate '**/engine/B.cs' -Selected 'src/Core/src/Quietly/engine/B.cs'
        $other.Mutation.Total|Should -Be 0
        $other.Mutation.OutOfSelection|Should -Be 2
    }

    It 'reports a whole selection when no glob bounds it' {
        $result=Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory $script:run -Stryker 's'
        $result.Partial|Should -BeFalse
        ($script:seen.Config|ConvertFrom-Json -AsHashtable)['stryker-config'].Contains('mutate')|Should -BeFalse
        $script:seen.Timeout|Should -Be 7200
    }

    It 'fails without a report, and keeps the process outcome' {
        $script:writeReportFile=$false
        $result=Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory $script:run -Stryker 's'
        $result.Outcome|Should -BeExactly 'Failed'
        $result.ProcessOutcome|Should -BeExactly 'Success'
        $result.Mutation|Should -BeNullOrEmpty
        $result.Report|Should -BeNullOrEmpty
    }

    It 'fails when Stryker fails, even with a report' {
        Mock Invoke-CiProcess -ModuleName EngineQualification {
            $output=$ArgumentList[[array]::IndexOf($ArgumentList,'--output')+1]
            $null=New-QuietTestFile ([IO.Path]::Combine($output,'reports','mutation-report.json')) '{"files":{}}'
            [pscustomobject]@{Outcome='Failed';ExitCode=3}
        }
        $result=Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory $script:run -Stryker 's'
        $result.Outcome|Should -BeExactly 'Failed'
        $result.ExitCode|Should -Be 3
        $result.Mutation.Total|Should -Be 0
    }
}

Describe 'Get-QuietEngineMutationBatches' {
    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'batches-'+[guid]::NewGuid().ToString('N'))
        $script:engine=[IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','engine')
        $script:source={param([string]$Relative,[int]$Bytes)$null=New-QuietTestFile ([IO.Path]::Combine($script:engine,$Relative)) ('x'*$Bytes)}
        Mock Get-QuietListedSourcePaths -ModuleName EngineQualification {$null}
    }

    It 'gives each source, largest first, to the batch with the fewest bytes, with globs anchored at the engine folder' {
        & $script:source 'A.cs' 50;& $script:source 'B.cs' 40;& $script:source 'Sub/C.cs' 30;& $script:source 'D.cs' 30
        & $script:source 'notes.md' 500;& $script:source 'bin/Release/E.cs' 500
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','Other.cs')) ('x'*900)
        $batches=@(Get-QuietEngineMutationBatches -WorkspaceRoot $script:workspace -Count 2)
        $batches.Count|Should -Be 2
        $batches[0].Index|Should -Be 1
        $batches[0].Count|Should -Be 2
        $batches[0].Files|Should -Be @('src/Core/src/Quietly/engine/A.cs','src/Core/src/Quietly/engine/Sub/C.cs')
        $batches[0].Mutate|Should -Be @('**/engine/A.cs','**/engine/Sub/C.cs')
        $batches[0].Bytes|Should -Be 80
        $batches[1].Index|Should -Be 2
        $batches[1].Files|Should -Be @('src/Core/src/Quietly/engine/B.cs','src/Core/src/Quietly/engine/D.cs')
        $batches[1].Bytes|Should -Be 70
    }

    It 'breaks a tie by the fewest files, then the lowest index, and leaves no batch empty' {
        & $script:source 'A.cs' 0;& $script:source 'B.cs' 0;& $script:source 'C.cs' 0;& $script:source 'D.cs' 10
        $batches=@(Get-QuietEngineMutationBatches -WorkspaceRoot $script:workspace -Count 3)
        @($batches|ForEach-Object {($_.Files|ForEach-Object {[IO.Path]::GetFileName($_)}) -join '+'})|Should -Be @('D.cs','A.cs+C.cs','B.cs')
    }

    It 'splits only the sources Git lists in a repository' {
        & $script:source 'A.cs' 5;& $script:source 'B.cs' 5
        Mock Get-QuietListedSourcePaths -ModuleName EngineQualification {
            $set=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal);[void]$set.Add('src/Core/src/Quietly/engine/B.cs');,$set
        }
        $batches=@(Get-QuietEngineMutationBatches -WorkspaceRoot $script:workspace -Count 1)
        $batches[0].Files|Should -Be @('src/Core/src/Quietly/engine/B.cs')
    }

    It 'refuses more batches than sources' {
        & $script:source 'A.cs' 5
        {Get-QuietEngineMutationBatches -WorkspaceRoot $script:workspace -Count 2}|Should -Throw -ExpectedMessage 'EngineMutationBatchesExceedSources: 2 batches for 1 sources'
    }

    It 'puts every source in exactly one non-empty batch, within one source of the lightest (generated)' {
        $null=Invoke-QuietProperty -Name 'engine mutation batches' -Seed (Get-QuietTestSeed) -Count 30 -Generator {
            param($random)
            $sizes=[ordered]@{};foreach($index in 1..$random.Next(1,12)){$sizes[('Dir'+$random.Next(0,3)+'/F'+$index+'.cs')]=$random.Next(0,40)}
            @{Sizes=$sizes;Count=$random.Next(1,$sizes.Count+1)}
        } -Property {
            param($case)
            $root=[IO.Path]::Combine($TestDrive,'g-'+[guid]::NewGuid().ToString('N'))
            foreach($name in $case.Sizes.Keys){$null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Core','src','Quietly','engine',$name)) ('x'*$case.Sizes[$name])}
            $batches=@(Get-QuietEngineMutationBatches -WorkspaceRoot $root -Count $case.Count)
            $files=@($batches|ForEach-Object {$_.Files})
            $expected=@($case.Sizes.Keys|ForEach-Object {'src/Core/src/Quietly/engine/'+$_}|Sort-Object -CaseSensitive)
            $largest=0;foreach($size in $case.Sizes.Values){if($size -gt $largest){$largest=$size}}
            $bytes=@($batches|ForEach-Object {$_.Bytes}|Sort-Object)
            ($batches.Count -eq $case.Count) -and (@($batches|Where-Object {!$_.Files.Count}).Count -eq 0) -and
                ((@($files|Sort-Object -CaseSensitive) -join "`n") -ceq ($expected -join "`n")) -and
                ($bytes[-1]-$bytes[0] -le $largest)
        }
    }
}

Describe 'Get-QuietEngineQualificationBlockers and Format-QuietEngineQualificationMarkdown' {
    BeforeAll {
        $script:coverage={param([int]$Covered=8,[int]$BranchCovered=2,[string]$Outcome='Success')
            [pscustomobject]@{Outcome=$Outcome;Modes=@([pscustomobject]@{Name='default';Outcome=$Outcome;Passed=3;Failed=$(if($Outcome -ceq 'Success'){0}else{1});Summary=$true},[pscustomobject]@{Name='recall';Outcome='Success';Passed=1;Failed=0;Summary=$false})
                Coverage=[pscustomobject]@{LinesCovered=$Covered;LinesValid=10;LinePercent=[math]::Round(100.0*$Covered/10,2);BranchesCovered=$BranchCovered;BranchesValid=4;BranchPercent=[math]::Round(100.0*$BranchCovered/4,2)
                    Files=@([pscustomobject]@{File='src/A.cs';Lines=6;LinesMissed=(10-$Covered);Branches=4;BranchesMissed=(4-$BranchCovered)},[pscustomobject]@{File='src/B.cs';Lines=4;LinesMissed=0;Branches=0;BranchesMissed=0})}}
        }
        $script:mutation={param([switch]$Partial,[int]$Survived=1)
            [pscustomobject]@{Outcome='Success';ProcessOutcome='Success';Partial=[bool]$Partial;Mutate=@($(if($Partial){'**/A.cs'}))
                Mutation=[pscustomobject]@{Counts=[pscustomobject][ordered]@{Killed=3;Survived=$Survived;NoCoverage=0;Timeout=0;CompileError=2;RuntimeError=0;Ignored=0;Pending=0};Total=5+$Survived;OutOfSelection=4;Files=@('src/A.cs');StrykerScore=[math]::Round(300.0/(3+$Survived),2);KilledPercent=[math]::Round(300.0/(3+$Survived),2)
                    Undetected=@(1..$Survived|ForEach-Object {[pscustomobject]@{File='src/A.cs';Line=$_;Column=1;Status='Survived';Mutator='String mutation';Replacement="a|b``c";Id=[string]$_}})}}
        }
        $script:result={param($Coverage,$Mutation)
            $value=[pscustomobject]@{Revision='abc';Dirty=$true;Host='linux-x64';StartedUtc='2026-12-21T00:00:00Z';Tools=[pscustomobject]@{Coverlet='coverlet.console 10.1.1';Stryker='dotnet-stryker 5.2.0'};Coverage=$Coverage;Mutation=$Mutation;Blockers=@()}
            $value.Blockers=Get-QuietEngineQualificationBlockers -Result $value
            $value
        }
    }

    It 'lists every gap of a full measurement' {
        $blockers=Get-QuietEngineQualificationBlockers -Result ([pscustomobject]@{Coverage=(& $script:coverage);Mutation=(& $script:mutation -Partial)})
        $blockers|Should -Be @('2 of 10 lines not covered.','2 of 4 branches not covered.','Mutation selection is partial.','1 Survived mutants.','2 CompileError mutants.','The PowerShell Core suite and native PTY paths are outside this scope.')
    }

    It 'names what was not measured and the runner modes that failed' {
        $blockers=Get-QuietEngineQualificationBlockers -Result ([pscustomobject]@{Coverage=$null;Mutation=$null})
        $blockers|Should -Be @('Coverage not measured.','Mutation not measured.','The PowerShell Core suite and native PTY paths are outside this scope.')
        $failed=Get-QuietEngineQualificationBlockers -Result ([pscustomobject]@{Coverage=(& $script:coverage 10 4 'Failed');Mutation=[pscustomobject]@{Outcome='Failed';ProcessOutcome='TimedOut';Partial=$false;Mutation=$null}})
        $failed|Should -Be @('A runner mode failed under coverage: default, recall.','Stryker.NET did not complete: TimedOut.','The PowerShell Core suite and native PTY paths are outside this scope.')
    }

    It 'writes the coverage and mutation sections with invariant percentages and escaped replacements' {
        $culture=[Threading.Thread]::CurrentThread.CurrentCulture
        try{
            [Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            $text=Format-QuietEngineQualificationMarkdown -Result (& $script:result (& $script:coverage 7 1) (& $script:mutation -Partial -Survived 2))
        }finally{[Threading.Thread]::CurrentThread.CurrentCulture=$culture}
        $text|Should -Match '(?m)^Revision `abc` with uncommitted changes, linux-x64, 2026-12-21T00:00:00Z\.$'
        $text|Should -Match '(?m)^## Coverage \(coverlet\.console 10\.1\.1\)$'
        $text|Should -Match '(?m)^\| Lines \| 7 \| 10 \| 70 % \|$'
        $text|Should -Match '(?m)^\| Branches \| 1 \| 4 \| 25 % \|$'
        $text|Should -Match '(?m)^\| default \| Success \| 3 \| 0 \|$'
        $text|Should -Match '(?m)^Files below 100 %: 1 of 2\.$'
        $text|Should -Match '(?m)^\| `src/A\.cs` \| 3 of 6 \| 3 of 4 \|$'
        $text|Should -Not -Match 'src/B\.cs'
        $text|Should -Match '(?m)^## Mutation \(dotnet-stryker 5\.2\.0, VSTest runner\)$'
        $text|Should -Match '(?m)^Selection: `\*\*/A\.cs` \(partial\)\. Process: Success\.$'
        $text|Should -Match '(?m)^Files in the selection: 1\. Mutants outside it, not counted: 4\.$'
        $text|Should -Match '(?m)^\| Survived \| 2 \|$'
        $text|Should -Match '(?m)^\| Total \| 7 \|$'
        $text|Should -Match '(?m)^Stryker score \(timeouts as detected\): 60 %\. Killed over valid mutants \(timeouts and runtime errors not killed\): 60 %\.$'
        $text|Should -Match ([regex]::Escape("| ``src/A.cs`` | 1 | Survived | String mutation | ``a\|b'c`` |"))
        $text|Should -Match '(?m)^- 3 of 10 lines not covered\.$'
        $text|Should -Match '(?m)^- A local measurement is a checkpoint, never qualification evidence\.$'
        $text.EndsWith("`n")|Should -BeTrue
        $text|Should -Not -Match "`r"
    }

    It 'bounds the listed files and mutants and says how many are left' {
        $coverage=& $script:coverage 7 1
        $coverage.Coverage.Files=@(1..3|ForEach-Object {[pscustomobject]@{File="src/F$_.cs";Lines=2;LinesMissed=1;Branches=0;BranchesMissed=0}})
        $text=Format-QuietEngineQualificationMarkdown -Result (& $script:result $coverage (& $script:mutation -Survived 3)) -Limit 2
        $text|Should -Match 'src/F2\.cs'
        $text|Should -Not -Match 'src/F3\.cs'
        $text|Should -Match '(?m)^\| 1 more in engine-qualification\.json \| \| \|$'
        $text|Should -Match '(?m)^\| 1 more in engine-qualification\.json \| \| \| \| \|$'
        $text|Should -Match '(?m)^Selection: every engine source\. Process: Success\.$'
    }

    It 'says what was not run, a missing report, and a clean revision' {
        $value=& $script:result $null $null
        $value.Dirty=$false
        $text=Format-QuietEngineQualificationMarkdown -Result $value
        $text|Should -Match '(?m)^Revision `abc`, linux-x64'
        $text|Should -Match '(?ms)^## Coverage\n\nNot run\.$'
        $text|Should -Match '(?ms)^## Mutation\n\nNot run: mutation is an explicit campaign \(`-Measure Mutation`\)\.$'
        $missing=& $script:result (& $script:coverage 10 4) ([pscustomobject]@{Outcome='Failed';ProcessOutcome='Failed';Partial=$false;Mutate=@();Mutation=$null})
        $text=Format-QuietEngineQualificationMarkdown -Result $missing
        $text|Should -Match '(?m)^No Stryker report was produced\.$'
        $text|Should -Match '(?m)^Files below 100 %: 0 of 2\.$'
        $text|Should -Not -Match '\| File \| Lines missed'
    }

    It 'says that nothing blocks when the list is empty' {
        $value=& $script:result (& $script:coverage 10 4) (& $script:mutation -Survived 0)
        $value.Blockers=@()
        $value.Mutation.Mutation.Undetected=@()
        $text=Format-QuietEngineQualificationMarkdown -Result $value
        $text|Should -Match '(?m)^- Nothing blocks within the measured scope\.$'
        $text|Should -Not -Match '\| File \| Line \| Status'
    }
}

Describe 'Invoke-QuietEngineQualification' {
    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'q-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:workspace)
        $script:tools=$null
        Mock Initialize-RunToolCache -ModuleName EngineQualification {
            $script:tools=[pscustomobject]@{Names=@($Packages|ForEach-Object {$_.Name});Directory=$OutputDirectory;Offline=[bool]$Offline}
            $paths=@{};foreach($package in $Packages){$paths[$package.Name]='/tools/'+$package.Name}
            [pscustomobject]@{Paths=$paths}
        }
        Mock Read-QuietRepositoryValue -ModuleName EngineQualification {if($Arguments[0] -ceq 'rev-parse'){'abc123'}else{' M file'}}
        Mock Invoke-QuietEngineCoverage -ModuleName EngineQualification {
            [pscustomobject]@{Outcome='Success';Modes=@();Coverage=[pscustomobject]@{LinesCovered=1;LinesValid=2;LinePercent=50;BranchesCovered=0;BranchesValid=0;BranchPercent=$null;Files=@()};Cobertura='c';Json='j';Coverlet=$Coverlet;Timeout=$TimeoutSeconds}
        }
        Mock Invoke-QuietEngineMutation -ModuleName EngineQualification {
            [pscustomobject]@{Outcome='Success';ProcessOutcome='Success';Partial=[bool]$Mutate.Count;Mutate=$Mutate;Concurrency=$Concurrency;Stryker=$Stryker
                Mutation=[pscustomobject]@{Counts=[pscustomobject]@{Killed=4;Survived=1;NoCoverage=1;Timeout=0;CompileError=0;RuntimeError=0;Ignored=0;Pending=0};Total=6;OutOfSelection=0;Files=@();StrykerScore=66.67;KilledPercent=66.67;Undetected=@()}}
        }
    }

    It 'measures coverage only by default, with the pinned coverlet, and writes JSON and Markdown' {
        $run=[IO.Path]::Combine($TestDrive,'out-'+[guid]::NewGuid().ToString('N'))
        $summary=Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -RunDirectory $run -TimeoutSeconds 7200
        $script:tools.Names|Should -Be @('coverlet.console')
        $script:tools.Directory|Should -BeExactly ([IO.Path]::Combine($script:workspace,'.cache','engine-tools'))
        $script:tools.Offline|Should -BeFalse
        Should -Invoke Invoke-QuietEngineCoverage -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {$Coverlet -ceq '/tools/coverlet.console' -and $TimeoutSeconds -eq 3600 -and $RunDirectory -ceq $run}
        Should -Invoke Invoke-QuietEngineMutation -ModuleName EngineQualification -Times 0 -Exactly
        $summary.LinePercent|Should -Be 50
        $summary.BranchPercent|Should -BeNullOrEmpty
        $summary.MutationScore|Should -BeNullOrEmpty
        $summary.Survivors|Should -BeNullOrEmpty
        $summary.Partial|Should -BeFalse
        $summary.Failed|Should -BeFalse
        $summary.Json|Should -BeExactly ([IO.Path]::Combine($run,'engine-qualification.json'))
        $json=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
        $json.SchemaVersion|Should -Be 1
        $json.Revision|Should -BeExactly 'abc123'
        $json.Dirty|Should -BeTrue
        $json.Tools.Coverlet|Should -BeExactly 'coverlet.console 10.1.1'
        $json.Tools.Stryker|Should -BeNullOrEmpty
        $json.Mutation|Should -BeNullOrEmpty
        $json.Blockers|Should -Contain 'Mutation not measured.'
        $json.RunDirectory|Should -BeExactly $run
        [IO.File]::ReadAllText($summary.Markdown)|Should -Match '(?m)^\| Lines \| 1 \| 2 \| 50 % \|$'
    }

    It 'measures both, with the pinned Stryker, a bounded selection and an offline cache' {
        $run=[IO.Path]::Combine($TestDrive,'out-'+[guid]::NewGuid().ToString('N'))
        $tools=[IO.Path]::Combine($TestDrive,'tools')
        $summary=Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -Measure Coverage,Mutation -Mutate '**/A.cs' -Concurrency 4 -RunDirectory $run -ToolsDirectory $tools -Offline -TimeoutSeconds 600
        $script:tools.Names|Should -Be @('coverlet.console','dotnet-stryker')
        $script:tools.Directory|Should -BeExactly $tools
        $script:tools.Offline|Should -BeTrue
        Should -Invoke Invoke-QuietEngineCoverage -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {$TimeoutSeconds -eq 600}
        Should -Invoke Invoke-QuietEngineMutation -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {$Stryker -ceq '/tools/dotnet-stryker' -and $Concurrency -eq 4 -and $TimeoutSeconds -eq 600 -and @($Mutate).Count -eq 1}
        $summary.MutationScore|Should -Be 66.67
        $summary.KilledPercent|Should -Be 66.67
        $summary.Survivors|Should -Be 2
        $summary.Partial|Should -BeTrue
        ([IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json).Tools.Stryker|Should -BeExactly 'dotnet-stryker 5.2.0'
    }

    It 'measures mutation alone without coverlet' {
        $run=[IO.Path]::Combine($TestDrive,'out-'+[guid]::NewGuid().ToString('N'))
        $summary=Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -Measure Mutation -RunDirectory $run
        $script:tools.Names|Should -Be @('dotnet-stryker')
        Should -Invoke Invoke-QuietEngineCoverage -ModuleName EngineQualification -Times 0 -Exactly
        $summary.LinePercent|Should -BeNullOrEmpty
        $summary.Partial|Should -BeFalse
    }

    It 'reports a failed coverage or mutation as failed' -ForEach @(@{Which='coverage'},@{Which='mutation'}) {
        if($Which -ceq 'coverage'){Mock Invoke-QuietEngineCoverage -ModuleName EngineQualification {[pscustomobject]@{Outcome='Failed';Modes=@();Coverage=[pscustomobject]@{LinesCovered=0;LinesValid=0;LinePercent=$null;BranchesCovered=0;BranchesValid=0;BranchPercent=$null;Files=@()}}}}
        else{Mock Invoke-QuietEngineMutation -ModuleName EngineQualification {[pscustomobject]@{Outcome='Failed';ProcessOutcome='TimedOut';Partial=$false;Mutate=@();Mutation=$null}}}
        $summary=Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -Measure Coverage,Mutation -RunDirectory ([IO.Path]::Combine($TestDrive,'out-'+[guid]::NewGuid().ToString('N')))
        $summary.Failed|Should -BeTrue
        if($Which -ceq 'mutation'){$summary.MutationScore|Should -BeNullOrEmpty;$summary.Survivors|Should -BeNullOrEmpty}
    }

    It 'mutates one batch with its globs, counts exactly its files and records the batch' {
        Mock Get-QuietEngineMutationBatches -ModuleName EngineQualification {
            [pscustomobject]@{Index=1;Count=2;Bytes=9;Files=[string[]]@('src/Core/src/Quietly/engine/A.cs');Mutate=[string[]]@('**/engine/A.cs')}
            [pscustomobject]@{Index=2;Count=2;Bytes=8;Files=[string[]]@('src/Core/src/Quietly/engine/B.cs','src/Core/src/Quietly/engine/Sub/C.cs');Mutate=[string[]]@('**/engine/B.cs','**/engine/Sub/C.cs')}
        }
        $run=[IO.Path]::Combine($TestDrive,'out-'+[guid]::NewGuid().ToString('N'))
        $summary=Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -Measure Mutation -Batch 2 -BatchCount 2 -RunDirectory $run
        Should -Invoke Get-QuietEngineMutationBatches -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {$Count -eq 2}
        Should -Invoke Invoke-QuietEngineMutation -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {($Mutate -join ',') -ceq '**/engine/B.cs,**/engine/Sub/C.cs' -and ($Selected -join ',') -ceq 'src/Core/src/Quietly/engine/B.cs,src/Core/src/Quietly/engine/Sub/C.cs'}
        $summary.Partial|Should -BeTrue
        $json=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
        $json.Batch.Index|Should -Be 2
        $json.Batch.Count|Should -Be 2
        $json.Batch.Files|Should -Be @('src/Core/src/Quietly/engine/B.cs','src/Core/src/Quietly/engine/Sub/C.cs')
        [IO.File]::ReadAllText($summary.Markdown)|Should -Match '(?m)^Selection: batch 2 of 2, 2 engine sources \(partial\)\. Process: Success\.$'
    }

    It 'passes no selection and records no batch without one' {
        $summary=Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -Measure Mutation -Mutate '**/A.cs' -RunDirectory ([IO.Path]::Combine($TestDrive,'out-'+[guid]::NewGuid().ToString('N')))
        Should -Invoke Invoke-QuietEngineMutation -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {!$PSBoundParameters.ContainsKey('Selected')}
        ([IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json).Batch|Should -BeNullOrEmpty
    }

    It 'defaults the run directory under artifacts/engine-qualification' {
        $summary=Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace
        [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($summary.Json))|Should -BeExactly ([IO.Path]::Combine($script:workspace,'artifacts','engine-qualification'))
        [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($summary.Json))|Should -Match '\A\d{8}-\d{6}\z'
    }

    It 'refuses <Case> before any tool or process' -ForEach @(
        @{Case='a selection without mutation';Arguments=@{Mutate=@('**/A.cs')};Code='EngineMutateRequiresMutation'}
        @{Case='an unknown measure';Arguments=@{Measure=@('Speed')};Code='*Speed*'}
        @{Case='a batch without its count';Arguments=@{Measure=@('Mutation');Batch=1};Code='EngineBatchIncomplete: *'}
        @{Case='a count without its batch';Arguments=@{Measure=@('Mutation');BatchCount=2};Code='EngineBatchIncomplete: *'}
        @{Case='a batch without mutation';Arguments=@{Batch=1;BatchCount=2};Code='EngineBatchRequiresMutation'}
        @{Case='a batch beside globs';Arguments=@{Measure=@('Mutation');Mutate=@('**/A.cs');Batch=1;BatchCount=2};Code='EngineBatchConflictsWithMutate'}
        @{Case='a batch past the count';Arguments=@{Measure=@('Mutation');Batch=3;BatchCount=2};Code='EngineBatchOutOfRange: 3 of 2'}
    ) {
        {Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -RunDirectory ([IO.Path]::Combine($TestDrive,'never')) @Arguments}|Should -Throw -ExpectedMessage $Code
        $script:tools|Should -BeNullOrEmpty
        [IO.Directory]::Exists([IO.Path]::Combine($TestDrive,'never'))|Should -BeFalse
    }

    It 'refuses a run directory that already holds files, and accepts an empty one' {
        $run=[IO.Path]::Combine($TestDrive,'used-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($run,'old.txt')) 'x'
        {Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -RunDirectory $run}|Should -Throw -ExpectedMessage "EngineRunDirectoryNotEmpty: $run"
        $script:tools|Should -BeNullOrEmpty
        $empty=[IO.Path]::Combine($TestDrive,'empty-'+[guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($empty)
        (Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -RunDirectory $empty).Json|Should -BeExactly ([IO.Path]::Combine($empty,'engine-qualification.json'))
    }
}

Describe 'Merge-QuietEngineQualification' {
    BeforeAll {
        $script:fileA='src/Core/src/Quietly/engine/A.cs'
        $script:fileB='src/Core/src/Quietly/engine/B.cs'
        $script:fileC='src/Core/src/Quietly/engine/Sub/C.cs'
        # One batch report as Invoke-QuietEngineQualification writes it; Change edits the ordered tree before it is written.
        $script:batchReport={param([int]$Index,[string[]]$Files,[hashtable]$Counts=@{},[object[]]$Undetected=@(),[string[]]$Counted=$Files,[scriptblock]$Change)
            $all=[ordered]@{};foreach($status in 'Killed','Survived','NoCoverage','Timeout','CompileError','RuntimeError','Ignored','Pending'){$all[$status]=[int]$Counts[$status]}
            $total=0;foreach($value in $all.Values){$total+=$value}
            $report=[ordered]@{
                SchemaVersion=1;Revision='abc123';Dirty=$false;Host='win-x64';StartedUtc='2026-12-21T00:00:00Z'
                Tools=[ordered]@{Coverlet=$null;Stryker='dotnet-stryker 5.2.0'}
                Batch=[ordered]@{Index=$Index;Count=2;Files=$Files}
                Coverage=$null
                Mutation=[ordered]@{Outcome='Success';ProcessOutcome='Success';Partial=$true;Concurrency=4;Mutation=[ordered]@{Counts=$all;Total=$total;OutOfSelection=7;Files=$Counted;Undetected=$Undetected}}
            }
            if($Change){& $Change $report}
            $report
        }
        $script:writeBatches={param([object[]]$Reports)
            $root=[IO.Path]::Combine($TestDrive,'batches-'+[guid]::NewGuid().ToString('N'))
            $index=0
            foreach($report in $Reports){$index++;$null=New-QuietTestFile ([IO.Path]::Combine($root,'serard-lab-quietcli-engine-mutation-Windows-batch'+$index,'engine-qualification.json')) (ConvertTo-Json -InputObject $report -Depth 12)}
            $root
        }
        $script:survivor={param([string]$File,[int]$Line)[ordered]@{File=$File;Line=$Line;Column=1;Status='Survived';Mutator='String mutation';Replacement='""';Id=[string]$Line}}
    }

    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'merge-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:workspace)
        $script:out=[IO.Path]::Combine($TestDrive,'merged-'+[guid]::NewGuid().ToString('N'))
        Mock Read-QuietRepositoryValue -ModuleName EngineQualification {'abc123'}
        Mock Get-QuietEngineMutationBatches -ModuleName EngineQualification {
            [pscustomobject]@{Index=1;Count=$Count;Bytes=9;Files=[string[]]@($script:fileA,$script:fileB);Mutate=[string[]]@('**/engine/A.cs','**/engine/B.cs')}
            [pscustomobject]@{Index=2;Count=$Count;Bytes=8;Files=[string[]]@($script:fileC);Mutate=[string[]]@('**/engine/Sub/C.cs')}
        }
        $script:first=& $script:batchReport 1 @($script:fileA,$script:fileB) @{Killed=5;Survived=1;CompileError=2} @((& $script:survivor $script:fileB 9))
        $script:second=& $script:batchReport 2 @($script:fileC) @{Killed=3;NoCoverage=1;Timeout=1} @((& $script:survivor $script:fileC 4),(& $script:survivor $script:fileC 2))
    }

    It 'sums the batches of the checkout into one whole report, scored again, and writes it like a measurement' {
        $root=& $script:writeBatches @($script:second,$script:first)
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path $root -RunDirectory $script:out
        Should -Invoke Get-QuietEngineMutationBatches -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {$Count -eq 2}
        $summary.Failed|Should -BeFalse
        $summary.Partial|Should -BeFalse
        $summary.MutationScore|Should -Be 81.82
        $summary.KilledPercent|Should -Be 72.73
        $summary.Survivors|Should -Be 2
        $summary.LinePercent|Should -BeNullOrEmpty
        $summary.Json|Should -BeExactly ([IO.Path]::Combine($script:out,'engine-qualification.json'))
        $json=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
        $json.Revision|Should -BeExactly 'abc123'
        $json.Batch|Should -BeNullOrEmpty
        $json.Tools.Stryker|Should -BeExactly 'dotnet-stryker 5.2.0'
        $json.Host|Should -BeExactly 'win-x64'
        $json.Dirty|Should -BeFalse
        $json.Mutation.Outcome|Should -BeExactly 'Success'
        $json.Mutation.ProcessOutcome|Should -BeExactly 'Success'
        $json.Mutation.Concurrency|Should -Be 4
        $json.Mutation.Mutation.Counts.Killed|Should -Be 8
        $json.Mutation.Mutation.Counts.CompileError|Should -Be 2
        $json.Mutation.Mutation.Total|Should -Be 13
        $json.Mutation.Mutation.OutOfSelection|Should -Be 0
        $json.Mutation.Mutation.Files|Should -Be @($script:fileA,$script:fileB,$script:fileC)
        @($json.Mutation.Mutation.Undetected|ForEach-Object {$_.File+':'+$_.Line})|Should -Be @(($script:fileB+':9'),($script:fileC+':2'),($script:fileC+':4'))
        @($json.Mutation.Batches|ForEach-Object {'{0}:{1}:{2}:{3}' -f $_.Index,$_.Outcome,$_.Sources,$_.Total})|Should -Be @('1:Success:2:8','2:Success:1:5')
        $json.Blockers|Should -Contain 'Coverage not measured.'
        $json.Blockers|Should -Not -Contain 'Mutation selection is partial.'
        $markdown=[IO.File]::ReadAllText($summary.Markdown)
        $markdown|Should -Match '(?m)^Selection: every engine source, merged from 2 batches\. Process: Success\.$'
        $markdown|Should -Match '(?m)^\| 1 \| Success \| 2 \| 8 \| win-x64 \|$'
    }

    It 'keeps a failed batch as a failure: listed, not counted, the result partial' {
        $script:second.Mutation.Outcome='Failed'
        $script:second.Mutation.Mutation=$null
        $script:second.Dirty=$true
        $script:second.Host='linux-x64'
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeBatches @($script:first,$script:second)) -RunDirectory $script:out
        $summary.Failed|Should -BeTrue
        $summary.Partial|Should -BeTrue
        $json=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
        $json.Mutation.ProcessOutcome|Should -BeExactly 'Failed in batch 2'
        $json.Mutation.Mutation.Total|Should -Be 8
        $json.Dirty|Should -BeTrue
        $json.Host|Should -BeExactly 'win-x64, linux-x64'
        $json.Blockers|Should -Contain 'Stryker.NET did not complete: Failed in batch 2.'
        $markdown=[IO.File]::ReadAllText($summary.Markdown)
        $markdown|Should -Match 'merged from 2 batches \(partial: a batch failed\)\.'
        $markdown|Should -Match '(?m)^\| 2 \| Failed \| 1 \| n/a \| linux-x64 \|$'
    }

    It 'reads the reports named one by one, and defaults its run directory beside the measurements' {
        $root=& $script:writeBatches @($script:first,$script:second)
        $paths=@(Get-ChildItem -LiteralPath $root -Recurse -File|ForEach-Object {$_.FullName})
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path $paths
        [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($summary.Json))|Should -BeExactly ([IO.Path]::Combine($script:workspace,'artifacts','engine-qualification'))
        [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($summary.Json))|Should -Match '\A\d{8}-\d{6}-merged\z'
    }

    It 'refuses <Case> before writing anything' -ForEach @(
        @{Case='a batch of another revision';Change={param($first,$second)$second.Revision='def456'};Code='EngineMergeRevisionMismatch: *'}
        @{Case='a report of another schema';Change={param($first,$second)$second.SchemaVersion=2};Code='EngineMergeInputMalformed: *'}
        @{Case='a report without mutation';Change={param($first,$second)$second.Mutation=$null};Code='EngineMergeInputMalformed: *'}
        @{Case='a report of no batch';Change={param($first,$second)$second.Batch=$null};Code='EngineMergeNotBatch: *'}
        @{Case='a batch index written as text';Change={param($first,$second)$second.Batch.Index='2'};Code='EngineMergeNotBatch: *'}
        @{Case='a batch count written as text';Change={param($first,$second)$second.Batch.Count='2'};Code='EngineMergeNotBatch: *'}
        @{Case='batches of two splits';Change={param($first,$second)$second.Batch.Count=3};Code='EngineMergeBatchCountMismatch: *'}
        @{Case='a batch numbered from zero';Change={param($first,$second)$second.Batch.Index=0};Code='EngineMergeBatchOutOfRange: *'}
        @{Case='a batch past the count';Change={param($first,$second)$second.Batch.Index=3};Code='EngineMergeBatchOutOfRange: *'}
        @{Case='a repeated batch';Change={param($first,$second)$second.Batch.Index=1};Code='EngineMergeBatchDuplicate: 1'}
        @{Case='a batch of other files';Change={param($first,$second)$first.Batch.Files=@($script:fileA)};Code='EngineMergeBatchFilesMismatch: 1'}
        @{Case='a counted file outside its batch';Change={param($first,$second)$second.Mutation.Mutation.Files=@($script:fileA)};Code="EngineMergeFileOutsideBatch: src/Core/src/Quietly/engine/A.cs"}
        @{Case='a file counted twice';Change={param($first,$second)$first.Mutation.Mutation.Files=@($script:fileA,$script:fileA)};Code="EngineMergeFileOverlap: src/Core/src/Quietly/engine/A.cs"}
    ) {
        & $Change $script:first $script:second
        $root=& $script:writeBatches @($script:first,$script:second)
        {Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path $root -RunDirectory $script:out}|Should -Throw -ExpectedMessage $Code
        [IO.Directory]::Exists($script:out)|Should -BeFalse
    }

    It 'refuses a missing batch' {
        {Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeBatches @($script:first)) -RunDirectory $script:out}|Should -Throw -ExpectedMessage 'EngineMergeBatchMissing: 2 of 2'
        [IO.Directory]::Exists($script:out)|Should -BeFalse
    }

    It 'fails with <Code> for <Case>' -ForEach @(
        @{Case='a path that does not exist';Make={[IO.Path]::Combine($TestDrive,'absent')};Code='EngineMergeInputMissing: *absent'}
        @{Case='a directory without reports';Make={$directory=[IO.Path]::Combine($TestDrive,'empty-'+[guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($directory);$directory};Code='EngineMergeInputMissing: no engine-qualification.json'}
        @{Case='a report that is not JSON';Make={New-QuietTestFile ([IO.Path]::Combine($TestDrive,'bad-'+[guid]::NewGuid().ToString('N'),'engine-qualification.json')) '{"Batch":'};Code='EngineMergeInputMalformed: *'}
    ) {
        {Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $Make) -RunDirectory $script:out}|Should -Throw -ExpectedMessage $Code
        [IO.Directory]::Exists($script:out)|Should -BeFalse
    }
}
