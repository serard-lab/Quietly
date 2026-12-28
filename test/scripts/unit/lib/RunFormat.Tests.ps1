#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'RunFormat'
}

Describe 'Format-RunDuration' {
    It 'formats <Value> as <Expected>' -ForEach @(
        @{Value=$null;Expected='-'}
        @{Value=[double]::NaN;Expected='-'}
        @{Value=0;Expected='0ms'}
        @{Value=12;Expected='12ms'}
        @{Value=999.4;Expected='999ms'}
        @{Value=999.5;Expected='1s'}
        @{Value=59000;Expected='59s'}
        @{Value=60000;Expected='1m'}
        @{Value=90000;Expected='1m30s'}
        @{Value=7200000;Expected='2h'}
        @{Value=7500000;Expected='2h5m'}
        @{Value=7530000;Expected='2h5m'}
        @{Value=61000;Expected='1m1s'}
        @{Value=3599000;Expected='59m59s'}
        @{Value=3600000;Expected='1h'}
        @{Value=3660000;Expected='1h1m'}
        @{Value=216000000;Expected='60h'}
        @{Value=-0.6;Expected='-1ms'}
        @{Value=-12;Expected='-12ms'}
        @{Value=-90000;Expected='-1m30s'}
        @{Value='2500';Expected='2s'}
    ) {
        Format-RunDuration $Value|Should -BeExactly $Expected
    }

    It 'is symmetric around zero' {
        $null=Invoke-QuietProperty -Name 'duration sign symmetry' -Seed (Get-QuietTestSeed) -Count 200 -Generator {param($r) [double]($r.Next(1,100000000))} -Property {
            param($value) (Format-RunDuration (-$value)) -ceq ('-'+(Format-RunDuration $value))
        }
    }
}

Describe 'Format-RunDataSize' {
    It 'formats <Bytes> (signed <Signed>) as <Expected>' -ForEach @(
        @{Bytes=$null;Signed=$false;Expected='-'}
        @{Bytes=[double]::NaN;Signed=$true;Expected='-'}
        @{Bytes=0;Signed=$false;Expected='0.00 MiB'}
        @{Bytes=0;Signed=$true;Expected='+0.00 MiB'}
        @{Bytes=1048576;Signed=$false;Expected='1.00 MiB'}
        @{Bytes=1572864;Signed=$true;Expected='+1.50 MiB'}
        @{Bytes=10485760000;Signed=$false;Expected='10000.00 MiB'}
        @{Bytes=-1048576;Signed=$true;Expected='-1.00 MiB'}
        @{Bytes=-1048576;Signed=$false;Expected='-1.00 MiB'}
    ) {
        Format-RunDataSize -Bytes $Bytes -Signed:$Signed|Should -BeExactly $Expected
    }

    It 'uses the invariant culture' {
        $culture=[Globalization.CultureInfo]::CurrentCulture
        try{
            [Globalization.CultureInfo]::CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('fr-FR')
            Format-RunDataSize 1572864|Should -BeExactly '1.50 MiB'
        }finally{[Globalization.CultureInfo]::CurrentCulture=$culture}
    }
}

Describe 'Format-RunTable' {
    It 'renders a box-drawing table with right-aligned columns' {
        $lines=Format-RunTable -Headers @('Name','N') -Rows @(@('a','1'),@('bb','22')) -RightAligned @(1) -Width 80
        $lines|Should -Be @(
            '┌──────┬────┐'
            '│ Name │  N │'
            '├──────┼────┤'
            '│ a    │  1 │'
            '│ bb   │ 22 │'
            '└──────┴────┘')
    }

    It 'shrinks the widest columns with an ellipsis to fit the width' {
        $lines=Format-RunTable -Headers @('Key','Value') -Rows @(,@('abcdefghijkl','x')) -Width 15
        $lines[1]|Should -BeExactly '│ Key  │ Val… │'
        $lines[3]|Should -BeExactly '│ abc… │ x    │'
        $lines|ForEach-Object {$_.Length|Should -Be 15}
    }

    It 'narrows the first of two equally wide columns' {
        $lines=Format-RunTable -Headers @('abcdef','ghijkl') -Width 18
        $lines[1]|Should -BeExactly '│ abcd… │ ghijkl │'
    }

    It 'never shrinks a column below four characters, for a width of <Width>' -ForEach @(@{Width=5},@{Width=1}) {
        $lines=Format-RunTable -Headers @('Alpha','Beta') -Rows @() -Width $Width
        $lines[1]|Should -BeExactly '│ Alp… │ Beta │'
    }

    It 'cuts the cell <Text> to <Width> characters: <Expected>' -ForEach @(
        @{Text='abc';Width=0;Expected='…'}
        @{Text='abc';Width=1;Expected='…'}
        @{Text='abc';Width=2;Expected='a…'}
        @{Text='abc';Width=3;Expected='abc'}
        @{Text='abc';Width=5;Expected='abc  '}
    ) {
        $module=(Get-Command Format-RunTable -CommandType Function).Module
        & $module {param($Text,$Width) Format-RunCell -Text $Text -Width $Width} $Text $Width|Should -BeExactly $Expected
    }

    It 'keeps every line the same width for generated tables' {
        $null=Invoke-QuietProperty -Name 'table lines share one width' -Seed (Get-QuietTestSeed) -Count 60 -Generator {
            param($r)
            $columns=$r.Next(1,5)
            [pscustomobject]@{
                Width=$r.Next(10,120)
                Headers=@(1..$columns|ForEach-Object {New-QuietRandomString -Random $r -MaxLength 15})
                Rows=@(1..$r.Next(0,5)|ForEach-Object {,@(1..$columns|ForEach-Object {New-QuietRandomString -Random $r -MinLength 0 -MaxLength 30})})
            }
        } -Property {
            param($case)
            $lines=@(Format-RunTable -Headers $case.Headers -Rows $case.Rows -RightAligned @(0) -Width $case.Width)
            $lines.Count -eq $case.Rows.Count+4 -and @($lines|ForEach-Object {$_.Length}|Sort-Object -Unique).Count -eq 1
        }
    }

    It 'chooses an automatic width when none is given' {
        $lines=Format-RunTable -Headers @('A') -Rows @(,@('x'))
        $lines[0]|Should -BeExactly '┌───┐'
    }
}

Describe 'Format-RunTable console width' {
    BeforeAll {
        # Other libraries load their own RunFormat, so Mock -ModuleName would be ambiguous: the double replaces the probe
        # inside the instance that Format-RunTable resolves to and is restored after each use.
        $script:runFormat = (Get-Command Format-RunTable -CommandType Function).Module
        $script:withWidth = { param([scriptblock]$Probe, [scriptblock]$Action)
            & $script:runFormat { param($Double) $script:realWidth = ${function:script:Get-RunConsoleWidth}; ${function:script:Get-RunConsoleWidth} = $Double } $Probe
            try { & $Action } finally { & $script:runFormat { ${function:script:Get-RunConsoleWidth} = $script:realWidth } }
        }
    }

    It 'fits the console width when no width is given' {
        $lines = & $script:withWidth { 30 } { Format-RunTable -Headers @('Name', 'Value') -Rows @(, @(('x' * 80), 'y')) }
        @($lines | ForEach-Object { $_.Length } | Sort-Object -Unique) | Should -Be @(30)
    }

    It 'fits a console of one column' {
        $lines = & $script:withWidth { 1 } { Format-RunTable -Headers @('Alpha', 'Beta') }
        $lines[1] | Should -BeExactly '│ Alp… │ Beta │'
    }

    It 'falls back to 110 columns when <Case>' -ForEach @(
        @{ Case = 'the console reports no width'; Probe = { 0 } }
        @{ Case = 'the console cannot be queried'; Probe = { throw [IO.IOException]::new('no console') } }
    ) {
        $lines = & $script:withWidth $Probe { Format-RunTable -Headers @('Name', 'Value') -Rows @(, @(('x' * 200), 'y')) }
        @($lines | ForEach-Object { $_.Length } | Sort-Object -Unique) | Should -Be @(110)
    }

    It 'reports <Expected> for redirected output <Output>, redirected errors <ErrorStream> and window <Window>' -ForEach @(
        @{ Output = $true; ErrorStream = $false; Window = 'fails'; Expected = 0 }
        @{ Output = $false; ErrorStream = $true; Window = 'fails'; Expected = 0 }
        @{ Output = $false; ErrorStream = $false; Window = 80; Expected = 80 }
        @{ Output = $false; ErrorStream = $false; Window = -3; Expected = 0 }
    ) {
        # A redirected stream answers 0 without querying the window, which fails without a console.
        $read = if ($Window -is [string]) { { throw 'unexpected window query' } } else { { $Window }.GetNewClosure() }
        & $script:runFormat { param($Output, $ErrorStream, $Read) Get-RunConsoleWidth -OutputRedirected $Output -ErrorRedirected $ErrorStream -ReadWidth $Read } $Output $ErrorStream $read |
            Should -Be $Expected
    }

    It 'reads the redirection state of this process by default' {
        $expected = if ([Console]::IsOutputRedirected -or [Console]::IsErrorRedirected) { 0 } else { 80 }
        & $script:runFormat { Get-RunConsoleWidth -ReadWidth { 80 } } | Should -Be $expected
    }

    It 'asks the console when the output is a terminal' {
        # A test worker may have no console window: the query then fails, which Format-RunTable turns into 110.
        $width = try { & $script:runFormat { Get-RunConsoleWidth -OutputRedirected $false -ErrorRedirected $false } } catch { $_.Exception.GetBaseException() | Should -BeOfType [IO.IOException]; -1 }
        $width | Should -BeGreaterOrEqual -1
    }
}

Describe 'Format-RunCounters' {
    It 'sorts counters and renders .ms values as durations' {
        $lines=Format-RunCounters -Counters @{'zeta.ms'=90000;'alpha'=3;'beta.count'=12} -Width 80
        $lines[1]|Should -BeExactly '│ Counter    │ Value │'
        $lines[3]|Should -BeExactly '│ alpha      │     3 │'
        $lines[4]|Should -BeExactly '│ beta.count │    12 │'
        $lines[5]|Should -BeExactly '│ zeta.ms    │ 1m30s │'
    }
}

Describe 'ConvertTo-RunSingleQuoted' {
    It 'quotes <Value>' -ForEach @(
        @{Value='';Expected="''"}
        @{Value='plain';Expected="'plain'"}
        @{Value="it's";Expected="'it''s'"}
        @{Value="a‘b’c‚d‛e";Expected="'a‘‘b’’c‚‚d‛‛e'"}
        @{Value='$x `n';Expected="'`$x ``n'"}
    ) {
        ConvertTo-RunSingleQuoted $Value|Should -BeExactly $Expected
    }

    It 'rejects control characters' -ForEach @(@{Text="a`nb"},@{Text="a`tb"},@{Text="a$([char]0x7F)b"},@{Text="$([char]0)"}) {
        {ConvertTo-RunSingleQuoted $Text}|Should -Throw -ExpectedMessage 'RunLiteralControlCharacter'
    }

    It 'round-trips through the PowerShell parser without executing anything' {
        $null=Invoke-QuietProperty -Name 'single-quoted literal round trip' -Seed (Get-QuietTestSeed) -Count 300 -Generator {
            param($r) New-QuietRandomString -Random $r -Alphabet "ab'‘’‚‛`$`"(){}@;# " -MinLength 0 -MaxLength 20
        } -Property {
            param($text)
            $tokens=$null;$errors=$null
            $ast=[Management.Automation.Language.Parser]::ParseInput((ConvertTo-RunSingleQuoted $text),[ref]$tokens,[ref]$errors)
            $constant=$ast.Find({param($node) $node -is [Management.Automation.Language.StringConstantExpressionAst]},$true)
            $errors.Count -eq 0 -and $constant.StringConstantType -eq 'SingleQuoted' -and $constant.Value -ceq $text
        }
    }
}
