#requires -Version 7.7
Set-StrictMode -Version Latest
function Resolve-QuietGitParserTarget {
    <#
    .SYNOPSIS
    Chooses the client assembly from the actual host CLR, including preview and future hosts.
    .PARAMETER RuntimeMajor
    Actual CLR major; injectable for independent compatibility assertions.
    #>
    param([int]$RuntimeMajor=[Environment]::Version.Major)
    if($RuntimeMajor -ge 11){return 'net11.0'}
    throw 'GitParserRequiresNet11OrLater'
}
function Resolve-QuietGitParserDirectory {
    <#
    .SYNOPSIS
    Selects the precompiled parser slot of the host RID when the portable build names it, else the portable IL build.
    .PARAMETER ModuleRoot
    Module directory containing lib/parser/<framework> and its optional <rid> slots.
    .PARAMETER Framework
    Target framework chosen from the host CLR.
    .PARAMETER RuntimeIdentifier
    Actual host RID; injectable for platform-selection assertions.
    #>
    param([string]$ModuleRoot=$script:GitRoot,[string]$Framework=(Resolve-QuietGitParserTarget),[string]$RuntimeIdentifier=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier)
    $portable='lib/parser/'+$Framework
    $manifest=Get-Content -LiteralPath ([IO.Path]::Combine($ModuleRoot,$portable,'build-manifest.json')) -Raw -Encoding utf8|ConvertFrom-Json
    $slots=$manifest.PSObject.Properties['ReadyToRunTargets']
    # A slot the portable build does not name is stale: the portable IL build stays the fallback.
    if(!$slots -or $RuntimeIdentifier -cnotin @($slots.Value)){return $portable}
    if($RuntimeIdentifier -cnotmatch '\A(win|linux|linux-musl)-(x64|arm64)\z'){throw 'GitParserRuntimeIdentifierInvalid'}
    $directory=$portable+'/'+$RuntimeIdentifier
    $slot=Get-Content -LiteralPath ([IO.Path]::Combine($ModuleRoot,$directory,'build-manifest.json')) -Raw -Encoding utf8|ConvertFrom-Json
    if(!($slot.PSObject.Properties['ReadyToRun']?.Value -eq $true) -or $slot.PSObject.Properties['RuntimeIdentifier']?.Value -cne $RuntimeIdentifier){throw 'GitParserReadyToRunTargetMismatch'}
    return $directory
}
function Import-QuietGitParser {
    <#
    .SYNOPSIS
    Loads only the verified caller-local Git library, without starting an engine or native command.
    #>
    if($script:GitParserAssembly){return}
    $framework=Resolve-QuietGitParserTarget
    $directory=[IO.Path]::Combine($script:GitRoot,(Resolve-QuietGitParserDirectory -Framework $framework))
    $manifest=Get-Content -LiteralPath ([IO.Path]::Combine($directory,'build-manifest.json')) -Raw -Encoding utf8|ConvertFrom-Json
    if(@($manifest.Binaries|Where-Object Path -CEQ 'Quietly.Git.Parser.dll').Count -ne 1){throw 'GitParserBuildIdentityInvalid'}
    foreach($file in $manifest.Binaries){
        if([IO.Path]::GetFileName($file.Path) -cne $file.Path){throw 'GitParserBuildIdentityUnsafePath'}
        if((Get-FileHash -LiteralPath ([IO.Path]::Combine($directory,$file.Path)) -Algorithm SHA256).Hash -cne $file.SHA256){throw 'GitParserBinaryIntegrityFailed'}
    }
    $path=[IO.Path]::Combine($directory,'Quietly.Git.Parser.dll');$hash=(Get-FileHash -LiteralPath $path).Hash
    $loaded=[AppDomain]::CurrentDomain.GetData('Quietly.Git.ParserIdentity')
    if($loaded -and $loaded -cne $hash){throw 'GitParserAlreadyLoaded: restart PowerShell after rebuilding.'}
    $script:GitParserAssembly=[Reflection.Assembly]::LoadFrom($path)
    $actual=$script:GitParserAssembly.GetCustomAttributes([System.Runtime.Versioning.TargetFrameworkAttribute],$false)[0].FrameworkName
    if($actual -cne ('.NETCoreApp,Version=v'+$framework.Substring(3))){throw 'GitParserTargetMismatch'}
    [AppDomain]::CurrentDomain.SetData('Quietly.Git.ParserIdentity',$hash)
}
