#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name EngineMutationTimes
    $script:newWorkspace={[IO.Path]::Combine($TestDrive,'times-'+[guid]::NewGuid().ToString('N'))}
    $script:table={param([string]$Root,[string]$Json)New-QuietTestFile ([IO.Path]::Combine($Root,'build','engine-mutation-times.json')) $Json}
    $script:readTable={param([string]$Root)[IO.File]::ReadAllText([IO.Path]::Combine($Root,'build','engine-mutation-times.json'))}
    $script:sources={param([Collections.IDictionary]$Sizes)foreach($name in $Sizes.Keys){[pscustomobject]@{Path=$name;Bytes=[long]$Sizes[$name];SHA256='x'}}}
    # One batch report below a directory, as a CI artifact holds it.
    $script:report={param([string]$Root,[string]$Name,[string[]]$Files,$Seconds,[string]$Outcome='Success')
        New-QuietTestFile ([IO.Path]::Combine($Root,'reports',$Name,'engine-qualification.json')) (ConvertTo-Json -Depth 8 -InputObject ([ordered]@{SchemaVersion=1;Batch=[ordered]@{Index=1;Count=2;Files=@($Files)};Mutation=[ordered]@{Outcome=$Outcome;TestedSeconds=$Seconds}}))
    }
}

Describe 'Read-QuietEngineMutationTimes' {
    BeforeEach {$script:root=& $script:newWorkspace}

    It 'reads whole seconds per path, telling paths apart by case' {
        $null=& $script:table $script:root '{"SchemaVersion":1,"Files":{"a/B.cs":12,"a/b.cs":1}}'
        $times=Read-QuietEngineMutationTimes -WorkspaceRoot $script:root
        $times.Count|Should -Be 2
        $times['a/B.cs']|Should -Be 12
        $times['a/b.cs']|Should -Be 1
        $times.ContainsKey('A/B.cs')|Should -BeFalse
    }

    It 'returns an empty table for a workspace without one' {
        $times=Read-QuietEngineMutationTimes -WorkspaceRoot $script:root
        $times.Count|Should -Be 0
        $times.GetType().Name|Should -BeLike 'Dictionary*'
    }

    It 'refuses a malformed document: <Json>' -ForEach @(@{Json='{ broken'},@{Json='[]'},@{Json='null'},@{Json='{"Files":{}}'},@{Json='{"SchemaVersion":2,"Files":{}}'},@{Json='{"SchemaVersion":1}'},@{Json='{"SchemaVersion":1,"Files":[]}'}) {
        $path=& $script:table $script:root $Json
        {Read-QuietEngineMutationTimes -WorkspaceRoot $script:root}|Should -Throw -ExpectedMessage ('EngineMutationTimesMalformed: '+[IO.Path]::GetFullPath($path))
    }

    It 'refuses the time <Value> and names its source' -ForEach @(@{Value='0'},@{Value='-1'},@{Value='1.5'},@{Value='"3"'},@{Value='null'}) {
        $null=& $script:table $script:root ('{"SchemaVersion":1,"Files":{"ok.cs":1,"bad.cs":'+$Value+'}}')
        {Read-QuietEngineMutationTimes -WorkspaceRoot $script:root}|Should -Throw -ExpectedMessage 'EngineMutationTimesMalformed: bad.cs'
    }
}

Describe 'Get-QuietEngineMutationWeights' {
    BeforeEach {$script:root=& $script:newWorkspace}

    It 'weighs a listed source its seconds and another its size at the average rate of the listed ones, rounded up' {
        # 30 s over 300 bytes: a tenth of a second per byte. The entry of an absent source changes nothing.
        $null=& $script:table $script:root '{"SchemaVersion":1,"Files":{"a.cs":25,"b.cs":5,"gone.cs":9000}}'
        $weights=Get-QuietEngineMutationWeights -WorkspaceRoot $script:root -Sources @(& $script:sources ([ordered]@{'a.cs'=100;'b.cs'=200;'c.cs'=101;'d.cs'=0;'e.cs'=100}))
        $weights.Count|Should -Be 5
        $weights['a.cs']|Should -Be 25
        $weights['b.cs']|Should -Be 5
        $weights['c.cs']|Should -Be 11
        $weights['e.cs']|Should -Be 10 -Because 'an exact estimate is not rounded'
        $weights['d.cs']|Should -Be 1 -Because 'an estimate is one second at least'
    }

    It 'weighs every source its bytes when the table names none of them' {
        $null=& $script:table $script:root '{"SchemaVersion":1,"Files":{"gone.cs":7}}'
        $weights=Get-QuietEngineMutationWeights -WorkspaceRoot $script:root -Sources @((& $script:sources ([ordered]@{'a.cs'=100})),(& $script:sources ([ordered]@{'A.cs'=0})))
        $weights['a.cs']|Should -Be 100
        $weights['A.cs']|Should -Be 0
    }

    It 'accepts no source' {
        (Get-QuietEngineMutationWeights -WorkspaceRoot $script:root -Sources @()).Count|Should -Be 0
    }
}

Describe 'Get-QuietEngineMutationDrift' {
    It 'compares the prediction with the time of each measured batch and writes nothing' {
        $root=& $script:newWorkspace
        $null=& $script:table $root '{"SchemaVersion":1,"Files":{"a.cs":30,"b.cs":15}}'
        $before=& $script:readTable $root
        # c.cs has no entry and no byte: it is estimated at one second.
        $sources=@(& $script:sources ([ordered]@{'a.cs'=100;'b.cs'=50;'c.cs'=0}))
        $null=& $script:report $root 'batch1' @('a.cs') 40
        $null=& $script:report $root 'batch2' @('b.cs','c.cs') 8
        $failed=& $script:report $root 'batch3' @('b.cs') 8 'Failed'
        $rows=@(Get-QuietEngineMutationDrift -WorkspaceRoot $root -Sources $sources -Path ([IO.Path]::Combine($root,'reports')) -WarningVariable warnings -WarningAction SilentlyContinue)
        $rows.Count|Should -Be 2
        $rows[0].Batch|Should -Be 1
        $rows[0].PredictedSeconds|Should -Be 30
        $rows[0].MeasuredSeconds|Should -Be 40
        $rows[0].Ratio|Should -Be 1.33
        $rows[1].PredictedSeconds|Should -Be 16
        $rows[1].Ratio|Should -Be 0.5
        $rows[1].Files -join ' '|Should -BeExactly 'b.cs c.cs'
        @($warnings|ForEach-Object {$_.Message})|Should -Be @('No measured batch in '+[IO.Path]::GetFullPath($failed))
        (& $script:readTable $root)|Should -BeExactly $before
    }

    It 'counts a source without bytes as one second when there is no table' {
        $root=& $script:newWorkspace
        $file=& $script:report $root 'batch1' @('a.cs','b.cs') 6
        $row=Get-QuietEngineMutationDrift -WorkspaceRoot $root -Sources @(& $script:sources ([ordered]@{'a.cs'=0;'b.cs'=0})) -Path $file
        $row.PredictedSeconds|Should -Be 2
        $row.Ratio|Should -Be 3
    }
}

Describe 'Update-QuietEngineMutationTimes' {
    BeforeEach {
        $script:root=& $script:newWorkspace
        $script:all=@(& $script:sources ([ordered]@{'c.cs'=10;'b.cs'=10;'a.cs'=10;'d.cs'=10}))
        $script:reports=[IO.Path]::Combine($script:root,'reports')
    }

    It 'shares each batch time by the current weights, keeps the unmeasured entries and drops the absent sources' {
        $null=& $script:table $script:root '{"SchemaVersion":1,"Files":{"gone.cs":3,"d.cs":40,"b.cs":10,"a.cs":30}}'
        $null=& $script:report $script:root 'batch1' @('a.cs','b.cs') 80
        $rows=@(Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources $script:all -Path $script:reports)
        $rows.Count|Should -Be 2
        $rows[0].File|Should -BeExactly 'a.cs'
        $rows[0].Previous|Should -Be 30
        $rows[0].Seconds|Should -Be 60
        $rows[1].File|Should -BeExactly 'b.cs'
        $rows[1].Previous|Should -Be 10
        $rows[1].Seconds|Should -Be 20
        (& $script:readTable $script:root)|Should -BeExactly "{`n  `"SchemaVersion`": 1,`n  `"Files`": {`n    `"a.cs`": 60,`n    `"b.cs`": 20,`n    `"d.cs`": 40`n  }`n}`n"
        [IO.File]::ReadAllBytes([IO.Path]::Combine($script:root,'build','engine-mutation-times.json'))[0]|Should -Be 0x7B -Because 'the table has no byte order mark, which a text comparison ignores'
    }

    It 'starts a table from the bytes, with one second at least, from a report file named itself' {
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'build'))
        $empty=@(& $script:sources ([ordered]@{'a.cs'=0;'b.cs'=999}))
        $file=& $script:report $script:root 'batch1' @('a.cs','b.cs') 100
        $rows=@(Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources $empty -Path $file)
        $rows[0].Previous|Should -BeNullOrEmpty
        $rows[0].Seconds|Should -Be 1
        $rows[1].Seconds|Should -Be 100
        (Read-QuietEngineMutationTimes -WorkspaceRoot $script:root)['b.cs']|Should -Be 100
    }

    It 'shares the time evenly between sources without bytes' {
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'build'))
        $null=& $script:report $script:root 'batch1' @('a.cs','b.cs') 10
        @(Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources @(& $script:sources ([ordered]@{'a.cs'=0;'b.cs'=0})) -Path $script:reports|ForEach-Object {$_.Seconds})|Should -Be @(5,5)
    }

    It 'tells apart the sources that two campaigns group otherwise' {
        # The true times are 10, 20, 30 and 40 s; every source starts at the same weight.
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'build'))
        $first=[IO.Path]::Combine($script:root,'first');$second=[IO.Path]::Combine($script:root,'second')
        $null=& $script:report $first 'one' @('a.cs','b.cs') 30
        $null=& $script:report $first 'two' @('c.cs','d.cs') 70
        $null=& $script:report $second 'one' @('a.cs','c.cs','d.cs') 80
        $null=& $script:report $second 'two' @('b.cs') 20
        $rows=@(Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources $script:all -Path $first,$second)
        @($rows|ForEach-Object {$_.File+'='+$_.Seconds}) -join ' '|Should -BeExactly 'a.cs=10 b.cs=20 c.cs=35 d.cs=35'
    }

    It 'scales to every batch ten times over and meets the last campaign exactly' {
        # Campaigns that contradict each other never settle, so the result counts the rounds: b.cs starts at half of the
        # first batch, and 1/b.cs becomes twice itself plus one hundredth in each later round, in units of 1,535,000 s.
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'build'))
        $both=& $script:report $script:root 'both' @('a.cs','b.cs') 153500000
        $alone=& $script:report $script:root 'alone' @('a.cs') 307000000
        $rows=@(Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources $script:all -Path $both,$alone)
        $rows[0].Seconds|Should -Be 307000000
        $rows[1].Seconds|Should -Be 100000
    }

    It 'counts a batch of no second as one' {
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'build'))
        $null=& $script:report $script:root 'one' @('a.cs') 0
        $null=& $script:report $script:root 'two' @('b.cs','c.cs') 0
        @(Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources $script:all -Path $script:reports|ForEach-Object {$_.Seconds})|Should -Be @(1,1,1)
    }

    It 'weighs a source without bytes one second beside the bytes of another' {
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'build'))
        $null=& $script:report $script:root 'batch1' @('a.cs','b.cs') 100
        @(Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources @(& $script:sources ([ordered]@{'a.cs'=0;'b.cs'=3})) -Path $script:reports|ForEach-Object {$_.Seconds})|Should -Be @(25,75)
    }

    It 'warns about a batch that failed or holds no time, and reads the others below every root' {
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($script:root,'build'))
        $failed=& $script:report $script:root 'failed' @('a.cs') 50 'Failed'
        $miscased=& $script:report $script:root 'miscased' @('d.cs') 50 'success'
        $untimed=& $script:report $script:root 'untimed' @('b.cs') $null
        $whole=New-QuietTestFile ([IO.Path]::Combine($script:root,'reports','whole','engine-qualification.json')) '{"SchemaVersion":1,"Batch":null,"Mutation":{"Outcome":"Success","TestedSeconds":5}}'
        $coverage=New-QuietTestFile ([IO.Path]::Combine($script:root,'reports','x-coverage','engine-qualification.json')) '{"SchemaVersion":1,"Batch":{"Files":["a.cs"]},"Mutation":null}'
        $null=New-QuietTestFile ([IO.Path]::Combine($script:root,'reports','x-coverage','other.json')) 'not a report'
        $other=& $script:report ([IO.Path]::Combine($script:root,'second')) 'good' @('c.cs') 7
        $rows=@(Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources $script:all -Path @($script:reports,$other) -WarningVariable warnings -WarningAction SilentlyContinue)
        @($rows|ForEach-Object {$_.File})|Should -Be @('c.cs')
        @($warnings|ForEach-Object {$_.Message})|Should -Be @(@($failed,$miscased,$untimed,$whole,$coverage)|ForEach-Object {'No measured batch in '+[IO.Path]::GetFullPath($_)})
    }

    It 'fails and writes nothing when <Case>' -ForEach @(
        @{Case='no report holds a measured batch';Reports=@(,@('one',@('a.cs'),$null));Expected='EngineMutationTimesUnmeasured: no report holds a measured batch'}
        @{Case='there is no report';Reports=@();Expected='EngineMutationTimesUnmeasured: no report holds a measured batch'}
        @{Case='a source is not in the checkout';Reports=@(,@('one',@('a.cs','A.cs'),5));Expected='EngineMutationTimesSourceUnknown: A.cs'}
        @{Case='two reports hold one source';Reports=@(@('one',@('a.cs'),5),@('two',@('a.cs'),5));Expected='EngineMutationTimesSourceRepeated: a.cs'}
    ) {
        $null=[IO.Directory]::CreateDirectory($script:reports)
        foreach($item in $Reports){$null=& $script:report $script:root $item[0] $item[1] $item[2]}
        {Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources $script:all -Path $script:reports -WarningAction SilentlyContinue}|Should -Throw -ExpectedMessage $Expected
        [IO.Directory]::Exists([IO.Path]::Combine($script:root,'build'))|Should -BeFalse
    }

    It 'refuses a missing path and a report that is no JSON object: <Json>' -ForEach @(@{Json='{ broken'},@{Json='[1]'},@{Json='null'}) {
        {Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources $script:all -Path ([IO.Path]::Combine($script:root,'absent'))}|Should -Throw -ExpectedMessage 'EngineMutationTimesInputMissing: *absent'
        $file=New-QuietTestFile ([IO.Path]::Combine($script:reports,'engine-qualification.json')) $Json
        {Update-QuietEngineMutationTimes -WorkspaceRoot $script:root -Sources $script:all -Path $script:reports}|Should -Throw -ExpectedMessage ('EngineMutationTimesInputMalformed: '+[IO.Path]::GetFullPath($file))
    }

    It 'keeps the total of every batch within one second per source, and every time positive (generated)' {
        $null=Invoke-QuietProperty -Name 'engine mutation times' -Seed (Get-QuietTestSeed) -Count 30 -Generator {
            param($random)
            $sizes=[ordered]@{};foreach($index in 1..$random.Next(1,8)){$sizes['F'+$index+'.cs']=$random.Next(0,5000)}
            @{Sizes=$sizes;Seconds=$random.Next(1,4000);Again=$random.Next(1,4000)}
        } -Property {
            param($case)
            $root=& $script:newWorkspace
            $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'build'))
            $sources=@(& $script:sources $case.Sizes);$names=[string[]]@($case.Sizes.Keys)
            foreach($seconds in $case.Seconds,$case.Again){
                $file=& $script:report $root 'one' $names $seconds
                $rows=@(Update-QuietEngineMutationTimes -WorkspaceRoot $root -Sources $sources -Path $file)
                [long]$sum=0;foreach($row in $rows){if($row.Seconds -lt 1){return $false};$sum+=$row.Seconds}
                if($rows.Count -ne $names.Count -or [math]::Abs($sum-$seconds) -gt $names.Count){return $false}
            }
            $true
        }
    }
}
