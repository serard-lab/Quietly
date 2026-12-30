#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:library = Import-QuietTestLibrary -Name RunToolCache
    $newPackage={param([string]$Name,[string]$Entrypoint)
        $stage=[IO.Path]::Combine($TestDrive,'stage-'+[guid]::NewGuid().ToString('N'));$null=New-QuietTestFile ([IO.Path]::Combine($stage,$Entrypoint)) '@{}'
        $archive=$stage+'.zip';[IO.Compression.ZipFile]::CreateFromDirectory($stage,$archive)
        $bytes=[IO.File]::ReadAllBytes($archive)
        [pscustomobject]@{Bytes=$bytes;Package=@{Name=$Name;Version='1.0.0';Url="https://example.invalid/$Name";SHA256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes));Entrypoint=$Entrypoint}}
    }
}

Describe 'Get-RunTestToolPackages' {
    It 'pins Pester 6.3.0, PSScriptAnalyzer 1.25.0 and PSMutant 0.10.1 by SHA-256 in catalogue order' {
        $packages=@(Get-RunTestToolPackages)
        $packages.Name|Should -Be @('Pester','PSScriptAnalyzer','PSMutant')
        $packages[0].Version|Should -BeExactly '6.3.0'
        $packages[1].Version|Should -BeExactly '1.25.0'
        $packages[2].Version|Should -BeExactly '0.10.1'
        $packages.Entrypoint|Should -Be @('Pester.psd1','PSScriptAnalyzer.psd1','PSMutant.psd1')
        foreach($package in $packages){$package.SHA256|Should -Match '^[0-9A-F]{64}$';$package.Url|Should -BeLike 'https://www.powershellgallery.com/api/v2/package/*'}
    }
    It 'selects <Tool> once' -ForEach @(@{Tool=@('pester');Names=@('Pester')};@{Tool=@('scriptanalyzer','pester');Names=@('Pester','PSScriptAnalyzer')};@{Tool=@('scriptanalyzer');Names=@('PSScriptAnalyzer')};@{Tool=@('psmutant');Names=@('PSMutant')};@{Tool=@('psmutant','pester');Names=@('Pester','PSMutant')}) {
        @(Get-RunTestToolPackages -Tool $Tool).Name|Should -Be $Names
    }
    It 'rejects an unknown tool' {
        {Get-RunTestToolPackages -Tool 'nunit'}|Should -Throw
    }
    It 'rejects four tools' {
        {Get-RunTestToolPackages -Tool 'pester','scriptanalyzer','psmutant','pester'}|Should -Throw
    }
}

Describe 'Get-RunEngineQualificationPackages' {
    It 'pins coverlet.console and dotnet-stryker to nuget.org archives by SHA-256' {
        $packages=@(Get-RunEngineQualificationPackages)
        @($packages|ForEach-Object {$_.Name+'@'+$_.Version})|Should -Be @('coverlet.console@10.1.1','dotnet-stryker@5.2.0')
        @($packages|ForEach-Object {$_.SHA256})|Should -Be @('8B24BA7E593AA85E155A016460AF950CAB5AF3E434B6B6F979516923AFAD7F54','A5085504E781020F9F9096321C4D79AED586714BEF4DF7879526DF90F07846B2')
        @($packages|ForEach-Object {$_.Entrypoint})|Should -Be @('tools/net10.0/any/coverlet.console.dll','tools/net10.0/any/Stryker.CLI.dll')
        $packages|ForEach-Object {$_.Url|Should -BeExactly ('https://api.nuget.org/v3-flatcontainer/'+$_.Name+'/'+$_.Version+'/'+$_.Name+'.'+$_.Version+'.nupkg')}
    }
    It 'selects <Tool> once' -ForEach @(@{Tool=@('coverlet');Names=@('coverlet.console')};@{Tool=@('stryker');Names=@('dotnet-stryker')};@{Tool=@('stryker','coverlet');Names=@('coverlet.console','dotnet-stryker')}) {
        @(Get-RunEngineQualificationPackages -Tool $Tool|ForEach-Object {$_.Name})|Should -Be $Names
    }
    It 'rejects <Case>' -ForEach @(@{Case='an unknown tool';Tool=@('nunit')};@{Case='three names';Tool=@('coverlet','stryker','coverlet')};@{Case='no name';Tool=@()}) {
        {Get-RunEngineQualificationPackages -Tool $Tool}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Get-RunEngineQualificationPackages'
    }
}

Describe 'Get-RunProfilerPackages' {
    It 'pins both diagnostic packages by SHA-256 in catalogue order' {
        $packages=@(Get-RunProfilerPackages)
        $packages.Name|Should -Be @('Profiler','dotnet-trace')
        foreach($package in $packages){
            $package.SHA256|Should -Match '^[0-9A-F]{64}$'
            $package.Url|Should -Match ('^https://[^ ]+/'+[regex]::Escape($package.Version)+'(/|$|/dotnet-trace\.)')
            $package.Entrypoint|Should -Not -BeNullOrEmpty
        }
    }
    It 'selects <Module> once in catalogue order' -ForEach @(@{Module=@('profiler');Names=@('Profiler')};@{Module=@('dottrace');Names=@('dotnet-trace')};@{Module=@('dottrace','profiler');Names=@('Profiler','dotnet-trace')}) {
        @(Get-RunProfilerPackages -Module $Module).Name|Should -Be $Names
    }
    It 'rejects <Case>' -ForEach @(@{Case='an unknown module';Module=@('perfview')};@{Case='three modules';Module=@('profiler','dottrace','profiler')};@{Case='an empty list';Module=@()}) {
        {Get-RunProfilerPackages -Module $Module}|Should -Throw
    }
}

Describe 'Test-RunToolTransientDownloadError' {
    BeforeAll {
        $http={param([AllowNull()]$Code,[Exception]$Inner=$null) if($null -eq $Code){[Net.Http.HttpRequestException]::new('no status',$Inner)}else{[Net.Http.HttpRequestException]::new('status',$Inner,[Enum]::ToObject([Net.HttpStatusCode],[int]$Code))}}
    }
    It 'reads HTTP <Code> as transient: <Expected>' -ForEach @(
        @{Code=407;Expected=$false};@{Code=408;Expected=$true};@{Code=409;Expected=$false}
        @{Code=428;Expected=$false};@{Code=429;Expected=$true};@{Code=430;Expected=$false}
        @{Code=404;Expected=$false};@{Code=499;Expected=$false};@{Code=500;Expected=$true}
        @{Code=503;Expected=$true};@{Code=599;Expected=$true};@{Code=600;Expected=$false}
    ) {
        Test-RunToolTransientDownloadError -Exception (& $http $Code)|Should -Be $Expected
    }
    It 'reads <Case> as transient: <Expected>' -ForEach @(
        @{Case='a connection failure without a status';Expected=$true;Make={& $http $null}}
        @{Case='a timeout';Expected=$true;Make={[TimeoutException]::new('slow')}}
        @{Case='a cancelled request';Expected=$true;Make={[Threading.Tasks.TaskCanceledException]::new('cancelled')}}
        @{Case='a 503 wrapped by a .NET method call';Expected=$true;Make={[Management.Automation.MethodInvocationException]::new('Exception calling "GetResult"',(& $http 503))}}
        @{Case='a 404 wrapped by a .NET method call';Expected=$false;Make={[Management.Automation.MethodInvocationException]::new('Exception calling "GetResult"',(& $http 404))}}
        @{Case='a timeout wrapped twice';Expected=$true;Make={[InvalidOperationException]::new('outer',[AggregateException]::new([TimeoutException]::new('slow')))}}
        @{Case='a 404 whose inner exception is a timeout';Expected=$false;Make={& $http 404 ([TimeoutException]::new('slow'))}}
        @{Case='a timeout whose inner exception is a 404';Expected=$true;Make={[TimeoutException]::new('slow',(& $http 404))}}
        @{Case='an unrelated failure';Expected=$false;Make={[InvalidOperationException]::new('broken')}}
        @{Case='a script error';Expected=$false;Make={[Management.Automation.RuntimeException]::new('ProfilerDownloadDigestMismatch')}}
        @{Case='no exception';Expected=$false;Make={$null}}
    ) {
        Test-RunToolTransientDownloadError -Exception (& $Make)|Should -Be $Expected
    }
}

Describe 'Invoke-RunToolDownload' {
    BeforeAll {
        # Fails with the given exceptions in turn, then returns the bytes; records each URL it is called with.
        $newProvider={param([object[]]$Failures,[byte[]]$Bytes)
            $state=[pscustomobject]@{Urls=[Collections.Generic.List[string]]::new();Sleeps=[Collections.Generic.List[int]]::new()}
            $download={param($url) $state.Urls.Add($url);$index=$state.Urls.Count-1;if($index -lt $Failures.Count){throw $Failures[$index]};,$Bytes}.GetNewClosure()
            $sleep={param($ms) $state.Sleeps.Add($ms)}.GetNewClosure()
            [pscustomobject]@{State=$state;Download=$download;Sleep=$sleep}
        }
        $unavailable={[Net.Http.HttpRequestException]::new('Response status code does not indicate success: 503 (Service Unavailable).',$null,[Net.HttpStatusCode]::ServiceUnavailable)}
    }
    It 'returns the bytes as one array after a single call when the first attempt succeeds' {
        $provider=& $newProvider @() ([byte[]]@(7,8,9))
        $result=@(Invoke-RunToolDownload -Url 'https://example.invalid/a' -Download $provider.Download -Sleep $provider.Sleep -WarningVariable warnings -WarningAction SilentlyContinue)
        $result.Count|Should -Be 1
        ,$result[0]|Should -BeOfType [byte[]]
        $result[0]|Should -Be @(7,8,9)
        @($provider.State.Urls)|Should -Be @('https://example.invalid/a')
        $provider.State.Sleeps.Count|Should -Be 0
        @($warnings).Count|Should -Be 0
    }
    It 'retries transient failures with a doubling delay and warns each time' {
        $provider=& $newProvider @((& $unavailable),[TimeoutException]::new('slow')) ([byte[]]@(1))
        $result=Invoke-RunToolDownload -Url 'https://example.invalid/b' -Download $provider.Download -Sleep $provider.Sleep -InitialDelayMilliseconds 100 -WarningVariable warnings -WarningAction SilentlyContinue
        $result|Should -Be @(1)
        @($provider.State.Urls)|Should -Be @('https://example.invalid/b','https://example.invalid/b','https://example.invalid/b')
        @($provider.State.Sleeps)|Should -Be @(100,200)
        @($warnings).Count|Should -Be 2
        "$($warnings[0])"|Should -BeExactly 'Download of https://example.invalid/b failed (attempt 1 of 5), retrying in 100 ms: Response status code does not indicate success: 503 (Service Unavailable).'
        "$($warnings[1])"|Should -BeExactly 'Download of https://example.invalid/b failed (attempt 2 of 5), retrying in 200 ms: slow'
    }
    It 'rethrows a failure that is not transient at once, unchanged' {
        $provider=& $newProvider @([Net.Http.HttpRequestException]::new('gone',$null,[Net.HttpStatusCode]::NotFound)) ([byte[]]@(1))
        $caught=$null
        try{Invoke-RunToolDownload -Url 'https://example.invalid/c' -Download $provider.Download -Sleep $provider.Sleep -WarningAction SilentlyContinue}catch{$caught=$_.Exception}
        $caught|Should -BeOfType [Net.Http.HttpRequestException]
        $caught.Message|Should -BeExactly 'gone'
        $provider.State.Urls.Count|Should -Be 1
        $provider.State.Sleeps.Count|Should -Be 0
    }
    It 'rethrows the last transient failure after <Attempts> attempts' -ForEach @(@{Attempts=1;Sleeps=@()};@{Attempts=3;Sleeps=@(10,20)}) {
        $provider=& $newProvider @((& $unavailable),(& $unavailable),(& $unavailable),(& $unavailable)) ([byte[]]@(1))
        {Invoke-RunToolDownload -Url 'https://example.invalid/d' -Download $provider.Download -Sleep $provider.Sleep -MaxAttempts $Attempts -InitialDelayMilliseconds 10 -WarningAction SilentlyContinue}|Should -Throw -ExceptionType ([Net.Http.HttpRequestException]) -ExpectedMessage '*503*'
        $provider.State.Urls.Count|Should -Be $Attempts
        @($provider.State.Sleeps)|Should -Be $Sleeps
    }
    It 'defaults to five attempts with delays of 2, 4, 8 and 16 seconds' {
        $provider=& $newProvider @(1..5|ForEach-Object{& $unavailable}) ([byte[]]@(1))
        {Invoke-RunToolDownload -Url 'https://example.invalid/e' -Download $provider.Download -Sleep $provider.Sleep -WarningAction SilentlyContinue}|Should -Throw -ExpectedMessage '*503*'
        $provider.State.Urls.Count|Should -Be 5
        @($provider.State.Sleeps)|Should -Be @(2000,4000,8000,16000)
    }
    It 'waits with Start-Sleep by default' {
        Mock Start-Sleep -ModuleName RunToolCache {}
        $provider=& $newProvider @((& $unavailable)) ([byte[]]@(5))
        Invoke-RunToolDownload -Url 'https://example.invalid/f' -Download $provider.Download -InitialDelayMilliseconds 60 -WarningAction SilentlyContinue|Should -Be @(5)
        Should -Invoke Start-Sleep -ModuleName RunToolCache -Times 1 -Exactly -ParameterFilter {$Milliseconds -eq 60}
    }
    It 'rejects <Case>' -ForEach @(
        @{Case='zero attempts';Arguments=@{MaxAttempts=0}};@{Case='eleven attempts';Arguments=@{MaxAttempts=11}}
        @{Case='a negative delay';Arguments=@{InitialDelayMilliseconds=-1}};@{Case='a delay over a minute';Arguments=@{InitialDelayMilliseconds=60001}}
        @{Case='an empty URL';Arguments=@{Url=''}}
    ) {
        $call=@{Url='https://example.invalid/g';Download={param($url),([byte[]]@(1))}}
        foreach($key in $Arguments.Keys){$call[$key]=$Arguments[$key]}
        {Invoke-RunToolDownload @call}|Should -Throw
    }
    It 'accepts the bounds <MaxAttempts> attempts and <Delay> ms' -ForEach @(@{MaxAttempts=1;Delay=0};@{MaxAttempts=10;Delay=60000}) {
        Invoke-RunToolDownload -Url 'https://example.invalid/h' -Download {param($url),([byte[]]@(3))} -MaxAttempts $MaxAttempts -InitialDelayMilliseconds $Delay|Should -Be @(3)
    }
}

Describe 'Initialize-RunToolCache download retries' {
    It 'caches a package whose first download hit a 503' {
        Mock Start-Sleep -ModuleName RunToolCache {}
        $one=& $newPackage 'Gamma' 'Gamma.psd1'
        $calls=[Collections.Generic.List[string]]::new()
        $provider={param($url) $calls.Add($url);if($calls.Count -eq 1){throw [Net.Http.HttpRequestException]::new('busy',$null,[Net.HttpStatusCode]::ServiceUnavailable)};,$one.Bytes}.GetNewClosure()
        $result=Initialize-RunToolCache -OutputDirectory ([IO.Path]::Combine($TestDrive,'retry')) -Packages @($one.Package) -DownloadBytes $provider -WarningAction SilentlyContinue
        [IO.File]::Exists($result.Paths['Gamma'])|Should -BeTrue
        $calls.Count|Should -Be 2
        Should -Invoke Start-Sleep -ModuleName RunToolCache -Times 1 -Exactly -ParameterFilter {$Milliseconds -eq 2000}
    }
}

Describe 'Initialize-RunToolCache generic paths' {
    It 'returns every package entrypoint in Paths and keeps the profiler fields' {
        $one=& $newPackage 'Alpha' 'Alpha.psd1';$two=& $newPackage 'Beta' 'tools/Beta.dll'
        $catalogue=@{'https://example.invalid/Alpha'=$one.Bytes;'https://example.invalid/Beta'=$two.Bytes}
        $result=Initialize-RunToolCache -OutputDirectory ([IO.Path]::Combine($TestDrive,'cache')) -Packages @($one.Package,$two.Package) -DownloadBytes {param($url),$catalogue[$url]}
        [IO.File]::Exists($result.Paths['Alpha'])|Should -BeTrue
        $result.Paths['Beta']|Should -BeLike '*Beta.dll'
        $result.ProfilerModulePath|Should -BeNullOrEmpty
        (Get-Content -LiteralPath $result.Receipt -Raw|ConvertFrom-Json).Paths.Alpha|Should -Be $result.Paths['Alpha']
    }
}

Describe 'Initialize-RunToolCache verification, extraction and receipt' {
    It 'refuses a pin written in lowercase, for a download and for a cached archive' {
        $one=& $newPackage 'Zeta' 'Zeta.psd1'
        $provider={param($url),$one.Bytes}.GetNewClosure()
        $directory=[IO.Path]::Combine($TestDrive,'lowercase')
        $lower=$one.Package.Clone();$lower.SHA256=$one.Package.SHA256.ToLowerInvariant()
        $lower.SHA256|Should -Not -BeExactly $one.Package.SHA256
        {Initialize-RunToolCache -OutputDirectory $directory -Packages @($lower) -DownloadBytes $provider}|Should -Throw -ExpectedMessage 'ProfilerDownloadDigestMismatch'
        $null=Initialize-RunToolCache -OutputDirectory $directory -Packages @($one.Package) -DownloadBytes $provider
        {Initialize-RunToolCache -OutputDirectory $directory -Packages @($lower) -Offline}|Should -Throw -ExpectedMessage 'ProfilerCacheDigestMismatch'
    }
    It 'refuses a cached archive whose content differs from the pin' {
        $one=& $newPackage 'Eta' 'Eta.psd1'
        $directory=[IO.Path]::Combine($TestDrive,'tampered')
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($directory,'Eta'))
        [IO.File]::WriteAllBytes([IO.Path]::Combine($directory,'Eta','Eta.1.0.0.nupkg'),[byte[]]@(1,2,3))
        {Initialize-RunToolCache -OutputDirectory $directory -Packages @($one.Package) -Offline}|Should -Throw -ExpectedMessage 'ProfilerCacheDigestMismatch'
    }
    It 'does not extract again a package whose marker names its archive' {
        $one=& $newPackage 'Theta' 'Theta.psd1'
        $directory=[IO.Path]::Combine($TestDrive,'extracted')
        $first=Initialize-RunToolCache -OutputDirectory $directory -Packages @($one.Package) -DownloadBytes ({param($url),$one.Bytes}.GetNewClosure())
        [IO.File]::WriteAllText($first.Paths['Theta'],'kept')
        $second=Initialize-RunToolCache -OutputDirectory $directory -Packages @($one.Package) -Offline
        [IO.File]::ReadAllText($second.Paths['Theta'])|Should -BeExactly 'kept'
    }
    It 'replaces the stale files of a package it extracts' {
        $stage=[IO.Path]::Combine($TestDrive,'stage-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($stage,'Iota.psd1')) '@{}'
        $null=New-QuietTestFile ([IO.Path]::Combine($stage,'notes.txt')) 'fresh'
        [IO.Compression.ZipFile]::CreateFromDirectory($stage,$stage+'.zip')
        $bytes=[IO.File]::ReadAllBytes($stage+'.zip')
        $package=@{Name='Iota';Version='1.0.0';Url='https://example.invalid/Iota';SHA256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes));Entrypoint='Iota.psd1'}
        $directory=[IO.Path]::Combine($TestDrive,'stale')
        $notes=New-QuietTestFile ([IO.Path]::Combine($directory,'Iota','notes.txt')) 'stale'
        $result=Initialize-RunToolCache -OutputDirectory $directory -Packages @($package) -DownloadBytes ({param($url),$bytes}.GetNewClosure())
        [IO.File]::Exists($result.Paths['Iota'])|Should -BeTrue
        [IO.File]::ReadAllText($notes)|Should -BeLike 'fresh*'
    }
    It 'extracts the pinned archive in place of the files of another version, and keeps both archives' {
        $pack={param([string]$Version,[hashtable]$Files)
            $stage=[IO.Path]::Combine($TestDrive,'stage-'+[guid]::NewGuid().ToString('N'))
            foreach($name in $Files.Keys){$null=New-QuietTestFile ([IO.Path]::Combine($stage,$name)) $Files[$name]}
            [IO.Compression.ZipFile]::CreateFromDirectory($stage,$stage+'.zip');$bytes=[IO.File]::ReadAllBytes($stage+'.zip')
            [pscustomobject]@{Bytes=$bytes;Package=@{Name='Kappa';Version=$Version;Url="https://example.invalid/Kappa/$Version";SHA256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes));Entrypoint='Kappa.psd1'}}
        }
        $old=& $pack '1.0.0' @{'Kappa.psd1'="@{ModuleVersion='1.0.0'}";'only-old.txt'='old';'old/inner/deep.txt'='old'}
        $new=& $pack '2.0.0' @{'Kappa.psd1'="@{ModuleVersion='2.0.0'}";'only-new.txt'='new'}
        $directory=[IO.Path]::Combine($TestDrive,'bumped');$home1=[IO.Path]::Combine($directory,'Kappa')
        $null=Initialize-RunToolCache -OutputDirectory $directory -Packages @($old.Package) -DownloadBytes ({param($url),$old.Bytes}.GetNewClosure())
        [IO.File]::ReadAllText([IO.Path]::Combine($home1,'extracted.sha256'))|Should -BeExactly $old.Package.SHA256
        $result=Initialize-RunToolCache -OutputDirectory $directory -Packages @($new.Package) -DownloadBytes ({param($url),$new.Bytes}.GetNewClosure())
        [IO.File]::ReadAllText($result.Paths['Kappa'])|Should -BeLike "*'2.0.0'*" -Because 'the entry point of the previous version was still there'
        @([IO.Directory]::GetFileSystemEntries($home1)|ForEach-Object {[IO.Path]::GetFileName($_)}|Sort-Object)|Should -Be @('extracted.sha256','Kappa.1.0.0.nupkg','Kappa.2.0.0.nupkg','Kappa.psd1','only-new.txt')
        [IO.File]::ReadAllText([IO.Path]::Combine($home1,'extracted.sha256'))|Should -BeExactly $new.Package.SHA256
    }
    It 'extracts again over <Case>' -ForEach @(
        @{Case='files without a marker, as an earlier version of this cache left them';Content=$null}
        @{Case='a marker that names another archive';Content='0'*64}
        @{Case='a marker that names the archive in lowercase';Content='lowercase'}
    ) {
        $one=& $newPackage 'Lambda' 'Lambda.psd1'
        $directory=[IO.Path]::Combine($TestDrive,'marker-'+[guid]::NewGuid().ToString('N'))
        $first=Initialize-RunToolCache -OutputDirectory $directory -Packages @($one.Package) -DownloadBytes ({param($url),$one.Bytes}.GetNewClosure())
        $marker=[IO.Path]::Combine($directory,'Lambda','extracted.sha256')
        # The case names its text Content: a variable named Marker would be the path below, whatever its case.
        if($null -eq $Content){[IO.File]::Delete($marker)}else{[IO.File]::WriteAllText($marker,$(if($Content -ceq 'lowercase'){$one.Package.SHA256.ToLowerInvariant()}else{$Content}))}
        [IO.File]::WriteAllText($first.Paths['Lambda'],'changed')
        $null=Initialize-RunToolCache -OutputDirectory $directory -Packages @($one.Package) -Offline
        [IO.File]::ReadAllText($first.Paths['Lambda'])|Should -BeExactly '@{}'
        [IO.File]::ReadAllText($marker)|Should -BeExactly $one.Package.SHA256
    }
    It 'extracts again a package whose entry point is gone' {
        $one=& $newPackage 'Mu' 'Mu.psd1'
        $directory=[IO.Path]::Combine($TestDrive,'gone')
        $first=Initialize-RunToolCache -OutputDirectory $directory -Packages @($one.Package) -DownloadBytes ({param($url),$one.Bytes}.GetNewClosure())
        [IO.File]::Delete($first.Paths['Mu'])
        $null=Initialize-RunToolCache -OutputDirectory $directory -Packages @($one.Package) -Offline
        [IO.File]::Exists($first.Paths['Mu'])|Should -BeTrue
    }
    It 'names the profiler and the trace tool in its result and in a receipt that ends with a line feed' {
        $profiler=& $newPackage 'Profiler' 'Profiler.psd1';$trace=& $newPackage 'dotnet-trace' 'tools/dotnet-trace.dll'
        $catalogue=@{'https://example.invalid/Profiler'=$profiler.Bytes;'https://example.invalid/dotnet-trace'=$trace.Bytes}
        $result=Initialize-RunToolCache -OutputDirectory ([IO.Path]::Combine($TestDrive,'diagnostics')) -Packages @($profiler.Package,$trace.Package) -DownloadBytes {param($url),$catalogue[$url]}
        $result.ProfilerModulePath|Should -BeLike '*Profiler.psd1'
        $result.ProfilerModulePath|Should -BeExactly $result.Paths['Profiler']
        $result.ClrProfilerPath|Should -BeLike '*dotnet-trace.dll'
        $result.ClrProfilerPath|Should -BeExactly $result.Paths['dotnet-trace']
        $text=[IO.File]::ReadAllText($result.Receipt)
        $text.EndsWith("}`n")|Should -BeTrue
        $receipt=$text|ConvertFrom-Json
        $receipt.GlobalInstallation|Should -BeExactly $false
        $receipt.ProfilerModulePath|Should -BeExactly $result.ProfilerModulePath
        $receipt.ClrProfilerPath|Should -BeExactly $result.ClrProfilerPath
        @($receipt.Packages.Name)|Should -Be @('Profiler','dotnet-trace')
        $receipt.Packages[1].Entrypoint|Should -BeExactly 'tools/dotnet-trace.dll'
    }
}

Describe 'run tool cache lock' {
    It 'waits 250 ms between two attempts and takes the lock once it is released' {
        $directory=[IO.Path]::Combine($TestDrive,'contended-cache');[void][IO.Directory]::CreateDirectory($directory)
        $lockPath=[IO.Path]::Combine($directory,'tool-cache.lock')
        $module=$script:library
        $script:waits=[Collections.Generic.List[int]]::new()
        $script:hold=[IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        # The holder releases the lock during the second pause.
        Mock Wait-QuietRunToolCacheLock -ModuleName RunToolCache {$script:waits.Add($Milliseconds);if($script:waits.Count -eq 2){$script:hold.Dispose()}}
        try{$stream=& $module { param($path) Enter-QuietRunToolCacheLock -Path $path -TimeoutSeconds 60 } $lockPath}finally{$script:hold.Dispose()}
        $stream|Should -Not -BeNullOrEmpty
        & $module { param($path,$value) Exit-QuietRunToolCacheLock -Path $path -Stream $value } $lockPath $stream
        @($script:waits)|Should -Be @(250,250)
    }
    It 'waits up to ten minutes when the caller gives no timeout' {
        # No clock is injected and a real wait would last ten minutes: the declared default is evaluated instead.
        $timeout=& $script:library {(Get-Command Enter-QuietRunToolCacheLock).ScriptBlock.Ast.Body.ParamBlock.Parameters|Where-Object {$_.Name.VariablePath.UserPath -ceq 'TimeoutSeconds'}}
        $timeout.DefaultValue.SafeGetValue()|Should -Be 600
    }
    It 'pauses for the duration it is given' {
        $clock=[Diagnostics.Stopwatch]::StartNew()
        & $script:library {Wait-QuietRunToolCacheLock -Milliseconds 60}
        $clock.ElapsedMilliseconds|Should -BeGreaterOrEqual 45
    }
    It 'times out while another holder owns the cache lock and succeeds after release' {
        $directory=[IO.Path]::Combine($TestDrive,'locked-cache');[void][IO.Directory]::CreateDirectory($directory)
        $lockPath=[IO.Path]::Combine($directory,'tool-cache.lock')
        $module=$script:library
        $hold=[IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        try{
            {& $module { param($path) Enter-QuietRunToolCacheLock -Path $path -TimeoutSeconds 1 } $lockPath}|Should -Throw -ExpectedMessage 'RunToolCacheLockTimeout:*'
        }finally{$hold.Dispose()}
        $stream=& $module { param($path) Enter-QuietRunToolCacheLock -Path $path -TimeoutSeconds 5 } $lockPath
        $stream|Should -Not -BeNullOrEmpty
        & $module { param($path,$value) Exit-QuietRunToolCacheLock -Path $path -Stream $value } $lockPath $stream
        $again=& $module { param($path) Enter-QuietRunToolCacheLock -Path $path -TimeoutSeconds 5 } $lockPath
        $again|Should -Not -BeNullOrEmpty
        & $module { param($path,$value) Exit-QuietRunToolCacheLock -Path $path -Stream $value } $lockPath $again
    }
}

Describe 'Initialize-QuietTestTools' {
    It 'defaults to the ignored workspace cache directory' {
        Get-QuietTestToolDirectory -WorkspaceRoot $TestDrive|Should -Be ([IO.Path]::Combine([IO.Path]::GetFullPath($TestDrive),'.cache','test-tools'))
    }
    It 'prepares <Case>' -ForEach @(
        @{Case='every tool by default';Arguments=@{};Names=@('Pester','PSScriptAnalyzer','PSMutant')}
        @{Case='the three tools named one by one';Arguments=@{Tool=@('pester','scriptanalyzer','psmutant')};Names=@('Pester','PSScriptAnalyzer','PSMutant')}
        @{Case='the analyzer alone';Arguments=@{Tool=@('scriptanalyzer')};Names=@('PSScriptAnalyzer')}
        @{Case='the mutation engine alone';Arguments=@{Tool=@('psmutant')};Names=@('PSMutant')}
    ) {
        Mock Initialize-RunToolCache -ModuleName RunToolCache {$script:prepared=@($Packages|ForEach-Object {$_.Name});[pscustomobject]@{Paths=@{Pester='pester.psd1';PSScriptAnalyzer='analyzer.psd1';PSMutant='mutant.psd1'};Receipt='receipt.json';Directory='cache'}}
        $tools=Initialize-QuietTestTools -WorkspaceRoot $TestDrive @Arguments
        $script:prepared|Should -Be $Names
        @($tools.PesterModulePath,$tools.ScriptAnalyzerModulePath,$tools.PSMutantModulePath,$tools.Receipt,$tools.Directory)|Should -BeExactly @('pester.psd1','analyzer.psd1','mutant.psd1','receipt.json','cache')
    }
    It 'rejects four tools under its own name, before preparing any cache' {
        Mock Initialize-RunToolCache -ModuleName RunToolCache {}
        {Initialize-QuietTestTools -WorkspaceRoot $TestDrive -Tool 'pester','scriptanalyzer','psmutant','pester'}|Should -Throw -ErrorId 'ParameterArgumentValidationError,Initialize-QuietTestTools'
        Should -Invoke Initialize-RunToolCache -ModuleName RunToolCache -Times 0 -Exactly
    }
    It 'fails offline on a cache miss without calling the provider' {
        {Initialize-QuietTestTools -WorkspaceRoot $TestDrive -Offline -DownloadBytes {throw 'ProviderMustNotRun'}}|Should -Throw -ExpectedMessage 'ProfilerOfflineCacheMiss'
    }
    It 'rejects a download whose digest differs from the pin' {
        {Initialize-QuietTestTools -WorkspaceRoot $TestDrive -Tool pester -DownloadBytes {param($url),([byte[]]@(1,2,3))}}|Should -Throw -ExpectedMessage 'ProfilerDownloadDigestMismatch'
    }
    It 'returns verified module manifests from the pinned archives' {
        $cache=Get-QuietTestToolDirectory -WorkspaceRoot (Get-QuietTestWorkspaceRoot)
        $archive=[IO.Path]::Combine($cache,'Pester','Pester.6.3.0.nupkg')
        if(![IO.File]::Exists($archive)){Set-ItResult -Skipped -Because 'the pinned Pester archive is not cached';return}
        $target=[IO.Path]::Combine($TestDrive,'pinned');[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($target,'Pester'))
        [IO.File]::Copy($archive,[IO.Path]::Combine($target,'Pester','Pester.6.3.0.nupkg'))
        $tools=Initialize-QuietTestTools -WorkspaceRoot $TestDrive -OutputDirectory $target -Tool pester -Offline
        $tools.PesterModulePath|Should -BeLike '*Pester.psd1'
        $tools.ScriptAnalyzerModulePath|Should -BeNullOrEmpty
        $tools.PSMutantModulePath|Should -BeNullOrEmpty
        (Import-PowerShellDataFile -LiteralPath $tools.PesterModulePath).ModuleVersion|Should -BeExactly '6.3.0'
    }
}

Describe 'Initialize-RunToolCache defaults and layout' {
    It 'downloads through its own HTTP client without a byte provider' {
        $one = & $newPackage 'Delta' 'Delta.psd1'
        $responder = Start-QuietTestHttpResponder -Body $one.Bytes
        try {
            $one.Package.Url = $responder.Uri + 'Delta'
            $result = Initialize-RunToolCache -OutputDirectory ([IO.Path]::Combine($TestDrive, 'http')) -Packages @($one.Package)
        }
        finally { Stop-QuietTestHttpResponder $responder }
        [IO.File]::Exists($result.Paths['Delta']) | Should -BeTrue
    }

    It 'refuses an archive without the declared entry point' {
        $one = & $newPackage 'Epsilon' 'Other.psd1'
        $one.Package.Entrypoint = 'Epsilon.psd1'
        $provider = { param($url) , $one.Bytes }.GetNewClosure()
        { Initialize-RunToolCache -OutputDirectory ([IO.Path]::Combine($TestDrive, 'layout')) -Packages @($one.Package) -DownloadBytes $provider } | Should -Throw -ExpectedMessage 'ProfilerPackageLayoutMismatch'
    }

    It 'lets a nested acquisition of a lock this process holds pass without a second stream' {
        $directory = [IO.Path]::Combine($TestDrive, 'nested-lock'); [void][IO.Directory]::CreateDirectory($directory)
        $lockPath = [IO.Path]::Combine($directory, 'tool-cache.lock')
        $module = $script:library
        $stream = & $module { param($path) Enter-QuietRunToolCacheLock -Path $path -TimeoutSeconds 5 } $lockPath
        try {
            & $module { param($path) Enter-QuietRunToolCacheLock -Path $path -TimeoutSeconds 1 } $lockPath | Should -BeNullOrEmpty
            # Leaving the nested acquisition releases nothing: the lock stays held by the outer one.
            & $module { param($path) Exit-QuietRunToolCacheLock -Path $path -Stream $null } $lockPath
            & $module { param($path) Enter-QuietRunToolCacheLock -Path $path -TimeoutSeconds 1 } $lockPath | Should -BeNullOrEmpty
        }
        finally { & $module { param($path, $value) Exit-QuietRunToolCacheLock -Path $path -Stream $value } $lockPath $stream }
    }
}
