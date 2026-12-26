#requires -Version 7.7
Set-StrictMode -Version Latest

Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'BinaryHeaders.psm1')) -DisableNameChecking -ErrorAction Stop
function Get-QuietRuntimeTargets {
    <#
    .SYNOPSIS
    Reads the explicit release platform catalogue without running a binary.
    .PARAMETER WorkspaceRoot
    Quietly workspace.
    #>
    param([string]$WorkspaceRoot)
    $catalogue=Get-Content -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/runtime-targets.json')) -Encoding utf8 -Raw -ErrorAction Stop|ConvertFrom-Json
    return $catalogue.Targets
}
function Get-QuietReadyToRunTargets {
    <#
    .SYNOPSIS
    Lists the catalogue RIDs that the Crossgen2 of this host can precompile, from the documented cross-compilation table.
    .PARAMETER WorkspaceRoot
    Quietly workspace.
    .PARAMETER HostRuntimeIdentifier
    RID of the SDK host; injectable for platform-selection assertions.
    #>
    param([string]$WorkspaceRoot,[string]$HostRuntimeIdentifier=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier)
    $rids=@((Get-QuietRuntimeTargets $WorkspaceRoot).Rid)
    # https://learn.microsoft.com/dotnet/core/deploying/ready-to-run#cross-platformarchitecture-restrictions (.NET 6 and later):
    # a Windows x64 SDK targets Windows and Linux, a Linux x64 or Arm64 SDK targets Linux only. A host the table does not
    # list, such as Windows Arm64, precompiles only its own RID.
    if($HostRuntimeIdentifier -ceq 'win-x64'){return $rids}
    if($HostRuntimeIdentifier -cmatch '\Alinux(-musl)?-(x64|arm64)\z'){return @($rids|Where-Object {$_ -clike 'linux-*'})}
    return @($rids|Where-Object {$_ -ceq $HostRuntimeIdentifier})
}
function Test-QuietReadyToRunImage {
    <#
    .SYNOPSIS
    Checks the CLR native-header directory and ReadyToRun signature without loading the assembly.
    .PARAMETER Path
    Managed PE file to inspect.
    #>
    param([string]$Path)
    $stream=[IO.File]::OpenRead($Path);$pe=[Reflection.PortableExecutable.PEReader]::new($stream)
    try{
        # Bytes that are not a portable executable have no headers, which is not a ReadyToRun image; strict mode refuses a member of null.
        $header=$pe.PEHeaders?.CorHeader
        if(!$header -or $header.ManagedNativeHeaderDirectory.Size -lt 16){return $false}
        $reader=$pe.GetSectionData($header.ManagedNativeHeaderDirectory.RelativeVirtualAddress).GetReader()
        return $reader.ReadUInt32() -eq 0x00525452
    }finally{$pe.Dispose();$stream.Dispose()}
}
function Assert-QuietRuntimePublication {
    <#
    .SYNOPSIS
    Checks the managed assembly architecture, and the apphost one of an executable, against the release catalogue.
    .PARAMETER Directory
    One RID publication directory.
    .PARAMETER Target
    Explicit catalogue entry.
    .PARAMETER Assembly
    Managed assembly file of the publication: the engine by default.
    .PARAMETER Library
    The publication is a class library, such as a precompiled parser, and has no apphost.
    #>
    param([string]$Directory,$Target,[ValidatePattern('\A[A-Za-z0-9_.-]+\.dll\z')][string]$Assembly='Quietly.Engine.dll',[switch]$Library)
    $managed=[IO.Path]::Combine($Directory,$Assembly)
    $machine=Get-QuietPeMachine $managed
    # ReadyToRun encodes Linux in the PE machine using the runtime's native OS override.
    $expected=if($Target.NativeFormat -eq 'ELF' -and (Test-QuietReadyToRunImage $managed)){$Target.ManagedMachine -bxor 0x7B79}else{$Target.ManagedMachine}
    if($machine -ne $expected){throw ('ManagedArchitectureMismatch: '+$Target.Rid)}
    if($Library){return}
    $apphost=[IO.Path]::Combine($Directory,$Target.Apphost)
    $machine=if($Target.NativeFormat -eq 'PE'){Get-QuietPeMachine $apphost}else{(Get-QuietElfHeader $apphost).Machine}
    if($machine -ne $Target.NativeMachine){throw ('ApphostArchitectureMismatch: '+$Target.Rid)}
}
function Assert-QuietPtyPublications {
    <#
    .SYNOPSIS
    Checks that each shipped Linux bridge is static, has the expected machine and matches its source receipt.
    .PARAMETER WorkspaceRoot
    Quietly workspace.
    #>
    param([string]$WorkspaceRoot)
    $module=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath 'Quietly')
    $source=(Get-FileHash ([IO.Path]::Combine($module,'native/quietly-pty.c')) -Algorithm SHA256).Hash
    foreach($target in Get-QuietRuntimeTargets $WorkspaceRoot|Where-Object Pty){
        $directory=[IO.Path]::Combine($module,('resources/transport/'+$target.Rid));$path=[IO.Path]::Combine($directory,'quietly-pty')
        $header=Get-QuietElfHeader $path
        $receipt=Get-Content ([IO.Path]::Combine($directory,'build.json')) -Encoding utf8 -Raw|ConvertFrom-Json
        if($header.Machine -ne $target.NativeMachine -or $header.HasInterpreter -or $receipt.SourceSHA256 -cne $source -or $receipt.ExecutableSHA256 -cne (Get-FileHash $path -Algorithm SHA256).Hash){throw ('PtyPublicationInvalid: '+$target.Rid)}
    }
}

# Get-QuietElfHeader comes from BinaryHeaders and stays exported here for existing consumers.
Export-ModuleMember -Function 'Get-QuietRuntimeTargets','Get-QuietReadyToRunTargets','Get-QuietElfHeader','Test-QuietReadyToRunImage','Assert-QuietRuntimePublication','Assert-QuietPtyPublications'
