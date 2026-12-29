#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: Returns checksum-pinned diagnostic and script test packages and prepares them in an isolated verified cache.
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunEncoding.psm1')) -DisableNameChecking -ErrorAction Stop

function Wait-QuietRunToolCacheLock {
    <#
    .SYNOPSIS
    Pauses between two attempts to take the cache lock (adapter replaced by test doubles).
    .PARAMETER Milliseconds
    Length of the pause.
    #>
    param([Parameter(Mandatory)][int]$Milliseconds)
    [void][Threading.Tasks.Task]::Delay($Milliseconds).GetAwaiter().GetResult()
}

function Enter-QuietRunToolCacheLock {
    <#
    .SYNOPSIS
    Acquires the exclusive per-cache lock that serializes download, extraction and receipt publication between processes sharing one tool cache.
    .PARAMETER Path
    Lock file inside the shared tool cache directory.
    .PARAMETER TimeoutSeconds
    Maximum seconds to wait for another process to release the lock.
    #>
    param([Parameter(Mandatory)][string]$Path,[int]$TimeoutSeconds=600)
    # Cache locks this process holds, by lock file path. Created by the first lock: strict mode refuses to read it unset,
    # and a module that runs code at import is no longer a declarative library.
    if($null -eq (Get-Variable -Name RunToolCacheLocks -Scope Script -ValueOnly -ErrorAction Ignore)){$script:RunToolCacheLocks=@{}}
    if($script:RunToolCacheLocks.ContainsKey($Path)){return $null}
    $deadline=[DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while($true){
        try{
            $stream=[IO.File]::Open($Path,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
            $script:RunToolCacheLocks[$Path]=$stream
            return $stream
        }catch [IO.IOException]{
            if([DateTime]::UtcNow -ge $deadline){throw ('RunToolCacheLockTimeout: '+$Path)}
            Wait-QuietRunToolCacheLock -Milliseconds 250
        }
    }
}

function Exit-QuietRunToolCacheLock {
    <#
    .SYNOPSIS
    Releases a lock acquired by Enter-QuietRunToolCacheLock.
    .PARAMETER Path
    Lock file previously passed to Enter-QuietRunToolCacheLock.
    .PARAMETER Stream
    Stream returned by Enter-QuietRunToolCacheLock; null when the lock was already held by this process.
    #>
    param([Parameter(Mandatory)][string]$Path,$Stream)
    if($null -eq $Stream){return}
    try{$Stream.Dispose()}finally{$script:RunToolCacheLocks.Remove($Path)}
}

function Get-RunProfilerPackages {
    <#
    .SYNOPSIS
    Returns the two checksum-pinned diagnostic packages and their required entrypoints.
    .PARAMETER Module
    Selects profiler and/or dottrace, once each in catalogue order. Defaults to both.
    #>
    param([ValidateNotNullOrEmpty()][ValidateCount(1,2)][ValidateSet('profiler','dottrace')][string[]]$Module=@('profiler','dottrace'))
    $catalogue=@(
        @{ Name = 'Profiler'; Version = '4.3.0'; Url = 'https://www.powershellgallery.com/api/v2/package/Profiler/4.3.0'; SHA256 = '4BB44C89117EABAAFDA17B3DFFA622CFDFC770ED05EB6084469203C66DB43E0F'; Entrypoint = 'Profiler.psd1' }
        @{ Name = 'dotnet-trace'; Version = '10.0.750501'; Url = 'https://api.nuget.org/v3-flatcontainer/dotnet-trace/10.0.750501/dotnet-trace.10.0.750501.nupkg'; SHA256 = 'EF17F25724A55F9685BFAF8506A778EA87C2B62783ECA2CA73263226128B0D4E'; Entrypoint = 'tools/net8.0/any/dotnet-trace.dll' }
    )
    $keys=@{ Profiler = 'profiler'; 'dotnet-trace' = 'dottrace' }
    foreach($package in $catalogue){
        if($Module -contains $keys[$package.Name]){$package}
    }
}

function Get-RunTestToolPackages {
    <#
    .SYNOPSIS
    Returns the checksum-pinned script test tools (Pester 6.3.0, PSScriptAnalyzer 1.25.0, PSMutant 0.10.1) and their entrypoints.
    .PARAMETER Tool
    Selects pester, scriptanalyzer and/or psmutant, once each in catalogue order. Defaults to all three.
    #>
    param([ValidateNotNullOrEmpty()][ValidateCount(1,3)][ValidateSet('pester','scriptanalyzer','psmutant')][string[]]$Tool=@('pester','scriptanalyzer','psmutant'))
    # The PSMutant SHA-256 is that of the archive whose SHA-512 equals the PackageHash of the gallery feed.
    $catalogue=@(
        @{ Name = 'Pester'; Version = '6.3.0'; Url = 'https://www.powershellgallery.com/api/v2/package/Pester/6.3.0'; SHA256 = 'CB60972ACE947C6F4CA37B4D32FEF91B49BFC317BC3A66FDDF74D4193FC2A3A2'; Entrypoint = 'Pester.psd1' }
        @{ Name = 'PSScriptAnalyzer'; Version = '1.25.0'; Url = 'https://www.powershellgallery.com/api/v2/package/PSScriptAnalyzer/1.25.0'; SHA256 = '14E634C828EB98EFB9F40B2918BA90F139ED5ECCDF663A2A747736D996995D60'; Entrypoint = 'PSScriptAnalyzer.psd1' }
        @{ Name = 'PSMutant'; Version = '0.10.1'; Url = 'https://www.powershellgallery.com/api/v2/package/PSMutant/0.10.1'; SHA256 = '9956886F266DB728F4AED8E1B9C51F219B4791B9F5065601D3FD950F7648EC61'; Entrypoint = 'PSMutant.psd1' }
    )
    $keys=@{ Pester = 'pester'; PSScriptAnalyzer = 'scriptanalyzer'; PSMutant = 'psmutant' }
    foreach($package in $catalogue){
        if($Tool -contains $keys[$package.Name]){$package}
    }
}

function Get-RunEngineQualificationPackages {
    <#
    .SYNOPSIS
    Returns the checksum-pinned engine qualification tools (coverlet.console 10.1.1, dotnet-stryker 5.2.0) and their entrypoints.
    .PARAMETER Tool
    Selects coverlet and/or stryker, once each in catalogue order. Defaults to both.
    #>
    param([ValidateNotNullOrEmpty()][ValidateCount(1,2)][ValidateSet('coverlet','stryker')][string[]]$Tool=@('coverlet','stryker'))
    # Each SHA-256 is that of the nuget.org archive whose SHA-512 equals the packageHash of its catalog entry.
    $catalogue=@(
        @{ Name = 'coverlet.console'; Version = '10.1.1'; Url = 'https://api.nuget.org/v3-flatcontainer/coverlet.console/10.1.1/coverlet.console.10.1.1.nupkg'; SHA256 = '8B24BA7E593AA85E155A016460AF950CAB5AF3E434B6B6F979516923AFAD7F54'; Entrypoint = 'tools/net10.0/any/coverlet.console.dll' }
        @{ Name = 'dotnet-stryker'; Version = '5.2.0'; Url = 'https://api.nuget.org/v3-flatcontainer/dotnet-stryker/5.2.0/dotnet-stryker.5.2.0.nupkg'; SHA256 = 'A5085504E781020F9F9096321C4D79AED586714BEF4DF7879526DF90F07846B2'; Entrypoint = 'tools/net10.0/any/Stryker.CLI.dll' }
    )
    $keys=@{ 'coverlet.console' = 'coverlet'; 'dotnet-stryker' = 'stryker' }
    foreach($package in $catalogue){
        if($Tool -contains $keys[$package.Name]){$package}
    }
}

function Get-QuietTestToolDirectory {
    <#
    .SYNOPSIS
    Returns the default isolated test tool cache, <workspace>/.cache/test-tools (ignored by Git).
    .PARAMETER WorkspaceRoot
    Repository root.
    #>
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$WorkspaceRoot)
    [IO.Path]::GetFullPath([IO.Path]::Combine($WorkspaceRoot,'.cache','test-tools'))
}

function Initialize-QuietTestTools {
    <#
    .SYNOPSIS
    Prepares the pinned script test tools in an isolated cache and returns their module manifest paths.
    .PARAMETER WorkspaceRoot
    Repository root; the default cache is <workspace>/.cache/test-tools.
    .PARAMETER OutputDirectory
    Optional explicit cache directory.
    .PARAMETER Tool
    pester, scriptanalyzer and/or psmutant; defaults to all three.
    .PARAMETER Offline
    Fails on a cache miss instead of downloading.
    .PARAMETER DownloadBytes
    Optional byte provider (tests); checksum verification is always applied.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$WorkspaceRoot,[string]$OutputDirectory,[ValidateNotNullOrEmpty()][ValidateSet('pester','scriptanalyzer','psmutant')][string[]]$Tool=@('pester','scriptanalyzer','psmutant'),[switch]$Offline,[scriptblock]$DownloadBytes)
    # Get-RunTestToolPackages bounds the number of tools; its refusal is raised under this command's name.
    if([string]::IsNullOrWhiteSpace($OutputDirectory)){$OutputDirectory=Get-QuietTestToolDirectory -WorkspaceRoot $WorkspaceRoot}
    $cache=Initialize-RunToolCache -OutputDirectory $OutputDirectory -Packages @(Get-RunTestToolPackages -Tool $Tool) -Offline:$Offline -DownloadBytes $DownloadBytes
    [pscustomobject][ordered]@{ PesterModulePath = $cache.Paths['Pester']; ScriptAnalyzerModulePath = $cache.Paths['PSScriptAnalyzer']; PSMutantModulePath = $cache.Paths['PSMutant']; Receipt = $cache.Receipt; Directory = $cache.Directory }
}

function Test-RunToolTransientDownloadError {
    <#
    .SYNOPSIS
    Tells whether a download failure is worth retrying: HTTP 408, 429 or 5xx, a connection failure without a status, or a timeout.
    .PARAMETER Exception
    The caught exception; its inner exceptions are searched too, since a .NET call from PowerShell wraps the real one.
    #>
    param([Parameter(Mandatory)][AllowNull()][Exception]$Exception)
    for ($current = $Exception; $null -ne $current; $current = $current.InnerException) {
        if ($current -is [Net.Http.HttpRequestException]) {
            if ($null -eq $current.StatusCode) { return $true }
            $code = [int]$current.StatusCode
            return ($code -eq 408 -or $code -eq 429 -or ($code -ge 500 -and $code -le 599))
        }
        if ($current -is [TimeoutException] -or $current -is [Threading.Tasks.TaskCanceledException]) { return $true }
    }
    return $false
}

function Invoke-RunToolDownload {
    <#
    .SYNOPSIS
    Downloads one package and retries a transient failure after a doubling delay; any other failure, or the last attempt, is rethrown unchanged.
    .PARAMETER Url
    Package URL passed to the provider.
    .PARAMETER Download
    Byte provider called with the URL.
    .PARAMETER MaxAttempts
    Attempts in all, including the first. Defaults to 5, so the delays are 2, 4, 8 and 16 s.
    .PARAMETER InitialDelayMilliseconds
    Delay before the second attempt.
    .PARAMETER Sleep
    Waits the given number of milliseconds (tests replace it).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Url, [Parameter(Mandatory)][scriptblock]$Download, [ValidateRange(1,10)][int]$MaxAttempts = 5, [ValidateRange(0,60000)][int]$InitialDelayMilliseconds = 2000, [scriptblock]$Sleep = { param([int]$Milliseconds) Start-Sleep -Milliseconds $Milliseconds })
    $delay = $InitialDelayMilliseconds
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try { return ,[byte[]](& $Download $Url) }
        catch {
            if ($attempt -ge $MaxAttempts -or -not (Test-RunToolTransientDownloadError -Exception $_.Exception)) { throw }
            Write-Warning ('Download of {0} failed (attempt {1} of {2}), retrying in {3} ms: {4}' -f $Url, $attempt, $MaxAttempts, $delay, $_.Exception.Message)
            & $Sleep $delay
            $delay *= 2
        }
    }
}

function Initialize-RunToolCache {
    <#
    .SYNOPSIS
    Verifies cached or downloaded packages before extraction, then publishes a local tool receipt.
    .PARAMETER OutputDirectory
    Isolated tool cache; no global installation is performed.
    .PARAMETER Packages
    Explicit package specifications; production callers supply Get-RunProfilerPackages or Get-RunTestToolPackages.
    .PARAMETER Offline
    Rejects a cache miss before constructing an HTTP client.
    .PARAMETER DownloadBytes
    Optional byte provider for an explicit package URL; it is retried like a download, and checksum verification is always applied.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$OutputDirectory, [Parameter(Mandatory)][hashtable[]]$Packages, [switch]$Offline, [scriptblock]$DownloadBytes)
    $OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
    [void][IO.Directory]::CreateDirectory($OutputDirectory)
    $lockPath=[IO.Path]::Combine($OutputDirectory,'tool-cache.lock')
    $lockStream=Enter-QuietRunToolCacheLock -Path $lockPath
    $paths = @{}
    $client = $null
    try {
    try {
        foreach ($package in $Packages) {
            $directory = [IO.Path]::Combine($OutputDirectory,$package.Name)
            [void][IO.Directory]::CreateDirectory($directory)
            $archive = [IO.Path]::Combine($directory,($package.Name + '.' + $package.Version + '.nupkg'))
            if (-not [IO.File]::Exists($archive)) {
                if ($Offline) { throw 'ProfilerOfflineCacheMiss' }
                $fetch = $DownloadBytes
                if ($null -eq $fetch) {
                    $client ??= [Net.Http.HttpClient]::new()
                    $http = $client
                    $fetch = { param([string]$Url) ,$http.GetByteArrayAsync($Url).GetAwaiter().GetResult() }.GetNewClosure()
                }
                $bytes = [byte[]](Invoke-RunToolDownload -Url $package.Url -Download $fetch)
                if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne $package.SHA256) { throw 'ProfilerDownloadDigestMismatch' }
                [void][IO.File]::WriteAllBytesAsync($archive, $bytes).GetAwaiter().GetResult()
            }
            $cached = [IO.File]::ReadAllBytesAsync($archive).GetAwaiter().GetResult()
            if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($cached)) -cne $package.SHA256) { throw 'ProfilerCacheDigestMismatch' }
            $entrypoint = [IO.Path]::Combine($directory,$package.Entrypoint)
            # The marker names the archive whose files are extracted. After a change of the pin, the files of the
            # previous version are still there with their entry point: they are removed, never mixed with the new ones.
            $marker = [IO.Path]::Combine($directory,'extracted.sha256')
            $current = [IO.File]::Exists($marker) -and [IO.File]::ReadAllText($marker) -ceq $package.SHA256
            if (-not $current -or -not [IO.File]::Exists($entrypoint)) {
                foreach ($entry in [IO.Directory]::GetFileSystemEntries($directory)) {
                    if ($entry.EndsWith('.nupkg',[StringComparison]::Ordinal)) { continue }
                    if ([IO.Directory]::Exists($entry)) { [IO.Directory]::Delete($entry,$true) } else { [IO.File]::Delete($entry) }
                }
                [void][IO.Compression.ZipFile]::ExtractToDirectoryAsync($archive, $directory, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
                if (-not [IO.File]::Exists($entrypoint)) { throw 'ProfilerPackageLayoutMismatch' }
                [IO.File]::WriteAllText($marker,$package.SHA256)
            }
            $paths[$package.Name] = [IO.Path]::GetFullPath($entrypoint)
        }
        }
        # A cache hit creates no client: the null-conditional call would otherwise emit $null into the result.
        finally { $null=${client}?.Dispose() }
        $receipt = [IO.Path]::Combine($OutputDirectory,'tool-receipt.json')
        $result = [ordered]@{ ProfilerModulePath = $paths['Profiler']; ClrProfilerPath = $paths['dotnet-trace']; Paths = $paths; Receipt = $receipt; Directory = $OutputDirectory }
        Write-RunTextFile -Path $receipt -Text ((ConvertTo-Json -InputObject @{ Packages = $Packages; ProfilerModulePath = $result.ProfilerModulePath; ClrProfilerPath = $result.ClrProfilerPath; Paths = $paths; GlobalInstallation = $false } -Depth 8) + "`n")
        return [pscustomobject]$result
    }
    finally { Exit-QuietRunToolCacheLock -Path $lockPath -Stream $lockStream }
}
Export-ModuleMember -Function Get-RunProfilerPackages, Get-RunTestToolPackages, Get-RunEngineQualificationPackages, Get-QuietTestToolDirectory, Initialize-QuietTestTools, Test-RunToolTransientDownloadError, Invoke-RunToolDownload, Initialize-RunToolCache
