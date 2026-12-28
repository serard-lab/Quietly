#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:module=Import-QuietTestLibrary -Name 'RunProfileStore'
    $script:scriptsRoot=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($script:module.Path),'..'))
    $script:valid={@{SchemaVersion=1;Name='fast-run';Description='Quick';Script='Measure-Thing.ps1';Parameters=@{Count=3;Label="it's";Ratio=0.5;Flags=@('a','b');Enabled=$true}}}
    $script:newDirectory={[IO.Path]::Combine($TestDrive,'profiles-'+[guid]::NewGuid().ToString('N'))}
}

Describe 'Run profile locations and names' {
    It 'defaults to scripts/RunProfiles and scripts/' {
        Get-RunProfileDirectory|Should -BeExactly ([IO.Path]::Combine($script:scriptsRoot,'RunProfiles'))
        Get-RunScriptDirectory|Should -BeExactly $script:scriptsRoot
    }

    It 'normalizes explicit directories to full paths' {
        Get-RunProfileDirectory ([IO.Path]::Combine($TestDrive,'a','..','b'))|Should -BeExactly ([IO.Path]::Combine($TestDrive,'b'))
        Get-RunScriptDirectory ([IO.Path]::Combine($TestDrive,'c','.'))|Should -BeExactly ([IO.Path]::Combine($TestDrive,'c'))
    }

    It 'accepts <Name>: <Valid>' -ForEach @(
        @{Name='a';Valid=$true}
        @{Name='fast-run-2';Valid=$true}
        @{Name=('a'*64);Valid=$true}
        @{Name=('a'*65);Valid=$false}
        @{Name='-lead';Valid=$false}
        @{Name='Upper';Valid=$false}
        @{Name='under_score';Valid=$false}
        @{Name="name`n";Valid=$false}
        @{Name='';Valid=$false}
        @{Name=$null;Valid=$false}
    ) {
        Test-RunProfileName $Name|Should -Be $Valid
    }

    It 'builds a profile path only for a valid name' {
        $directory=& $script:newDirectory
        Get-RunProfilePath -Name 'fast' -Directory $directory|Should -BeExactly ([IO.Path]::Combine($directory,'fast.profile.psd1'))
        {Get-RunProfilePath -Name '../escape' -Directory $directory}|Should -Throw -ExpectedMessage "RunProfileInvalidName: '../escape'"
    }

    It 'lists valid profile names in ordinal order' {
        $directory=& $script:newDirectory
        foreach($name in 'zeta','alpha','Bad','b-2','notes'){$null=New-QuietTestFile ([IO.Path]::Combine($directory,$name+$(if($name -eq 'notes'){'.psd1'}else{'.profile.psd1'}))) '@{}'}
        Get-RunProfileNames -Directory $directory|Should -Be @('alpha','b-2','zeta')
        @(Get-RunProfileNames -Directory ([IO.Path]::Combine($directory,'missing')))|Should -HaveCount 0
    }
}

Describe 'Run profile values and schema' {
    It 'accepts the value <Label>: <Valid>' -ForEach @(
        @{Label='string';Value='x';Valid=$true}
        @{Label='empty string';Value='';Valid=$true}
        @{Label='bool';Value=$false;Valid=$true}
        @{Label='int';Value=3;Valid=$true}
        @{Label='long';Value=[long]5000000000;Valid=$true}
        @{Label='double';Value=1.5;Valid=$true}
        @{Label='NaN';Value=[double]::NaN;Valid=$false}
        @{Label='infinity';Value=[double]::PositiveInfinity;Valid=$false}
        @{Label='array';Value=@(1,'a',$true);Valid=$true}
        @{Label='array with null';Value=@(1,$null);Valid=$false}
        @{Label='null';Value=$null;Valid=$false}
        @{Label='hashtable';Value=@{};Valid=$false}
        @{Label='decimal';Value=[decimal]1;Valid=$false}
        @{Label='script block';Value={1};Valid=$false}
        @{Label='empty array';Value=@();Valid=$true}
        @{Label='nested array';Value=@(1,@(2,3));Valid=$false}
        @{Label='array holding one array';Value=[object[]]@(,[object[]]@('a'));Valid=$false}
        @{Label='array with NaN';Value=@(1,[double]::NaN);Valid=$false}
        @{Label='array with hashtable';Value=@('a',@{});Valid=$false}
    ) {
        Test-RunProfileValue $Value|Should -BeExactly $Valid
    }

    It 'accepts a valid profile and an expected name' {
        {Assert-RunProfile -Profile (& $script:valid) -ExpectedName 'fast-run'}|Should -Not -Throw
        $minimal=@{SchemaVersion=1;Name='m';Script='Get-X.ps1';Parameters=@{}}
        {Assert-RunProfile $minimal}|Should -Not -Throw
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='a non-hashtable';Change={param($p) [pscustomobject]$p};Error='RunProfileMalformed: not a hashtable'}
        @{Label='an unknown key';Change={param($p) $p.Extra=1;$p};Error='RunProfileUnknownKey: Extra'}
        @{Label='a key in the wrong case';Change={param($p) $p.Remove('Script');$p.script='A.ps1';$p};Error='RunProfileUnknownKey: script'}
        @{Label='a missing key';Change={param($p) $p.Remove('Parameters');$p};Error='RunProfileMissingKey: Parameters'}
        @{Label='a future schema';Change={param($p) $p.SchemaVersion=2;$p};Error='RunProfileUnsupportedSchema: 2'}
        @{Label='a non-integer schema';Change={param($p) $p.SchemaVersion='1';$p};Error='RunProfileUnsupportedSchema: 1'}
        @{Label='an invalid name';Change={param($p) $p.Name='Bad';$p};Error="RunProfileInvalidName: 'Bad'"}
        @{Label='a non-string name';Change={param($p) $p.Name=5;$p};Error="RunProfileInvalidName: '5'"}
        @{Label='a non-string description';Change={param($p) $p.Description=@('x');$p};Error='RunProfileInvalidDescription'}
        @{Label='a script outside the directory';Change={param($p) $p.Script='../Evil.ps1';$p};Error="RunProfileInvalidScript: '../Evil.ps1'"}
        @{Label='a non-ps1 script';Change={param($p) $p.Script='Run.psm1';$p};Error="RunProfileInvalidScript: 'Run.psm1'"}
        @{Label='an uppercase script suffix';Change={param($p) $p.Script='Run.PS1';$p};Error="RunProfileInvalidScript: 'Run.PS1'"}
        @{Label='non-hashtable parameters';Change={param($p) $p.Parameters=@('x');$p};Error='RunProfileInvalidParameters'}
        @{Label='an invalid parameter name';Change={param($p) $p.Parameters['with-dash']=1;$p};Error="RunProfileInvalidParameterName: 'with-dash'"}
        @{Label='a non-ASCII parameter initial';Change={param($p) $p.Parameters['Key']=1;$p};Error="RunProfileInvalidParameterName: 'Key'"}
        @{Label='a non-string parameter name';Change={param($p) $p.Parameters[1]=1;$p};Error="RunProfileInvalidParameterName: '1'"}
        @{Label='an unsupported value';Change={param($p) $p.Parameters.Bad=@{};$p};Error='RunProfileUnsupportedValue: Bad'}
    ) {
        $profileData=& $Change (& $script:valid)
        {Assert-RunProfile -Profile $profileData}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects a name that differs from the file name' {
        {Assert-RunProfile -Profile (& $script:valid) -ExpectedName 'other'}|Should -Throw -ExpectedMessage "RunProfileNameMismatch: file 'other' declares 'fast-run'"
        {Assert-RunProfile -Profile (& $script:valid) -ExpectedName 'FAST-RUN'}|Should -Throw -ExpectedMessage "RunProfileNameMismatch: file 'FAST-RUN' declares 'fast-run'"
    }
}

Describe 'Run profile source rendering' {
    It 'renders <Label> as <Expected>' -ForEach @(
        @{Label='a string';Value="it's";Expected="'it''s'"}
        @{Label='true';Value=$true;Expected='$true'}
        @{Label='false';Value=$false;Expected='$false'}
        @{Label='a negative int';Value=-3;Expected='-3'}
        @{Label='a long';Value=[long]5000000000;Expected='5000000000'}
        @{Label='an integral double';Value=2.0;Expected='2.0'}
        @{Label='a fractional double';Value=0.1;Expected='0.1'}
        @{Label='a double one step above unity';Value=[Math]::BitIncrement(1.0);Expected='1.0000000000000002'}
        @{Label='an exponent double';Value=1e20;Expected='1E+20'}
        @{Label='an array';Value=@(1,'a',$false);Expected="@(1, 'a', `$false)"}
        @{Label='an empty array';Value=@();Expected='@()'}
    ) {
        ConvertTo-RunProfileLiteral $Value|Should -BeExactly $Expected
    }

    It 'renders doubles independently of the current culture' {
        $culture=[Globalization.CultureInfo]::CurrentCulture
        try{
            [Globalization.CultureInfo]::CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            ConvertTo-RunProfileLiteral 1.25|Should -BeExactly '1.25'
        }finally{[Globalization.CultureInfo]::CurrentCulture=$culture}
    }

    It 'rejects <Label> with a coded error' -ForEach @(
        @{Label='null';Value=$null;Error='RunProfileUnsupportedValue: null'}
        @{Label='a hashtable';Value=@{};Error='RunProfileUnsupportedValue: System.Collections.Hashtable'}
        @{Label='a nested array';Value=@(1,@(2));Error='RunProfileUnsupportedValue: System.Object`[`]'}
        @{Label='a control character';Value="a`nb";Error='RunLiteralControlCharacter'}
    ) {
        {ConvertTo-RunProfileLiteral $Value}|Should -Throw -ExpectedMessage $Error
    }

    It 'renders the exact stored text with sorted parameters' {
        ConvertTo-RunProfileSource (& $script:valid)|Should -BeExactly (@(
            "# Run profile 'fast-run'. Data only: parsed in restricted language mode, never executed."
            '@{'
            '    SchemaVersion = 1'
            "    Name = 'fast-run'"
            "    Description = 'Quick'"
            "    Script = 'Measure-Thing.ps1'"
            '    Parameters = @{'
            '        Count = 3'
            '        Enabled = $true'
            "        Flags = @('a', 'b')"
            "        Label = 'it''s'"
            '        Ratio = 0.5'
            '    }'
            '}'
            '') -join "`n")
    }

    It 'omits an absent description and validates before rendering' {
        ConvertTo-RunProfileSource @{SchemaVersion=1;Name='m';Script='Get-X.ps1';Parameters=@{}}|Should -Not -Match 'Description'
        {ConvertTo-RunProfileSource @{SchemaVersion=1;Name='m';Script='Get-X.ps1'}}|Should -Throw -ExpectedMessage 'RunProfileMissingKey: Parameters'
    }
}

Describe 'Run profile files' {
    BeforeEach {
        $directory=& $script:newDirectory
    }

    It 'writes then reads back the same profile' {
        $path=Write-RunProfile -Profile (& $script:valid) -Directory $directory
        $path|Should -BeExactly ([IO.Path]::Combine($directory,'fast-run.profile.psd1'))
        [IO.File]::ReadAllBytes($path)[0]|Should -Be ([byte][char]'#')
        $read=Read-RunProfile $path
        $read.Parameters.Label|Should -BeExactly "it's"
        $read.Parameters.Flags|Should -Be @('a','b')
        ConvertTo-RunProfileSource $read|Should -BeExactly ([IO.File]::ReadAllText($path))
    }

    It 'refuses to replace an existing profile unless forced' {
        $path=Write-RunProfile -Profile (& $script:valid) -Directory $directory
        $changed=& $script:valid;$changed.Description='Changed'
        {Write-RunProfile -Profile $changed -Directory $directory}|Should -Throw -ExpectedMessage 'RunProfileExists: fast-run'
        (Read-RunProfile $path).Description|Should -BeExactly 'Quick'
        $null=Write-RunProfile -Profile $changed -Directory $directory -Force
        (Read-RunProfile $path).Description|Should -BeExactly 'Changed'
    }

    It 'writes nothing for an invalid profile' {
        $bad=& $script:valid;$bad.Parameters.Bad=@{}
        {Write-RunProfile -Profile $bad -Directory $directory}|Should -Throw -ExpectedMessage 'RunProfileUnsupportedValue: Bad'
        Test-Path -LiteralPath $directory|Should -BeFalse
    }

    It 'round-trips generated profiles' {
        $null=Invoke-QuietProperty -Name 'profile write/read round trip' -Seed (Get-QuietTestSeed) -Count 40 -Generator {
            param($r)
            $parameters=@{}
            foreach($index in 1..$r.Next(0,6)){
                $value=switch($r.Next(0,5)){
                    0{New-QuietRandomString -Random $r -Alphabet "abc '‘`$" -MinLength 0 -MaxLength 8}
                    1{$r.Next(-1000,1000)}
                    2{$r.Next(0,2) -eq 1}
                    3{[Math]::Round($r.NextDouble()*1000-500,3)}
                    4{,@(1..$r.Next(1,4)|ForEach-Object {$r.Next(0,9)})}
                }
                $parameters['P'+$index]=$value
            }
            @{SchemaVersion=1;Name=('p'+$r.Next(0,100000));Script='Get-X.ps1';Parameters=$parameters}
        } -Property {
            param($profileData)
            $path=Write-RunProfile -Profile $profileData -Directory $directory -Force
            $read=Read-RunProfile $path
            (ConvertTo-RunProfileSource $read) -ceq (ConvertTo-RunProfileSource $profileData)
        }
    }

    It 'rejects a file that <Label>' -ForEach @(
        @{Label='runs a command';Name='cmd';Text="@{SchemaVersion=1;Name='cmd';Script='A.ps1';Parameters=@{A=(Get-Date)}}";Error='RunProfileNotDataOnly: cmd (?*)'}
        @{Label='reads a variable';Name='var';Text="@{SchemaVersion=1;Name='var';Script='A.ps1';Parameters=@{A=`$env:PATH}}";Error='RunProfileNotDataOnly: var (?*)'}
        @{Label='does not parse';Name='broken';Text='@{';Error='RunProfileNotDataOnly: broken (?*)'}
        @{Label='yields two values';Name='two';Text='@{}; @{}';Error='RunProfileMalformed: two yields 2 values'}
        @{Label='yields nothing';Name='none';Text='';Error='RunProfileMalformed: none yields 0 values'}
        @{Label='holds a nested array';Name='deep';Text="@{SchemaVersion=1;Name='deep';Script='A.ps1';Parameters=@{A=@(1,@(2,3))}}";Error='RunProfileUnsupportedValue: A'}
        @{Label='holds a null parameter';Name='nil';Text="@{SchemaVersion=1;Name='nil';Script='A.ps1';Parameters=@{A=`$null}}";Error='RunProfileUnsupportedValue: A'}
        @{Label='declares another name';Name='file';Text="@{SchemaVersion=1;Name='other';Script='A.ps1';Parameters=@{}}";Error="RunProfileNameMismatch: file 'file' declares 'other'"}
    ) {
        $path=New-QuietTestFile ([IO.Path]::Combine($directory,$Name+'.profile.psd1')) $Text
        {Read-RunProfile $path}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects a file that is not valid UTF-8' {
        # A lenient decoder would turn the 0xFF byte into U+FFFD and accept the file.
        $bytes=[Collections.Generic.List[byte]][Text.Encoding]::ASCII.GetBytes("@{SchemaVersion=1;Name='latin';Script='A.ps1';Parameters=@{A='x'}}")
        $bytes.Insert($bytes.IndexOf([byte][char]'x'),[byte]0xFF)
        $path=New-QuietTestFile ([IO.Path]::Combine($directory,'latin.profile.psd1')) ''
        [IO.File]::WriteAllBytes($path,$bytes.ToArray())
        $failure=try{$null=Read-RunProfile $path;$null}catch{$_.Exception.GetBaseException()}
        $failure|Should -BeOfType [Text.DecoderFallbackException]
    }

    It 'reads the boolean constants of a data-only file' {
        $path=New-QuietTestFile ([IO.Path]::Combine($directory,'flags.profile.psd1')) "@{SchemaVersion=1;Name='flags';Script='A.ps1';Parameters=@{On=`$true;Off=`$false}}"
        $read=Read-RunProfile $path
        $read.Parameters.On|Should -BeExactly $true
        $read.Parameters.Off|Should -BeExactly $false
    }

    It 'rejects a file without the profile suffix' {
        $path=New-QuietTestFile ([IO.Path]::Combine($directory,'plain.psd1')) '@{}'
        {Read-RunProfile $path}|Should -Throw -ExpectedMessage 'RunProfileInvalidFileName: plain.psd1'
    }

    It 'never executes code from a profile file' {
        $marker=[IO.Path]::Combine($TestDrive,'executed-'+[guid]::NewGuid().ToString('N'))
        $path=New-QuietTestFile ([IO.Path]::Combine($directory,'evil.profile.psd1')) "@{SchemaVersion=1;Name='evil';Script='A.ps1';Parameters=@{A=`$([IO.File]::WriteAllText('$marker','x'))}}"
        {Read-RunProfile $path}|Should -Throw -ExpectedMessage 'RunProfileNotDataOnly: evil*'
        Test-Path -LiteralPath $marker|Should -BeFalse
    }
}

Describe 'Run profile execution helpers' {
    It 'merges caller arguments over profile parameters without changing the profile' {
        $profileData=& $script:valid
        $merged=Merge-RunProfileArguments -Profile $profileData -Arguments @{Count=9;Extra='x'}
        $merged.Count|Should -Be 9
        $merged.Extra|Should -BeExactly 'x'
        $merged.Label|Should -BeExactly "it's"
        $profileData.Parameters.Count|Should -Be 3
        (Merge-RunProfileArguments -Profile $profileData).Keys.Count|Should -Be 5
    }

    It 'resolves the target script inside the script directory' {
        $scripts=& $script:newDirectory
        $target=New-QuietTestFile ([IO.Path]::Combine($scripts,'Measure-Thing.ps1')) 'param([int]$Count,[string]$Label)'
        Resolve-RunProfileTarget -Profile (& $script:valid) -ScriptDirectory $scripts|Should -BeExactly $target
        $missing=& $script:valid;$missing.Script='Get-Missing.ps1'
        {Resolve-RunProfileTarget -Profile $missing -ScriptDirectory $scripts}|Should -Throw -ExpectedMessage 'RunProfileTargetNotFound: Get-Missing.ps1'
    }

    It 'checks parameter names against the target declaration without running it' {
        $marker=[IO.Path]::Combine($TestDrive,'target-ran-'+[guid]::NewGuid().ToString('N'))
        $target=New-QuietTestFile ([IO.Path]::Combine((& $script:newDirectory),'Measure-Thing.ps1')) "param([int]`$Count,[string]`$Label)`n[IO.File]::WriteAllText('$marker','x')"
        {Assert-RunTargetParameters -TargetPath $target -Parameters @{Count=1;Label='x'}}|Should -Not -Throw
        {Assert-RunTargetParameters -TargetPath $target -Parameters @{Count=1;Ratio=2}}|Should -Throw -ExpectedMessage 'RunProfileUnknownParameter: Ratio (target Measure-Thing.ps1)'
        Test-Path -LiteralPath $marker|Should -BeFalse
    }
}
