#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: RequiresBuild
# The binary and oversized file warning of Commit-Workspace.ps1, which reads git status through the built Core and Git
# modules of this checkout. Each case runs the entry point in a fresh pwsh, as an operator does, so it also proves
# that the entry point loads those modules by itself, silently. The warning never blocks the commit.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','CommitWorkspaceFixture.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:template=New-QuietCommitWorkspaceTemplate -Root $TestDrive
    $script:newCase={Copy-QuietTestDirectory $script:template ([IO.Path]::Combine($TestDrive,'case-'+[guid]::NewGuid().ToString('N').Substring(0,8)))}
    $script:commit={param([string]$Fixture,[hashtable]$Arguments)
        $run=Invoke-QuietCommitWorkspaceChild -Fixture $Fixture -Arguments $Arguments -Directory $TestDrive
        $run.Error|Should -BeNullOrEmpty -Because $run.Text
        $run
    }
    $script:head={param([string]$Fixture) Get-QuietFixtureGit $Fixture @('rev-parse','HEAD')|Select-Object -First 1}
    $script:sniffed={param($Run) @($Run.Warnings|Where-Object {$_ -clike 'CommitFileSniffer:*'})}
}

AfterAll {
    # Git writes its objects read-only, which TestDrive cannot delete on Windows.
    foreach($file in [IO.Directory]::EnumerateFiles($TestDrive,'*',[IO.SearchOption]::AllDirectories)){[IO.File]::SetAttributes($file,[IO.FileAttributes]::Normal)}
}

Describe 'Commit-Workspace.ps1 file sniffer' {
    It 'loads Core and Git by itself, silently, in a fresh process previewing a commit' {
        $fixture=& $script:newCase
        $before=& $script:head $fixture
        [IO.File]::WriteAllText([IO.Path]::Combine($fixture,'tracked.txt'),'v1',[Text.UTF8Encoding]::new($false))
        $run=& $script:commit $fixture @{Message='Bootstrap preview';WhatIf=$true}
        $run.Text|Should -Not -Match 'Register-QuietHandler'
        @($run.Warnings|Where-Object {$_ -clike 'CommitFileSniffer: could not*'})|Should -BeNullOrEmpty
        & $script:head $fixture|Should -BeExactly $before
        [IO.File]::Exists([IO.Path]::Combine($fixture,'repositories.lock.json'))|Should -BeFalse
    }

    It 'previews a commit that pwsh -File starts: it binds the quiet alias, reads the changes, exits 0 and commits nothing' {
        # The launch of an operator. pwsh -File runs the entry point in the global scope, so its -WhatIf is the
        # preference that the top-level code of Core reads: Core then only previewed its quiet alias, and the sniffer
        # ended the preview with "The term 'quiet' is not recognized". A driver that calls the entry point misses it.
        $fixture=& $script:newCase
        $before=& $script:head $fixture
        [IO.File]::WriteAllBytes([IO.Path]::Combine($fixture,'blob.bin'),[byte[]]@(66,76,0,79,66))
        $run=Invoke-QuietTestScript -ScriptPath ([IO.Path]::Combine((Get-QuietTestScriptsRoot),'Commit-Workspace.ps1')) -ArgumentList @('-WorkspaceRoot',$fixture,'-Message','Preview','-WhatIf')
        $text=$run.Output+$run.Error
        $run.ExitCode|Should -Be 0 -Because $text
        $text|Should -Not -Match "'quiet' is not recognized"
        $text|Should -Not -Match 'Set Item' -Because 'the alias is bound, not previewed'
        $text|Should -Match 'CommitFileSniffer: blob\.bin \(binary content\)' -Because 'the sniffer read the pending changes through quiet'
        & $script:head $fixture|Should -BeExactly $before
        Get-QuietFixtureGit $fixture @('diff','--cached','--name-only')|Should -BeNullOrEmpty
        Get-QuietFixtureGit $fixture @('status','--porcelain')|Should -Contain '?? blob.bin'
    }

    It 'warns once about an undeclared binary file and still commits it' {
        $fixture=& $script:newCase
        [IO.File]::WriteAllBytes([IO.Path]::Combine($fixture,'blob.bin'),[byte[]]@(66,76,0,79,66))
        $before=& $script:head $fixture
        $run=& $script:commit $fixture @{Message='Binary sniffer'}
        @(& $script:sniffed $run|Where-Object {$_ -cmatch '^CommitFileSniffer: blob\.bin \(binary content\)'}).Count|Should -Be 1
        & $script:head $fixture|Should -Not -Be $before
    }

    It 'stays silent about a binary file that .gitattributes declares binary' {
        $fixture=& $script:newCase
        [IO.File]::AppendAllText([IO.Path]::Combine($fixture,'.gitattributes'),"*.exempt binary`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllBytes([IO.Path]::Combine($fixture,'blob.exempt'),[byte[]]@(66,76,0,79,66))
        $run=& $script:commit $fixture @{Message='Exempted binary'}
        & $script:sniffed $run|Should -BeNullOrEmpty
    }

    It 'reports a text file over -MaxChangedFileSize by its size, unless -NoCommitFileSnifferWarning (<Silenced>)' -ForEach @(
        @{Silenced=$false}
        @{Silenced=$true}
    ) {
        $fixture=& $script:newCase
        [IO.File]::WriteAllText([IO.Path]::Combine($fixture,'large.txt'),('x'*200),[Text.UTF8Encoding]::new($false))
        $run=& $script:commit $fixture @{Message='Oversized file';MaxChangedFileSize=100;NoCommitFileSnifferWarning=$Silenced}
        $expected=if($Silenced){0}else{1}
        @(& $script:sniffed $run|Where-Object {$_ -cmatch '^CommitFileSniffer: large\.txt \(size \d+ bytes exceeds 100 bytes\)'}).Count|Should -Be $expected
        (& $script:sniffed $run).Count|Should -Be $expected
    }

    It 'inspects the hidden dotfile <Name>' -ForEach @(
        @{Name='.hidden.bin'}
        @{Name='.hidden-é.bin'}
    ) {
        $fixture=& $script:newCase
        $path=[IO.Path]::Combine($fixture,$Name)
        [IO.File]::WriteAllBytes($path,[byte[]]@(66,0,67))
        if($IsWindows){[IO.File]::SetAttributes($path,[IO.FileAttributes]::Hidden)}
        $run=& $script:commit $fixture @{Message='Hidden binary'}
        @(& $script:sniffed $run|Where-Object {$_.StartsWith('CommitFileSniffer: '+$Name+' (binary content)',[StringComparison]::Ordinal)}).Count|Should -Be 1
    }

    It 'warns only about a change that is binary or over the threshold: <Case>' -ForEach @(
        @{Case='small text';Size=49;Binary=$false;Expected=0}
        @{Case='text one byte over';Size=51;Binary=$false;Expected=1}
        @{Case='small binary';Size=12;Binary=$true;Expected=1}
        @{Case='large binary';Size=80;Binary=$true;Expected=1}
    ) {
        $fixture=& $script:newCase
        $bytes=[byte[]]::new($Size)
        for($index=0;$index -lt $Size;$index++){$bytes[$index]=[byte](65+($index%26))}
        if($Binary){$bytes[0]=0}
        [IO.File]::WriteAllBytes([IO.Path]::Combine($fixture,'change.dat'),$bytes)
        $run=& $script:commit $fixture @{Message='Threshold';MaxChangedFileSize=50}
        @(& $script:sniffed $run|Where-Object {$_ -cmatch 'change\.dat'}).Count|Should -Be $Expected
    }
}
