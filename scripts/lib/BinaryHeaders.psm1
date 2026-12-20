#requires -Version 7.7
function Get-QuietPeMachine {
    <#
    .SYNOPSIS
    Reads the actual PE machine field without loading or executing a managed assembly or native apphost.
    .PARAMETER Path
    Compiled Windows executable or assembly.
    #>
    param([string]$Path)
    $stream=[IO.File]::OpenRead($Path);$reader=[IO.BinaryReader]::new($stream)
    try{
        if($stream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5a4d){throw 'InvalidPeHeader'}
        $stream.Position=0x3c;$offset=$reader.ReadUInt32()
        if($offset -gt $stream.Length-6){throw 'InvalidPeOffset'}
        $stream.Position=$offset
        if($reader.ReadUInt32() -ne 0x4550){throw 'InvalidPeSignature'}
        return $reader.ReadUInt16()
    }finally{$reader.Dispose();$stream.Dispose()}
}
function Get-QuietElfHeader {
    <#
    .SYNOPSIS
    Reads a bounded ELF64 little-endian header and determines whether it requests an interpreter.
    .PARAMETER Path
    Native Linux executable; never loaded into PowerShell.
    #>
    param([string]$Path)
    $stream=[IO.File]::OpenRead($Path);$reader=[IO.BinaryReader]::new($stream)
    try{
        $header=$reader.ReadBytes(64)
        if($header.Length -ne 64 -or $header[0] -ne 127 -or $header[1] -ne 69 -or $header[2] -ne 76 -or $header[3] -ne 70 -or $header[4] -ne 2 -or $header[5] -ne 1){throw 'InvalidElf64Header'}
        $offset=[BitConverter]::ToUInt64($header,32);$size=[BitConverter]::ToUInt16($header,54);$count=[BitConverter]::ToUInt16($header,56)
        if($size -lt 56 -or $count -gt 1024 -or $offset -gt $stream.Length -or $offset+[long]$count*$size -gt $stream.Length){throw 'InvalidElfProgramHeaders'}
        $interpreter=$false
        for($index=0;$index -lt $count;$index++){$stream.Position=$offset+[long]$index*$size;if($reader.ReadUInt32() -eq 3){$interpreter=$true}}
        return [pscustomobject]@{Machine=[BitConverter]::ToUInt16($header,18);HasInterpreter=$interpreter}
    }finally{$reader.Dispose();$stream.Dispose()}
}
Set-StrictMode -Version Latest
Export-ModuleMember -Function 'Get-QuietPeMachine','Get-QuietElfHeader'
