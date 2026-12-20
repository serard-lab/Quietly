#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:provisioning=Import-QuietTestLibrary -Name 'DotNetProvisioning'
    $script:checkout=[IO.Path]::GetFullPath([IO.Path]::Combine((Split-Path $script:provisioning.Path -Parent),'..','..'))
    $script:newGlobal={
        param([string]$Text)
        $directory=[IO.Path]::Combine($TestDrive,'g-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($directory)
        $path=[IO.Path]::Combine($directory,'global.json')
        if($PSBoundParameters.ContainsKey('Text')){[IO.File]::WriteAllText($path,$Text)}
        $path
    }
    $script:inventory={
        param([string[]]$Sdks=@('11.0.101'),[string]$Runtime='11.0.1',[bool]$Success=$true)
        $runtimes=foreach($name in 'Microsoft.NETCore.App','Microsoft.AspNetCore.App','Microsoft.WindowsDesktop.App'){[pscustomobject]@{Name=$name;Version=$Runtime}}
        @{Sdk=[pscustomobject]@{Success=$Success;Records=@($Sdks|ForEach-Object {[pscustomobject]@{Name='SDK';Version=$_}})};Runtime=[pscustomobject]@{Success=$Success;Records=@($runtimes)}}
    }
    $script:whatIfText={
        param([scriptblock]$Action)
        $transcript=[IO.Path]::Combine($TestDrive,'whatif-'+[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=& $Action}finally{$null=Stop-Transcript}
        [IO.File]::ReadAllText($transcript)
    }
    $script:declined={$PesterBoundParameters.ContainsKey('Confirm') -and !$PesterBoundParameters['Confirm']}
    $script:link={
        param([string]$Path)
        $real=[IO.Path]::Combine($TestDrive,'real-'+[guid]::NewGuid().ToString('N'))
        $null=New-Item -ItemType Directory -Path $real
        $null=New-Item -ItemType $(if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }) -Path $Path -Target $real
    }
}

Describe 'Get-DotNetGlobalJsonPlan' {
    It 'updates the SDK pin and keeps unrelated values, comments being accepted' {
        $path=& $script:newGlobal "{`n  // pinned`n  `"sdk`": { `"version`": `"11.0.100`", `"rollForward`": `"disable`" },`n  `"msbuild-sdks`": { `"Custom.Sdk`": `"1.0.0`" },`n}`n"
        $plan=Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101'
        $plan.Changed|Should -BeTrue
        $plan.Exists|Should -BeTrue
        $plan.PreviousVersion|Should -BeExactly '11.0.100'
        $plan.OriginalHash|Should -BeExactly (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        $plan.Json|Should -Not -Match "`r"
        $data=$plan.Json|ConvertFrom-Json -AsHashtable
        $data.sdk.version|Should -BeExactly '11.0.101'
        $data.sdk.rollForward|Should -BeExactly 'disable' -Because 'an existing policy is preserved'
        $data.sdk.allowPrerelease|Should -BeFalse
        $data['msbuild-sdks']['Custom.Sdk']|Should -BeExactly '1.0.0'
    }

    It 'replaces the roll-forward policy only when requested, and allows prereleases with Preleases' {
        $path=& $script:newGlobal '{"sdk":{"version":"11.0.100","rollForward":"disable"}}'
        $data=(Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.200-rc.1' -Preleases -RollForward latestPatch).Json|ConvertFrom-Json -AsHashtable
        $data.sdk.rollForward|Should -BeExactly 'latestPatch'
        $data.sdk.allowPrerelease|Should -BeTrue
    }

    It 'creates a missing file only with Create, with a latestFeature policy' {
        $path=& $script:newGlobal
        {Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101'}|Should -Throw -ExpectedMessage 'Missing global.json; use -Create to create it:*'
        $plan=Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101' -Create
        $plan.Exists|Should -BeFalse
        $plan.Changed|Should -BeTrue
        $plan.PreviousVersion|Should -BeNullOrEmpty
        ($plan.Json|ConvertFrom-Json).sdk.rollForward|Should -BeExactly 'latestFeature'
    }

    It 'reports an identical pin as unchanged' {
        $path=& $script:newGlobal '{"sdk":{"version":"11.0.101","allowPrerelease":false,"rollForward":"latestFeature"}}'
        (Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101').Changed|Should -BeFalse
    }

    It 'reports a pin that differs by case only as changed' {
        $path=& $script:newGlobal '{"sdk":{"version":"11.0.101","allowPrerelease":false,"rollForward":"LatestFeature"}}'
        (Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101' -RollForward latestFeature).Changed|Should -BeTrue
    }

    It 'reads a pin saved with a byte order mark and plans it without one' {
        $path=& $script:newGlobal
        [IO.File]::WriteAllBytes($path,[byte[]](0xEF,0xBB,0xBF)+[Text.Encoding]::UTF8.GetBytes('{"sdk":{"version":"11.0.100"}}'))
        $plan=Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101'
        $plan.PreviousVersion|Should -BeExactly '11.0.100'
        $plan.Json.StartsWith('{',[StringComparison]::Ordinal)|Should -BeTrue
    }

    It 'reads a pin of <Containers> nested containers: <Outcome>' -ForEach @(
        @{Containers=64;Outcome='planned whole'}
        @{Containers=65;Outcome='refused'}
    ) {
        # The document and its "deep" object are two containers; the arrays are the others.
        $nested=('['*($Containers-2))+'1'+(']'*($Containers-2))
        $path=& $script:newGlobal ('{"sdk":{"version":"11.0.100"},"deep":{"x":'+$nested+'}}')
        if($Outcome -ceq 'refused'){{Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101'}|Should -Throw}
        else{((Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101').Json -replace '\s','').Contains('"x":'+$nested,[StringComparison]::Ordinal)|Should -BeTrue}
    }

    It 'blocks a downgrade unless AllowDowngrade' {
        $path=& $script:newGlobal '{"sdk":{"version":"11.0.200"}}'
        {Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101'}|Should -Throw -ExpectedMessage 'Downgrade blocked: 11.0.200 -> 11.0.101*'
        (Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101' -AllowDowngrade).Version|Should -BeExactly '11.0.101'
    }

    It 'adds the SDK directory relative to the pin, before existing paths and the host' {
        $path=& $script:newGlobal '{"sdk":{"version":"11.0.100","paths":["other","$host$"]}}'
        $sdk=[IO.Path]::Combine((Split-Path $path -Parent),'.dotnet','11.0.101')
        $data=(Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101' -SdkDirectory $sdk).Json|ConvertFrom-Json -AsHashtable
        $data.sdk.paths|Should -Be @('.dotnet/11.0.101','other','$host$')
    }

    It 'adds only the SDK directory and the host when no paths exist yet' {
        $path=& $script:newGlobal '{"sdk":{"version":"11.0.100"}}'
        $sdk=[IO.Path]::Combine((Split-Path $path -Parent),'.dotnet','11.0.101')
        $plan=Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101' -SdkDirectory $sdk
        ($plan.Json|ConvertFrom-Json -AsHashtable).sdk.paths|Should -Be @('.dotnet/11.0.101','$host$')
        $plan.Json.EndsWith("}`n")|Should -BeTrue
    }

    It 'accepts an empty previous version as no pin' {
        $path=& $script:newGlobal '{"sdk":{"version":""}}'
        $plan=Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101'
        ($plan.Json|ConvertFrom-Json).sdk.version|Should -BeExactly '11.0.101'
    }

    It 'refuses a global.json target that is a link' {
        $directory=[IO.Path]::Combine($TestDrive,'l-'+[guid]::NewGuid().ToString('N'))
        $null=New-Item -ItemType Directory -Path $directory
        $path=[IO.Path]::Combine($directory,'global.json')
        & $script:link $path
        {Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101' -Create}|Should -Throw -ExpectedMessage 'A global.json target cannot be a symbolic link.'
    }

    It 'rejects bytes that are not UTF-8 inside a JSON string' {
        $path=& $script:newGlobal
        [IO.File]::WriteAllBytes($path,[byte[]](@([Text.Encoding]::ASCII.GetBytes('{"sdk":{"version":"11.0.100"},"x":"'))+@(0xFF)+@([Text.Encoding]::ASCII.GetBytes('"}'))))
        {Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101'}|Should -Throw -ExpectedMessage '*Unable to translate bytes*'
    }

    It 'plans each distinct target once' {
        $path=& $script:newGlobal '{"sdk":{"version":"11.0.100"}}'
        @(Get-DotNetGlobalJsonPlan -Path $path,$path -Version '11.0.101')|Should -HaveCount 1
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='an incomplete version';Text='{}';Version='11.0';Error='Version must be a complete SDK version.'}
        @{Case='a version of another channel';Text='{}';Version='10.0.100';Error='Version does not belong to Channel.'}
        @{Case='a prerelease without Preleases';Text='{}';Version='11.0.100-rc.1';Error='A prerelease SDK requires -Preleases.'}
        @{Case='a duplicate property';Text='{"sdk":{"version":"11.0.100","version":"11.0.200"}}';Version='11.0.101';Error='Duplicate JSON property: version'}
        @{Case='a nested duplicate property';Text='{"sdk":{"version":"11.0.100"},"x":[{"a":1,"a":2}]}';Version='11.0.101';Error='Duplicate JSON property: a'}
        @{Case='a root array';Text='[]';Version='11.0.101';Error='global.json root must be an object.'}
        @{Case='an sdk string';Text='{"sdk":"11.0.100"}';Version='11.0.101';Error='sdk must be a JSON object.'}
        @{Case='invalid UTF-8';Text=$null;Version='11.0.101';Error='*'}
    ) {
        $path=if($null -eq $Text){$p=& $script:newGlobal;[IO.File]::WriteAllBytes($p,[byte[]](0x7B,0xFF,0x7D));$p}else{& $script:newGlobal $Text}
        {Get-DotNetGlobalJsonPlan -Path $path -Version $Version}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects malformed SDK paths' -ForEach @(@{Paths='"x"';Error='sdk.paths must be a JSON array.'},@{Paths='[1]';Error='sdk.paths must contain strings.'}) {
        $path=& $script:newGlobal ('{"sdk":{"version":"11.0.100","paths":'+$Paths+'}}')
        {Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101' -SdkDirectory $TestDrive}|Should -Throw -ExpectedMessage $Error
    }

    It 'accepts only exact global.json targets in an existing directory' {
        $other=[IO.Path]::Combine($TestDrive,'settings.json');[IO.File]::WriteAllText($other,'{}')
        {Get-DotNetGlobalJsonPlan -Path $other -Version '11.0.101'}|Should -Throw -ExpectedMessage 'Targets must be exact global.json paths.'
        $upper=[IO.Path]::Combine($TestDrive,'Global.json');[IO.File]::WriteAllText($upper,'{}')
        {Get-DotNetGlobalJsonPlan -Path $upper -Version '11.0.101'}|Should -Throw -ExpectedMessage 'Targets must be exact global.json paths.'
        {Get-DotNetGlobalJsonPlan -Path ([IO.Path]::Combine($TestDrive,'absent','global.json')) -Version '11.0.101' -Create}|Should -Throw -ExpectedMessage 'Missing target parent:*'
    }
}

Describe 'Update-DotNetGlobalJson' {
    BeforeEach {
        $path=& $script:newGlobal '{"sdk":{"version":"11.0.100"}}'
        $script:installed=& $script:inventory
        Mock Get-DotNetInstallation -ModuleName DotNetProvisioning {$script:installed}
        Mock Get-DotNetSdkRelease -ModuleName DotNetProvisioning {[pscustomobject]@{Version='11.0.101';RuntimeVersion='11.0.1'}}
    }

    It 'writes the pin after verifying the installed SDK, and backs up the original bytes' {
        $original=[IO.File]::ReadAllBytes($path)
        $result=Update-DotNetGlobalJson -Path $path -Version '11.0.101' -DotNetPath 'C:\sdk\dotnet.exe' -QuietCliRoot $script:checkout -Confirm:$false
        $result.Status|Should -BeExactly 'Updated'
        $result.PreviousVersion|Should -BeExactly '11.0.100'
        ([IO.File]::ReadAllText($path)|ConvertFrom-Json).sdk.version|Should -BeExactly '11.0.101'
        [IO.File]::ReadAllBytes($result.BackupPath)|Should -Be $original
        $result.BackupPath|Should -Match 'global\.json\.bak-\d{8}T\d{9}-[0-9a-f]{32}$'
        Should -Invoke Get-DotNetInstallation -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {$DotNetPath -ceq 'C:\sdk\dotnet.exe'}
        Should -Invoke Get-DotNetInstallation -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter $script:declined
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetProvisioning -Exactly 0
        (Update-DotNetGlobalJson -Path $path -Version '11.0.101' -QuietCliRoot $script:checkout -Confirm:$false).Status|Should -BeExactly 'Unchanged'
    }

    It 'creates an explicitly named missing pin, without a byte order mark, a backup or a leftover' {
        $missing=& $script:newGlobal
        $result=Update-DotNetGlobalJson -Path $missing -Version '11.0.101' -Create -SkipInstalledCheck -Confirm:$false -ErrorAction Stop
        $result.Status|Should -BeExactly 'Updated'
        $result.BackupPath|Should -BeNullOrEmpty
        $bytes=[IO.File]::ReadAllBytes($missing)
        $bytes[0]|Should -Be 0x7B
        $bytes[-1]|Should -Be 0x0A
        @(Get-ChildItem -LiteralPath (Split-Path $missing -Parent) -Force)|Should -HaveCount 1
    }

    It 'refuses to pin an SDK that is not installed, unless explicitly skipped' {
        $script:installed=& $script:inventory @('11.0.100')
        {Update-DotNetGlobalJson -Path $path -Version '11.0.101' -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage 'Exact SDK 11.0.101 is not verified as installed*'
        ([IO.File]::ReadAllText($path)|ConvertFrom-Json).sdk.version|Should -BeExactly '11.0.100'
        $script:installed=& $script:inventory @('11.0.101') -Success $false
        {Update-DotNetGlobalJson -Path $path -Version '11.0.101' -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage 'Exact SDK 11.0.101 is not verified as installed*'
        (Update-DotNetGlobalJson -Path $path -Version '11.0.101' -SkipInstalledCheck -Confirm:$false).Status|Should -BeExactly 'Updated'
    }

    It 'resolves the latest eligible SDK when no version is given' {
        $result=Update-DotNetGlobalJson -Path $path -Channel '11.0' -SkipInstalledCheck -Confirm:$false
        $result.Version|Should -BeExactly '11.0.101'
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {$Channel -ceq '11.0'}
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter $script:declined
    }

    It 'verifies with the dotnet host and the checkout above the module by default' {
        $null=Update-DotNetGlobalJson -Path $path -Version '11.0.101' -Confirm:$false
        Should -Invoke Get-DotNetInstallation -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {$DotNetPath -ceq 'dotnet' -and [IO.Path]::GetFullPath($QuietCliRoot) -ceq $script:checkout}
    }

    It 'replaces the roll-forward policy on request' {
        $null=Update-DotNetGlobalJson -Path $path -Version '11.0.101' -RollForward latestPatch -SkipInstalledCheck -Confirm:$false
        ([IO.File]::ReadAllText($path)|ConvertFrom-Json).sdk.rollForward|Should -BeExactly 'latestPatch'
    }

    It 'targets the global.json of the checkout above the module by default' {
        $result=@(Update-DotNetGlobalJson -WhatIf)
        $result|Should -HaveCount 1
        $result[0].Path|Should -BeExactly ([IO.Path]::Combine($script:checkout,'global.json'))
    }

    It 'names the targets and the version in the preview' {
        $second=& $script:newGlobal '{"sdk":{"version":"11.0.100"}}'
        $text=& $script:whatIfText {Update-DotNetGlobalJson -Path $path,$second -Version '11.0.101' -WhatIf}
        $text|Should -Match ([regex]::Escape("`"Verify SDK 11.0.101; back up and update global.json`" on target `"$path, $second`""))
        $text=& $script:whatIfText {Update-DotNetGlobalJson -Path $path -Channel '11.0' -WhatIf}
        $text|Should -Match ([regex]::Escape("`"Verify SDK latest eligible 11.0; back up and update global.json`" on target `"$path`""))
    }

    It 'validates the whole batch before writing any target' {
        $second=& $script:newGlobal '{"sdk":{"version":"11.0.300"}}'
        {Update-DotNetGlobalJson -Path $path,$second -Version '11.0.101' -SkipInstalledCheck -Confirm:$false}|Should -Throw -ExpectedMessage 'Downgrade blocked*'
        ([IO.File]::ReadAllText($path)|ConvertFrom-Json).sdk.version|Should -BeExactly '11.0.100'
    }

    It 'reports NotApplied and probes nothing under WhatIf' {
        $before=[IO.File]::ReadAllText($path)
        $result=Update-DotNetGlobalJson -Path $path -Version '11.0.101' -WhatIf
        $result.Status|Should -BeExactly 'NotApplied'
        $result.Path|Should -BeExactly $path
        [IO.File]::ReadAllText($path)|Should -BeExactly $before
        Should -Invoke Get-DotNetInstallation -ModuleName DotNetProvisioning -Exactly 0
        Update-DotNetGlobalJson -Path $path -WhatIf|Out-Null
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetProvisioning -Exactly 0
    }

    It 'refuses a pin that changes while its replacement is written, and removes the written copy' {
        $plan=Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101'
        $script:hashReads=0
        Mock Get-FileHash -ModuleName DotNetProvisioning {$script:hashReads++;[pscustomobject]@{Hash=$(if($script:hashReads -eq 1){$plan.OriginalHash}else{'changed'})}}
        {& $script:provisioning {param($p) Write-DotNetGlobalJsonPlan -Plan $p} $plan}|Should -Throw -ExpectedMessage 'global.json changed before replacement.'
        @(Get-ChildItem -LiteralPath (Split-Path $path -Parent) -Filter '*.writing-*')|Should -HaveCount 0
    }

    It 'refuses to replace a pin changed after planning, or created after planning' {
        $plan=Get-DotNetGlobalJsonPlan -Path $path -Version '11.0.101'
        [IO.File]::AppendAllText($path,' ')
        {& $script:provisioning {param($p) Write-DotNetGlobalJsonPlan -Plan $p} $plan}|Should -Throw -ExpectedMessage 'global.json changed after planning:*'
        $missing=& $script:newGlobal
        $created=Get-DotNetGlobalJsonPlan -Path $missing -Version '11.0.101' -Create
        [IO.File]::WriteAllText($missing,'{}')
        {& $script:provisioning {param($p) Write-DotNetGlobalJsonPlan -Plan $p} $created}|Should -Throw -ExpectedMessage 'A global.json target was created after planning.'
        @(Get-ChildItem -LiteralPath (Split-Path $missing -Parent) -Filter '*.writing-*')|Should -HaveCount 0
    }
}

Describe 'Install-DotNetEnvironment' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'dotnet-'+[guid]::NewGuid().ToString('N'))
        $rid=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier
        $extension=if($IsWindows){'.zip'}else{'.tar.gz'}
        $hostName=if($IsWindows){'dotnet.exe'}else{'dotnet'}
        # A real archive with a host file: the installation extracts and promotes it.
        $content=[IO.Path]::Combine($TestDrive,'content-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($content,$hostName)) 'host'
        $null=New-QuietTestFile ([IO.Path]::Combine($content,'sdk','11.0.101','marker.txt')) 'sdk'
        $script:archive=[IO.Path]::Combine($TestDrive,'sdk-'+[guid]::NewGuid().ToString('N')+$extension)
        if($IsWindows){[IO.Compression.ZipFile]::CreateFromDirectory($content,$script:archive)}
        else{$file=[IO.File]::Create($script:archive);$gzip=[IO.Compression.GZipStream]::new($file,[IO.Compression.CompressionLevel]::Fastest);try{[System.Formats.Tar.TarFile]::CreateFromDirectory($content,$gzip,$false)}finally{$gzip.Dispose();$file.Dispose()}}
        $script:hash=(Get-FileHash -LiteralPath $script:archive -Algorithm SHA512).Hash.ToLowerInvariant()
        $script:release=[pscustomobject]@{Version='11.0.101';RuntimeVersion='11.0.1';Files=@(
            [pscustomobject]@{rid=$rid;name="dotnet-sdk-$rid$extension";url="https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-$rid$extension";hash=$script:hash}
            [pscustomobject]@{rid=$rid;name="dotnet-sdk-$rid.pkg";url='https://builds.dotnet.microsoft.com/x.pkg';hash=$script:hash}
        )}
        $script:installed=& $script:inventory
        Mock Get-DotNetSdkRelease -ModuleName DotNetProvisioning {$script:release}
        Mock Get-DotNetInstallation -ModuleName DotNetProvisioning {$script:installed}
        Mock Save-DotNetSdkArchive -ModuleName DotNetProvisioning {param($Uri,$Destination) [IO.File]::Copy($script:archive,$Destination)}
        Mock Invoke-DotNetContainerPull -ModuleName DotNetProvisioning {param($ContainerRuntime,$Image,$Platform) [pscustomobject]@{Image=$Image;Platform=$Platform;Status='Pulled'}}
        Mock Resolve-DotNetContainerRuntime -ModuleName DotNetProvisioning {'podman'}
        Mock Write-Progress -ModuleName DotNetProvisioning {}
        $target=[IO.Path]::Combine($root,'11.0.101')
    }

    It 'stages the archive under its fixed name and writes an LF receipt without BOM' {
        $null=Install-DotNetEnvironment -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false
        Should -Invoke Save-DotNetSdkArchive -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {[IO.Path]::GetFileName($Destination) -ceq "sdk$extension"}
        Should -Invoke Write-Progress -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {$Completed -and $Activity -ceq '.NET SDK installation'}
        Should -Invoke Write-Progress -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {$Activity -ceq '.NET SDK installation' -and $Status -ceq "Downloading SDK 11.0.101 ($rid)"}
        Should -Invoke Write-Progress -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {$Activity -ceq '.NET SDK installation' -and $Status -ceq 'Extracting verified archive and checking SDK/runtimes'}
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter $script:declined
        $bytes=[IO.File]::ReadAllBytes([IO.Path]::Combine($target,'frenchexdev-install.json'))
        $bytes[0]|Should -Be 0x7B
        $bytes[-1]|Should -Be 0x0A
        [Text.Encoding]::UTF8.GetString($bytes)|Should -Match '"InstalledUtc": "\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}\+00:00"'
    }

    It 'installs the tar.gz archive and the dotnet host of a Unix host' {
        $unix=[IO.Path]::Combine($TestDrive,'unix-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($unix,'dotnet')) 'host'
        $null=New-QuietTestFile ([IO.Path]::Combine($unix,'sdk','11.0.101','marker.txt')) 'sdk'
        $script:archive=[IO.Path]::Combine($TestDrive,'sdk-'+[guid]::NewGuid().ToString('N')+'.tar.gz')
        $file=[IO.File]::Create($script:archive);$gzip=[IO.Compression.GZipStream]::new($file,[IO.Compression.CompressionLevel]::Fastest)
        try{[System.Formats.Tar.TarFile]::CreateFromDirectory($unix,$gzip,$false)}finally{$gzip.Dispose();$file.Dispose()}
        $hash=(Get-FileHash -LiteralPath $script:archive -Algorithm SHA512).Hash.ToLowerInvariant()
        $script:release=[pscustomobject]@{Version='11.0.101';RuntimeVersion='11.0.1';Files=@(
            [pscustomobject]@{rid=$rid;name="dotnet-sdk-$rid.tar.gz";url="https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/dotnet-sdk-11.0.101-$rid.tar.gz";hash=$hash}
        )}
        $script:installed=& $script:inventory -Runtime '11.0.1'
        $script:installed.Runtime.Records=@($script:installed.Runtime.Records|Where-Object Name -ne 'Microsoft.WindowsDesktop.App')
        $result=Invoke-QuietTestAsPlatform -Module $script:provisioning -Platform Linux -ScriptBlock {
            Install-DotNetEnvironment -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false
        }
        Should -Invoke Save-DotNetSdkArchive -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {[IO.Path]::GetFileName($Destination) -ceq 'sdk.tar.gz'}
        $result.DotNetPath|Should -BeExactly ([IO.Path]::Combine($target,'dotnet'))
        [IO.File]::ReadAllText([IO.Path]::Combine($target,'dotnet'))|Should -BeExactly 'host'
        [IO.File]::ReadAllText([IO.Path]::Combine($target,'sdk','11.0.101','marker.txt'))|Should -BeExactly 'sdk'
    }

    It 'resolves no container runtime and leaves the session untouched by default' {
        [void][IO.Directory]::CreateDirectory($target)
        $path=$env:PATH;$dotnetRoot=$env:DOTNET_ROOT
        try{
            $result=Install-DotNetEnvironment -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false
            $env:PATH|Should -BeExactly $path
            $env:DOTNET_ROOT|Should -BeExactly $dotnetRoot
        }finally{$env:PATH=$path;$env:DOTNET_ROOT=$dotnetRoot}
        $result.ContainerRuntime|Should -BeNullOrEmpty
        $result.Images|Should -HaveCount 0
        Should -Invoke Resolve-DotNetContainerRuntime -ModuleName DotNetProvisioning -Exactly 0
    }

    It 'pulls the stable channel tag for Linux amd64 with the checkout above the module by default' {
        [void][IO.Directory]::CreateDirectory($target)
        $result=Install-DotNetEnvironment -InstallRoot $root -PullImages -Confirm:$false
        @($result.Images.Image)|Should -Be @('mcr.microsoft.com/dotnet/sdk:11.0','mcr.microsoft.com/dotnet/runtime:11.0','mcr.microsoft.com/dotnet/aspnet:11.0','mcr.microsoft.com/dotnet/runtime-deps:11.0')
        Should -Invoke Invoke-DotNetContainerPull -ModuleName DotNetProvisioning -Exactly 4 -ParameterFilter {$Platform -ceq 'linux/amd64'}
        Should -Invoke Invoke-DotNetContainerPull -ModuleName DotNetProvisioning -Exactly 4 -ParameterFilter $script:declined
        Should -Invoke Resolve-DotNetContainerRuntime -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {[IO.Path]::GetFullPath($WorkspaceRoot) -ceq $script:checkout}
    }

    It 'previews the checkout installation root and pin by default' {
        $result=Install-DotNetEnvironment -WhatIf
        $result.InstallRoot|Should -BeExactly ([IO.Path]::Combine($script:checkout,'.dotnet'))
        @($result.GlobalJsonPath)|Should -HaveCount 1
        [IO.Path]::GetFullPath(@($result.GlobalJsonPath)[0])|Should -BeExactly ([IO.Path]::Combine($script:checkout,'global.json'))
    }

    It 'names the requested SDK and options in the preview' {
        $text=& $script:whatIfText {Install-DotNetEnvironment -Version '11.0.101' -InstallRoot $root -PullImages -UpdateGlobalJson -WhatIf}
        $text|Should -Match ([regex]::Escape("`"Install SDK 11.0.101 (includes .NET/ASP.NET/Desktop where supported); images=True; global.json=True; activate session=False`" on target `"$root`""))
        $text=& $script:whatIfText {Install-DotNetEnvironment -Channel '11.0' -InstallRoot $root -ActivateSession -WhatIf}
        $text|Should -Match ([regex]::Escape("`"Install SDK latest eligible 11.0 (includes .NET/ASP.NET/Desktop where supported); images=False; global.json=False; activate session=True`" on target `"$root`""))
    }

    It 'downloads, verifies, extracts and promotes the SDK into its version directory' {
        $result=Install-DotNetEnvironment -Channel '11.0' -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false
        $result.Status|Should -BeExactly 'Installed'
        $result.SdkDirectory|Should -BeExactly $target
        $result.DotNetPath|Should -BeExactly ([IO.Path]::Combine($target,$hostName))
        [IO.File]::ReadAllText([IO.Path]::Combine($target,'sdk','11.0.101','marker.txt'))|Should -BeExactly 'sdk'
        $receipt=[IO.File]::ReadAllText([IO.Path]::Combine($target,'frenchexdev-install.json'))|ConvertFrom-Json
        $receipt.Sha512|Should -BeExactly $script:hash
        $receipt.Rid|Should -BeExactly $rid
        @(Get-ChildItem -LiteralPath $root -Force -Filter '.staging-*')|Should -HaveCount 0
        Should -Invoke Save-DotNetSdkArchive -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {[string]$Uri -like "*dotnet-sdk-11.0.101-$rid$extension" -and $TimeoutSeconds -eq 900}
        Should -Invoke Get-DotNetInstallation -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {$DotNetPath -like '*payload*'}
        $result.SessionActivated|Should -BeFalse
    }

    It 'reuses a complete installed version after verifying it' {
        [void][IO.Directory]::CreateDirectory($target)
        $result=Install-DotNetEnvironment -Version '11.0.101' -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false
        $result.Status|Should -BeExactly 'AlreadyInstalled'
        Should -Invoke Save-DotNetSdkArchive -ModuleName DotNetProvisioning -Exactly 0
        Should -Invoke Get-DotNetInstallation -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {$DotNetPath -ceq [IO.Path]::Combine($target,$hostName)}
        Should -Invoke Get-DotNetInstallation -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter $script:declined
    }

    It 'refuses an existing version directory when <Case>' -ForEach @(
        @{Case='the SDK inventory failed';Edit={param($found) $found.Sdk.Success=$false}}
        @{Case='the runtime inventory failed';Edit={param($found) $found.Runtime.Success=$false}}
        @{Case='the SDK is not listed';Edit={param($found) $found.Sdk.Records=@()}}
    ) {
        [void][IO.Directory]::CreateDirectory($target)
        & $Edit $script:installed
        {Install-DotNetEnvironment -Version '11.0.101' -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage 'Installed SDK verification failed or was incomplete.'
    }

    It 'requires the Windows Desktop runtime on a Windows host' {
        [void][IO.Directory]::CreateDirectory($target)
        $script:release.Files[0].name="dotnet-sdk-$rid.zip"
        $script:installed.Runtime.Records=@($script:installed.Runtime.Records|Where-Object Name -ne 'Microsoft.WindowsDesktop.App')
        {Invoke-QuietTestAsPlatform -Module $script:provisioning -Platform Windows -ScriptBlock {
            Install-DotNetEnvironment -Version '11.0.101' -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false
        }}|Should -Throw -ExpectedMessage 'Required runtime not verified: Microsoft.WindowsDesktop.App 11.0.1'
    }

    It 'installs the zip archive and the dotnet.exe host of a Windows host' {
        $windows=[IO.Path]::Combine($TestDrive,'windows-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($windows,'dotnet.exe')) 'host'
        $script:archive=[IO.Path]::Combine($TestDrive,'sdk-'+[guid]::NewGuid().ToString('N')+'.zip')
        [IO.Compression.ZipFile]::CreateFromDirectory($windows,$script:archive)
        $hash=(Get-FileHash -LiteralPath $script:archive -Algorithm SHA512).Hash.ToLowerInvariant()
        $script:release=[pscustomobject]@{Version='11.0.101';RuntimeVersion='11.0.1';Files=@(
            [pscustomobject]@{rid=$rid;name="dotnet-sdk-$rid.tar.gz";url='https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/sdk.tar.gz';hash=$hash}
            [pscustomobject]@{rid=$rid;name="dotnet-sdk-$rid.zip";url='https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/sdk.zip';hash=$hash}
        )}
        $result=Invoke-QuietTestAsPlatform -Module $script:provisioning -Platform Windows -ScriptBlock {
            Install-DotNetEnvironment -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false
        }
        Should -Invoke Save-DotNetSdkArchive -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {[IO.Path]::GetFileName($Destination) -ceq 'sdk.zip' -and ([string]$Uri).EndsWith('/sdk.zip',[StringComparison]::Ordinal)}
        $result.DotNetPath|Should -BeExactly ([IO.Path]::Combine($target,'dotnet.exe'))
        [IO.File]::ReadAllText($result.DotNetPath)|Should -BeExactly 'host'
    }

    It 'accepts every platform of the official images' {
        (Install-DotNetEnvironment -InstallRoot $root -Platform 'linux/amd64','linux/arm64','windows/amd64','windows/arm64' -WhatIf).Status|Should -BeExactly 'NotApplied'
    }

    It 'refuses an existing version directory whose runtimes are incomplete' {
        [void][IO.Directory]::CreateDirectory($target)
        $script:installed.Runtime.Records=@($script:installed.Runtime.Records|Where-Object Name -ne 'Microsoft.AspNetCore.App')
        {Install-DotNetEnvironment -Version '11.0.101' -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage 'Required runtime not verified: Microsoft.AspNetCore.App 11.0.1'
        $script:installed=& $script:inventory @('11.0.100')
        {Install-DotNetEnvironment -Version '11.0.101' -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage 'Installed SDK verification failed or was incomplete.'
    }

    It 'extracts nothing when the archive digest differs, and removes its staging directory' {
        $script:release.Files[0].hash='0'*128
        {Install-DotNetEnvironment -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage 'SDK archive SHA-512 mismatch; nothing was extracted or promoted.'
        Test-Path -LiteralPath $target|Should -BeFalse
        @(Get-ChildItem -LiteralPath $root -Force)|Should -HaveCount 0
    }

    It 'does not promote an extracted payload that fails verification' {
        $script:installed=& $script:inventory -Runtime '11.0.0'
        {Install-DotNetEnvironment -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage 'Required runtime not verified:*'
        Test-Path -LiteralPath $target|Should -BeFalse
        @(Get-ChildItem -LiteralPath $root -Force)|Should -HaveCount 0
    }

    It 'rejects release metadata without one valid archive for this host' {
        $script:release.Files=@($script:release.Files[1])
        {Install-DotNetEnvironment -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage "No unique SDK archive for this PowerShell host RID: $rid"
        $script:release=[pscustomobject]@{Version='11.0.101';RuntimeVersion='11.0.1';Files=@([pscustomobject]@{rid=$rid;name="dotnet-sdk-$rid$extension";url='https://builds.dotnet.microsoft.com/x';hash='abc'})}
        {Install-DotNetEnvironment -InstallRoot $root -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage 'No valid published SDK SHA-512.'
    }

    It 'pulls every repository for each platform with the resolved runtime' {
        [void][IO.Directory]::CreateDirectory($target)
        $script:release.Version='11.0.200-rc.1'
        $target=[IO.Path]::Combine($root,'11.0.200-rc.1');[void][IO.Directory]::CreateDirectory($target)
        $script:installed=& $script:inventory @('11.0.200-rc.1')
        $result=Install-DotNetEnvironment -Preleases -InstallRoot $root -PullImages -Platform 'linux/amd64','linux/arm64','linux/amd64' -ImageVariant 'alpine' -QuietCliRoot $script:checkout -Confirm:$false
        $result.ContainerRuntime|Should -BeExactly 'podman'
        $result.Images|Should -HaveCount 8
        $result.Images[0].Image|Should -BeExactly 'mcr.microsoft.com/dotnet/sdk:11.0-preview-alpine'
        Should -Invoke Invoke-DotNetContainerPull -ModuleName DotNetProvisioning -Exactly 8 -ParameterFilter {$ContainerRuntime -ceq 'podman'}
        Should -Invoke Resolve-DotNetContainerRuntime -ModuleName DotNetProvisioning -Exactly 1 -ParameterFilter {$WorkspaceRoot -ceq $script:checkout}
    }

    It 'updates the selected pins with the relative SDK directory after installation' {
        $global=& $script:newGlobal '{"sdk":{"version":"11.0.100"}}'
        $result=Install-DotNetEnvironment -InstallRoot $root -UpdateGlobalJson -GlobalJsonPath $global -QuietCliRoot $script:checkout -Confirm:$false
        $result.GlobalJson[0].Status|Should -BeExactly 'Updated'
        $sdk=([IO.File]::ReadAllText($global)|ConvertFrom-Json).sdk
        $sdk.version|Should -BeExactly '11.0.101'
        $sdk.paths[0]|Should -BeExactly ([IO.Path]::GetRelativePath((Split-Path $global -Parent),$target).Replace('\','/'))
        $sdk.paths[-1]|Should -BeExactly '$host$'
    }

    It 'validates the pins before downloading anything' {
        $global=& $script:newGlobal '{"sdk":{"version":"11.0.300"}}'
        {Install-DotNetEnvironment -InstallRoot $root -UpdateGlobalJson -GlobalJsonPath $global -QuietCliRoot $script:checkout -Confirm:$false}|Should -Throw -ExpectedMessage 'Downgrade blocked*'
        Should -Invoke Save-DotNetSdkArchive -ModuleName DotNetProvisioning -Exactly 0
        Test-Path -LiteralPath $root|Should -BeFalse
    }

    It 'activates only this process environment on request' {
        [void][IO.Directory]::CreateDirectory($target)
        $path=$env:PATH;$dotnetRoot=$env:DOTNET_ROOT
        try{
            $result=Install-DotNetEnvironment -InstallRoot $root -ActivateSession -QuietCliRoot $script:checkout -Confirm:$false
            $result.SessionActivated|Should -BeTrue
            $env:DOTNET_ROOT|Should -BeExactly $target
            $env:PATH|Should -BeExactly ($target+[IO.Path]::PathSeparator+$path)
        }finally{$env:PATH=$path;$env:DOTNET_ROOT=$dotnetRoot}
    }

    It 'rejects an invalid explicit version before any request' {
        {Install-DotNetEnvironment -Version '11.0' -InstallRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage 'Version must be a complete SDK version.'
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetProvisioning -Exactly 0
    }

    It 'probes, downloads and writes nothing under WhatIf' {
        $result=Install-DotNetEnvironment -Version '11.0.101' -InstallRoot $root -PullImages -UpdateGlobalJson -WhatIf
        $result.Status|Should -BeExactly 'NotApplied'
        $result.InstallRoot|Should -BeExactly $root
        Test-Path -LiteralPath $root|Should -BeFalse
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetProvisioning -Exactly 0
        Should -Invoke Resolve-DotNetContainerRuntime -ModuleName DotNetProvisioning -Exactly 0
    }
}

Describe 'Remove-DotNetSdkStaging' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'stage-'+[guid]::NewGuid().ToString('N'))
        $null=New-Item -ItemType Directory -Path $root
        $script:remove={param($r,$s) & $script:provisioning {param($r,$s) $ErrorActionPreference='Stop';Remove-DotNetSdkStaging -Root $r -Staging $s} $r $s}
    }

    It 'removes one direct staging child and accepts an absent one' {
        $staging=[IO.Path]::Combine($root,'.staging-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($staging,'payload','x.txt')) 'x'
        & $script:remove $root $staging
        Test-Path -LiteralPath $staging|Should -BeFalse
        {& $script:remove $root $staging}|Should -Not -Throw
    }

    It 'refuses <Case> and deletes nothing' -ForEach @(
        @{Case='a staging directory under another parent';Make={param($r) [IO.Path]::Combine($r,'nested','.staging-'+[guid]::NewGuid().ToString('N'))}}
        @{Case='a directory without the staging name';Make={param($r) [IO.Path]::Combine($r,'11.0.101')}}
        @{Case='a staging name with an extra suffix';Make={param($r) [IO.Path]::Combine($r,'.staging-'+[guid]::NewGuid().ToString('N')+'x')}}
    ) {
        $path=& $Make $root
        $null=New-QuietTestFile ([IO.Path]::Combine($path,'keep.txt')) 'keep'
        {& $script:remove $root $path}|Should -Throw -ExpectedMessage 'Unsafe staging cleanup target.'
        Test-Path -LiteralPath ([IO.Path]::Combine($path,'keep.txt'))|Should -BeTrue
    }
}

Describe 'Save-DotNetSdkArchive' {
    It 'refuses an untrusted download host before connecting' -ForEach @(@{Uri='https://example.com/sdk.zip'},@{Uri='http://builds.dotnet.microsoft.com/sdk.zip'}) {
        {& $script:provisioning {param($u,$d) Save-DotNetSdkArchive -Uri $u -Destination $d -TimeoutSeconds 5} $Uri ([IO.Path]::Combine($TestDrive,'never.zip'))}|Should -Throw -ExpectedMessage 'Untrusted SDK archive URL.'
        Test-Path -LiteralPath ([IO.Path]::Combine($TestDrive,'never.zip'))|Should -BeFalse
    }

    It 'trusts the official host <Name> over HTTPS only' -ForEach @(@{Name='builds.dotnet.microsoft.com'},@{Name='download.visualstudio.microsoft.com'},@{Name='dotnetcli.azureedge.net'}) {
        & $script:provisioning {param($n) Test-DotNetSdkArchiveUri ([uri]"https://$n/sdk.zip")} $Name|Should -BeTrue
        & $script:provisioning {param($n) Test-DotNetSdkArchiveUri ([uri]"http://$n/sdk.zip")} $Name|Should -BeFalse
    }

    It 'downloads a trusted address through the receiver with the host check as final predicate' {
        Mock Receive-DotNetSdkArchive -ModuleName DotNetProvisioning {$script:received=[pscustomobject]@{Uri=[string]$Uri;Destination=$Destination;Timeout=$TimeoutSeconds;Accept=(& $AcceptFinalUri ([uri]'https://example.com/x'))}}
        & $script:provisioning {Save-DotNetSdkArchive -Uri 'https://builds.dotnet.microsoft.com/sdk.zip' -Destination 'C:/sdk.zip' -TimeoutSeconds 9}
        $received.Uri|Should -BeExactly 'https://builds.dotnet.microsoft.com/sdk.zip'
        $received.Destination|Should -BeExactly 'C:/sdk.zip'
        $received.Timeout|Should -Be 9
        $received.Accept|Should -BeFalse
    }
}

Describe 'Receive-DotNetSdkArchive' {
    BeforeEach {
        $script:destination=[IO.Path]::Combine($TestDrive,'download-'+[guid]::NewGuid().ToString('N')+'.zip')
        $script:receive={param($Uri,[scriptblock]$Accept) & $script:provisioning {param($u,$d,$a) Receive-DotNetSdkArchive -Uri $u -Destination $d -TimeoutSeconds 30 -AcceptFinalUri $a} $Uri $script:destination $Accept}
    }

    It 'streams the answer of an accepted address to a new file' {
        $responder=Start-QuietTestHttpResponder -Body ([Text.Encoding]::ASCII.GetBytes('archive bytes'))
        try{& $receive ($responder.Uri+'sdk.zip') {$true}}finally{Stop-QuietTestHttpResponder $responder}
        [IO.File]::ReadAllText($destination)|Should -BeExactly 'archive bytes'
    }

    It 'refuses an answer from an address the caller does not accept, before creating the file' {
        $responder=Start-QuietTestHttpResponder -Body ([Text.Encoding]::ASCII.GetBytes('archive bytes'))
        try{{& $receive ($responder.Uri+'sdk.zip') {param($final) $final.Host -ceq 'builds.dotnet.microsoft.com'}}|Should -Throw -ExpectedMessage 'Untrusted SDK download redirect.'}
        finally{Stop-QuietTestHttpResponder $responder}
        Test-Path -LiteralPath $destination|Should -BeFalse
    }

    It 'fails on an unsuccessful status without creating the file' {
        $responder=Start-QuietTestHttpResponder -StatusCode 404
        try{{& $receive ($responder.Uri+'sdk.zip') {$true}}|Should -Throw}finally{Stop-QuietTestHttpResponder $responder}
        Test-Path -LiteralPath $destination|Should -BeFalse
    }

    It 'reports the connection failure itself when no answer arrives' {
        $responder=Start-QuietTestHttpResponder -Body ([Text.Encoding]::ASCII.GetBytes('archive bytes'))
        Stop-QuietTestHttpResponder $responder
        $failure=$null
        try{& $receive ($responder.Uri+'sdk.zip') {$true}}catch{$failure=$_}
        $failure|Should -Not -BeNullOrEmpty
        $failure.Exception.ToString()|Should -Match 'HttpRequestException' -Because 'the cleanup of a download that never got a response must not replace its error'
        Test-Path -LiteralPath $destination|Should -BeFalse
    }
}

Describe 'Resolve-DotNetContainerRuntime' {
    BeforeAll {
        & $script:provisioning {param($root) Import-Module ([IO.Path]::Combine($root,'scripts/lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop} $script:checkout
    }

    It 'resolves an available engine through the checkout contract' {
        Mock Resolve-QuietVirtEngine -ModuleName DotNetProvisioning {"$ContainerRuntime|$Available|$WorkspaceRoot"}
        Push-Location -LiteralPath $script:checkout
        try{$resolved=& $script:provisioning {Resolve-DotNetContainerRuntime -ContainerRuntime 'docker' -WorkspaceRoot '.'}}finally{Pop-Location}
        $resolved|Should -BeExactly ('docker|True|'+$script:checkout)
    }
}

Describe 'Expand-DotNetSdkArchive' {
    It 'extracts a <Kind> archive into the staging directory on every platform' -ForEach @(@{Kind='zip'},@{Kind='tar.gz'}) {
        $name=[guid]::NewGuid().ToString('N')
        $source=[IO.Path]::Combine($TestDrive,'sdk-source-'+$name)
        $null=New-QuietTestFile ([IO.Path]::Combine($source,'host','fxr.txt')) 'resolver'
        $archive=[IO.Path]::Combine($TestDrive,'sdk-'+$name+'.'+$Kind)
        if($Kind -ceq 'zip'){[IO.Compression.ZipFile]::CreateFromDirectory($source,$archive)}
        else{
            $file=[IO.File]::Create($archive);$gzip=[IO.Compression.GZipStream]::new($file,[IO.Compression.CompressionMode]::Compress)
            try{[Formats.Tar.TarFile]::CreateFromDirectory($source,$gzip,$false)}finally{$gzip.Dispose();$file.Dispose()}
        }
        $destination=[IO.Path]::Combine($TestDrive,'sdk-staging-'+$name)
        [void][IO.Directory]::CreateDirectory($destination)
        & $script:provisioning {param($Archive,$Destination) Expand-DotNetSdkArchive -Archive $Archive -Destination $Destination} $archive $destination
        [IO.File]::ReadAllText([IO.Path]::Combine($destination,'host','fxr.txt'))|Should -BeExactly 'resolver'
        # A second extraction meets the files of the first one, and replaces none.
        [IO.File]::WriteAllText([IO.Path]::Combine($destination,'host','fxr.txt'),'kept')
        {& $script:provisioning {param($Archive,$Destination) Expand-DotNetSdkArchive -Archive $Archive -Destination $Destination} $archive $destination}|Should -Throw
        [IO.File]::ReadAllText([IO.Path]::Combine($destination,'host','fxr.txt'))|Should -BeExactly 'kept'
    }
}