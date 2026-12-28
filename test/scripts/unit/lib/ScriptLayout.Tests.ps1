#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'ScriptLayout'
}

Describe 'Test-QuietScriptLayout' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Invoke-Thing.ps1')) "[CmdletBinding()]param()`nImport-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib','Thing.psm1')) -DisableNameChecking -ErrorAction Stop`nInvoke-Thing"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Thing.psm1')) "Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'Other.psm1')) -DisableNameChecking:`$true`nfunction Invoke-Thing { 1 }"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','RunProfiles','fast.profile.psd1')) '@{}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','README.txt')) 'function in text {'
    }

    It 'accepts Verb-Noun entry points, libraries under scripts/lib and inert data files' {
        $result=Test-QuietScriptLayout -WorkspaceRoot $root
        $result.Check|Should -BeExactly 'ScriptLayout'
        $result.State|Should -BeExactly 'Success'
        $result.Files|Should -Be 2
    }

    It 'accepts <Case>' -ForEach @(
        @{Case='the import switch in another case';Text='Import-Module ./lib/Thing.psm1 -disablenamechecking'}
        @{Case='an explicit true in another case';Text='Import-Module ./lib/Thing.psm1 -DisableNameChecking:$TRUE'}
        @{Case='a dot-sourced script file';Text='. ./lib/Thing.ps1'}
        @{Case='a library path outside a dot-sourcing';Text='Get-Item ./lib/Thing.psm1'}
    ) {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Accepted.ps1')) $Text
        (Test-QuietScriptLayout -WorkspaceRoot $root).Files|Should -Be 3
    }

    It 'reports <Violation>' -ForEach @(
        @{File='scripts/invoke-thing2.ps1';Text='1';Violation='scripts/invoke-thing2.ps1: expected Verb-Noun'}
        @{File='scripts/Invoke-Thing-Twice.ps1';Text='1';Violation='scripts/Invoke-Thing-Twice.ps1: expected Verb-Noun'}
        @{File='scripts/Get-Helper.ps1';Text='function Get-Helper {}';Violation='scripts/Get-Helper.ps1: functions belong in scripts/lib/*.psm1'}
        @{File='scripts/Get-Nested.ps1';Text='& { function Get-Inner {} }';Violation='scripts/Get-Nested.ps1: functions belong in scripts/lib/*.psm1'}
        @{File='scripts/Get-Filter.ps1';Text='filter Get-Inner {$_}';Violation='scripts/Get-Filter.ps1: functions belong in scripts/lib/*.psm1'}
        @{File='scripts/Get-Bad.Name.ps1';Text='1';Violation='scripts/Get-Bad.Name.ps1: expected Verb-Noun'}
        @{File='scripts/Tools.psm1';Text='function Get-Tool {}';Violation='scripts/Tools.psm1: modules belong in scripts/lib/'}
        @{File='scripts/Get-Path.ps1';Text="Join-Path a b";Violation='scripts/Get-Path.ps1: use System.IO.Path instead of Join-Path'}
        @{File='scripts/Get-Path2.ps1';Text="Microsoft.PowerShell.Management\Join-Path a b";Violation='scripts/Get-Path2.ps1: use System.IO.Path instead of Join-Path'}
        @{File='scripts/Get-Dot.ps1';Text=". ./lib/Thing.psm1";Violation='scripts/Get-Dot.ps1: import libraries with Import-Module'}
        @{File='scripts/Get-Import.ps1';Text="Import-Module ./lib/Thing.psm1";Violation='scripts/Get-Import.ps1: Import-Module requires -DisableNameChecking'}
        @{File='scripts/Get-False.ps1';Text="Import-Module ./lib/Thing.psm1 -DisableNameChecking:`$false";Violation='scripts/Get-False.ps1: Import-Module requires -DisableNameChecking'}
        @{File='scripts/Get-Qualified.ps1';Text="Microsoft.PowerShell.Core\Import-Module ./lib/Thing.psm1";Violation='scripts/Get-Qualified.ps1: Import-Module requires -DisableNameChecking'}
        @{File='scripts/Get-Broken.ps1';Text='if (';Violation='scripts/Get-Broken.ps1: invalid PowerShell syntax'}
        @{File='scripts/Get-LowerPath.ps1';Text='join-path a b';Violation='scripts/Get-LowerPath.ps1: use System.IO.Path instead of Join-Path'}
        @{File='scripts/Get-LowerImport.ps1';Text='import-module ./lib/Thing.psm1';Violation='scripts/Get-LowerImport.ps1: Import-Module requires -DisableNameChecking'}
        @{File='scripts/Get-OtherSwitch.ps1';Text='Import-Module ./lib/Thing.psm1 -Force';Violation='scripts/Get-OtherSwitch.ps1: Import-Module requires -DisableNameChecking'}
    ) {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,$File)) $Text
        {Test-QuietScriptLayout -WorkspaceRoot $root}|Should -Throw -ExpectedMessage "ScriptLayoutInvalid: *$Violation*"
    }

    It 'ignores function text in comments and strings, whatever the characters around it' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Inert.ps1')) "# accents é漢 and function Fake-Comment {} are inert`n'function Fake-Literal {}'`n"
        $result=Test-QuietScriptLayout -WorkspaceRoot $root
        $result.State|Should -BeExactly 'Success'
        $result.Files|Should -Be 3
    }

    It 'reports every violation in one error' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','bad.ps1')) 'Join-Path a b'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Nested','Tools.psm1')) ''
        $message=try{Test-QuietScriptLayout -WorkspaceRoot $root;$null}catch{$_.Exception.Message}
        $message|Should -BeExactly 'ScriptLayoutInvalid: scripts/bad.ps1: expected Verb-Noun; scripts/bad.ps1: use System.IO.Path instead of Join-Path; scripts/Nested/Tools.psm1: modules belong in scripts/lib/'
    }

    It 'rejects a directory link inside scripts' {
        $target=[IO.Path]::Combine($TestDrive,'target-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($target)
        $null=New-Item -ItemType $(if($IsWindows){'Junction'}else{'SymbolicLink'}) -Path ([IO.Path]::Combine($root,'scripts','linked')) -Target $target
        {Test-QuietScriptLayout -WorkspaceRoot $root}|Should -Throw -ExpectedMessage '*scripts/linked: links are not allowed*'
    }

    It 'requires a scripts directory' {
        {Test-QuietScriptLayout -WorkspaceRoot ([IO.Path]::Combine($TestDrive,'empty'))}|Should -Throw -ExpectedMessage 'ScriptLayoutDirectoryMissing'
    }

    It 'requires the scripts directory of a workspace that holds other files' {
        $other=[IO.Path]::Combine($TestDrive,'other-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($other,'src','Thing.txt')) 'x'
        {Test-QuietScriptLayout -WorkspaceRoot $other}|Should -Throw -ExpectedMessage 'ScriptLayoutDirectoryMissing'
    }

    It 'inspects nothing outside the scripts directory' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'bad.ps1')) 'Join-Path a b'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Tools.psm1')) ''
        (Test-QuietScriptLayout -WorkspaceRoot $root).Files|Should -Be 2
    }

    It 'never executes the inspected scripts' {
        $marker=[IO.Path]::Combine($TestDrive,'executed-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Set-Marker.ps1')) "[IO.File]::WriteAllText('$marker','x')"
        $null=Test-QuietScriptLayout -WorkspaceRoot $root
        Test-Path -LiteralPath $marker|Should -BeFalse
    }
}
