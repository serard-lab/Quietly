#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'ReportStreaming'
    $script:append={param([string]$Path,[byte[]]$Bytes) $stream=[IO.File]::Open($Path,[IO.FileMode]::Append);try{$stream.Write($Bytes,0,$Bytes.Length)}finally{$stream.Dispose()}}
    $script:utf8={param([string]$Text) ,[Text.Encoding]::UTF8.GetBytes($Text)}
}

Describe 'New-QuietReportStream and Read-QuietReportStream' {
    BeforeEach {
        $path=[IO.Path]::Combine($TestDrive,'log-'+[guid]::NewGuid().ToString('N')+'.log')
        $state=New-QuietReportStream -Path $path
    }

    It 'starts at the beginning of the file with empty counters' {
        $state.Path|Should -BeExactly $path
        $state.Position|Should -Be 0
        $state.TotalLines|Should -Be 0
        $state.Lines.Count|Should -Be 0
    }

    It 'returns nothing for a file that does not exist yet' {
        # The lines come back as one array object, so a caller's assignment never collapses an empty or single-line read.
        $lines=Read-QuietReportStream -State $state
        ,$lines|Should -BeOfType [object[]]
        $lines.Count|Should -Be 0
    }

    It 'delivers each complete line once and keeps the incomplete one pending' {
        & $script:append $path (& $script:utf8 "one`r`ntwo`nthr")
        $lines=Read-QuietReportStream -State $state;$lines|Should -Be @('one','two')
        (Read-QuietReportStream -State $state).Count|Should -Be 0
        & $script:append $path (& $script:utf8 "ee`n")
        $lines=Read-QuietReportStream -State $state;$lines|Should -Be @('three')
        $state.TotalLines|Should -Be 3
        $state.TotalBytes|Should -Be 15
    }

    It 'decodes a character split across two reads' {
        $bytes=& $script:utf8 "é€`n"
        & $script:append $path ([byte[]]$bytes[0..2])
        (Read-QuietReportStream -State $state).Count|Should -Be 0
        & $script:append $path ([byte[]]$bytes[3..($bytes.Length-1)])
        $lines=Read-QuietReportStream -State $state;$lines|Should -Be @('é€')
    }

    It 'keeps only the last <Max> lines of a burst' -ForEach @(@{Max=1},@{Max=3}) {
        & $script:append $path (& $script:utf8 (((1..10|ForEach-Object {"line $_"}) -join "`n")+"`n"))
        $lines=Read-QuietReportStream -State $state -MaxLines $Max
        $lines.Count|Should -Be $Max
        $lines[-1]|Should -BeExactly 'line 10'
        $state.Lines.Count|Should -Be $Max
        $state.TotalLines|Should -Be 10
    }

    It 'truncates a long line and bounds a long pending fragment' {
        & $script:append $path (& $script:utf8 (('a'*3000)+"`n"+('b'*5000)))
        $line=(Read-QuietReportStream -State $state)[0]
        $line.Length|Should -Be 2049
        $line|Should -BeLike '*…'
        $state.Pending.Length|Should -Be 2048
    }

    It 'keeps a space before the line ending, a line of 2,048 characters whole and the first 2,048 characters of a longer one' {
        $exact='s'+('a'*2046)+'e';$long='S'+('b'*2047)+'E'
        & $script:append $path (& $script:utf8 "spaced `r`n$exact`n$long`n")
        $lines=Read-QuietReportStream -State $state
        $lines.Count|Should -Be 3
        $lines[0]|Should -BeExactly 'spaced '
        $lines[1]|Should -BeExactly $exact
        $lines[2]|Should -BeExactly ('S'+('b'*2047)+[char]0x2026)
    }

    It 'keeps the last 2,048 characters of a longer pending fragment' {
        & $script:append $path (& $script:utf8 ('xS'+('b'*2046)+'E'))
        $null=Read-QuietReportStream -State $state
        $state.Pending|Should -BeExactly ('S'+('b'*2046)+'E')
    }

    It 'keeps 8 lines when the caller gives no limit' {
        & $script:append $path (& $script:utf8 (((1..10|ForEach-Object {"line $_"}) -join "`n")+"`n"))
        $lines=Read-QuietReportStream -State $state
        $lines.Count|Should -Be 8
        $lines[0]|Should -BeExactly 'line 3'
    }

    It 'reads 64 KiB of a larger file per call' {
        & $script:append $path (& $script:utf8 (('a'*70000)+"`n"))
        (Read-QuietReportStream -State $state).Count|Should -Be 0
        $state.Position|Should -Be 65536
        $state.TotalBytes|Should -Be 65536
        (Read-QuietReportStream -State $state).Count|Should -Be 1
        $state.TotalBytes|Should -Be 70001
    }

    It 'restarts from the beginning when the file was truncated' {
        & $script:append $path (& $script:utf8 "old line`nold tail")
        $null=Read-QuietReportStream -State $state
        [IO.File]::WriteAllText($path,"new`n")
        $lines=Read-QuietReportStream -State $state;$lines|Should -Be @('new')
    }

    It 'reads a file the writer still holds open' {
        $writer=[IO.FileStream]::new($path,[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite)
        try{
            $bytes=& $script:utf8 "live`n";$writer.Write($bytes,0,$bytes.Length);$writer.Flush()
            $lines=Read-QuietReportStream -State $state;$lines|Should -Be @('live')
        }finally{$writer.Dispose()}
    }

    It 'rejects invalid UTF-8 instead of guessing' {
        & $script:append $path ([byte[]](0x61,0xFF,0x0A))
        {Read-QuietReportStream -State $state}|Should -Throw
    }

    It 'bounds MaxLines between 1 and 100' {
        {Read-QuietReportStream -State $state -MaxLines 0}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Read-QuietReportStream'
        {Read-QuietReportStream -State $state -MaxLines 101}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Read-QuietReportStream'
        & $script:append $path (& $script:utf8 (((1..101|ForEach-Object {"line $_"}) -join "`n")+"`n"))
        $lines=Read-QuietReportStream -State $state -MaxLines 100
        $lines.Count|Should -Be 100
        $lines[0]|Should -BeExactly 'line 2'
    }
}

Describe 'Format-QuietReportMarks' {
    It 'colors each mark of a line and resets right after it' {
        $escape=[string][char]27;$check=[string][char]0x2713;$cross=[string][char]0x2717;$skip=[string][char]0x221E
        $expected="[a][$escape[32m$check$escape[0m][t] 1 $escape[32m$check$escape[0m, 2 $escape[31m$cross$escape[0m, 3 $escape[90m$skip$escape[0m"
        $colored=Format-QuietReportMarks -Line "[a][$check][t] 1 $check, 2 $cross, 3 $skip"
        $colored | Should -BeExactly $expected
        # PowerShell compares text by culture, which ignores control characters: only an ordinal comparison sees the escape.
        [string]::Equals($colored,$expected,[StringComparison]::Ordinal) | Should -BeTrue -Because 'a terminal reads the exact escape character'
    }

    It 'returns a line without a mark unchanged' {
        Format-QuietReportMarks -Line '[a][?][t] plain' | Should -BeExactly '[a][?][t] plain'
        Format-QuietReportMarks -Line '' | Should -BeExactly ''
    }
}

Describe 'Format-QuietTestCaseFailure' {
    It 'joins the cross, the case name and the message' {
        Format-QuietTestCaseFailure -Name '[Unit] a case' -Message 'Expected 1, got 2' | Should -BeExactly ([char]0x2717+' [Unit] a case: Expected 1, got 2')
    }

    It 'keeps a message on one line and drops its control characters' {
        $line=Format-QuietTestCaseFailure -Name 'a' -Message "`r`n one`r`n`ttwo$([char]27)[31m three `n"
        [string]::Equals($line,[char]0x2717+' a: one two [31m three',[StringComparison]::Ordinal) | Should -BeTrue -Because $line
    }

    It 'says that a failure has no message: <Label>' -ForEach @(@{Label='null';Message=$null},@{Label='empty';Message=''},@{Label='blank';Message=" `n "}) {
        Format-QuietTestCaseFailure -Name 'a' -Message $Message | Should -BeExactly ([char]0x2717+' a: no message')
    }

    It 'keeps 1,000 characters whole and clips a longer message' {
        Format-QuietTestCaseFailure -Name 'a' -Message ('x'*1000) | Should -BeExactly ([char]0x2717+' a: '+'x'*1000)
        Format-QuietTestCaseFailure -Name 'a' -Message ('^'+'x'*1000) | Should -BeExactly ([char]0x2717+' a: ^'+'x'*999+[char]0x2026)
    }
}
