#requires -Version 7.7
Set-StrictMode -Version Latest

Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'BinaryHeaders.psm1')) -DisableNameChecking -ErrorAction Stop
function Get-QuietRuntimeTargets {
    <#
    .SYNOPSIS
    Reads the explicit release platform catalogue without running a binary.
    .PARAMETER WorkspaceRoot
    QuietCli2 workspace.
    #>
    param([string]$WorkspaceRoot)
    $catalogue=Get-Content -LiteralPath ([IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/runtime-targets.json')) -Encoding utf8 -Raw -ErrorAction Stop|ConvertFrom-Json
    return $catalogue.Targets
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
    Checks both managed assembly and apphost architectures against the release catalogue.
    .PARAMETER Directory
    One RID publication directory.
    .PARAMETER Target
    Explicit catalogue entry.
    #>
    param([string]$Directory,$Target)
    $assembly=[IO.Path]::Combine($Directory,'QuietCli.Engine.dll')
    $machine=Get-QuietPeMachine $assembly
    # ReadyToRun encodes Linux in the PE machine using the runtime's native OS override.
    $expected=if($Target.NativeFormat -eq 'ELF' -and (Test-QuietReadyToRunImage $assembly)){$Target.ManagedMachine -bxor 0x7B79}else{$Target.ManagedMachine}
    if($machine -ne $expected){throw ('ManagedArchitectureMismatch: '+$Target.Rid)}
    $apphost=[IO.Path]::Combine($Directory,$Target.Apphost)
    $machine=if($Target.NativeFormat -eq 'PE'){Get-QuietPeMachine $apphost}else{(Get-QuietElfHeader $apphost).Machine}
    if($machine -ne $Target.NativeMachine){throw ('ApphostArchitectureMismatch: '+$Target.Rid)}
}
function Assert-QuietPtyPublications {
    <#
    .SYNOPSIS
    Checks that each shipped Linux bridge is static, has the expected machine and matches its source receipt.
    .PARAMETER WorkspaceRoot
    QuietCli2 workspace.
    #>
    param([string]$WorkspaceRoot)
    $module=(Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath 'Quietly')
    $source=(Get-FileHash ([IO.Path]::Combine($module,'native/quietcli-pty.c')) -Algorithm SHA256).Hash
    foreach($target in Get-QuietRuntimeTargets $WorkspaceRoot|Where-Object Pty){
        $directory=[IO.Path]::Combine($module,('resources/transport/'+$target.Rid));$path=[IO.Path]::Combine($directory,'quietcli-pty')
        $header=Get-QuietElfHeader $path
        $receipt=Get-Content ([IO.Path]::Combine($directory,'build.json')) -Encoding utf8 -Raw|ConvertFrom-Json
        if($header.Machine -ne $target.NativeMachine -or $header.HasInterpreter -or $receipt.SourceSHA256 -cne $source -or $receipt.ExecutableSHA256 -cne (Get-FileHash $path -Algorithm SHA256).Hash){throw ('PtyPublicationInvalid: '+$target.Rid)}
    }
}

# Get-QuietElfHeader comes from BinaryHeaders and stays exported here for existing consumers.
Export-ModuleMember -Function 'Get-QuietRuntimeTargets','Get-QuietElfHeader','Test-QuietReadyToRunImage','Assert-QuietRuntimePublication','Assert-QuietPtyPublications'
