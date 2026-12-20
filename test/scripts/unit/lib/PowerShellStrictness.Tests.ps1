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
        @{Text='$value=1';Executable=$true}
        @{Text="Write-Output 'x'";Executable=$true}
        @{Text='function Get-A { param($p) $p }';Executable=$false}
        @{Text='filter Get-B { $_ }';Executable=$false}
        @{Text='if($true){ 1 }';Executable=$true}
        @{Text='# a comment';Executable=$false}
        @{Text='<# a block comment #>';Executable=$false}
        @{Text='"$env:PATH é"';Executable=$true}
        @{Text='class C { [int]$x }';Executable=$true}
        @{Text='& { Set-StrictMode -Version Latest }';Executable=$true}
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
        @{Case='a capitalized requirement next to another one';Text="#Requires -Version 7.7`n#requires -PSEdition Core`nSet-StrictMode -Version Latest`n`$a=1`n`$b=2"}
        @{Case='functions before the declaration';Text="#requires -Version 7.7`nfunction Get-A { 1 }`nSet-StrictMode -Version Latest`n`$a=1`n`$b=2"}
        @{Case='a param block before the declaration';Text="#requires -Version 7.7`nparam([string]`$Path)`nSet-StrictMode -Version Latest`n`$a=1`n`$b=2"}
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
        @{Case='no requirement';Text="Set-StrictMode -Version Latest`n`$a=1";Expected=@('RequiresVersionMissing')}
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

    It 'never executes the inspected source' {
        $marker=[IO.Path]::Combine($TestDrive,'executed-'+[guid]::NewGuid().ToString('N'))
        $null=Get-QuietPowerShellSourceStrictness -Text ($strict+"[IO.File]::WriteAllText('$marker','x')") -LatestVersion $latest
        [IO.File]::Exists($marker)|Should -BeFalse
    }

    It 'accepts any body behind the header, and places a trailing header by the statements of the body' {
        $null=Invoke-QuietProperty -Name 'strictness-header' -Seed $seed -Count 200 -Generator {
            param($random)
            ,[object[]](Get-QuietShuffle -Random $random -Items (Get-QuietRandomSubset -Random $random -Items $fragments))
        } -Property {
            param($parts)
            $body=@($parts|ForEach-Object {$_.Text}) -join "`n"
            $executable=@($parts|Where-Object {$_.Executable}).Count -gt 0
            $headed=Get-QuietPowerShellSourceStrictness -Text ($header+$body) -LatestVersion $latest
            $bare=Get-QuietPowerShellSourceStrictness -Text $body -LatestVersion $latest
            $trailing=Get-QuietPowerShellSourceStrictness -Text ($body+"`n"+$header) -LatestVersion $latest
            ($headed -join '|') -ceq '' -and
            ($bare -join '|') -ceq 'RequiresVersionMissing|StrictModeMissing' -and
            ($trailing -join '|') -ceq $(if($executable){'StrictModeLate'}else{''})
        }
    }

    It 'returns only documented violations for hostile text' {
        $pieces=@('#requires -Version 7.7',"`n#requires -Version 9.9`n",'#requires','Set-StrictMode',' -Version',' Latest',' -Off','{','}','(',')',"'",'"',"`n",' ','function F','<#','#>','$x','=','1','é',[string][char]0,'|',';','@(','begin','end','&','\')
        $grammar='\A(?:SyntaxInvalid|RequiresVersionMissing|RequiresVersionOutdated \d+(?:\.\d+){1,3} < \d+\.\d+|RequiresVersionAhead \d+(?:\.\d+){1,3} > 7\.7\.0|StrictModeMissing|StrictModeLate|StrictModeOverridden line \d+)\z'
        $null=Invoke-QuietProperty -Name 'strictness-fuzz' -Seed $seed -Count 300 -Generator {
            param($random)
            -join @(1..$random.Next(1,30)|ForEach-Object {Get-QuietRandomItem -Random $random -Items $pieces})
        } -Property {
            param($text)
            $result=Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest
            ($result -is [string[]]) -and
            @($result|Where-Object {$_ -cnotmatch $grammar}).Count -eq 0 -and
            ($result -cnotcontains 'SyntaxInvalid' -or $result.Count -eq 1)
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
            'src/M/src/M/M.psm1 = RequiresVersionMissing'
            'src/M/test/Upper.PS1 = RequiresVersionMissing,StrictModeMissing'
        ) -join "`n")
    }

    It 'skips <Name> directories' -ForEach @(
        @{Name='.git'};@{Name='.cache'};@{Name='.claude_tmp'};@{Name='.dotnet'};@{Name='.vs'};@{Name='.vagrant'};@{Name='.artifacts'}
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
        @{Case='a #! line';Text="#!/usr/bin/env pwsh`n`$a=1`n";Expected="#!/usr/bin/env pwsh`n#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='a #! line alone, without a line break';Text='#!/usr/bin/env pwsh';Expected="#!/usr/bin/env pwsh`n#requires -Version 7.7`nSet-StrictMode -Version Latest`n";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='a #! line alone, with CRLF';Text="#!/usr/bin/env pwsh`r`n";Expected="#!/usr/bin/env pwsh`r`n#requires -Version 7.7`r`nSet-StrictMode -Version Latest`r`n";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='an older requirement';Text="#requires -Version 7.6`n`$a=1`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='RequiresVersionRaised,StrictModeAdded'}
        @{Case='an older requirement among other ones, in mixed case';Text="#Requires -PSEdition Core -VERSION 7.4.1 -Modules Pester`nSet-StrictMode -Version Latest`n";Expected="#Requires -PSEdition Core -VERSION 7.7 -Modules Pester`nSet-StrictMode -Version Latest`n";Changes='RequiresVersionRaised'}
        @{Case='a short requirement of one number';Text="#requires -v 6`nSet-StrictMode -Version Latest`n";Expected="#requires -v 7.7`nSet-StrictMode -Version Latest`n";Changes='RequiresVersionRaised'}
        @{Case='a requirement with a colon';Text="#requires -Version:7.6`nSet-StrictMode -Version Latest`n";Expected="#requires -Version:7.7`nSet-StrictMode -Version Latest`n";Changes='RequiresVersionRaised'}
        @{Case='a param block';Text="[CmdletBinding()]`nparam([string]`$Path)`n`$a=1`n";Expected="#requires -Version 7.7`n[CmdletBinding()]`nparam([string]`$Path)`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='help and a using statement';Text="<#`n.SYNOPSIS`nx`n#>`nusing namespace System`n`$a=1`n";Expected="#requires -Version 7.7`n<#`n.SYNOPSIS`nx`n#>`nusing namespace System`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='RequiresVersionAdded,StrictModeAdded'}
        @{Case='functions before the first statement';Text="#requires -Version 7.7`nfunction Get-A { 1 }`n`$a=1`n";Expected="#requires -Version 7.7`nfunction Get-A { 1 }`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='StrictModeAdded'}
        @{Case='functions only';Text="#requires -Version 7.7`nfunction Get-A { 1 }`n";Expected="#requires -Version 7.7`nfunction Get-A { 1 }`nSet-StrictMode -Version Latest`n";Changes='StrictModeAdded'}
        @{Case='functions only, without a final line break';Text="#requires -Version 7.7`nfunction Get-A { 1 }";Expected="#requires -Version 7.7`nfunction Get-A { 1 }`nSet-StrictMode -Version Latest`n";Changes='StrictModeAdded'}
        @{Case='an indented statement of a begin block';Text="#requires -Version 7.7`nbegin {`n    `$a=1`n}`n";Expected="#requires -Version 7.7`nbegin {`n    Set-StrictMode -Version Latest`n    `$a=1`n}`n";Changes='StrictModeAdded'}
        @{Case='a statement indented by a tab';Text="#requires -Version 7.7`n`t`$a=1`n";Expected="#requires -Version 7.7`n`tSet-StrictMode -Version Latest`n`t`$a=1`n";Changes='StrictModeAdded'}
        @{Case='a statement after a function on its line';Text="#requires -Version 7.7`nfunction Get-A {}; `$a=1`n";Expected="#requires -Version 7.7`nfunction Get-A {}; Set-StrictMode -Version Latest`n`$a=1`n";Changes='StrictModeAdded'}
        @{Case='a later declaration alone on its line';Text="#requires -Version 7.7`n`$a=1`n  Set-StrictMode -Version Latest  `n`$b=2`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n`$b=2`n";Changes='StrictModeMoved'}
        @{Case='a later declaration on the last line, without a line break';Text="#requires -Version 7.7`n`$a=1`nSet-StrictMode -Version Latest";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`n";Changes='StrictModeMoved'}
        @{Case='a later declaration with CRLF';Text="#requires -Version 7.7`r`n`$a=1`r`nSet-StrictMode -Version Latest`r`n";Expected="#requires -Version 7.7`r`nSet-StrictMode -Version Latest`r`n`$a=1`r`n";Changes='StrictModeMoved'}
        @{Case='a later declaration that shares its line';Text="#requires -Version 7.7`n`$a=1; Set-StrictMode -Version Latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1; Set-StrictMode -Version Latest`n";Changes='StrictModeAdded'}
        @{Case='a later declaration with a comment';Text="#requires -Version 7.7`n`$a=1`nSet-StrictMode -Version Latest # x`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`nSet-StrictMode -Version Latest # x`n";Changes='StrictModeAdded'}
        @{Case='a lowercase first declaration';Text="#requires -Version 7.7`nset-strictmode -version latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`nset-strictmode -version latest`n";Changes='StrictModeAdded'}
        @{Case='a later lowercase declaration';Text="#requires -Version 7.7`n`$a=1`nset-strictmode -version latest`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`n`$a=1`nset-strictmode -version latest`n";Changes='StrictModeAdded'}
        @{Case='strict mode turned off first';Text="#requires -Version 7.7`nSet-StrictMode -Off`n";Expected="#requires -Version 7.7`nSet-StrictMode -Version Latest`nSet-StrictMode -Off`n";Changes='StrictModeAdded'}
        @{Case='a #! line, CRLF and a later declaration';Text="#!/usr/bin/env pwsh`r`n`$a=1`r`nSet-StrictMode -Version Latest`r`n";Expected="#!/usr/bin/env pwsh`r`n#requires -Version 7.7`r`nSet-StrictMode -Version Latest`r`n`$a=1`r`n";Changes='RequiresVersionAdded,StrictModeMoved'}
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
    ) {
        $result=ConvertTo-QuietStrictPowerShellSource -Text $Text -LatestVersion $latest
        $result.Text|Should -BeExactly $Text
        ($result.Changes -is [string[]])|Should -BeTrue
        $result.Changes.Count|Should -Be 0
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
                if($random.Next(2)){'#!/usr/bin/env pwsh'}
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
        @($output|Where-Object {$_ -is [Management.Automation.VerboseRecord] -and $_.Message -like 'Performing the operation *'}|ForEach-Object Message)|Should -Be @(
            "Performing the operation `"Rewrite the PowerShell source: RequiresVersionAdded, StrictModeAdded`" on target `"$([IO.Path]::Combine($root,'scripts/Bad.ps1'))`"."
            "Performing the operation `"Rewrite the PowerShell source: StrictModeMoved`" on target `"$([IO.Path]::Combine($root,'scripts/Late.ps1'))`"."
        )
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
            'scripts/Latin.ps1: EncodingInvalid'
            'scripts/Off.ps1: StrictModeOverridden line 4'
            'scripts/Quoted.ps1: RequiresVersionOutdated 7.6 < 7.7'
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
