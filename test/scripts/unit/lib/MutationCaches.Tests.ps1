#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'MutationCaches'
    $script:seed=Get-QuietTestSeed
    $script:current='serard-lab-quietcli-script-mutation-'
    # One entry of the listing, as GitHub returns it; a null argument leaves the field out.
    $script:cache={param($Key,$Ref='refs/heads/develop',$Bytes=100,$Created='2026-12-01T10:00:00Z')
        $entry=[ordered]@{id=1}
        if($null -ne $Key){$entry['key']=$Key}
        if($null -ne $Ref){$entry['ref']=$Ref}
        if($null -ne $Bytes){$entry['size_in_bytes']=$Bytes}
        if($null -ne $Created){$entry['created_at']=$Created}
        $entry
    }
    $script:page={param([object[]]$Caches=@())
        ConvertTo-Json -Depth 5 -Compress -InputObject ([ordered]@{total_count=$Caches.Count;actions_caches=@($Caches)})
    }
    # One parsed entry, as ConvertFrom-QuietMutationCacheListing returns it.
    $script:item={param([string]$Target,[long]$Bytes,[int]$Minute=0,[string]$Os='Linux',[string]$Ref='refs/heads/develop',[long]$Run=1,[int]$Attempt=1)
        [pscustomobject]@{Os=$Os;Target=$Target;Run=$Run;Attempt=$Attempt;Ref=$Ref;Bytes=$Bytes;Created=[datetimeoffset]::new(2026,12,1,10,$Minute,0,[timespan]::Zero)}
    }
}

Describe 'ConvertFrom-QuietMutationCacheKey' {
    It 'splits <Key>' -ForEach @(
        @{Key='serard-lab-quietcli-script-mutation-Linux-CiImpact-48991936662-1';Os='Linux';Target='CiImpact';Run=48991936662;Attempt=1}
        @{Key='serard-lab-quietcli-script-mutation-Windows-ScriptMutation-7-12';Os='Windows';Target='ScriptMutation';Run=7;Attempt=12}
        @{Key='serard-lab-quietcli-script-mutation-macOS-Ci.Process-10-999999999';Os='macOS';Target='Ci.Process';Run=10;Attempt=999999999}
        @{Key='serard-lab-quietcli-script-mutation-Linux-Invoke-ScriptsTests-999999999999999999-1';Os='Linux';Target='Invoke-ScriptsTests';Run=999999999999999999;Attempt=1}
        @{Key='serard-lab-quietcli-script-mutation-Linux-Shard-3-20-4';Os='Linux';Target='Shard-3';Run=20;Attempt=4}
        @{Key='Linux-quietcli-script-mutation-PublishWorkspacePullRequest-49000621318-1';Os='Linux';Target='PublishWorkspacePullRequest';Run=49000621318;Attempt=1}
        @{Key='Windows-quietcli-script-mutation-Ci.Process-5-2';Os='Windows';Target='Ci.Process';Run=5;Attempt=2}
        @{Key='Linux-quietcli-script-mutation-serard-lab-quietcli-script-mutation-Linux-A-1-1';Os='Linux';Target='serard-lab-quietcli-script-mutation-Linux-A';Run=1;Attempt=1}
    ) {
        $name=ConvertFrom-QuietMutationCacheKey -Key $Key
        $name.Os|Should -BeExactly $Os
        $name.Target|Should -BeExactly $Target
        $name.Run|Should -Be $Run
        $name.Run|Should -BeOfType ([long])
        $name.Attempt|Should -Be $Attempt
        $name.Attempt|Should -BeOfType ([int])
        @($name.PSObject.Properties.Name) -join ','|Should -BeExactly 'Os,Target,Run,Attempt'
    }

    It 'gives nothing for <Label>' -ForEach @(
        @{Label='a null key';Key=$null}
        @{Label='an empty key';Key=''}
        @{Label='another cache';Key='serard-lab-quietcli-nuget-Linux-X64-abc'}
        @{Label='the restore prefix';Key='serard-lab-quietcli-script-mutation-Linux-CiImpact-'}
        @{Label='a key without attempt';Key='serard-lab-quietcli-script-mutation-Linux-CiImpact-48991936662'}
        @{Label='a key without target';Key='serard-lab-quietcli-script-mutation-Linux-48991936662-1'}
        @{Label='an empty target';Key='serard-lab-quietcli-script-mutation-Linux--48991936662-1'}
        @{Label='an empty operating system';Key='serard-lab-quietcli-script-mutation--CiImpact-48991936662-1'}
        @{Label='a numeric operating system';Key='serard-lab-quietcli-script-mutation-L1nux-48991936662-1'}
        @{Label='a run with a leading zero';Key='serard-lab-quietcli-script-mutation-Linux-CiImpact-048991936662-1'}
        @{Label='a run of zero';Key='serard-lab-quietcli-script-mutation-Linux-CiImpact-0-1'}
        @{Label='a run of nineteen digits';Key='Linux-quietcli-script-mutation-1234567890123456789-1'}
        @{Label='an attempt of zero';Key='serard-lab-quietcli-script-mutation-Linux-CiImpact-48991936662-0'}
        @{Label='an attempt with a leading zero';Key='serard-lab-quietcli-script-mutation-Linux-CiImpact-48991936662-01'}
        @{Label='an attempt of ten digits';Key='Linux-quietcli-script-mutation-1-1234567890'}
        @{Label='a trailing line feed';Key="serard-lab-quietcli-script-mutation-Linux-CiImpact-48991936662-1`n"}
        @{Label='a trailing suffix';Key='serard-lab-quietcli-script-mutation-Linux-CiImpact-48991936662-1-lookup'}
        @{Label='a leading text';Key='x-serard-lab-quietcli-script-mutation-Linux-CiImpact-48991936662-1'}
        @{Label='a leading text before the legacy form';Key='x-Linux-quietcli-script-mutation-CiImpact-48991936662-1'}
        @{Label='an upper-case prefix';Key='Serard-Lab-QuietCli-Script-Mutation-Linux-CiImpact-48991936662-1'}
        @{Label='an upper-case legacy prefix';Key='Linux-QuietCli-Script-Mutation-CiImpact-48991936662-1'}
        @{Label='the script analysis cache';Key='serard-lab-quietcli-script-analysis-Linux-48991936662-1'}
        @{Label='a legacy key without operating system';Key='-quietcli-script-mutation-CiImpact-48991936662-1'}
        @{Label='a legacy key without target';Key='Linux-quietcli-script-mutation--48991936662-1'}
    ) {
        ConvertFrom-QuietMutationCacheKey -Key $Key|Should -BeNullOrEmpty
    }

    It 'reads back every key built from its parts, in both forms' {
        $null=Invoke-QuietProperty -Name 'mutation-cache-key-roundtrip' -Seed $script:seed -Count 200 -Generator {param($random)
            $target=(New-QuietRandomString $random)+(Get-QuietRandomItem $random @('','-x','.y','-7','-1-2'))
            [pscustomobject]@{Os=(Get-QuietRandomItem $random @('Linux','Windows','macOS'));Target='T'+$target;Run=[long]$random.Next(1,[int]::MaxValue)*$random.Next(1,1000);Attempt=$random.Next(1,50)}
        } -Property {param($case)
            foreach($key in @(($script:current+$case.Os+'-'+$case.Target+'-'+$case.Run+'-'+$case.Attempt),($case.Os+'-quietcli-script-mutation-'+$case.Target+'-'+$case.Run+'-'+$case.Attempt))){
                $name=ConvertFrom-QuietMutationCacheKey -Key $key
                if(!$name -or $name.Os -cne $case.Os -or $name.Target -cne $case.Target -or $name.Run -ne $case.Run -or $name.Attempt -ne $case.Attempt){throw "lost $key"}
            }
        }
    }

    It 'never throws, and names only keys that rebuild exactly' {
        $null=Invoke-QuietProperty -Name 'mutation-cache-key-fuzz' -Seed $script:seed -Count 300 -Generator {param($random)
            $parts=@('serard-lab-quietcli-script-mutation-','Linux','-quietcli-script-mutation-','-','1','0','A','.',"`n",' ','48991936662','-1',(New-QuietFuzzPath $random 2))
            -join @(1..$random.Next(1,8)|ForEach-Object {Get-QuietRandomItem $random $parts})
        } -Property {param($case)
            $name=ConvertFrom-QuietMutationCacheKey -Key $case
            if(!$name){return}
            $tail=$name.Target+'-'+$name.Run+'-'+$name.Attempt
            if($case -cnotin @(($script:current+$name.Os+'-'+$tail),($name.Os+'-quietcli-script-mutation-'+$tail))){throw 'a named key does not rebuild'}
        }
    }
}

Describe 'ConvertFrom-QuietMutationCacheListing' {
    It 'lists the mutation entries of one page, in order, and skips the other caches' {
        $json=& $script:page @(
            (& $script:cache 'serard-lab-quietcli-script-mutation-Linux-CiImpact-200-2' 'refs/pull/7/merge' 34694 '2026-12-12T17:10:40.766547Z')
            (& $script:cache 'serard-lab-quietcli-nuget-Linux-X64-abc' 'refs/heads/develop' 469000000 '2026-12-01T10:00:00Z')
            (& $script:cache 'Windows-quietcli-script-mutation-Ci.Process-100-1' 'refs/heads/develop' 0 '2026-12-11T01:02:03Z')
        )
        $entries=@(ConvertFrom-QuietMutationCacheListing -Json $json)
        $entries.Count|Should -Be 2
        @($entries[0].PSObject.Properties.Name) -join ','|Should -BeExactly 'Os,Target,Run,Attempt,Ref,Bytes,Created'
        $entries[0].Os|Should -BeExactly 'Linux'
        $entries[0].Target|Should -BeExactly 'CiImpact'
        $entries[0].Run|Should -Be 200
        $entries[0].Attempt|Should -Be 2
        $entries[0].Ref|Should -BeExactly 'refs/pull/7/merge'
        $entries[0].Bytes|Should -Be 34694
        $entries[0].Bytes|Should -BeOfType ([long])
        $entries[0].Created|Should -BeOfType ([datetimeoffset])
        $entries[0].Created.UtcTicks|Should -Be ([datetimeoffset]::new(2026,12,12,17,10,40,[timespan]::Zero).UtcTicks+7665470)
        $entries[0].Created.Offset|Should -Be ([timespan]::Zero)
        $entries[1].Os|Should -BeExactly 'Windows'
        $entries[1].Target|Should -BeExactly 'Ci.Process'
        $entries[1].Run|Should -Be 100
        $entries[1].Attempt|Should -Be 1
        $entries[1].Ref|Should -BeExactly 'refs/heads/develop'
        $entries[1].Bytes|Should -Be 0
        $entries[1].Created.UtcTicks|Should -Be ([datetimeoffset]::new(2026,12,11,1,2,3,[timespan]::Zero).UtcTicks)
    }

    It 'reads an array of pages like one page' {
        $first=& $script:cache 'serard-lab-quietcli-script-mutation-Linux-A-1-1'
        $second=& $script:cache 'serard-lab-quietcli-script-mutation-Linux-B-2-1'
        $third=& $script:cache 'serard-lab-quietcli-script-mutation-Linux-C-3-1'
        $pages='['+(& $script:page @($first,$second))+','+(& $script:page @())+','+(& $script:page @($third))+']'
        @(ConvertFrom-QuietMutationCacheListing -Json $pages).Target -join ','|Should -BeExactly 'A,B,C'
        @(ConvertFrom-QuietMutationCacheListing -Json (& $script:page @($first,$second,$third))).Target -join ','|Should -BeExactly 'A,B,C'
    }

    It 'lists nothing for <Label>' -ForEach @(
        @{Label='no page';Json='[]'}
        @{Label='an empty page';Json='{"total_count":0,"actions_caches":[]}'}
        @{Label='other caches only';Json='{"actions_caches":[{"key":"serard-lab-quietcli-nuget-Linux-X64-abc"},{"key":""}]}'}
    ) {
        @(ConvertFrom-QuietMutationCacheListing -Json $Json).Count|Should -Be 0
    }

    It 'accepts a creation time written as <Created>' -ForEach @(
        @{Created='2026-12-01T10:00:00Z';Ticks=0}
        @{Created='2026-12-01T10:00:00.5Z';Ticks=5000000}
        @{Created='2026-12-01T10:00:00.0000001Z';Ticks=1}
    ) {
        $entries=@(ConvertFrom-QuietMutationCacheListing -Json (& $script:page @(,(& $script:cache 'serard-lab-quietcli-script-mutation-Linux-A-1-1' 'r' 1 $Created))))
        $entries[0].Created.UtcTicks|Should -Be ([datetimeoffset]::new(2026,12,1,10,0,0,[timespan]::Zero).UtcTicks+$Ticks)
    }

    It 'rejects a listing that is <Label>' -ForEach @(
        @{Label='empty';Json=''}
        @{Label='blank';Json="  `n"}
        @{Label='truncated';Json='{"actions_caches":['}
        @{Label='not JSON';Json='actions_caches'}
        @{Label='nested deeper than a listing';Json='{"actions_caches":[{"a":{"b":{"c":{"d":{"e":{"f":{"g":{"h":1}}}}}}}}]}'}
        @{Label='nested one level past the limit';Json='{"actions_caches":[{"key":"other","a":{"b":{"c":{"d":{"e":{"f":{"g":1}}}}}}}]}'}
    ) {
        {ConvertFrom-QuietMutationCacheListing -Json $Json}|Should -Throw -ExpectedMessage 'MutationCacheListingInvalid: json'
    }

    It 'reads a listing nested up to the limit' {
        # Five objects below the entry, itself three levels down: the deepest listing the parser depth of 8 accepts.
        $json='{"actions_caches":[{"key":"other","a":{"b":{"c":{"d":{"e":{"f":1}}}}}}]}'
        @(ConvertFrom-QuietMutationCacheListing -Json $json).Count|Should -Be 0
    }

    It 'rejects a page that is <Label>' -ForEach @(
        @{Label='null';Json='null'}
        @{Label='a number';Json='5'}
        @{Label='a string';Json='"actions_caches"'}
        @{Label='a nested array';Json='[[]]'}
        @{Label='an object without caches';Json='{"total_count":0}'}
        @{Label='an object with null caches';Json='{"actions_caches":null}'}
        @{Label='an object with one cache outside an array';Json='{"actions_caches":{"key":"serard-lab-quietcli-script-mutation-Linux-A-1-1"}}'}
        @{Label='an object with text caches';Json='{"actions_caches":"none"}'}
        @{Label='valid, followed by a number';Json='[{"actions_caches":[]},7]'}
    ) {
        {ConvertFrom-QuietMutationCacheListing -Json $Json}|Should -Throw -ExpectedMessage 'MutationCacheListingInvalid: page'
    }

    It 'rejects an entry <Label>' -ForEach @(
        @{Label='that is a number';Entry=5}
        @{Label='that is null';Entry=$null}
        @{Label='without key';Entry=@{ref='r';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='with a numeric key';Entry=@{key=12;ref='r';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='with a null key';Entry=@{key=$null;ref='r';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
        @{Label='with a list key';Entry=@{key=@('serard-lab-quietcli-script-mutation-Linux-A-1-1');ref='r';size_in_bytes=1;created_at='2026-12-01T10:00:00Z'}}
    ) {
        $json=ConvertTo-Json -Depth 5 -Compress -InputObject @{actions_caches=@(,$Entry)}
        {ConvertFrom-QuietMutationCacheListing -Json $json}|Should -Throw -ExpectedMessage 'MutationCacheListingInvalid: entry'
    }

    It 'rejects a mutation entry <Label>' -ForEach @(
        @{Label='without ref';Ref=$null;Bytes=1;Created='2026-12-01T10:00:00Z'}
        @{Label='with an empty ref';Ref='';Bytes=1;Created='2026-12-01T10:00:00Z'}
        @{Label='with a numeric ref';Ref=7;Bytes=1;Created='2026-12-01T10:00:00Z'}
        @{Label='without size';Ref='r';Bytes=$null;Created='2026-12-01T10:00:00Z'}
        @{Label='with a negative size';Ref='r';Bytes=-1;Created='2026-12-01T10:00:00Z'}
        @{Label='with a text size';Ref='r';Bytes='100';Created='2026-12-01T10:00:00Z'}
        @{Label='with a fractional size';Ref='r';Bytes=1.5;Created='2026-12-01T10:00:00Z'}
        @{Label='with a size past 64 bits';Ref='r';Bytes=[bigint]::Parse('99999999999999999999');Created='2026-12-01T10:00:00Z'}
        @{Label='without creation time';Ref='r';Bytes=1;Created=$null}
        @{Label='with a numeric creation time';Ref='r';Bytes=1;Created=20261201}
        @{Label='with a creation time without zone';Ref='r';Bytes=1;Created='2026-12-01T10:00:00'}
        @{Label='with a creation time in an offset';Ref='r';Bytes=1;Created='2026-12-01T10:00:00+00:00'}
        @{Label='with a creation date only';Ref='r';Bytes=1;Created='2026-12-01'}
        @{Label='with a space before the time';Ref='r';Bytes=1;Created='2026-12-01 10:00:00Z'}
        @{Label='with a lower-case zone';Ref='r';Bytes=1;Created='2026-12-01T10:00:00z'}
        @{Label='with an empty fraction';Ref='r';Bytes=1;Created='2026-12-01T10:00:00.Z'}
        @{Label='with eight fraction digits';Ref='r';Bytes=1;Created='2026-12-01T10:00:00.12345678Z'}
        @{Label='with a line feed after the time';Ref='r';Bytes=1;Created="2026-12-01T10:00:00Z`n"}
        @{Label='with text before the time';Ref='r';Bytes=1;Created='at 2026-12-01T10:00:00Z'}
        @{Label='with a month that does not exist';Ref='r';Bytes=1;Created='2026-13-01T10:00:00Z'}
        @{Label='with an hour that does not exist';Ref='r';Bytes=1;Created='2026-12-01T25:00:00Z'}
    ) {
        $json=& $script:page @(,(& $script:cache 'serard-lab-quietcli-script-mutation-Linux-A-1-1' $Ref $Bytes $Created))
        {ConvertFrom-QuietMutationCacheListing -Json $json}|Should -Throw -ExpectedMessage 'MutationCacheListingInvalid: entry'
    }

    It 'does not validate the fields of another cache' {
        $json=& $script:page @((& $script:cache 'serard-lab-quietcli-nuget-Linux-X64-abc' $null -1 'yesterday'),(& $script:cache 'serard-lab-quietcli-script-mutation-Linux-A-1-1'))
        @(ConvertFrom-QuietMutationCacheListing -Json $json).Target|Should -BeExactly 'A'
    }

    It 'keeps every generated mutation entry and nothing else' {
        $null=Invoke-QuietProperty -Name 'mutation-cache-listing-roundtrip' -Seed $script:seed -Count 60 -Generator {param($random)
            $caches=@(1..$random.Next(1,12)|ForEach-Object {
                $mutation=$random.Next(0,3) -gt 0
                $key=if($mutation){(Get-QuietRandomItem $random @($script:current+'Linux-','Windows-quietcli-script-mutation-'))+'T'+(New-QuietRandomString $random)+'-'+$random.Next(1,99999)+'-'+$random.Next(1,9)}else{'serard-lab-quietcli-'+(New-QuietRandomString $random)}
                [pscustomobject]@{Mutation=$mutation;Key=$key;Ref=(Get-QuietRandomItem $random @('refs/heads/develop','refs/pull/7/merge'));Bytes=[long]$random.Next(0,100000);Second=$random.Next(0,60)}
            })
            [pscustomobject]@{Caches=[object[]]$caches;Split=$random.Next(0,$caches.Count+1)}
        } -Property {param($case)
            $rows=@($case.Caches|ForEach-Object {& $script:cache $_.Key $_.Ref $_.Bytes ('2026-12-01T10:00:{0:00}Z' -f $_.Second)})
            $first=@($rows|Select-Object -First $case.Split);$rest=@($rows|Select-Object -Skip $case.Split)
            $entries=@(ConvertFrom-QuietMutationCacheListing -Json ('['+(& $script:page $first)+','+(& $script:page $rest)+']'))
            $expected=@($case.Caches|Where-Object Mutation)
            if($entries.Count -ne $expected.Count){throw 'entry count differs'}
            for($index=0;$index -lt $expected.Count;$index++){
                $name=ConvertFrom-QuietMutationCacheKey -Key $expected[$index].Key
                if($entries[$index].Target -cne $name.Target -or $entries[$index].Os -cne $name.Os -or $entries[$index].Run -ne $name.Run -or $entries[$index].Ref -cne $expected[$index].Ref -or $entries[$index].Bytes -ne $expected[$index].Bytes -or $entries[$index].Created.Second -ne $expected[$index].Second){throw "entry $index differs"}
            }
        }
    }
}

Describe 'Read-QuietMutationCacheListing' {
    It 'lists the entries of a saved listing' {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'listing.json')) ('['+(& $script:page @(,(& $script:cache 'serard-lab-quietcli-script-mutation-Linux-A-1-1' 'r' 42)))+"]`n")
        $entries=@(Read-QuietMutationCacheListing -Path $path)
        $entries.Count|Should -Be 1
        $entries[0].Target|Should -BeExactly 'A'
        $entries[0].Bytes|Should -Be 42
    }

    It 'rejects a missing file and a directory' {
        {Read-QuietMutationCacheListing -Path ([IO.Path]::Combine($TestDrive,'absent.json'))}|Should -Throw -ExpectedMessage 'MutationCacheListingMissing'
        {Read-QuietMutationCacheListing -Path $TestDrive}|Should -Throw -ExpectedMessage 'MutationCacheListingMissing'
    }

    It 'reads a listing of exactly 16 MiB and rejects one byte more' {
        $json=& $script:page @(,(& $script:cache 'serard-lab-quietcli-script-mutation-Linux-A-1-1'))
        $limit=[IO.Path]::Combine($TestDrive,'limit.json')
        [IO.File]::WriteAllText($limit,$json+(' '*(16777216-$json.Length)),[Text.UTF8Encoding]::new($false))
        [IO.FileInfo]::new($limit).Length|Should -Be 16777216
        @(Read-QuietMutationCacheListing -Path $limit).Target|Should -BeExactly 'A'
        $over=[IO.Path]::Combine($TestDrive,'over.json')
        [IO.File]::WriteAllText($over,$json+(' '*(16777217-$json.Length)),[Text.UTF8Encoding]::new($false))
        {Read-QuietMutationCacheListing -Path $over}|Should -Throw -ExpectedMessage 'MutationCacheListingInvalid: file'
    }

    It 'reads text outside ASCII as UTF-8' {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'accent.json')) (& $script:page @(,(& $script:cache 'serard-lab-quietcli-script-mutation-Linux-A-1-1' ('refs/heads/'+[char]0xE9+[char]0x4E2D))))
        @(Read-QuietMutationCacheListing -Path $path).Ref|Should -BeExactly ('refs/heads/'+[char]0xE9+[char]0x4E2D)
    }

    It 'rejects bytes that are not UTF-8' {
        $path=[IO.Path]::Combine($TestDrive,'latin.json')
        [IO.File]::WriteAllBytes($path,[byte[]]@(0x7B,0x22,0xE9,0x22,0x3A,0x31,0x7D))
        {Read-QuietMutationCacheListing -Path $path}|Should -Throw -ExpectedMessage 'MutationCacheListingInvalid: encoding'
    }

    It 'reports the content error of a readable file' {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'page.json')) '{"total_count":0}'
        {Read-QuietMutationCacheListing -Path $path}|Should -Throw -ExpectedMessage 'MutationCacheListingInvalid: page'
    }
}

Describe 'Measure-QuietMutationCaches' {
    It 'measures nothing as zeros' {
        $report=Measure-QuietMutationCaches
        @($report.PSObject.Properties.Name) -join ','|Should -BeExactly 'Entries,Groups,SameSizeAsPrevious,DistinctSizes,Bytes,Targets'
        $report.Entries|Should -Be 0
        $report.Groups|Should -Be 0
        $report.SameSizeAsPrevious|Should -Be 0
        $report.DistinctSizes|Should -Be 0
        $report.Bytes|Should -Be 0
        $report.Bytes|Should -BeOfType ([long])
        ,$report.Targets|Should -BeOfType ([array])
        $report.Targets.Count|Should -Be 0
        (Measure-QuietMutationCaches -Entry @()).Entries|Should -Be 0
    }

    It 'compares each cache with the one created before it, whatever the listing order' {
        # Created in the order 10, 10, 20, 10: one cache repeats the size of the previous one.
        $entries=@((& $script:item 'A' 10 3),(& $script:item 'A' 20 2),(& $script:item 'A' 10 0),(& $script:item 'A' 10 1))
        $report=Measure-QuietMutationCaches -Entry $entries
        $report.Entries|Should -Be 4
        $report.Groups|Should -Be 1
        $report.SameSizeAsPrevious|Should -Be 1
        $report.DistinctSizes|Should -Be 2
        $report.Bytes|Should -Be 50
        $row=$report.Targets[0]
        @($row.PSObject.Properties.Name) -join ','|Should -BeExactly 'Target,Os,Ref,Entries,SameSizeAsPrevious,DistinctSizes,Bytes,LastBytes,LastCreated'
        $row.Target|Should -BeExactly 'A'
        $row.Os|Should -BeExactly 'Linux'
        $row.Ref|Should -BeExactly 'refs/heads/develop'
        $row.Entries|Should -Be 4
        $row.SameSizeAsPrevious|Should -Be 1
        $row.DistinctSizes|Should -Be 2
        $row.Bytes|Should -Be 50
        $row.Bytes|Should -BeOfType ([long])
        $row.LastBytes|Should -Be 10
        $row.LastCreated|Should -Be ([datetimeoffset]::new(2026,12,1,10,3,0,[timespan]::Zero))
    }

    It 'reports the last cache of a group, not the largest or the first listed' {
        $report=Measure-QuietMutationCaches -Entry @((& $script:item 'A' 30 1),(& $script:item 'A' 7 2),(& $script:item 'A' 20 0))
        $report.Targets[0].LastBytes|Should -Be 7
        $report.Targets[0].LastCreated.Minute|Should -Be 2
        $report.Targets[0].SameSizeAsPrevious|Should -Be 0
        $report.Targets[0].DistinctSizes|Should -Be 3
    }

    It 'counts every repetition of a constant size' {
        $report=Measure-QuietMutationCaches -Entry @(0..4|ForEach-Object {& $script:item 'A' 10 $_})
        $report.SameSizeAsPrevious|Should -Be 4
        $report.DistinctSizes|Should -Be 1
    }

    It 'never counts the first cache of a group, even an empty one' {
        $report=Measure-QuietMutationCaches -Entry @((& $script:item 'A' 0 0),(& $script:item 'B' 0 0),(& $script:item 'B' 0 1))
        @($report.Targets|ForEach-Object {$_.Target+'='+$_.SameSizeAsPrevious}) -join ','|Should -BeExactly 'B=1,A=0'
        $report.SameSizeAsPrevious|Should -Be 1
    }

    It 'counts a single cache as one size and no repetition' {
        $report=Measure-QuietMutationCaches -Entry @(,(& $script:item 'A' 10))
        $report.Entries|Should -Be 1
        $report.SameSizeAsPrevious|Should -Be 0
        $report.DistinctSizes|Should -Be 1
        $report.Targets[0].LastBytes|Should -Be 10
        $report.Targets[0].Bytes|Should -Be 10
    }

    It 'orders caches created at the same time by run, then by attempt' {
        # By run 1, 2, 3 the sizes are 10, 20, 10: no repetition. Any other order has one.
        $byRun=@((& $script:item 'A' 10 0 'Linux' 'r' 1 1),(& $script:item 'A' 10 0 'Linux' 'r' 3 1),(& $script:item 'A' 20 0 'Linux' 'r' 2 1))
        (Measure-QuietMutationCaches -Entry $byRun).SameSizeAsPrevious|Should -Be 0
        $byAttempt=@((& $script:item 'A' 10 0 'Linux' 'r' 5 1),(& $script:item 'A' 10 0 'Linux' 'r' 5 3),(& $script:item 'A' 20 0 'Linux' 'r' 5 2))
        (Measure-QuietMutationCaches -Entry $byAttempt).SameSizeAsPrevious|Should -Be 0
        # The creation time comes first: a later run saved earlier stays earlier.
        $byTime=@((& $script:item 'A' 10 0 'Linux' 'r' 9 9),(& $script:item 'A' 20 1 'Linux' 'r' 1 1),(& $script:item 'A' 10 2 'Linux' 'r' 5 5))
        (Measure-QuietMutationCaches -Entry $byTime).SameSizeAsPrevious|Should -Be 0
        # The run comes before the attempt.
        $runFirst=@((& $script:item 'A' 10 0 'Linux' 'r' 1 9),(& $script:item 'A' 10 0 'Linux' 'r' 3 1),(& $script:item 'A' 20 0 'Linux' 'r' 2 5))
        (Measure-QuietMutationCaches -Entry $runFirst).SameSizeAsPrevious|Should -Be 0
    }

    It 'separates targets, operating systems and refs, with exact case' {
        $entries=@(
            (& $script:item 'A' 10 0),(& $script:item 'A' 10 1)
            (& $script:item 'a' 10 2)
            (& $script:item 'A' 10 3 'Windows')
            (& $script:item 'A' 10 4 'Linux' 'refs/pull/7/merge')
            (& $script:item 'A' 10 5 'linux')
            (& $script:item 'A' 10 6 'Linux' 'refs/heads/Develop')
        )
        $report=Measure-QuietMutationCaches -Entry $entries
        $report.Entries|Should -Be 7
        $report.Groups|Should -Be 6
        $report.SameSizeAsPrevious|Should -Be 1
        $report.DistinctSizes|Should -Be 6
        $report.Bytes|Should -Be 70
        # The largest group first, then ordinal order of target, operating system and ref.
        @($report.Targets|ForEach-Object {$_.Target+'|'+$_.Os+'|'+$_.Ref+'|'+$_.Entries}) -join ';'|Should -BeExactly 'A|Linux|refs/heads/develop|2;A|Linux|refs/heads/Develop|1;A|Linux|refs/pull/7/merge|1;A|Windows|refs/heads/develop|1;A|linux|refs/heads/develop|1;a|Linux|refs/heads/develop|1'
    }

    It 'does not merge names that only join to the same text' {
        $entries=@((& $script:item 'Ab' 10 0 'Linux'),(& $script:item 'A' 10 1 'bLinux'),(& $script:item 'A' 10 2 'b' 'Linuxrefs/heads/develop'))
        (Measure-QuietMutationCaches -Entry $entries).Groups|Should -Be 3
    }

    It 'joins the names of a group with line feeds only, so the control character <Code> inside a name merges nothing' -ForEach @(@{Code=0},@{Code=9},@{Code=11}) {
        $inside=[string][char]$Code
        $targets=@((& $script:item ('A'+$inside+'b') 10 0 'Linux'),(& $script:item 'A' 10 1 ('b'+$inside+'Linux')))
        (Measure-QuietMutationCaches -Entry $targets).Groups|Should -Be 2
        $refs=@((& $script:item 'A' 10 0 ('Linux'+$inside+'b') 'r'),(& $script:item 'A' 10 1 'Linux' ('b'+$inside+'r')))
        (Measure-QuietMutationCaches -Entry $refs).Groups|Should -Be 2
    }

    It 'names a group after its target, operating system and ref' {
        $report=Measure-QuietMutationCaches -Entry @((& $script:item 'A' 10 0 'Windows' 'refs/pull/7/merge'),(& $script:item 'A' 20 1 'Windows' 'refs/pull/7/merge'))
        $report.Targets[0].Target,$report.Targets[0].Os,$report.Targets[0].Ref|Should -BeExactly @('A','Windows','refs/pull/7/merge')
    }

    It 'lists the largest groups first and keeps the totals of every group' {
        $entries=@(
            (& $script:item 'Small' 1 0)
            (& $script:item 'Large' 5 0),(& $script:item 'Large' 5 1),(& $script:item 'Large' 6 2)
            (& $script:item 'Medium' 2 0),(& $script:item 'Medium' 2 1)
        )
        $all=Measure-QuietMutationCaches -Entry $entries
        $all.Targets.Target -join ','|Should -BeExactly 'Large,Medium,Small'
        $top=Measure-QuietMutationCaches -Entry $entries -Top 2
        $top.Targets.Target -join ','|Should -BeExactly 'Large,Medium'
        $one=Measure-QuietMutationCaches -Entry $entries -Top 1
        ,$one.Targets|Should -BeOfType ([array])
        $one.Targets.Count|Should -Be 1
        $one.Targets[0].Target|Should -BeExactly 'Large'
        foreach($report in $all,$top,$one){
            $report.Entries|Should -Be 6
            $report.Groups|Should -Be 3
            $report.SameSizeAsPrevious|Should -Be 2
            $report.DistinctSizes|Should -Be 4
            $report.Bytes|Should -Be 21
        }
    }

    It 'lists ten groups by default' {
        $entries=@(1..12|ForEach-Object {& $script:item ('T{0:00}' -f $_) 1})
        $report=Measure-QuietMutationCaches -Entry $entries
        $report.Groups|Should -Be 12
        $report.Targets.Target -join ','|Should -BeExactly 'T01,T02,T03,T04,T05,T06,T07,T08,T09,T10'
        (Measure-QuietMutationCaches -Entry $entries -Top 100000).Targets.Count|Should -Be 12
    }

    It 'rejects a list of <Top> groups' -ForEach @(@{Top=0},@{Top=-1},@{Top=100001}) {
        {Measure-QuietMutationCaches -Entry @() -Top $Top}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Measure-QuietMutationCaches'
    }

    It 'sums sizes past 32 bits' {
        $report=Measure-QuietMutationCaches -Entry @((& $script:item 'A' 3000000000 0),(& $script:item 'A' 3000000000 1),(& $script:item 'B' 3000000000 0))
        $report.Bytes|Should -Be 9000000000
        $report.Targets[0].Bytes|Should -Be 6000000000
    }

    It 'gives the same report for any listing order, with totals that add up' {
        $null=Invoke-QuietProperty -Name 'mutation-cache-measure-order' -Seed $script:seed -Count 80 -Generator {param($random)
            $entries=@(1..$random.Next(1,25)|ForEach-Object {
                [pscustomobject]@{Target=(Get-QuietRandomItem $random @('A','B','a','Ci.Process'));Os=(Get-QuietRandomItem $random @('Linux','Windows'));Ref=(Get-QuietRandomItem $random @('refs/heads/develop','refs/pull/7/merge'));Bytes=[long]$random.Next(1,4);Minute=$random.Next(0,6);Run=[long]$_}
            })
            [pscustomobject]@{Entries=[object[]]$entries;ShuffleSeed=$random.Next()}
        } -Property {param($case)
            $entries=@($case.Entries|ForEach-Object {& $script:item $_.Target $_.Bytes $_.Minute $_.Os $_.Ref $_.Run 1})
            $report=Measure-QuietMutationCaches -Entry $entries -Top 100
            $shuffled=Measure-QuietMutationCaches -Entry ([object[]](Get-QuietShuffle ([Random]::new($case.ShuffleSeed)) $entries)) -Top 100
            if((ConvertTo-Json $report -Depth 4 -Compress) -cne (ConvertTo-Json $shuffled -Depth 4 -Compress)){throw 'the listing order changed the report'}
            if($report.Entries -ne $entries.Count -or ($report.Targets.Entries|Measure-Object -Sum).Sum -ne $entries.Count){throw 'entries do not add up'}
            if($report.Bytes -ne ($entries.Bytes|Measure-Object -Sum).Sum -or ($report.Targets.Bytes|Measure-Object -Sum).Sum -ne $report.Bytes){throw 'bytes do not add up'}
            if($report.Groups -ne $report.Targets.Count -or $report.Groups -ne @($entries|ForEach-Object {$_.Target+'|'+$_.Os+'|'+$_.Ref}|Sort-Object -Unique -CaseSensitive).Count){throw 'groups differ'}
            foreach($row in $report.Targets){
                if($row.SameSizeAsPrevious+$row.DistinctSizes -gt $row.Entries -and $row.DistinctSizes -gt 1 -and $row.SameSizeAsPrevious -gt $row.Entries-$row.DistinctSizes){throw 'more repetitions than the sizes allow'}
                if($row.SameSizeAsPrevious -gt $row.Entries-1 -or $row.DistinctSizes -lt 1 -or $row.DistinctSizes -gt $row.Entries){throw 'a count is out of range'}
            }
            for($index=1;$index -lt $report.Targets.Count;$index++){if($report.Targets[$index].Entries -gt $report.Targets[$index-1].Entries){throw 'groups are not ranked'}}
        }
    }
}
