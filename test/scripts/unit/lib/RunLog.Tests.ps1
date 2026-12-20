#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:module=Import-QuietTestLibrary -Name 'RunLog'
    $script:newSink={& $script:module {[MemoryLogSink]::new()}}
}

Describe 'New-RunLogger' {
    BeforeEach {
        $sink=& $script:newSink
    }

    It 'writes formatted lines at or above its level and counts every event' {
        $logger=New-RunLogger -Level Warn -Component 'bench' -NoConsole -ExtraSinks $sink
        $logger.Info('hidden')
        $logger.Warn('careful')
        $logger.Error('broken')
        @($sink.Lines)|Should -HaveCount 2
        # Exact case: the level tag is upper case.
        $sink.Lines[0]|Should -MatchExactly '^\d\d:\d\d:\d\d\.\d{3} \[WARN \] bench: careful$'
        $sink.Lines[1]|Should -MatchExactly '^\d\d:\d\d:\d\d\.\d{3} \[ERROR\] bench: broken$'
        $logger.Get('log.info')|Should -Be 1
        $logger.Get('log.warn')|Should -Be 1
        $logger.Get('log.suppressed')|Should -Be 1
        $logger.Get('never')|Should -Be 0
    }

    It 'writes an event at the level it is given' {
        $logger=New-RunLogger -Level Info -Component 'bench' -NoConsole -ExtraSinks $sink
        $logger.Write('Debug','hidden')
        $logger.Write('Warn','direct')
        @($sink.Lines)|Should -HaveCount 1
        $sink.Lines[0]|Should -MatchExactly '\[WARN \] bench: direct$'
        $logger.Get('log.warn')|Should -Be 1
        $logger.Get('log.suppressed')|Should -Be 1
    }

    It 'shares sinks and counters with child loggers' {
        $logger=New-RunLogger -Level Trace -NoConsole -ExtraSinks $sink
        $child=$logger.Child('cache')
        $child.Trace('t');$child.Debug('d')
        $sink.Lines[0]|Should -MatchExactly '\[TRACE\] run\.cache: t$'
        $logger.Get('log.debug')|Should -Be 1
        $child.Increment('hits');$logger.Add('hits',4)
        $logger.Get('hits')|Should -Be 5
    }

    It 'suppresses everything at Off while still counting' {
        $logger=New-RunLogger -Level Off -NoConsole -ExtraSinks $sink
        $logger.Error('x')
        @($sink.Lines)|Should -HaveCount 0
        $logger.Get('log.suppressed')|Should -Be 1
    }

    It 'times a block, returning its result or rethrowing its failure' {
        $logger=New-RunLogger -NoConsole
        $logger.Time('step',{42})|Should -Be 42
        {$logger.Time('step',{throw 'boom'})}|Should -Throw -ExpectedMessage 'boom'
        $logger.Get('step.count')|Should -Be 2
        $logger.Get('step.ok')|Should -Be 1
        $logger.Get('step.failed')|Should -Be 1
        $logger.Get('step.ms')|Should -BeGreaterOrEqual 0
        # Get answers 0 for a missing counter: the snapshot proves each one was written.
        @($logger.Snapshot().Keys)|Should -Be @('step.count','step.failed','step.ms','step.ok')
    }

    It 'counts a failing sink without failing the caller' {
        $broken=& $script:module {[RunLogSink]::new()}
        {$broken.Write('direct')}|Should -Throw -ExpectedMessage 'RunLogSink.Write'
        $logger=New-RunLogger -NoConsole -ExtraSinks @($broken,$sink)
        $logger.Info('still delivered')
        $logger.Get('log.sinkfailed')|Should -Be 1
        @($sink.Lines)|Should -HaveCount 1
    }

    It 'appends to a log file, creating its directory' {
        $path=[IO.Path]::Combine($TestDrive,'logs-'+[guid]::NewGuid().ToString('N'),'run.log')
        $logger=New-RunLogger -NoConsole -LogPath $path
        $logger.Info("first`r`nline");$logger.Warn('second')
        $text=[IO.File]::ReadAllText($path)
        $text|Should -Not -Match "`r"
        @($text.TrimEnd("`n") -split "`n")|Should -HaveCount 3
        $text|Should -Match '\[WARN \] run: second\n\z'
    }

    It 'writes to standard error by default' {
        $logger=New-RunLogger
        @($logger.Sinks|ForEach-Object {$_.GetType().Name})|Should -Be @('ConsoleLogSink')
        $logger.Level.ToString()|Should -BeExactly 'Info'
        $logger.Component|Should -BeExactly 'run'
        @((New-RunLogger -NoConsole).Sinks)|Should -HaveCount 0
    }

    It 'snapshots counters sorted by name' {
        $logger=New-RunLogger -NoConsole
        $logger.Add('zeta',2);$logger.Add('alpha',1)
        $snapshot=$logger.Snapshot()
        @($snapshot.Keys)|Should -Be @('alpha','zeta')
        $logger.Add('alpha',1)
        $snapshot['alpha']|Should -Be 1
    }
}
