#requires -Version 7.7
Set-StrictMode -Version Latest

BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:library=Import-QuietTestLibrary -Name CiResultReuse
    $sha={param([string]$Seed)$Seed*40}
    $line={param([string]$Path,[string]$Object=('a'*40),[string]$Mode='100644')"$Mode blob $Object`t$Path"}
    # Entries are read from JSON in a run, so the tests build them the same way.
    $json={param($Value)ConvertTo-Json -InputObject $Value -Depth 16|ConvertFrom-Json}
    $entry={param([object[]]$Results,[object[]]$Trees,[object[]]$Files=@(),[string]$Kind='product',[string]$Digest=('d'*32))
        & $json ([ordered]@{SchemaVersion=1;Kind=$Kind;Digest=$Digest;Context=@{};Results=$Results;Trees=$Trees;Files=$Files})
    }
    $result={param([string]$Subject,[string]$Revision,[string]$RunId='5',[string]$RunAttempt='1')[ordered]@{Subject=$Subject;Revision=$Revision;RunId=$RunId;RunAttempt=$RunAttempt}}
}

Describe 'Get-QuietCiResultContext' {
    It 'sorts names ordinally and spells Booleans and integers invariantly' {
        $context=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $context['b']=$true;$context['A']=[long]12;$context['a']=[int]-3;$context['B']='x'
        $identity=Get-QuietCiResultContext -Kind product -Context $context
        @($identity.Context.Keys)|Should -BeExactly @('kind','A','B','a','b')
        ConvertTo-Json -InputObject $identity.Context -Compress|Should -BeExactly '{"kind":"product","A":"12","B":"x","a":"-3","b":"true"}'
    }

    It 'names the cache key prefix from the kind and the SHA-256 of the canonical context' {
        $identity=Get-QuietCiResultContext -Kind script-tests -Context ([ordered]@{os='ubuntu'})
        $expected=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('{"kind":"script-tests","os":"ubuntu"}'))).ToLowerInvariant().Substring(0,32)
        $identity.Digest|Should -BeExactly $expected
        $identity.Prefix|Should -BeExactly "serard-lab-quietly-results-v1-script-tests-$expected-"
        $identity.Kind|Should -BeExactly 'script-tests'
    }

    It 'gives the same digest for the same pairs in another order and another for any other value or kind' {
        $one=(Get-QuietCiResultContext -Kind product -Context ([ordered]@{a='1';b='2'})).Digest
        (Get-QuietCiResultContext -Kind product -Context ([ordered]@{b='2';a='1'})).Digest|Should -BeExactly $one
        (Get-QuietCiResultContext -Kind product -Context ([ordered]@{a='1';b='3'})).Digest|Should -Not -Be $one
        (Get-QuietCiResultContext -Kind core-independence -Context ([ordered]@{a='1';b='2'})).Digest|Should -Not -Be $one
    }

    It 'accepts an empty context and a name of 64 characters' {
        (Get-QuietCiResultContext -Kind product -Context @{}).Context.Count|Should -Be 1
        $name='a'+('b'*63)
        @((Get-QuietCiResultContext -Kind product -Context @{$name='v'}).Context.Keys)|Should -Contain $name
    }

    It 'keeps a name that differs from kind only by case as a name of its own' {
        $identity=Get-QuietCiResultContext -Kind product -Context @{Kind='x'}
        @($identity.Context.Keys)|Should -BeExactly @('kind','Kind')
        $identity.Context['Kind']|Should -BeExactly 'x'
    }

    It 'rejects the name <Name>' -ForEach @(
        @{Name='kind'};@{Name='1a'};@{Name='a-b'};@{Name=('a'*65)};@{Name='_a'};@{Name='a b'}
        # Letters that fold to an ASCII letter only when case is ignored: the Kelvin sign and the long s.
        @{Name=[string][char]0x212A};@{Name=('a'+[char]0x017F)}
    ) {
        {Get-QuietCiResultContext -Kind product -Context @{$Name='v'}}|Should -Throw -ExpectedMessage "CiResultContextInvalid: $Name"
    }

    It 'rejects a <Case> value' -ForEach @(
        @{Case='null';Value=$null};@{Case='double';Value=1.5};@{Case='array';Value=@('a')};@{Case='object';Value=[pscustomobject]@{a=1}}
    ) {
        {Get-QuietCiResultContext -Kind product -Context @{name=$Value}}|Should -Throw -ExpectedMessage 'CiResultContextInvalid: name'
    }

    It 'rejects the kind <Kind>' -ForEach @(@{Kind='Product'};@{Kind='tests'};@{Kind=' '};@{Kind='Script-Mutation'};@{Kind='script-mutations'}) {
        {Get-QuietCiResultContext -Kind $Kind -Context @{}}|Should -Throw -ExpectedMessage "CiResultKindInvalid*"
    }

    It 'knows the kind <Kind>' -ForEach @(@{Kind='product'};@{Kind='core-independence'};@{Kind='script-tests'};@{Kind='script-mutation'}) {
        (Get-QuietCiResultContext -Kind $Kind -Context @{}).Prefix|Should -BeLike "serard-lab-quietly-results-v1-$Kind-*"
    }
}

Describe 'Get-QuietCiResultCoverageSubject' {
    It 'names the coverage with a subject that no script test file can have' {
        $subject=Get-QuietCiResultCoverageSubject
        $subject|Should -BeExactly 'coverage'
        $subject|Should -BeOfType [string]
        $subject|Should -Not -BeLike '*.Tests.ps1'
    }
}

Describe 'ConvertFrom-QuietCiTreeListing' {
    It 'maps each path to its mode and object, with paths compared ordinally' {
        $tree=ConvertFrom-QuietCiTreeListing -Entry @((& $line 'a/B.txt'),(& $line 'a/b.txt' ('b'*40) '100755'),"160000 commit $('c'*64)`tsub",(& $line 'x y/ü.md'))
        $tree.Count|Should -Be 4
        $tree['a/B.txt']|Should -BeExactly ('100644 '+('a'*40))
        $tree['a/b.txt']|Should -BeExactly ('100755 '+('b'*40))
        $tree['sub']|Should -BeExactly ('160000 '+('c'*64))
        $tree['x y/ü.md']|Should -Not -BeNullOrEmpty
        $tree.ContainsKey('A/B.txt')|Should -BeFalse
    }

    It 'reads an empty listing as an empty tree' {
        $tree=ConvertFrom-QuietCiTreeListing -Entry @()
        $tree.GetType().Name|Should -BeExactly 'Dictionary`2'
        $tree.Count|Should -Be 0
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='a quoted path';Entry=@("100644 blob $('a'*40)`t`"a\tb`"")}
        @{Case='a repeated path';Entry=@("100644 blob $('a'*40)`tp","100644 blob $('b'*40)`tp")}
        @{Case='a short object';Entry=@("100644 blob $('a'*39)`tp")}
        @{Case='an object of 41 digits';Entry=@("100644 blob $('a'*41)`tp")}
        @{Case='an upper-case object';Entry=@("100644 blob $('A'*40)`tp")}
        @{Case='a mode of five digits';Entry=@("10064 blob $('a'*40)`tp")}
        @{Case='a mode with an 8';Entry=@("100648 blob $('a'*40)`tp")}
        @{Case='an unknown type';Entry=@("100644 tag $('a'*40)`tp")}
        @{Case='an empty path';Entry=@("100644 blob $('a'*40)`t")}
        @{Case='a tab in the path';Entry=@("100644 blob $('a'*40)`ta`tb")}
        @{Case='text before the mode';Entry=@("x100644 blob $('a'*40)`tp")}
        @{Case='a space instead of the tab';Entry=@("100644 blob $('a'*40) p")}
    ) {
        {ConvertFrom-QuietCiTreeListing -Entry $Entry}|Should -Throw -ExpectedMessage 'CiResultTreeInvalid'
    }
}

Describe 'Get-QuietCiTreeListing' {
    It 'asks git for the recursive listing of HEAD without quoting and keeps its standard output lines' {
        Mock Invoke-CiProcess -ModuleName CiResultReuse {
            $script:observed=@{FilePath=$FilePath;Arguments=$ArgumentList;Directory=$WorkingDirectory}
            & $OnOutput ([pscustomobject]@{Stream='stdout';Text="100644 blob $('a'*40)`tone"}) $State
            & $OnOutput ([pscustomobject]@{Stream='stderr';Text='warning'}) $State
            & $OnOutput ([pscustomobject]@{Stream='stdout';Text="100644 blob $('b'*40)`ttwo"}) $State
            [pscustomobject]@{Outcome='Success'}
        }
        $lines=Get-QuietCiTreeListing -WorkspaceRoot $TestDrive
        $lines|Should -BeExactly @("100644 blob $('a'*40)`tone","100644 blob $('b'*40)`ttwo")
        $script:observed.FilePath|Should -BeExactly 'git'
        $script:observed.Arguments|Should -BeExactly @('-c','core.quotePath=false','ls-tree','-r','--full-tree','HEAD')
        $script:observed.Directory|Should -BeExactly $TestDrive
    }

    It 'returns one line as an array' {
        Mock Invoke-CiProcess -ModuleName CiResultReuse {& $OnOutput ([pscustomobject]@{Stream='stdout';Text="100644 blob $('a'*40)`tone"}) $State;[pscustomobject]@{Outcome='Success'}}
        $lines=Get-QuietCiTreeListing -WorkspaceRoot $TestDrive
        $lines.GetType().Name|Should -BeExactly 'String[]'
        $lines.Count|Should -Be 1
    }

    It 'fails when git fails' {
        Mock Invoke-CiProcess -ModuleName CiResultReuse {[pscustomobject]@{Outcome='Failed'}}
        {Get-QuietCiTreeListing -WorkspaceRoot $TestDrive}|Should -Throw -ExpectedMessage 'CiResultTreeUnavailable'
    }

    It 'fails on a line it cannot compare' {
        Mock Invoke-CiProcess -ModuleName CiResultReuse {& $OnOutput ([pscustomobject]@{Stream='stdout';Text="100644 blob $('a'*40)`t`"q`""}) $State;[pscustomobject]@{Outcome='Success'}}
        {Get-QuietCiTreeListing -WorkspaceRoot $TestDrive}|Should -Throw -ExpectedMessage 'CiResultTreeInvalid'
    }
}

Describe 'Compare-QuietCiTreeListing' {
    It 'returns added, removed and changed paths, object or mode, in ordinal order' {
        $before=ConvertFrom-QuietCiTreeListing -Entry @((& $line 'same'),(& $line 'gone'),(& $line 'object'),(& $line 'mode'),(& $line 'Case'))
        $after=ConvertFrom-QuietCiTreeListing -Entry @((& $line 'same'),(& $line 'object' ('b'*40)),(& $line 'mode' ('a'*40) '100755'),(& $line 'case'),(& $line 'new'))
        $changed=Compare-QuietCiTreeListing -Previous $before -Current $after
        $changed|Should -BeExactly @('Case','case','gone','mode','new','object')
    }

    It 'compares the mode and object of a path ordinally' {
        $before=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal);$before['p']='100644 ab'
        $after=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal);$after['p']='100644 AB'
        Compare-QuietCiTreeListing -Previous $before -Current $after|Should -BeExactly @('p')
    }

    It 'returns an empty array for identical trees and one path as an array' {
        $tree=ConvertFrom-QuietCiTreeListing -Entry @((& $line 'a'))
        $same=Compare-QuietCiTreeListing -Previous $tree -Current $tree
        $same.GetType().Name|Should -BeExactly 'String[]'
        $same.Count|Should -Be 0
        $one=Compare-QuietCiTreeListing -Previous $tree -Current (ConvertFrom-QuietCiTreeListing -Entry @())
        $one.GetType().Name|Should -BeExactly 'String[]'
        $one|Should -BeExactly @('a')
    }
}

Describe 'Get-QuietCiResultImpact' {
    BeforeEach {
        Mock Get-QuietCiImpact -ModuleName CiResultReuse {
            $script:impactCall=@{Root=$WorkspaceRoot;Paths=$ChangedPaths;Previous=$PreviousFiles}
            $script:plan
        }
        Mock Get-QuietScriptsImpact -ModuleName CiResultReuse {
            $script:scriptsCall=@{Root=$WorkspaceRoot;Paths=$ChangedPaths;Inputs=$InputPaths;Config=$PreviousMutationConfig}
            $script:scripts
        }
        $script:impactCall=$null;$script:scriptsCall=$null
    }

    It 'reaches nothing without a change and reads no plan' {
        $impact=Get-QuietCiResultImpact -WorkspaceRoot $TestDrive -ChangedPaths @()
        $impact.Suites.Count|Should -Be 0
        $impact.ToolingScope|Should -BeExactly 'none'
        $impact.TestFiles.Count|Should -Be 0
        $impact.MutationTargets.GetType().Name|Should -BeExactly 'String[]'
        $impact.MutationTargets.Count|Should -Be 0
        $impact.ScriptsChanged|Should -BeOfType [bool]
        $impact.ScriptsChanged|Should -BeFalse
        Should -Invoke Get-QuietCiImpact -ModuleName CiResultReuse -Times 0 -Exactly
    }

    It 'joins the full, selected and smoke suites once each, with their exact case, and runs the full tooling on its own' {
        $script:plan=[pscustomobject]@{FullSuites=@('Git','Core');SelectedSuites=@('Core','');SmokeSuites=@('git','Vagrant');RunTooling=$true;ScriptPaths=@('scripts/a.ps1');ScriptInputPaths=@()}
        $impact=Get-QuietCiResultImpact -WorkspaceRoot $TestDrive -ChangedPaths @('a') -PreviousFiles @{a='b'}
        $impact.Suites|Should -BeExactly @('Core','git','Git','Vagrant')
        $impact.Suites.GetType().Name|Should -BeExactly 'String[]'
        $impact.ToolingScope|Should -BeExactly 'full'
        $impact.ScriptsChanged|Should -BeTrue
        $impact.MutationTargets.Count|Should -Be 0 -Because 'the full tooling runs every target: none is read'
        $script:impactCall.Root|Should -BeExactly $TestDrive
        $script:impactCall.Paths|Should -BeExactly @('a')
        $script:impactCall.Previous['a']|Should -BeExactly 'b'
        Should -Invoke Get-QuietScriptsImpact -ModuleName CiResultReuse -Times 0 -Exactly
    }

    It 'reads a change that runs the full tooling as a change of the scripts, without any script path' {
        $script:plan=[pscustomobject]@{FullSuites=@();SelectedSuites=@();SmokeSuites=@();RunTooling=$true;ScriptPaths=@();ScriptInputPaths=@()}
        $impact=Get-QuietCiResultImpact -WorkspaceRoot $TestDrive -ChangedPaths @('.github/actions/bootstrap/action.yml')
        $impact.ScriptsChanged|Should -BeOfType [bool]
        $impact.ScriptsChanged|Should -BeTrue -Because 'every script test runs again, so the coverage is measured again'
    }

    It 'selects the script tests and the mutation targets that changed scripts reach, with the mutation configuration baseline' {
        $script:plan=[pscustomobject]@{FullSuites=@();SelectedSuites=@();SmokeSuites=@();RunTooling=$false;ScriptPaths=@('scripts/lib/A.psm1');ScriptInputPaths=@()}
        $script:scripts=[pscustomobject]@{TestFiles=@('unit/lib/A.Tests.ps1');MutationTargets=@('A')}
        $impact=Get-QuietCiResultImpact -WorkspaceRoot $TestDrive -ChangedPaths @('scripts/lib/A.psm1') -PreviousFiles @{'test/scripts/psmutant.config.json'='{}'}
        $impact.ToolingScope|Should -BeExactly 'scripts'
        $impact.TestFiles|Should -BeExactly @('unit/lib/A.Tests.ps1')
        $impact.TestFiles.GetType().Name|Should -BeExactly 'String[]'
        $impact.MutationTargets|Should -BeExactly @('A')
        $impact.MutationTargets.GetType().Name|Should -BeExactly 'String[]'
        $impact.ScriptsChanged|Should -BeOfType [bool]
        $impact.ScriptsChanged|Should -BeTrue
        $script:scriptsCall.Paths|Should -BeExactly @('scripts/lib/A.psm1')
        @($script:scriptsCall.Inputs).Count|Should -Be 0
        $script:scriptsCall.Config|Should -BeExactly '{}'
        $script:scriptsCall.Root|Should -BeExactly $TestDrive
    }

    It 'selects the script tests that a changed script input reaches, without any changed script' {
        $script:plan=[pscustomobject]@{FullSuites=@();SelectedSuites=@();SmokeSuites=@();RunTooling=$false;ScriptPaths=@();ScriptInputPaths=@('.github/workflows/release-tags.yml')}
        $script:scripts=[pscustomobject]@{TestFiles=@('unit/lib/A.Tests.ps1','unit/lib/B.Tests.ps1');MutationTargets=@()}
        $impact=Get-QuietCiResultImpact -WorkspaceRoot $TestDrive -ChangedPaths @('.github/workflows/release-tags.yml')
        $impact.ToolingScope|Should -BeExactly 'scripts'
        $impact.TestFiles|Should -BeExactly @('unit/lib/A.Tests.ps1','unit/lib/B.Tests.ps1')
        $impact.ScriptsChanged|Should -BeTrue
        @($script:scriptsCall.Paths).Count|Should -Be 0
        $script:scriptsCall.Inputs|Should -BeExactly @('.github/workflows/release-tags.yml')
    }

    It 'reads a scripts change that reaches only mutation targets as a scripts scope, and one that reaches nothing as none' {
        $script:plan=[pscustomobject]@{FullSuites=@();SelectedSuites=@();SmokeSuites=@();RunTooling=$false;ScriptPaths=@('scripts/x.ps1');ScriptInputPaths=@()}
        $script:scripts=[pscustomobject]@{TestFiles=@();MutationTargets=@('A','B')}
        $targets=Get-QuietCiResultImpact -WorkspaceRoot $TestDrive -ChangedPaths @('scripts/x.ps1')
        $targets.ToolingScope|Should -BeExactly 'scripts'
        $targets.MutationTargets|Should -BeExactly @('A','B')
        $script:scripts=[pscustomobject]@{TestFiles=@();MutationTargets=@()}
        $nothing=Get-QuietCiResultImpact -WorkspaceRoot $TestDrive -ChangedPaths @('scripts/x.ps1')
        $nothing.ToolingScope|Should -BeExactly 'none'
        $nothing.ScriptsChanged|Should -BeTrue -Because 'a script that no test reaches still counts in the coverage'
    }

    It 'reads no script tests when no script changed' {
        $script:plan=[pscustomobject]@{FullSuites=@('Git');SelectedSuites=@();SmokeSuites=@();RunTooling=$false;ScriptPaths=@();ScriptInputPaths=@()}
        $impact=Get-QuietCiResultImpact -WorkspaceRoot $TestDrive -ChangedPaths @('src/Git/a.cs')
        $impact.ToolingScope|Should -BeExactly 'none'
        $impact.ScriptsChanged|Should -BeOfType [bool]
        $impact.ScriptsChanged|Should -BeFalse
        $impact.MutationTargets.Count|Should -Be 0
        $impact.Suites|Should -BeExactly @('Git')
        Should -Invoke Get-QuietScriptsImpact -ModuleName CiResultReuse -Times 0 -Exactly
    }
}

Describe 'Test-QuietCiResultEntry' {
    BeforeAll {
        $revision=& $sha 'a'
        $valid={& $entry @((& $result 'Git' $revision)) @([ordered]@{Revision=$revision;Entries=@((& $line 'p'))}) @([ordered]@{Revision=$revision;Path='Directory.Packages.props';Text='<Project />'})}
    }

    It 'accepts a complete entry of this kind and context, with an empty tree' {
        Test-QuietCiResultEntry (& $valid) product ('d'*32)|Should -BeTrue
        $empty=& $entry @((& $result 'Git' $revision)) @([ordered]@{Revision=$revision;Entries=@()})
        Test-QuietCiResultEntry $empty product ('d'*32)|Should -BeTrue
    }

    It 'accepts the 64-character object names of a SHA-256 repository' {
        $long='a'*64
        $entryOfLong=& $entry @((& $result 'Git' $long)) @([ordered]@{Revision=$long;Entries=@((& $line 'p' ('b'*64)))}) @([ordered]@{Revision=$long;Path='Directory.Packages.props';Text='<Project />'})
        Test-QuietCiResultEntry $entryOfLong product ('d'*32)|Should -BeTrue
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='no entry';Edit={param($e)$null}}
        @{Case='another schema';Edit={param($e)$e.SchemaVersion=2;$e}}
        @{Case='a schema written as text';Edit={param($e)$e.SchemaVersion='1';$e}}
        @{Case='another kind';Edit={param($e)$e.Kind='script-tests';$e}}
        @{Case='a kind in another case';Edit={param($e)$e.Kind='Product';$e}}
        @{Case='another digest';Edit={param($e)$e.Digest='e'*32;$e}}
        @{Case='a digest in another case';Edit={param($e)$e.Digest='D'*32;$e}}
        @{Case='a tree without a revision';Edit={param($e)$e.Trees[0].Revision='';$e}}
        @{Case='a tree, its baseline and its result with a revision between both lengths';Edit={param($e)$e.Trees[0].Revision='a'*50;$e.Files[0].Revision='a'*50;$e.Results[0].Revision='a'*50;$e}}
        @{Case='a tree with a short revision';Edit={param($e)$e.Trees[0].Revision='a'*39;$e}}
        @{Case='a tree with an upper-case revision';Edit={param($e)$e.Trees[0].Revision='A'*40;$e}}
        @{Case='a tree, its baseline and its result with an upper-case revision';Edit={param($e)$e.Trees[0].Revision='A'*40;$e.Files[0].Revision='A'*40;$e.Results[0].Revision='A'*40;$e}}
        @{Case='a tree, its baseline and its result with a revision that is no hash';Edit={param($e)$e.Trees[0].Revision='z'*40;$e.Files[0].Revision='z'*40;$e.Results[0].Revision='z'*40;$e}}
        @{Case='a tree whose entries are text';Edit={param($e)$e.Trees[0].Entries='line';$e}}
        @{Case='two trees of one revision';Edit={param($e)$e.Trees=@($e.Trees[0],$e.Trees[0]);$e}}
        @{Case='a baseline of an unknown revision';Edit={param($e)$e.Files[0].Revision='b'*40;$e}}
        @{Case='a baseline of a revision in another case';Edit={param($e)$e.Files[0].Revision='A'*40;$e}}
        @{Case='a baseline without a path';Edit={param($e)$e.Files[0].Path=$null;$e}}
        @{Case='a baseline without text';Edit={param($e)$e.Files[0].Text=1;$e}}
        @{Case='a result without a subject';Edit={param($e)$e.Results[0].Subject='';$e}}
        @{Case='a result whose subject is a number';Edit={param($e)$e.Results[0].Subject=5;$e}}
        @{Case='two results of one subject';Edit={param($e)$e.Results=@($e.Results[0],$e.Results[0]);$e}}
        @{Case='a result of an unknown revision';Edit={param($e)$e.Results[0].Revision='b'*40;$e}}
        @{Case='a result of a revision in another case';Edit={param($e)$e.Results[0].Revision='A'*40;$e}}
        @{Case='a run identifier of zero';Edit={param($e)$e.Results[0].RunId='0';$e}}
        @{Case='a run identifier with text after it';Edit={param($e)$e.Results[0].RunId='5x';$e}}
        @{Case='a run identifier with text before it';Edit={param($e)$e.Results[0].RunId='x5';$e}}
        @{Case='an attempt of zero';Edit={param($e)$e.Results[0].RunAttempt='0';$e}}
        @{Case='an attempt with text after it';Edit={param($e)$e.Results[0].RunAttempt='1x';$e}}
        @{Case='an attempt with text before it';Edit={param($e)$e.Results[0].RunAttempt='x1';$e}}
    ) {
        $accepted=Test-QuietCiResultEntry (& $Edit (& $valid)) product ('d'*32)
        $accepted|Should -BeOfType [bool]
        $accepted|Should -BeFalse
    }

    It 'accepts numeric run identifiers and attempts, as JSON may write them' {
        $numbers=& $valid
        $numbers.Results[0].RunId=[long]12;$numbers.Results[0].RunAttempt=[long]2
        Test-QuietCiResultEntry $numbers product ('d'*32)|Should -BeTrue
    }

    It 'accepts two results of subjects that differ only by case' {
        $two=& $entry @((& $result 'Git' $revision),(& $result 'git' $revision)) @([ordered]@{Revision=$revision;Entries=@()})
        Test-QuietCiResultEntry $two product ('d'*32)|Should -BeTrue
    }
}

Describe 'Get-QuietCiResultReuse' {
    BeforeAll {
        $old=& $sha 'a';$older=& $sha 'b'
        $current=@((& $line 'src/Git/a.cs' ('2'*40)),(& $line 'docs/a.md'))
        $trees=@([ordered]@{Revision=$old;Entries=@((& $line 'src/Git/a.cs' ('1'*40)),(& $line 'docs/a.md'))},[ordered]@{Revision=$older;Entries=@((& $line 'docs/a.md'))})
    }
    BeforeEach {
        $script:impacts=[Collections.Generic.List[object]]::new()
        $script:impactByRevision=@{}
        Mock Get-QuietCiResultImpact -ModuleName CiResultReuse {
            $script:impacts.Add(@{Root=$WorkspaceRoot;Paths=$ChangedPaths;Previous=$PreviousFiles})
            $script:impactByRevision[$ChangedPaths -join ',']
        }
    }

    It 'reuses nothing without an entry or with an invalid one' {
        $none=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $null -Kind product -Digest ('d'*32) -Subject @('Git') -CurrentTree $current
        $none.Reason|Should -BeExactly 'NoPreviousResult'
        $none.Run|Should -BeExactly @('Git')
        $none.Reused.Count|Should -Be 0
        $invalid=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry (& $entry @((& $result 'Git' $old)) $trees) -Kind product -Digest ('e'*32) -Subject @('Git') -CurrentTree $current
        $invalid.Reason|Should -BeExactly 'PreviousResultInvalid'
        $invalid.Run|Should -BeExactly @('Git')
        Should -Invoke Get-QuietCiResultImpact -ModuleName CiResultReuse -Times 0 -Exactly
    }

    It 'reads the change from the tree and baselines of each result revision, once per revision' {
        $files=@([ordered]@{Revision=$old;Path='Directory.Packages.props';Text='old'},[ordered]@{Revision=$older;Path='Directory.Packages.props';Text='older'})
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@()}
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@()}
        $saved=& $entry @((& $result 'Core' $old),(& $result 'Git' $old),(& $result 'Vagrant' $older)) $trees $files
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind product -Digest ('d'*32) -Subject @('Git','Vagrant','Core') -CurrentTree $current
        $script:impacts.Count|Should -Be 2
        $script:impacts[0].Paths|Should -BeExactly @('src/Git/a.cs')
        $script:impacts[0].Previous['Directory.Packages.props']|Should -BeExactly 'old'
        $script:impacts[0].Previous.Count|Should -Be 1
        $script:impacts[0].Root|Should -BeExactly $TestDrive
        $script:impacts[1].Paths|Should -BeExactly @('src/Git/a.cs')
        $script:impacts[1].Previous['Directory.Packages.props']|Should -BeExactly 'older'
        @($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('Core','Git','Vagrant')
        $reuse.Reason|Should -BeExactly 'Reused'
        $reuse.Run.GetType().Name|Should -BeExactly 'String[]'
        $reuse.Run.Count|Should -Be 0
    }

    It 'runs a product whose suite the change reaches, with its exact case, and reuses the others' {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@('Git','vagrant');ToolingScope='full';TestFiles=@('Core')}
        $saved=& $entry @((& $result 'Git' $old),(& $result 'Vagrant' $old),(& $result 'Core' $old)) $trees
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind product -Digest ('d'*32) -Subject @('Git','Vagrant','Core','Docs') -CurrentTree $current
        @($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('Vagrant','Core')
        $reuse.Run|Should -BeExactly @('Git','Docs')
        $reuse.Reason|Should -BeExactly 'Reused'
    }

    It 'checks engine coverage against the Core impact on the current checkout' {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@('Git')}
        $saved=& $entry @((& $result 'Core' $old)) $trees -Kind engine-coverage
        $options=@{WorkspaceRoot=$TestDrive;Entry=$saved;Kind='engine-coverage';Digest=('d'*32);Subject=@('Core');CurrentTree=$current}
        $memo=@{}
        (Get-QuietCiResultReuse @options -ImpactByRevision $memo).Reused.Count|Should -Be 1
        (Get-QuietCiResultReuse @options -ImpactByRevision $memo).Reused.Count|Should -Be 1
        $script:impacts.Count|Should -Be 1
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@('Core')}
        (Get-QuietCiResultReuse @options).Run|Should -Be @('Core')
    }

    It 'reuses core-independence only when neither Core nor the full tooling is reached: <Case>' -ForEach @(
        @{Case='Core';Suites=@('Core');Scope='none';Reused=$false}
        @{Case='the full tooling';Suites=@();Scope='full';Reused=$false}
        @{Case='core in another case';Suites=@('core');Scope='scripts';Reused=$true}
        @{Case='a scope that is full only in another case';Suites=@();Scope='Full';Reused=$true}
        @{Case='another suite';Suites=@('Git');Scope='none';Reused=$true}
    ) {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=$Suites;ToolingScope=$Scope;TestFiles=@()}
        $saved=& $entry @((& $result 'core-independence' $old)) $trees -Kind core-independence
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind core-independence -Digest ('d'*32) -Subject @('core-independence') -CurrentTree $current
        ($reuse.Reused.Count -eq 1)|Should -Be $Reused
        $reuse.Reason|Should -BeExactly $(if($Reused){'Reused'}else{'Affected'})
    }

    It 'reuses a script test file unless the full tooling or that exact file is reached: <Case>' -ForEach @(
        @{Case='the file';Scope='scripts';Files=@('unit/A.Tests.ps1');Suites=@();Reused=@('unit/B.Tests.ps1')}
        @{Case='the full tooling';Scope='full';Files=@();Suites=@();Reused=@()}
        @{Case='the file in another case';Scope='scripts';Files=@('unit/a.Tests.ps1');Suites=@();Reused=@('unit/A.Tests.ps1','unit/B.Tests.ps1')}
        @{Case='a suite named like the file';Scope='none';Files=@();Suites=@('unit/A.Tests.ps1');Reused=@('unit/A.Tests.ps1','unit/B.Tests.ps1')}
        @{Case='a scope that is full only in another case';Scope='Full';Files=@();Suites=@();Reused=@('unit/A.Tests.ps1','unit/B.Tests.ps1')}
    ) {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=$Suites;ToolingScope=$Scope;TestFiles=$Files}
        $saved=& $entry @((& $result 'unit/A.Tests.ps1' $old),(& $result 'unit/B.Tests.ps1' $old)) $trees -Kind script-tests
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind script-tests -Digest ('d'*32) -Subject @('unit/A.Tests.ps1','unit/B.Tests.ps1') -CurrentTree $current
        [string[]]@($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly $Reused
    }

    It 'reuses a script mutation target unless the full tooling or that exact target is reached: <Case>' -ForEach @(
        @{Case='the target';Scope='scripts';Targets=@('A');Files=@();Suites=@();Reused=@('B')}
        @{Case='the full tooling';Scope='full';Targets=@();Files=@();Suites=@();Reused=@()}
        @{Case='the target in another case';Scope='scripts';Targets=@('a');Files=@();Suites=@();Reused=@('A','B')}
        @{Case='a test file and a suite named like the target';Scope='scripts';Targets=@();Files=@('A');Suites=@('B');Reused=@('A','B')}
        @{Case='a scope that is full only in another case';Scope='Full';Targets=@();Files=@();Suites=@();Reused=@('A','B')}
        @{Case='scripts that no target reads';Scope='none';Targets=@();Files=@();Suites=@();Reused=@('A','B')}
    ) {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=$Suites;ToolingScope=$Scope;TestFiles=$Files;MutationTargets=$Targets;ScriptsChanged=$true}
        $saved=& $entry @((& $result 'A' $old),(& $result 'B' $old)) $trees -Kind script-mutation
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind script-mutation -Digest ('d'*32) -Subject @('A','B') -CurrentTree $current
        [string[]]@($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly $Reused
    }

    It 'reuses the coverage of the script tests only when no script changed: <Case>' -ForEach @(
        @{Case='no script';Changed=$false;Scope='none';Files=@();Reused=@('coverage','unit/A.Tests.ps1')}
        @{Case='a script that no test reaches';Changed=$true;Scope='none';Files=@();Reused=@('unit/A.Tests.ps1')}
        @{Case='a test file of another name';Changed=$true;Scope='scripts';Files=@('unit/B.Tests.ps1');Reused=@('unit/A.Tests.ps1')}
        @{Case='a test file named like it, without a changed script';Changed=$false;Scope='scripts';Files=@('coverage');Reused=@('coverage','unit/A.Tests.ps1')}
    ) {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@();ToolingScope=$Scope;TestFiles=$Files;MutationTargets=@();ScriptsChanged=$Changed}
        $saved=& $entry @((& $result 'coverage' $old),(& $result 'unit/A.Tests.ps1' $old)) $trees -Kind script-tests
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind script-tests -Digest ('d'*32) -Subject @('unit/A.Tests.ps1','coverage') -CurrentTree $current
        [string[]]@($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly $Reused
    }

    It 'reads a subject that differs from the coverage only by case as a script test file' {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@();MutationTargets=@();ScriptsChanged=$true}
        $saved=& $entry @((& $result 'Coverage' $old)) $trees -Kind script-tests
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind script-tests -Digest ('d'*32) -Subject @('Coverage') -CurrentTree $current
        @($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('Coverage')
    }

    It 'keeps the coverage subject for the script tests: a <Kind> of that name follows its own rule' -ForEach @(
        @{Kind='product'};@{Kind='script-mutation'}
    ) {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@();MutationTargets=@();ScriptsChanged=$true}
        $saved=& $entry @((& $result 'coverage' $old)) $trees -Kind $Kind
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind $Kind -Digest ('d'*32) -Subject @('coverage') -CurrentTree $current
        $reuse.Reason|Should -BeExactly 'Reused'
    }

    Context 'subjects that are reused together or not at all' {
        BeforeEach {
            $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@();ToolingScope='scripts';TestFiles=@();MutationTargets=@('B');ScriptsChanged=$true}
        }

        It 'reuses every subject when each one is reusable and the entry holds no other result' {
            $saved=& $entry @((& $result 'A' $old),(& $result 'C' $older)) $trees -Kind script-mutation
            $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind script-mutation -Digest ('d'*32) -Subject @('A','C') -CurrentTree $current -Whole
            $reuse.Reason|Should -BeExactly 'Reused'
            @($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('A','C')
            $reuse.Run.GetType().Name|Should -BeExactly 'String[]'
            $reuse.Run.Count|Should -Be 0
        }

        It 'runs every subject when <Case>' -ForEach @(
            @{Case='a change reaches one of them';Saved=@('A','B');Asked=@('A','B')}
            @{Case='the entry has no result for one of them';Saved=@('A');Asked=@('A','C')}
            @{Case='the entry holds a result that is no longer asked';Saved=@('A','C','D');Asked=@('A','C')}
            @{Case='the entry holds a result that a change reaches and that is no longer asked';Saved=@('A','B');Asked=@('A')}
        ) {
            $saved=& $entry @($Saved|ForEach-Object {& $result $_ $old}) $trees -Kind script-mutation
            $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind script-mutation -Digest ('d'*32) -Subject $Asked -CurrentTree $current -Whole
            $reuse.Reason|Should -BeExactly 'RunsWhole'
            $reuse.Reused.Count|Should -Be 0
            $reuse.Run|Should -BeExactly $Asked
        }

        It 'reads nothing reusable as Affected, not as a whole that runs' {
            $saved=& $entry @((& $result 'B' $old)) $trees -Kind script-mutation
            $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind script-mutation -Digest ('d'*32) -Subject @('B') -CurrentTree $current -Whole
            $reuse.Reason|Should -BeExactly 'Affected'
            $reuse.Run|Should -BeExactly @('B')
        }

        It 'reuses a part of the subjects when they do not go together' {
            $saved=& $entry @((& $result 'A' $old),(& $result 'B' $old),(& $result 'D' $old)) $trees -Kind script-mutation
            $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind script-mutation -Digest ('d'*32) -Subject @('A','B') -CurrentTree $current
            $reuse.Reason|Should -BeExactly 'Reused'
            @($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('A')
            $reuse.Run|Should -BeExactly @('B')
        }

        It 'keeps the reason of a change that cannot be read' {
            Mock Get-QuietCiResultImpact -ModuleName CiResultReuse {throw 'CiImpactPathInvalid'}
            $saved=& $entry @((& $result 'A' $old)) $trees -Kind script-mutation
            $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind script-mutation -Digest ('d'*32) -Subject @('A') -CurrentTree $current -Whole
            $reuse.Reason|Should -BeExactly 'ImpactUnavailable: CiImpactPathInvalid'
        }
    }

    It 'runs a subject that differs from a reused one only by case' {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@()}
        $saved=& $entry @((& $result 'unit/A.Tests.ps1' $old)) $trees -Kind script-tests
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind script-tests -Digest ('d'*32) -Subject @('unit/A.Tests.ps1','unit/a.Tests.ps1') -CurrentTree $current
        @($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('unit/A.Tests.ps1')
        $reuse.Run|Should -BeExactly @('unit/a.Tests.ps1')
    }

    It 'reads nothing reused as Affected and runs every subject' {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@('Git');ToolingScope='none';TestFiles=@()}
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry (& $entry @((& $result 'Git' $old)) $trees) -Kind product -Digest ('d'*32) -Subject @('Git') -CurrentTree $current
        $reuse.Reason|Should -BeExactly 'Affected'
        $reuse.Run|Should -BeExactly @('Git')
    }

    It 'reuses nothing when a change cannot be read, even after an earlier result was reused' {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@()}
        Mock Get-QuietCiResultImpact -ModuleName CiResultReuse {if($PreviousFiles.Count){throw 'CiImpactPathInvalid'};[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@()}}
        $files=@([ordered]@{Revision=$older;Path='Directory.Packages.props';Text='older'})
        $saved=& $entry @((& $result 'Git' $old),(& $result 'Vagrant' $older)) $trees $files
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind product -Digest ('d'*32) -Subject @('Git','Vagrant') -CurrentTree $current
        $reuse.Reason|Should -BeExactly 'ImpactUnavailable: CiImpactPathInvalid'
        $reuse.Reused.Count|Should -Be 0
        $reuse.Run|Should -BeExactly @('Git','Vagrant')
    }

    It 'reuses nothing when the current tree cannot be read' {
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry (& $entry @((& $result 'Git' $old)) $trees) -Kind product -Digest ('d'*32) -Subject @('Git') -CurrentTree @('bad')
        $reuse.Reason|Should -BeExactly 'ImpactUnavailable: CiResultTreeInvalid'
        $reuse.Run|Should -BeExactly @('Git')
    }

    It 'reuses nothing when two trees cannot be compared' {
        $saved=& $entry @((& $result 'Git' $old)) $trees
        Mock Compare-QuietCiTreeListing -ModuleName CiResultReuse {throw 'CompareFailed'}
        (Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind product -Digest ('d'*32) -Subject @('Git') -CurrentTree $current).Reason|Should -BeExactly 'ImpactUnavailable: CompareFailed'
    }
}

Describe 'New-QuietCiResultEntry' {
    BeforeAll {
        $old=& $sha 'a';$older=& $sha 'b';$unused=& $sha 'c';$now=& $sha 'e'
        $current=@((& $line 'Directory.Packages.props'),(& $line 'src/A/A.csproj'),(& $line 'test/scripts/psmutant.config.json'),(& $line 'Directory.Build.targets'),(& $line 'docs/x.props.md'),(& $line 'a/test/scripts/psmutant.config.json'),(& $line 'Z.props'))
        foreach($path in 'Directory.Packages.props','src/A/A.csproj','test/scripts/psmutant.config.json','Directory.Build.targets','Z.props'){
            $null=New-QuietTestFile -Path ([IO.Path]::Combine($TestDrive,$path)) -Text ('text of '+$path)
        }
        $previous=& $entry @((& $result 'Git' $old '3' '2'),(& $result 'Vagrant' $older),(& $result 'Docs' $unused)) @(
            [ordered]@{Revision=$old;Entries=@((& $line 'p'))},[ordered]@{Revision=$older;Entries=@((& $line 'q'))},[ordered]@{Revision=$unused;Entries=@()}
        ) @([ordered]@{Revision=$old;Path='Directory.Packages.props';Text='old text'},[ordered]@{Revision=$unused;Path='x.props';Text='unused'})
        $new={param([object[]]$Carried=@(),[string[]]$Fresh=@('Core'),$Previous=$previous)
            New-QuietCiResultEntry -Kind product -Digest ('d'*32) -Context ([ordered]@{kind='product'}) -Previous $Previous -Carried $Carried -Fresh $Fresh -Revision $now -RunId '9' -RunAttempt '4' -CurrentTree $current -WorkspaceRoot $TestDrive
        }
    }

    It 'binds fresh results to this run and keeps the baselines of the current tree in ordinal order' {
        $next=& $new
        $next.SchemaVersion|Should -Be 1
        $next.Kind|Should -BeExactly 'product'
        $next.Digest|Should -BeExactly ('d'*32)
        $next.Context.kind|Should -BeExactly 'product'
        $next.Results.Count|Should -Be 1
        $next.Results[0].Subject|Should -BeExactly 'Core'
        $next.Results[0].Revision|Should -BeExactly $now
        $next.Results[0].RunId|Should -BeExactly '9'
        $next.Results[0].RunAttempt|Should -BeExactly '4'
        $next.Trees.Count|Should -Be 1
        $next.Trees[0].Revision|Should -BeExactly $now
        $next.Trees[0].Entries|Should -BeExactly $current
        @($next.Files|ForEach-Object {$_.Path})|Should -BeExactly @('Directory.Build.targets','Directory.Packages.props','src/A/A.csproj','test/scripts/psmutant.config.json','Z.props')
        @($next.Files|ForEach-Object {$_.Revision}|Sort-Object -Unique)|Should -BeExactly @($now)
        $next.Files[1].Text|Should -BeExactly 'text of Directory.Packages.props'
        Test-QuietCiResultEntry (& $json $next) product ('d'*32)|Should -BeTrue
    }

    It 'carries reused results with their own revision, tree and baselines, and drops what no result refers to' {
        $carried=@($previous.Results[0],$previous.Results[1])
        $next=& $new -Carried $carried
        @($next.Results|ForEach-Object {$_.Subject})|Should -BeExactly @('Core','Git','Vagrant')
        $next.Results[1].Revision|Should -BeExactly $old
        $next.Results[1].RunId|Should -BeExactly '3'
        $next.Results[1].RunAttempt|Should -BeExactly '2'
        $next.Results[1].RunId.GetType().Name|Should -BeExactly 'String'
        @($next.Trees|ForEach-Object {$_.Revision})|Should -BeExactly @($old,$older,$now)
        $next.Trees[0].Entries|Should -BeExactly @((& $line 'p'))
        @($next.Files|Where-Object Revision -CEQ $old|ForEach-Object {$_.Text})|Should -BeExactly @('old text')
        @($next.Files|Where-Object Revision -CEQ $unused).Count|Should -Be 0
        Test-QuietCiResultEntry (& $json $next) product ('d'*32)|Should -BeTrue
    }

    It 'keeps one tree for a carried result of this same commit, with the fresh listing and baselines' {
        $same=& $entry @((& $result 'Git' $now)) @([ordered]@{Revision=$now;Entries=@((& $line 'p'))}) @([ordered]@{Revision=$now;Path='x.props';Text='earlier'})
        $next=& $new -Carried @($same.Results[0]) -Previous $same
        @($next.Results|ForEach-Object {$_.Subject})|Should -BeExactly @('Core','Git')
        $next.Trees.Count|Should -Be 1
        $next.Trees[0].Entries|Should -BeExactly $current
        @($next.Files|ForEach-Object {$_.Path})|Should -Not -Contain 'x.props'
        Test-QuietCiResultEntry (& $json $next) product ('d'*32)|Should -BeTrue
    }

    It 'refuses a carried result whose revision has no tree in the earlier entry' {
        $stray=& $result 'Git' ('A'*40)
        {& $new -Carried @($stray)}|Should -Throw -ExpectedMessage 'CiResultCarriedWithoutEntry'
    }

    It 'stops at a baseline it cannot read, even when its caller goes on after errors' {
        # A save without try stops at its first error. Pester runs every test inside a try, which ends any function at a
        # .NET exception, so the function runs in a runspace of its own where only its own preference decides.
        $root=[IO.Path]::Combine($TestDrive,'unreadable')
        $null=[IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'Directory.Packages.props'))
        $shell=[powershell]::Create()
        try{
            $script='param($Path,$Arguments) $ErrorActionPreference=''Continue''; Import-Module -Name $Path -DisableNameChecking -ErrorAction Stop; New-QuietCiResultEntry @Arguments'
            $arguments=@{Kind='product';Digest=('d'*32);Previous=$null;Fresh=@('Core');Revision=$now;RunId='9';RunAttempt='4';CurrentTree=@((& $line 'Directory.Packages.props'));WorkspaceRoot=$root}
            $null=$shell.AddScript($script).AddParameters(@{Path=$script:library.Path;Arguments=$arguments})
            $output=@($shell.Invoke())
            $shell.HadErrors|Should -BeTrue
            $output.Count|Should -Be 0 -Because 'an entry without the baseline it could not read must not be written'
        }finally{$shell.Dispose()}
    }

    It 'records carried results alone when nothing ran fresh' {
        $next=& $new -Carried @($previous.Results[1]) -Fresh @()
        @($next.Results|ForEach-Object {$_.Subject})|Should -BeExactly @('Vagrant')
        @($next.Trees|ForEach-Object {$_.Revision})|Should -BeExactly @($older)
        $next.Files.Count|Should -Be 0
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='a repeated fresh subject';Carried=@();Fresh=@('Core','Core');Message='CiResultSubjectInvalid: Core'}
        @{Case='an empty fresh subject';Carried=@();Fresh=@('');Message='CiResultSubjectInvalid: '}
        @{Case='a subject both fresh and carried';Carried=@('Git');Fresh=@('Git');Message='CiResultSubjectInvalid: Git'}
    ) {
        $carriedResults=@($previous.Results|Where-Object {$_.Subject -cin $Carried})
        {& $new -Carried $carriedResults -Fresh $Fresh}|Should -Throw -ExpectedMessage $Message
    }

    It 'accepts fresh subjects that differ only by case' {
        @((& $new -Fresh @('Core','core')).Results|ForEach-Object {$_.Subject})|Should -BeExactly @('Core','core')
    }

    It 'refuses carried results without a valid earlier entry' {
        {& $new -Carried @($previous.Results[0]) -Previous $null}|Should -Throw -ExpectedMessage 'CiResultCarriedWithoutEntry'
        $other=& $json $previous;$other.Kind='script-tests'
        {& $new -Carried @($previous.Results[0]) -Previous $other}|Should -Throw -ExpectedMessage 'CiResultCarriedWithoutEntry'
    }

    It 'needs no earlier entry without carried results' {
        (& $new -Previous $null).Results.Count|Should -Be 1
    }

    It 'accepts the 64-character revision of a SHA-256 repository' {
        $next=New-QuietCiResultEntry -Kind product -Digest ('d'*32) -Previous $null -Fresh @('Core') -Revision ('e'*64) -RunId '9' -RunAttempt '4' -CurrentTree $current -WorkspaceRoot $TestDrive
        $next.Results[0].Revision|Should -BeExactly ('e'*64)
    }

    It 'rejects the kind <Kind> and the run <RunId> attempt <RunAttempt> revision <Revision>' -ForEach @(
        @{Kind='Product';RunId='9';RunAttempt='4';Revision=('e'*40);Message='CiResultKindInvalid: Product'}
        @{Kind='product';RunId='09';RunAttempt='4';Revision=('e'*40);Message='*RunId*'}
        @{Kind='product';RunId='9';RunAttempt='4x';Revision=('e'*40);Message='*RunAttempt*'}
        @{Kind='product';RunId='9';RunAttempt='4';Revision=('E'*40);Message='*Revision*'}
        @{Kind='product';RunId='9';RunAttempt='4';Revision=('e'*50);Message='*Revision*'}
    ) {
        {New-QuietCiResultEntry -Kind $Kind -Digest ('d'*32) -Previous $null -Fresh @('Core') -Revision $Revision -RunId $RunId -RunAttempt $RunAttempt -CurrentTree $current -WorkspaceRoot $TestDrive}|Should -Throw -ExpectedMessage $Message
    }

    It 'rejects a current tree it cannot read' {
        {New-QuietCiResultEntry -Kind product -Digest ('d'*32) -Previous $null -Fresh @('Core') -Revision $now -RunId '9' -RunAttempt '4' -CurrentTree @('bad') -WorkspaceRoot $TestDrive}|Should -Throw -ExpectedMessage 'CiResultTreeInvalid'
    }
}

Describe 'Get-QuietScriptTestGreenFiles' {
    It 'keeps each file whose every case passed or was skipped, named after its last test/scripts segment, in ordinal order' {
        $report=& $json ([ordered]@{Incomplete=$false;Cases=@(
            @{File='C:\w\test\scripts\unit\lib\B.Tests.ps1';Result='Passed'}
            @{File='C:\w\test\scripts\unit\lib\B.Tests.ps1';Result='Skipped'}
            @{File='/work/test/scripts/unit/lib/a.Tests.ps1';Result='Passed'}
            @{File='/w/test/scripts/x/test/scripts/unit/lib/C.Tests.ps1';Result='Passed'}
            @{File='/w/test/scripts/unit/lib/Mixed.Tests.ps1';Result='Passed'}
            @{File='/w/test/scripts/unit/lib/Mixed.Tests.ps1';Result='Failed'}
            @{File='/w/test/scripts/unit/lib/Mixed.Tests.ps1';Result='Passed'}
            @{File='/w/test/scripts/unit/lib/NotRun.Tests.ps1';Result='NotRun'}
            @{File='/w/test/scripts/unit/lib/Lower.Tests.ps1';Result='passed'}
            @{File='/w/tests/unit/lib/Outside.Tests.ps1';Result='Passed'}
            @{File='';Result='Passed'}
            @{File='/w/test/scripts/unit/lib/Named.Tests.ps1';Result='Passed'}
            @{File='/w/test/scripts/unit/lib/Located.Tests.ps1';Result='Passed'}
            @{File='/w/test/scripts/unit/lib/Only.Tests.ps1';Result='Skipped'}
            @{File='/test/scripts/unit/Root.Tests.ps1';Result='Passed'}
        );Failures=@(
            @{Name='C:\w\test\scripts\unit\lib\Named.Tests.ps1';File=''}
            @{Name='ignored name';File='/w/test/scripts/unit/lib/Located.Tests.ps1'}
            @{Name='no path';File=''}
        )})
        $files=Get-QuietScriptTestGreenFiles -Report $report
        $files|Should -BeExactly @('unit/Root.Tests.ps1','unit/lib/B.Tests.ps1','unit/lib/C.Tests.ps1','unit/lib/Only.Tests.ps1','unit/lib/a.Tests.ps1')
        $files.GetType().Name|Should -BeExactly 'String[]'
    }

    It 'returns an empty array for <Case>' -ForEach @(
        @{Case='an incomplete run';Incomplete=$true}
        @{Case='an unknown completeness';Incomplete='false'}
        @{Case='a missing completeness';Incomplete=$null}
    ) {
        $report=& $json ([ordered]@{Incomplete=$Incomplete;Cases=@(@{File='/w/test/scripts/unit/A.Tests.ps1';Result='Passed'});Failures=@()})
        $files=Get-QuietScriptTestGreenFiles -Report $report
        $files.GetType().Name|Should -BeExactly 'String[]'
        $files.Count|Should -Be 0
    }

    It 'returns one green file as an array' {
        $report=& $json ([ordered]@{Incomplete=$false;Cases=@(@{File='/w/test/scripts/unit/A.Tests.ps1';Result='Passed'});Failures=@()})
        $files=Get-QuietScriptTestGreenFiles -Report $report
        $files.GetType().Name|Should -BeExactly 'String[]'
        $files|Should -BeExactly @('unit/A.Tests.ps1')
    }
}

Describe 'Test-QuietScriptTestCoverageGreen' {
    It 'accepts a successful run of every script test that met its coverage target' {
        $report=& $json ([ordered]@{State='Success';Partial=$false;Coverage=[ordered]@{Percent=100;Target=100;Met=$true}})
        $green=Test-QuietScriptTestCoverageGreen -Report $report
        $green|Should -BeOfType [bool]
        $green|Should -BeTrue
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='a failed run';Report=[ordered]@{State='Failed';Partial=$false;Coverage=@{Met=$true}}}
        @{Case='a state in another case';Report=[ordered]@{State='success';Partial=$false;Coverage=@{Met=$true}}}
        @{Case='a missing state';Report=[ordered]@{Partial=$false;Coverage=@{Met=$true}}}
        @{Case='a partial run';Report=[ordered]@{State='Success';Partial=$true;Coverage=@{Met=$true}}}
        @{Case='an unknown partiality';Report=[ordered]@{State='Success';Partial='false';Coverage=@{Met=$true}}}
        @{Case='a missing partiality';Report=[ordered]@{State='Success';Coverage=@{Met=$true}}}
        @{Case='a run without coverage';Report=[ordered]@{State='Success';Partial=$false;Coverage=$null}}
        @{Case='a report without the coverage key';Report=[ordered]@{State='Success';Partial=$false}}
        @{Case='a coverage below its target';Report=[ordered]@{State='Success';Partial=$false;Coverage=@{Met=$false}}}
        @{Case='a coverage without a verdict';Report=[ordered]@{State='Success';Partial=$false;Coverage=@{Percent=100}}}
        @{Case='a verdict that is not a Boolean';Report=[ordered]@{State='Success';Partial=$false;Coverage=@{Met='true'}}}
    ) {
        $green=Test-QuietScriptTestCoverageGreen -Report (& $json $Report)
        $green|Should -BeOfType [bool]
        $green|Should -BeFalse
    }
}

Describe 'Read-QuietCiResultReuseReceipts' {
    BeforeAll {
        $receipt={param([hashtable]$Edit=@{})
            $value=[ordered]@{SchemaVersion=1;Kind='product';Job='windows-Git';Results=@([ordered]@{Subject='Git';Revision=('a'*40);RunId='5';RunAttempt='1'})}
            foreach($key in $Edit.Keys){$value[$key]=$Edit[$key]}
            ConvertTo-Json -InputObject $value -Depth 8
        }
        # A valid receipt padded with spaces to an exact number of bytes, written as bytes so no newline is rewritten.
        $sized={param([int]$Length)
            $bytes=[Text.Encoding]::UTF8.GetBytes((& $receipt))
            [byte[]]($bytes+([byte[]]@(0x20)*($Length-$bytes.Length)))
        }
    }

    It 'reads nothing from a missing directory' {
        $receipts=Read-QuietCiResultReuseReceipts -Directory ([IO.Path]::Combine($TestDrive,'missing'))
        $receipts.GetType().Name|Should -BeExactly 'Object[]'
        $receipts.Count|Should -Be 0
    }

    It 'reads every receipt below the directory in path order, and only JSON files' {
        $root=[IO.Path]::Combine($TestDrive,'receipts')
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($root,'b','z.json')) -Text (& $receipt @{Job='second'})
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($root,'a.json')) -Text (& $receipt @{Job='first'})
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($root,'notes.txt')) -Text 'not a receipt'
        $receipts=Read-QuietCiResultReuseReceipts -Directory $root
        @($receipts|ForEach-Object {$_.Job})|Should -BeExactly @('first','second')
    }

    It 'reads a receipt of a SHA-256 repository' {
        $root=[IO.Path]::Combine($TestDrive,'long')
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($root,'a.json')) -Text (& $receipt @{Results=@(@{Subject='Git';Revision=('a'*64);RunId='5';RunAttempt='1'})})
        (Read-QuietCiResultReuseReceipts -Directory $root)[0].Results[0].Revision|Should -BeExactly ('a'*64)
    }

    It 'returns one receipt as an array' {
        $root=[IO.Path]::Combine($TestDrive,'one')
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($root,'a.json')) -Text (& $receipt)
        $receipts=Read-QuietCiResultReuseReceipts -Directory $root
        $receipts.GetType().Name|Should -BeExactly 'Object[]'
        $receipts.Count|Should -Be 1
    }

    It 'fails closed on <Case>' -ForEach @(
        @{Case='another schema';Edit=@{SchemaVersion=2}}
        @{Case='an unknown kind';Edit=@{Kind='Product'}}
        @{Case='a job that is no text';Edit=@{Job=5}}
        @{Case='an empty job';Edit=@{Job=''}}
        @{Case='no result';Edit=@{Results=@()}}
        @{Case='a subject that is no text';Edit=@{Results=@(@{Subject=5;Revision=('a'*40);RunId='5'})}}
        @{Case='a short revision';Edit=@{Results=@(@{Subject='Git';Revision=('a'*39);RunId='5'})}}
        @{Case='a revision between both lengths';Edit=@{Results=@(@{Subject='Git';Revision=('a'*50);RunId='5'})}}
        @{Case='a revision with text after it';Edit=@{Results=@(@{Subject='Git';Revision=('a'*40+'x');RunId='5'})}}
        @{Case='an upper-case revision';Edit=@{Results=@(@{Subject='Git';Revision=('A'*40);RunId='5'})}}
        @{Case='a run identifier of zero';Edit=@{Results=@(@{Subject='Git';Revision=('a'*40);RunId='0'})}}
        @{Case='a run identifier with text after it';Edit=@{Results=@(@{Subject='Git';Revision=('a'*40);RunId='5x'})}}
    ) {
        $root=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($root,'bad.json')) -Text (& $receipt $Edit)
        {Read-QuietCiResultReuseReceipts -Directory $root}|Should -Throw -ExpectedMessage 'CiResultReuseReceiptInvalid: bad.json'
    }

    It 'fails closed on <Case>' -ForEach @(
        @{Case='text that is no JSON';Bytes=[Text.Encoding]::UTF8.GetBytes('{')}
        @{Case='a byte that is no UTF-8';Bytes=[byte[]]@(0x7B,0x22,0xFF,0x22,0x7D)}
        @{Case='one byte over 1 MiB';Bytes=$null}
    ) {
        $root=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $null=[IO.Directory]::CreateDirectory($root)
        $bytes=if($Bytes){$Bytes}else{& $sized 1048577}
        [IO.File]::WriteAllBytes([IO.Path]::Combine($root,'bad.json'),$bytes)
        {Read-QuietCiResultReuseReceipts -Directory $root}|Should -Throw -ExpectedMessage 'CiResultReuseReceiptInvalid: bad.json'
    }

    It 'accepts a receipt of exactly 1 MiB' {
        $root=[IO.Path]::Combine($TestDrive,'limit')
        $null=[IO.Directory]::CreateDirectory($root)
        [IO.File]::WriteAllBytes([IO.Path]::Combine($root,'limit.json'),(& $sized 1048576))
        (Read-QuietCiResultReuseReceipts -Directory $root).Count|Should -Be 1
    }
}
