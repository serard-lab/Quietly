#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'ScriptReview'
    $script:help={param([string]$Synopsis) "<#`n.SYNOPSIS`n$Synopsis`n.PARAMETER Name`nValue.`n#>"}
}

Describe 'Get-QuietScriptReview and Get-QuietScriptReviewReadme' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Set-Thing.ps1')) ((& $script:help "Changes   the`n  thing.")+"`n[CmdletBinding(SupportsShouldProcess)]param([string]`$Name)`nif(`$PSCmdlet.ShouldProcess(`$Name,'Change')){1}`n")
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Remove-Thing.ps1')) "[CmdletBinding()]param()`nRemove-Item x`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Test-Resources.ps1')) ((& $script:help 'Checks | resources.')+"`n[CmdletBinding()]param()`n1`n")
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Start-Delegate.ps1')) "[CmdletBinding(SupportsShouldProcess)]param()`nInvoke-Other @PSBoundParameters`nWrite-Output done`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Thing.psm1')) ("function Set-Inner {`n"+(& $script:help 'Inner.')+"`n[CmdletBinding(SupportsShouldProcess)]param()`n}`nfunction Get-Inner {}`nExport-ModuleMember -Function Set-Inner,Get-Inner`n")
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','notes.txt')) 'ignored'
    }

    It 'classifies each script and module, sorted by path' {
        $review=@(Get-QuietScriptReview $root)
        $review.Path|Should -Be @('scripts/lib/Thing.psm1','scripts/Remove-Thing.ps1','scripts/Set-Thing.ps1','scripts/Start-Delegate.ps1','scripts/Test-Resources.ps1')
        $byPath=@{};foreach($entry in $review){$byPath[$entry.Path]=$entry}
        $byPath['scripts/Set-Thing.ps1'].Mode|Should -BeExactly 'Executable'
        $byPath['scripts/Set-Thing.ps1'].PreviewContract|Should -BeExactly 'ShouldProcess'
        $byPath['scripts/Set-Thing.ps1'].NeedsGuard|Should -BeFalse
        $byPath['scripts/Set-Thing.ps1'].Purpose|Should -BeExactly 'Changes the thing.'
        $byPath['scripts/Remove-Thing.ps1'].NeedsGuard|Should -BeTrue
        $byPath['scripts/Remove-Thing.ps1'].Purpose|Should -BeExactly 'Provide Remove-Thing automation.'
        $byPath['scripts/Test-Resources.ps1'].Mode|Should -BeExactly 'ReadOnly'
        $byPath['scripts/Test-Resources.ps1'].NeedsGuard|Should -BeFalse
        $byPath['scripts/Start-Delegate.ps1'].PreviewContract|Should -BeExactly 'DelegatedShouldProcess'
        $byPath['scripts/Start-Delegate.ps1'].NeedsGuard|Should -BeFalse
        $byPath['scripts/lib/Thing.psm1'].Mode|Should -BeExactly 'Library'
        $byPath['scripts/lib/Thing.psm1'].GuardedFunctions|Should -Be 1
        $byPath['scripts/Remove-Thing.ps1'].PreviewContract|Should -BeExactly 'Unclassified'
        $byPath['scripts/Test-Resources.ps1'].PreviewContract|Should -BeExactly 'Unclassified'
        $byPath['scripts/lib/Thing.psm1'].NeedsGuard|Should -BeExactly $false
    }

    It 'reviews <Name> as read-only' -ForEach @(
        @{Name='Assert-CoreIntegrationEvidence'},@{Name='Assert-GalleryCheckpoint'},@{Name='Assert-PtyQualification'},@{Name='Show-ColdStartMatrixReport'}
        @{Name='Show-ColdStartReport'},@{Name='Test-GitHubWorkflowDocs'},@{Name='Test-Resources'},@{Name='Test-ScriptShouldProcess'},@{Name='Test-ScriptContracts'}
        @{Name='Test-ScriptLayout'},@{Name='Test-TestCaseMetadata'},@{Name='Test-PowerShellSources'},@{Name='Watch-Tests'},@{Name='Invoke-WorkspaceChecks'}
    ) {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts',$Name+'.ps1')) "[CmdletBinding()]param()`n1`n"
        $entry=Get-QuietScriptReview $root|Where-Object Path -CEQ "scripts/$Name.ps1"
        $entry.Mode|Should -BeExactly 'ReadOnly'
        $entry.NeedsGuard|Should -BeExactly $false
    }

    It 'recognizes a preview declaration in another case' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Set-Lower.ps1')) "[cmdletbinding(supportsshouldprocess)]param()`nInvoke-Other`nWrite-Output done`n"
        $entry=Get-QuietScriptReview $root|Where-Object Path -CEQ 'scripts/Set-Lower.ps1'
        $entry.PreviewContract|Should -BeExactly 'DelegatedShouldProcess'
        $entry.NeedsGuard|Should -BeExactly $false
    }

    It 'reviews a module with initializer code and a script of functions only as libraries' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Loader.psm1')) "Remove-Item x`nfunction Get-Loaded {}`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Only.ps1')) "function Get-Only {}`n"
        $byPath=@{};foreach($entry in Get-QuietScriptReview $root){$byPath[$entry.Path]=$entry}
        $byPath['scripts/lib/Loader.psm1'].Mode|Should -BeExactly 'Library'
        $byPath['scripts/lib/Loader.psm1'].PreviewContract|Should -BeExactly 'Unclassified'
        $byPath['scripts/Get-Only.ps1'].Mode|Should -BeExactly 'Library'
        $byPath['scripts/Get-Only.ps1'].NeedsGuard|Should -BeExactly $false
    }

    It 'keeps a purpose of 220 characters and cuts a longer one after 217' {
        $exact='S'+('a'*218)+'E';$long='S'+('b'*219)+'E'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Exact.ps1')) ((& $script:help $exact)+"`nparam()`n")
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Over.ps1')) ((& $script:help $long)+"`nparam()`n")
        $byPath=@{};foreach($entry in Get-QuietScriptReview $root){$byPath[$entry.Path]=$entry}
        $byPath['scripts/Get-Exact.ps1'].Purpose|Should -BeExactly $exact
        $byPath['scripts/Get-Over.ps1'].Purpose|Should -BeExactly ('S'+('b'*216)+'...')
    }

    It 'shortens a purpose longer than 220 characters' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Long.ps1')) ((& $script:help ('word '*80))+"`nparam()`n")
        $entry=@(Get-QuietScriptReview $root|Where-Object Path -EQ 'scripts/Get-Long.ps1')[0]
        $entry.Purpose.Length|Should -Be 220
        $entry.Purpose|Should -BeLike '*...'
    }

    It 'stops on a script that does not parse' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Broken.ps1')) 'if ('
        {Get-QuietScriptReview $root}|Should -Throw -ExpectedMessage 'ScriptReviewParseFailed: Get-Broken.ps1'
    }

    It 'renders one table row per script with escaped pipes and the boundary notes' {
        $readme=Get-QuietScriptReviewReadme $root
        $readme|Should -Match "`n\z"
        $readme|Should -Not -Match "`r"
        $readme.StartsWith("# Script preview and confirmation review`n")|Should -BeTrue
        $readme|Should -Match ([regex]::Escape('| scripts/Set-Thing.ps1 | Executable | ShouldProcess | 0 | Changes the thing. |'))
        $readme|Should -Match ([regex]::Escape('| scripts/Test-Resources.ps1 | ReadOnly |'))
        $readme|Should -Match ([regex]::Escape('Checks &#124; resources.'))
        @($readme -split "`n"|Where-Object {$_ -like '| scripts/*'})|Should -HaveCount 5
        $readme|Should -Match 'Executable entry points guard orchestration'
        $readme|Should -Match 'Static guard presence cannot prove'
    }

    It 'renders the rows it is given, without reviewing the scripts again' {
        $row=[pscustomobject]@{Path='scripts/Given.ps1';Mode='ReadOnly';PreviewContract='Unclassified';GuardedFunctions=2;Purpose='Given.'}
        $readme=Get-QuietScriptReviewReadme $root -Entries @($row)
        @($readme -split "`n"|Where-Object {$_ -like '| scripts/*'})|Should -Be @('| scripts/Given.ps1 | ReadOnly | Unclassified | 2 | Given. |')
        $empty=Get-QuietScriptReviewReadme $root -Entries @()
        @($empty -split "`n"|Where-Object {$_ -like '| scripts/*'})|Should -HaveCount 0
    }

    It 'counts the guarded functions of a module, nested ones included' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Nested.psm1')) ("function Get-Outer {`n    function Set-Nested {`n        [CmdletBinding(SupportsShouldProcess)]param()`n    }`n}`nExport-ModuleMember -Function Get-Outer`n")
        $entry=@(Get-QuietScriptReview $root|Where-Object Path -EQ 'scripts/lib/Nested.psm1')[0]
        $entry.GuardedFunctions|Should -Be 2
    }
}
