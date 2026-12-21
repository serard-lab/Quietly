#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name ScriptShouldProcess
    $write={param($relative,$text)New-QuietTestFile ([IO.Path]::Combine($TestDrive,'ws',$relative)) $text}
    $null=& $write 'build/script-shouldprocess.json' '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":[]}'
}

Describe 'Get-QuietScriptShouldProcess test containers' {
    It 'requires canonical block and compatibility alias names' {
        Get-QuietScriptShouldProcess (& $write 'shape/Lower.Tests.ps1' 'describe d {}')|Should -BeExactly 'Unclassified'
        Get-QuietScriptShouldProcess (& $write 'shape/Lower.psm1' 'set-alias -Name Ensure-X -Value Assert-X')|Should -BeExactly 'Unclassified'
    }

    It 'accepts case variants of PowerShell syntax but requires the exact forwarded function name' {
        $guard='[cmdletbinding(supportsshouldprocess)]param(); $pscmdlet.shouldprocess("x","write")'
        Get-QuietScriptShouldProcess (& $write 'guard/Direct.ps1' $guard)|Should -BeExactly 'ShouldProcess'
        $target="function Invoke-QuietScriptFixture { $guard }"
        $null=& $write 'guard/lib/Fixture.psm1' $target
        $text="[CmdletBinding(SupportsShouldProcess)]param()`nImport-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -DisableNameChecking -ErrorAction Stop`nInvoke-QuietScriptFixture @PSBoundParameters"
        $wrapper=& $write 'guard/Invoke-Fixture.ps1' $text
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'ShouldProcess'
        $lower=& $write 'guard/Lower.ps1' ($text.Replace('@PSBoundParameters','@psboundparameters'))
        Get-QuietScriptShouldProcess $lower|Should -BeExactly 'Unclassified'
        $null=& $write 'guard/lib/Fixture.psm1' ($target.Replace('Fixture','fixture'))
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'Unclassified'
        $null=& $write 'guard/lib/Fixture.psm1' ($target+"`n"+$target)
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'Unclassified'
    }

    It 'classifies a Pester file with only Pester blocks at top level as TestContainer' {
        $path=& $write 'a/Only.Tests.ps1' "#requires -Version 7.6`nBeforeAll { Remove-Item x }`nDescribe d { It i { } }`nAfterAll { }"
        Get-QuietScriptShouldProcess $path|Should -BeExactly 'TestContainer'
    }
    It 'requires at least one supported top-level Pester block and validates every block name' {
        $empty=& $write 'a/Empty.Tests.ps1' ''
        Get-QuietScriptShouldProcess $empty|Should -BeExactly 'Library'
        $path=& $write 'a/Discovery.Tests.ps1' 'BeforeDiscovery { }'
        Get-QuietScriptShouldProcess $path|Should -BeExactly 'TestContainer'
        $path=& $write 'a/InvalidAfter.Tests.ps1' 'BeforeAll { }; Invoke-Expression { }; Describe d { }'
        Get-QuietScriptShouldProcess $path|Should -BeExactly 'Unclassified'
    }
    It 'classifies a module with a literal exported compatibility alias as Library' {
        $path=& $write 'a/Alias.psm1' "function Assert-Thing { }`nSet-Alias -Name Ensure-Thing -Value Assert-Thing`nExport-ModuleMember -Function 'Assert-Thing' -Alias 'Ensure-Thing'"
        Get-QuietScriptShouldProcess $path|Should -BeExactly 'Library'
    }
    It 'classifies an alias that explicitly ignores ambient WhatIf as Library' {
        $path=& $write 'a/WhatIfAlias.psm1' "function Assert-Thing { }`nSet-Alias -Name Ensure-Thing -Value Assert-Thing -WhatIf:`$false`nExport-ModuleMember -Function 'Assert-Thing' -Alias 'Ensure-Thing'"
        Get-QuietScriptShouldProcess $path|Should -BeExactly 'Library'
    }
    It 'does not classify <Case> as TestContainer' -ForEach @(
        @{Case='a top-level effect';Name='Effect.Tests.ps1';Text="Remove-Item x`nDescribe d { It i { } }"}
        @{Case='a param block';Name='Param.Tests.ps1';Text="param(`$x)`nDescribe d { It i { } }"}
        @{Case='a non-test file name';Name='Helper.ps1';Text='Describe d { It i { } }'}
        @{Case='a pipeline after Describe';Name='Pipe.Tests.ps1';Text='Describe d { It i { } } | Out-File x'}
    ) {
        Get-QuietScriptShouldProcess (& $write ('b/'+$Name) $Text)|Should -Not -Be 'TestContainer'
    }

    It 'classifies a declaration-only module with permitted top-level commands as Library' {
        $text=@'
function Get-Fixture { }
Set-StrictMode -Version Latest
Set-Alias -Name Ensure-Fixture -Value Get-Fixture
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Sibling.psm1')) -DisableNameChecking -ErrorAction Stop
Export-ModuleMember -Function Get-Fixture -Alias Ensure-Fixture
'@
        Get-QuietScriptShouldProcess (& $write 'c/Declaration.psm1' $text)|Should -BeExactly 'Library'
    }

    It 'reports every parser diagnostic with its exact location and separators' {
        $path=& $write 'd/MultipleErrors.ps1' 'param( ; }'
        $tokens=$null;$parseErrors=$null
        [void][Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$parseErrors)
        $parseErrors.Count|Should -BeGreaterThan 1
        $details=@($parseErrors|ForEach-Object { '{0}:{1}: {2}' -f $_.Extent.StartLineNumber,$_.Extent.StartColumnNumber,$_.Message })
        $expected='ScriptSafetyParseFailed: '+$path+'; '+($details -join ' | ')
        try {
            Get-QuietScriptShouldProcess $path
            throw 'Expected ScriptSafetyParseFailed'
        } catch {
            $_.Exception.Message|Should -BeExactly $expected
        }
    }

    It 'rejects malformed or executable sources before classifying them' {
        $bad=& $write 'd/Broken.ps1' 'param('
        {Get-QuietScriptShouldProcess $bad}|Should -Throw -ExpectedMessage 'ScriptSafetyParseFailed:*'
        $effect=& $write 'd/Effect.psm1' "function Get-Fixture { }`nWrite-Output loaded"
        Get-QuietScriptShouldProcess $effect|Should -BeExactly 'Unclassified'
    }

    It 'rejects malformed declarative module initializers at each syntax boundary' -ForEach @(
        @{Name='multiple pipeline elements';Tail='Set-StrictMode -Version Latest; Write-Output loaded'}
        @{Name='non-command initializer';Tail='$script:ready=$true'}
        @{Name='nested command in declaration';Tail='Set-StrictMode -Version (Get-Version)'}
        @{Name='invalid strict mode alias command';Tail='Set-Alias -Name Ensure-Fixture -Value Get-Fixture -Scope Global'}
        @{Name='invalid import syntax';Tail="Import-Module 'Sibling.psm1'"}
        @{Name='extra declarative command';Tail='Write-Output loaded'}
        @{Name='pipeline initializer';Tail='Get-Command | Out-Null'}
        @{Name='expression element';Tail='$script:ready'}
        @{Name='multiple nested commands';Tail='Set-StrictMode -Version (Get-Version)'}
    ) {
        $text="function Get-Fixture { }`n$Tail"
        Get-QuietScriptShouldProcess (& $write ('declaration/'+($Name -replace '\s','-')+'.psm1') $text)|Should -BeExactly 'Unclassified'
    }

    It 'applies the declarative branch only to modules without a parameter block' {
        # Export-ModuleMember, since the canonical strict mode declaration is ignored in every source.
        $script=& $write 'declaration/Script.ps1' "function Get-Fixture { }`nExport-ModuleMember -Function Get-Fixture"
        Get-QuietScriptShouldProcess $script|Should -BeExactly 'Unclassified'
        $module=& $write 'declaration/WithParam.psm1' "[CmdletBinding()]param()`nfunction Get-Fixture { }"
        Get-QuietScriptShouldProcess $module|Should -BeExactly 'Unclassified'
    }
    It 'rejects multi-element pipelines and commands nested in declaration scriptblocks' {
        $pipeline=& $write 'declaration/Pipeline.psm1' "function Get-Fixture { }`nSet-StrictMode -Version Latest | Out-Null"
        Get-QuietScriptShouldProcess $pipeline|Should -BeExactly 'Unclassified'
        $nested=& $write 'declaration/NestedScriptBlock.psm1' "function Get-Fixture { }`nSet-StrictMode -Version { Get-Version }"
        Get-QuietScriptShouldProcess $nested|Should -BeExactly 'Unclassified'
    }
    It 'requires a real guard invocation outside scriptblocks and only on CmdletBinding attributes' {
        $member=& $write 'shape/MemberOnly.ps1' "[CmdletBinding(SupportsShouldProcess)]param()`n`$x=`$PSCmdlet.ShouldProcess"
        Get-QuietScriptShouldProcess $member|Should -BeExactly 'Unclassified'
        $scriptBlock=& $write 'shape/GuardInScriptBlock.ps1' "[CmdletBinding(SupportsShouldProcess)]param()`n`$action={ `$PSCmdlet.ShouldProcess('x','write') }"
        Get-QuietScriptShouldProcess $scriptBlock|Should -BeExactly 'Unclassified'
        $foreign=& $write 'shape/ForeignAttribute.ps1' "[Foo(SupportsShouldProcess=`$true)]param()`n`$PSCmdlet.ShouldProcess('x','write')"
        Get-QuietScriptShouldProcess $foreign|Should -BeExactly 'Unclassified'
    }
    It 'ignores the canonical strict mode declaration of <Case>' -ForEach @(
        @{Case='a test container';Path='strict/Only.Tests.ps1';Text="#requires -Version 7.7`nSet-StrictMode -Version Latest`nBeforeAll { }`nDescribe d { It i { } }";Expected='TestContainer'}
        @{Case='a function-only script';Path='strict/Functions.ps1';Text="#requires -Version 7.7`nSet-StrictMode -Version Latest`nfunction Get-A { 1 }";Expected='Library'}
    ) {
        Get-QuietScriptShouldProcess (& $write $Path $Text)|Should -BeExactly $Expected
    }

    It 'keeps <Case> in the classification' -ForEach @(
        @{Case='a lowercase declaration';Path='strict/Lower.ps1';Text="set-strictmode -version latest`nfunction Get-A { 1 }"}
        @{Case='strict mode turned off';Path='strict/Off.Tests.ps1';Text="Set-StrictMode -Off`nBeforeAll { }`nDescribe d { It i { } }"}
    ) {
        Get-QuietScriptShouldProcess (& $write $Path $Text)|Should -BeExactly 'Unclassified'
    }

    It 'still reads any other strict mode command of a module as a declaration' {
        Get-QuietScriptShouldProcess (& $write 'strict/Older.psm1' "function Get-A { 1 }`nSet-StrictMode -Version 3.0")|Should -BeExactly 'Library'
    }

    It 'accepts a thin wrapper that sets strict mode before the error preference' {
        $scripts=[IO.Path]::Combine($TestDrive,'thin-strict','scripts')
        $null=New-Item -ItemType Directory -Path ([IO.Path]::Combine($scripts,'lib')) -Force
        $wrapper=[IO.Path]::Combine($scripts,'Invoke-Fixture.ps1')
        [IO.File]::WriteAllText([IO.Path]::Combine($scripts,'lib','Fixture.psm1'),"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess)]param(); if(!`$PSCmdlet.ShouldProcess('fixture','write')){return} }`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($wrapper,"[CmdletBinding(SupportsShouldProcess)]param()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`nImport-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -DisableNameChecking -ErrorAction Stop`nInvoke-QuietScriptFixture @PSBoundParameters`n",[Text.UTF8Encoding]::new($false))
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'ShouldProcess'
    }

    It 'classifies a file without a parameter block under strict mode' {
        $path=& $write 'shape/StrictPlain.ps1' 'Write-Output x'
        $result=& { Set-StrictMode -Version Latest; Get-QuietScriptShouldProcess $path }
        $result|Should -BeExactly 'Unclassified'
    }
    It 'requires both a literal local import and a real guarded target for a thin wrapper' {
        $scripts=[IO.Path]::Combine($TestDrive,'thin','scripts')
        $null=New-Item -ItemType Directory -Path ([IO.Path]::Combine($scripts,'lib')) -Force
        $wrapper=[IO.Path]::Combine($scripts,'Invoke-Fixture.ps1')
        $library=[IO.Path]::Combine($scripts,'lib','Fixture.psm1')
        [IO.File]::WriteAllText($library,"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess)]param(); if(!`$PSCmdlet.ShouldProcess('fixture','write')){return} }`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($wrapper,"[CmdletBinding(SupportsShouldProcess)]param()`nImport-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -DisableNameChecking -ErrorAction Stop`nInvoke-QuietScriptFixture @PSBoundParameters`n",[Text.UTF8Encoding]::new($false))
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'ShouldProcess'
        [IO.File]::WriteAllText($library,"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess)]param(); 'no guard' }`n",[Text.UTF8Encoding]::new($false))
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'Unclassified'
    }
    It 'accepts a thin wrapper that first sets the error preference to <Assignment>' -ForEach @(@{ Assignment = "`$ErrorActionPreference='Stop'" }, @{ Assignment = "`$ErrorActionPreference = 'Stop'" }) {
        $scripts=[IO.Path]::Combine($TestDrive,'thin-stop',[guid]::NewGuid().ToString('N'),'scripts')
        $null=New-Item -ItemType Directory -Path ([IO.Path]::Combine($scripts,'lib')) -Force
        $wrapper=[IO.Path]::Combine($scripts,'Invoke-Fixture.ps1')
        [IO.File]::WriteAllText([IO.Path]::Combine($scripts,'lib','Fixture.psm1'),"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess)]param(); if(!`$PSCmdlet.ShouldProcess('fixture','write')){return} }`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($wrapper,"[CmdletBinding(SupportsShouldProcess)]param()`n$Assignment`nImport-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -DisableNameChecking -ErrorAction Stop`nInvoke-QuietScriptFixture @PSBoundParameters`n",[Text.UTF8Encoding]::new($false))
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'ShouldProcess'
    }
    It 'rejects a thin wrapper whose extra first statement is <Case>' -ForEach @(
        @{ Case = 'another preference'; Body = "`$ErrorActionPreference='Continue'`n{0}" }
        @{ Case = 'a lower-case value'; Body = "`$ErrorActionPreference='stop'`n{0}" }
        @{ Case = 'another variable'; Body = "`$WarningPreference='Stop'`n{0}" }
        @{ Case = 'a command'; Body = "Write-Output x`n{0}" }
        @{ Case = 'the preference after the import'; Body = "{1}`n`$ErrorActionPreference='Stop'`n{2}" }
        @{ Case = 'the preference set twice'; Body = "`$ErrorActionPreference='Stop'`n`$ErrorActionPreference='Stop'`n{0}" }
        @{ Case = 'the preference with a trailing command'; Body = "`$ErrorActionPreference='Stop'; Write-Output x`n{0}" }
        @{ Case = 'the preference before three statements'; Body = "`$ErrorActionPreference='Stop'`n{0}`nWrite-Output x" }
        @{ Case = 'an import piped to another command'; Body = "{1} | Out-Null`n{2}" }
    ) {
        $scripts=[IO.Path]::Combine($TestDrive,'thin-stop-invalid',[guid]::NewGuid().ToString('N'),'scripts')
        $null=New-Item -ItemType Directory -Path ([IO.Path]::Combine($scripts,'lib')) -Force
        $wrapper=[IO.Path]::Combine($scripts,'Invoke-Fixture.ps1')
        [IO.File]::WriteAllText([IO.Path]::Combine($scripts,'lib','Fixture.psm1'),"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess)]param(); if(!`$PSCmdlet.ShouldProcess('fixture','write')){return} }`n",[Text.UTF8Encoding]::new($false))
        $import="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -DisableNameChecking -ErrorAction Stop"
        $call='Invoke-QuietScriptFixture @PSBoundParameters'
        $body=$Body -f ($import+"`n"+$call),$import,$call
        [IO.File]::WriteAllText($wrapper,"[CmdletBinding(SupportsShouldProcess)]param()`n$body`n",[Text.UTF8Encoding]::new($false))
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'Unclassified'
    }
    It 'rejects thin wrappers with extra commands, malformed imports, wrong target names, or unguarded target declarations' {
        $scripts=[IO.Path]::Combine($TestDrive,'thin-invalid','scripts')
        $null=New-Item -ItemType Directory -Path ([IO.Path]::Combine($scripts,'lib')) -Force
        $library=[IO.Path]::Combine($scripts,'lib','Fixture.psm1')
        [IO.File]::WriteAllText($library,"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess)]param(); if(!`$PSCmdlet.ShouldProcess('fixture','write')){return} }`n",[Text.UTF8Encoding]::new($false))
        $cases=@(
            "Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -DisableNameChecking -ErrorAction Stop`nInvoke-QuietScriptFixture @PSBoundParameters`nWrite-Output extra"
            "Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -ErrorAction Stop`nInvoke-QuietScriptFixture @PSBoundParameters"
            "Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -DisableNameChecking -ErrorAction Stop`nInvoke-QuietScriptOther @PSBoundParameters"
        )
        foreach($body in $cases){
            $wrapper=[IO.Path]::Combine($scripts,('Invoke-'+[guid]::NewGuid().ToString('N')+'.ps1'))
            [IO.File]::WriteAllText($wrapper,"[CmdletBinding(SupportsShouldProcess)]param()`n$body`n",[Text.UTF8Encoding]::new($false))
            Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'Unclassified'
        }
        [IO.File]::WriteAllText($library,"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess=`$false)]param(); `$PSCmdlet.ShouldProcess('fixture','write') }`n",[Text.UTF8Encoding]::new($false))
        $wrapper=[IO.Path]::Combine($scripts,'Invoke-Disabled.ps1')
        [IO.File]::WriteAllText($wrapper,"[CmdletBinding(SupportsShouldProcess)]param()`nImport-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -DisableNameChecking -ErrorAction Stop`nInvoke-QuietScriptFixture @PSBoundParameters`n",[Text.UTF8Encoding]::new($false))
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'Unclassified'
    }

    It 'rejects thin wrappers whose import or call hides in a scriptblock, duplicates the import, or misses the wrapper call shape' {
        $scripts=[IO.Path]::Combine($TestDrive,'thin-boundaries','scripts')
        $null=New-Item -ItemType Directory -Path ([IO.Path]::Combine($scripts,'lib')) -Force
        $library=[IO.Path]::Combine($scripts,'lib','Fixture.psm1')
        [IO.File]::WriteAllText($library,"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess)]param(); if(!`$PSCmdlet.ShouldProcess('fixture','write')){return} }`nfunction Invoke-Fixture { [CmdletBinding(SupportsShouldProcess)]param(); if(!`$PSCmdlet.ShouldProcess('fixture','write')){return} }`n",[Text.UTF8Encoding]::new($false))
        $import="Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -DisableNameChecking -ErrorAction Stop"
        $call='Invoke-QuietScriptFixture @PSBoundParameters'
        $cases=@(
            "& { $import }`n$call"
            "$import`n& { $call }"
            "`$imports = { $import }`n$call"
            "$import`n`$action = { $call }"
            "$import | $import`n$call"
            "$import`nInvoke-Fixture @PSBoundParameters"
        )
        foreach($body in $cases){
            $wrapper=[IO.Path]::Combine($scripts,('Invoke-'+[guid]::NewGuid().ToString('N')+'.ps1'))
            [IO.File]::WriteAllText($wrapper,"[CmdletBinding(SupportsShouldProcess)]param()`n$body`n",[Text.UTF8Encoding]::new($false))
            Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'Unclassified'
        }
    }
    It 'requires an explicit or omitted SupportsShouldProcess declaration and a real guard invocation in the thin target' {
        $scripts=[IO.Path]::Combine($TestDrive,'thin-target','scripts')
        $null=New-Item -ItemType Directory -Path ([IO.Path]::Combine($scripts,'lib')) -Force
        $library=[IO.Path]::Combine($scripts,'lib','Fixture.psm1')
        $wrapper=[IO.Path]::Combine($scripts,'Invoke-Target.ps1')
        [IO.File]::WriteAllText($wrapper,"[CmdletBinding(SupportsShouldProcess)]param()`nImport-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/Fixture.psm1')) -DisableNameChecking -ErrorAction Stop`nInvoke-QuietScriptFixture @PSBoundParameters`n",[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($library,"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess=`$true)]param(); if(!`$PSCmdlet.ShouldProcess('fixture','write')){return} }`n",[Text.UTF8Encoding]::new($false))
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'ShouldProcess'
        [IO.File]::WriteAllText($library,"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess)]param(); `$x=`$PSCmdlet.ShouldProcess }`n",[Text.UTF8Encoding]::new($false))
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'Unclassified'
        [IO.File]::WriteAllText($library,"function Invoke-QuietScriptFixture { [CmdletBinding(SupportsShouldProcess)]param(); `$action={ `$PSCmdlet.ShouldProcess('fixture','write') } }`n",[Text.UTF8Encoding]::new($false))
        Get-QuietScriptShouldProcess $wrapper|Should -BeExactly 'Unclassified'
    }
    It 'classifies guarded entry points and declarative syntax with exact boundaries' -ForEach @(
        @{Name='direct guard';Text="[CmdletBinding(SupportsShouldProcess)]param()`nif(!`$PSCmdlet.ShouldProcess('x','write')){return}";Expected='ShouldProcess'}
        @{Name='omitted SupportsShouldProcess value';Text="[CmdletBinding(SupportsShouldProcess)]param()`n`$PSCmdlet.ShouldProcess('x','write')";Expected='ShouldProcess'}
        @{Name='non-powershell module extension';Text="[CmdletBinding(SupportsShouldProcess)]param()`n`$PSCmdlet.ShouldProcess('x','write')";Expected='ShouldProcess'}
        @{Name='module initializer despite a parameter block';Text="[CmdletBinding()]param()`n`$PSCmdlet.ShouldProcess('x','write')";Expected='Unclassified'}
        @{Name='missing guard';Text='[CmdletBinding(SupportsShouldProcess)]param()';Expected='Unclassified'}
        @{Name='disabled ShouldProcess';Text="[CmdletBinding(SupportsShouldProcess=`$false)]param()`n`$PSCmdlet.ShouldProcess('x','write')";Expected='Unclassified'}
        @{Name='explicit SupportsShouldProcess value';Text="[CmdletBinding(SupportsShouldProcess=`$true)]param()`n`$PSCmdlet.ShouldProcess('x','write')";Expected='ShouldProcess'}
        @{Name='function only';Text='function Get-Fixture { }';Expected='Library'}
        @{Name='invalid strict mode argument';Text="function Get-Fixture { }`nSet-StrictMode (Get-Version)";Expected='Unclassified'}
        @{Name='invalid alias syntax';Text="function Get-Fixture { }`nSet-Alias -Name Ensure-Fixture -Value Get-Fixture -Scope Global";Expected='Unclassified'}
        @{Name='unsupported initializer';Text="function Get-Fixture { }`n`$script:ready=`$true";Expected='Unclassified'}
        @{Name='wrong ShouldProcess receiver';Text="[CmdletBinding(SupportsShouldProcess)]param()`n`$other.ShouldProcess('x','write')";Expected='Unclassified'}
        @{Name='wrong ShouldProcess method';Text="[CmdletBinding(SupportsShouldProcess)]param()`n`$PSCmdlet.ShouldContinue('x','write')";Expected='Unclassified'}
    ) {
        Get-QuietScriptShouldProcess (& $write ('shape/'+($Name -replace '\s','-')+'.ps1') $Text)|Should -BeExactly $Expected
    }
}

Describe 'Test-QuietScriptShouldProcessPolicy test containers' {
    It 'preserves a Unix backslash in a filename during policy lookup' -Skip:$IsWindows {
        $root=[IO.Path]::Combine($TestDrive,'literal-backslash')
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"LegacyPaths":["tools/file.ps1"],"ReadOnlyExceptions":[]}'
        [IO.File]::WriteAllText([IO.Path]::Combine($root,'tools\file.ps1'),'Write-Output unguarded')
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessRequired: tools\file.ps1*'
    }

    It 'rejects a lowercase SHA256 and a reason one character below the minimum' {
        $root=[IO.Path]::Combine($TestDrive,'exception-limits')
        foreach($row in @(@{Hash='a'*64;Length=30},@{Hash='A'*64;Length=29})){
            $policy=@{SchemaVersion=1;LegacyPaths=@();ReadOnlyExceptions=@(@{Path='scripts/Read.ps1';SHA256=$row.Hash;Reason='x'*$row.Length})}
            $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) ($policy|ConvertTo-Json -Depth 4 -Compress)
            {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessExceptionInvalid'
        }
    }

    It 'accepts containers under test/scripts and counts them' {
        $null=& $write 'test/scripts/unit/x/Ok.Tests.ps1' 'Describe d { It i { } }'
        (Test-QuietScriptShouldProcessPolicy -WorkspaceRoot ([IO.Path]::Combine($TestDrive,'ws'))).TestContainers|Should -BeGreaterOrEqual 1
    }
    It 'still requires ShouldProcess for a container outside test/scripts' {
        $root=[IO.Path]::Combine($TestDrive,'outside');$null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":[]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'tools','Elsewhere.Tests.ps1')) 'Describe d { It i { } }'
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessRequired: tools/Elsewhere.Tests.ps1; implement SupportsShouldProcess and a real $PSCmdlet.ShouldProcess guard, or document a reviewed read-only exception.'
    }

    It 'skips the scripts and directories git ignores and still checks an untracked script' {
        $root=[IO.Path]::Combine($TestDrive,('git-ignored-'+[guid]::NewGuid().ToString('N')))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":[]}'
        $null=& git -C $root init -q 2>&1
        $LASTEXITCODE|Should -Be 0
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'.gitignore')) "scratch/`n*.local.ps1`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scratch','deep','Unsafe.ps1')) 'Remove-Item x'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'tools','Mine.local.ps1')) 'Remove-Item x'
        (Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root).Check|Should -BeExactly 'ScriptShouldProcess'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'tools','New.ps1')) 'Remove-Item x'
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessRequired: tools/New.ps1; *'
    }

    It 'reads the ignored list from git stdout only, and only for a root with .git (<Case>)' -ForEach @(
        @{Case='stdout in a checkout';Git=$true;Stream='stdout';Skipped=$true}
        @{Case='stderr in a checkout';Git=$true;Stream='stderr';Skipped=$false}
        @{Case='stdout without .git';Git=$false;Stream='stdout';Skipped=$false}
    ) {
        $root=[IO.Path]::Combine($TestDrive,('git-double-'+[guid]::NewGuid().ToString('N')))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":[]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'tools','Unsafe.ps1')) 'Remove-Item x'
        if($Git){$null=New-Item -ItemType Directory -Path ([IO.Path]::Combine($root,'.git')) -Force}
        $script:gitStream=$Stream
        Mock Invoke-CiProcess -ModuleName 'ScriptShouldProcess' {
            $null=& $OnOutput ([pscustomobject]@{Stream=$script:gitStream;Text='tools/'}) $State
            [pscustomobject]@{Outcome='Success';ExitCode=0}
        }
        if($Skipped){(Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root).Check|Should -BeExactly 'ScriptShouldProcess'}
        else{{Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessRequired: tools/Unsafe.ps1; *'}
        Should -Invoke Invoke-CiProcess -ModuleName 'ScriptShouldProcess' -Times ([int]$Git) -Exactly
    }

    It 'never borrows the ignore rules of an enclosing repository for a .git that is not one' {
        $outer=[IO.Path]::Combine($TestDrive,('git-outer-'+[guid]::NewGuid().ToString('N')))
        $root=[IO.Path]::Combine($outer,'inner')
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":[]}'
        $null=& git -C $outer init -q 2>&1
        $LASTEXITCODE|Should -Be 0
        $null=New-QuietTestFile ([IO.Path]::Combine($outer,'.gitignore')) "*.ps1`n"
        $null=New-Item -ItemType Directory -Path ([IO.Path]::Combine($root,'.git')) -Force
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'Unsafe.ps1')) 'Remove-Item x'
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessRequired: Unsafe.ps1; *'
    }

    It 'rejects malformed frozen legacy entries and reviewed exceptions' -ForEach @(
        @{Name='absolute legacy path';Policy='{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":["/outside.ps1"]}';ExpectedError='ScriptShouldProcessLegacyPathInvalid'}
        @{Name='invalid legacy extension';Policy='{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":["tools/file.txt"]}';ExpectedError='ScriptShouldProcessLegacyPathInvalid'}
        @{Name='bad exception hash';Policy='{"SchemaVersion":1,"LegacyPaths":[],"ReadOnlyExceptions":[{"Path":"scripts/Read.ps1","SHA256":"bad","Reason":"A sufficiently long reason for a read only exception."}]}';ExpectedError='ScriptShouldProcessExceptionInvalid'}
        @{Name='short exception reason';Policy='{"SchemaVersion":1,"LegacyPaths":[],"ReadOnlyExceptions":[{"Path":"scripts/Read.ps1","SHA256":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","Reason":"short"}]}';ExpectedError='ScriptShouldProcessExceptionInvalid'}
    ) {
        $root=[IO.Path]::Combine($TestDrive,('bad-policy-'+[guid]::NewGuid().ToString('N')))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) $Policy
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage $ExpectedError
    }

    It 'accepts a content-bound read-only exception only when its hash matches' {
        $root=[IO.Path]::Combine($TestDrive,'exception-policy')
        $source='Get-Content fixture.txt'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Read.ps1')) $source
        $hash=(Get-FileHash -LiteralPath ([IO.Path]::Combine($root,'scripts','Read.ps1')) -Algorithm SHA256).Hash
        $policy=@{SchemaVersion=1;LegacyPaths=@();ReadOnlyExceptions=@(@{Path='scripts/Read.ps1';SHA256=$hash;Reason='123456789012345678901234567890'})}
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) ($policy|ConvertTo-Json -Depth 4 -Compress)
        (Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root).ReviewedReadOnly|Should -Be 1
        [IO.File]::WriteAllText([IO.Path]::Combine($root,'scripts','Read.ps1'),'Write-Output changed',[Text.UTF8Encoding]::new($false))
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessExceptionStale: scripts/Read.ps1'
        Mock Get-FileHash -ModuleName ScriptShouldProcess { [pscustomobject]@{Hash=$hash.ToLowerInvariant()} }
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessExceptionStale: scripts/Read.ps1'
    }

    It 'rejects missing policy, unsupported schema, duplicate legacy entries and duplicate exceptions' {
        $missing=[IO.Path]::Combine($TestDrive,'policy-missing')
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $missing}|Should -Throw -ExpectedMessage 'ScriptShouldProcessPolicyMissing'
        $root=[IO.Path]::Combine($TestDrive,'policy-invalid')
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":2,"LegacyPaths":[],"ReadOnlyExceptions":[]}'
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessPolicyInvalid'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"LegacyPaths":["scripts/Old.ps1","scripts/Old.ps1"],"ReadOnlyExceptions":[]}'
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessLegacyPathInvalid'
        $exception=@{Path='scripts/Read.ps1';SHA256=('A'*64);Reason='A sufficiently long reason for a read only exception.'}
        $policy=@{SchemaVersion=1;LegacyPaths=@();ReadOnlyExceptions=@($exception,$exception)}
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) ($policy|ConvertTo-Json -Depth 4 -Compress)
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessExceptionInvalid'
    }

    It 'counts legacy entries, declarative libraries and guarded scripts while ignoring non-source files' {
        $root=[IO.Path]::Combine($TestDrive,'policy-counts')
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":["scripts/Legacy.ps1"]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Legacy.ps1')) 'Write-Output legacy'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Invoke-Guard.ps1')) "[CmdletBinding(SupportsShouldProcess)]param()`nif(!`$PSCmdlet.ShouldProcess('x','write')){return}"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Library.psm1')) 'function Get-Fixture { }'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'test','scripts','unit','Fixture.Tests.ps1')) 'Describe fixture { It works { } }'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','readme.txt')) 'ignored'
        $result=Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root
        $result.Guarded|Should -Be 1
        $result.Libraries|Should -Be 1
        $result.TestContainers|Should -Be 1
        $result.LegacyUnqualified|Should -Be 1
        $result.Check|Should -BeExactly 'ScriptShouldProcess'
    }

    It 'walks nested source folders while pruning generated folders and unrelated lib folders' {
        $root=[IO.Path]::Combine($TestDrive,'policy-walk')
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":[]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'nested','Invoke-Guard.ps1')) "[CmdletBinding(SupportsShouldProcess)]param()`nif(!`$PSCmdlet.ShouldProcess('x','write')){return}"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'directory.ps1','nested','Invoke-Guard.ps1')) "[CmdletBinding(SupportsShouldProcess)]param()`nif(!`$PSCmdlet.ShouldProcess('x','write')){return}"
        foreach($folder in @('.git','bin','obj','artifacts','.profilers','.cache','.vs')){
            $null=New-QuietTestFile ([IO.Path]::Combine($root,$folder,'ignored.ps1')) 'Write-Output ignored'
        }
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'other','lib','ignored.ps1')) 'Write-Output ignored'
        $result=Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root
        $result.Guarded|Should -Be 2
    }

    It 'rejects misplaced script modules and reparse points' {
        $root=[IO.Path]::Combine($TestDrive,'policy-links')
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":[]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Outside.psm1')) 'function Get-Fixture { }'
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptLibraryLocationRequired: scripts/Outside.psm1; place dependent script modules under scripts/lib/.'
        Remove-Item -LiteralPath ([IO.Path]::Combine($root,'scripts','Outside.psm1'))
        $link=[IO.Path]::Combine($root,'scripts','linked.ps1')
        try {
            New-Item -ItemType SymbolicLink -Path $link -Target ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) -ErrorAction Stop|Out-Null
        } catch {
            Set-ItResult -Skipped -Because 'The host does not permit symbolic link fixtures.'
            return
        }
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptSafetyLinkRejected'
    }

    It 'rejects a linked directory inside the scan' {
        $root=[IO.Path]::Combine($TestDrive,'policy-linked-directory')
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":[]}'
        $target=[IO.Path]::Combine($root,'build','target-directory')
        $null=New-QuietTestFile ([IO.Path]::Combine($target,'Guarded.ps1')) "[CmdletBinding(SupportsShouldProcess)]param()`n`$PSCmdlet.ShouldProcess('x','write')"
        $link=[IO.Path]::Combine($root,'scripts','linked-directory')
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'scripts'))
        try {
            if($IsWindows){New-Item -ItemType Junction -Path $link -Target $target -ErrorAction Stop|Out-Null}
            else{New-Item -ItemType SymbolicLink -Path $link -Target $target -ErrorAction Stop|Out-Null}
        } catch {
            Set-ItResult -Skipped -Because 'The host does not permit directory link fixtures.'
            return
        }
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptSafetyLinkRejected'
    }

    It 'rejects a scripts/lib module whose top level has an effect' {
        $root=[IO.Path]::Combine($TestDrive,'policy-library-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":[]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Unsafe.psm1')) 'Set-Content forbidden unsafe'
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessRequired: scripts/lib/Unsafe.psm1*'
    }

    It 'rejects unguarded sources inside the scan and accepts a test container only below test/scripts' {
        $root=[IO.Path]::Combine($TestDrive,'policy-boundaries')
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','script-shouldprocess.json')) '{"SchemaVersion":1,"ReadOnlyExceptions":[],"LegacyPaths":[]}'
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Unsafe.ps1')) 'Write-Output unsafe'
        {Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'ScriptShouldProcessRequired: scripts/Unsafe.ps1*'
        Remove-Item -LiteralPath ([IO.Path]::Combine($root,'scripts','Unsafe.ps1'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'test','scripts','unit','Nested.Tests.ps1')) 'BeforeDiscovery { }; Describe fixture { It works { } }'
        (Test-QuietScriptShouldProcessPolicy -WorkspaceRoot $root).TestContainers|Should -Be 1
    }
}
