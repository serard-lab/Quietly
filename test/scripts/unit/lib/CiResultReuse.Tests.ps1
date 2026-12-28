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

    It 'knows the kind <Kind>' -ForEach @(@{Kind='product'};@{Kind='core-independence'};@{Kind='engine-coverage'};@{Kind='script-tests'};@{Kind='script-mutation'}) {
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

    It 'reuses engine coverage unless the change reaches Core in its exact case: <Case>' -ForEach @(
        @{Case='Core';Suites=@('Core');Reused=$false}
        @{Case='core in another case';Suites=@('core');Reused=$true}
        @{Case='another suite';Suites=@('Git');Reused=$true}
    ) {
        $script:impactByRevision['src/Git/a.cs']=[pscustomobject]@{Suites=$Suites}
        $saved=& $entry @((& $result 'Core' $old)) $trees -Kind engine-coverage
        $reuse=Get-QuietCiResultReuse -WorkspaceRoot $TestDrive -Entry $saved -Kind engine-coverage -Digest ('d'*32) -Subject @('Core') -CurrentTree $current
        ($reuse.Reused.Count -eq 1)|Should -Be $Reused
        $reuse.Reason|Should -BeExactly $(if($Reused){'Reused'}else{'Affected'})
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

Describe 'Get-QuietCiResultCoverageGroupReuse' {
    BeforeAll {
        $old=& $sha 'a';$older=& $sha 'b'
        $files=@('unit/A.Tests.ps1','unit/B.Tests.ps1','unit/C.Tests.ps1','integration/D.Tests.ps1')
        # The tree of the recorded coverage: two measured libraries, an entry script and a test file.
        $base=@((& $line 'scripts/lib/A.psm1'),(& $line 'scripts/lib/B.psm1'),(& $line 'scripts/Invoke-Thing.ps1'),(& $line 'test/scripts/unit/A.Tests.ps1'))
        # This tree after a change: each named path has another object, or is new.
        $after={param([string[]]$Changed)[string[]]@(@($base|Where-Object {$_.Split("`t")[1] -cnotin $Changed})+@($Changed|ForEach-Object {& $line $_ ('b'*40)}))}
        $firstGroup=[ordered]@{Files=@('unit/A.Tests.ps1','unit/B.Tests.ps1');Executed=@('lib\A.psm1:1:1:1:5','lib/Shared.psm1:2:1:2:9')}
        $secondGroup=[ordered]@{Files=@('unit/C.Tests.ps1');Executed=@('lib/B.psm1:3:1:3:4')}
        $thirdGroup=[ordered]@{Files=@('integration/D.Tests.ps1');Executed=@()}
        # An entry of the script tests that recorded every file and the coverage at one revision, with its groups.
        $saved={param([object[]]$Recorded=@($firstGroup,$secondGroup,$thirdGroup),[string[]]$Subjects=($files+'coverage'),[object[]]$Trees=@([ordered]@{Revision=$old;Entries=$base}),[hashtable]$Revisions=@{},[switch]$NoGroups,[string]$Kind='script-tests')
            $value=[ordered]@{SchemaVersion=1;Kind=$Kind;Digest=('d'*32);Context=@{};Results=@($Subjects|ForEach-Object {& $result $_ $(if($Revisions.ContainsKey($_)){$Revisions[$_]}else{$old})});Trees=$Trees;Files=@()}
            if(!$NoGroups){$value['CoverageGroups']=$Recorded}
            & $json $value
        }
        $partition={param($Entry,[string[]]$Changed,[string[]]$File=$files,[string]$Digest=('d'*32))
            Get-QuietCiResultCoverageGroupReuse -WorkspaceRoot $script:workspace -Entry $Entry -Digest $Digest -File $File -CurrentTree (& $after $Changed)
        }
        # Every file runs and no earlier command is kept.
        $measuresEveryFile={param($Reuse,[string]$Reason,[string[]]$File=$files)
            $Reuse.Reason|Should -BeExactly ('CoverageGroupsUnavailable: '+$Reason)
            $Reuse.Run|Should -BeExactly $File
            $Reuse.Run.GetType().Name|Should -BeExactly 'String[]'
            $Reuse.Reused.Count|Should -Be 0
            $Reuse.Groups.Count|Should -Be 0
        }
    }
    BeforeEach {
        $script:workspace=[IO.Path]::Combine($TestDrive,'workspace')
        $script:targets=$null
        Mock Get-QuietScriptsCoverageTargets -ModuleName CiResultReuse {
            $script:targets=@{TestsRoot=$TestsRoot;ScriptsRoot=$ScriptsRoot}
            # The second path holds a backslash on every host, as a Windows host writes each of them.
            [pscustomobject]@{Threshold=100;Paths=[string[]]@([IO.Path]::Combine($ScriptsRoot,'lib','A.psm1'),($ScriptsRoot+[IO.Path]::DirectorySeparatorChar+'lib\B.psm1'))}
        }
        # The change selects the test file of A alone, whatever its paths.
        $script:impact=[pscustomobject]@{Suites=@();ToolingScope='scripts';TestFiles=@('unit/A.Tests.ps1');MutationTargets=@();ScriptsChanged=$true}
        $script:impactPaths=[Collections.Generic.List[object]]::new()
        Mock Get-QuietCiResultImpact -ModuleName CiResultReuse {$script:impactPaths.Add($ChangedPaths);$script:impact}
    }

    It 'keeps the groups whose files are all reusable and measures the files of the others again' {
        $memo=@{}
        $reuse=Get-QuietCiResultCoverageGroupReuse -WorkspaceRoot $script:workspace -Entry (& $saved) -Digest ('d'*32) -File $files -CurrentTree (& $after @('test/scripts/unit/A.Tests.ps1')) -ImpactByRevision $memo
        $reuse.Reason|Should -BeExactly 'CoverageGroups'
        $reuse.Run|Should -BeExactly @('unit/A.Tests.ps1','unit/B.Tests.ps1') -Because 'B is reusable, but the process that measured it also ran A'
        $reuse.Run.GetType().Name|Should -BeExactly 'String[]'
        @($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('unit/C.Tests.ps1','integration/D.Tests.ps1')
        $reuse.Reused[0].Revision|Should -BeExactly $old
        $reuse.Groups.Count|Should -Be 2
        $reuse.Groups[0].Files|Should -BeExactly @('unit/C.Tests.ps1')
        $reuse.Groups[0].Executed|Should -BeExactly @('lib/B.psm1:3:1:3:4')
        $reuse.Groups[1].Files|Should -BeExactly @('integration/D.Tests.ps1')
        $script:targets.TestsRoot|Should -BeExactly ([IO.Path]::Combine($script:workspace,'test','scripts'))
        $script:targets.ScriptsRoot|Should -BeExactly ([IO.Path]::Combine($script:workspace,'scripts'))
        $script:impactPaths.Count|Should -Be 1 -Because 'every result is of one revision'
        $script:impactPaths[0]|Should -BeExactly @('test/scripts/unit/A.Tests.ps1')
        @($memo.Keys)|Should -BeExactly @($old)
    }

    It 'returns one file to measure as an array, without a memo of its own' {
        $entryOfTwo=& $saved -Recorded @([ordered]@{Files=@('unit/A.Tests.ps1');Executed=@()},[ordered]@{Files=@('unit/C.Tests.ps1');Executed=@()}) -Subjects @('unit/A.Tests.ps1','unit/C.Tests.ps1','coverage')
        $reuse=& $partition $entryOfTwo @('test/scripts/unit/A.Tests.ps1') @('unit/A.Tests.ps1','unit/C.Tests.ps1')
        $reuse.Reason|Should -BeExactly 'CoverageGroups'
        $reuse.Run.GetType().Name|Should -BeExactly 'String[]'
        $reuse.Run|Should -BeExactly @('unit/A.Tests.ps1')
        @($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('unit/C.Tests.ps1')
    }

    It 'discards a group that executed a library changed since the coverage, which no selection rule reached: <Case>' -ForEach @(
        @{Case='a command written with slashes';Changed='scripts/lib/B.psm1';Second='lib/B.psm1:3:1:3:4';Run=@('unit/C.Tests.ps1');Kept=@('unit/A.Tests.ps1','integration/D.Tests.ps1')}
        @{Case='a command written with backslashes';Changed='scripts/lib/A.psm1';Second='lib/B.psm1:3:1:3:4';Run=@('unit/A.Tests.ps1','unit/B.Tests.ps1');Kept=@('unit/C.Tests.ps1','integration/D.Tests.ps1')}
        @{Case='a command written in another case';Changed='scripts/lib/B.psm1';Second='LIB/b.PSM1:3:1:3:4';Run=@('unit/C.Tests.ps1');Kept=@('unit/A.Tests.ps1','integration/D.Tests.ps1')}
        @{Case='a command after one of another library';Changed='scripts/lib/B.psm1';Second=@('lib/Other.psm1:1:1:1:2','lib\B.psm1:3:1:3:4');Run=@('unit/C.Tests.ps1');Kept=@('unit/A.Tests.ps1','integration/D.Tests.ps1')}
    ) {
        # No test file is selected: only the commands show that the process ran the library.
        $script:impact=[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@();MutationTargets=@();ScriptsChanged=$true}
        $reuse=& $partition (& $saved -Recorded @($firstGroup,[ordered]@{Files=@('unit/C.Tests.ps1');Executed=@($Second)},$thirdGroup)) @($Changed)
        $reuse.Reason|Should -BeExactly 'CoverageGroups'
        $reuse.Run|Should -BeExactly $Run
        @($reuse.Groups|ForEach-Object {$_.Files[0]})|Should -BeExactly $Kept
    }

    It 'keeps a group whose commands only hold the name of a changed library after their first field' {
        $script:impact=[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@();MutationTargets=@();ScriptsChanged=$true}
        $reuse=& $partition (& $saved -Recorded @($firstGroup,$secondGroup,[ordered]@{Files=@('integration/D.Tests.ps1');Executed=@('lib/Other.psm1:lib/B.psm1','3:lib/B.psm1')})) @('scripts/lib/B.psm1')
        $reuse.Run|Should -BeExactly @('unit/C.Tests.ps1')
        @($reuse.Groups|ForEach-Object {$_.Files[0]})|Should -BeExactly @('unit/A.Tests.ps1','integration/D.Tests.ps1')
    }

    It 'measures every file after a change of <Path>, which no recorded command can show' -ForEach @(
        @{Path='scripts/Invoke-Thing.ps1'};@{Path='scripts/New.ps1'};@{Path='scripts/lib/Unmeasured.psm1'};@{Path='scripts/LIB/A.psm1'}
        @{Path='Docs/guide.txt'};@{Path='a/docs/guide.txt'};@{Path='notes.mdx'};@{Path='src/Core/a.cs'}
        @{Path='test/scripts/unit/a.tests.ps1'};@{Path='test/scripts/Unit/A.Tests.ps1'};@{Path='test/scripts/unit/A.Tests.ps1.bak'};@{Path='x/test/scripts/unit/A.Tests.ps1'}
        @{Path='test/scripts/support/TestWorkspace.psm1'};@{Path='test/scripts/coverage.targets.psd1'}
    ) {
        $reuse=& $partition (& $saved) @($Path)
        & $measuresEveryFile $reuse ('CiCoverageSharedInputChanged: '+$Path)
        Should -Invoke Get-QuietCiResultImpact -ModuleName CiResultReuse -Times 0 -Exactly
    }

    It 'reads past a change of <Path>, which no script test reads' -ForEach @(
        @{Path='docs/guide.txt'};@{Path='docs/scripts/lib/A.cs'};@{Path='README.MD'};@{Path='src/Core/README.md'};@{Path='test/scripts/integration/workflows/Other.Tests.ps1'}
    ) {
        $reuse=& $partition (& $saved) @($Path,'test/scripts/unit/A.Tests.ps1')
        $reuse.Reason|Should -BeExactly 'CoverageGroups'
        $reuse.Run|Should -BeExactly @('unit/A.Tests.ps1','unit/B.Tests.ps1')
    }

    It 'measures every file with <Case>' -ForEach @(
        @{Case='no entry';Entry={$null};Digest=('d'*32)}
        @{Case='an entry of another context';Entry={& $saved};Digest=('e'*32)}
        @{Case='an entry of another kind';Entry={& $saved -Kind product};Digest=('d'*32)}
    ) {
        $reuse=& $partition (& $Entry) @('test/scripts/unit/A.Tests.ps1') $files $Digest
        & $measuresEveryFile $reuse 'CiCoverageEntryInvalid'
    }

    It 'measures every file when the entry recorded <Case>' -ForEach @(
        @{Case='no group';Entry={& $saved -NoGroups}}
        @{Case='groups that are null';Entry={$value=& $saved;$value.CoverageGroups=$null;$value}}
        @{Case='groups without the coverage';Entry={& $saved -Subjects $files}}
        @{Case='groups with a coverage named in another case';Entry={& $saved -Subjects ($files+'Coverage')}}
    ) {
        $reuse=& $partition (& $Entry) @('test/scripts/unit/A.Tests.ps1')
        & $measuresEveryFile $reuse 'CiCoverageGroupsMissing'
    }

    It 'measures every file when the entry recorded <Case>' -ForEach @(
        @{Case='a group without a file';Recorded={@($firstGroup,$secondGroup,$thirdGroup,[ordered]@{Files=@();Executed=@()})};Reason='CiCoverageGroupInvalid'}
        @{Case='a group whose commands are text';Recorded={@($firstGroup,$secondGroup,[ordered]@{Files=@('integration/D.Tests.ps1');Executed='lib/Other.psm1:1:1:1:1'})};Reason='CiCoverageGroupInvalid'}
        @{Case='a group whose commands are null';Recorded={@($firstGroup,$secondGroup,[ordered]@{Files=@('integration/D.Tests.ps1');Executed=$null})};Reason='CiCoverageGroupInvalid'}
        @{Case='a file in two groups';Recorded={@($firstGroup,$secondGroup,$thirdGroup,[ordered]@{Files=@('unit/C.Tests.ps1');Executed=@()})};Reason='CiCoverageFileInvalid: unit/C.Tests.ps1'}
        @{Case='a file that is no longer a script test';Recorded={@($firstGroup,$secondGroup,$thirdGroup,[ordered]@{Files=@('unit/Gone.Tests.ps1');Executed=@()})};Reason='CiCoverageFileInvalid: unit/Gone.Tests.ps1'}
        @{Case='a file in another case';Recorded={@($firstGroup,$secondGroup,[ordered]@{Files=@('integration/d.Tests.ps1');Executed=@()})};Reason='CiCoverageFileInvalid: integration/d.Tests.ps1'}
        @{Case='no group at all';Recorded={,@()};Reason='CiCoveragePartitionUnavailable'}
    ) {
        $reuse=& $partition (& $saved -Recorded (& $Recorded)) @('test/scripts/unit/A.Tests.ps1')
        & $measuresEveryFile $reuse $Reason
    }

    It 'measures every file when a script test file is in no recorded group' {
        $every=$files+'unit/E.Tests.ps1'
        $reuse=& $partition (& $saved) @('test/scripts/unit/A.Tests.ps1') $every
        & $measuresEveryFile $reuse 'CiCoveragePartitionUnavailable' $every
    }

    It 'measures every file when no group stands' {
        $script:impact=[pscustomobject]@{Suites=@();ToolingScope='full';TestFiles=@();MutationTargets=@();ScriptsChanged=$true}
        & $measuresEveryFile (& $partition (& $saved) @('test/scripts/unit/A.Tests.ps1')) 'CiCoveragePartitionUnavailable'
    }

    It 'measures every file when every group stands, which leaves no process to count the commands of this tree' {
        $script:impact=[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@();MutationTargets=@();ScriptsChanged=$false}
        & $measuresEveryFile (& $partition (& $saved) @('docs/guide.txt')) 'CiCoveragePartitionUnavailable'
    }

    It 'tells a file to measure from one of a standing group that differs only by case' {
        $two=@('unit/A.Tests.ps1','unit/a.Tests.ps1')
        $script:impact=[pscustomobject]@{Suites=@();ToolingScope='scripts';TestFiles=@('unit/a.Tests.ps1');MutationTargets=@();ScriptsChanged=$true}
        $entryOfTwo=& $saved -Recorded @([ordered]@{Files=@('unit/A.Tests.ps1');Executed=@()},[ordered]@{Files=@('unit/a.Tests.ps1');Executed=@()}) -Subjects ($two+'coverage')
        $reuse=& $partition $entryOfTwo @('test/scripts/unit/a.Tests.ps1') $two
        $reuse.Reason|Should -BeExactly 'CoverageGroups'
        $reuse.Run|Should -BeExactly @('unit/a.Tests.ps1')
        @($reuse.Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('unit/A.Tests.ps1')
    }

    It 'reads the change since the tree of the coverage, not since the tree of a file it carried' {
        # The files of the two standing groups were measured before the entry script existed: the coverage was joined after.
        $earlier=[ordered]@{Revision=$older;Entries=@($base|Where-Object {$_ -cnotmatch 'Invoke-Thing'})}
        $entryOfTwoTrees=& $saved -Trees @($earlier,[ordered]@{Revision=$old;Entries=$base}) -Revisions @{'unit/C.Tests.ps1'=$older;'integration/D.Tests.ps1'=$older}
        $reuse=& $partition $entryOfTwoTrees @('test/scripts/unit/A.Tests.ps1')
        $reuse.Reason|Should -BeExactly 'CoverageGroups'
        $reuse.Run|Should -BeExactly @('unit/A.Tests.ps1','unit/B.Tests.ps1')
        $script:impactPaths.Count|Should -Be 2
    }

    It 'measures every file when the change cannot be read' {
        Mock Get-QuietCiResultImpact -ModuleName CiResultReuse {throw 'CiImpactPathInvalid'}
        & $measuresEveryFile (& $partition (& $saved) @('test/scripts/unit/A.Tests.ps1')) 'CiCoveragePartitionUnavailable'
        $unreadable=Get-QuietCiResultCoverageGroupReuse -WorkspaceRoot $script:workspace -Entry (& $saved) -Digest ('d'*32) -File $files -CurrentTree @('bad')
        & $measuresEveryFile $unreadable 'CiResultTreeInvalid'
    }
}

Describe 'Get-QuietCiResultEvidenceRefusal' {
    BeforeEach {
        $script:evidence=[IO.Path]::Combine($TestDrive,'evidence-'+[guid]::NewGuid().ToString('N'))
        $script:resultPath=New-QuietTestFile -Path ([IO.Path]::Combine($script:evidence,'result.json')) -Text '{"Score":100}'
        $script:hash=(Get-FileHash -LiteralPath $script:resultPath -Algorithm SHA256).Hash
        $script:missing=[IO.Path]::Combine($TestDrive,'missing-'+[guid]::NewGuid().ToString('N'))
    }

    It 'restores the evidence of a <Kind> result from its directory and refuses it without one' -ForEach @(
        @{Kind='product'};@{Kind='core-independence'};@{Kind='script-mutation'}
    ) {
        $saved=[pscustomobject]@{SchemaVersion=1}
        Get-QuietCiResultEvidenceRefusal -Kind $Kind -Entry $saved -Directory $script:evidence|Should -BeNullOrEmpty
        Get-QuietCiResultEvidenceRefusal -Kind $Kind -Entry $saved -Directory $script:missing|Should -BeExactly 'EvidenceMissing'
    }

    It 'restores a script mutation batch whose result has the recorded hash' {
        Get-QuietCiResultEvidenceRefusal -Kind script-mutation -Entry ([pscustomobject]@{ResultHash=$script:hash}) -Directory $script:evidence|Should -BeNullOrEmpty
    }

    It 'refuses a script mutation batch with <Case>' -ForEach @(
        @{Case='a result that changed';Hash={'0'*64};Directory={$script:evidence}}
        @{Case='a hash in another case';Hash={$script:hash.ToLowerInvariant()};Directory={$script:evidence}}
        @{Case='an empty hash';Hash={''};Directory={$script:evidence}}
        @{Case='no result';Hash={$script:hash};Directory={[IO.File]::Delete($script:resultPath);$script:evidence}}
        @{Case='no directory';Hash={$script:hash};Directory={$script:missing}}
    ) {
        Get-QuietCiResultEvidenceRefusal -Kind script-mutation -Entry ([pscustomobject]@{ResultHash=(& $Hash)}) -Directory (& $Directory)|Should -BeExactly 'MutationEvidenceInvalid'
    }

    It 'compares the hash of a script mutation batch only: a <Kind> is restored with its directory' -ForEach @(
        @{Kind='product'};@{Kind='Script-Mutation'}
    ) {
        Get-QuietCiResultEvidenceRefusal -Kind $Kind -Entry ([pscustomobject]@{ResultHash=('0'*64)}) -Directory $script:evidence|Should -BeNullOrEmpty
    }
}

Describe 'Get-QuietCiResultEngineCoverage' {
    BeforeAll {
        $rid=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        $old=& $sha 'a';$now=& $sha 'e'
        # The evidence that a measurement saved: its report with the hash of its points, and the points.
        $measurement={param([scriptblock]$Change)
            $points=New-QuietTestFile -Path ([IO.Path]::Combine($script:evidence,'coverage','points.json')) -Text '{"SchemaVersion":1,"Files":{}}'
            $document=[ordered]@{SchemaVersion=1;Revision=$old;Host=$rid;StartedUtc='2026-12-21T00:00:00.0000000Z'
                Coverage=[ordered]@{Outcome='Success';Json='coverage/coverage.json';Cobertura='coverage/coverage.cobertura.xml';Points='coverage/points.json'}
                PointsHash=(Get-FileHash -LiteralPath $points -Algorithm SHA256).Hash}
            if($Change){$null=& $Change $document}
            $null=New-QuietTestFile -Path ([IO.Path]::Combine($script:evidence,'engine-qualification.json')) -Text (ConvertTo-Json -InputObject $document -Depth 8)
        }
        $origin=[pscustomobject](& $result 'Core' $old '7' '2')
        $restore={param([object[]]$Result=@($origin))Get-QuietCiResultEngineCoverage -Directory $script:evidence -Result $Result -Revision $now -RunDirectory 'artifacts/engine-coverage'}
    }
    BeforeEach {
        $script:evidence=[IO.Path]::Combine($TestDrive,'engine-'+[guid]::NewGuid().ToString('N'))
    }

    It 'returns the saved report for this revision, naming the result it reuses and no Coverlet file' {
        & $measurement
        $document=& $restore
        $document['Revision']|Should -BeExactly $now
        $document['RunDirectory']|Should -BeExactly 'artifacts/engine-coverage'
        $document['Reused'].Subject|Should -BeExactly 'Core'
        $document['Reused'].Revision|Should -BeExactly $old
        $document['Reused'].RunId|Should -BeExactly '7'
        $document['Host']|Should -BeExactly $rid
        $document['StartedUtc']|Should -BeExactly '2026-12-21T00:00:00.0000000Z' -Because 'a date is kept as the text the measurement wrote'
        $document['Coverage']['Outcome']|Should -BeExactly 'Success'
        $document['Coverage']['Points']|Should -BeExactly 'coverage/points.json'
        $document['Coverage'].Contains('Json')|Should -BeTrue
        $document['Coverage']['Json']|Should -BeNullOrEmpty
        $document['Coverage'].Contains('Cobertura')|Should -BeTrue
        $document['Coverage']['Cobertura']|Should -BeNullOrEmpty
    }

    It 'returns nothing for <Case>' -ForEach @(
        @{Case='a report of another revision';Change={param($d)$d.Revision='b'*40}}
        @{Case='a revision in another case';Change={param($d)$d.Revision='A'*40}}
        @{Case='a report of another host';Change={param($d)$d.Host='other-x64'}}
        @{Case='a host in another case';Change={param($d)$d.Host=$d.Host.ToUpperInvariant()}}
        @{Case='a measurement that failed';Change={param($d)$d.Coverage.Outcome='Failed'}}
        @{Case='an outcome in another case';Change={param($d)$d.Coverage.Outcome='success'}}
        @{Case='points kept elsewhere';Change={param($d)$d.Coverage.Points='other/points.json'}}
        @{Case='a points path in another case';Change={param($d)$d.Coverage.Points='Coverage/points.json'}}
        @{Case='points that changed';Change={param($d)$d.PointsHash='0'*64}}
        @{Case='a points hash in another case';Change={param($d)$d.PointsHash=$d.PointsHash.ToLowerInvariant()}}
        @{Case='a report without the hash of its points';Change={param($d)$d.Remove('PointsHash')}}
        @{Case='a report without coverage';Change={param($d)$d.Coverage=$null}}
    ) {
        & $measurement $Change
        & $restore|Should -BeNullOrEmpty
    }

    It 'returns nothing for <Case>' -ForEach @(
        @{Case='no result';Result=@()}
        @{Case='two results';Result=@([pscustomobject]@{Subject='Core';Revision=('a'*40)},[pscustomobject]@{Subject='Core';Revision=('a'*40)})}
    ) {
        & $measurement
        & $restore $Result|Should -BeNullOrEmpty
    }

    It 'returns nothing without <Case>' -ForEach @(
        @{Case='its report';Remove='engine-qualification.json'}
        @{Case='its points';Remove='coverage/points.json'}
    ) {
        & $measurement
        [IO.File]::Delete([IO.Path]::Combine($script:evidence,$Remove))
        & $restore|Should -BeNullOrEmpty
    }

    It 'returns nothing for a report that is no JSON' {
        & $measurement
        $null=New-QuietTestFile -Path ([IO.Path]::Combine($script:evidence,'engine-qualification.json')) -Text '{"Revision":'
        & $restore|Should -BeNullOrEmpty
    }
}

Describe 'Get-QuietCiResultMutationPlan' {
    BeforeAll {
        $old=& $sha 'a'
        $current=@((& $line 'scripts/lib/A.psm1' ('2'*40)),(& $line 'docs/a.md'))
        $earlierTree=[ordered]@{Revision=$old;Entries=@((& $line 'scripts/lib/A.psm1' ('1'*40)),(& $line 'docs/a.md'))}
        $jobContext=[ordered]@{workers='4';image_os='ubuntu24'}
        # The digest of the job of one batch: the shared context and the name of the batch.
        $digestOf={param([string]$Batch,[Collections.IDictionary]$Shared=$jobContext)
            $own=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            foreach($key in $Shared.Keys){$own[[string]$key]=$Shared[$key]}
            $own['batch']=$Batch
            (Get-QuietCiResultContext -Kind script-mutation -Context $own).Digest
        }
        # Writes the entry and the result of one batch of an earlier matrix, and returns its directory.
        $seed={param([string]$Name,[string[]]$Targets,[string]$Directory=$Name,[scriptblock]$Change,[Collections.IDictionary]$Shared=$jobContext)
            $root=[IO.Path]::Combine($script:matrix,$Directory)
            $resultPath=New-QuietTestFile -Path ([IO.Path]::Combine($root,'result.json')) -Text ('{"Batch":"'+$Name+'"}')
            $value=[ordered]@{SchemaVersion=1;Kind='script-mutation';Digest=(& $digestOf $Name $Shared);Context=[ordered]@{batch=$Name};Results=@($Targets|ForEach-Object {& $result $_ $old});Trees=@($earlierTree);Files=@();ResultHash=(Get-FileHash -LiteralPath $resultPath -Algorithm SHA256).Hash}
            if($Change){$null=& $Change $value}
            $null=New-QuietTestFile -Path ([IO.Path]::Combine($root,'matrix-entry.json')) -Text (ConvertTo-Json -InputObject $value -Depth 16)
            $root
        }
        $rows=@(
            [pscustomobject]@{name='batch-01';os='ubuntu-24.04';targets=@('A','B')}
            [pscustomobject]@{name='windows-01';os='windows-2025';targets=@('W')}
            [pscustomobject]@{name='batch-02';os='ubuntu-24.04';targets=@('C')}
        )
        $plan={param([object[]]$Row=$rows,[string]$Os='ubuntu-24.04',[Collections.IDictionary]$Shared=$jobContext)
            ,@(Get-QuietCiResultMutationPlan -WorkspaceRoot $TestDrive -Directory $script:matrix -Row $Row -Os $Os -Context $Shared -CurrentTree $current)
        }
    }
    BeforeEach {
        $script:matrix=[IO.Path]::Combine($TestDrive,'matrix-'+[guid]::NewGuid().ToString('N'))
        $script:impact=[pscustomobject]@{Suites=@();ToolingScope='none';TestFiles=@();MutationTargets=@();ScriptsChanged=$true}
        Mock Get-QuietCiResultImpact -ModuleName CiResultReuse {$script:impact}
        Mock Write-Host -ModuleName CiResultReuse {}
    }

    It 'reuses the batch of this runner whose earlier entry and result still stand, in the order of the rows' {
        $directory=& $seed 'batch-01' @('A','B')
        $null=& $seed 'windows-01' @('W')
        $planned=& $plan
        $planned.Count|Should -Be 2
        $planned[0].Name|Should -BeExactly 'batch-01'
        [object]::ReferenceEquals($planned[0].Row,$rows[0])|Should -BeTrue
        $planned[0].Digest|Should -BeExactly (& $digestOf 'batch-01')
        $planned[0].Directory|Should -BeExactly $directory
        @($planned[0].Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('A','B')
        $planned[0].Reused[0].Revision|Should -BeExactly $old
        $planned[1].Name|Should -BeExactly 'batch-02'
        [object]::ReferenceEquals($planned[1].Row,$rows[2])|Should -BeTrue
        $planned[1].Digest|Should -BeExactly (& $digestOf 'batch-02')
        $planned[1].Directory|Should -BeNullOrEmpty
        $planned[1].Reused.GetType().Name|Should -BeExactly 'Object[]'
        $planned[1].Reused.Count|Should -Be 0
        Should -Invoke Write-Host -ModuleName CiResultReuse -Times 0 -Exactly -Because 'only the entries of the matrix are read, and each can be'
    }

    It 'plans only the rows of this runner, compared in their exact case' {
        $null=& $seed 'windows-01' @('W')
        $windows=& $plan -Os 'windows-2025'
        $windows.Count|Should -Be 1
        $windows[0].Name|Should -BeExactly 'windows-01'
        @($windows[0].Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('W')
        (& $plan -Os 'Ubuntu-24.04').Count|Should -Be 0
        (& $plan -Row @([pscustomobject]@{name='not a batch';os='windows-2025';targets=@('W')})).Count|Should -Be 0 -Because 'the row of another runner is not judged'
    }

    It 'runs a batch <Case>' -ForEach @(
        @{Case='that a change reaches';Change=$null;After={$script:impact=[pscustomobject]@{Suites=@();ToolingScope='scripts';TestFiles=@();MutationTargets=@('B');ScriptsChanged=$true}}}
        @{Case='whose result changed since its entry';Change=$null;After={param($d)$null=New-QuietTestFile -Path ([IO.Path]::Combine($d,'result.json')) -Text '{"Batch":"other"}'}}
        @{Case='whose result is gone';Change=$null;After={param($d)[IO.File]::Delete([IO.Path]::Combine($d,'result.json'))}}
        @{Case='whose entry recorded the hash in another case';Change={param($v)$v.ResultHash=$v.ResultHash.ToLowerInvariant()};After=$null}
        @{Case='whose entry recorded no hash';Change={param($v)$v.Remove('ResultHash')};After=$null}
        @{Case='whose entry is of another context';Change={param($v)$v.Digest='0'*32};After=$null}
        @{Case='whose entry holds another target too';Change={param($v)$v.Results+=,(& $result 'X' $old)};After=$null}
        @{Case='whose entry lacks one of its targets';Change={param($v)$v.Results=@($v.Results[0])};After=$null}
    ) {
        $directory=& $seed 'batch-01' @('A','B') -Change $Change
        if($After){$null=& $After $directory}
        $planned=& $plan
        $planned[0].Name|Should -BeExactly 'batch-01'
        $planned[0].Directory|Should -BeNullOrEmpty
        $planned[0].Reused.Count|Should -Be 0
        $planned[0].Digest|Should -BeExactly (& $digestOf 'batch-01')
    }

    It 'runs a batch that the earlier matrix holds twice' {
        $null=& $seed 'batch-01' @('A','B') -Directory 'first'
        $null=& $seed 'batch-01' @('A','B') -Directory 'second'
        $planned=& $plan
        $planned[0].Directory|Should -BeNullOrEmpty
        $planned[0].Reused.Count|Should -Be 0
    }

    It 'ignores an entry that <Case> and says so' -ForEach @(
        @{Case='is no JSON';Text='{'}
        @{Case='names no batch';Text='{"SchemaVersion":1}'}
    ) {
        $script:unreadable=New-QuietTestFile -Path ([IO.Path]::Combine($script:matrix,'a-unreadable','matrix-entry.json')) -Text $Text
        $directory=& $seed 'batch-01' @('A','B') -Directory 'b-readable'
        $planned=& $plan
        $planned[0].Directory|Should -BeExactly $directory
        @($planned[0].Reused|ForEach-Object {$_.Subject})|Should -BeExactly @('A','B')
        Should -Invoke Write-Host -ModuleName CiResultReuse -Times 1 -Exactly
        Should -Invoke Write-Host -ModuleName CiResultReuse -Times 1 -Exactly -ParameterFilter {$Object -ceq ('Ignoring a mutation entry that cannot be read: '+$script:unreadable)}
    }

    It 'refuses a row of this runner named <Name>' -ForEach @(
        @{Name='Batch-01'};@{Name='WINDOWS-01'};@{Name='batch-1'};@{Name='batch-001'};@{Name='linux-01'};@{Name='xbatch-01'};@{Name='batch-01 '};@{Name=''}
    ) {
        {& $plan -Row @([pscustomobject]@{name=$Name;os='ubuntu-24.04';targets=@('A')})}|Should -Throw -ExpectedMessage "CiResultBatchInvalid: $Name"
    }

    It 'binds each batch to the context of its job, whose names keep their case' {
        $shared=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $shared['os']='a';$shared['OS']='b'
        $directory=& $seed 'batch-01' @('A','B') -Shared $shared
        $planned=& $plan -Shared $shared
        $planned[0].Digest|Should -BeExactly (& $digestOf 'batch-01' $shared)
        $planned[0].Digest|Should -Not -Be (& $digestOf 'batch-01')
        $planned[0].Directory|Should -BeExactly $directory
        $shared.Count|Should -Be 2 -Because 'the name of a batch is added to a copy'
    }

    It 'holds no batch in a missing directory' {
        $planned=@(Get-QuietCiResultMutationPlan -WorkspaceRoot $TestDrive -Directory $script:matrix -Row $rows -Os 'ubuntu-24.04' -Context $jobContext -CurrentTree $current -ErrorAction Stop)
        @($planned|ForEach-Object {$_.Name})|Should -BeExactly @('batch-01','batch-02')
        @($planned|Where-Object {$_.Reused.Count -or $_.Directory}).Count|Should -Be 0
        Should -Invoke Get-QuietCiResultImpact -ModuleName CiResultReuse -Times 0 -Exactly
    }

    It 'reads the change of one revision once for the batches of a matrix' {
        $null=& $seed 'batch-01' @('A','B')
        $null=& $seed 'batch-02' @('C')
        $planned=& $plan
        @($planned|ForEach-Object {$_.Reused.Count})|Should -BeExactly @(2,1)
        Should -Invoke Get-QuietCiResultImpact -ModuleName CiResultReuse -Times 1 -Exactly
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

    It 'accepts a run that joined <Groups> earlier coverage groups to the files it measured, complete and on target' -ForEach @(@{Groups=1};@{Groups=3}) {
        $report=& $json ([ordered]@{State='Success';Partial=$true;Incomplete=$false;ReusedGroups=$Groups;Coverage=[ordered]@{Met=$true}})
        $green=Test-QuietScriptTestCoverageGreen -Report $report -Joined
        $green|Should -BeOfType [bool]
        $green|Should -BeTrue
        Test-QuietScriptTestCoverageGreen -Report $report|Should -BeFalse -Because 'such a run is partial, so it is no run of every file'
    }

    It 'rejects as a joined run <Case>' -ForEach @(
        @{Case='a run that joined no group';Report=[ordered]@{State='Success';Partial=$true;Incomplete=$false;ReusedGroups=0;Coverage=@{Met=$true}}}
        @{Case='a run that does not count its groups';Report=[ordered]@{State='Success';Partial=$true;Incomplete=$false;Coverage=@{Met=$true}}}
        @{Case='a run of every file';Report=[ordered]@{State='Success';Partial=$false;Incomplete=$false;Coverage=@{Met=$true}}}
        @{Case='an incomplete run';Report=[ordered]@{State='Success';Partial=$true;Incomplete=$true;ReusedGroups=2;Coverage=@{Met=$true}}}
        @{Case='an unknown completeness';Report=[ordered]@{State='Success';Partial=$true;Incomplete='false';ReusedGroups=2;Coverage=@{Met=$true}}}
        @{Case='a missing completeness';Report=[ordered]@{State='Success';Partial=$true;ReusedGroups=2;Coverage=@{Met=$true}}}
        @{Case='a failed run';Report=[ordered]@{State='Failed';Partial=$true;Incomplete=$false;ReusedGroups=2;Coverage=@{Met=$true}}}
        @{Case='a coverage below its target';Report=[ordered]@{State='Success';Partial=$true;Incomplete=$false;ReusedGroups=2;Coverage=@{Met=$false}}}
    ) {
        $green=Test-QuietScriptTestCoverageGreen -Report (& $json $Report) -Joined
        $green|Should -BeOfType [bool]
        $green|Should -BeFalse
    }
}

Describe 'Get-QuietCiResultFreshSubject' {
    BeforeAll {
        # A report of the script tests whose named files are green; State overrides the values of the run.
        $scriptReport={param([string[]]$Green,[hashtable]$State=@{})
            $value=[ordered]@{State='Success';Partial=$false;Incomplete=$false;Coverage=[ordered]@{Met=$true};Cases=@($Green|ForEach-Object {[ordered]@{File='/w/test/scripts/'+$_;Result='Passed'}});Failures=@()}
            foreach($key in $State.Keys){$value[$key]=$State[$key]}
            & $json $value
        }
        # The values of a run that measured some files and joined two earlier coverage groups to them.
        $joinedRun=@{Partial=$true;ReusedGroups=2}
        # The fresh subjects as text: one line each, so that an empty list and a list of one compare like any other.
        $fresh={param([string[]]$Subject,[string[]]$Carried,$Report,[string]$Kind='script-tests')
            $subjects=Get-QuietCiResultFreshSubject -Kind $Kind -Subject $Subject -Carried $Carried -Report $Report
            $subjects.GetType().Name|Should -BeExactly 'String[]'
            $subjects -join "`n"
        }
    }

    It 'returns the subjects of a <Kind> job that the run did not carry, in their exact case' -ForEach @(
        @{Kind='product'};@{Kind='core-independence'};@{Kind='engine-coverage'};@{Kind='script-mutation'}
    ) {
        & $fresh @('Git','git','Core') @('git') $null $Kind|Should -BeExactly "Git`nCore"
        & $fresh @('Git','git') @('git') $null $Kind|Should -BeExactly 'Git'
        & $fresh @('Git') @('Git') $null $Kind|Should -BeExactly ''
    }

    It 'reads a kind that differs from the script tests only by case as another kind, which needs no report' {
        & $fresh @('unit/A.Tests.ps1') @() $null 'Script-Tests'|Should -BeExactly 'unit/A.Tests.ps1'
    }

    It 'records nothing of the script tests without a report' {
        & $fresh @('unit/A.Tests.ps1','coverage') @() $null|Should -BeExactly ''
        $subjects=Get-QuietCiResultFreshSubject -Kind script-tests -Subject @('unit/A.Tests.ps1','coverage') -Carried @()
        $subjects.GetType().Name|Should -BeExactly 'String[]'
        $subjects.Count|Should -Be 0
    }

    It 'records the green files that were asked and not carried, each in its exact case' {
        $report=& $scriptReport @('unit/A.Tests.ps1','unit/B.Tests.ps1','unit/C.Tests.ps1','unit/a.Tests.ps1','unit/Other.Tests.ps1')
        & $fresh @('unit/A.Tests.ps1','unit/B.Tests.ps1','unit/C.Tests.ps1','unit/Red.Tests.ps1') @('unit/B.Tests.ps1','unit/c.Tests.ps1') $report|Should -BeExactly "unit/A.Tests.ps1`nunit/C.Tests.ps1"
    }

    It 'records the coverage of a run of every file that met its target' {
        $report=& $scriptReport @('unit/A.Tests.ps1','unit/B.Tests.ps1')
        & $fresh @('unit/A.Tests.ps1','unit/B.Tests.ps1','coverage') @() $report|Should -BeExactly "unit/A.Tests.ps1`nunit/B.Tests.ps1`ncoverage"
    }

    It 'records no coverage <Case>' -ForEach @(
        @{Case='of a run that missed its target';Subject=@('unit/A.Tests.ps1','coverage');Carried=@();State=@{Coverage=@{Met=$false}}}
        @{Case='that was not asked';Subject=@('unit/A.Tests.ps1');Carried=@();State=@{}}
        @{Case='that was asked in another case only';Subject=@('unit/A.Tests.ps1','Coverage');Carried=@();State=@{}}
        @{Case='that the run carried';Subject=@('unit/A.Tests.ps1','coverage');Carried=@('coverage');State=@{}}
    ) {
        & $fresh $Subject $Carried (& $scriptReport @('unit/A.Tests.ps1') $State)|Should -BeExactly 'unit/A.Tests.ps1'
    }

    It 'records the coverage beside a carried subject that differs from it only by case' {
        & $fresh @('unit/A.Tests.ps1','coverage') @('Coverage') (& $scriptReport @('unit/A.Tests.ps1'))|Should -BeExactly "unit/A.Tests.ps1`ncoverage"
    }

    It 'records the coverage of a run that joined earlier groups when every file is green in it or carried' {
        $report=& $scriptReport @('unit/A.Tests.ps1','unit/B.Tests.ps1') $joinedRun
        & $fresh @('unit/A.Tests.ps1','unit/B.Tests.ps1','unit/C.Tests.ps1','coverage') @('unit/C.Tests.ps1') $report|Should -BeExactly "unit/A.Tests.ps1`nunit/B.Tests.ps1`ncoverage"
    }

    It 'counts a file that differs from the coverage only by case among the files of a joined run' {
        $report=& $scriptReport @('Coverage') $joinedRun
        & $fresh @('Coverage','unit/B.Tests.ps1','coverage') @('unit/B.Tests.ps1') $report|Should -BeExactly "Coverage`ncoverage"
    }

    It 'records no coverage of a joined run <Case>' -ForEach @(
        @{Case='with a file that is neither green nor carried';Subject=@('unit/A.Tests.ps1','unit/B.Tests.ps1','unit/C.Tests.ps1','coverage');Carried=@('unit/C.Tests.ps1');Green=@('unit/A.Tests.ps1');State=@{Partial=$true;ReusedGroups=2};Expected='unit/A.Tests.ps1'}
        @{Case='that carried no file';Subject=@('unit/A.Tests.ps1','unit/B.Tests.ps1','coverage');Carried=@();Green=@('unit/A.Tests.ps1','unit/B.Tests.ps1');State=@{Partial=$true;ReusedGroups=2};Expected="unit/A.Tests.ps1`nunit/B.Tests.ps1"}
        @{Case='whose carried file is named in another case';Subject=@('unit/A.Tests.ps1','unit/B.Tests.ps1','coverage');Carried=@('unit/b.Tests.ps1');Green=@('unit/A.Tests.ps1');State=@{Partial=$true;ReusedGroups=2};Expected='unit/A.Tests.ps1'}
        @{Case='that names no group it joined';Subject=@('unit/A.Tests.ps1','unit/C.Tests.ps1','coverage');Carried=@('unit/C.Tests.ps1');Green=@('unit/A.Tests.ps1');State=@{Partial=$true;ReusedGroups=0};Expected='unit/A.Tests.ps1'}
        @{Case='that missed its target';Subject=@('unit/A.Tests.ps1','unit/C.Tests.ps1','coverage');Carried=@('unit/C.Tests.ps1');Green=@('unit/A.Tests.ps1');State=@{Partial=$true;ReusedGroups=2;Coverage=@{Met=$false}};Expected='unit/A.Tests.ps1'}
    ) {
        & $fresh $Subject $Carried (& $scriptReport $Green $State)|Should -BeExactly $Expected
    }

    It 'records nothing of an incomplete run, whatever it joined' {
        $report=& $scriptReport @('unit/A.Tests.ps1') @{Partial=$true;ReusedGroups=2;Incomplete=$true}
        & $fresh @('unit/A.Tests.ps1','unit/C.Tests.ps1','coverage') @('unit/C.Tests.ps1') $report|Should -BeExactly ''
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
