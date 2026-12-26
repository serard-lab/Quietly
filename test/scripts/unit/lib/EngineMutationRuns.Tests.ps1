#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:module=Import-QuietTestLibrary -Name EngineMutationRuns
    # One job as jq projects it, from its start and its length in seconds after 10:00.
    $script:job={param([string]$Name,[int]$Start,[int]$Seconds,$Conclusion='success')
        $from=[datetime]::new(2026,12,20,10,0,0,[DateTimeKind]::Utc).AddSeconds($Start)
        [ordered]@{name=$Name;conclusion=$Conclusion;started_at=$from.ToString('yyyy-MM-ddTHH:mm:ssZ');completed_at=$from.AddSeconds($Seconds).ToString('yyyy-MM-ddTHH:mm:ssZ')}
    }
    $script:batch={param([int]$Number,[int]$Start,[int]$Seconds,$Conclusion='success')& $script:job "Engine mutation (batch $Number of 24)" $Start $Seconds $Conclusion}
    $script:page={param([object[]]$Jobs=@())ConvertTo-Json -Depth 4 -Compress -InputObject ([ordered]@{jobs=@($Jobs)})}
    # A GitHub CLI double: answers the pages of each run in turn and logs every argument vector.
    $script:command={param($arguments)
        $script:calls.Add($arguments -join ' ')
        $run=($arguments[3] -split '/')[-2];$number=[int]($arguments[7] -replace 'page=','')
        @($script:pages[$run])[$number-1]
    }
    $script:compare={param([string[]]$RunId)@(Compare-QuietEngineMutationRuns -RunId $RunId -Repository 'owner/repository' -GitHubCommand $script:command)}
}

Describe 'Compare-QuietEngineMutationRuns' {
    BeforeEach {$script:calls=[Collections.Generic.List[string]]::new();$script:pages=@{}}

    It 'summarizes the batches of a run and ignores its other jobs' {
        $script:pages['7']=& $script:page @(
            (& $script:job 'Build (Windows)' 0 9000)
            (& $script:batch 3 600 604)
            (& $script:batch 12 90 1510 'failure')
            (& $script:batch 5 1505 320 'Success')
            (& $script:job 'engine mutation (batch 1 of 24)' 0 9000)
            (& $script:job 'Engine mutation (batch 1 of 24) again' 0 9000)
            (& $script:job 'Old Engine mutation (batch 1 of 24)' 0 9000)
            (& $script:job 'Engine mutation report' 0 9000)
        )
        $rows=& $script:compare '7'
        $rows.Count|Should -Be 1
        $rows[0].RunId|Should -BeExactly '7'
        $rows[0].Batches|Should -Be 3
        $rows[0].Failed|Should -Be 2 -Because 'GitHub writes success in lowercase'
        # 604 s, 1510 s and 320 s. No figure is exact to one decimal.
        $rows[0].Longest|Should -Be 25.2
        $rows[0].LongestBatch|Should -Be 12
        $rows[0].Shortest|Should -Be 5.3
        $rows[0].Average|Should -Be 13.5
        $rows[0].Deviation|Should -Be 10.4
        $rows[0].Total|Should -Be 40.6
        # From the first batch start, at 90 s: the last start at 1505 s, the last end at 1825 s.
        $rows[0].LastStart|Should -Be 23.6
        $rows[0].Elapsed|Should -Be 28.9
        $script:calls -join ';'|Should -BeExactly 'api --method GET repos/owner/repository/actions/runs/7/jobs -f per_page=100 -f page=1 --jq {jobs: [.jobs[] | {name, conclusion, started_at, completed_at}]}'
    }

    It 'returns the runs in the order given, separated by commas or not' {
        foreach($id in '7','8','9'){$script:pages[$id]=& $script:page @(,(& $script:batch ([int]$id) 0 60))}
        $rows=& $script:compare @('9,7','8')
        $rows.RunId -join ' '|Should -BeExactly '9 7 8'
        $rows.LongestBatch -join ' '|Should -BeExactly '9 7 8'
    }

    It 'reads the next page after a full one, and only then' {
        $script:pages['7']=@((& $script:page @((& $script:batch 1 0 60);1..99|ForEach-Object {& $script:job "Other $_" 0 60})),(& $script:page @(,(& $script:batch 2 0 120))))
        $rows=& $script:compare '7'
        $rows[0].Batches|Should -Be 2
        $rows[0].LongestBatch|Should -Be 2
        $script:calls.Count|Should -Be 2
        $script:calls[1]|Should -BeLike '* -f page=2 *'
        $script:calls.Clear()
        $script:pages['7']=& $script:page @(1..99|ForEach-Object {& $script:batch $_ 0 60})
        (& $script:compare '7')[0].Batches|Should -Be 99
        $script:calls.Count|Should -Be 1
    }

    It 'stops at the twentieth full page' {
        $full=& $script:page @(1..100|ForEach-Object {& $script:job "Other $_" 0 60})
        $script:pages['7']=@(1..25|ForEach-Object {$full})
        {& $script:compare '7'}|Should -Throw -ExpectedMessage 'EngineMutationRunTooLong: 7'
        $script:calls.Count|Should -Be 20
    }

    It 'refuses a run without a batch' {
        $script:pages['7']=& $script:page @(,(& $script:job 'Engine mutation (batch ${{ matrix.batch }} of 24)' 0 0 'skipped'))
        {& $script:compare '7'}|Should -Throw -ExpectedMessage 'EngineMutationRunWithoutBatches: 7'
        $script:pages['7']=& $script:page
        {& $script:compare '7'}|Should -Throw -ExpectedMessage 'EngineMutationRunWithoutBatches: 7'
    }

    It 'refuses a batch without <Field>' -ForEach @(@{Field='conclusion'},@{Field='started_at'},@{Field='completed_at'}) {
        $unfinished=& $script:batch 1 0 60
        $unfinished[$Field]=$null
        $script:pages['7']=& $script:page @((& $script:batch 2 0 60),$unfinished)
        {& $script:compare '7'}|Should -Throw -ExpectedMessage 'EngineMutationRunUnfinished: 7'
    }

    It 'refuses the answer <Text>' -ForEach @(@{Text=''},@{Text='{ broken'},@{Text='[]'},@{Text='{}'},@{Text='{"jobs":{}}'},@{Text='{"jobs":null}'}) {
        $script:pages['7']=$Text
        {& $script:compare '7'}|Should -Throw -ExpectedMessage 'EngineMutationRunInvalid: 7'
    }

    It 'refuses the run identifier <Id> and the repository <Repository> before any request' -ForEach @(
        @{Id='7,';Repository='owner/repository'},@{Id='x7';Repository='owner/repository'},@{Id='7/../8';Repository='owner/repository'}
        @{Id='7';Repository='owner'},@{Id='7';Repository='owner/a/b'},@{Id='7';Repository='owner/a b'}
    ) {
        {Compare-QuietEngineMutationRuns -RunId $Id -Repository $Repository -GitHubCommand $script:command}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Compare-QuietEngineMutationRuns'
        $script:calls.Count|Should -Be 0
    }

    It 'asks the GitHub CLI by default' {
        $script:answer=& $script:page @(,(& $script:batch 4 0 60))
        Mock -ModuleName $script:module.Name Invoke-QuietPullRequestTool {$script:tool=$FilePath+' '+$ArgumentList[3];$script:answer}
        (Compare-QuietEngineMutationRuns -RunId 7 -Repository owner/repository).LongestBatch|Should -Be 4
        $script:tool|Should -BeExactly 'gh repos/owner/repository/actions/runs/7/jobs'
    }
}
