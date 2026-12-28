#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeDiscovery {
    # The -ForEach data is built during discovery, before BeforeAll runs.
    $strict="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$value=1`nWrite-Output `$value`n"
}

BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'PowerShellStrictness'
    $script:seed=Get-QuietTestSeed
    $script:latest=[version]'7.7.0'
    $script:header="#requires -Version 7.7`nSet-StrictMode -Version Latest`n"
    # Two statements after the declaration, so that the first statement is never also the last one.
    $script:strict=$script:header+"`$value=1`nWrite-Output `$value`n"
    $script:lax="`$value=1`n"
    # A workspace with src and the host lock; each switch removes one of them.
    $script:newWorkspace={
        param([switch]$WithoutLock,[switch]$WithoutSrc)
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($root)
        if(!$WithoutSrc){[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'src'))}
        if(!$WithoutLock){$null=New-QuietTestFile ([IO.Path]::Combine($root,'build','powershell-hosts.lock.json')) '{"SchemaVersion":1,"StableVersion":"7.7.0","Hosts":[]}'}
        $root
    }
    # Path and violations of every result, one line each.
    $script:describe={
        param([object[]]$Results)
        @($Results|ForEach-Object {$_.Path+' = '+($_.Violations -join ',')}) -join "`n"
    }
    $script:fragments=@(
        @{Text='$value=1'}
        @{Text="Write-Output 'x'"}
        @{Text='function Get-A { param($p) $p }'}
        @{Text='filter Get-B { $_ }'}
        @{Text='if($true){ 1 }'}
        @{Text='# a comment'}
        @{Text='<# a block comment #>'}
        @{Text='"$env:PATH é"'}
        @{Text='class C { [int]$x }'}
        @{Text='& { Set-StrictMode -Version Latest }'}
        @{Text='function Get-D { [CmdletBinding()]param([ValidateScript({ Test-Thing $_ })]$x) dynamicparam { New-Thing $PSBoundParameters } end { $x } }'}
    )
}

Describe 'Get-QuietPowerShellLatestVersion' {
    It 'returns the stable version that the lock pins' {
        $version=Get-QuietPowerShellLatestVersion -WorkspaceRoot (& $newWorkspace)
        $version|Should -BeOfType [version]
        $version|Should -Be ([version]'7.7.0')
    }

    It 'requires the lock' {
        {Get-QuietPowerShellLatestVersion -WorkspaceRoot (& $newWorkspace -WithoutLock)}|Should -Throw -ExpectedMessage 'PowerShellStrictnessLockMissing'
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='invalid JSON';Json='{';Expected='content'}
        @{Case='an empty file';Json='';Expected='content'}
        @{Case='a JSON array';Json='[1]';Expected='content'}
        @{Case='a JSON string';Json='"7.7.0"';Expected='content'}
        @{Case='no SchemaVersion';Json='{"StableVersion":"7.7.0"}';Expected='SchemaVersion'}
        @{Case='SchemaVersion 2';Json='{"SchemaVersion":2,"StableVersion":"7.7.0"}';Expected='SchemaVersion'}
        @{Case='SchemaVersion 0';Json='{"SchemaVersion":0,"StableVersion":"7.7.0"}';Expected='SchemaVersion'}
        @{Case='a string SchemaVersion';Json='{"SchemaVersion":"1","StableVersion":"7.7.0"}';Expected='SchemaVersion'}
        @{Case='a fractional SchemaVersion';Json='{"SchemaVersion":1.0,"StableVersion":"7.7.0"}';Expected='SchemaVersion'}
        @{Case='no StableVersion';Json='{"SchemaVersion":1}';Expected='StableVersion'}
        @{Case='a two-part StableVersion';Json='{"SchemaVersion":1,"StableVersion":"7.7"}';Expected='StableVersion'}
        @{Case='a preview StableVersion';Json='{"SchemaVersion":1,"StableVersion":"7.8.0-preview.1"}';Expected='StableVersion'}
        @{Case='a StableVersion with a trailing newline';Json='{"SchemaVersion":1,"StableVersion":"7.7.0\n"}';Expected='StableVersion'}
        @{Case='a five-digit component';Json='{"SchemaVersion":1,"StableVersion":"12345.0.0"}';Expected='StableVersion'}
        @{Case='a numeric StableVersion';Json='{"SchemaVersion":1,"StableVersion":7}';Expected='StableVersion'}
        @{Case='an array StableVersion';Json='{"SchemaVersion":1,"StableVersion":["7.7.0"]}';Expected='StableVersion'}
    ) {
        $root=& $newWorkspace
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','powershell-hosts.lock.json')) $Json
        $message=try{Get-QuietPowerShellLatestVersion -WorkspaceRoot $root;'no error'}catch{$_.Exception.Message}
        $message|Should -BeExactly ('PowerShellStrictnessLockInvalid: '+$Expected)
    }

    It 'rejects a lock that is not UTF-8' {
        $root=& $newWorkspace
        [IO.File]::WriteAllBytes([IO.Path]::Combine($root,'build','powershell-hosts.lock.json'),[byte[]](0x7B,0xC3,0x28,0x7D))
        {Get-QuietPowerShellLatestVersion -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'PowerShellStrictnessLockInvalid: content'
    }
}

Describe 'Get-QuietPowerShellSourceStrictness' {
    It 'accepts <Case>' -ForEach @(
        @{Case='the header before the statements';Text=$strict}
        @{Case='the full latest version';Text="#requires -Version 7.7.0`nSet-StrictMode -Version Latest`n`$a=1`n`$b=2"}
        @{Case='another requirement after the declaration';Text="#requires -Version 7.7`nSet-StrictMode -Version Latest`n#requires -PSEdition Core`n`$a=1`n`$b=2"}
        @{Case='functions after the declaration';Text="#requires -Version 7.7`nSet-StrictMode -Version Latest`nfunction Get-A { 1 }`nExport-ModuleMember -Function Get-A"}
        @{Case='CRLF line breaks';Text="#requires -Version 7.7`r`nSet-StrictMode -Version Latest`r`n`$a=1`r`n"}
        @{Case='a param block before the declaration';Text="#requires -Version 7.7`nparam([string]`$Path)`nSet-StrictMode -Version Latest`n`$a=1`n`$b=2"}
        @{Case='help, attributes and a param block before the declaration';Text="#requires -Version 7.7`n<#`n.SYNOPSIS`nx`n#>`n[CmdletBinding()]`nparam()`n`nSet-StrictMode -Version Latest`n`$a=1"}
        @{Case='a using statement before the declaration';Text="#requires -Version 7.7`nusing namespace System.IO`nSet-StrictMode -Version Latest`n`$a=1"}
        @{Case='a comment after the declaration';Text="#requires -Version 7.7`nSet-StrictMode -Version Latest # strict`n`$a=1`n`$b=2"}
        @{Case='a repeated declaration';Text="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`nSet-StrictMode -Version Latest`n`$b=2"}
        @{Case='a nested canonical declaration';Text="#requires -Version 7.7`nSet-StrictMode -Version Latest`n& { Set-StrictMode -Version Latest; 1 }`n`$b=2"}
        @{Case='the declaration in a begin block';Text="#requires -Version 7.7`nbegin{Set-StrictMode -Version Latest`n`$a=1}`nend{`$b=2}"}
    ) {
        $result=Get-QuietPowerShellSourceStrictness -Text $Text -LatestVersion $latest
        ($result -is [string[]])|Should -BeTrue
        $result.Count|Should -Be 0
    }

    It 'reports <Case>' -ForEach @(
        @{Case='an empty source';Text='';Expected=@('RequiresVersionMissing','StrictModeMissing')}
        @{Case='no requirement';Text="Set-StrictMode -Version Latest`n`$a=1";Expected=@('RequiresVersionMissing','StrictModeLate')}
        @{Case='a requirement on the second line';Text="# Objective: x`n#requires -Version 7.7`nSet-StrictMode -Version Latest";Expected=@('RequiresLineMisplaced','StrictModeLate')}
        @{Case='a requirement after a leading space';Text=" #requires -Version 7.7`nSet-StrictMode -Version Latest";Expected=@('RequiresLineMisplaced')}
        @{Case='a capitalized requirement';Text="#Requires -Version 7.7`nSet-StrictMode -Version Latest";Expected=@('RequiresLineMisplaced')}
        @{Case='a short requirement';Text="#requires -v 7.7`nSet-StrictMode -Version Latest";Expected=@('RequiresLineMisplaced')}
        @{Case='a requirement with another one on its line';Text="#requires -Version 7.7 -PSEdition Core`nSet-StrictMode -Version Latest";Expected=@('RequiresLineMisplaced')}
        @{Case='a requirement with a trailing space';Text="#requires -Version 7.7 `nSet-StrictMode -Version Latest";Expected=@('RequiresLineMisplaced')}
        @{Case='a four-part requirement, which is newer than the three-part latest';Text="#requires -Version 7.7.0.0`nSet-StrictMode -Version Latest";Expected=@('RequiresVersionAhead 7.7.0.0 > 7.7.0','RequiresLineMisplaced')}
        @{Case='a requirement spelled with two spaces';Text="#requires  -Version 7.7`nSet-StrictMode -Version Latest";Expected=@('RequiresLineMisplaced')}
        @{Case='functions before the declaration';Text="#requires -Version 7.7`nfunction Get-A { 1 }`nSet-StrictMode -Version Latest`n`$a=1";Expected=@('StrictModeLate')}
        @{Case='a declaration that ends a module';Text="#requires -Version 7.7`nfunction Get-A { 1 }`nSet-StrictMode -Version Latest`nExport-ModuleMember -Function Get-A";Expected=@('StrictModeLate')}
        @{Case='a blank line before the declaration';Text="#requires -Version 7.7`n`nSet-StrictMode -Version Latest";Expected=@('StrictModeLate')}
        @{Case='a comment line before the declaration';Text="#requires -Version 7.7`n#ScriptsImpact: AllScripts`nSet-StrictMode -Version Latest";Expected=@('StrictModeLate')}
        @{Case='an indented declaration on the second line';Text="#requires -Version 7.7`n  Set-StrictMode -Version Latest";Expected=@('StrictModeLate')}
        @{Case='a function between the param block and the declaration';Text="#requires -Version 7.7`nparam()`nfunction Get-A { 1 }`nSet-StrictMode -Version Latest";Expected=@('StrictModeLate')}
        @{Case='a module requirement only';Text="#requires -Modules Pester`nSet-StrictMode -Version Latest";Expected=@('RequiresVersionMissing')}
        @{Case='an older minor version';Text="#requires -Version 7.6`nSet-StrictMode -Version Latest";Expected=@('RequiresVersionOutdated 7.6 < 7.7')}
        @{Case='an older patch of an older minor version';Text="#requires -Version 7.6.99`nSet-StrictMode -Version Latest";Expected=@('RequiresVersionOutdated 7.6.99 < 7.7')}
        @{Case='an older major version';Text="#requires -Version 6.2`nSet-StrictMode -Version Latest";Expected=@('RequiresVersionOutdated 6.2 < 7.7')}
        @{Case='a patch beyond the latest';Text="#requires -Version 7.7.1`nSet-StrictMode -Version Latest";Expected=@('RequiresVersionAhead 7.7.1 > 7.7.0')}
        @{Case='a minor version beyond the latest';Text="#requires -Version 7.8`nSet-StrictMode -Version Latest";Expected=@('RequiresVersionAhead 7.8 > 7.7.0')}
        @{Case='a major version beyond the latest';Text="#requires -Version 8.0`nSet-StrictMode -Version Latest";Expected=@('RequiresVersionAhead 8.0 > 7.7.0')}
        @{Case='no declaration';Text="#requires -Version 7.7`n`$a=1";Expected=@('StrictModeMissing')}
        @{Case='a declaration after an assignment';Text="#requires -Version 7.7`n`$ErrorActionPreference='Stop'`nSet-StrictMode -Version Latest";Expected=@('StrictModeLate')}
        @{Case='a declaration after an import';Text="#requires -Version 7.7`nImport-Module ./Other.psm1 -ErrorAction Stop`nSet-StrictMode -Version Latest";Expected=@('StrictModeLate')}
        @{Case='a declaration inside a function only';Text="#requires -Version 7.7`nfunction Get-A { Set-StrictMode -Version Latest }";Expected=@('StrictModeMissing')}
        @{Case='a declaration inside a condition only';Text="#requires -Version 7.7`nif(`$true){Set-StrictMode -Version Latest}";Expected=@('StrictModeMissing')}
        @{Case='a piped declaration';Text="#requires -Version 7.7`nSet-StrictMode -Version Latest | Out-Null";Expected=@('StrictModeMissing')}
        @{Case='a lowercase declaration';Text="#requires -Version 7.7`nset-strictmode -version latest";Expected=@('StrictModeMissing','StrictModeOverridden line 2')}
        @{Case='a colon declaration';Text="#requires -Version 7.7`nSet-StrictMode -Version:Latest";Expected=@('StrictModeMissing','StrictModeOverridden line 2')}
        @{Case='an older strict mode';Text="#requires -Version 7.7`nSet-StrictMode -Version 3.0";Expected=@('StrictModeMissing','StrictModeOverridden line 2')}
        @{Case='strict mode turned off in a function';Text=$strict+"function Get-A {`n    Set-StrictMode -Off`n}";Expected=@('StrictModeOverridden line 6')}
        @{Case='strict mode turned off in a script block';Text=$strict+'& { Set-StrictMode -Off }';Expected=@('StrictModeOverridden line 5')}
        @{Case='a module-qualified override';Text=$strict+'Microsoft.PowerShell.Core\Set-StrictMode -Off';Expected=@('StrictModeOverridden line 5')}
        @{Case='every violation at once';Text="#requires -Version 7.6`n`$a=1`nSet-StrictMode -Version Latest`nSet-StrictMode -Off";Expected=@('RequiresVersionOutdated 7.6 < 7.7','StrictModeLate','StrictModeOverridden line 4')}
        @{Case='invalid syntax';Text='if (';Expected=@('SyntaxInvalid')}
        @{Case='invalid syntax only, whatever else is wrong';Text="#requires -Version 7.6`nfunction {";Expected=@('SyntaxInvalid')}
    ) {
        $result=Get-QuietPowerShellSourceStrictness -Text $Text -LatestVersion $latest
        ($result -is [string[]])|Should -BeTrue
        ($result -join '|')|Should -BeExactly ($Expected -join '|')
    }

    It 'accepts an entry point that <Case>' -ForEach @(
        @{Case='stops on errors after the declaration';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n`$a=1"}
        @{Case='stops on errors in double quotes';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference=`"Stop`""}
        @{Case='stops on errors with spaces and in lowercase';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$erroractionpreference = 'stop'"}
        @{Case='stops on errors with the ActionPreference value';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference=[Management.Automation.ActionPreference]::Stop"}
        @{Case='stops on errors with the full ActionPreference name';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference=[System.Management.Automation.ActionPreference]::Stop"}
        @{Case='stops on errors after a guard';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`nif(`$x){return}`n`$ErrorActionPreference='Stop'"}
        @{Case='stops on errors in its begin block';Text="#requires -Version 7.7`nparam()`nbegin{Set-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'}`nend{`$a=1}"}
        @{Case='has no param block, as a dot-sourced part';Text=$strict}
    ) {
        $result=Get-QuietPowerShellSourceStrictness -Text $Text -LatestVersion $latest -EntryPoint
        ($result -is [string[]])|Should -BeTrue
        $result.Count|Should -Be 0
    }

    It 'reports an entry point that <Case>' -ForEach @(
        @{Case='never sets the error preference';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$a=1"}
        @{Case='continues on errors';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Continue'"}
        @{Case='stops on errors in a function only';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`nfunction Get-A { `$ErrorActionPreference='Stop' }"}
        @{Case='stops on errors in a condition only';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`nif(`$x){`$ErrorActionPreference='Stop'}"}
        @{Case='stops on errors in another scope';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$global:ErrorActionPreference='Stop'"}
        @{Case='stops on errors with a computed value';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'+''"}
    ) {
        $result=Get-QuietPowerShellSourceStrictness -Text $Text -LatestVersion $latest -EntryPoint
        ($result -join '|')|Should -BeExactly 'ErrorActionNotStopped'
        (Get-QuietPowerShellSourceStrictness -Text $Text -LatestVersion $latest).Count|Should -Be 0 -Because 'a module or a Pester file is no entry point'
    }

    It 'reports a member name passed to ForEach-Object through <Case>' -ForEach @(
        @{Case='ForEach-Object';Command='$x|ForEach-Object Name'}
        @{Case='the % alias';Command='$x|% Name'}
        @{Case='the foreach alias';Command='$x|foreach Name'}
        @{Case='the module-qualified name';Command='$x|Microsoft.PowerShell.Core\ForEach-Object Name'}
        @{Case='an explicit -MemberName';Command='$x|ForEach-Object -MemberName Name'}
        @{Case='a shortened parameter with a colon';Command='$x|ForEach-Object -M:Name'}
        @{Case='a quoted name';Command="`$x|ForEach-Object 'Some Name'"}
        @{Case='a method with arguments';Command='$x|ForEach-Object Substring 0 3'}
        @{Case='a wildcard';Command='$x|ForEach-Object Na*'}
        @{Case='a name in a variable';Command='$x|ForEach-Object -MemberName $name'}
        @{Case='a method with an argument written like a parameter, twice';Command='$x|ForEach-Object Replace -X -X'}
        @{Case='an unknown parameter written twice, which cannot be bound';Command='$x|ForEach-Object -Off -Off'}
    ) {
        $result=Get-QuietPowerShellSourceStrictness -Text ($strict+$Command) -LatestVersion $latest
        ($result -join '|')|Should -BeExactly 'MemberForEach line 5'
    }

    It 'judges the calls around one that cannot be bound' {
        $text=$strict+'$x|ForEach-Object Name'+"`n"+'$x|ForEach-Object Replace -X -X'+"`n"+'$x|ForEach-Object {$_.Name}'+"`n"+'$x|ForEach-Object Name'
        ((Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest) -join '|')|Should -BeExactly 'MemberForEach line 5|MemberForEach line 6|MemberForEach line 8'
    }

    It 'accepts a script block passed to ForEach-Object through <Case>' -ForEach @(
        @{Case='a positional block';Command='$x|ForEach-Object {$_.Name}'}
        @{Case='the % alias';Command='$x|% {$_}'}
        @{Case='-Process';Command='$x|ForEach-Object -Process {$_}'}
        @{Case='-Begin, -Process and -End';Command='$x|ForEach-Object -Begin {1} -Process {$_} -End {2}'}
        @{Case='remaining scripts';Command='$x|ForEach-Object {1} {2} {3}'}
        @{Case='-Parallel';Command='$x|ForEach-Object -Parallel {$_} -ThrottleLimit 2'}
        @{Case='a block in a variable';Command='$x|ForEach-Object $block'}
        @{Case='a foreach statement';Command='foreach($item in $x){$item.Name}'}
    ) {
        (Get-QuietPowerShellSourceStrictness -Text ($strict+$Command) -LatestVersion $latest).Count|Should -Be 0
    }

    It 'leaves alone a command of another name that binds MemberName' {
        $text=$strict+'Update-TypeData -TypeName T -MemberName Name -MemberType NoteProperty -Value 1'
        (Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest).Count|Should -Be 0
        (ConvertTo-QuietStrictPowerShellSource -Text $text -LatestVersion $latest).Text|Should -BeExactly $text
    }

    It 'reports every member ForEach-Object at any depth, in source order, after the error preference' {
        $text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`nfunction Get-A {`n    `$x|% A|% {`$_}`n}`n`$y|ForEach-Object B`nSet-StrictMode -Off"
        ((Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest -EntryPoint) -join '|')|Should -BeExactly 'StrictModeOverridden line 8|ErrorActionNotStopped|MemberForEach line 5|MemberForEach line 7'
    }

    It 'accepts a block that PowerShell calls and that delegates with <Case>' -ForEach @(
        @{Case='a bare call';Body='Test-Thing'}
        @{Case='what the block receives';Body='Test-Thing $_ $wordToComplete -Bound $PSBoundParameters'}
        @{Case='a param block';Body='param([string]$word,$rest) Test-Thing -Word $word $rest'}
        @{Case='a comment';Body="# why`n Test-Thing"}
        @{Case='constants, a list and a switch';Body="Test-Thing 'a',2 -Name x -Force -Confirm:`$false"}
        @{Case='a type';Body='Test-Thing ([string])'}
        @{Case='splatted parameters';Body='Test-Thing @PSBoundParameters'}
        @{Case='a computed path';Body='Test-Thing ([IO.Path]::GetDirectoryName($PSScriptRoot))'}
        @{Case='a path computed with the full type name';Body="Test-Thing ([System.IO.Path]::Combine(`$PSScriptRoot,'x'))"}
        @{Case='a module-qualified function in lowercase';Body='my.module\test-thing2'}
    ) {
        foreach($text in @("function Get-A { param([ValidateScript({ $Body })]`$x) `$x }","function Get-A { [CmdletBinding()]param() dynamicparam { $($Body -replace '\Aparam\(.*?\) ','') `n} end { 1 } }")){
            ((Get-QuietPowerShellSourceStrictness -Text ($strict+$text) -LatestVersion $latest) -join '|')|Should -BeExactly '' -Because $text
        }
    }

    It 'reports a block that PowerShell calls and that holds <Case>' -ForEach @(
        @{Case='nothing';Body=''}
        @{Case='an expression';Body='$true'}
        @{Case='a member access';Body='$_.IsPresent'}
        @{Case='a call in parentheses';Body='(Test-Thing)'}
        @{Case='a piped call';Body='Test-Thing|Out-Null'}
        @{Case='two calls';Body='Test-Thing;Test-Other'}
        @{Case='two chained calls';Body='Test-Thing && Test-Other'}
        @{Case='an assignment';Body='$x=Test-Thing'}
        @{Case='a returned call';Body='return Test-Thing'}
        @{Case='a condition';Body='if($x){Test-Thing}'}
        @{Case='a trap';Body='trap{1} Test-Thing'}
        @{Case='a redirection';Body='Test-Thing >x'}
        @{Case='an import before the call, which a function does not need';Body='Import-Module x;Test-Thing'}
        @{Case='an import only';Body='Import-Module x'}
        @{Case='a module-qualified import only';Body='Microsoft.PowerShell.Core\Import-Module x'}
        @{Case='a command without a verb';Body='thing $_'}
        @{Case='a script';Body='./Test-Thing.ps1'}
        @{Case='a command in a variable';Body='& $x'}
        @{Case='a call that takes a comparison';Body='Test-Thing ($_ -eq 1)'}
        @{Case='a call that takes a fallback';Body='Test-Thing ($a ?? 1)'}
        @{Case='a call that takes a negation';Body='Test-Thing (!$_)'}
        @{Case='a call that takes a cast';Body='Test-Thing ([string]$_)'}
        @{Case='a call that takes a member';Body='Test-Thing $_.Name'}
        @{Case='a call that takes an item';Body="Test-Thing `$bound['Name']"}
        @{Case='a call that takes the result of another';Body='Test-Thing (Get-Thing)'}
        @{Case='a call that takes a static member of another type';Body='Test-Thing ([Math]::Max(1,2))'}
        @{Case='a call that takes a static member of a type whose name holds IO.Path';Body='Test-Thing ([My.IO.Path]::Get($_))'}
        @{Case='a call that takes a member of a path';Body='Test-Thing ([IO.Path]::GetFileName($_).Length)'}
        @{Case='a call that takes an expandable string';Body='Test-Thing "$_"'}
        @{Case='a call that takes a subexpression';Body='Test-Thing $(1)'}
        @{Case='a call that takes an array expression';Body='Test-Thing @(1)'}
        @{Case='a call that takes a hashtable';Body='Test-Thing @{a=1}'}
        @{Case='a call that takes a script block';Body='Test-Thing {1}'}
    ) {
        foreach($text in @("function Get-A { param([ValidateScript({ $Body })]`$x) `$x }","function Get-A { [CmdletBinding()]param() dynamicparam { $Body } end { 1 } }")){
            ((Get-QuietPowerShellSourceStrictness -Text ($strict+$text) -LatestVersion $latest) -join '|')|Should -BeExactly 'InlineBlock line 5' -Because $text
        }
    }

    It 'inspects the block of <Case>' -ForEach @(
        @{Case='[ArgumentCompleter()]';Text='function Get-A { param([ArgumentCompleter({ 1 })]$x) $x }'}
        @{Case='an attribute named in full';Text='function Get-A { param([Management.Automation.ValidateScriptAttribute({ 1 })]$x) $x }'}
        @{Case='a lowercase attribute';Text='function Get-A { param([validatescript({ 1 })]$x) $x }'}
        @{Case='an attribute with a message';Text="function Get-A { param([ValidateScript({ 1 },ErrorMessage='x')]`$x) `$x }"}
        @{Case='Register-ArgumentCompleter';Text='Register-ArgumentCompleter -CommandName Get-A -ParameterName x -ScriptBlock { 1 }'}
        @{Case='a module-qualified Register-ArgumentCompleter';Text='Microsoft.PowerShell.Core\Register-ArgumentCompleter -Native -CommandName a -ScriptBlock { 1 }'}
        @{Case='a completer once, whatever it nests';Text='Register-ArgumentCompleter -CommandName Get-A -ParameterName x -ScriptBlock { Test-Thing { 1 } }'}
    ) {
        ((Get-QuietPowerShellSourceStrictness -Text ($strict+$Text) -LatestVersion $latest) -join '|')|Should -BeExactly 'InlineBlock line 5'
    }

    It 'leaves alone the block of <Case>' -ForEach @(
        @{Case='a delegating Register-ArgumentCompleter';Text='Register-ArgumentCompleter -CommandName Get-A -ParameterName x -ScriptBlock { param($a) Test-Thing $a }'}
        @{Case='a completer class';Text='function Get-A { param([ArgumentCompleter([MyCompleter])]$x) $x }'}
        @{Case='a completer in a variable';Text='Register-ArgumentCompleter -CommandName Get-A -ParameterName x -ScriptBlock $block'}
        @{Case='another attribute';Text='function Get-A { param([MyValidateScript({ 1 })]$x) $x }'}
        @{Case='another command';Text='Invoke-Register-ArgumentCompleter { 1 }'}
        @{Case='the begin, process and end of a function';Text='function Get-A { [CmdletBinding()]param() begin { 1 } process { 2 } end { 3 } }'}
    ) {
        (Get-QuietPowerShellSourceStrictness -Text ($strict+$Text) -LatestVersion $latest).Count|Should -Be 0
    }

    It 'accepts an entry point block that imports a library and delegates with <Case>' -ForEach @(
        @{Case='a semicolon';Body='Import-Module x; Test-Thing $_'}
        @{Case='two lines';Body="`n    Import-Module ([IO.Path]::Combine(`$PSScriptRoot,'lib/X.psm1')) -DisableNameChecking -ErrorAction Stop`n    Test-Thing -Root ([IO.Path]::GetDirectoryName(`$PSScriptRoot)) -Bound `$PSBoundParameters`n"}
        @{Case='a module-qualified import';Body='Microsoft.PowerShell.Core\Import-Module x; Test-Thing'}
    ) {
        foreach($text in @("#requires -Version 7.7`nparam([ValidateScript({ $Body })]`$x)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n`$x","#requires -Version 7.7`n[CmdletBinding()]param() dynamicparam { $Body }`nend { Set-StrictMode -Version Latest`n`$ErrorActionPreference='Stop' }")){
            ((Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest -EntryPoint) -join '|')|Should -BeExactly '' -Because $text
            ((Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest) -join '|')|Should -BeExactly 'InlineBlock line 2' -Because 'a module or a Pester file is no entry point'
        }
    }

    It 'reports an entry point block that holds <Case>' -ForEach @(
        @{Case='a call without the import of its library';Body='Test-Thing $_'}
        @{Case='the import after the call';Body='Test-Thing;Import-Module x'}
        @{Case='an import only';Body='Import-Module x'}
        @{Case='two imports';Body='Import-Module x;Import-Module y'}
        @{Case='two calls';Body='Test-Thing;Test-Other'}
        @{Case='two calls after the import';Body='Import-Module x;Test-Thing;Test-Other'}
        @{Case='code after the import';Body='Import-Module x;Test-Thing $_.Name'}
        @{Case='code before the import';Body='$x=1;Import-Module x;Test-Thing'}
        @{Case='an import piped to the call';Body='Import-Module x|Test-Thing'}
        @{Case='an import that takes a call';Body='Import-Module (Get-Thing)'}
    ) {
        $text="#requires -Version 7.7`nparam([ValidateScript({ $Body })]`$x)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n`$x"
        ((Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest -EntryPoint) -join '|')|Should -BeExactly 'InlineBlock line 2'
    }

    It 'asks no import of a function in an entry point, nor of a part that another source dot-sources' {
        $function="function Get-A { param([ValidateScript({ <body> })]`$x) `$x }"
        $entry="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n"
        $register='Register-ArgumentCompleter -CommandName Get-A -ParameterName x -ScriptBlock { <body> }'
        foreach($text in @($entry+$function;$strict+$register)){
            (Get-QuietPowerShellSourceStrictness -Text $text.Replace('<body>','Test-Thing') -LatestVersion $latest -EntryPoint).Count|Should -Be 0 -Because $text
            ((Get-QuietPowerShellSourceStrictness -Text $text.Replace('<body>','Import-Module x;Test-Thing') -LatestVersion $latest -EntryPoint) -join '|')|Should -BeExactly 'InlineBlock line 5' -Because $text
        }
    }

    It 'reports every inline block in source order, after the member names' {
        $text=$strict+"function Get-A {`n    param([ValidateScript({1})]`$x,[ArgumentCompleter({2})]`$y)`n    dynamicparam {3}`n    end { `$x|% Name }`n}`nRegister-ArgumentCompleter -CommandName a -ScriptBlock {4}"
        ((Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest) -join '|')|Should -BeExactly 'MemberForEach line 8|InlineBlock line 6|InlineBlock line 6|InlineBlock line 7|InlineBlock line 10'
        (ConvertTo-QuietStrictPowerShellSource -Text ($strict+'function Get-A { param([ValidateScript({1})]$x) $x }') -LatestVersion $latest).Changes.Count|Should -Be 0 -Because 'only a person can move the code'
    }

    It 'never executes the inspected source' {
        $marker=[IO.Path]::Combine($TestDrive,'executed-'+[guid]::NewGuid().ToString('N'))
        $null=Get-QuietPowerShellSourceStrictness -Text ($strict+"[IO.File]::WriteAllText('$marker','x')") -LatestVersion $latest
        [IO.File]::Exists($marker)|Should -BeFalse
    }

    It 'accepts any body behind the header, and reports a header that does not open the source' {
        $null=Invoke-QuietProperty -Name 'strictness-header' -Seed $seed -Count 200 -Generator {
            param($random)
            ,[object[]](Get-QuietShuffle -Random $random -Items (Get-QuietRandomSubset -Random $random -Items $fragments))
        } -Property {
            param($parts)
            $body=@($parts|ForEach-Object {$_.Text}) -join "`n"
            $headed=Get-QuietPowerShellSourceStrictness -Text ($header+$body) -LatestVersion $latest
            $bare=Get-QuietPowerShellSourceStrictness -Text $body -LatestVersion $latest
            $trailing=Get-QuietPowerShellSourceStrictness -Text ($body+"`n"+$header) -LatestVersion $latest
            ($headed -join '|') -ceq '' -and
            ($bare -join '|') -ceq 'RequiresVersionMissing|StrictModeMissing' -and
            ($trailing -join '|') -ceq 'RequiresLineMisplaced|StrictModeLate'
        }
    }

    It 'returns only documented violations for hostile text' {
        $pieces=@('#requires -Version 7.7',"`n#requires -Version 9.9`n",'#requires','Set-StrictMode',' -Version',' Latest',' -Off','{','}','(',')',"'",'"',"`n",' ','function F','<#','#>','$x','=','1','é',[string][char]0,'|',';','@(','begin','end','&','\','param()','ForEach-Object',' Name','%',' -MemberName','$ErrorActionPreference','''Stop''','dynamicparam','[ValidateScript({','})]','Register-ArgumentCompleter',' New-Thing ','Import-Module')
        $grammar='\A(?:SyntaxInvalid|RequiresVersionMissing|RequiresVersionOutdated \d+(?:\.\d+){1,3} < \d+\.\d+|RequiresVersionAhead \d+(?:\.\d+){1,3} > 7\.7\.0|RequiresLineMisplaced|StrictModeMissing|StrictModeLate|StrictModeOverridden line \d+|ErrorActionNotStopped|MemberForEach line \d+|InlineBlock line \d+)\z'
        $null=Invoke-QuietProperty -Name 'strictness-fuzz' -Seed $seed -Count 300 -Generator {
            param($random)
            -join @(1..$random.Next(1,30)|ForEach-Object {Get-QuietRandomItem -Random $random -Items $pieces})
        } -Property {
            param($text)
            $result=Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest
            $entry=Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest -EntryPoint
            ($result -is [string[]]) -and ($entry -is [string[]]) -and
            @(@($result)+@($entry)|Where-Object {$_ -cnotmatch $grammar}).Count -eq 0 -and
            ($result -cnotcontains 'SyntaxInvalid' -or $result.Count -eq 1) -and
            # Inline blocks come last. An entry point may have others: its blocks import a library.
            ((@($result)+@('')+@($entry)) -join '|') -cnotmatch 'InlineBlock line \d+\|[^|I]' -and
            # The entry point rule adds one other violation at most, before the ForEach-Object ones.
            (@($entry|Where-Object {$_ -cnotmatch '\AInlineBlock'}) -join '|') -ceq ((@($result|Where-Object {$_ -cnotmatch '\A(?:MemberForEach|InlineBlock)'})+@($entry|Where-Object {$_ -ceq 'ErrorActionNotStopped'})+@($result|Where-Object {$_ -cmatch '\AMemberForEach'})) -join '|')
        }
    }
}

Describe 'Get-QuietPowerShellStrictness' {
    BeforeEach {
        $root=& $newWorkspace
    }

    It 'returns one result per source, in ordinal path order, with forward slashes' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','B.ps1')) $strict
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','a.ps1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Thing.psm1')) $strict
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','M','src','M','M.psm1')) "Set-StrictMode -Version Latest`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','M','test','Upper.PS1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'README.md')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Data.psd1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Folder.ps1','Inner.ps1')) $strict
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest)|Should -BeExactly (@(
            'scripts/B.ps1 = '
            'scripts/Folder.ps1/Inner.ps1 = '
            'scripts/a.ps1 = RequiresVersionMissing,StrictModeMissing'
            'scripts/lib/Thing.psm1 = '
            'src/M/src/M/M.psm1 = RequiresVersionMissing,StrictModeLate'
            'src/M/test/Upper.PS1 = RequiresVersionMissing,StrictModeMissing'
        ) -join "`n")
    }

    It 'skips <Name> directories' -ForEach @(
        @{Name='.git'};@{Name='.cache'};@{Name='.claude_tmp'};@{Name='.tmp'};@{Name='.dotnet'};@{Name='.vs'};@{Name='.vagrant'};@{Name='.artifacts'}
        @{Name='artifacts'};@{Name='shards'};@{Name='bin'};@{Name='obj'};@{Name='node_modules'};@{Name='third_party'}
    ) {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','M',$Name,'Bad.ps1')) $lax
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest)|Should -BeExactly 'scripts/Good.ps1 = '
    }

    It 'skips the generated lib directories, and only those' {
        # A file system may ignore case, so no fixture holds two names that differ only by case.
        foreach($path in @('lib/Bad.ps1','src/M/src/M/lib/Bad.psm1','src/M/test/M.Tests/lib/Bad.ps1','test/scripts/other/lib/Bad.ps1')){
            $null=New-QuietTestFile ([IO.Path]::Combine($root,$path)) $lax
        }
        foreach($path in @('scripts/lib/A.psm1','src/Git/scripts/lib/B.psm1','test/scripts/unit/lib/C.Tests.ps1','test/scripts/integration/lib/D.Tests.ps1','src/N/src/N/LIB/E.ps1','src/N/BIN/F.ps1')){
            $null=New-QuietTestFile ([IO.Path]::Combine($root,$path)) $lax
        }
        @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest|ForEach-Object {$_.Path}) -join ','|Should -BeExactly (@(
            'scripts/lib/A.psm1','src/Git/scripts/lib/B.psm1','src/N/BIN/F.ps1','src/N/src/N/LIB/E.ps1','test/scripts/integration/lib/D.Tests.ps1','test/scripts/unit/lib/C.Tests.ps1'
        ) -join ',')
    }

    It 'skips a lib directory whose path differs from a versioned one only by case' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'Scripts','lib','Bad.psm1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','Good.ps1')) $strict
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest)|Should -BeExactly 'src/Good.ps1 = '
    }

    It 'reports a linked directory without following it' {
        $target=[IO.Path]::Combine($TestDrive,'target-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($target,'Bad.ps1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        $null=New-Item -ItemType $(if($IsWindows){'Junction'}else{'SymbolicLink'}) -Path ([IO.Path]::Combine($root,'scripts','linked')) -Target $target
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest)|Should -BeExactly "scripts/Good.ps1 = `nscripts/linked = LinkRejected"
    }

    It 'reads a source of exactly MaxBytes and reports a larger one without reading it' {
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        $size=[int][IO.FileInfo]::new($path).Length
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest -MaxBytes $size)|Should -BeExactly 'scripts/Good.ps1 = '
        [IO.File]::WriteAllBytes($path,[byte[]]@([Text.Encoding]::UTF8.GetBytes($strict)+[byte[]](0xC3,0x28)))
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest -MaxBytes $size)|Should -BeExactly 'scripts/Good.ps1 = SourceTooLarge'
    }

    It 'reports a source that is not UTF-8' {
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'scripts'))
        [IO.File]::WriteAllBytes([IO.Path]::Combine($root,'scripts','Bad.ps1'),[byte[]](0x23,0xC3,0x28))
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest)|Should -BeExactly 'scripts/Bad.ps1 = EncodingInvalid'
    }

    It 'accepts a UTF-8 byte order mark' {
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($root,'scripts'))
        [IO.File]::WriteAllText([IO.Path]::Combine($root,'scripts','Bom.ps1'),$strict,[Text.UTF8Encoding]::new($true))
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest)|Should -BeExactly 'scripts/Bom.ps1 = '
    }

    It 'requires the workspace root' {
        $missing=[IO.Path]::Combine($TestDrive,'missing-'+[guid]::NewGuid().ToString('N'))
        {Get-QuietPowerShellStrictness -WorkspaceRoot $missing -LatestVersion $latest}|Should -Throw -ExpectedMessage ('PowerShellStrictnessRootMissing: '+$missing)
    }

    It 'never executes the inspected sources' {
        $marker=[IO.Path]::Combine($TestDrive,'executed-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Set-Marker.ps1')) ($strict+"[IO.File]::WriteAllText('$marker','x')")
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','Marker.psm1')) ($strict+"[IO.File]::WriteAllText('$marker','x')")
        $null=Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest
        [IO.File]::Exists($marker)|Should -BeFalse
    }

    It 'holds the bootstrap script to PowerShell 7.6 and every other source to the latest version' {
        $older="#requires -Version 7.6`nSet-StrictMode -Version Latest`n`$value=1`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Initialize-PowerShellHost.ps1')) $older
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Get-Thing.ps1')) $older
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','M','scripts','Initialize-PowerShellHost.ps1')) $older
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest)|Should -BeExactly (@(
            'scripts/Get-Thing.ps1 = RequiresVersionOutdated 7.6 < 7.7'
            'scripts/Initialize-PowerShellHost.ps1 = '
            'src/M/scripts/Initialize-PowerShellHost.ps1 = RequiresVersionOutdated 7.6 < 7.7'
        ) -join "`n")
    }

    It 'reports a bootstrap script that requires the latest version, which an older runner could not start' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Initialize-PowerShellHost.ps1')) $strict
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest)|Should -BeExactly 'scripts/Initialize-PowerShellHost.ps1 = RequiresVersionAhead 7.7 > 7.6.0'
    }

    It 'holds a .ps1 source to the error preference, whatever the case of its extension, but not a Pester file or a module' {
        $entry="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$a=1`n"
        foreach($name in 'Run.ps1','Upper.PS1','Run.Tests.ps1','Upper.TESTS.PS1','Tests.ps1','Module.psm1'){$null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts',$name)) $entry}
        & $describe @(Get-QuietPowerShellStrictness -WorkspaceRoot $root -LatestVersion $latest)|Should -BeExactly (@(
            'scripts/Module.psm1 = '
            'scripts/Run.Tests.ps1 = '
            'scripts/Run.ps1 = ErrorActionNotStopped'
            'scripts/Tests.ps1 = ErrorActionNotStopped'
            'scripts/Upper.PS1 = ErrorActionNotStopped'
            'scripts/Upper.TESTS.PS1 = '
        ) -join "`n")
    }
}

Describe 'Test-QuietStrictModePlaced' {
    It 'answers <Expected> as a boolean for <Case>' -ForEach @(
        @{Case='a source without statements';Text='';Expected=$false}
        @{Case='another first statement';Text="#requires -Version 7.7`n`$a=1`nSet-StrictMode -Version Latest";Expected=$false}
        @{Case='the declaration on the second line';Text=$strict;Expected=$true}
    ) {
        $placed=& (Get-Module PowerShellStrictness) {
            param($text)
            $tokens=$null;$errors=$null
            Test-QuietStrictModePlaced -Ast ([Management.Automation.Language.Parser]::ParseInput($text,[ref]$tokens,[ref]$errors))
        } $Text
        ($placed -is [bool])|Should -BeTrue
        $placed|Should -Be $Expected
    }
}

Describe 'Get-QuietPowerShellSourceVersion' {
    It 'returns <Expected> for <Path>' -ForEach @(
        @{Path='scripts/Initialize-PowerShellHost.ps1';Expected='7.6.0'}
        @{Path='Scripts/Initialize-PowerShellHost.ps1';Expected='7.7.0'}
        @{Path='scripts/initialize-powershellhost.ps1';Expected='7.7.0'}
        @{Path='src/M/scripts/Initialize-PowerShellHost.ps1';Expected='7.7.0'}
        @{Path='scripts/Get-Thing.ps1';Expected='7.7.0'}
    ) {
        $version=Get-QuietPowerShellSourceVersion -Path $Path -LatestVersion $latest
        $version|Should -BeOfType [version]
        $version|Should -Be ([version]$Expected)
    }
}

Describe 'ConvertTo-QuietStrictPowerShellSource' {
    It 'rewrites <Case>' -ForEach @(
        @{Case='an empty source';Text='';Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='statements';Text="`$a=1`n`$b=2`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n`$b=2`n";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='a first statement at offset zero, without a final line break';Text='$a=1';Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='CRLF line breaks';Text="`$a=1`r`n`$b=2`r`n";Expected="#requires -Version 7.7`r`nSet-StrictMode -Version Latest`r`n`$a=1`r`n`$b=2`r`n";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='an older requirement';Text="#requires -Version 7.6`n`$a=1`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='RequiresVersionRaised,StrictModeAdded'}
        @{Case='an older requirement among other ones, in mixed case';Text="#Requires -PSEdition Core -VERSION 7.4.1 -Modules Pester`nSet-StrictMode -Version Latest`n";Expected="#Requires -PSEdition Core -VERSION 7.7 -Modules Pester`nSet-StrictMode -Version Latest`n";Changes='RequiresVersionRaised'}
        @{Case='a short requirement of one number';Text="#requires -v 6`nSet-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n";Changes='RequiresVersionRaised,RequiresLineRewritten'}
        @{Case='a requirement with a colon';Text="#requires -Version:7.6`nSet-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n";Changes='RequiresVersionRaised,RequiresLineRewritten'}
        @{Case='a capitalized requirement';Text="#Requires -Version 7.7`nSet-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n";Changes='RequiresLineRewritten'}
        @{Case='a requirement with a trailing space';Text="#requires -Version 7.7.0 `nSet-StrictMode -Version Latest`n";Expected="#requires -Version 7.7.0`nSet-StrictMode -Version Latest`n";Changes='RequiresLineRewritten'}
        @{Case='a requirement spelled with two spaces';Text="#requires  -Version 7.7`nSet-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n";Changes='RequiresLineRewritten'}
        @{Case='a requirement after another comment';Text="# Objective: x`n#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n# Objective: x`n`$a=1`n";Changes='RequiresLineRewritten,StrictModeMoved'}
        @{Case='an indented older requirement on the first line';Text="  #requires -Version 7.6`n`$a=1`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='RequiresVersionRaised,RequiresLineRewritten,StrictModeAdded'}
        @{Case='an older requirement after code on its line, raised in place';Text="`$a=1 #requires -Version 7.6`n`$b=2`n";Expected="`$a=1 #requires -Version 7.7`n`$b=2`n";Changes='RequiresVersionRaised'}
        @{Case='a repeated older requirement, raised in place';Text="#requires -Version 7.6`n#requires -Version 7.6`nSet-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n#requires -Version 7.7`n";Changes='RequiresVersionRaised,StrictModeMoved'}
        @{Case='a blank first line before a requirement among other ones';Text="`n#requires -Version 7.7 -Modules Pester`n";Expected="`nSet-StrictMode -Version Latest`n#requires -Version 7.7 -Modules Pester`n";Changes='StrictModeAdded'}
        @{Case='an older requirement on the last line, without a line break';Text="`$a=1`n  #requires -Version 7.6";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='RequiresVersionRaised,RequiresLineRewritten,StrictModeAdded'}
        @{Case='a requirement with CRLF after a comment';Text="# x`r`n#requires -Version 7.7`r`nSet-StrictMode -Version Latest`r`n";Expected="#requires -Version 7.7`r`nSet-StrictMode -Version Latest`r`n# x`r`n";Changes='RequiresLineRewritten,StrictModeMoved'}
        @{Case='a param block';Text="[CmdletBinding()]`nparam([string]`$Path)`n`$a=1`n";Expected="#requires -Version 7.7`n[CmdletBinding()]`nparam([string]`$Path)`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='help and a using statement';Text="<#`n.SYNOPSIS`nx`n#>`nusing namespace System`n`$a=1`n";Expected="#requires -Version 7.7`n<#`n.SYNOPSIS`nx`n#>`nusing namespace System`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='functions before the first statement';Text="#requires -Version 7.7`nfunction Get-A { 1 }`n`$a=1`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`nfunction Get-A { 1 }`n`$a=1`n";Changes='StrictModeAdded'}
        @{Case='functions only';Text="#requires -Version 7.7`nfunction Get-A { 1 }`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`nfunction Get-A { 1 }`n";Changes='StrictModeAdded'}
        @{Case='functions only, without a final line break';Text="#requires -Version 7.7`nfunction Get-A { 1 }";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`nfunction Get-A { 1 }";Changes='StrictModeAdded'}
        @{Case='a requirement alone, without a line break';Text='#requires -Version 7.7';Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n";Changes='StrictModeAdded'}
        @{Case='a requirement among other ones, alone without a line break';Text='#requires -Version 7.7 -Modules Pester';Expected="#requires -Version 7.7 -Modules Pester`nSet-StrictMode -Version Latest`n";Changes='StrictModeAdded'}
        @{Case='a declaration that ends a module';Text="#requires -Version 7.7`nfunction Get-A { 1 }`nSet-StrictMode -Version Latest`nExport-ModuleMember -Function Get-A`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`nfunction Get-A { 1 }`nExport-ModuleMember -Function Get-A`n";Changes='StrictModeMoved'}
        @{Case='a blank line before the declaration';Text="#requires -Version 7.7`n`nSet-StrictMode -Version Latest`n`$a=1`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`n`$a=1`n";Changes='StrictModeMoved'}
        @{Case='a comment line before the declaration';Text="#requires -Version 7.7`n#ScriptsImpact: AllScripts`nSet-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n#ScriptsImpact: AllScripts`n";Changes='StrictModeMoved'}
        @{Case='an indented declaration on the second line';Text="#requires -Version 7.7`n  Set-StrictMode -Version Latest`n`$a=1`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='StrictModeMoved'}
        @{Case='a function between the param block and the declaration';Text="#requires -Version 7.7`nparam()`nfunction Get-A { 1 }`nSet-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`nfunction Get-A { 1 }`n";Changes='StrictModeMoved'}
        @{Case='a param block only, with a final line break';Text="#requires -Version 7.7`nparam()`n";Expected="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n";Changes='StrictModeAdded'}
        @{Case='a statement that shares its line with its begin block';Text="#requires -Version 7.7`nbegin { `$a=1 }`n";Expected="#requires -Version 7.7`nbegin { Set-StrictMode -Version Latest`n`$a=1 }`n";Changes='StrictModeAdded'}
        @{Case='an indented statement of a begin block';Text="#requires -Version 7.7`nbegin {`n    `$a=1`n}`n";Expected="#requires -Version 7.7`nbegin {`n    Set-StrictMode -Version Latest`n    `$a=1`n}`n";Changes='StrictModeAdded'}
        @{Case='a statement indented by a tab';Text="#requires -Version 7.7`n`t`$a=1`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`t`$a=1`n";Changes='StrictModeAdded'}
        @{Case='a statement of a param script indented by a tab';Text="#requires -Version 7.7`nparam()`n`t`$a=1`n";Expected="#requires -Version 7.7`nparam()`n`tSet-StrictMode -Version Latest`n`t`$a=1`n";Changes='StrictModeAdded'}
        @{Case='a statement after a function on its line';Text="#requires -Version 7.7`nfunction Get-A {}; `$a=1`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`nfunction Get-A {}; `$a=1`n";Changes='StrictModeAdded'}
        @{Case='a statement after a function on its line, in a param script';Text="#requires -Version 7.7`nparam()`nfunction Get-A {}; `$a=1`n";Expected="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`nfunction Get-A {}; `$a=1`n";Changes='StrictModeAdded'}
        @{Case='a later declaration alone on its line';Text="#requires -Version 7.7`n`$a=1`n  Set-StrictMode -Version Latest  `n`$b=2`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n`$b=2`n";Changes='StrictModeMoved'}
        @{Case='a later declaration on the last line, without a line break';Text="#requires -Version 7.7`n`$a=1`nSet-StrictMode -Version Latest";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='StrictModeMoved'}
        @{Case='a later declaration with CRLF';Text="#requires -Version 7.7`r`n`$a=1`r`nSet-StrictMode -Version Latest`r`n";Expected="#requires -Version 7.7`r`nSet-StrictMode -Version Latest`r`n`$a=1`r`n";Changes='StrictModeMoved'}
        @{Case='a later declaration that shares its line';Text="#requires -Version 7.7`n`$a=1; Set-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1; Set-StrictMode -Version Latest`n";Changes='StrictModeAdded'}
        @{Case='a later declaration with a comment';Text="#requires -Version 7.7`n`$a=1`nSet-StrictMode -Version Latest # x`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`nSet-StrictMode -Version Latest # x`n";Changes='StrictModeAdded'}
        @{Case='a lowercase first declaration';Text="#requires -Version 7.7`nset-strictmode -version latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`nset-strictmode -version latest`n";Changes='StrictModeAdded'}
        @{Case='a later lowercase declaration';Text="#requires -Version 7.7`n`$a=1`nset-strictmode -version latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`nset-strictmode -version latest`n";Changes='StrictModeAdded'}
        @{Case='strict mode turned off first';Text="#requires -Version 7.7`nSet-StrictMode -Off`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`nSet-StrictMode -Off`n";Changes='StrictModeAdded'}
        @{Case='an older requirement and a later declaration';Text="#requires -Version 7.6`n`$a=1`nSet-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='RequiresVersionRaised,StrictModeMoved'}
    ) {
        $result=ConvertTo-QuietStrictPowerShellSource -Text $Text -LatestVersion $latest
        $result.Text|Should -BeExactly $Expected
        ($result.Changes -is [string[]])|Should -BeTrue
        ($result.Changes -join ',')|Should -BeExactly $Changes
    }

    It 'leaves <Case> unchanged' -ForEach @(
        @{Case='a strict source';Text=$strict}
        @{Case='a requirement newer than the latest';Text="#requires -Version 7.8`nSet-StrictMode -Version Latest`n"}
        @{Case='an older requirement in quotes';Text="#requires -Version '7.6'`nSet-StrictMode -Version Latest`n"}
        @{Case='an older requirement followed by a semicolon';Text="#requires -Version 7.6;`nSet-StrictMode -Version Latest`n"}
        @{Case='strict mode turned off later';Text=$strict+"Set-StrictMode -Off`n"}
        @{Case='a source that does not parse';Text="`$a=1`nif ("}
        @{Case='a #! line, whose first line cannot hold the requirement';Text="#!/usr/bin/env pwsh`n`$a=1`n"}
        @{Case='a #! line alone, without a line break';Text='#!/usr/bin/env pwsh'}
        @{Case='a #! line, CRLF and a later declaration';Text="#!/usr/bin/env pwsh`r`n`$a=1`r`nSet-StrictMode -Version Latest`r`n"}
        @{Case='a newer requirement after a first line of code';Text="`$a=1`n#requires -Version 7.8`n"}
        @{Case='a current requirement among other ones';Text="#requires -Version 7.7 -Modules Pester`nSet-StrictMode -Version Latest`n"}
        @{Case='a first line of one token before a requirement among other ones';Text="`$a`n#requires -Version 7.7 -Modules Pester`n"}
        # A declaration after a named block would not parse.
        @{Case='a clean block without a statement elsewhere';Text="#requires -Version 7.7`nparam()`nclean { `$a=1 }`n"}
        @{Case='a dynamicparam block without a statement elsewhere';Text="#requires -Version 7.7`nparam()`ndynamicparam { `$a=1 }`n"}
        @{Case='an empty begin block';Text="#requires -Version 7.7`nbegin {}`n"}
        @{Case='an empty process block';Text="#requires -Version 7.7`nprocess {}`n"}
        @{Case='an empty end block';Text="#requires -Version 7.7`nend {}`n"}
    ) {
        $result=ConvertTo-QuietStrictPowerShellSource -Text $Text -LatestVersion $latest
        $result.Text|Should -BeExactly $Text
        ($result.Changes -is [string[]])|Should -BeTrue
        $result.Changes.Count|Should -Be 0
    }

    It 'writes a current requirement of one number with its minor version' {
        $result=ConvertTo-QuietStrictPowerShellSource -Text "#requires -Version 8`nSet-StrictMode -Version Latest`n" -LatestVersion ([version]'8.0.0')
        $result.Text|Should -BeExactly "#requires -Version 8.0`nSet-StrictMode -Version Latest`n"
        ($result.Changes -join ',')|Should -BeExactly 'RequiresLineRewritten'
    }

    It 'makes an entry point stop on errors: <Case>' -ForEach @(
        @{Case='after its declaration';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$a=1`n";Expected="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n`$a=1`n";Changes='ErrorActionAdded'}
        @{Case='after a declaration that ends the text';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest";Expected="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'";Changes='ErrorActionAdded'}
        @{Case='after an indented declaration of a begin block';Text="#requires -Version 7.7`nparam()`nbegin {`n    Set-StrictMode -Version Latest`n    `$a=1`n}`n";Expected="#requires -Version 7.7`nparam()`nbegin {`n    Set-StrictMode -Version Latest`n    `$ErrorActionPreference='Stop'`n    `$a=1`n}`n";Changes='ErrorActionAdded'}
        @{Case='after a declaration that shares its line';Text="#requires -Version 7.7`nparam()`nbegin {Set-StrictMode -Version Latest`n`$a=1}`n";Expected="#requires -Version 7.7`nparam()`nbegin {Set-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n`$a=1}`n";Changes='ErrorActionAdded'}
        @{Case='with CRLF line breaks';Text="#requires -Version 7.7`r`nparam()`r`nSet-StrictMode -Version Latest`r`n`$a=1`r`n";Expected="#requires -Version 7.7`r`nparam()`r`nSet-StrictMode -Version Latest`r`n`$ErrorActionPreference='Stop'`r`n`$a=1`r`n";Changes='ErrorActionAdded'}
        @{Case='with the declaration it lacked';Text="param()`n`$a=1`n";Expected="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n`$a=1`n";Changes='RequiresVersionAdded,StrictModeAdded,ErrorActionAdded'}
        @{Case='with an indented declaration it lacked';Text="#requires -Version 7.7`nparam()`n  `$a=1`n";Expected="#requires -Version 7.7`nparam()`n  Set-StrictMode -Version Latest`n  `$ErrorActionPreference='Stop'`n  `$a=1`n";Changes='StrictModeAdded,ErrorActionAdded'}
        @{Case='with a param block only';Text="#requires -Version 7.7`nparam()";Expected="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n";Changes='StrictModeAdded,ErrorActionAdded'}
        @{Case='with a moved declaration';Text="#requires -Version 7.7`nparam()`n`$a=1`nSet-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n`$a=1`n";Changes='StrictModeMoved,ErrorActionAdded'}
        @{Case='with the indentation of its declaration, not of its last statement';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n  `$a=1`n";Expected="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n  `$a=1`n";Changes='ErrorActionAdded'}
        @{Case='that continued on errors';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Continue'`n";Expected="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n`$ErrorActionPreference='Continue'`n";Changes='ErrorActionAdded'}
    ) {
        $result=ConvertTo-QuietStrictPowerShellSource -Text $Text -LatestVersion $latest -EntryPoint
        $result.Text|Should -BeExactly $Expected
        ($result.Changes -join ',')|Should -BeExactly $Changes
        $unchanged=ConvertTo-QuietStrictPowerShellSource -Text $Text -LatestVersion $latest
        $unchanged.Changes|Should -Not -Contain 'ErrorActionAdded' -Because 'a module or a Pester file is no entry point'
    }

    It 'leaves an entry point that <Case> without a new error preference' -ForEach @(
        @{Case='stops on errors already';Text="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$a=1`n`$ErrorActionPreference='Stop'`n"}
        @{Case='has no param block';Text=$strict}
        @{Case='has no statement to declare strict mode before';Text="#requires -Version 7.7`nparam()`nclean { `$a=1 }`n"}
    ) {
        $result=ConvertTo-QuietStrictPowerShellSource -Text $Text -LatestVersion $latest -EntryPoint
        $result.Text|Should -BeExactly $Text
        $result.Changes.Count|Should -Be 0
    }

    It 'replaces a member name passed to ForEach-Object through <Case>' -ForEach @(
        @{Case='ForEach-Object';Command='$x|ForEach-Object Name';Expected='$x|ForEach-Object {$_.Name}'}
        @{Case='the % alias';Command='$x|% Name';Expected='$x|% {$_.Name}'}
        @{Case='the foreach alias';Command='$x|foreach Name';Expected='$x|foreach {$_.Name}'}
        @{Case='the module-qualified name';Command='$x|Microsoft.PowerShell.Core\ForEach-Object Name';Expected='$x|Microsoft.PowerShell.Core\ForEach-Object {$_.Name}'}
        @{Case='an explicit -MemberName';Command='$x|ForEach-Object -MemberName Name|Sort-Object';Expected='$x|ForEach-Object {$_.Name}|Sort-Object'}
        @{Case='a shortened parameter with a colon';Command='$x|ForEach-Object -M:Name';Expected='$x|ForEach-Object {$_.Name}'}
        @{Case='a parameter after the input';Command='ForEach-Object -InputObject $x -MemberName Name';Expected='ForEach-Object -InputObject $x {$_.Name}'}
        @{Case='a quoted name';Command="`$x|ForEach-Object 'Some Name'";Expected="`$x|ForEach-Object {`$_.'Some Name'}"}
        @{Case='a name with a quote';Command="`$x|ForEach-Object `"it's`"";Expected="`$x|ForEach-Object {`$_.'it''s'}"}
        @{Case='a quoted identifier';Command="`$x|ForEach-Object 'Name'";Expected='$x|ForEach-Object {$_.Name}'}
        @{Case='two commands of one pipeline';Command='$x|% A|% B';Expected='$x|% {$_.A}|% {$_.B}'}
        @{Case='ToString, a method of every object';Command='$x|ForEach-Object ToString';Expected='$x|ForEach-Object {$_.ToString()}'}
        @{Case='GetType in another case';Command='$x|% gettype';Expected='$x|% {$_.gettype()}'}
        @{Case='GetHashCode, quoted';Command="`$x|ForEach-Object 'GetHashCode'";Expected='$x|ForEach-Object {$_.GetHashCode()}'}
        @{Case='Equals, without its argument';Command='$x|ForEach-Object -MemberName Equals';Expected='$x|ForEach-Object {$_.Equals()}'}
        @{Case='a property that starts like a method';Command='$x|ForEach-Object ToStringValue';Expected='$x|ForEach-Object {$_.ToStringValue}'}
        @{Case='a command nested in a function';Command="function Get-A {`n    `$x|ForEach-Object Name`n}";Expected="function Get-A {`n    `$x|ForEach-Object {`$_.Name}`n}"}
    ) {
        $result=ConvertTo-QuietStrictPowerShellSource -Text ($strict+$Command) -LatestVersion $latest
        $result.Text|Should -BeExactly ($strict+$Expected)
        ($result.Changes -join ',')|Should -BeExactly 'MemberForEachReplaced'
        (Get-QuietPowerShellSourceStrictness -Text $result.Text -LatestVersion $latest).Count|Should -Be 0
    }

    It 'replaces only the -MemberName that holds the bound name' {
        # The command fails when it runs; the rewrite still edits the parameter that the binder chose, and that one only.
        $result=ConvertTo-QuietStrictPowerShellSource -Text ($strict+'$x|ForEach-Object -MemberName A -MemberName B') -LatestVersion $latest
        $result.Text|Should -BeExactly ($strict+'$x|ForEach-Object {$_.A} -MemberName B')
        ($result.Changes -join ',')|Should -BeExactly 'MemberForEachReplaced'
    }

    It 'keeps what ForEach-Object <Name> returns' -ForEach @(
        @{Name='Name';Items={[pscustomobject]@{Name='a'},[pscustomobject]@{Name='b'}}}
        @{Name='ToString';Items={1,'b',[datetime]::new(2026,12,20,0,0,0,[DateTimeKind]::Utc)}}
        @{Name='GetType';Items={1,'b'}}
        @{Name='GetHashCode';Items={'a','b'}}
    ) {
        # $input is automatic in PowerShell, so the data has another name.
        $source='$values|ForEach-Object '+$Name
        $rewritten=(ConvertTo-QuietStrictPowerShellSource -Text ($strict+$source) -LatestVersion $latest).Text.Substring($strict.Length)
        $values=& $Items
        $before=@(& ([scriptblock]::Create($source)))
        $after=@(& ([scriptblock]::Create($rewritten)))
        $after.Count|Should -Be $before.Count
        for($index=0;$index -lt $before.Count;$index++){$after[$index]|Should -Be $before[$index] -Because $rewritten}
    }

    It 'leaves a member name passed to ForEach-Object through <Case> for a person to rewrite' -ForEach @(
        @{Case='a method with arguments';Command='$x|ForEach-Object Substring 0 3'}
        @{Case='a wildcard';Command='$x|ForEach-Object Na*'}
        @{Case='a name in a variable';Command='$x|ForEach-Object -MemberName $name'}
        @{Case='a method with an argument written like a parameter, twice';Command='$x|ForEach-Object Replace -X -X'}
    ) {
        $result=ConvertTo-QuietStrictPowerShellSource -Text ($strict+$Command) -LatestVersion $latest
        $result.Text|Should -BeExactly ($strict+$Command)
        $result.Changes.Count|Should -Be 0
    }

    It 'replaces the member name that follows a call that cannot be bound' {
        $result=ConvertTo-QuietStrictPowerShellSource -Text ($strict+'$x|ForEach-Object Replace -X -X'+"`n"+'$x|ForEach-Object Name') -LatestVersion $latest
        $result.Text|Should -BeExactly ($strict+'$x|ForEach-Object Replace -X -X'+"`n"+'$x|ForEach-Object {$_.Name}')
        ($result.Changes -join ',')|Should -BeExactly 'MemberForEachReplaced'
    }

    It 'names every change in order when an entry point needs them all' {
        $result=ConvertTo-QuietStrictPowerShellSource -Text "param()`n`$x|% Name`n" -LatestVersion $latest -EntryPoint
        $result.Text|Should -BeExactly "#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n`$x|% {`$_.Name}`n"
        ($result.Changes -join ',')|Should -BeExactly 'RequiresVersionAdded,StrictModeAdded,ErrorActionAdded,MemberForEachReplaced'
    }

    It 'never executes the rewritten source' {
        $marker=[IO.Path]::Combine($TestDrive,'executed-'+[guid]::NewGuid().ToString('N'))
        $null=ConvertTo-QuietStrictPowerShellSource -Text "[IO.File]::WriteAllText('$marker','x')" -LatestVersion $latest
        [IO.File]::Exists($marker)|Should -BeFalse
    }

    It 'makes any source compliant at once, keeps its line breaks and changes nothing more on a second pass' {
        $parts=@($fragments|ForEach-Object {$_.Text})+@('Set-StrictMode -Version Latest')
        $null=Invoke-QuietProperty -Name 'strictness-rewrite' -Seed $seed -Count 200 -Generator {
            param($random)
            $newline=Get-QuietRandomItem -Random $random -Items @("`n","`r`n")
            $lines=@(
                if($random.Next(2)){'# a comment'}
                Get-QuietRandomItem -Random $random -Items @('','#requires -Version 7.4','#Requires -version 6','#requires -Version 7.7')
                Get-QuietShuffle -Random $random -Items (Get-QuietRandomSubset -Random $random -Items $parts)
            )
            ($lines -join $newline)+$(if($random.Next(2)){$newline}else{''})
        } -Property {
            param($text)
            $crlf=$text.Contains("`r`n")
            $rewrite=ConvertTo-QuietStrictPowerShellSource -Text $text -LatestVersion $latest
            $again=ConvertTo-QuietStrictPowerShellSource -Text $rewrite.Text -LatestVersion $latest
            $breaks=if($crlf){!$rewrite.Text.Replace("`r`n",'').Contains("`n")}else{!$rewrite.Text.Contains("`r")}
            (Get-QuietPowerShellSourceStrictness -Text $rewrite.Text -LatestVersion $latest).Count -eq 0 -and
            $again.Changes.Count -eq 0 -and $again.Text -ceq $rewrite.Text -and
            ($rewrite.Changes.Count -gt 0) -eq ($rewrite.Text -cne $text) -and $breaks
        }
    }

    It 'makes any entry point compliant at once and changes nothing more on a second pass' {
        $parts=@($fragments|ForEach-Object {$_.Text})+@(
            'Set-StrictMode -Version Latest',"`$ErrorActionPreference='Stop'","`$ErrorActionPreference='Continue'"
            '$x|ForEach-Object Name','$x|% Name','$x|foreach Name','$x|ForEach-Object -MemberName Name',"`$x|ForEach-Object 'Some Name'"
            '$x|ForEach-Object {$_.Name}','function Get-C { $x|% Name }'
        )
        $null=Invoke-QuietProperty -Name 'strictness-entry-rewrite' -Seed $seed -Count 200 -Generator {
            param($random)
            $newline=Get-QuietRandomItem -Random $random -Items @("`n","`r`n")
            $lines=@(
                Get-QuietRandomItem -Random $random -Items @('','#requires -Version 7.4','#requires -Version 7.7')
                if($random.Next(2)){'[CmdletBinding()]';'param([string]$Path)'}
                Get-QuietShuffle -Random $random -Items (Get-QuietRandomSubset -Random $random -Items $parts)
            )
            ($lines -join $newline)+$(if($random.Next(2)){$newline}else{''})
        } -Property {
            param($text)
            $rewrite=ConvertTo-QuietStrictPowerShellSource -Text $text -LatestVersion $latest -EntryPoint
            $again=ConvertTo-QuietStrictPowerShellSource -Text $rewrite.Text -LatestVersion $latest -EntryPoint
            (Get-QuietPowerShellSourceStrictness -Text $rewrite.Text -LatestVersion $latest -EntryPoint).Count -eq 0 -and
            $again.Changes.Count -eq 0 -and $again.Text -ceq $rewrite.Text -and
            ($rewrite.Changes.Count -gt 0) -eq ($rewrite.Text -cne $text)
        }
    }
}

Describe 'Invoke-QuietScriptSyncPowerShellStrictness' {
    BeforeAll {
        $script:utf8=[Text.UTF8Encoding]::new($false)
        $script:bomPrefix=[byte[]](0xEF,0xBB,0xBF)
        # The bytes of every file of a tree, to prove that a run wrote nothing.
        $script:snapshot={
            param([string]$Root)
            @([IO.Directory]::EnumerateFiles($Root,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object {$_+' '+[Convert]::ToBase64String([IO.File]::ReadAllBytes($_))}) -join "`n"
        }
        $script:writeBytes={
            param([string]$Path,[byte[]]$Bytes)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
            [IO.File]::WriteAllBytes($Path,$Bytes)
        }
    }

    BeforeEach {
        $root=& $newWorkspace
    }

    It 'is up to date when every source complies' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        $before=& $snapshot $root
        $result=Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root
        $result.Check|Should -BeExactly 'PowerShellStrictness'
        $result.Files|Should -Be 1
        foreach($name in @('Updated','Pending','Excluded','Remaining')){
            ($result.$name -is [string[]])|Should -BeTrue -Because $name
            $result.$name.Count|Should -Be 0 -Because $name
        }
        $result.State|Should -BeExactly 'UpToDate'
        & $snapshot $root|Should -BeExactly $before
    }

    It 'refuses a source that would change without Apply, and writes nothing' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','M','Old.psm1')) "#requires -Version 7.6`nSet-StrictMode -Version Latest`n"
        $before=& $snapshot $root
        $message=try{Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root;'no error'}catch{$_.Exception.Message}
        $message|Should -BeExactly 'PowerShellStrictnessNonCompliant: scripts/Bad.ps1; src/M/Old.psm1'
        & $snapshot $root|Should -BeExactly $before
    }

    It 'rewrites every fixable source with Apply, keeping its byte order mark and its line breaks' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Initialize-PowerShellHost.ps1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','M','Old.psm1')) "#requires -Version 7.6`nSet-StrictMode -Version Latest`n"
        & $writeBytes ([IO.Path]::Combine($root,'scripts','Bom.ps1')) ([byte[]]($bomPrefix+$utf8.GetBytes("`$a='é'`r`n")))
        & $writeBytes ([IO.Path]::Combine($root,'scripts','Mark.ps1')) $bomPrefix
        & $writeBytes ([IO.Path]::Combine($root,'scripts','Zero.ps1')) ([byte[]]@())
        $good=[IO.File]::ReadAllBytes([IO.Path]::Combine($root,'scripts','Good.ps1'))
        $result=Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root -Apply
        $result.Files|Should -Be 7
        ($result.Updated -join ',')|Should -BeExactly 'scripts/Bad.ps1,scripts/Bom.ps1,scripts/Initialize-PowerShellHost.ps1,scripts/Mark.ps1,scripts/Zero.ps1,src/M/Old.psm1'
        $result.Pending.Count|Should -Be 0
        $result.Remaining.Count|Should -Be 0
        $result.State|Should -BeExactly 'Updated'
        $header="#requires -Version 7.7`nSet-StrictMode -Version Latest`n"
        $expected=[ordered]@{
            'scripts/Bad.ps1'=$utf8.GetBytes($header+$lax)
            'scripts/Bom.ps1'=[byte[]]($bomPrefix+$utf8.GetBytes("#requires -Version 7.7`r`nSet-StrictMode -Version Latest`r`n`$a='é'`r`n"))
            'scripts/Good.ps1'=$good
            'scripts/Initialize-PowerShellHost.ps1'=$utf8.GetBytes("#requires -Version 7.6`nSet-StrictMode -Version Latest`n"+$lax)
            'scripts/Mark.ps1'=[byte[]]($bomPrefix+$utf8.GetBytes($header))
            'scripts/Zero.ps1'=$utf8.GetBytes($header)
            'src/M/Old.psm1'=$utf8.GetBytes($header)
        }
        foreach($path in $expected.Keys){
            [Convert]::ToBase64String([IO.File]::ReadAllBytes([IO.Path]::Combine($root,$path)))|Should -BeExactly ([Convert]::ToBase64String($expected[$path])) -Because $path
        }
        (Test-QuietPowerShellStrictness -WorkspaceRoot $root).State|Should -BeExactly 'Success'
    }

    It 'names every change of a source in its ShouldProcess operation' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Late.ps1')) "#requires -Version 7.7`n`$a=1`nSet-StrictMode -Version Latest`n"
        $output=@(Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root -Apply -Verbose 4>&1)
        @($output|Where-Object {$_ -is [Management.Automation.VerboseRecord] -and $_.Message -like 'Performing the operation *'}|ForEach-Object {$_.Message})|Should -Be @(
            "Performing the operation `"Rewrite the PowerShell source: RequiresVersionAdded, StrictModeAdded`" on target `"$([IO.Path]::Combine($root,'scripts/Bad.ps1'))`"."
            "Performing the operation `"Rewrite the PowerShell source: StrictModeMoved`" on target `"$([IO.Path]::Combine($root,'scripts/Late.ps1'))`"."
        )
    }

    It 'makes an entry point stop on errors and replaces a member ForEach-Object in any source, but no Pester file stop' {
        $entry="#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$a=1`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Run.ps1')) $entry
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Run.Tests.ps1')) ($entry+"`$x|% Name`n")
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','lib','M.psm1')) ($strict+"`$x|ForEach-Object Name`n")
        $output=@(Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root -Apply -Verbose 4>&1)
        $result=@($output|Where-Object {$_ -isnot [Management.Automation.VerboseRecord]})[0]
        ($result.Updated -join ',')|Should -BeExactly 'scripts/Run.Tests.ps1,scripts/Run.ps1,scripts/lib/M.psm1'
        $result.Remaining.Count|Should -Be 0
        @($output|Where-Object {$_ -is [Management.Automation.VerboseRecord] -and $_.Message -like 'Performing the operation *'}|ForEach-Object {$_.Message})|Should -Be @(
            "Performing the operation `"Rewrite the PowerShell source: MemberForEachReplaced`" on target `"$([IO.Path]::Combine($root,'scripts/Run.Tests.ps1'))`"."
            "Performing the operation `"Rewrite the PowerShell source: ErrorActionAdded`" on target `"$([IO.Path]::Combine($root,'scripts/Run.ps1'))`"."
            "Performing the operation `"Rewrite the PowerShell source: MemberForEachReplaced`" on target `"$([IO.Path]::Combine($root,'scripts/lib/M.psm1'))`"."
        )
        [IO.File]::ReadAllText([IO.Path]::Combine($root,'scripts','Run.ps1'))|Should -BeExactly "#requires -Version 7.7`nparam()`nSet-StrictMode -Version Latest`n`$ErrorActionPreference='Stop'`n`$a=1`n"
        [IO.File]::ReadAllText([IO.Path]::Combine($root,'scripts','Run.Tests.ps1'))|Should -BeExactly ($entry+"`$x|% {`$_.Name}`n")
        [IO.File]::ReadAllText([IO.Path]::Combine($root,'scripts','lib','M.psm1'))|Should -BeExactly ($strict+"`$x|ForEach-Object {`$_.Name}`n")
        (Test-QuietPowerShellStrictness -WorkspaceRoot $root).State|Should -BeExactly 'Success'
    }

    It 'previews every rewrite under WhatIf, writes nothing and leaves the sources pending' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        $before=& $snapshot $root
        $result=Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root -Apply -WhatIf
        $result.Updated.Count|Should -Be 0
        ($result.Pending -join ',')|Should -BeExactly 'scripts/Bad.ps1'
        $result.Remaining.Count|Should -Be 0
        $result.State|Should -BeExactly 'Preview'
        & $snapshot $root|Should -BeExactly $before
    }

    It 'keeps in Remaining what it cannot fix, and rewrites only what parses' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Ahead.ps1')) "#requires -Version 7.8`nSet-StrictMode -Version Latest`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Broken.ps1')) "`$a=1`nif ("
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Inline.psm1')) ($strict+'function Get-A { param([ValidateScript({$_.B})]$x) $x }')
        & $writeBytes ([IO.Path]::Combine($root,'scripts','Latin.ps1')) ([byte[]](0x23,0xC3,0x28))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Off.ps1')) "`$a=1`nSet-StrictMode -Off`n"
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Quoted.ps1')) "#requires -Version '7.6'`n`$a=1`n"
        $target=[IO.Path]::Combine($TestDrive,'target-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($target,'Bad.ps1')) $lax
        $null=New-Item -ItemType $(if($IsWindows){'Junction'}else{'SymbolicLink'}) -Path ([IO.Path]::Combine($root,'scripts','linked')) -Target $target
        $read={@('scripts/Ahead.ps1','scripts/Broken.ps1','scripts/Latin.ps1'|ForEach-Object {[Convert]::ToBase64String([IO.File]::ReadAllBytes([IO.Path]::Combine($root,$_)))}) -join ','}
        $kept=& $read
        $result=Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root -Apply
        ($result.Updated -join ',')|Should -BeExactly 'scripts/Off.ps1,scripts/Quoted.ps1'
        ($result.Remaining -join "`n")|Should -BeExactly (@(
            'scripts/Ahead.ps1: RequiresVersionAhead 7.8 > 7.7.0'
            'scripts/Broken.ps1: SyntaxInvalid'
            'scripts/Inline.psm1: InlineBlock line 5'
            'scripts/Latin.ps1: EncodingInvalid'
            'scripts/Off.ps1: StrictModeOverridden line 4'
            'scripts/Quoted.ps1: RequiresVersionOutdated 7.6 < 7.7'
            'scripts/Quoted.ps1: RequiresLineMisplaced'
            'scripts/linked: LinkRejected'
        ) -join "`n")
        $result.State|Should -BeExactly 'Updated'
        & $read|Should -BeExactly $kept
        [IO.File]::ReadAllText([IO.Path]::Combine($root,'scripts','Off.ps1'))|Should -BeExactly "#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`nSet-StrictMode -Off`n"
        [IO.File]::ReadAllText([IO.Path]::Combine($target,'Bad.ps1'))|Should -BeExactly $lax
    }

    It 'passes MaxBytes on and never rewrites a larger source' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        $result=Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root -MaxBytes 1
        ($result.Remaining -join ',')|Should -BeExactly 'scripts/Bad.ps1: SourceTooLarge'
        $result.Pending.Count|Should -Be 0
        $result.State|Should -BeExactly 'UpToDate'
        [IO.File]::ReadAllText([IO.Path]::Combine($root,'scripts','Bad.ps1'))|Should -BeExactly $lax
    }

    It 'leaves an excluded source untouched and reports it' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Other.ps1')) $lax
        $result=Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root -Apply -Exclude 'scripts/Bad.ps1','scripts/Good.ps1'
        ($result.Excluded -join ',')|Should -BeExactly 'scripts/Bad.ps1'
        ($result.Updated -join ',')|Should -BeExactly 'scripts/Other.ps1'
        ($result.Remaining -join ',')|Should -BeExactly 'scripts/Bad.ps1: RequiresVersionMissing,scripts/Bad.ps1: StrictModeMissing'
        [IO.File]::ReadAllText([IO.Path]::Combine($root,'scripts','Bad.ps1'))|Should -BeExactly $lax
    }

    It 'previews a tree whose only non-compliant source is excluded without failing' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        $result=Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root -Exclude 'scripts/Bad.ps1'
        ($result.Excluded -join ',')|Should -BeExactly 'scripts/Bad.ps1'
        $result.State|Should -BeExactly 'UpToDate'
    }

    It 'rejects an excluded path that is no inspected source, comparing paths ordinally, before writing anything' {
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        $before=& $snapshot $root
        $message=try{Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot $root -Apply -Exclude 'Scripts/Bad.ps1','scripts/Bad.ps1','scripts/Missing.ps1';'no error'}catch{$_.Exception.Message}
        $message|Should -BeExactly 'PowerShellStrictnessExcludeUnknown: Scripts/Bad.ps1; scripts/Missing.ps1'
        & $snapshot $root|Should -BeExactly $before
    }

    It 'requires the lock' {
        {Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot (& $newWorkspace -WithoutLock) -Apply}|Should -Throw -ExpectedMessage 'PowerShellStrictnessLockMissing'
    }
}

Describe 'Test-QuietPowerShellStrictness' {
    It 'succeeds when every source is strict and requires the latest version' {
        $root=& $newWorkspace
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','M','M.psm1')) $strict
        $result=Test-QuietPowerShellStrictness -WorkspaceRoot $root
        $result.Check|Should -BeExactly 'PowerShellStrictness'
        $result.Files|Should -Be 2
        $result.LatestVersion|Should -BeExactly '7.7'
        $result.State|Should -BeExactly 'Success'
    }

    It 'lists every violation in one error, in path order' {
        $root=& $newWorkspace
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'src','M','Old.psm1')) "#requires -Version 7.6`nSet-StrictMode -Version Latest"
        $message=try{Test-QuietPowerShellStrictness -WorkspaceRoot $root;'no error'}catch{$_.Exception.Message}
        $message|Should -BeExactly 'PowerShellStrictnessInvalid: scripts/Bad.ps1: RequiresVersionMissing; scripts/Bad.ps1: StrictModeMissing; src/M/Old.psm1: RequiresVersionOutdated 7.6 < 7.7'
    }

    It 'passes MaxBytes on' {
        $root=& $newWorkspace
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Good.ps1')) $strict
        {Test-QuietPowerShellStrictness -WorkspaceRoot $root -MaxBytes 1}|Should -Throw -ExpectedMessage 'PowerShellStrictnessInvalid: scripts/Good.ps1: SourceTooLarge'
    }

    It 'is not applicable without src and without the lock' {
        $root=& $newWorkspace -WithoutLock -WithoutSrc
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        $result=Test-QuietPowerShellStrictness -WorkspaceRoot $root
        $result.Check|Should -BeExactly 'PowerShellStrictness'
        $result.Files|Should -Be 0
        $result.LatestVersion|Should -BeExactly ''
        $result.State|Should -BeExactly 'NotApplicable'
    }

    It 'checks a workspace that has the lock but no src' {
        $root=& $newWorkspace -WithoutSrc
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'scripts','Bad.ps1')) $lax
        {Test-QuietPowerShellStrictness -WorkspaceRoot $root}|Should -Throw -ExpectedMessage 'PowerShellStrictnessInvalid: scripts/Bad.ps1: RequiresVersionMissing; *'
    }

    It 'requires the lock when src exists, so deleting it never turns the check off' {
        {Test-QuietPowerShellStrictness -WorkspaceRoot (& $newWorkspace -WithoutLock)}|Should -Throw -ExpectedMessage 'PowerShellStrictnessLockMissing'
    }

    It 'requires the workspace root' {
        $missing=[IO.Path]::Combine($TestDrive,'missing-'+[guid]::NewGuid().ToString('N'))
        {Test-QuietPowerShellStrictness -WorkspaceRoot $missing}|Should -Throw -ExpectedMessage ('PowerShellStrictnessRootMissing: '+$missing)
    }
}
