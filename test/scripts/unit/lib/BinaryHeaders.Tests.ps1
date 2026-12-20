#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name BinaryHeaders

    function New-TestPeImage {
        param(
            [Parameter(Mandatory)][string]$Path,
            [uint16]$Machine=0x8664,
            [uint32]$PeOffset=0x40,
            [string]$Signature='PE'
        )
        $bytes=[byte[]]::new(0x80)
        $bytes[0]=0x4d
        $bytes[1]=0x5a
        [Array]::Copy([BitConverter]::GetBytes($PeOffset),0,$bytes,0x3c,4)
        if($PeOffset -le ($bytes.Length-6)){
            $signatureBytes=if($Signature -ceq 'PE'){[byte[]]@(0x50,0x45,0x00,0x00)}else{[byte[]]@(0x58,0x58,0x00,0x00)}
            [Array]::Copy($signatureBytes,0,$bytes,[int]$PeOffset,4)
            [Array]::Copy([BitConverter]::GetBytes($Machine),0,$bytes,[int]$PeOffset+4,2)
        }
        [IO.File]::WriteAllBytes($Path,$bytes)
        return $Path
    }

    function New-TestElfImage {
        param([Parameter(Mandatory)][string]$Path,[uint16]$Machine=62,[uint32[]]$SegmentTypes=@(1),[byte[]]$Magic=@(0x7f,0x45,0x4c,0x46,2,1),[uint16]$EntrySize=56)
        $bytes=[byte[]]::new(64+56*$SegmentTypes.Count)
        [Array]::Copy($Magic,0,$bytes,0,$Magic.Length)
        [Array]::Copy([BitConverter]::GetBytes([uint16]$Machine),0,$bytes,18,2)
        [Array]::Copy([BitConverter]::GetBytes([uint64]64),0,$bytes,32,8)
        [Array]::Copy([BitConverter]::GetBytes($EntrySize),0,$bytes,54,2)
        [Array]::Copy([BitConverter]::GetBytes([uint16]$SegmentTypes.Count),0,$bytes,56,2)
        for($index=0;$index -lt $SegmentTypes.Count;$index++){
            [Array]::Copy([BitConverter]::GetBytes([uint32]$SegmentTypes[$index]),0,$bytes,64+56*$index,4)
        }
        [IO.File]::WriteAllBytes($Path,$bytes)
        $Path
    }
}

Describe 'Get-QuietPeMachine' {
    It 'reads the machine field for <Architecture> PE images' -ForEach @(
        @{Architecture='x86';Machine=[uint16]0x014c}
        @{Architecture='x64';Machine=[uint16]0x8664}
        @{Architecture='ARM64';Machine=[uint16]0xaa64}
    ) {
        $path=[IO.Path]::Combine($TestDrive,($Architecture+'.exe'))
        New-TestPeImage -Path $path -Machine $Machine | Out-Null

        Get-QuietPeMachine -Path $path | Should -Be $Machine
    }

    It 'rejects a file shorter than the DOS header' {
        $path=[IO.Path]::Combine($TestDrive,'truncated.exe')
        [IO.File]::WriteAllBytes($path,[byte[]]::new(32))

        { Get-QuietPeMachine -Path $path } | Should -Throw -ExpectedMessage 'InvalidPeHeader'
    }

    It 'rejects a 63-byte file that starts with the DOS MZ signature' {
        $path=[IO.Path]::Combine($TestDrive,'short-mz.exe')
        $bytes=[byte[]]::new(63)
        $bytes[0]=0x4d;$bytes[1]=0x5a
        [IO.File]::WriteAllBytes($path,$bytes)

        { Get-QuietPeMachine -Path $path } | Should -Throw -ExpectedMessage 'InvalidPeHeader'
    }

    It 'rejects a PE offset that leaves one byte less than the signature and machine field' {
        $path=[IO.Path]::Combine($TestDrive,'edge-bad-offset.exe')
        New-TestPeImage -Path $path -PeOffset 0x7b | Out-Null

        { Get-QuietPeMachine -Path $path } | Should -Throw -ExpectedMessage 'InvalidPeOffset'
    }

    It 'rejects a file without the DOS MZ signature' {
        $path=[IO.Path]::Combine($TestDrive,'not-mz.exe')
        $bytes=[byte[]]::new(0x80)
        [IO.File]::WriteAllBytes($path,$bytes)

        { Get-QuietPeMachine -Path $path } | Should -Throw -ExpectedMessage 'InvalidPeHeader'
    }

    It 'rejects a PE offset that points outside the file' {
        $path=[IO.Path]::Combine($TestDrive,'bad-offset.exe')
        New-TestPeImage -Path $path -PeOffset 0x7d | Out-Null

        { Get-QuietPeMachine -Path $path } | Should -Throw -ExpectedMessage 'InvalidPeOffset'
    }

    It 'rejects an invalid PE signature' {
        $path=[IO.Path]::Combine($TestDrive,'bad-signature.exe')
        New-TestPeImage -Path $path -Signature 'XX' | Out-Null

        { Get-QuietPeMachine -Path $path } | Should -Throw -ExpectedMessage 'InvalidPeSignature'
    }

    It 'accepts a 64-byte image whose PE header ends exactly at the end of the file' {
        $path=[IO.Path]::Combine($TestDrive,'smallest.exe')
        $bytes=[byte[]]::new(64)
        $bytes[0]=0x4d;$bytes[1]=0x5a
        [Array]::Copy([BitConverter]::GetBytes([uint32]0x10),0,$bytes,0x3c,4)
        [Array]::Copy([byte[]]@(0x50,0x45,0x00,0x00),0,$bytes,0x10,4)
        [Array]::Copy([BitConverter]::GetBytes([uint16]0xaa64),0,$bytes,0x14,2)
        [IO.File]::WriteAllBytes($path,$bytes)
        Get-QuietPeMachine -Path $path | Should -Be 0xaa64
    }

    It 'accepts a PE offset that leaves exactly the signature and machine field' {
        $path=[IO.Path]::Combine($TestDrive,'edge-offset.exe')
        New-TestPeImage -Path $path -PeOffset 0x7a -Machine 0x014c | Out-Null
        Get-QuietPeMachine -Path $path | Should -Be 0x014c
    }

    It 'releases the file once read' {
        $path=New-TestPeImage -Path ([IO.Path]::Combine($TestDrive,'released.exe'))
        $null=Get-QuietPeMachine -Path $path
        # An exclusive open fails while a reader still holds the file (FileShare is enforced with flock on Unix).
        [IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None).Dispose()
    }

    It 'rejects a missing file without masking the filesystem error' {
        $path=[IO.Path]::Combine($TestDrive,'missing.exe')

        { Get-QuietPeMachine -Path $path } | Should -Throw
    }
}

Describe 'Get-QuietElfHeader' {
    It 'reports the machine and whether a PT_INTERP segment is present' {
        $withInterpreter = New-TestElfImage ([IO.Path]::Combine($TestDrive,'interp.elf')) -Machine 183 -SegmentTypes @(1,3)
        $static = New-TestElfImage ([IO.Path]::Combine($TestDrive,'static.elf')) -Machine 62 -SegmentTypes @(1,4)

        $interpreted = Get-QuietElfHeader $withInterpreter
        $interpreted.Machine | Should -Be 183
        $interpreted.HasInterpreter | Should -BeTrue

        $plain = Get-QuietElfHeader $static
        $plain.Machine | Should -Be 62
        $plain.HasInterpreter | Should -BeFalse
    }

    It 'finds a PT_INTERP segment in the first program header' {
        $path = New-TestElfImage ([IO.Path]::Combine($TestDrive,'interp-first.elf')) -SegmentTypes @(3,1)
        (Get-QuietElfHeader $path).HasInterpreter | Should -BeTrue
    }

    It 'reads no segment type before the program header table' {
        $path = New-TestElfImage ([IO.Path]::Combine($TestDrive,'padding.elf')) -SegmentTypes @(1)
        $bytes = [IO.File]::ReadAllBytes($path)
        # Offset 8 is one entry size before the table: identification padding, not a segment type.
        $bytes[8] = 3
        [IO.File]::WriteAllBytes($path,$bytes)
        (Get-QuietElfHeader $path).HasInterpreter | Should -BeFalse
    }

    It 'rejects <Reason>' -ForEach @(
        @{Reason='a bad magic number'; Make={ New-TestElfImage ([IO.Path]::Combine($TestDrive,'magic.elf')) -Magic @(0,0,0,0,2,1) }; Error='InvalidElf64Header'}
        @{Reason='a 32-bit class'; Make={ New-TestElfImage ([IO.Path]::Combine($TestDrive,'class.elf')) -Magic @(0x7f,0x45,0x4c,0x46,1,1) }; Error='InvalidElf64Header'}
        @{Reason='a truncated header'; Make={ $p=[IO.Path]::Combine($TestDrive,'short.elf'); [IO.File]::WriteAllBytes($p,[byte[]]::new(20)); $p }; Error='InvalidElf64Header'}
        @{Reason='a program header entry smaller than 56 bytes'; Make={ New-TestElfImage ([IO.Path]::Combine($TestDrive,'entry.elf')) -EntrySize 40 }; Error='InvalidElfProgramHeaders'}
        @{Reason='a program header entry of 55 bytes'; Make={ New-TestElfImage ([IO.Path]::Combine($TestDrive,'entry55.elf')) -EntrySize 55 }; Error='InvalidElfProgramHeaders'}
    ) {
        $path = & $Make
        { Get-QuietElfHeader $path } | Should -Throw "*$Error*"
    }

    It 'rejects a header whose only defect is byte <Index>' -ForEach @(
        @{Index=0; Magic=@(0x7e,0x45,0x4c,0x46,2,1)}
        @{Index=1; Magic=@(0x7f,0x44,0x4c,0x46,2,1)}
        @{Index=2; Magic=@(0x7f,0x45,0x4d,0x46,2,1)}
        @{Index=3; Magic=@(0x7f,0x45,0x4c,0x47,2,1)}
        @{Index=4; Magic=@(0x7f,0x45,0x4c,0x46,3,1)}
        @{Index=5; Magic=@(0x7f,0x45,0x4c,0x46,2,2)}
    ) {
        $path = New-TestElfImage ([IO.Path]::Combine($TestDrive,"byte$Index.elf")) -Magic ([byte[]]$Magic)
        { Get-QuietElfHeader $path } | Should -Throw '*InvalidElf64Header*'
    }

    It 'accepts an empty program header table that starts exactly at the end of the file' {
        $path = New-TestElfImage ([IO.Path]::Combine($TestDrive,'empty-table.elf')) -SegmentTypes @()
        [IO.FileInfo]::new($path).Length | Should -Be 64
        $header = Get-QuietElfHeader $path
        $header.Machine | Should -Be 62
        $header.HasInterpreter | Should -BeFalse
    }

    It 'accepts exactly 1024 program headers and rejects 1025' {
        $limit = New-TestElfImage ([IO.Path]::Combine($TestDrive,'limit.elf')) -SegmentTypes ([uint32[]]@(1)*1023+@(3))
        (Get-QuietElfHeader $limit).HasInterpreter | Should -BeTrue

        $over = New-TestElfImage ([IO.Path]::Combine($TestDrive,'over.elf')) -SegmentTypes ([uint32[]]@(1)*1025)
        { Get-QuietElfHeader $over } | Should -Throw '*InvalidElfProgramHeaders*'
    }

    It 'releases the file once read' {
        $path = New-TestElfImage ([IO.Path]::Combine($TestDrive,'released.elf'))
        $null = Get-QuietElfHeader $path
        [IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None).Dispose()
    }

    It 'rejects a program header table that runs past the end of the file' {
        $path = New-TestElfImage ([IO.Path]::Combine($TestDrive,'truncated.elf')) -SegmentTypes @(1,1)
        [IO.File]::WriteAllBytes($path,[IO.File]::ReadAllBytes($path)[0..100])
        { Get-QuietElfHeader $path } | Should -Throw '*InvalidElfProgramHeaders*'
    }
}
