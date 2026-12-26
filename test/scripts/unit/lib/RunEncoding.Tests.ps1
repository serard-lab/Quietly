#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'RunEncoding'
    $script:file={[IO.Path]::Combine($TestDrive,'text-'+[guid]::NewGuid().ToString('N')+'.txt')}
}

Describe 'Run text files' {
    It 'normalizes line endings to LF' -ForEach @(
        @{Text='';Expected=''}
        @{Text="a`r`nb`rc`nd";Expected="a`nb`nc`nd"}
        @{Text="`r`r`n";Expected="`n`n"}
    ) {
        ConvertTo-RunLf $Text|Should -BeExactly $Expected
    }

    It 'writes UTF-8 without BOM and with LF endings, replacing the file' {
        $path=& $script:file
        [IO.File]::WriteAllText($path,'previous content that is longer')
        Write-RunTextFile -Path $path -Text "é`r`nz"
        [IO.File]::ReadAllBytes($path)|Should -Be ([byte[]](0xC3,0xA9,0x0A,0x7A))
        Read-RunTextFile $path|Should -BeExactly "é`nz"
    }

    It 'writes an empty file' {
        $path=& $script:file
        Write-RunTextFile -Path $path -Text ''
        [IO.File]::ReadAllBytes($path).Length|Should -Be 0
    }

    It 'appends LF-terminated lines' {
        $path=& $script:file
        Add-RunTextLine -Path $path -Line 'one'
        Add-RunTextLine -Path $path -Line ''
        Add-RunTextLine -Path $path -Line "two`r`nthree"
        Read-RunTextFile $path|Should -BeExactly "one`n`ntwo`nthree`n"
    }

    It 'rejects malformed UTF-8 instead of replacing it' {
        $path=& $script:file
        [IO.File]::WriteAllBytes($path,[byte[]](0x61,0xFF,0x62))
        {Read-RunTextFile $path}|Should -Throw
    }

    It 'refuses to write a lone surrogate' {
        $path=& $script:file
        {Write-RunTextFile -Path $path -Text ([string][char]0xD800)}|Should -Throw
    }
}

Describe 'Run console encoding' {
    It 'resolves utf-8 without BOM, case-insensitively' {
        $encoding=Resolve-RunConsoleEncoding 'UTF-8'
        $encoding.WebName|Should -BeExactly 'utf-8'
        $encoding.GetPreamble().Length|Should -Be 0
    }

    It 'resolves oem to the active OEM code page' {
        (Resolve-RunConsoleEncoding 'oem').CodePage|Should -Be ([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    }

    It 'rejects an unknown name' {
        {Resolve-RunConsoleEncoding 'latin1'}|Should -Throw -ExpectedMessage "RunConsoleEncodingUnknown: 'latin1' (expected utf-8 or oem)"
    }

    It 'applies the encoding to the console and to native pipes' {
        $console=[Console]::OutputEncoding;$pipe=$global:OutputEncoding
        try{
            # Start from another encoding: pwsh already defaults the pipe encoding to UTF-8 without BOM.
            [Console]::OutputEncoding=[Text.ASCIIEncoding]::new();$global:OutputEncoding=[Text.ASCIIEncoding]::new()
            $encoding=Set-RunConsoleEncoding 'utf-8'
            $encoding.WebName|Should -BeExactly 'utf-8'
            $global:OutputEncoding|Should -Be $encoding
            [Console]::OutputEncoding.WebName|Should -BeExactly 'utf-8'
        }finally{[Console]::OutputEncoding=$console;$global:OutputEncoding=$pipe}
    }

    It 'changes nothing for an unknown name' {
        $pipe=$global:OutputEncoding
        {Set-RunConsoleEncoding 'nope'}|Should -Throw -ExpectedMessage 'RunConsoleEncodingUnknown*'
        $global:OutputEncoding|Should -Be $pipe
    }
}
