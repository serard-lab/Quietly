#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'EditorExtensions'
    # Identifiers and versions that no real editor registry holds, so the user's own extensions never leak into a result.
    $script:fixtureLines=@('Zeta.Fixture-Tool@1.2.3','alpha.fixture@0.0.1-beta.2','','  ')
    $script:cli=[pscustomobject]@{FilePath='C:\editor\Code.exe';PrefixArguments=@('C:\editor\resources\app\out\cli.js');Channel='Stable';Windows=$true}
    $script:newManifest={
        param($Document)
        $path=[IO.Path]::Combine($TestDrive,'extensions-'+[guid]::NewGuid().ToString('N')+'.json')
        [IO.File]::WriteAllText($path,($Document|ConvertTo-Json -Depth 6))
        $path
    }
}

Describe 'ConvertFrom-EditorExtensionList' {
    It 'returns lowercase identifiers sorted, skipping blank lines' {
        $entries=@(ConvertFrom-EditorExtensionList $script:fixtureLines)
        $entries.Id|Should -Be @('alpha.fixture','zeta.fixture-tool')
        $entries[0].InstalledVersion|Should -BeExactly '0.0.1-beta.2'
        $entries[1].PreRelease|Should -BeFalse
        @(ConvertFrom-EditorExtensionList @())|Should -HaveCount 0
    }

    It 'rejects the record <Line>' -ForEach @(
        @{Line='noversion.id'},@{Line='nopublisher@1.0.0'},@{Line='a.b@1.0'},@{Line='a.b@1.0.0 --force'},@{Line='-a.b@1.0.0'},@{Line='../x.y@1.0.0'},@{Line='a.b@1.0.0@2'}
    ) {
        {ConvertFrom-EditorExtensionList @($Line)}|Should -Throw -ExpectedMessage "EditorExtensionRecordInvalid: $Line"
    }

    It 'rejects an identifier listed twice in any case' {
        {ConvertFrom-EditorExtensionList @('A.b@1.0.0','a.B@2.0.0')}|Should -Throw -ExpectedMessage 'EditorExtensionDuplicate: a.b'
    }

    It 'keeps generated identifiers and versions and rejects them with an injected argument, a line break or a path' {
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
        $null=Invoke-QuietProperty -Name 'editor-extension-records' -Seed (Get-QuietTestSeed) -Count 250 -Generator {
            param($random)
            [pscustomobject]@{Id=('Publisher'+$random.Next(0,99999)+'.extension-'+$random.Next(0,9999));Version=('1.'+$random.Next(0,500)+'.'+$random.Next(0,500))}
        } -Property {
            param($case)
            $records=@(ConvertFrom-EditorExtensionList @($case.Id+'@'+$case.Version))
            if($records.Count -ne 1 -or $records[0].Id -cne $case.Id.ToLowerInvariant() -or $records[0].InstalledVersion -cne $case.Version){return $false}
            foreach($bad in @(($case.Id+' --uninstall-extension@'+$case.Version),($case.Id+"`n@"+$case.Version),('../'+$case.Id+'@'+$case.Version))){
                $rejected=$false;try{$null=ConvertFrom-EditorExtensionList @($bad)}catch{$rejected=$true}
                if(!$rejected){return $false}
            }
            $true
        }
    }

    It 'accepts 4096 records and rejects more' {
        @(ConvertFrom-EditorExtensionList @(1..4096|ForEach-Object {"p.e$_@1.0.0"}))|Should -HaveCount 4096
        {ConvertFrom-EditorExtensionList @(1..4097|ForEach-Object {"p.e$_@1.0.0"})}|Should -Throw -ExpectedMessage 'EditorExtensionCountExceeded'
    }
}

Describe 'Read-EditorExtensionManifest' {
    It 'returns the validated entries with their prerelease preference' {
        $path=& $script:newManifest ([ordered]@{SchemaVersion=1;Extensions=@(@{Id='Zeta.Tool';InstalledVersion='1.0.0';PreRelease=$true},@{Id='alpha.tool';InstalledVersion='2.0.0';PreRelease=$false})})
        $entries=@(Read-EditorExtensionManifest $path)
        $entries.Id|Should -Be @('alpha.tool','zeta.tool')
        $entries[1].PreRelease|Should -BeTrue
        $entries[0].PreRelease|Should -BeFalse
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='another schema';Document=@{SchemaVersion=2;Extensions=@()};Error='EditorExtensionManifestInvalid'}
        @{Case='missing extensions';Document=@{SchemaVersion=1};Error='EditorExtensionManifestInvalid'}
        @{Case='an extensions object';Document=@{SchemaVersion=1;Extensions=@{Id='a.b'}};Error='EditorExtensionManifestInvalid'}
        @{Case='an entry without preference';Document=@{SchemaVersion=1;Extensions=@(@{Id='a.b';InstalledVersion='1.0.0'})};Error='EditorExtensionManifestEntryInvalid'}
        @{Case='a string preference';Document=@{SchemaVersion=1;Extensions=@(@{Id='a.b';InstalledVersion='1.0.0';PreRelease='true'})};Error='EditorExtensionManifestEntryInvalid'}
        @{Case='a numeric version';Document=@{SchemaVersion=1;Extensions=@(@{Id='a.b';InstalledVersion=1;PreRelease=$false})};Error='EditorExtensionManifestEntryInvalid'}
        @{Case='an identifier that is an option';Document=@{SchemaVersion=1;Extensions=@(@{Id='--force a.b';InstalledVersion='1.0.0';PreRelease=$false})};Error='EditorExtensionRecordInvalid*'}
    ) {
        $path=& $script:newManifest $Document
        {Read-EditorExtensionManifest $path}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects an entry that <Case>' -ForEach @(
        @{Case='is not an object';Entry='a.b@1.0.0'}
        @{Case='has no identifier';Entry=@{InstalledVersion='1.0.0';PreRelease=$false}}
        @{Case='has no version';Entry=@{Id='a.b';PreRelease=$false}}
    ) {
        $path=& $script:newManifest @{SchemaVersion=1;Extensions=@($Entry)}
        {Read-EditorExtensionManifest $path}|Should -Throw -ExpectedMessage 'EditorExtensionManifestEntryInvalid'
    }

    It 'reads a manifest of exactly 4 MiB' {
        $path=[IO.Path]::Combine($TestDrive,'limit-'+[guid]::NewGuid().ToString('N')+'.json')
        $json='{"SchemaVersion":1,"Extensions":[{"Id":"a.b","InstalledVersion":"1.0.0","PreRelease":false}]}'
        [IO.File]::WriteAllText($path,$json+(' '*(4194304-$json.Length)))
        (Get-Item -LiteralPath $path).Length|Should -Be 4194304
        @(Read-EditorExtensionManifest $path).Id|Should -Be @('a.b')
    }

    It 'rejects a valid manifest one byte past 4 MiB' {
        $path=[IO.Path]::Combine($TestDrive,'past-'+[guid]::NewGuid().ToString('N')+'.json')
        $json='{"SchemaVersion":1,"Extensions":[]}'
        [IO.File]::WriteAllText($path,$json+(' '*(4194305-$json.Length)))
        (Get-Item -LiteralPath $path).Length|Should -Be 4194305
        {Read-EditorExtensionManifest $path}|Should -Throw -ExpectedMessage 'EditorExtensionManifestTooLarge'
    }

    It 'rejects a manifest larger than 4 MiB before parsing it' {
        $path=[IO.Path]::Combine($TestDrive,'large.json')
        [IO.File]::WriteAllText($path,'{"SchemaVersion":1,"Extensions":[]}'+(' '*4194304))
        {Read-EditorExtensionManifest $path}|Should -Throw -ExpectedMessage 'EditorExtensionManifestTooLarge'
    }
}

Describe 'Export-EditorExtensionManifest' {
    BeforeEach {
        $script:listed=$script:fixtureLines
        $script:calls=[Collections.Generic.List[string]]::new()
        $script:electron=[Collections.Generic.List[object]]::new()
        Mock Invoke-CiProcess -ModuleName EditorExtensions {
            $script:calls.Add($ArgumentList -join ' ')
            $script:electron.Add($env:ELECTRON_RUN_AS_NODE)
            $lines=if($ArgumentList -ccontains '--version'){@('1.99.0','commit')}else{$script:listed}
            foreach($line in $lines){& $OnOutput ([pscustomobject]@{Stream='stdout';Text=$line}) $State}
            [pscustomobject]@{Outcome='Success';ExitCode=0}
        }
        $target=[IO.Path]::Combine($TestDrive,'export-'+[guid]::NewGuid().ToString('N'),'editor.json')
        # An empty home: no registry of the user's own editor is ever read.
        $script:editorHome=[IO.Path]::Combine($TestDrive,'home-'+[guid]::NewGuid().ToString('N'))
        $null=New-Item -ItemType Directory -Path $script:editorHome
        $script:registry={
            param([string]$Relative,[object[]]$Records)
            $null=New-QuietTestFile ([IO.Path]::Combine($script:editorHome,$Relative)) (ConvertTo-Json -InputObject $Records -Depth 6)
        }
    }

    It 'takes each prerelease preference from the registry record of the exact installed version' -ForEach @(
        @{Channel='Stable';Relative='.vscode/extensions/extensions.json'}
        @{Channel='Insiders';Relative='.vscode-insiders/extensions/extensions.json'}
    ) {
        $script:listed=@('alpha.fixture@0.0.1-beta.2','zeta.fixture-tool@1.2.3','mid.fixture@2.0.0')
        & $script:registry $Relative @(
            @{identifier=@{id='Alpha.Fixture'};version='0.0.1-beta.2';metadata=@{isPreReleaseVersion=$true}}
            @{identifier=@{id='zeta.fixture-tool'};version='1.2.2';metadata=@{preRelease=$false}}
            @{identifier=@{id='zeta.fixture-tool'};version='1.2.3';metadata=@{preRelease=$true}}
            @{identifier=@{id='mid.fixture'};version='2.0.0';metadata=@{preRelease=$false;isPreReleaseVersion=$false}}
        )
        $cli=[pscustomobject]@{FilePath=$script:cli.FilePath;PrefixArguments=$script:cli.PrefixArguments;Channel=$Channel;Windows=$true}
        $null=Export-EditorExtensionManifest $cli $target {$true} -RegistryRoot $script:editorHome
        $entries=@(Read-EditorExtensionManifest $target)
        $entries.Id|Should -Be @('alpha.fixture','mid.fixture','zeta.fixture-tool')
        $entries.PreRelease|Should -Be @($true,$false,$true)
    }

    It 'ignores a registry record whose version differs by case, and several records of one version' {
        $script:listed=@('alpha.fixture@0.0.1-beta.2','mid.fixture@2.0.0')
        & $script:registry '.vscode/extensions/extensions.json' @(
            @{identifier=@{id='alpha.fixture'};version='0.0.1-BETA.2';metadata=@{preRelease=$true}}
            @{identifier=@{id='mid.fixture'};version='2.0.0';metadata=@{preRelease=$true}}
            @{identifier=@{id='MID.fixture'};version='2.0.0';metadata=@{preRelease=$true}}
        )
        $null=Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome
        @(Read-EditorExtensionManifest $target).PreRelease|Should -Be @($false,$false)
    }

    It 'writes no error when there is no registry and the temporary file is already moved' {
        $output=@(Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome 2>&1)
        @($output|Where-Object {$_ -is [Management.Automation.ErrorRecord]})|Should -HaveCount 0
        @($output|Where-Object {$_ -isnot [Management.Automation.ErrorRecord]}).State|Should -Be @('Success')
    }

    It 'keeps the default preference without a registry or registry metadata' {
        $script:listed=@('alpha.fixture@0.0.1-beta.2')
        $null=Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome
        @(Read-EditorExtensionManifest $target).PreRelease|Should -Be @($false)
        & $script:registry '.vscode/extensions/extensions.json' @(@{identifier=@{id='alpha.fixture'};version='0.0.1-beta.2'})
        $null=Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome
        @(Read-EditorExtensionManifest $target).PreRelease|Should -Be @($false)
    }

    It 'writes an LF document without BOM through a uniquely named temporary file, replacing the previous one' {
        $null=New-QuietTestFile $target 'previous'
        # A unique source identifier and queued events: no action job whose subscription another runspace could remove.
        $created=[Collections.Generic.List[string]]::new()
        $watcher=[IO.FileSystemWatcher]::new((Split-Path $target -Parent))
        $source='editor-'+[guid]::NewGuid().ToString('N')
        $null=Register-ObjectEvent -InputObject $watcher -EventName Created -SourceIdentifier $source
        $watcher.EnableRaisingEvents=$true
        try{
            $null=Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome
            while($raised=Wait-Event -SourceIdentifier $source -Timeout 2){$created.Add($raised.SourceEventArgs.Name);Remove-Event -EventIdentifier $raised.EventIdentifier}
        }finally{Unregister-Event -SourceIdentifier $source;$watcher.Dispose()}
        @($created|Where-Object {$_ -cmatch '^editor\.json\.[0-9a-f]{32}\.tmp$'})|Should -HaveCount 1
        $bytes=[IO.File]::ReadAllBytes($target)
        $bytes[0]|Should -Be 0x7B
        $bytes[-1]|Should -Be 0x0A
        [Text.Encoding]::UTF8.GetString($bytes)|Should -Match '"ExportedUtc": "\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00"'
        @(Get-ChildItem -LiteralPath (Split-Path $target -Parent) -Filter '*.tmp')|Should -HaveCount 0
    }

    It 'removes its temporary file when the replacement fails' {
        $null=New-Item -ItemType Directory -Path $target
        {Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome}|Should -Throw
        @(Get-ChildItem -LiteralPath (Split-Path $target -Parent) -Filter '*.tmp')|Should -HaveCount 0
    }

    It 'writes the identifiers, versions and source editor without running anything before approval' {
        $planned=Export-EditorExtensionManifest $script:cli $target {$false}
        $planned.State|Should -BeExactly 'Planned'
        $script:calls|Should -HaveCount 0
        $result=Export-EditorExtensionManifest $script:cli $target {param($Target,$Action) $Target -ceq $target -and $Action -ceq 'Export Stable extension inventory'} -RegistryRoot $script:editorHome
        $result.State|Should -BeExactly 'Success'
        $result.Count|Should -Be 2
        $text=[IO.File]::ReadAllText($target)
        $text|Should -Not -Match "`r"
        $document=$text|ConvertFrom-Json
        $document.SourceEditor|Should -BeExactly 'Stable'
        $document.SourceEditorVersion|Should -BeExactly '1.99.0'
        $document.Extensions.Id|Should -Be @('alpha.fixture','zeta.fixture-tool')
        @(Read-EditorExtensionManifest $target)|Should -HaveCount 2 -Because 'an export is readable as a manifest'
        $script:calls[0]|Should -BeExactly 'C:\editor\resources\app\out\cli.js --list-extensions --show-versions'
    }

    It 'runs the Windows CLI as Node and restores the Electron variables' {
        $env:ELECTRON_RUN_AS_NODE=$null;$env:VSCODE_DEV='kept'
        try{
            $null=Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome
            $script:electron|Should -Be @('1','1')
            $env:ELECTRON_RUN_AS_NODE|Should -BeNullOrEmpty
            $env:VSCODE_DEV|Should -BeExactly 'kept'
        }finally{$env:VSCODE_DEV=$null}
    }

    It 'refuses to replace the saved inventory with an empty export' {
        $null=New-QuietTestFile $target 'previous'
        $script:listed=@()
        {Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome}|Should -Throw -ExpectedMessage 'EditorExtensionExportEmpty*'
        [IO.File]::ReadAllText($target)|Should -BeExactly 'previous'
    }

    It 'reports a failing CLI with its diagnostics and restores the environment' {
        Mock Invoke-CiProcess -ModuleName EditorExtensions {
            & $OnOutput ([pscustomobject]@{Stream='stderr';Text='bad flag'}) $State
            [pscustomobject]@{Outcome='Failed';ExitCode=2}
        }
        $env:ELECTRON_RUN_AS_NODE=$null
        {Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome}|Should -Throw -ExpectedMessage 'EditorCliFailed: exit 2; bad flag; '
        $env:ELECTRON_RUN_AS_NODE|Should -BeNullOrEmpty
    }

    It 'keeps only the last eight error lines of a failing CLI' {
        Mock Invoke-CiProcess -ModuleName EditorExtensions {
            foreach($index in 1..10){& $OnOutput ([pscustomobject]@{Stream='stderr';Text="error $index"}) $State}
            [pscustomobject]@{Outcome='Failed';ExitCode=3}
        }
        $failure={Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome}|Should -Throw -PassThru
        $failure.Exception.Message|Should -BeExactly ('EditorCliFailed: exit 3; '+((3..10|ForEach-Object {"error $_"}) -join ' | ')+'; ')
    }

    It 'bounds the CLI output' {
        $script:listed=@(1..8193|ForEach-Object {"p.e$_@1.0.0"})
        {Export-EditorExtensionManifest $script:cli $target {$true} -RegistryRoot $script:editorHome}|Should -Throw -ExpectedMessage '*EditorCliOutputLimitExceeded*'
    }
}

Describe 'Invoke-DevelopmentEditorCli' {
    BeforeEach {
        $script:records=@()
        $script:outcome='Success'
        Mock Invoke-CiProcess -ModuleName EditorExtensions {
            $script:timeout=$TimeoutSeconds
            $script:seenElectron=$env:ELECTRON_RUN_AS_NODE
            $script:seenDevelopment=$env:VSCODE_DEV
            foreach($record in $script:records){& $OnOutput $record $State}
            [pscustomobject]@{Outcome=$script:outcome;ExitCode=3}
        }
        $script:invoke={param($Cli=$script:cli) & (Get-Module EditorExtensions) {param($c) Invoke-DevelopmentEditorCli $c @('--version')} $Cli}
        $script:out={param([string]$Text,[string]$Stream='stdout')[pscustomobject]@{Stream=$Stream;Text=$Text}}
    }

    It 'gives the editor 300 seconds' {
        $null=& $script:invoke
        $script:timeout|Should -Be 300
    }

    It 'accepts 8192 lines and refuses one more' {
        $script:records=@(1..8192|ForEach-Object {& $script:out 'x'})
        (& $script:invoke).Lines|Should -HaveCount 8192
        $script:records+=& $script:out 'x'
        {& $script:invoke}|Should -Throw -ExpectedMessage '*EditorCliOutputLimitExceeded*'
    }

    It 'accepts 1 MiB of characters and refuses one more, in one line or in two' {
        $script:records=@(& $script:out ('x'*1048576))
        (& $script:invoke).Lines|Should -HaveCount 1
        $script:records=@((& $script:out ('x'*524288)),(& $script:out ('y'*524288)))
        (& $script:invoke).Lines|Should -HaveCount 2
        $script:records=@(& $script:out ('x'*1048577))
        {& $script:invoke}|Should -Throw -ExpectedMessage '*EditorCliOutputLimitExceeded*'
        $script:records=@((& $script:out ('x'*524288)),(& $script:out ('y'*524289)))
        {& $script:invoke}|Should -Throw -ExpectedMessage '*EditorCliOutputLimitExceeded*'
    }

    It 'joins the error lines and the output lines of a failed run' {
        $script:outcome='Failed'
        $script:records=@((& $script:out 'e1' 'stderr'),(& $script:out 'l1'),(& $script:out 'e2' 'stderr'),(& $script:out 'l2'))
        {& $script:invoke}|Should -Throw -ExpectedMessage 'EditorCliFailed: exit 3; e1 | e2; l1 | l2'
    }

    It 'leaves the Electron variables alone for a CLI that is not the Windows one' {
        $previous=@($env:ELECTRON_RUN_AS_NODE,$env:VSCODE_DEV)
        $env:ELECTRON_RUN_AS_NODE='kept';$env:VSCODE_DEV='dev'
        try{
            $null=& $script:invoke ([pscustomobject]@{FilePath='/usr/bin/code';PrefixArguments=@();Channel='Stable';Windows=$false})
            $script:seenElectron|Should -BeExactly 'kept'
            $script:seenDevelopment|Should -BeExactly 'dev'
            $env:ELECTRON_RUN_AS_NODE|Should -BeExactly 'kept'
            $env:VSCODE_DEV|Should -BeExactly 'dev'
        }finally{$env:ELECTRON_RUN_AS_NODE=$previous[0];$env:VSCODE_DEV=$previous[1]}
    }
}

Describe 'Sync-EditorExtensionManifest' {
    BeforeEach {
        $script:installedLines=@('alpha.tool@1.0.0')
        $script:failing=@()
        $script:installs=[Collections.Generic.List[string]]::new()
        Mock Invoke-CiProcess -ModuleName EditorExtensions {
            $arguments=@($ArgumentList|Select-Object -Skip 1)
            if($arguments[0] -ceq '--list-extensions'){foreach($line in $script:installedLines){& $OnOutput ([pscustomobject]@{Stream='stdout';Text=$line}) $State};return [pscustomobject]@{Outcome='Success';ExitCode=0}}
            $script:installs.Add($arguments -join ' ')
            [pscustomobject]@{Outcome=$(if($arguments[1] -cin $script:failing){'Failed'}else{'Success'});ExitCode=0}
        }
        $script:entries=@(
            [pscustomobject]@{Id='alpha.tool';InstalledVersion='1.0.0';PreRelease=$false}
            [pscustomobject]@{Id='beta.tool';InstalledVersion='2.0.0';PreRelease=$true}
        )
    }

    It 'installs only the missing extensions, including required ones, and respects prerelease preferences' {
        $result=Sync-EditorExtensionManifest -Cli $script:cli -Entries $script:entries -AdditionalExtension 'Gamma.Tool','alpha.tool' -ShouldApply {$true}
        $result.State|Should -BeExactly 'Success'
        $result.Results.Id|Should -Be @('alpha.tool','beta.tool','gamma.tool')
        $result.Results.State|Should -Be @('AlreadyInstalled','Success','Success')
        $script:installs|Should -Be @('--install-extension beta.tool --pre-release','--install-extension gamma.tool')
    }

    It 'finds an installed extension whatever the case of the listed identifier' {
        $result=Sync-EditorExtensionManifest -Cli $script:cli -Entries @([pscustomobject]@{Id='Alpha.Tool';InstalledVersion='1.0.0';PreRelease=$false}) -ShouldApply {$true}
        $result.Results.State|Should -Be @('AlreadyInstalled')
        $script:installs|Should -HaveCount 0
    }

    It 'keeps the snapshot preference of a required extension that the snapshot already lists' {
        $null=Sync-EditorExtensionManifest -Cli $script:cli -Entries $script:entries -AdditionalExtension 'beta.tool' -Update -ShouldApply {$true}
        $script:installs|Should -Be @('--install-extension alpha.tool --force','--install-extension beta.tool --force --pre-release')
        Should -Invoke Invoke-CiProcess -ModuleName EditorExtensions -Exactly 1 -ParameterFilter {($ArgumentList -join ' ') -ceq 'C:\editor\resources\app\out\cli.js --list-extensions --show-versions'}
    }

    It 'forces the latest version of every listed extension with Update' {
        $result=Sync-EditorExtensionManifest -Cli $script:cli -Entries $script:entries -Update -ShouldApply {$true}
        $result.Results.Action|Should -Be @('EnsureLatest','EnsureLatest')
        $script:installs|Should -Be @('--install-extension alpha.tool --force','--install-extension beta.tool --force --pre-release')
    }

    It 'plans without starting the editor under Preview' {
        $result=Sync-EditorExtensionManifest -Cli $script:cli -Entries $script:entries -ShouldApply {$true} -Preview
        $result.State|Should -BeExactly 'Planned'
        $result.Results.State|Should -Be @('Planned','Planned')
        Should -Invoke Invoke-CiProcess -ModuleName EditorExtensions -Exactly 0
    }

    It 'plans without starting the editor under Preview even when approval would be given' {
        foreach($approval in @({$true},{$false})){
            $result=Sync-EditorExtensionManifest -Cli $script:cli -Entries $script:entries -Update -Preview -ShouldApply $approval
            $result.State|Should -BeExactly 'Planned'
        }
        Should -Invoke Invoke-CiProcess -ModuleName EditorExtensions -Exactly 0
    }

    It 'plans the extensions whose installation is declined' {
        $script:asked=[Collections.Generic.List[string]]::new()
        $result=Sync-EditorExtensionManifest -Cli $script:cli -Entries $script:entries -ShouldApply {param($Target,$Action) $script:asked.Add("$Target $Action");$false}
        $result.State|Should -BeExactly 'Planned'
        $script:asked|Should -Be @('Stable/beta.tool InstallMissing')
        $script:installs|Should -HaveCount 0
    }

    It 'continues after a failed installation and reports it' {
        $script:failing=@('beta.tool')
        $result=Sync-EditorExtensionManifest -Cli $script:cli -Entries $script:entries -AdditionalExtension 'gamma.tool' -ShouldApply {$true}
        $result.State|Should -BeExactly 'Failed'
        $result.Failed|Should -Be 1
        ($result.Results|Where-Object Id -EQ 'beta.tool').Error|Should -BeLike 'EditorCliFailed: exit 0*'
        ($result.Results|Where-Object Id -EQ 'gamma.tool').State|Should -BeExactly 'Success'
    }

    It 'rejects an invalid required identifier' {
        {Sync-EditorExtensionManifest -Cli $script:cli -Entries @() -AdditionalExtension '--force' -ShouldApply {$true} -Preview}|Should -Throw -ExpectedMessage 'EditorExtensionRecordInvalid*'
    }
}

Describe 'Find-DevelopmentEditor' {
    BeforeEach {
        $user=[IO.Path]::Combine($TestDrive,'user-'+[guid]::NewGuid().ToString('N'))
        $machine=[IO.Path]::Combine($TestDrive,'machine-'+[guid]::NewGuid().ToString('N'))
        $script:find={param([hashtable]$Arguments) & (Get-Module EditorExtensions) {param($a) Find-DevelopmentEditor @a} $Arguments}
        Mock Get-Command -ModuleName EditorExtensions {[pscustomobject]@{Source="/usr/bin/$($PesterBoundParameters['Name'])"}} -ParameterFilter {@($PesterBoundParameters['Name']).Count -eq 1 -and [string]$PesterBoundParameters['Name'] -cin @('code','code-insiders') -and $PesterBoundParameters['CommandType'] -eq 'Application'}
    }

    It 'prefers the per-user <Channel> installation, then the machine one' -ForEach @(
        @{Channel='Stable';Insiders=$false;Relative='Microsoft VS Code/Code.exe'}
        @{Channel='Insiders';Insiders=$true;Relative='Microsoft VS Code Insiders/Code - Insiders.exe'}
    ) {
        $machineEditor=New-QuietTestFile ([IO.Path]::Combine($machine,$Relative)) ''
        & $script:find @{Insiders=$Insiders;Windows=$true;UserPrograms=$user;MachinePrograms=$machine}|Should -BeExactly ([IO.Path]::Combine($machine,$Relative))
        $userEditor=New-QuietTestFile ([IO.Path]::Combine($user,'Programs',$Relative)) ''
        & $script:find @{Insiders=$Insiders;Windows=$true;UserPrograms=$user;MachinePrograms=$machine}|Should -BeExactly ([IO.Path]::Combine($user,'Programs',$Relative))
        & $script:find @{Insiders=$Insiders;Windows=$true;MachinePrograms=$machine}|Should -BeExactly ([IO.Path]::Combine($machine,$Relative))
        $null=$machineEditor,$userEditor
    }

    It 'finds nothing when no Windows layout holds the editor' {
        $null=New-Item -ItemType Directory -Path ([IO.Path]::Combine($machine,'Microsoft VS Code','Code.exe'))
        & $script:find @{Windows=$true;UserPrograms=$user;MachinePrograms=$machine}|Should -BeNullOrEmpty
    }

    It 'takes the first of several commands on PATH' {
        Mock Get-Command -ModuleName EditorExtensions {[pscustomobject]@{Source='/first/code'};[pscustomobject]@{Source='/second/code'}} -ParameterFilter {[string]$PesterBoundParameters['Name'] -ceq 'code'}
        $found=@(& $script:find @{Windows=$false})
        $found|Should -HaveCount 1
        $found[0]|Should -BeExactly '/first/code'
    }

    It 'does not search the current directory for an absent <Channel> root' -ForEach @(
        @{Channel='Stable';Insiders=$false;Relative='Microsoft VS Code/Code.exe'}
        @{Channel='Insiders';Insiders=$true;Relative='Microsoft VS Code Insiders/Code - Insiders.exe'}
    ) {
        $current=[IO.Path]::Combine($TestDrive,'cwd-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($current,$Relative)) ''
        $null=New-QuietTestFile ([IO.Path]::Combine($current,'Programs',$Relative)) ''
        Push-Location -LiteralPath $current
        try{
            & $script:find @{Insiders=$Insiders;Windows=$true}|Should -BeNullOrEmpty
            & $script:find @{Insiders=$Insiders;Windows=$true;UserPrograms='';MachinePrograms=''}|Should -BeNullOrEmpty
        }finally{Pop-Location}
    }

    It 'uses the <Command> command on PATH elsewhere and ignores the Windows layouts' -ForEach @(@{Insiders=$false;Command='code'},@{Insiders=$true;Command='code-insiders'}) {
        $null=New-QuietTestFile ([IO.Path]::Combine($user,'Programs','Microsoft VS Code','Code.exe')) ''
        & $script:find @{Insiders=$Insiders;Windows=$false;UserPrograms=$user}|Should -BeExactly "/usr/bin/$Command"
        Should -Invoke Get-Command -ModuleName EditorExtensions -Exactly 1 -ParameterFilter {@($PesterBoundParameters['Name']).Count -eq 1 -and [string]$PesterBoundParameters['Name'] -ceq $Command}
        Mock Get-Command -ModuleName EditorExtensions {} -ParameterFilter {[string]$PesterBoundParameters['Name'] -cin @('code','code-insiders')}
        & $script:find @{Insiders=$Insiders;Windows=$false;UserPrograms=$user}|Should -BeNullOrEmpty
    }
}

Describe 'Resolve-DevelopmentEditorCli' {
    BeforeEach {
        $base=[IO.Path]::Combine($TestDrive,'code-'+[guid]::NewGuid().ToString('N'))
    }

    It 'requires an existing editor' {
        {Resolve-DevelopmentEditorCli -EditorPath ([IO.Path]::Combine($base,'Code.exe'))}|Should -Throw -ExpectedMessage 'EditorExecutableNotFound: Stable; supply -EditorPath.'
        {Resolve-DevelopmentEditorCli -Insiders -EditorPath ([IO.Path]::Combine($base,'missing'))}|Should -Throw -ExpectedMessage 'EditorExecutableNotFound: Insiders; supply -EditorPath.'
    }

    It 'runs the Linux CLI directly when the library sees Linux' {
        $editor=New-QuietTestFile ([IO.Path]::Combine($base,'code')) ''
        Mock Resolve-DevelopmentEditorWindowsCli -ModuleName EditorExtensions {'unexpected-windows-cli.js'}
        $cli=Invoke-QuietTestAsPlatform -Module (Get-Module EditorExtensions) -Platform Linux -ScriptBlock {Resolve-DevelopmentEditorCli -EditorPath $editor}
        $cli.FilePath|Should -BeExactly $editor
        $cli.PrefixArguments|Should -HaveCount 0
        $cli.Windows|Should -BeFalse
        Should -Invoke Resolve-DevelopmentEditorWindowsCli -ModuleName EditorExtensions -Exactly 0
    }

    It 'discovers the Linux <Channel> CLI when no path is given' -Skip:$IsWindows -ForEach @(@{Channel='Stable';Insiders=$false},@{Channel='Insiders';Insiders=$true}) {
        $script:foundEditor=New-QuietTestFile ([IO.Path]::Combine($base,'code')) ''
        $script:insidersWanted=$Insiders
        Mock Find-DevelopmentEditor -ModuleName EditorExtensions {$script:foundEditor} -ParameterFilter {[bool]$Insiders -eq $script:insidersWanted -and !$Windows}
        $cli=Resolve-DevelopmentEditorCli -Insiders:$Insiders
        $cli.FilePath|Should -BeExactly $script:foundEditor
        $cli.Channel|Should -BeExactly $Channel
        Should -Invoke Find-DevelopmentEditor -ModuleName EditorExtensions -Exactly 1
    }

    It 'runs the <Channel> CLI script of the installation when the library sees Windows' -ForEach @(@{Channel='Stable';Insiders=$false},@{Channel='Insiders';Insiders=$true}) {
        $editor=New-QuietTestFile ([IO.Path]::Combine($base,'Code.exe')) ''
        $script:windowsCliCalls=[Collections.Generic.List[string]]::new()
        Mock Resolve-DevelopmentEditorWindowsCli -ModuleName EditorExtensions {$script:windowsCliCalls.Add($EditorPath+'|'+[bool]$Insiders);'cli-of-the-installation.js'}
        $cli=Invoke-QuietTestAsPlatform -Module (Get-Module EditorExtensions) -Platform Windows -ScriptBlock {Resolve-DevelopmentEditorCli -EditorPath $editor -Insiders:$Insiders}
        @($cli.PrefixArguments)|Should -BeExactly @('cli-of-the-installation.js')
        @($script:windowsCliCalls)|Should -BeExactly @($editor+'|'+$Insiders)
        $cli.FilePath|Should -BeExactly $editor
        $cli.Channel|Should -BeExactly $Channel
        $cli.Windows|Should -BeTrue
    }

    Context 'on Windows' -Skip:(!$IsWindows) {
        It 'uses the CLI script beside the native executable' {
            $editor=New-QuietTestFile ([IO.Path]::Combine($base,'Code.exe')) ''
            $script=New-QuietTestFile ([IO.Path]::Combine($base,'resources','app','out','cli.js')) ''
            $cli=Resolve-DevelopmentEditorCli -EditorPath $editor
            # The library composes the script path with forward slashes, which Windows accepts; the resolved file is what matters.
            [IO.Path]::GetFullPath($cli.PrefixArguments[0])|Should -BeExactly $script
            $cli.Channel|Should -BeExactly 'Stable'
            $cli.Windows|Should -BeTrue
        }

        It 'follows the versioned CLI named by the channel wrapper' {
            $editor=New-QuietTestFile ([IO.Path]::Combine($base,'Code - Insiders.exe')) ''
            $null=New-QuietTestFile ([IO.Path]::Combine($base,'old1','resources','app','out','cli.js')) ''
            $script=New-QuietTestFile ([IO.Path]::Combine($base,'abc123','resources','app','out','cli.js')) ''
            $null=New-QuietTestFile ([IO.Path]::Combine($base,'bin','code-insiders.cmd')) "@echo off`r`n`"%~dp0..\Code - Insiders.exe`" `"%~dp0..\abc123\resources\app\out\cli.js`" %*`r`n"
            (Resolve-DevelopmentEditorCli -Insiders -EditorPath $editor).PrefixArguments|Should -Be @($script)
        }

        It 'discovers the installed <Channel> editor when no path is given' -ForEach @(@{Channel='Stable';Insiders=$false},@{Channel='Insiders';Insiders=$true}) {
            $editor=New-QuietTestFile ([IO.Path]::Combine($base,'Code.exe')) ''
            $null=New-QuietTestFile ([IO.Path]::Combine($base,'resources','app','out','cli.js')) ''
            $script:foundEditor=$editor
            Mock Find-DevelopmentEditor -ModuleName EditorExtensions {$script:foundEditor} -ParameterFilter {[bool]$Insiders -eq $script:insidersWanted -and $Windows -and $UserPrograms -ceq $env:LOCALAPPDATA -and $MachinePrograms -ceq $env:ProgramFiles}
            $script:insidersWanted=$Insiders
            $cli=Resolve-DevelopmentEditorCli -Insiders:$Insiders
            $cli.FilePath|Should -BeExactly $editor
            $cli.Channel|Should -BeExactly $Channel
            Should -Invoke Find-DevelopmentEditor -ModuleName EditorExtensions -Exactly 1
        }

        It 'follows the Stable wrapper to its versioned CLI among several' {
            $editor=New-QuietTestFile ([IO.Path]::Combine($base,'Code.exe')) ''
            $null=New-QuietTestFile ([IO.Path]::Combine($base,'v1','resources','app','out','cli.js')) ''
            $script=New-QuietTestFile ([IO.Path]::Combine($base,'v2','resources','app','out','cli.js')) ''
            $null=New-QuietTestFile ([IO.Path]::Combine($base,'bin','code.cmd')) "`"%~dp0..\Code.exe`" `"%~dp0..\v2\resources\app\out\cli.js`" %*"
            [IO.Path]::GetFullPath((Resolve-DevelopmentEditorCli -EditorPath $editor).PrefixArguments[0])|Should -BeExactly $script
        }

        It 'selects the only versioned CLI when there is no wrapper' {
            $editor=New-QuietTestFile ([IO.Path]::Combine($base,'Code.exe')) ''
            $script=New-QuietTestFile ([IO.Path]::Combine($base,'v1','resources','app','out','cli.js')) ''
            [IO.Path]::GetFullPath((Resolve-DevelopmentEditorCli -EditorPath $editor).PrefixArguments[0])|Should -BeExactly $script
        }

        It 'selects the only versioned CLI without a usable wrapper, and refuses to guess between several' {
            # The wrapper names an existing script outside the installation directory: it must be ignored.
            $install=[IO.Path]::Combine($base,'install')
            $editor=New-QuietTestFile ([IO.Path]::Combine($install,'Code.exe')) ''
            $null=New-QuietTestFile ([IO.Path]::Combine($install,'bin','code.cmd')) '"%~dp0..\..\resources\app\out\cli.js"'
            $null=New-QuietTestFile ([IO.Path]::Combine($base,'resources','app','out','cli.js')) ''
            $script=New-QuietTestFile ([IO.Path]::Combine($install,'v1','resources','app','out','cli.js')) ''
            [IO.Path]::GetFullPath((Resolve-DevelopmentEditorCli -EditorPath $editor).PrefixArguments[0])|Should -BeExactly $script
            $null=New-QuietTestFile ([IO.Path]::Combine($install,'v2','resources','app','out','cli.js')) ''
            {Resolve-DevelopmentEditorCli -EditorPath $editor}|Should -Throw -ExpectedMessage 'EditorCliLayoutAmbiguous*'
        }

        It 'accepts the native executable whatever the case of its extension' {
            $editor=New-QuietTestFile ([IO.Path]::Combine($base,'Code.EXE')) ''
            $script=New-QuietTestFile ([IO.Path]::Combine($base,'resources','app','out','cli.js')) ''
            [IO.Path]::GetFullPath((Resolve-DevelopmentEditorCli -EditorPath $editor).PrefixArguments[0])|Should -BeExactly $script
        }

        It 'requires the native executable rather than a CMD wrapper' {
            $wrapper=New-QuietTestFile ([IO.Path]::Combine($base,'bin','code.cmd')) ''
            {Resolve-DevelopmentEditorCli -EditorPath $wrapper}|Should -Throw -ExpectedMessage 'EditorNativeExecutableRequired*'
        }
    }
}
