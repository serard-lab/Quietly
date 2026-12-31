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
    $script:mutant={param([string]$Id,[string]$Status,[int]$Line=1,[string]$Reason=$null,[string]$Mutator='String mutation',[string]$Replacement='""')
        $value=[ordered]@{id=$Id;mutatorName=$Mutator;replacement=$Replacement;location=[ordered]@{start=[ordered]@{line=$Line;column=3};end=[ordered]@{line=$Line;column=9}};status=$Status}
        if($Reason){$value['statusReason']=$Reason}
        $value
    }
    # JSON of Levels objects nested in one another around the number 1: each is one level of a ConvertFrom-Json depth.
    $script:nested={param([int]$Levels)$inner='1';foreach($level in 1..$Levels){$inner='{"x":'+$inner+'}'};$inner}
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
        @{Case='a negative failed count';Lines=@('{"Passed":1,"Failed":-1,"Partial":false,"Incomplete":false,"Cases":[]}');Code='EngineCasesSummaryMalformed: counts'}
        @{Case='a text count';Lines=@('{"Passed":"1","Failed":0,"Partial":false,"Incomplete":false,"Cases":[]}');Code='EngineCasesSummaryMalformed: counts'}
        @{Case='a fractional count';Lines=@('{"Passed":1.5,"Failed":0,"Partial":false,"Incomplete":false,"Cases":[]}');Code='EngineCasesSummaryMalformed: counts'}
    ) {
        {ConvertFrom-QuietEngineCaseSummary -Lines $Lines}|Should -Throw -ExpectedMessage $Code
    }

    It 'lists a case whose state is passed in another case as not passed' {
        $summary=ConvertFrom-QuietEngineCaseSummary -Lines @(& $script:summaryLine 1 0 @(@{Name='a';State='passed'},@{Name='b';State='Passed'}))
        $summary.FailedCases|Should -Be @('a')
    }

    It 'reads a summary nested 16 levels deep and refuses one level more' {
        # The summary object is the first level.
        $line={param([int]$Levels)'{"Passed":1,"Failed":0,"Partial":false,"Incomplete":false,"Cases":[],"Extra":'+(& $script:nested $Levels)+'}'}
        (ConvertFrom-QuietEngineCaseSummary -Lines @(& $line 15)).Passed|Should -Be 1
        {ConvertFrom-QuietEngineCaseSummary -Lines @(& $line 16)}|Should -Throw -ExpectedMessage 'EngineCasesSummaryMalformed'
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
        $arguments|Should -Be @('c/coverlet.dll','b/Tests.dll','--target','dotnet','--targetargs','b/Tests.dll "n a" --recall-only','--include','[Quietly.Engine]*','--exclude-by-file','**/obj/**','--format','json','--format','cobertura','--output',('out/recall'+$separator))
        ,$arguments|Should -BeOfType [string[]]
    }

    It 'merges with the previous mode when one is given' {
        $arguments=Get-QuietEngineCoverageArguments -Coverlet c -Assembly a -RunnerArguments @() -OutputDirectory o -MergeWith 'prev/coverage.json'
        $arguments[-2..-1]|Should -Be @('--merge-with','prev/coverage.json')
        $arguments[2..4]|Should -Be @('--target','dotnet','--targetargs')
        $arguments[5]|Should -BeExactly 'a'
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

Describe 'ConvertFrom-QuietCoverletReport' {
    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'points-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:workspace)
        $script:report=[IO.Path]::Combine($script:workspace,'coverage.json')
        $script:source={param([string[]]$Parts)[IO.Path]::Combine([string[]](@($script:workspace)+$Parts))}
    }

    It 'reads lines and arms of every module, relative with forward slashes, and keeps the highest count' {
        $a=& $script:source 'src','A.cs'
        $b=& $script:source 'src','Sub','B.cs'
        $text=ConvertTo-Json -Depth 8 -InputObject ([ordered]@{
            'One.dll'=[ordered]@{$a=[ordered]@{'A'=[ordered]@{
                'M1'=@{Lines=[ordered]@{'3'=0;'1'=2};Branches=@(@{Line=3;Offset=4;EndOffset=6;Path=0;Ordinal=0;Hits=0})}
                'M2'=@{Lines=@{'3'=5};Branches=@()}
            }}}
            'Two.dll'=[ordered]@{$b=@{'B'=@{'M'=@{Lines=@{'7'=0};Branches=@(@{Line=7;Offset=1;EndOffset=2;Path=1;Ordinal=3;Hits=4})}}};$a=@{'A'=@{'M1'=@{Lines=@{'3'=1};Branches=@(@{Line=3;Offset=4;EndOffset=6;Path=0;Ordinal=0;Hits=9})}}}}
        })
        $null=New-QuietTestFile $script:report $text
        $points=ConvertFrom-QuietCoverletReport -Path $script:report -WorkspaceRoot ($script:workspace+[IO.Path]::DirectorySeparatorChar)
        @($points.Keys)|Should -Be @('src/A.cs','src/Sub/B.cs')
        @($points['src/A.cs'].Lines.Keys)|Should -Be @(1,3)
        @($points['src/A.cs'].Lines.Values)|Should -Be @(2,5)
        @($points['src/A.cs'].Branches.Keys)|Should -Be @('A|M1|3|4|6|0|0')
        $points['src/A.cs'].Branches['A|M1|3|4|6|0|0']|Should -Be 9
        @($points['src/Sub/B.cs'].Branches.Keys)|Should -Be @('B|M|7|1|2|1|3')
        $points['src/Sub/B.cs'].Lines[7]|Should -Be 0
    }

    It 'refuses a source <Case>' -ForEach @(
        @{Case='in a sibling directory';Source={[IO.Path]::Combine($TestDrive,'other','A.cs')}}
        @{Case='that is the parent directory';Source={$TestDrive}}
        @{Case='on another root';Source={if($IsWindows){'Q:\elsewhere\A.cs'}else{'/elsewhere/A.cs'}}}
    ) {
        $path=& $Source
        $null=New-QuietTestFile $script:report (ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{$path=@{'A'=@{'M'=@{Lines=@{'1'=1};Branches=@()}}}}})
        {ConvertFrom-QuietCoverletReport -Path $script:report -WorkspaceRoot $script:workspace}|Should -Throw -ExpectedMessage ('CoverletReportOutsideWorkspace: '+$path)
    }

    It 'turns backslashes into forward slashes on every host' {
        # A Windows separator, and on Unix a name character, that coverlet writes in a source path.
        $source=$script:workspace+[IO.Path]::DirectorySeparatorChar+'src\Sub\B.cs'
        $null=New-QuietTestFile $script:report (ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{$source=@{'B'=@{'M'=@{Lines=@{'1'=1};Branches=@()}}}}})
        @((ConvertFrom-QuietCoverletReport -Path $script:report -WorkspaceRoot $script:workspace).Keys)|Should -Be @('src/Sub/B.cs')
    }

    It 'accepts a source whose name starts with two dots' {
        $null=New-QuietTestFile $script:report (ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source '..A.cs')=@{'A'=@{'M'=@{Lines=@{'1'=1};Branches=@()}}}}})
        @((ConvertFrom-QuietCoverletReport -Path $script:report -WorkspaceRoot $script:workspace).Keys)|Should -Be @('..A.cs')
    }

    It 'fails with <Code> for <Case>' -ForEach @(
        @{Case='text that is not JSON';Body={'{"One.dll":'};Code='CoverletReportMalformed: *coverage.json'}
        @{Case='a JSON value that is not an object';Body={'1'};Code='CoverletReportMalformed: *coverage.json'}
        @{Case='a module that is not an object';Body={'{"One.dll":1}'};Code='CoverletReportMalformed: *coverage.json'}
        @{Case='a source that is not an object';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=1}}};Code='CoverletReportMalformed: *A.cs'}
        @{Case='a class that is not an object';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'Klass'=1}}}};Code='CoverletReportMalformed: Klass'}
        @{Case='a method that is not an object';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'Meth'=1}}}}};Code='CoverletReportMalformed: Meth'}
        @{Case='a method without lines';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'Meth'=@{Branches=@()}}}}}};Code='CoverletReportMalformed: Meth'}
        @{Case='branches that are not a list';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'Meth'=@{Lines=@{};Branches=@{}}}}}}};Code='CoverletReportMalformed: Meth'}
        @{Case='an arm that is not an object';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'Meth'=@{Lines=@{};Branches=@(1)}}}}}};Code='CoverletReportMalformed: Meth'}
        @{Case='an arm without hits';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'M'=@{Lines=@{};Branches=@(@{Line=1})}}}}}};Code='CoverletReportMalformed: hits of A|M|1||||'}
        @{Case='negative hits';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'M'=@{Lines=@{'2'=-1};Branches=@()}}}}}};Code='CoverletReportMalformed: hits of 2'}
        @{Case='hits written as text';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'M'=@{Lines=@{'2'='1'};Branches=@()}}}}}};Code='CoverletReportMalformed: hits of 2'}
        @{Case='fractional hits';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'M'=@{Lines=@{'2'=1.5};Branches=@()}}}}}};Code='CoverletReportMalformed: hits of 2'}
        @{Case='line zero';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'M'=@{Lines=@{'0'=1};Branches=@()}}}}}};Code='CoverletReportMalformed: line 0'}
        @{Case='a signed line';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'M'=@{Lines=@{'+1'=1};Branches=@()}}}}}};Code='CoverletReportMalformed: line +1'}
        @{Case='a line that is not a number';Body={ConvertTo-Json -Depth 8 -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'M'=@{Lines=@{'x'=1};Branches=@()}}}}}};Code='CoverletReportMalformed: line x'}
    ) {
        $null=New-QuietTestFile $script:report (& $Body)
        {ConvertFrom-QuietCoverletReport -Path $script:report -WorkspaceRoot $script:workspace}|Should -Throw -ExpectedMessage $Code
    }

    It 'refuses a missing report with CoverletReportMalformed' {
        {ConvertFrom-QuietCoverletReport -Path ([IO.Path]::Combine($script:workspace,'absent.json')) -WorkspaceRoot $script:workspace}|Should -Throw -ExpectedMessage 'CoverletReportMalformed: *absent.json'
    }

    It 'reads a report nested 16 levels deep and refuses one level more' {
        # Report, module, source, class, method, branch list and arm are the first seven levels.
        $text={param([int]$Levels)ConvertTo-Json -Depth 8 -Compress -InputObject @{'One.dll'=@{(& $script:source 'A.cs')=@{'A'=@{'M'=@{Lines=@{};Branches=@(@{Line=1;Hits=1;Extra='EXTRA'})}}}}} |ForEach-Object {$_.Replace('"EXTRA"',(& $script:nested $Levels))}}
        $null=New-QuietTestFile $script:report (& $text 9)
        (ConvertFrom-QuietCoverletReport -Path $script:report -WorkspaceRoot $script:workspace)['A.cs'].Branches.Count|Should -Be 1
        $null=New-QuietTestFile $script:report (& $text 10)
        {ConvertFrom-QuietCoverletReport -Path $script:report -WorkspaceRoot $script:workspace}|Should -Throw -ExpectedMessage 'CoverletReportMalformed: *coverage.json'
    }
}

Describe 'Coverage points' {
    BeforeAll {
        # Points of one file, as the readers return them.
        $script:pointsOf={param([hashtable]$Files)
            $points=[Collections.Generic.SortedDictionary[string,object]]::new([StringComparer]::Ordinal)
            foreach($name in $Files.Keys){
                $entry=[pscustomobject]@{Lines=[Collections.Generic.SortedDictionary[int,long]]::new();Branches=[Collections.Generic.SortedDictionary[string,long]]::new([StringComparer]::Ordinal)}
                foreach($line in $Files[$name].Lines.GetEnumerator()){$entry.Lines[[int]$line.Key]=[long]$line.Value}
                foreach($arm in $Files[$name].Branches.GetEnumerator()){$entry.Branches[[string]$arm.Key]=[long]$arm.Value}
                $points[$name]=$entry
            }
            ,$points
        }
    }

    BeforeEach {$script:file=[IO.Path]::Combine($TestDrive,'p-'+[guid]::NewGuid().ToString('N'),'points.json')}

    It 'writes points that read back the same, line numbers and arm keys as JSON names' {
        $points=& $script:pointsOf @{'src/B.cs'=@{Lines=@{10=0;2=3};Branches=@{'b|2'=1;'a|1'=0}};'src/A.cs'=@{Lines=@{};Branches=@{}}}
        Write-QuietCoveragePoints -Path $script:file -Points $points
        $document=[IO.File]::ReadAllText($script:file)|ConvertFrom-Json -AsHashtable
        $document['SchemaVersion']|Should -Be 1
        @($document['Files'].Keys)|Should -Be @('src/A.cs','src/B.cs')
        @($document['Files']['src/B.cs']['Lines'].Keys)|Should -Be @('2','10')
        @($document['Files']['src/B.cs']['Branches'].Keys)|Should -Be @('a|1','b|2')
        $back=Read-QuietCoveragePoints -Path $script:file
        @($back.Keys)|Should -Be @('src/A.cs','src/B.cs')
        @($back['src/B.cs'].Lines.Keys)|Should -Be @(2,10)
        @($back['src/B.cs'].Lines.Values)|Should -Be @(3,0)
        $back['src/B.cs'].Branches['b|2']|Should -Be 1
        $back['src/A.cs'].Lines.Count|Should -Be 0
    }

    It 'reads points nested 8 levels deep and refuses one level more' {
        # Document, Files and a file are the first three levels.
        $text={param([int]$Levels)'{"SchemaVersion":1,"Files":{"a.cs":{"Lines":{},"Branches":{},"Extra":'+(& $script:nested $Levels)+'}}}'}
        $null=New-QuietTestFile $script:file (& $text 5)
        @((Read-QuietCoveragePoints -Path $script:file).Keys)|Should -Be @('a.cs')
        $null=New-QuietTestFile $script:file (& $text 6)
        {Read-QuietCoveragePoints -Path $script:file}|Should -Throw -ExpectedMessage 'CoveragePointsMalformed: *points.json'
    }

    It 'writes and reads back any points, and a join with itself changes nothing (generated)' {
        $null=Invoke-QuietProperty -Name 'coverage points round trip' -Seed (Get-QuietTestSeed) -Count 100 -Generator {
            param($random)
            $files=@{}
            foreach($index in 1..$random.Next(0,4)){
                $lines=@{};foreach($n in 1..$random.Next(0,5)){$lines[$random.Next(1,40)]=$random.Next(0,3)}
                $arms=@{};foreach($n in 1..$random.Next(0,5)){$arms[(New-QuietRandomString $random -Alphabet 'ab|:. é' -MinLength 1 -MaxLength 6)]=$random.Next(0,3)}
                $files['src/'+(New-QuietRandomString $random -Alphabet 'abAB_' -MinLength 1 -MaxLength 5)+'.cs']=@{Lines=$lines;Branches=$arms}
            }
            ,(& $script:pointsOf $files)
        } -Property {
            param($points)
            $file=[IO.Path]::Combine($TestDrive,'gen-'+[guid]::NewGuid().ToString('N'),'points.json')
            Write-QuietCoveragePoints -Path $file -Points $points
            $render={param($p)@(foreach($name in $p.Keys){$name+'='+(@($p[$name].Lines.GetEnumerator()|ForEach-Object {[string]$_.Key+':'+$_.Value}) -join ',')+'/'+(@($p[$name].Branches.GetEnumerator()|ForEach-Object {$_.Key+':'+$_.Value}) -join ',')}) -join ';'}
            $expected=& $render $points
            if((& $render (Read-QuietCoveragePoints -Path $file)) -cne $expected){throw ('round trip of '+$expected)}
            if((& $render (Merge-QuietCoveragePoints -Points @($points,$points))) -cne $expected){throw ('self join of '+$expected)}
            $true
        }
    }

    It 'reads no file at all from an empty Files object' {
        $null=New-QuietTestFile $script:file '{"SchemaVersion":1,"Files":{}}'
        (Read-QuietCoveragePoints -Path $script:file).Count|Should -Be 0
    }

    It 'fails with <Code> for <Case>' -ForEach @(
        @{Case='a missing file';Text=$null;Code='CoveragePointsMalformed: *points.json'}
        @{Case='text that is not JSON';Text='{"SchemaVersion":';Code='CoveragePointsMalformed: *points.json'}
        @{Case='a JSON value that is not an object';Text='1';Code='CoveragePointsMalformed: *points.json'}
        @{Case='another schema';Text='{"SchemaVersion":2,"Files":{}}';Code='CoveragePointsMalformed: *points.json'}
        @{Case='no files';Text='{"SchemaVersion":1}';Code='CoveragePointsMalformed: *points.json'}
        @{Case='a file that is not an object';Text='{"SchemaVersion":1,"Files":{"a.cs":1}}';Code='CoveragePointsMalformed: a.cs'}
        @{Case='a file without lines';Text='{"SchemaVersion":1,"Files":{"a.cs":{"Branches":{}}}}';Code='CoveragePointsMalformed: a.cs'}
        @{Case='branches written as a list';Text='{"SchemaVersion":1,"Files":{"a.cs":{"Lines":{},"Branches":[]}}}';Code='CoveragePointsMalformed: a.cs'}
        @{Case='a line that is not a number';Text='{"SchemaVersion":1,"Files":{"a.cs":{"Lines":{"x":1},"Branches":{}}}}';Code='CoveragePointsMalformed: line x'}
        @{Case='negative line hits';Text='{"SchemaVersion":1,"Files":{"a.cs":{"Lines":{"4":-1},"Branches":{}}}}';Code='CoveragePointsMalformed: hits of 4'}
        @{Case='arm hits written as text';Text='{"SchemaVersion":1,"Files":{"a.cs":{"Lines":{},"Branches":{"k":"1"}}}}';Code='CoveragePointsMalformed: hits of k'}
    ) {
        if($null -ne $Text){$null=New-QuietTestFile $script:file $Text}
        {Read-QuietCoveragePoints -Path $script:file}|Should -Throw -ExpectedMessage $Code
    }

    It 'joins hosts: a file of either host, and a line or an arm covered by either' {
        $windows=& $script:pointsOf @{'src/A.cs'=@{Lines=@{1=2;2=0};Branches=@{'k1'=1;'k2'=0}};'src/W.cs'=@{Lines=@{1=0};Branches=@{}}}
        $linux=& $script:pointsOf @{'src/A.cs'=@{Lines=@{2=4;3=0};Branches=@{'k2'=0;'k3'=7}};'src/L.cs'=@{Lines=@{5=1};Branches=@{}}}
        $merged=Merge-QuietCoveragePoints -Points @($windows,$linux)
        @($merged.Keys)|Should -Be @('src/A.cs','src/L.cs','src/W.cs')
        @($merged['src/A.cs'].Lines.Keys)|Should -Be @(1,2,3)
        @($merged['src/A.cs'].Lines.Values)|Should -Be @(2,4,0)
        @($merged['src/A.cs'].Branches.Values)|Should -Be @(1,0,7)
        $merged['src/L.cs'].Lines[5]|Should -Be 1
        # The inputs are left as they were.
        $windows['src/A.cs'].Lines.Count|Should -Be 2
    }

    It 'refuses to join negative hits' {
        $bad=& $script:pointsOf @{'a.cs'=@{Lines=@{1=-1};Branches=@{}}}
        {Merge-QuietCoveragePoints -Points @($bad)}|Should -Throw -ExpectedMessage 'CoveragePointsMalformed: hits of 1'
        $arm=& $script:pointsOf @{'a.cs'=@{Lines=@{};Branches=@{'k'=-2}}}
        {Merge-QuietCoveragePoints -Points @($arm)}|Should -Throw -ExpectedMessage 'CoveragePointsMalformed: hits of k'
    }

    It 'counts covered lines and arms in total and by file, the most missed first' {
        $points=& $script:pointsOf @{
            'b.cs'=@{Lines=@{1=0;2=1};Branches=@{'x'=0}}
            'a.cs'=@{Lines=@{1=0;2=1};Branches=@{'x'=0}}
            'c.cs'=@{Lines=@{1=1};Branches=@{'x'=0;'y'=0;'z'=3}}
            'd.cs'=@{Lines=@{1=0;2=0};Branches=@{}}
        }
        $totals=ConvertTo-QuietCoverageTotals -Points $points
        $totals.LinesCovered|Should -Be 3
        $totals.LinesValid|Should -Be 7
        $totals.LinePercent|Should -Be 42.86
        $totals.BranchesCovered|Should -Be 1
        $totals.BranchesValid|Should -Be 5
        $totals.BranchPercent|Should -Be 20
        @($totals.Files|ForEach-Object {'{0}:{1}/{2}:{3}/{4}' -f $_.File,$_.LinesMissed,$_.Lines,$_.BranchesMissed,$_.Branches})|Should -Be @('d.cs:2/2:0/0','a.cs:1/2:1/1','b.cs:1/2:1/1','c.cs:0/1:2/3')
    }

    It 'rounds both percentages to two decimals' {
        $totals=ConvertTo-QuietCoverageTotals -Points (& $script:pointsOf @{'a.cs'=@{Lines=@{1=1;2=1;3=0};Branches=@{'x'=1;'y'=1;'z'=0}}})
        $totals.LinePercent|Should -Be 66.67
        $totals.BranchPercent|Should -Be 66.67
    }

    It 'counts nothing, with no percentage, for empty points' {
        $totals=ConvertTo-QuietCoverageTotals -Points (& $script:pointsOf @{})
        $totals.LinesValid|Should -Be 0
        $totals.LinePercent|Should -BeNullOrEmpty
        $totals.BranchPercent|Should -BeNullOrEmpty
        @($totals.Files).Count|Should -Be 0
    }
}

Describe 'Invoke-QuietEngineCoverage' {
    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'cov-'+[guid]::NewGuid().ToString('N'))
        $script:built=[IO.Path]::Combine($script:workspace,'src','Core','test','Quietly.Tests','lib','engine-tests')
        $null=New-QuietTestFile ([IO.Path]::Combine($script:built,'Quietly.Engine.Tests.dll')) 'runner'
        $null=New-QuietTestFile ([IO.Path]::Combine($script:built,'nested','x.json')) '{}'
        $script:run=[IO.Path]::Combine($script:workspace,'run')
        $script:calls=[Collections.Generic.List[object]]::new()
        $script:failMode=$null;$script:silentMode=$null;$script:noReportMode=$null;$script:caseFailMode=$null;$script:lowerMode=$null
        # The coverlet report every mode writes: two lines of one file, one of them covered, and one arm of two covered.
        $script:coverletReport={param([hashtable]$Lines,[object[]]$Branches=@())
            ConvertTo-Json -Depth 8 -InputObject @{'Quietly.Engine.dll'=@{([IO.Path]::Combine($script:workspace,'src','A.cs'))=@{'A'=@{'System.Void A::M()'=@{Lines=$Lines;Branches=$Branches}}}}}
        }
        $script:coverageJson=& $script:coverletReport @{'1'=1;'2'=0} @(@{Line=1;Offset=4;EndOffset=6;Path=0;Ordinal=0;Hits=2},@{Line=1;Offset=4;EndOffset=9;Path=1;Ordinal=1;Hits=0})
        Mock Invoke-CiProcess -ModuleName EngineQualification {
            $output=$ArgumentList[[array]::IndexOf($ArgumentList,'--output')+1]
            $mode=[IO.Path]::GetFileName($output.TrimEnd('\','/'))
            $script:calls.Add([pscustomobject]@{Mode=$mode;Arguments=$ArgumentList;WorkingDirectory=$WorkingDirectory;Timeout=$TimeoutSeconds;RecallRoot=$env:QUIETLY_RECALL_TEST_ROOT})
            if($mode -cne $script:noReportMode){
                $null=New-QuietTestFile ([IO.Path]::Combine($output,'coverage.json')) $script:coverageJson
            }
            if($mode -cne $script:silentMode){
                $failed=if($mode -ceq $script:failMode -or $mode -ceq $script:caseFailMode){1}else{0}
                $null=& $OnOutput ([pscustomobject]@{Stream='stdout';Text='Calculating coverage'}) $State
                $null=& $OnOutput ([pscustomobject]@{Stream='stdout';Text=('{"Passed":3,"Failed":'+$failed+',"Partial":false,"Incomplete":false,"Cases":[{"Name":"x","State":"'+$(if($failed){'Failed'}else{'Passed'})+'"}]}')}) $State
                # The last summary line of standard error is never the runner's.
                $null=& $OnOutput ([pscustomobject]@{Stream='stderr';Text='{"Passed":99,"Failed":0,"Partial":false,"Incomplete":false,"Cases":[]}'}) $State
            }
            [pscustomobject]@{Outcome=$(if($mode -ceq $script:failMode){'Failed'}elseif($mode -ceq $script:lowerMode){'success'}else{'Success'});ExitCode=0}
        }
    }

    It 'runs the four modes on a copy of the runner, chains their merges and reads the last report' {
        Remove-Item Env:QUIETLY_RECALL_TEST_ROOT -ErrorAction Ignore
        $result=Invoke-QuietEngineCoverage -WorkspaceRoot $script:workspace -RunDirectory $script:run -Coverlet 'coverlet.dll' -TimeoutSeconds 45
        $result.Outcome|Should -BeExactly 'Success'
        @($script:calls|ForEach-Object {$_.Mode})|Should -Be @('default','configuration','recall','telemetry')
        $copy=[IO.Path]::Combine($script:run,'coverage','bin','Quietly.Engine.Tests.dll')
        [IO.File]::ReadAllText($copy)|Should -BeExactly 'runner'
        [IO.File]::Exists([IO.Path]::Combine($script:run,'coverage','bin','nested','x.json'))|Should -BeTrue
        $script:calls|ForEach-Object {$_.Arguments[1]|Should -BeExactly $copy}
        $script:calls[0].Arguments|Should -Not -Contain '--merge-with'
        for($index=1;$index -lt 4;$index++){
            $arguments=$script:calls[$index].Arguments
            $arguments[[array]::IndexOf($arguments,'--merge-with')+1]|Should -BeExactly ([IO.Path]::Combine($script:run,'coverage',$script:calls[$index-1].Mode,'coverage.json'))
        }
        $script:calls|ForEach-Object {$_.Timeout|Should -Be 45;$_.WorkingDirectory|Should -BeExactly ([IO.Path]::Combine($script:run,'coverage'));$_.RecallRoot|Should -BeExactly ([IO.Path]::Combine($script:run,'coverage','recall-root'))}
        Test-Path Env:QUIETLY_RECALL_TEST_ROOT|Should -BeFalse
        @($result.Modes|ForEach-Object {$_.Passed})|Should -Be @(3,3,3,3)
        $result.Coverage.LinesValid|Should -Be 2
        $result.Coverage.LinesCovered|Should -Be 1
        $result.Coverage.BranchesValid|Should -Be 2
        $result.Coverage.BranchesCovered|Should -Be 1
        $result.Points|Should -BeExactly 'coverage/points.json'
        $points=Read-QuietCoveragePoints -Path ([IO.Path]::Combine($script:run,'coverage','points.json'))
        @($points.Keys)|Should -Be @('src/A.cs')
        @($points['src/A.cs'].Lines.Keys)|Should -Be @(1,2)
        @($points['src/A.cs'].Branches.Values)|Should -Be @(2,0)
        $result.Cobertura|Should -BeExactly ([IO.Path]::Combine($script:run,'coverage','telemetry','coverage.cobertura.xml'))
        $result.Json|Should -BeExactly ([IO.Path]::Combine($script:run,'coverage','telemetry','coverage.json'))
    }

    It 'fails the measurement when a mode <Case>, and keeps measuring' -ForEach @(
        @{Case='fails a case and its process';Fail='recall';Mode='recall';Failed=1;Summary=$true;Outcome='Failed'}
        @{Case='fails a case under a successful process';CaseFail='recall';Mode='recall';Failed=1;Summary=$true;Outcome='Success'}
        @{Case='reports no summary';Silent='configuration';Mode='configuration';Failed=0;Summary=$false;Outcome='Success'}
        @{Case='ends with an outcome in another case';Lower='telemetry';Mode='telemetry';Failed=0;Summary=$true;Outcome='success'}
    ) {
        $script:failMode=$_['Fail'];$script:silentMode=$_['Silent'];$script:caseFailMode=$_['CaseFail'];$script:lowerMode=$_['Lower']
        $result=Invoke-QuietEngineCoverage -WorkspaceRoot $script:workspace -RunDirectory $script:run -Coverlet 'c'
        $result.Outcome|Should -BeExactly 'Failed'
        $script:calls.Count|Should -Be 4
        $entry=@($result.Modes|Where-Object {$_.Name -ceq $Mode})[0]
        $entry.Failed|Should -Be $Failed
        $entry.Summary|Should -Be $Summary
        $entry.Outcome|Should -BeExactly $Outcome
        if($Failed){$entry.FailedCases|Should -Be @('x')}elseif(!$Summary){$entry.Passed|Should -Be 0}
    }

    It 'refuses an unbuilt runner before any process' {
        [IO.File]::Delete([IO.Path]::Combine($script:built,'Quietly.Engine.Tests.dll'))
        {Invoke-QuietEngineCoverage -WorkspaceRoot $script:workspace -RunDirectory $script:run -Coverlet 'c'}|Should -Throw -ExpectedMessage 'EngineCasesNotBuilt*'
        $script:calls.Count|Should -Be 0
    }

    It 'fails with EngineCoverageEmpty when coverlet instrumented no line, and accepts a single line' {
        $script:coverageJson='{}'
        {Invoke-QuietEngineCoverage -WorkspaceRoot $script:workspace -RunDirectory $script:run -Coverlet 'c'}|Should -Throw -ExpectedMessage 'EngineCoverageEmpty: coverlet instrumented no line of Quietly.Engine; build the engine on this host'
        [IO.File]::Exists([IO.Path]::Combine($script:run,'coverage','points.json'))|Should -BeFalse
        $script:coverageJson=& $script:coverletReport @{'1'=0}
        $single=Invoke-QuietEngineCoverage -WorkspaceRoot $script:workspace -RunDirectory ([IO.Path]::Combine($script:workspace,'run-single')) -Coverlet 'c'
        $single.Coverage.LinesValid|Should -Be 1
        $single.Outcome|Should -BeExactly 'Success'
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
        foreach($file in @('src/Core/src/Quietly/engine/Quietly.Engine.csproj','src/Core/src/Quietly/engine/A.cs','src/Core/src/Quietly/engine/Upper.CS','src/Core/src/Quietly/engine/Cmdlets/B.cs','src/Core/src/Quietly/engine/notes.md','src/Core/src/Quietly/engine/bin/Release/x.cs','src/Core/test/Quietly.Tests/engine-tests/Program.cs','src/Core/test/Quietly.Tests/engine-case-tests/Quietly.Engine.CaseTests.csproj','src/Core/test/Quietly.Tests/engine-case-tests/adapter-build-manifest.json','src/Core/test/Quietly.Tests/recall-tools/RecallDevelopment.cs','src/Core/src/Quietly/protocol.json','Directory.Build.props','Directory.Packages.props','src/Core/src/Quietly/Quietly.psm1')){
            $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,$file)) ('content of '+$file)
        }
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'global.json')) '{"sdk":{"version":"11.0.100","paths":[".dotnet/11.0.100","$host$","/opt/dotnet"]},"other":1}'
        $script:destination=[IO.Path]::Combine($TestDrive,'dest-'+[guid]::NewGuid().ToString('N'))
        Mock Get-QuietListedSourcePaths -ModuleName EngineQualification {$null}
    }

    It 'copies the source closure only, and points the SDK paths at the checkout' {
        $files=@(Copy-QuietEngineMutationSources -WorkspaceRoot $script:workspace -Destination $script:destination)
        $copied=@(Get-ChildItem -LiteralPath $script:destination -Recurse -File|ForEach-Object {[IO.Path]::GetRelativePath($script:destination,$_.FullName).Replace('\','/')}|Sort-Object)
        $copied|Should -Be @('Directory.Build.props','Directory.Packages.props','global.json','src/Core/src/Quietly/engine/A.cs','src/Core/src/Quietly/engine/Cmdlets/B.cs','src/Core/src/Quietly/engine/Quietly.Engine.csproj','src/Core/src/Quietly/protocol.json','src/Core/test/Quietly.Tests/engine-case-tests/adapter-build-manifest.json','src/Core/test/Quietly.Tests/engine-case-tests/Quietly.Engine.CaseTests.csproj','src/Core/test/Quietly.Tests/engine-tests/Program.cs','src/Core/test/Quietly.Tests/recall-tools/RecallDevelopment.cs')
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
            foreach($path in 'src/Core/src/Quietly/engine/A.cs','src/Core/test/Quietly.Tests/engine-case-tests/Quietly.Engine.CaseTests.csproj'){[void]$set.Add($path)}
            ,$set
        }
        $files=@(Copy-QuietEngineMutationSources -WorkspaceRoot $script:workspace -Destination $script:destination)
        @($files|ForEach-Object {$_.Path})|Should -Contain 'src/Core/src/Quietly/engine/A.cs'
        @($files|ForEach-Object {$_.Path})|Should -Not -Contain 'src/Core/src/Quietly/engine/Cmdlets/B.cs'
    }

    It 'fails with EngineCaseAdapterMissing without the adapter project<Case>' -ForEach @(@{Case='';Other=$null},@{Case=', even one named in another case';Other='quietly.engine.casetests.csproj'}) {
        [IO.File]::Delete([IO.Path]::Combine($script:workspace,'src/Core/test/Quietly.Tests/engine-case-tests/Quietly.Engine.CaseTests.csproj'))
        if($Other){$null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src/Core/test/Quietly.Tests/engine-case-tests',$Other)) 'adapter'}
        {Copy-QuietEngineMutationSources -WorkspaceRoot $script:workspace -Destination $script:destination}|Should -Throw -ExpectedMessage 'EngineCaseAdapterMissing'
        [IO.Directory]::Exists($script:destination)|Should -BeFalse
    }

    It 'replaces a stale copy in the scratch tree' {
        $stale=New-QuietTestFile ([IO.Path]::Combine($script:destination,'src/Core/src/Quietly/engine/A.cs')) 'stale'
        $null=Copy-QuietEngineMutationSources -WorkspaceRoot $script:workspace -Destination $script:destination
        [IO.File]::ReadAllText($stale)|Should -BeExactly 'content of src/Core/src/Quietly/engine/A.cs'
    }

    It 'copies a checkout without global.json' {
        [IO.File]::Delete([IO.Path]::Combine($script:workspace,'global.json'))
        @(Copy-QuietEngineMutationSources -WorkspaceRoot $script:workspace -Destination $script:destination|ForEach-Object {$_.Path})|Should -Not -Contain 'global.json'
        [IO.File]::Exists([IO.Path]::Combine($script:destination,'global.json'))|Should -BeFalse
    }

    It 'keeps only the exact $host$ token, and rewrites global.json whole, nested 101 levels deep, with a final line break' {
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'global.json')) ('{"sdk":{"paths":["$host$","$HOST$"]},"deep":'+(& $script:nested 100)+'}')
        $null=Copy-QuietEngineMutationSources -WorkspaceRoot $script:workspace -Destination $script:destination
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($script:destination,'global.json'))
        $text.EndsWith("}`n")|Should -BeTrue
        $text.EndsWith("`n`n")|Should -BeFalse
        $json=$text|ConvertFrom-Json -AsHashtable -Depth 1024
        $json['sdk']['paths']|Should -Be @('$host$',[IO.Path]::GetFullPath([IO.Path]::Combine($script:workspace,'$HOST$')))
        # The document itself is the first level.
        $value=$json['deep'];$levels=0
        while($value -is [hashtable]){$levels++;$value=$value['x']}
        $levels|Should -Be 100
        $value|Should -Be 1
    }
}

Describe 'New-QuietEngineStrykerConfig' {
    It 'targets the engine through the adapter with the VSTest runner and a 100 % threshold' {
        $config=(New-QuietEngineStrykerConfig -Concurrency 3)['stryker-config']
        $config['project']|Should -BeExactly 'Quietly.Engine.csproj'
        $config['test-projects']|Should -Be @('Quietly.Engine.CaseTests.csproj')
        $config['configuration']|Should -BeExactly 'Release'
        $config['test-runner']|Should -BeExactly 'vstest'
        $config['mutation-level']|Should -BeExactly 'Standard'
        $config['coverage-analysis']|Should -BeExactly 'perTest'
        $config['concurrency']|Should -Be 3
        # One budget for every case that the mutants of a session stall, at 40 seconds each.
        $config['additional-timeout']|Should -Be 600000
        $config['verbosity']|Should -BeExactly 'info'
        $config['reporters']|Should -Be @('progress','json','html','cleartext')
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

    It 'logs at the <Value> level' -ForEach @(@{Value='debug'},@{Value='trace'}) {
        (New-QuietEngineStrykerConfig -Verbosity $Value)['stryker-config']['verbosity']|Should -BeExactly $Value
    }

    It 'rejects the verbosity <Value>' -ForEach @(@{Value='Debug'},@{Value='warning'},@{Value=''}) {
        {New-QuietEngineStrykerConfig -Verbosity $Value}|Should -Throw -ErrorId 'ParameterArgumentValidationError,New-QuietEngineStrykerConfig'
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

    It 'keeps in the selection an ignored mutant whose reason names the mutate filter in another case' {
        $path=& $script:writeReport ([IO.Path]::Combine($TestDrive,'r6.json')) @{'X.cs'=@{mutants=@((& $script:mutant '1' 'Killed'),(& $script:mutant '2' 'Ignored' 1 'removed by Mutate filter'))}} $script:project
        $report=ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root
        $report.Total|Should -Be 2
        $report.Counts.Ignored|Should -Be 1
        $report.OutOfSelection|Should -Be 0
    }

    It 'writes a file named with backslashes with slashes' {
        $path=& $script:writeReport ([IO.Path]::Combine($TestDrive,'r7.json')) @{'Sub\A.cs'=@{mutants=@(,(& $script:mutant '1' 'Killed'))}} $script:project
        (ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root).Files|Should -Be @('src/engine/Sub/A.cs')
    }

    It 'reads a report nested 64 levels deep and refuses one level more' {
        # The report, files and the file entry are the first three levels.
        $text={param([int]$Levels)'{"files":{"A.cs":{"mutants":[],"x":'+(& $script:nested $Levels)+'}}}'}
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'deep-64.json')) (& $text 61)
        (ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root).Total|Should -Be 0
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'deep-65.json')) (& $text 62)
        {ConvertFrom-QuietStrykerReport -Path $path -SourceRoot $script:root}|Should -Throw -ExpectedMessage 'StrykerReportMalformed: *'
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
        $script:engineBuild=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','lib','engine',[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier,'Quietly.Engine.dll')) 'engine'
        $script:writeReportFile=$true
        $script:seen=$null
        Mock Copy-QuietEngineMutationSources -ModuleName EngineQualification {
            [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($Destination,'src','Core','test','Quietly.Tests','engine-case-tests'))
            @([pscustomobject]@{Path='src/Core/src/Quietly/engine/A.cs';Bytes=1;SHA256='AA'})
        }
        Mock Invoke-CiProcess -ModuleName EngineQualification {
            $script:seen=[pscustomobject]@{Arguments=$ArgumentList;WorkingDirectory=$WorkingDirectory;Timeout=$TimeoutSeconds;Module=$env:QUIETLY_ENGINE_CASES_MODULE_ROOT;Recall=$env:QUIETLY_RECALL_TEST_ROOT;Telemetry=$env:DOTNET_CLI_TELEMETRY_OPTOUT;Config=[IO.File]::ReadAllText([IO.Path]::Combine($WorkingDirectory,'stryker-config.json'))}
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
        $result.Report|Should -BeExactly ([IO.Path]::Combine($script:run,'mutation','stryker','2026-12-21','reports','mutation-report.json'))
        $result.Tail.Count|Should -Be 40
        $result.Tail[-1]|Should -BeExactly 'line 45'
        Should -Invoke Write-Host -ModuleName EngineQualification -ParameterFilter {$Object -ceq 'line 45'} -Times 1 -Exactly
    }

    It 'times the campaign from the line that starts the mutants, in whole seconds rounded up' {
        Mock Invoke-CiProcess -ModuleName EngineQualification {
            $null=& $OnOutput ([pscustomobject]@{Stream='stdout';Text='[01:36:04 INF] 8679  total mutants are skipped for the above mentioned reasons'}) $State
            [Threading.Thread]::Sleep(2100)
            $null=& $OnOutput ([pscustomobject]@{Stream='stdout';Text='[01:36:04 INF] 170   total mutants will be tested'}) $State
            [pscustomobject]@{Outcome='Success';ExitCode=0}
        }
        $result=Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory $script:run -Stryker 's'
        $result.TestedSeconds|Should -BeOfType [long]
        $result.TestedSeconds|Should -BeIn @(1,2) -Because 'the 2.1 seconds before the line do not count'
    }

    It 'reports no time when Stryker never starts the mutants' {
        $result=Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory $script:run -Stryker 's'
        $result.PSObject.Properties['TestedSeconds']|Should -Not -BeNullOrEmpty
        $result.TestedSeconds|Should -BeNullOrEmpty
    }

    It 'refuses a module without the engine of this host before any copy or process' {
        # The files at the root of lib/engine and of another host are no engine of this one.
        [IO.File]::Delete($script:engineBuild)
        foreach($other in 'Quietly.Engine.dll','other-rid/Quietly.Engine.dll'){$null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src/Core/src/Quietly/lib/engine',$other)) 'engine'}
        {Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory $script:run -Stryker 's'}|Should -Throw -ExpectedMessage 'EngineNotBuilt: run scripts/Build-Workspace.ps1'
        Should -Invoke Copy-QuietEngineMutationSources -ModuleName EngineQualification -Times 0 -Exactly
        Should -Invoke Invoke-CiProcess -ModuleName EngineQualification -Times 0 -Exactly
        [IO.Directory]::Exists($script:run)|Should -BeFalse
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

    It 'reads the newest mutation report, whatever other file Stryker wrote later' {
        Mock Invoke-CiProcess -ModuleName EngineQualification {
            $output=$ArgumentList[[array]::IndexOf($ArgumentList,'--output')+1]
            $older=New-QuietTestFile ([IO.Path]::Combine($output,'b-older','reports','mutation-report.json')) '{"files":{"src/Core/src/Quietly/engine/A.cs":{"mutants":[{"id":"1","status":"Survived"}]}}}'
            $newer=New-QuietTestFile ([IO.Path]::Combine($output,'a-newer','reports','mutation-report.json')) '{"files":{"src/Core/src/Quietly/engine/A.cs":{"mutants":[{"id":"1","status":"Killed"}]}}}'
            $html=New-QuietTestFile ([IO.Path]::Combine($output,'a-newer','reports','mutation-report.html')) '<html></html>'
            [IO.File]::SetLastWriteTimeUtc($older,[datetime]::new(2026,12,21,1,0,0,[DateTimeKind]::Utc))
            [IO.File]::SetLastWriteTimeUtc($newer,[datetime]::new(2026,12,21,2,0,0,[DateTimeKind]::Utc))
            [IO.File]::SetLastWriteTimeUtc($html,[datetime]::new(2026,12,21,3,0,0,[DateTimeKind]::Utc))
            [pscustomobject]@{Outcome='Success';ExitCode=0}
        }
        $result=Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory $script:run -Stryker 's'
        $result.Report|Should -BeExactly ([IO.Path]::Combine($script:run,'mutation','stryker','a-newer','reports','mutation-report.json'))
        $result.Mutation.Counts.Killed|Should -Be 1
        $result.Mutation.Counts.Survived|Should -Be 0
    }

    It 'fails when Stryker ends with an outcome in another case' {
        Mock Invoke-CiProcess -ModuleName EngineQualification {
            $output=$ArgumentList[[array]::IndexOf($ArgumentList,'--output')+1]
            $null=New-QuietTestFile ([IO.Path]::Combine($output,'reports','mutation-report.json')) '{"files":{}}'
            [pscustomobject]@{Outcome='success';ExitCode=0}
        }
        (Invoke-QuietEngineMutation -WorkspaceRoot $script:workspace -RunDirectory $script:run -Stryker 's').Outcome|Should -BeExactly 'Failed'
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
        & $script:source 'notes.md' 500;& $script:source 'bin/Release/E.cs' 500;& $script:source 'Upper.CS' 500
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

    It 'lists the C# sources of the engine with their size, whatever folder they are in' {
        & $script:source 'A.cs' 5;& $script:source 'Sub/C.cs' 7;& $script:source 'notes.md' 9;& $script:source 'Upper.CS' 9
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src','Core','src','Quietly','Other.cs')) 'x'
        $sources=@(Get-QuietEngineMutationSources -WorkspaceRoot $script:workspace|Sort-Object Path -CaseSensitive)
        @($sources|ForEach-Object {$_.Path})|Should -BeExactly @('src/Core/src/Quietly/engine/A.cs','src/Core/src/Quietly/engine/Sub/C.cs')
        @($sources|ForEach-Object {$_.Bytes})|Should -Be @(5,7)
    }

    It 'balances the measured seconds of the table instead of the bytes' {
        & $script:source 'A.cs' 50;& $script:source 'B.cs' 40;& $script:source 'C.cs' 30;& $script:source 'D.cs' 30
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'build','engine-mutation-times.json')) '{"SchemaVersion":1,"Files":{"src/Core/src/Quietly/engine/A.cs":10,"src/Core/src/Quietly/engine/B.cs":5,"src/Core/src/Quietly/engine/C.cs":100,"src/Core/src/Quietly/engine/D.cs":20}}'
        $batches=@(Get-QuietEngineMutationBatches -WorkspaceRoot $script:workspace -Count 2)
        $batches[0].Mutate|Should -Be @('**/engine/C.cs')
        $batches[0].Weight|Should -Be 100
        $batches[0].Bytes|Should -Be 30
        $batches[1].Mutate|Should -Be @('**/engine/A.cs','**/engine/B.cs','**/engine/D.cs')
        $batches[1].Weight|Should -Be 35
        $batches[1].Bytes|Should -Be 120
    }

    It 'breaks a tie by the fewest files, then the lowest index, and leaves no batch empty' {
        & $script:source 'A.cs' 0;& $script:source 'B.cs' 0;& $script:source 'C.cs' 0;& $script:source 'D.cs' 10
        $batches=@(Get-QuietEngineMutationBatches -WorkspaceRoot $script:workspace -Count 3)
        @($batches|ForEach-Object {($_.Files|ForEach-Object {[IO.Path]::GetFileName($_)}) -join '+'})|Should -Be @('D.cs','A.cs+C.cs','B.cs')
    }

    It 'orders sources of one size by path, whatever the order of the listing' {
        Mock Get-QuietSourceFiles -ModuleName EngineQualification {
            foreach($name in 'D.cs','C.cs','B.cs','A.cs'){[pscustomobject]@{Path='src/Core/src/Quietly/engine/'+$name;Bytes=5;SHA256='x'}}
        }
        $batches=@(Get-QuietEngineMutationBatches -WorkspaceRoot $script:workspace -Count 4)
        @($batches|ForEach-Object {[IO.Path]::GetFileName($_.Files[0])})|Should -Be @('A.cs','B.cs','C.cs','D.cs')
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

Describe 'Get-QuietEngineQualificationShortfall' {
    BeforeAll {
        $script:outcome={param($Lines,$Branches,$Killed)[pscustomobject]@{LinePercent=$Lines;BranchPercent=$Branches;MutationScore=$null;KilledPercent=$Killed}}
    }

    It 'lists every figure under the target in order, with an invariant decimal point' {
        $culture=[Globalization.CultureInfo]::CurrentCulture
        try{
            [Globalization.CultureInfo]::CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            $short=@(Get-QuietEngineQualificationShortfall -Outcome (& $script:outcome 75.64 61.82 83.33) -Target 100)
        }finally{[Globalization.CultureInfo]::CurrentCulture=$culture}
        $short|Should -BeExactly @('lines 75.64 %','branches 61.82 %','killed mutants 83.33 %')
    }

    It 'counts a figure at the target as met and one just under it as short' {
        @(Get-QuietEngineQualificationShortfall -Outcome (& $script:outcome 100 100 100) -Target 100)|Should -BeNullOrEmpty
        @(Get-QuietEngineQualificationShortfall -Outcome (& $script:outcome 99.99 99.98 99.99) -Target 99.99)|Should -BeExactly @('branches 99.98 %')
        @(Get-QuietEngineQualificationShortfall -Outcome (& $script:outcome 0 0 0) -Target 0)|Should -BeNullOrEmpty
    }

    It 'skips a figure the run did not measure' {
        @(Get-QuietEngineQualificationShortfall -Outcome (& $script:outcome $null $null $null) -Target 100)|Should -BeNullOrEmpty
        @(Get-QuietEngineQualificationShortfall -Outcome (& $script:outcome $null $null 80) -Target 100)|Should -BeExactly @('killed mutants 80 %') -Because 'a merge measures mutants only'
        @(Get-QuietEngineQualificationShortfall -Outcome (& $script:outcome 50 $null $null) -Target 100)|Should -BeExactly @('lines 50 %')
    }

    It 'refuses a target of <Target> %' -ForEach @(@{Target=-1},@{Target=101}) {
        {Get-QuietEngineQualificationShortfall -Outcome (& $script:outcome 1 1 1) -Target $Target}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Get-QuietEngineQualificationShortfall'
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

    It 'names each runner mode that failed, failed a case, reported no summary or ended in another case, and an outcome in another case' {
        $coverage=& $script:coverage 10 4 'success'
        $coverage.Modes=@(
            [pscustomobject]@{Name='a';Outcome='Failed';Passed=1;Failed=0;Summary=$true}
            [pscustomobject]@{Name='b';Outcome='Success';Passed=1;Failed=1;Summary=$true}
            [pscustomobject]@{Name='c';Outcome='Success';Passed=0;Failed=0;Summary=$false}
            [pscustomobject]@{Name='d';Outcome='Success';Passed=1;Failed=0;Summary=$true}
            [pscustomobject]@{Name='e';Outcome='success';Passed=1;Failed=0;Summary=$true}
        )
        $blockers=Get-QuietEngineQualificationBlockers -Result ([pscustomobject]@{Coverage=$coverage;Mutation=[pscustomobject]@{Outcome='success';ProcessOutcome='Success';Partial=$false;Mutation=$null}})
        $blockers|Should -Be @('A runner mode failed under coverage: a, b, c, e.','Stryker.NET did not complete: Success.','The PowerShell Core suite and native PTY paths are outside this scope.')
    }

    It 'writes a coverage and a bounded mutation measurement exactly' {
        $value=[pscustomobject]@{
            Revision='abc';Dirty=$true;Host='linux-x64';StartedUtc='2026-12-21T00:00:00Z'
            Tools=[pscustomobject]@{Coverlet='coverlet.console 10.1.1';Stryker='dotnet-stryker 5.2.0'}
            Coverage=[pscustomobject]@{Outcome='Success';Modes=@([pscustomobject]@{Name='default';Outcome='Success';Passed=3;Failed=0;Summary=$true})
                Coverage=[pscustomobject]@{LinesCovered=2;LinesValid=3;LinePercent=66.6666;BranchesCovered=1;BranchesValid=2;BranchPercent=$null
                    Files=@([pscustomobject]@{File='src/A.cs';Lines=2;LinesMissed=1;Branches=0;BranchesMissed=0},[pscustomobject]@{File='src/B.cs';Lines=1;LinesMissed=0;Branches=2;BranchesMissed=1},[pscustomobject]@{File='src/C.cs';Lines=1;LinesMissed=0;Branches=0;BranchesMissed=0})}}
            Mutation=[pscustomobject]@{Outcome='Success';ProcessOutcome='Success';Partial=$true;Mutate=@('**/A.cs','**/B.cs')
                Mutation=[pscustomobject]@{Counts=[pscustomobject][ordered]@{Killed=1;Survived=1};Total=2;OutOfSelection=3;Files=@('src/A.cs','src/B.cs');StrykerScore=50;KilledPercent=$null
                    Undetected=@([pscustomobject]@{File='src/A.cs';Line=4;Column=1;Status='Survived';Mutator='String mutation';Replacement="a|b``c`r`nd";Id='1'})}}
            Blockers=@('First blocker.','Second blocker.')
        }
        $expected=@(
            '# Engine coverage and mutation'
            ''
            'Revision `abc` with uncommitted changes, linux-x64, 2026-12-21T00:00:00Z.'
            ''
            'Scope: `Quietly.Engine` as the C# engine case runner exercises it, in its four modes. Not measured here: the PowerShell Core suite, the isolated engine process it starts, native PTY. Excluded: compiler-generated sources under `obj/`.'
            ''
            '## Coverage (coverlet.console 10.1.1)'
            ''
            '| Measure | Covered | Valid | Percent |'
            '| --- | ---: | ---: | ---: |'
            '| Lines | 2 | 3 | 66.67 % |'
            '| Branches | 1 | 2 | n/a % |'
            ''
            '| Mode | Outcome | Passed | Failed |'
            '| --- | --- | ---: | ---: |'
            '| default | Success | 3 | 0 |'
            ''
            'Files below 100 %: 2 of 3.'
            ''
            '| File | Lines missed | Branches missed |'
            '| --- | ---: | ---: |'
            '| `src/A.cs` | 1 of 2 | 0 of 0 |'
            '| `src/B.cs` | 0 of 1 | 1 of 2 |'
            ''
            '## Mutation (dotnet-stryker 5.2.0, VSTest runner)'
            ''
            'Selection: `**/A.cs`, `**/B.cs` (partial). Process: Success.'
            ''
            'Files in the selection: 2. Mutants outside it, not counted: 3.'
            ''
            '| Status | Mutants |'
            '| --- | ---: |'
            '| Killed | 1 |'
            '| Survived | 1 |'
            '| Total | 2 |'
            ''
            'Stryker score (timeouts as detected): 50 %. Killed over valid mutants (timeouts and runtime errors not killed): n/a %.'
            ''
            '| File | Line | Status | Mutator | Replacement |'
            '| --- | ---: | --- | --- | --- |'
            '| `src/A.cs` | 4 | Survived | String mutation | `a\|b''c d` |'
            ''
            '## Qualification'
            ''
            '- First blocker.'
            '- Second blocker.'
            '- A local measurement is a checkpoint, never qualification evidence.'
        ) -join "`n"
        Format-QuietEngineQualificationMarkdown -Result $value|Should -BeExactly ($expected+"`n")
    }

    It 'writes a merged mutation measurement without coverage exactly' {
        $value=[pscustomobject]@{
            Revision='def';Dirty=$false;Host='win-x64, linux-x64';StartedUtc='2026-12-21T01:00:00Z'
            Tools=[pscustomobject]@{Coverlet=$null;Stryker='dotnet-stryker 5.2.0'};Batch=$null;Coverage=$null
            Mutation=[pscustomobject]@{Outcome='Failed';ProcessOutcome='Failed in batch 2';Partial=$true;Mutate=@()
                Batches=@([pscustomobject]@{Index=1;Outcome='Success';Sources=2;Total=8;Host='win-x64'},[pscustomobject]@{Index=2;Outcome='Failed';Sources=1;Total=$null;Host='linux-x64'})
                Mutation=[pscustomobject]@{Counts=[pscustomobject][ordered]@{Killed=8};Total=8;OutOfSelection=0;Files=@('src/A.cs');StrykerScore=100;KilledPercent=100;Undetected=@()}}
            Blockers=@()
        }
        $expected=@(
            '# Engine coverage and mutation'
            ''
            'Revision `def`, win-x64, linux-x64, 2026-12-21T01:00:00Z.'
            ''
            'Scope: `Quietly.Engine` as the C# engine case runner exercises it, in its four modes. Not measured here: the PowerShell Core suite, the isolated engine process it starts, native PTY. Excluded: compiler-generated sources under `obj/`.'
            ''
            '## Coverage'
            ''
            'Not run.'
            ''
            '## Mutation (dotnet-stryker 5.2.0, VSTest runner)'
            ''
            'Selection: every engine source, merged from 2 batches (partial: a batch failed). Process: Failed in batch 2.'
            ''
            '| Batch | Outcome | Sources | Mutants | Host |'
            '| ---: | --- | ---: | ---: | --- |'
            '| 1 | Success | 2 | 8 | win-x64 |'
            '| 2 | Failed | 1 | n/a | linux-x64 |'
            ''
            'Files in the selection: 1. Mutants outside it, not counted: 0.'
            ''
            '| Status | Mutants |'
            '| --- | ---: |'
            '| Killed | 8 |'
            '| Total | 8 |'
            ''
            'Stryker score (timeouts as detected): 100 %. Killed over valid mutants (timeouts and runtime errors not killed): 100 %.'
            ''
            '## Qualification'
            ''
            '- Nothing blocks within the measured scope.'
            '- A local measurement is a checkpoint, never qualification evidence.'
        ) -join "`n"
        Format-QuietEngineQualificationMarkdown -Result $value|Should -BeExactly ($expected+"`n")
    }

    It 'lists every file and mutant when they number exactly the limit' {
        $coverage=& $script:coverage 7 1
        $coverage.Coverage.Files=@(1..2|ForEach-Object {[pscustomobject]@{File="src/F$_.cs";Lines=2;LinesMissed=1;Branches=0;BranchesMissed=0}})
        $text=Format-QuietEngineQualificationMarkdown -Result (& $script:result $coverage (& $script:mutation -Survived 2)) -Limit 2
        $text|Should -Match 'src/F2\.cs'
        $text|Should -Not -Match 'more in engine-qualification\.json'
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
        # Only the two exact Git questions are answered.
        Mock Read-QuietRepositoryValue -ModuleName EngineQualification {switch -CaseSensitive ($Arguments -join ' '){'rev-parse --verify HEAD'{'abc123'} 'status --porcelain=v1'{' M file'} default{throw ('unexpected git '+($Arguments -join ' '))}}}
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
        # ConvertFrom-Json reads a date as a date: the round-trip format is checked in the text.
        [IO.File]::ReadAllText($summary.Json)|Should -Match '"StartedUtc":\s*"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}Z"'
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

    It 'passes the Stryker verbosity <Value> to the mutation campaign' -ForEach @(@{Value='info'},@{Value='debug'},@{Value='trace'}) {
        $run=[IO.Path]::Combine($TestDrive,'out-'+[guid]::NewGuid().ToString('N'))
        $null=Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -Measure Mutation -RunDirectory $run -StrykerVerbosity $Value
        Should -Invoke Invoke-QuietEngineMutation -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {$Verbosity -ceq $Value}
    }

    It 'rejects the Stryker verbosity <Value>' -ForEach @(@{Value='Debug'},@{Value='warning'},@{Value=''}) {
        {Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -Measure Mutation -StrykerVerbosity $Value}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietEngineQualification'
        Should -Invoke Invoke-QuietEngineMutation -ModuleName EngineQualification -Times 0 -Exactly
    }

    It 'measures mutation alone without coverlet' {
        $run=[IO.Path]::Combine($TestDrive,'out-'+[guid]::NewGuid().ToString('N'))
        $summary=Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -Measure Mutation -RunDirectory $run
        $script:tools.Names|Should -Be @('dotnet-stryker')
        Should -Invoke Invoke-QuietEngineCoverage -ModuleName EngineQualification -Times 0 -Exactly
        Should -Invoke Invoke-QuietEngineMutation -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {$Concurrency -eq 2 -and $TimeoutSeconds -eq 7200}
        $summary.LinePercent|Should -BeNullOrEmpty
        $summary.Partial|Should -BeFalse
        ([IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json).Tools.Coverlet|Should -BeNullOrEmpty
    }

    It 'reports a coverage or mutation that ended <Outcome> as failed' -ForEach @(@{Which='coverage';Outcome='Failed'},@{Which='mutation';Outcome='Failed'},@{Which='coverage';Outcome='success'},@{Which='mutation';Outcome='success'}) {
        $script:outcome=$Outcome
        if($Which -ceq 'coverage'){Mock Invoke-QuietEngineCoverage -ModuleName EngineQualification {[pscustomobject]@{Outcome=$script:outcome;Modes=@();Coverage=[pscustomobject]@{LinesCovered=0;LinesValid=0;LinePercent=$null;BranchesCovered=0;BranchesValid=0;BranchPercent=$null;Files=@()}}}}
        else{Mock Invoke-QuietEngineMutation -ModuleName EngineQualification {[pscustomobject]@{Outcome=$script:outcome;ProcessOutcome='TimedOut';Partial=$false;Mutate=@();Mutation=$null}}}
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
        $json.MutationInputs|Should -BeExactly (Get-QuietEngineMutationInputs -WorkspaceRoot $script:workspace -BatchCount 2 -Concurrency 2)
        [IO.File]::ReadAllText($summary.Markdown)|Should -Match '(?m)^Selection: batch 2 of 2, 2 engine sources \(partial\)\. Process: Success\.$'
    }

    It 'passes no selection and records no batch without one' {
        $summary=Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -Measure Mutation -Mutate '**/A.cs' -RunDirectory ([IO.Path]::Combine($TestDrive,'out-'+[guid]::NewGuid().ToString('N')))
        Should -Invoke Invoke-QuietEngineMutation -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {!$PSBoundParameters.ContainsKey('Selected')}
        $json=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
        $json.Batch|Should -BeNullOrEmpty
        $json.MutationInputs|Should -BeNullOrEmpty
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

    It 'binds <Parameter> <Value>, at its bound' -ForEach @(
        @{Parameter='Batch';Value=1},@{Parameter='Batch';Value=64},@{Parameter='BatchCount';Value=1},@{Parameter='BatchCount';Value=64}
        @{Parameter='Concurrency';Value=1},@{Parameter='Concurrency';Value=64},@{Parameter='TimeoutSeconds';Value=60},@{Parameter='TimeoutSeconds';Value=7200}
    ) {
        # A bound value passes binding and reaches the first coded refusal: globs without mutation.
        $arguments=@{$Parameter=$Value;Mutate=@('**/A.cs')}
        {Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -RunDirectory ([IO.Path]::Combine($TestDrive,'never')) @arguments}|Should -Throw -ExpectedMessage 'EngineMutateRequiresMutation'
    }

    It 'refuses <Case> when binding' -ForEach @(
        @{Case='batch 0';Arguments=@{Batch=0}},@{Case='batch 65';Arguments=@{Batch=65}},@{Case='batch count 0';Arguments=@{BatchCount=0}},@{Case='batch count 65';Arguments=@{BatchCount=65}}
        @{Case='concurrency 0';Arguments=@{Concurrency=0}},@{Case='concurrency 65';Arguments=@{Concurrency=65}},@{Case='a timeout of 59 s';Arguments=@{TimeoutSeconds=59}},@{Case='a timeout of 7201 s';Arguments=@{TimeoutSeconds=7201}}
        @{Case='no measure';Arguments=@{Measure=[string[]]@()}},@{Case='three measures';Arguments=@{Measure=@('Coverage','Mutation','Coverage')}}
        @{Case='a measure in another case';Arguments=@{Measure=@('coverage')}}
    ) {
        {Invoke-QuietEngineQualification -WorkspaceRoot $script:workspace -RunDirectory ([IO.Path]::Combine($TestDrive,'never')) @Arguments}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-QuietEngineQualification'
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

Describe 'Get-QuietEngineMutationInputs' {
    BeforeAll {
        $script:covered=@(
            'src/Core/src/Quietly/Quietly.psm1','src/Core/src/Quietly/engine/Sub/A.cs','src/Core/src/Quietly/resources/dependencies.lock.json'
            'src/Core/test/Quietly.Tests/engine-tests/Program.cs','src/Core/test/Quietly.Tests/engine-case-tests/Quietly.Engine.CaseTests.csproj','src/Core/test/Quietly.Tests/recall-tools/Recall.cs'
            'global.json','Directory.Build.props','Directory.Build.targets','Directory.Packages.props','NuGet.config','nuget.config','build/powershell-hosts.lock.json'
            'scripts/Build-Workspace.ps1','scripts/lib/Ci.Process.psm1','scripts/lib/EngineQualification.psm1','scripts/lib/SourceIdentity.psm1','scripts/lib/WorkspaceProjects.psm1','scripts/lib/WorkspacePublication.psm1'
        )
        $script:inputs={param([int]$BatchCount=24,[int]$Concurrency=4)Get-QuietEngineMutationInputs -WorkspaceRoot $script:workspace -BatchCount $BatchCount -Concurrency $Concurrency}
    }
    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'inputs-'+[guid]::NewGuid().ToString('N'))
        foreach($path in $script:covered){$null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,$path)) ('content of '+$path)}
        Mock Get-QuietListedSourcePaths -ModuleName EngineQualification {$null}
    }

    It 'hashes every covered file, the Stryker package and the settings of the campaign' {
        # Independent oracle: one "<name> <value>" line per entry, in ordinal order. Where a file system ignores case, one
        # file answers to both spellings of the NuGet configuration, and is read under each.
        $lines=@(foreach($path in $script:covered){$path+' '+(Get-FileHash -LiteralPath ([IO.Path]::Combine($script:workspace,$path)) -Algorithm SHA256).Hash})
        $package=@(& (Get-Module EngineQualification) {Get-RunEngineQualificationPackages -Tool 'stryker'})[0]
        $lines+=@(('package:dotnet-stryker '+$package.SHA256),('setting:host '+[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier),'setting:batches 24','setting:concurrency 4')
        $sorted=[string[]]$lines;[Array]::Sort($sorted,[StringComparer]::Ordinal)
        $expected=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($sorted -join "`n"))))
        (& $script:inputs)|Should -BeExactly $expected
    }

    It 'changes with the content of <_>' -ForEach @(
        'src/Core/src/Quietly/Quietly.psm1','src/Core/src/Quietly/engine/Sub/A.cs','src/Core/test/Quietly.Tests/engine-tests/Program.cs','src/Core/test/Quietly.Tests/recall-tools/Recall.cs','global.json','scripts/lib/EngineQualification.psm1'
    ) {
        $before=& $script:inputs
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,$_)) 'other content'
        (& $script:inputs)|Should -Not -BeExactly $before
    }

    It 'changes with a new source, the number of batches and the workers' {
        $before=& $script:inputs
        (& $script:inputs 23 4)|Should -Not -BeExactly $before
        (& $script:inputs 24 3)|Should -Not -BeExactly $before
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,'src/Core/src/Quietly/engine/B.cs')) 'new'
        (& $script:inputs)|Should -Not -BeExactly $before
    }

    It 'keeps its value when a file the campaign does not read changes, or one Git does not list' {
        Mock Get-QuietListedSourcePaths -ModuleName EngineQualification {
            $set=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal);foreach($path in $script:covered){[void]$set.Add($path)};,$set
        }
        $before=& $script:inputs
        foreach($path in 'README.md','src/Core/test/Quietly.Tests/audit/Invoke-AuditWorker.ps1','src/Git/src/Quietly.Git/Quietly.Git.psm1','src/Core/src/Quietly/engine/Untracked.cs'){$null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,$path)) 'other'}
        (& $script:inputs)|Should -BeExactly $before
    }

    It 'keeps its value when the Markdown file <_> is added, then edited' -ForEach @(
        'src/Core/src/Quietly/README.md','src/Core/src/Quietly/third_party/console/LICENSE.MD','src/Core/test/Quietly.Tests/engine-tests/Notes.Md'
    ) {
        $before=& $script:inputs
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,$_)) 'first text'
        (& $script:inputs)|Should -BeExactly $before
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,$_)) 'second text'
        (& $script:inputs)|Should -BeExactly $before
    }

    It 'changes with <_>, whose name holds .md without ending with it' -ForEach @(
        'src/Core/src/Quietly/engine/Sub/A.md.cs','src/Core/src/Quietly/resources/notes.mdx','src/Core/src/Quietly/resources/readme-md'
    ) {
        $before=& $script:inputs
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,$_)) 'first text'
        $added=& $script:inputs
        $added|Should -Not -BeExactly $before
        $null=New-QuietTestFile ([IO.Path]::Combine($script:workspace,$_)) 'second text'
        (& $script:inputs)|Should -Not -BeExactly $added
    }

    It 'accepts a checkout without the optional files' {
        [IO.File]::Delete([IO.Path]::Combine($script:workspace,'Directory.Build.targets'))
        (& $script:inputs)|Should -Match '\A[0-9A-F]{64}\z'
    }
}

Describe 'Reuse of a mutation batch' {
    BeforeAll {
        $script:fileB='src/Core/src/Quietly/engine/B.cs'
        $script:fileC='src/Core/src/Quietly/engine/Sub/C.cs'
        # The report of a batch that killed every mutant; Change edits the ordered tree.
        $script:previous={param([scriptblock]$Change)
            $report=[ordered]@{
                SchemaVersion=1;Revision='old111';Dirty=$false;Host='win-x64';StartedUtc=[DateTime]::UtcNow.AddDays(-1).ToString('o')
                Tools=[ordered]@{Coverlet=$null;Stryker='dotnet-stryker 5.2.0'}
                Batch=[ordered]@{Index=2;Count=2;Files=@($script:fileB,$script:fileC)};MutationInputs='KEY';Coverage=$null
                Mutation=[ordered]@{Outcome='Success';ProcessOutcome='Success';Partial=$true;Concurrency=4;Mutation=[ordered]@{
                    Counts=[ordered]@{Killed=5;Survived=0;NoCoverage=0;Timeout=0;CompileError=2;RuntimeError=0;Ignored=1;Pending=0};Total=8;OutOfSelection=7;Files=@($script:fileB,$script:fileC);StrykerScore=100;KilledPercent=100;Undetected=@()}}
            }
            if($Change){$null=& $Change $report}
            ConvertTo-Json -InputObject $report -Depth 12
        }
        $script:refusal={param([string]$Text,[string[]]$Files=@($script:fileB,$script:fileC),[DateTimeOffset]$Now=[DateTimeOffset]::UtcNow)
            Get-QuietEngineMutationReuseRefusal -Document ($Text|ConvertFrom-Json -DateKind String) -Files $Files -Inputs 'KEY' -Now $Now
        }
    }

    Context 'refusal' {
        It 'accepts a complete batch of the same inputs and sources that killed every mutant' {
            & $script:refusal (& $script:previous)|Should -BeNullOrEmpty
        }

        It 'refuses <Case>' -ForEach @(
            @{Case='another schema';Change={param($r)$r.SchemaVersion=2};Reason='its report is malformed'}
            @{Case='a report without inputs';Change={param($r)$r.Remove('MutationInputs')};Reason='an input of the campaign changed'}
            @{Case='other inputs';Change={param($r)$r.MutationInputs='OTHER'};Reason='an input of the campaign changed'}
            @{Case='the inputs in another case';Change={param($r)$r.MutationInputs='key'};Reason='an input of the campaign changed'}
            @{Case='no batch';Change={param($r)$r.Batch=$null};Reason='it holds other sources'}
            @{Case='fewer sources';Change={param($r)$r.Batch.Files=@($script:fileB)};Reason='it holds other sources'}
            @{Case='sources in another case';Change={param($r)$r.Batch.Files=@($script:fileB.ToLowerInvariant(),$script:fileC)};Reason='it holds other sources'}
            @{Case='two sources written as one';Change={param($r)$r.Batch.Files=@($script:fileB+$script:fileC)};Reason='it holds other sources'}
            @{Case='no mutation';Change={param($r)$r.Mutation=$null};Reason='its campaign did not complete'}
            @{Case='a failed campaign';Change={param($r)$r.Mutation.Outcome='Failed'};Reason='its campaign did not complete'}
            @{Case='an outcome in another case';Change={param($r)$r.Mutation.Outcome='success'};Reason='its campaign did not complete'}
            @{Case='no tally';Change={param($r)$r.Mutation.Mutation=$null};Reason='its report is malformed'}
            @{Case='a count written as text';Change={param($r)$r.Mutation.Mutation.Counts.Killed='5'};Reason='its report is malformed'}
            @{Case='no kill';Change={param($r)$r.Mutation.Mutation.Counts.Killed=0};Reason='it did not kill every mutant'}
            @{Case='no date';Change={param($r)$r.Remove('StartedUtc')};Reason='its report is malformed'}
            @{Case='a date that is none';Change={param($r)$r.StartedUtc='yesterday'};Reason='its report is malformed'}
        ) {
            & $script:refusal (& $script:previous $Change)|Should -BeExactly $Reason
        }

        It 'refuses a report without its <_> count' -ForEach @('Killed','Survived','NoCoverage','Timeout','CompileError','RuntimeError','Ignored','Pending') {
            $status=$_
            & $script:refusal (& $script:previous {param($r)$r.Mutation.Mutation.Counts.Remove($status)})|Should -BeExactly 'its report is malformed'
        }

        It 'refuses a batch with one <_> mutant' -ForEach @('Survived','NoCoverage','Timeout','RuntimeError','Pending') {
            $status=$_
            & $script:refusal (& $script:previous {param($r)$r.Mutation.Mutation.Counts[$status]=1})|Should -BeExactly 'it did not kill every mutant'
        }

        It 'refuses a report that could not be read' {
            Get-QuietEngineMutationReuseRefusal -Document $null -Files @($script:fileB) -Inputs 'KEY' -Now ([DateTimeOffset]::UtcNow)|Should -BeExactly 'its report is malformed'
        }

        It 'counts 30 days from the run of the mutants, not from a later reuse' {
            $measured=[DateTimeOffset]::Parse('2026-11-01T10:00:00.0000000Z',[cultureinfo]::InvariantCulture)
            $own=& $script:previous {param($r)$r.StartedUtc='2026-11-01T10:00:00.0000000Z'}
            & $script:refusal $own -Now $measured.AddDays(30)|Should -BeNullOrEmpty
            & $script:refusal $own -Now $measured.AddDays(30).AddSeconds(1)|Should -BeExactly 'its mutants ran more than 30 days ago'
            $reused=& $script:previous {param($r)$r.StartedUtc='2026-11-30T10:00:00.0000000Z';$r['Reused']=[ordered]@{Revision='first0';StartedUtc='2026-11-01T10:00:00.0000000Z'}}
            & $script:refusal $reused -Now $measured.AddDays(30)|Should -BeNullOrEmpty
            & $script:refusal $reused -Now $measured.AddDays(31)|Should -BeExactly 'its mutants ran more than 30 days ago'
        }
    }

    Context 'restoration' {
        BeforeEach {
            $script:workspace=[IO.Path]::Combine($TestDrive,'reuse-'+[guid]::NewGuid().ToString('N'))
            [void][IO.Directory]::CreateDirectory($script:workspace)
            $script:seed=[IO.Path]::Combine($TestDrive,'seed-'+[guid]::NewGuid().ToString('N'))
            $script:out=[IO.Path]::Combine($TestDrive,'reused-'+[guid]::NewGuid().ToString('N'))
            Mock Read-QuietRepositoryValue -ModuleName EngineQualification {switch -CaseSensitive ($Arguments -join ' '){'rev-parse --verify HEAD'{'new222'} 'status --porcelain=v1'{''} default{throw ('unexpected git '+($Arguments -join ' '))}}}
            Mock Get-QuietEngineMutationInputs -ModuleName EngineQualification {if($BatchCount -eq 2 -and $Concurrency -eq 4){'KEY'}else{'OTHER'}}
            Mock Get-QuietEngineMutationBatches -ModuleName EngineQualification {
                [pscustomobject]@{Index=1;Count=$Count;Bytes=9;Files=[string[]]@('src/Core/src/Quietly/engine/A.cs');Mutate=[string[]]@('**/engine/A.cs')}
                [pscustomobject]@{Index=2;Count=$Count;Bytes=8;Files=[string[]]@($script:fileB,$script:fileC);Mutate=[string[]]@('**/engine/B.cs','**/engine/Sub/C.cs')}
            }
            # Returns the summary, if any, and the lines written to the host.
            $script:restore={param([int]$Batch=2,[int]$BatchCount=2)
                $records=@(Restore-QuietEngineMutationBatch -WorkspaceRoot $script:workspace -Path $script:seed -Batch $Batch -BatchCount $BatchCount -Concurrency 4 -RunDirectory $script:out 6>&1)
                [pscustomobject]@{Summary=@($records|Where-Object {$_ -isnot [Management.Automation.InformationRecord]});Text=@($records|Where-Object {$_ -is [Management.Automation.InformationRecord]}|ForEach-Object {[string]$_}) -join "`n"}
            }
        }

        It 'writes the report of this revision, names the revision whose mutants ran and keeps the Stryker reports' {
            $text=& $script:previous {param($r)$r.StartedUtc='2099-01-02T03:04:05.0000000Z'}
            $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'engine-qualification.json')) $text
            $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'mutation','stryker','reports','mutation-report.html')) 'html'
            $result=& $script:restore
            $result.Text|Should -BeExactly 'Mutation batch 2 is reused from revision old111, whose mutants ran on 2099-01-02T03:04:05.0000000Z'
            $result.Summary.Count|Should -Be 1
            $result.Summary[0].KilledPercent|Should -Be 100
            $result.Summary[0].Failed|Should -BeFalse
            $result.Summary[0].Partial|Should -BeTrue
            [IO.File]::ReadAllText([IO.Path]::Combine($script:out,'mutation','stryker','reports','mutation-report.html'))|Should -BeExactly 'html'
            $json=[IO.File]::ReadAllText($result.Summary[0].Json)|ConvertFrom-Json -DateKind String
            $json.SchemaVersion|Should -Be 1
            $json.Revision|Should -BeExactly 'new222'
            $json.Dirty|Should -BeFalse
            $json.Host|Should -BeExactly ([Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier)
            $json.StartedUtc|Should -Match '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}Z\z'
            $json.StartedUtc|Should -Not -BeLike '2099*'
            $json.Tools.Coverlet|Should -BeNullOrEmpty
            $json.Tools.Stryker|Should -BeExactly 'dotnet-stryker 5.2.0'
            $json.Batch.Index|Should -Be 2
            $json.Batch.Count|Should -Be 2
            $json.Batch.Files|Should -Be @($script:fileB,$script:fileC)
            $json.MutationInputs|Should -BeExactly 'KEY'
            $json.Reused.Revision|Should -BeExactly 'old111'
            $json.Reused.StartedUtc|Should -BeExactly '2099-01-02T03:04:05.0000000Z'
            $json.Coverage|Should -BeNullOrEmpty
            $json.Mutation.Mutation.Total|Should -Be 8
            $json.RunDirectory|Should -BeExactly $script:out
            $json.Blockers|Should -Contain 'Mutation selection is partial.'
            [IO.File]::ReadAllText($result.Summary[0].Markdown)|Should -Match '(?m)^No mutant ran in this run: every input of the campaign is unchanged since revision `old111`, whose mutants ran on 2099-01-02T03:04:05\.0000000Z\.$'
        }

        It 'reuses a reused report again, naming the first revision, without Stryker reports to keep' {
            $text=& $script:previous {param($r)$r['Reused']=[ordered]@{Revision='first0';StartedUtc=$r.StartedUtc}}
            $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'engine-qualification.json')) $text
            $result=& $script:restore
            $result.Text|Should -Match 'is reused from revision first0,'
            ([IO.File]::ReadAllText($result.Summary[0].Json)|ConvertFrom-Json).Reused.Revision|Should -BeExactly 'first0'
            [IO.Directory]::Exists([IO.Path]::Combine($script:out,'mutation'))|Should -BeFalse
        }

        It 'marks a checkout with changes as dirty' {
            Mock Read-QuietRepositoryValue -ModuleName EngineQualification {if($Arguments[0] -ceq 'status'){' M file'}else{'new222'}}
            $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'engine-qualification.json')) (& $script:previous)
            ([IO.File]::ReadAllText((& $script:restore).Summary[0].Json)|ConvertFrom-Json).Dirty|Should -BeTrue
        }

        It 'says why <Case> runs its mutants, and writes nothing' -ForEach @(
            @{Case='a batch without a previous report';Text=$null;Expected='Mutation batch 2 runs: it has no previous report'}
            @{Case='a batch whose report is not JSON';Text='{"Batch":';Expected='Mutation batch 2 runs: the previous report is not reused, its report is malformed'}
            @{Case='a batch of an older report without inputs';Text='{"SchemaVersion":1}';Expected='Mutation batch 2 runs: the previous report is not reused, an input of the campaign changed'}
        ) {
            if($Text){$null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'engine-qualification.json')) $Text}
            $result=& $script:restore
            $result.Summary.Count|Should -Be 0
            $result.Text|Should -BeExactly $Expected
            [IO.Directory]::Exists($script:out)|Should -BeFalse
        }

        It 'does not take the report of one batch for another' {
            $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'engine-qualification.json')) (& $script:previous)
            (& $script:restore 1 2).Text|Should -BeExactly 'Mutation batch 1 runs: the previous report is not reused, it holds other sources'
        }

        It 'reads a report nested 64 levels deep and refuses one level more' {
            # The report object is the first level.
            $text={param([int]$Levels)(& $script:previous) -replace '\A\{',('{"Extra":'+(& $script:nested $Levels)+',')}
            $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'engine-qualification.json')) (& $text 64)
            (& $script:restore).Text|Should -Match 'its report is malformed$'
            $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'engine-qualification.json')) (& $text 63)
            (& $script:restore).Text|Should -Match 'is reused from'
        }

        It 'refuses a batch past the count before reading anything' {
            {& $script:restore 3 2}|Should -Throw -ExpectedMessage 'EngineBatchOutOfRange: 3 of 2'
            [IO.Directory]::Exists($script:out)|Should -BeFalse
        }

        It 'says in its report whether the job of the batch or the plan of the matrix restored it' {
            $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'engine-qualification.json')) (& $script:previous)
            $byJob=[IO.File]::ReadAllText((& $script:restore).Summary[0].Json)|ConvertFrom-Json
            $byJob.Planned|Should -BeOfType [bool]
            $byJob.Planned|Should -BeFalse
            $planned=[IO.Path]::Combine($TestDrive,'planned-'+[guid]::NewGuid().ToString('N'))
            $summary=@(Restore-QuietEngineMutationBatch -WorkspaceRoot $script:workspace -Path $script:seed -Batch 2 -BatchCount 2 -Concurrency 4 -RunDirectory $planned -Planned 6>$null)
            $byPlan=[IO.File]::ReadAllText($summary[0].Json)|ConvertFrom-Json
            $byPlan.Planned|Should -BeOfType [bool]
            $byPlan.Planned|Should -BeTrue
        }

        It 'reads the batches and the inputs of the campaign once for the batches that share a memo' {
            $null=New-QuietTestFile ([IO.Path]::Combine($script:seed,'engine-qualification.json')) (& $script:previous)
            $campaign=@{}
            $first=@(Restore-QuietEngineMutationBatch -WorkspaceRoot $script:workspace -Path $script:seed -Batch 2 -BatchCount 2 -Concurrency 4 -RunDirectory $script:out -Campaign $campaign 6>$null)
            $second=@(Restore-QuietEngineMutationBatch -WorkspaceRoot $script:workspace -Path $script:seed -Batch 1 -BatchCount 2 -Concurrency 4 -RunDirectory ($script:out+'-1') -Campaign $campaign 6>$null)
            $first.Count|Should -Be 1
            $second.Count|Should -Be 0 -Because 'the report holds the sources of batch 2'
            Should -Invoke Get-QuietEngineMutationBatches -ModuleName EngineQualification -Times 1 -Exactly
            Should -Invoke Get-QuietEngineMutationInputs -ModuleName EngineQualification -Times 1 -Exactly
            $campaign.Inputs|Should -BeExactly 'KEY'
            @($campaign.Batches|ForEach-Object {$_.Index})|Should -Be @(1,2)
            # Without a shared memo each batch reads them itself.
            $null=& $script:restore 1 2
            Should -Invoke Get-QuietEngineMutationInputs -ModuleName EngineQualification -Times 2 -Exactly
        }

        It 'lets the plan of the matrix restore the batches that stand, each into its own directory, and leaves the others' {
            $rid=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
            $earlier=[IO.Path]::Combine($TestDrive,'earlier-'+[guid]::NewGuid().ToString('N'))
            $null=New-QuietTestFile ([IO.Path]::Combine($earlier,'serard-lab-quietly-engine-mutation-Windows-batch2','engine-qualification.json')) (& $script:previous {param($r)$r.Host=$rid})
            $null=New-QuietTestFile ([IO.Path]::Combine($earlier,'serard-lab-quietly-engine-mutation-Windows-batch2','mutation','stryker','reports','mutation-report.html')) 'html'
            # The report of batch 1 holds the sources of batch 2: it does not stand.
            $null=New-QuietTestFile ([IO.Path]::Combine($earlier,'serard-lab-quietly-engine-mutation-Windows-batch1','engine-qualification.json')) (& $script:previous {param($r)$r.Host=$rid;$r.Batch.Index=1})
            $plan=Restore-QuietEngineMutationCampaign -WorkspaceRoot $script:workspace -Path $earlier -BatchCount 2 -Concurrency 4 -RunDirectory $script:out 6>$null
            $plan.Pending|Should -Be @(1)
            $plan.Pending.GetType().Name|Should -BeExactly 'Int32[]'
            $plan.Reused|Should -Be @(2)
            $plan.Reused.GetType().Name|Should -BeExactly 'Int32[]'
            $json=[IO.File]::ReadAllText([IO.Path]::Combine($script:out,'batch-2','engine-qualification.json'))|ConvertFrom-Json
            $json.Planned|Should -BeTrue
            $json.Batch.Index|Should -Be 2
            $json.Revision|Should -BeExactly 'new222'
            $json.Reused.Revision|Should -BeExactly 'old111'
            [IO.File]::Exists([IO.Path]::Combine($script:out,'batch-2','mutation','stryker','reports','mutation-report.html'))|Should -BeTrue
            [IO.Directory]::Exists([IO.Path]::Combine($script:out,'batch-1'))|Should -BeFalse
            Should -Invoke Get-QuietEngineMutationInputs -ModuleName EngineQualification -Times 1 -Exactly
            Should -Invoke Get-QuietEngineMutationBatches -ModuleName EngineQualification -Times 1 -Exactly
        }
    }

    Context 'plan of the campaign' {
        BeforeAll {
            $script:rid=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
            # Writes the report of one batch of an earlier campaign into a directory of the seed, and returns the directory.
            $script:earlierReport={param([string]$Name,[int]$Index,[int]$Count=3,[string]$HostName=$script:rid,[string]$Text)
                $directory=[IO.Path]::Combine($script:seed,$Name)
                $content=if($Text){$Text}else{ConvertTo-Json -InputObject ([ordered]@{SchemaVersion=1;Host=$HostName;Batch=[ordered]@{Index=$Index;Count=$Count}}) -Depth 4}
                $null=New-QuietTestFile ([IO.Path]::Combine($directory,'engine-qualification.json')) $content
                # A measurement writes its Markdown beside its JSON: only the JSON is read.
                $null=New-QuietTestFile ([IO.Path]::Combine($directory,'report.md')) '# Engine coverage and mutation'
                $directory
            }
            $script:planCampaign={Restore-QuietEngineMutationCampaign -WorkspaceRoot $script:workspace -Path $script:seed -BatchCount 3 -Concurrency 4 -RunDirectory $script:out}
        }
        BeforeEach {
            $script:workspace=[IO.Path]::Combine($TestDrive,'plan-'+[guid]::NewGuid().ToString('N'))
            $script:seed=[IO.Path]::Combine($TestDrive,'campaign-'+[guid]::NewGuid().ToString('N'))
            $script:out=[IO.Path]::Combine($TestDrive,'restored-'+[guid]::NewGuid().ToString('N'))
            $script:calls=[Collections.Generic.List[object]]::new()
            # The directories whose report stands.
            $script:standing=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            Mock Restore-QuietEngineMutationBatch -ModuleName EngineQualification {
                $script:calls.Add([pscustomobject]@{Root=$WorkspaceRoot;Path=$Path;Batch=$Batch;BatchCount=$BatchCount;Concurrency=$Concurrency;RunDirectory=$RunDirectory;Campaign=$Campaign;Planned=[bool]$Planned})
                if($script:standing.Contains($Path)){[pscustomobject]@{Json='restored'}}
            }
            Mock Write-Host -ModuleName EngineQualification {}
        }

        It 'restores each batch from the report of its index and leaves the others to the batch jobs' {
            $one=& $script:earlierReport 'a-batch1' 1
            $two=& $script:earlierReport 'b-batch2' 2
            [void]$script:standing.Add($one)
            $plan=& $script:planCampaign
            $plan.Reused|Should -Be @(1)
            $plan.Reused.GetType().Name|Should -BeExactly 'Int32[]'
            $plan.Pending|Should -Be @(2,3)
            $plan.Pending.GetType().Name|Should -BeExactly 'Int32[]'
            $script:calls.Count|Should -Be 2
            $script:calls[0].Path|Should -BeExactly $one
            $script:calls[0].Batch|Should -Be 1
            $script:calls[0].BatchCount|Should -Be 3
            $script:calls[0].Concurrency|Should -Be 4
            $script:calls[0].Root|Should -BeExactly $script:workspace
            $script:calls[0].RunDirectory|Should -BeExactly ([IO.Path]::Combine($script:out,'batch-1'))
            $script:calls[0].Planned|Should -BeTrue
            $script:calls[1].Path|Should -BeExactly $two
            $script:calls[1].Batch|Should -Be 2
            $script:calls[1].RunDirectory|Should -BeExactly ([IO.Path]::Combine($script:out,'batch-2'))
            [object]::ReferenceEquals($script:calls[0].Campaign,$script:calls[1].Campaign)|Should -BeTrue -Because 'the batches of one plan share the memo of the campaign'
            Should -Invoke Write-Host -ModuleName EngineQualification -Times 0 -Exactly -Because 'only the reports are read, and each can be'
        }

        It 'tries the reports of one batch in ordinal path order until one stands: <Case>' -ForEach @(
            @{Case='the first';Standing=@('B-first');Tried=@('B-first');Reused=$true}
            @{Case='the first of two that stand';Standing=@('B-first','a-second');Tried=@('B-first');Reused=$true}
            @{Case='the second';Standing=@('a-second');Tried=@('B-first','a-second');Reused=$true}
            @{Case='none';Standing=@();Tried=@('B-first','a-second');Reused=$false}
        ) {
            # An uppercase letter sorts before a lowercase one only in ordinal order.
            $directories=@{'a-second'=(& $script:earlierReport 'a-second' 2);'B-first'=(& $script:earlierReport 'B-first' 2)}
            foreach($name in $Standing){[void]$script:standing.Add($directories[$name])}
            $plan=& $script:planCampaign
            @($script:calls|ForEach-Object {[IO.Path]::GetFileName($_.Path)})|Should -BeExactly $Tried
            @($script:calls|ForEach-Object {$_.Batch}|Select-Object -Unique)|Should -Be @(2)
            ($plan.Reused -join ',')|Should -BeExactly $(if($Reused){'2'}else{''})
            ($plan.Pending -join ',')|Should -BeExactly $(if($Reused){'1,3'}else{'1,2,3'})
        }

        It 'never tries a report of <Case>' -ForEach @(
            @{Case='another split';Index=2;Count=4;HostName=$null}
            @{Case='another host';Index=2;Count=3;HostName='other-x64'}
            @{Case='this host named in another case';Index=2;Count=3;HostName=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier.ToUpperInvariant()}
            @{Case='a batch numbered from zero';Index=0;Count=3;HostName=$null}
            @{Case='a batch past the split';Index=4;Count=3;HostName=$null}
        ) {
            $directory=if($HostName){& $script:earlierReport 'a-other' $Index $Count $HostName}else{& $script:earlierReport 'a-other' $Index $Count}
            [void]$script:standing.Add($directory)
            $plan=& $script:planCampaign
            $script:calls.Count|Should -Be 0
            $plan.Pending|Should -Be @(1,2,3)
            $plan.Reused.GetType().Name|Should -BeExactly 'Int32[]'
            $plan.Reused.Count|Should -Be 0
            Should -Invoke Write-Host -ModuleName EngineQualification -Times 0 -Exactly
        }

        It 'ignores a report that <Case>, says so and reads the others' -ForEach @(
            @{Case='is no JSON';Text='{"Batch":'}
            @{Case='names no batch';Text=('{"SchemaVersion":1,"Host":"'+[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier+'"}')}
        ) {
            $script:unreadable=[IO.Path]::Combine((& $script:earlierReport 'a-unreadable' 1 -Text $Text),'engine-qualification.json')
            $two=& $script:earlierReport 'b-batch2' 2
            [void]$script:standing.Add($two)
            $plan=& $script:planCampaign
            $plan.Reused|Should -Be @(2)
            $plan.Pending|Should -Be @(1,3)
            $script:calls.Count|Should -Be 1
            Should -Invoke Write-Host -ModuleName EngineQualification -Times 1 -Exactly
            Should -Invoke Write-Host -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {$Object -ceq ('Ignoring a batch report that cannot be read: '+$script:unreadable)}
        }

        It 'reads a report nested <Levels> levels deep: <Case>' -ForEach @(
            @{Case='the deepest that is read';Levels=64;Read=$true}
            @{Case='one level too deep, which is ignored';Levels=65;Read=$false}
        ) {
            # The report object is the first level.
            $text='{"SchemaVersion":1,"Host":"'+$script:rid+'","Batch":{"Index":2,"Count":3},"Extra":'+(& $script:nested ($Levels-1))+'}'
            $directory=& $script:earlierReport 'a-deep' 2 -Text $text
            [void]$script:standing.Add($directory)
            $script:deep=[IO.Path]::Combine($directory,'engine-qualification.json')
            $plan=& $script:planCampaign
            ($plan.Reused -join ',')|Should -BeExactly $(if($Read){'2'}else{''})
            ($plan.Pending -join ',')|Should -BeExactly $(if($Read){'1,3'}else{'1,2,3'})
            $script:calls.Count|Should -Be $(if($Read){1}else{0})
            Should -Invoke Write-Host -ModuleName EngineQualification -Times $(if($Read){0}else{1}) -Exactly
            if(!$Read){Should -Invoke Write-Host -ModuleName EngineQualification -Times 1 -Exactly -ParameterFilter {$Object -ceq ('Ignoring a batch report that cannot be read: '+$script:deep)}}
        }

        It 'holds no report in a missing directory' {
            $plan=Restore-QuietEngineMutationCampaign -WorkspaceRoot $script:workspace -Path $script:seed -BatchCount 3 -Concurrency 4 -RunDirectory $script:out -ErrorAction Stop
            $plan.Pending|Should -Be @(1,2,3)
            $plan.Reused.Count|Should -Be 0
            $script:calls.Count|Should -Be 0
        }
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
            foreach($report in $Reports){
                $index++
                $directory=[IO.Path]::Combine($root,'serard-lab-quietly-engine-mutation-Windows-batch'+$index)
                $null=New-QuietTestFile ([IO.Path]::Combine($directory,'engine-qualification.json')) $(if($report -is [string]){$report}else{ConvertTo-Json -InputObject $report -Depth 12})
                # A measurement writes its Markdown beside its JSON: only the JSON is read.
                $null=New-QuietTestFile ([IO.Path]::Combine($directory,'report.md')) '# Engine coverage and mutation'
            }
            $root
        }
        $script:survivor={param([string]$File,[int]$Line)[ordered]@{File=$File;Line=$Line;Column=1;Status='Survived';Mutator='String mutation';Replacement='""';Id=[string]$Line}}
    }

    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'merge-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:workspace)
        $script:out=[IO.Path]::Combine($TestDrive,'merged-'+[guid]::NewGuid().ToString('N'))
        Mock Read-QuietRepositoryValue -ModuleName EngineQualification {if(($Arguments -join ' ') -ceq 'rev-parse --verify HEAD'){'abc123'}else{throw ('unexpected git '+($Arguments -join ' '))}}
        Mock Get-QuietEngineMutationBatches -ModuleName EngineQualification {
            [pscustomobject]@{Index=1;Count=$Count;Bytes=9;Files=[string[]]@($script:fileA,$script:fileB);Mutate=[string[]]@('**/engine/A.cs','**/engine/B.cs')}
            [pscustomobject]@{Index=2;Count=$Count;Bytes=8;Files=[string[]]@($script:fileC);Mutate=[string[]]@('**/engine/Sub/C.cs')}
        }
        $script:first=& $script:batchReport 1 @($script:fileA,$script:fileB) @{Killed=5;Survived=1;CompileError=2} @((& $script:survivor $script:fileB 9))
        $script:second=& $script:batchReport 2 @($script:fileC) @{Killed=3;NoCoverage=1;Timeout=1} @((& $script:survivor $script:fileC 4),(& $script:survivor $script:fileC 2))
    }

    It 'sums the batches of the checkout into one whole report, scored again, and writes it like a measurement' {
        # The tools and the concurrency are those of batch 1.
        $script:second.Tools.Stryker='dotnet-stryker 9.9.9'
        $script:second.Mutation.Concurrency=9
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
        $json.SchemaVersion|Should -Be 1
        $json.Revision|Should -BeExactly 'abc123'
        [IO.File]::ReadAllText($summary.Json)|Should -Match '"StartedUtc":\s*"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}Z"'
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

    It 'names, in the row of a reused batch, the revision whose mutants ran' {
        $script:second['Reused']=[ordered]@{Revision='old111';StartedUtc='2026-12-20T00:00:00Z'}
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeBatches @($script:first,$script:second)) -RunDirectory $script:out
        $json=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
        $json.Mutation.Batches[0].Reused|Should -BeNullOrEmpty
        $json.Mutation.Batches[1].Reused|Should -BeExactly 'old111'
        $markdown=[IO.File]::ReadAllText($summary.Markdown)
        $markdown|Should -Match '(?m)^\| 1 \| Success \| 2 \| 8 \| win-x64 \|$'
        $markdown|Should -Match '(?m)^\| 2 \| Success, reused from `old111` \| 1 \| 5 \| win-x64 \|$'
        $markdown|Should -Not -Match 'No mutant ran'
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
        $json.Mutation.Outcome|Should -BeExactly 'Failed'
        $json.Mutation.ProcessOutcome|Should -BeExactly 'Failed in batch 2'
        $json.Mutation.Mutation.Total|Should -Be 8
        $json.Dirty|Should -BeTrue
        $json.Host|Should -BeExactly 'win-x64, linux-x64'
        $json.Blockers|Should -Contain 'Stryker.NET did not complete: Failed in batch 2.'
        $markdown=[IO.File]::ReadAllText($summary.Markdown)
        $markdown|Should -Match 'merged from 2 batches \(partial: a batch failed\)\.'
        $markdown|Should -Match '(?m)^\| 2 \| Failed \| 1 \| n/a \| linux-x64 \|$'
    }

    It 'counts no mutant of a batch that ended <Outcome>, even with its tally' -ForEach @(@{Outcome='Failed'},@{Outcome='success'}) {
        $script:second.Mutation.Outcome=$Outcome
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeBatches @($script:first,$script:second)) -RunDirectory $script:out
        $summary.Failed|Should -BeTrue
        $json=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
        $json.Mutation.ProcessOutcome|Should -BeExactly 'Failed in batch 2'
        $json.Mutation.Mutation.Total|Should -Be 8
    }

    It 'names every failed batch' {
        $script:first.Mutation.Outcome='Failed'
        $script:second.Mutation.Outcome='Failed'
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeBatches @($script:first,$script:second)) -RunDirectory $script:out
        ([IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json).Mutation.ProcessOutcome|Should -BeExactly 'Failed in batch 1, 2'
    }

    It 'reads a report nested 64 levels deep and refuses one level more' {
        # The report object is the first level.
        $text={param([int]$Levels)(ConvertTo-Json -InputObject $script:second -Depth 12) -replace '\A\{',('{"Extra":'+(& $script:nested $Levels)+',')}
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeBatches @($script:first,(& $text 63))) -RunDirectory $script:out
        $summary.Failed|Should -BeFalse
        {Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeBatches @($script:first,(& $text 64))) -RunDirectory ([IO.Path]::Combine($TestDrive,'merged-'+[guid]::NewGuid().ToString('N')))}|Should -Throw -ExpectedMessage 'EngineMergeInputMalformed: *'
    }

    It 'reads the reports named one by one, and defaults its run directory beside the measurements' {
        $root=& $script:writeBatches @($script:first,$script:second)
        $paths=@(Get-ChildItem -LiteralPath $root -Recurse -File -Filter 'engine-qualification.json'|ForEach-Object {$_.FullName})
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path $paths
        [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($summary.Json))|Should -BeExactly ([IO.Path]::Combine($script:workspace,'artifacts','engine-qualification'))
        [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($summary.Json))|Should -Match '\A\d{8}-\d{6}-merged\z'
    }

    It 'refuses <Case> before writing anything' -ForEach @(
        @{Case='a batch of another revision';Change={param($first,$second)$second.Revision='def456'};Code='EngineMergeRevisionMismatch: *'}
        @{Case='a batch of the revision in another case';Change={param($first,$second)$second.Revision='ABC123'};Code='EngineMergeRevisionMismatch: *'}
        @{Case='a batch of other files in another case';Change={param($first,$second)$first.Batch.Files=@($script:fileA.ToLowerInvariant(),$script:fileB.ToLowerInvariant())};Code='EngineMergeBatchFilesMismatch: 1'}
        @{Case='a report of another schema';Change={param($first,$second)$second.SchemaVersion=2};Code='EngineMergeInputMalformed: *'}
        @{Case='a report without mutation';Change={param($first,$second)$second.Mutation=$null};Code='EngineMergeInputMalformed: *'}
        @{Case='a report of no batch';Change={param($first,$second)$second.Batch=$null};Code='EngineMergeNotBatch: *'}
        @{Case='a batch index written as text';Change={param($first,$second)$second.Batch.Index='2'};Code='EngineMergeNotBatch: *'}
        @{Case='a batch count written as text';Change={param($first,$second)$second.Batch.Count='2'};Code='EngineMergeNotBatch: *'}
        # The count of the first report read is the reference: the second one differs.
        @{Case='batches of two splits';Change={param($first,$second)$second.Batch.Count=3};Code='EngineMergeBatchCountMismatch: *batch2[\/]engine-qualification.json'}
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

    Context 'the batches that the plan of the matrix restored' {
        BeforeEach {
            # The reports that a plan restored: Planned, with a tally that tells each from the report of a batch job.
            $restored={param($r)$r['Planned']=$true;$r['Reused']=[ordered]@{Revision='old111';StartedUtc='2026-12-20T00:00:00Z'}}
            $script:plannedFirst=& $script:batchReport 1 @($script:fileA,$script:fileB) @{Killed=7} @() -Change $restored
            $script:plannedSecond=& $script:batchReport 2 @($script:fileC) @{Killed=4} @() -Change $restored
            # The killed mutants and the origin of each batch of the merged report.
            $script:mergePending={param([object[]]$Reports,[string]$Pending)
                $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeBatches $Reports) -RunDirectory $script:out -Pending $Pending
                $json=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
                [pscustomobject]@{Killed=$json.Mutation.Mutation.Counts.Killed;Origins=(@($json.Mutation.Batches|ForEach-Object {[string]$_.Reused}) -join '|')}
            }
        }

        It 'reads a batch that the plan left to a job from the report of that job and any other batch from the plan' {
            # An earlier attempt of the run left the other report of each batch.
            $merged=& $script:mergePending @($script:plannedFirst,$script:first,$script:second,$script:plannedSecond) '[2]'
            $merged.Killed|Should -Be 10 -Because 'batch 1 is the restored report, with 7 kills, and batch 2 the report of its job, with 3'
            $merged.Origins|Should -BeExactly 'old111|'
        }

        It 'reads every batch from the plan when it left none to a job' {
            $merged=& $script:mergePending @($script:first,$script:plannedFirst,$script:plannedSecond,$script:second) '[]'
            $merged.Killed|Should -Be 11
            $merged.Origins|Should -BeExactly 'old111|old111'
        }

        It 'reads every batch from its job when the plan left them all, the first and the last one included' {
            $merged=& $script:mergePending @($script:plannedFirst,$script:first,$script:second,$script:plannedSecond) '[1,2]'
            $merged.Killed|Should -Be 8
            $merged.Origins|Should -BeExactly '|'
        }

        It 'reads every batch from its job when no plan ran in this attempt: <Case>' -ForEach @(@{Case='an empty text';Pending=''};@{Case='spaces';Pending='  '}) {
            $merged=& $script:mergePending @($script:plannedFirst,$script:first,$script:second) $Pending
            $merged.Killed|Should -Be 8
            $merged.Origins|Should -BeExactly '|'
        }

        It 'counts every report without the pending batches of a plan, and so refuses the two reports of one batch' {
            {Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeBatches @($script:plannedFirst,$script:first,$script:second)) -RunDirectory $script:out}|Should -Throw -ExpectedMessage 'EngineMergeBatchDuplicate: 1'
            [IO.Directory]::Exists($script:out)|Should -BeFalse
        }

        It 'refuses a batch without the report that the plan names for it: <Case>' -ForEach @(
            @{Case='a pending batch that only the plan restored';Pending='[2]';Code='EngineMergeBatchMissing: 2 of 2'}
            @{Case='a restored batch that only a job measured';Pending='[]';Code='EngineMergeBatchMissing: 1 of 2'}
        ) {
            $reports=if($Pending -ceq '[2]'){@($script:plannedFirst,$script:plannedSecond)}else{@($script:first,$script:second)}
            {Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeBatches $reports) -RunDirectory $script:out -Pending $Pending}|Should -Throw -ExpectedMessage $Code
            [IO.Directory]::Exists($script:out)|Should -BeFalse
        }

        It 'refuses pending batches written as <Pending>' -ForEach @(
            @{Pending='x'};@{Pending='2'};@{Pending='{"a":1}'};@{Pending='["2"]'};@{Pending='[2.5]'};@{Pending='[null]'};@{Pending='[[1]]'}
            @{Pending='[0]'};@{Pending='[3]'};@{Pending='[2,2]'};@{Pending='[1,2,1]'}
        ) {
            $reports=& $script:writeBatches @($script:first,$script:second,$script:plannedFirst,$script:plannedSecond)
            # The brackets of a list are wildcards for the comparison of messages.
            $expected=[WildcardPattern]::Escape('EngineMergePendingInvalid: '+$Pending)
            {Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path $reports -RunDirectory $script:out -Pending $Pending}|Should -Throw -ExpectedMessage $expected
            [IO.Directory]::Exists($script:out)|Should -BeFalse
        }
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

Describe 'Merge-QuietEngineQualification of coverage reports' {
    BeforeAll {
        # One coverage report as Invoke-QuietEngineQualification writes it on Name, with the points.json beside it.
        $script:hostReport={param([string]$Name,[hashtable]$Files,[string]$Outcome='Success',[scriptblock]$Change)
            $report=[ordered]@{
                SchemaVersion=1;Revision='abc123';Dirty=$false;Host=$Name;StartedUtc='2026-12-21T00:00:00Z'
                Tools=[ordered]@{Coverlet='coverlet.console 10.1.1';Stryker=$null}
                Batch=$null
                Coverage=[ordered]@{Outcome=$Outcome;Modes=@([ordered]@{Name='default';Outcome=$Outcome;Passed=3;Failed=[int]($Outcome -cne 'Success');FailedCases=@(if($Outcome -cne 'Success'){'x'});Summary=$true});Coverage=$null;Cobertura='c.xml';Json='c.json';Points='coverage/points.json'}
                Mutation=$null
            }
            $points=[ordered]@{}
            foreach($file in $Files.Keys){$points[$file]=[ordered]@{Lines=$Files[$file].Lines;Branches=$Files[$file].Branches}}
            [pscustomobject]@{Report=$report;Points=[ordered]@{SchemaVersion=1;Files=$points};Change=$Change}
        }
        $script:writeHosts={param([object[]]$Hosts)
            $root=[IO.Path]::Combine($TestDrive,'hosts-'+[guid]::NewGuid().ToString('N'))
            $index=0
            foreach($item in $Hosts){
                $index++
                $directory=[IO.Path]::Combine($root,'serard-lab-quietly-engine-coverage-'+$index)
                if($item.Change){& $item.Change $item.Report $directory}
                $null=New-QuietTestFile ([IO.Path]::Combine($directory,'engine-qualification.json')) (ConvertTo-Json -InputObject $item.Report -Depth 12)
                if($null -ne $item.Points){$null=New-QuietTestFile ([IO.Path]::Combine($directory,'coverage','points.json')) (ConvertTo-Json -InputObject $item.Points -Depth 12)}
            }
            $root
        }
    }

    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'merge-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:workspace)
        $script:out=[IO.Path]::Combine($TestDrive,'merged-'+[guid]::NewGuid().ToString('N'))
        Mock Read-QuietRepositoryValue -ModuleName EngineQualification {'abc123'}
        Mock Get-QuietEngineMutationBatches -ModuleName EngineQualification {throw 'a coverage merge splits no batch'}
        $script:windows=& $script:hostReport 'win-x64' @{'src/A.cs'=@{Lines=[ordered]@{'1'=2;'2'=0};Branches=[ordered]@{'k1'=1;'k2'=0}};'src/W.cs'=@{Lines=@{'1'=1};Branches=@{}}}
        $script:linux=& $script:hostReport 'linux-x64' @{'src/A.cs'=@{Lines=[ordered]@{'2'=4};Branches=[ordered]@{'k2'=0}};'src/L.cs'=@{Lines=@{'1'=0};Branches=@{}}}
    }

    It 'refuses the pending batches of a plan beside coverage reports, <Case>' -ForEach @(@{Case='named';Pending='[1]'};@{Case='empty';Pending=''}) {
        {Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeHosts @($script:windows,$script:linux)) -RunDirectory $script:out -Pending $Pending}|Should -Throw -ExpectedMessage 'EngineMergePendingWithoutBatches'
        [IO.Directory]::Exists($script:out)|Should -BeFalse
    }

    It 'joins the points of every host and lists the runner modes of each, without a target of its own' {
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeHosts @($script:windows,$script:linux)) -RunDirectory $script:out
        $summary.Failed|Should -BeFalse
        $summary.LinePercent|Should -Be 75
        $summary.BranchPercent|Should -Be 50
        $summary.KilledPercent|Should -BeNullOrEmpty
        $summary.Survivors|Should -BeNullOrEmpty
        $json=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
        $json.SchemaVersion|Should -Be 1
        $json.Revision|Should -BeExactly 'abc123'
        $json.Dirty|Should -BeFalse
        $json.Host|Should -BeExactly 'win-x64, linux-x64'
        # ConvertFrom-Json reads a date as a date: the round-trip format is checked in the text.
        [IO.File]::ReadAllText($summary.Json)|Should -Match '"StartedUtc":\s*"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}Z"'
        $json.Tools.Coverlet|Should -BeExactly 'coverlet.console 10.1.1'
        $json.Tools.Stryker|Should -BeNullOrEmpty
        $json.Batch|Should -BeNullOrEmpty
        $json.Mutation|Should -BeNullOrEmpty
        $json.Coverage.Outcome|Should -BeExactly 'Success'
        $json.Coverage.Cobertura|Should -BeNullOrEmpty
        $json.Coverage.Json|Should -BeNullOrEmpty
        $json.Coverage.Points|Should -BeExactly 'coverage/points.json'
        @($json.Coverage.Modes|ForEach-Object {'{0}:{1}:{2}:{3}:{4}' -f $_.Name,$_.Outcome,$_.Passed,$_.Failed,$_.Summary})|Should -Be @('win-x64 default:Success:3:0:True','linux-x64 default:Success:3:0:True')
        $json.Coverage.Coverage.LinesCovered|Should -Be 3
        $json.Coverage.Coverage.LinesValid|Should -Be 4
        $json.Coverage.Coverage.BranchesValid|Should -Be 2
        @($json.Coverage.Coverage.Files|ForEach-Object {$_.File})|Should -Be @('src/L.cs','src/A.cs','src/W.cs')
        $json.Blockers|Should -Contain 'Mutation not measured.'
        $json.Blockers|Should -Contain '1 of 4 lines not covered.'
        $points=Read-QuietCoveragePoints -Path ([IO.Path]::Combine($script:out,'coverage','points.json'))
        @($points['src/A.cs'].Lines.Values)|Should -Be @(2,4)
        [IO.File]::ReadAllText($summary.Markdown)|Should -Match '(?m)^\| win-x64 default \| Success \| 3 \| 0 \|$'
    }

    It 'records the measured revision and run of a single reused coverage host in both reports' {
        $script:windows.Report['Reused']=@{Revision='older';RunId='51';RunAttempt='3'}
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeHosts @($script:windows,$script:linux)) -RunDirectory $script:out
        $result=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
        $result.ReusedHosts.Count|Should -Be 1
        $result.ReusedHosts[0].Host|Should -BeExactly 'win-x64'
        $result.ReusedHosts[0].Revision|Should -BeExactly 'older'
        [IO.File]::ReadAllText($summary.Markdown)|Should -Match 'Reused win-x64 from run 51, attempt 3, revision `older`\.'
    }

    It 'keeps a failed host as a failure, its failed cases listed, and a dirty host as dirty' {
        $script:linux=& $script:hostReport 'linux-x64' @{'src/A.cs'=@{Lines=@{'2'=4};Branches=@{}}} 'Failed' {param($report)$report.Dirty=$true}
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeHosts @($script:windows,$script:linux)) -RunDirectory $script:out
        $summary.Failed|Should -BeTrue
        $json=[IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json
        $json.Dirty|Should -BeTrue
        $json.Coverage.Outcome|Should -BeExactly 'Failed'
        @($json.Coverage.Modes[0].FailedCases).Count|Should -Be 0
        @($json.Coverage.Modes[1].FailedCases)|Should -Be @('x')
        $json.Blockers|Should -Contain 'A runner mode failed under coverage: linux-x64 default.'
    }

    It 'names the coverlet of the first host' {
        $script:linux.Report.Tools.Coverlet='coverlet.console 10.1.2'
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeHosts @($script:windows,$script:linux)) -RunDirectory $script:out
        ([IO.File]::ReadAllText($summary.Json)|ConvertFrom-Json).Tools.Coverlet|Should -BeExactly 'coverlet.console 10.1.1'
    }

    It 'fails a host whose outcome is written in another case' {
        $script:windows.Report.Coverage.Outcome='success'
        (Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeHosts @($script:windows,$script:linux)) -RunDirectory $script:out).Failed|Should -BeTrue
    }

    It 'refuses <Case> before writing anything' -ForEach @(
        @{Case='a host measured twice';Change={param($windows,$linux)$linux.Report.Host='win-x64'};Code='EngineCoverageMergeHostRepeated: win-x64'}
        @{Case='a report without its points file';Change={param($windows,$linux)$linux.Points=$null};Code='EngineCoveragePointsMissing: *coverage-2?engine-qualification.json'}
        @{Case='a report that names no points';Change={param($windows,$linux)$linux.Report.Coverage.Remove('Points')};Code='EngineCoveragePointsMissing: *coverage-2?engine-qualification.json'}
        @{Case='points of another schema';Change={param($windows,$linux)$linux.Points.SchemaVersion=2};Code='CoveragePointsMalformed: *points.json'}
        @{Case='a host of another revision';Change={param($windows,$linux)$linux.Report.Revision='def456'};Code='EngineMergeRevisionMismatch: *'}
        @{Case='a coverage report beside a batch';Change={param($windows,$linux)$linux.Report.Batch=[ordered]@{Index=1;Count=1;Files=@()}};Code='EngineMergeInputMalformed: *coverage-1?engine-qualification.json'}
        @{Case='a report that measured nothing';Change={param($windows,$linux)$linux.Report.Coverage=$null};Code='EngineMergeInputMalformed: *'}
    ) {
        & $Change $script:windows $script:linux
        $root=& $script:writeHosts @($script:windows,$script:linux)
        {Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path $root -RunDirectory $script:out}|Should -Throw -ExpectedMessage $Code
        [IO.Directory]::Exists($script:out)|Should -BeFalse
    }

    It 'refuses a single host: the merge exists to join hosts' {
        {Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeHosts @($script:windows)) -RunDirectory $script:out}|Should -Throw -ExpectedMessage 'EngineCoverageMergeNeedsTwoHosts: win-x64'
        [IO.Directory]::Exists($script:out)|Should -BeFalse
    }

    It 'defaults its run directory beside the measurements' {
        $summary=Merge-QuietEngineQualification -WorkspaceRoot $script:workspace -Path (& $script:writeHosts @($script:windows,$script:linux))
        [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($summary.Json))|Should -BeExactly ([IO.Path]::Combine($script:workspace,'artifacts','engine-qualification'))
        [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($summary.Json))|Should -Match '\A\d{8}-\d{6}-merged\z'
    }
}
