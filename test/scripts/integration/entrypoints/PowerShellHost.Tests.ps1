#requires -Version 7.7
# Entry points that plan and extract the pinned PowerShell CI hosts, over owned fixture locks and archive caches.
# Every run is offline: either WhatIf, a refused lock, or a checksum-addressed cache hit.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:scriptsRoot=Get-QuietTestScriptsRoot
    $script:initializer=[IO.Path]::Combine($scriptsRoot,'Initialize-PowerShellHost.ps1')
    $script:selector=[IO.Path]::Combine($scriptsRoot,'Select-PowerShellCiMatrix.ps1')
    $script:utf8=[Text.UTF8Encoding]::new($false)
    # Runs one entry point in a child pwsh and returns its JSON-serialized pipeline output or its error message.
    $script:harness=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'Invoke-EntryPoint.ps1')) @'
param([string]$EntryPoint,[string]$ArgumentsJson)
$ErrorActionPreference='Stop'
$arguments=@{}
foreach($property in (ConvertFrom-Json $ArgumentsJson).PSObject.Properties){$arguments[$property.Name]=$property.Value}
try{$result=& $EntryPoint @arguments}catch{'ERROR:'+$_.Exception.Message;exit 3}
ConvertTo-Json -InputObject @($result) -Compress -Depth 4
'@
    function Invoke-EntryPoint([string]$Path,[hashtable]$Arguments){
        $run=Invoke-QuietTestScript -ScriptPath $harness -ArgumentList @($Path,(ConvertTo-Json $Arguments -Compress)) -TimeoutSeconds 120
        $last=@($run.Output.Trim() -split '\r?\n')[-1]
        if($run.ExitCode -eq 3){return [pscustomobject]@{Error=$last.Substring(6)}}
        $run.ExitCode|Should -Be 0 -Because $run.Error
        [pscustomobject]@{Error=$null;Result=@(ConvertFrom-Json $last)}
    }
    # Builds one owned workspace whose lock pins an archive of the given bytes, and caches that archive.
    function New-HostWorkspace([string]$Rid,[string]$Content,[hashtable]$Change=@{}){
        $workspace=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $source=[IO.Path]::Combine($workspace,'input')
        [void][IO.Directory]::CreateDirectory($source)
        $windows=$Rid.StartsWith('win-')
        [IO.File]::WriteAllText([IO.Path]::Combine($source,$(if($windows){'pwsh.exe'}else{'pwsh'})),$Content,$utf8)
        $extension=if($windows){'zip'}else{'tar.gz'}
        $archive=[IO.Path]::Combine($workspace,'fixture.'+$extension)
        if($windows){[IO.Compression.ZipFile]::CreateFromDirectory($source,$archive)}
        else{
            $file=[IO.File]::Create($archive);$gzip=[IO.Compression.GZipStream]::new($file,[IO.Compression.CompressionLevel]::Optimal)
            try{[System.Formats.Tar.TarFile]::CreateFromDirectory($source,$gzip,$false)}finally{$gzip.Dispose();$file.Dispose()}
        }
        $hash=(Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
        $hostSpec=[ordered]@{Channel='stable';Rid=$Rid;Version='7.7.0';RuntimeMajor=11;SHA256=$hash}
        $lock=[ordered]@{SchemaVersion=1;StableVersion='7.7.0';Preview=[ordered]@{Version='7.8.0-preview.1';Available=$false};Hosts=@($hostSpec)}
        foreach($entry in $Change.GetEnumerator()){$hostSpec[$entry.Key]=$entry.Value}
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($workspace,'build'))
        [IO.File]::WriteAllText([IO.Path]::Combine($workspace,'build','powershell-hosts.lock.json'),(ConvertTo-Json $lock -Depth 5),$utf8)
        $cache=[IO.Path]::Combine($workspace,'.cache','powershell-hosts')
        [void][IO.Directory]::CreateDirectory($cache)
        [IO.File]::Copy($archive,[IO.Path]::Combine($cache,$hash+'.'+$extension))
        [pscustomobject]@{Root=$workspace;Hash=$hash;Cached=[IO.Path]::Combine($cache,$hash+'.'+$extension)}
    }
}

Describe 'Initialize-PowerShellHost.ps1' {
    It 'extracts the cached <Rid> archive twice into new directories with a receipt' -ForEach @(
        @{Rid='linux-x64'}
        @{Rid='win-x64'}
    ) {
        $fixture=New-HostWorkspace $Rid 'owned host archive'
        foreach($index in 1,2){
            $output=[IO.Path]::Combine($fixture.Root,'output-'+$index)
            $run=Invoke-EntryPoint $initializer @{Channel='stable';RuntimeIdentifier=$Rid;WorkspaceRoot=$fixture.Root;OutputDirectory=$output}
            $run.Error|Should -BeNullOrEmpty
            $receipt=$run.Result[0]
            $receipt.ArchiveSHA256|Should -BeExactly $fixture.Hash
            $receipt.Version|Should -BeExactly '7.7.0'
            [IO.File]::ReadAllText($receipt.Executable,$utf8)|Should -BeExactly 'owned host archive'
            (Get-Content -LiteralPath ([IO.Path]::Combine($output,'host-receipt.json')) -Raw|ConvertFrom-Json).ArchiveSHA256|Should -BeExactly $fixture.Hash
        }
    }

    It 'refuses a tampered cached archive before extraction' {
        $fixture=New-HostWorkspace 'linux-x64' 'owned host archive'
        [IO.File]::WriteAllText($fixture.Cached,'tampered',$utf8)
        $output=[IO.Path]::Combine($fixture.Root,'damaged')
        (Invoke-EntryPoint $initializer @{Channel='stable';RuntimeIdentifier='linux-x64';WorkspaceRoot=$fixture.Root;OutputDirectory=$output}).Error|Should -BeExactly 'PowerShellHostCacheChecksumMismatch'
        Test-Path -LiteralPath ([IO.Path]::Combine($output,'host'))|Should -BeFalse
    }

    It 'refuses <Label> without creating the output directory' -ForEach @(
        @{Label='an unpublished preview';Channel='preview';Change=@{};Error='PowerShellPreviewNotPublished: 7.8.0-preview.1'}
        @{Label='a RID missing from the lock';Channel='stable';Rid='linux-arm64';Change=@{};Error='PowerShellHostLockInvalid'}
        @{Label='a lowercase archive hash';Channel='stable';Change=@{SHA256=('a'*64)};Error='PowerShellHostIdentityInvalid'}
        @{Label='a version outside PowerShell 7';Channel='stable';Change=@{Version='8.0.0'};Error='PowerShellHostIdentityInvalid'}
    ) {
        $fixture=New-HostWorkspace 'linux-x64' 'owned host archive' $Change
        $output=[IO.Path]::Combine($fixture.Root,'refused')
        $rid=if($Rid){$Rid}else{'linux-x64'}
        (Invoke-EntryPoint $initializer @{Channel=$Channel;RuntimeIdentifier=$rid;WorkspaceRoot=$fixture.Root;OutputDirectory=$output}).Error|Should -BeExactly $Error
        Test-Path -LiteralPath $output|Should -BeFalse
    }

    It 'refuses an existing output directory' {
        $fixture=New-HostWorkspace 'linux-x64' 'owned host archive'
        $output=[IO.Path]::Combine($fixture.Root,'existing')
        [void][IO.Directory]::CreateDirectory($output)
        (Invoke-EntryPoint $initializer @{Channel='stable';RuntimeIdentifier='linux-x64';WorkspaceRoot=$fixture.Root;OutputDirectory=$output}).Error|Should -BeExactly 'PowerShellHostDirectoryExists'
        @(Get-ChildItem -LiteralPath $output -Force)|Should -BeNullOrEmpty
    }

    It 'writes nothing under WhatIf, even for an unpublished preview' {
        $fixture=New-HostWorkspace 'win-x64' 'owned host archive'
        $output=[IO.Path]::Combine($fixture.Root,'preview')
        (Invoke-EntryPoint $initializer @{Channel='preview';RuntimeIdentifier='win-x64';WorkspaceRoot=$fixture.Root;OutputDirectory=$output;WhatIf=$true}).Error|Should -BeNullOrEmpty
        Test-Path -LiteralPath $output|Should -BeFalse
    }
}

Describe 'Select-PowerShellCiMatrix.ps1' {
    It 'writes nothing under WhatIf' {
        $output=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'),'github-output')
        (Invoke-EntryPoint $selector @{IncludePreview=$true;OutputPath=$output;WhatIf=$true}).Error|Should -BeNullOrEmpty
        Test-Path -LiteralPath ([IO.Path]::GetDirectoryName($output))|Should -BeFalse
    }
}
