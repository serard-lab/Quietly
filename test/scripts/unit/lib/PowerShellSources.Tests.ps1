#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'PowerShellSources'
}

Describe 'Test-QuietPowerShellSources' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $help="<#`n.SYNOPSIS`nDoes one thing.`n#>"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Run-Thing.ps1')) "function Invoke-Thing {`n$help`n}`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Thing.psm1')) "function Get-Thing {`n$help`n}`nfunction Set-Thing {`n$help`n}`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Mod','Mod.psm1')) "function Get-Mod {`n$help`n}`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Mod','notes.txt')) 'function not powershell {'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Mod','bin','Generated.ps1')) 'function {'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Mod','lib','Vendor.psm1')) 'function Get-Vendor {}'
        Mock Get-QuietWorkspaceProjects -ModuleName PowerShellSources {@([pscustomobject]@{Path='src/Mod'})}
    }

    It 'counts parsed files and documented functions, skipping every bin, obj and lib directory' {
        # scripts/lib is excluded too: the owning Tooling case checks libraries separately.
        $result=Test-QuietPowerShellSources -WorkspaceRoot $root
        $result.Check|Should -BeExactly 'PowerShellSources'
        $result.State|Should -BeExactly 'Success'
        $result.Files|Should -Be 2
        $result.Functions|Should -Be 2
        $result.PSObject.Properties['Errors']|Should -BeNullOrEmpty
    }

    It 'skips the sources of every <Name> directory' -ForEach @(
        @{Name='bin'},@{Name='obj'},@{Name='lib'},@{Name='artifacts'},@{Name='.git'},@{Name='.cache'},@{Name='.dotnet'}
    ) {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Mod','Deep',$Name,'Broken.ps1')) 'function {'
        (Test-QuietPowerShellSources -WorkspaceRoot $root).Files|Should -Be 2
    }

    It 'reports the first syntax error of a source that has several' {
        $text="`$first = `n1..`nif("
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Several.ps1')) $text
        $tokens=$null;$expected=$null
        $null=[Management.Automation.Language.Parser]::ParseInput($text,$path,[ref]$tokens,[ref]$expected)
        $expected.Count|Should -BeGreaterThan 1
        $expected[0].Message|Should -Not -BeExactly $expected[-1].Message
        {Test-QuietPowerShellSources -WorkspaceRoot $root}|Should -Throw -ExpectedMessage ('PowerShell syntax: Several.ps1: '+[WildcardPattern]::Escape($expected[0].Message))
    }

    It 'collects every syntax error and missing synopsis instead of stopping at the first, then throws them all' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Broken.ps1')) 'function Get-Broken {'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Mod','Undocumented.ps1')) "function Get-Bare { 1 }`nfunction Get-Empty {`n<#`n.SYNOPSIS`n`n#>`n}`n"
        $failure=try{$null=Test-QuietPowerShellSources -WorkspaceRoot $root;$null}catch{$_}
        # A returned failure would pass the shared registry, which discards results.
        $failure|Should -Not -BeNullOrEmpty
        $errors=@($failure.Exception.Message -split "`n")
        $errors|Should -Contain 'Unreadable function help: Undocumented.ps1 / Get-Bare'
        $errors|Should -Contain 'Unreadable function help: Undocumented.ps1 / Get-Empty'
        @($errors|Where-Object {$_ -like 'PowerShell syntax: Broken.ps1: *'})|Should -HaveCount 1
    }

    It 'counts a nested function, and requires its help under its scoped name, as for a filter' {
        $nested="function Get-Outer {`n$help`nparam()`nfunction script:Invoke-Inner {`n$help`nparam()`n}`n}`n"
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'src','Mod','Nested.ps1')) $nested
        (Test-QuietPowerShellSources -WorkspaceRoot $root).Functions|Should -Be 4
        $null=New-QuietTestFile $path ($nested.Replace("function script:Invoke-Inner {`n$help","function script:Invoke-Inner {"))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Mod','Filter.ps1')) 'filter Get-Undocumented { $_ }'
        $failure=try{$null=Test-QuietPowerShellSources -WorkspaceRoot $root;$null}catch{$_}
        $errors=@($failure.Exception.Message -split "`n")
        $errors|Should -Contain 'Unreadable function help: Nested.ps1 / script:Invoke-Inner'
        $errors|Should -Contain 'Unreadable function help: Filter.ps1 / Get-Undocumented'
        $errors|Should -HaveCount 2
    }

    It 'walks nested source directories' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Mod','Private','Get-Private.ps1')) "function Get-Private {`n$help`n}`n"
        $result=Test-QuietPowerShellSources -WorkspaceRoot $root
        $result.Files|Should -Be 3
        $result.Functions|Should -Be 3
    }

    It 'rejects a linked source directory' {
        $target=[IO.Path]::Combine($TestDrive,'link-target-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($target)
        $link=[IO.Path]::Combine($root,'src','Mod','Linked')
        if($IsWindows){$null=New-Item -ItemType Junction -Path $link -Target $target}else{$null=New-Item -ItemType SymbolicLink -Path $link -Target $target}
        $failure=try{$null=Test-QuietPowerShellSources -WorkspaceRoot $root;$null}catch{$_}
        $failure|Should -Not -BeNullOrEmpty
        @($failure.Exception.Message -split "`n")|Should -Contain ('PowerShellSourceLinkRejected: '+$link)
    }

    It 'rejects a source that is not valid UTF-8' {
        [IO.File]::WriteAllBytes([IO.Path]::Combine($root,'scripts','Latin1.ps1'),[byte[]](0x23,0xE9,0x0A))
        {Test-QuietPowerShellSources -WorkspaceRoot $root}|Should -Throw
    }

    It 'rejects invalid UTF-8 after a byte order mark, and accepts the mark alone' {
        $path=[IO.Path]::Combine($root,'scripts','Marked.ps1')
        [IO.File]::WriteAllBytes($path,[byte[]](0xEF,0xBB,0xBF,0x23,0x61,0x0A))
        (Test-QuietPowerShellSources -WorkspaceRoot $root).Files|Should -Be 3
        [IO.File]::WriteAllBytes($path,[byte[]](0xEF,0xBB,0xBF,0x23,0xE9,0x0A))
        {Test-QuietPowerShellSources -WorkspaceRoot $root}|Should -Throw
    }

    It 'never executes the inspected code' {
        $marker=[IO.Path]::Combine($TestDrive,'executed-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Effect.ps1')) "Set-Content -LiteralPath '$marker' -Value x"
        $null=Test-QuietPowerShellSources -WorkspaceRoot $root
        Test-Path -LiteralPath $marker|Should -BeFalse
    }
}
