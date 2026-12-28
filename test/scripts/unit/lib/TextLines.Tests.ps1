#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'support', 'Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null = Import-QuietTestLibrary -Name 'TextLines'
    $script:seed = Get-QuietTestSeed
    # Line breaks, the characters ReplaceLineEndings would also rewrite, and ordinary text.
    $script:alphabet = "ab `r`n`t`f" + [char]0x85 + [char]0x2028 + [char]0x2029 + [char]0x0B + 'é'
}

Describe 'ConvertTo-QuietLfText' {
    It 'converts <Case>' -ForEach @(
        @{ Case = 'CRLF'; Text = "a`r`nb`r`n"; Expected = "a`nb`n" }
        @{ Case = 'a lone CR'; Text = "a`rb`r"; Expected = "a`nb`n" }
        @{ Case = 'CR CR LF'; Text = "a`r`r`nb"; Expected = "a`n`nb" }
        @{ Case = 'LF CR'; Text = "a`n`rb"; Expected = "a`n`nb" }
        @{ Case = 'LF only'; Text = "a`nb`n"; Expected = "a`nb`n" }
        @{ Case = 'an empty string'; Text = ''; Expected = '' }
        @{ Case = 'a null input'; Text = $null; Expected = '' }
    ) {
        ConvertTo-QuietLfText -Text $Text | Should -BeExactly $Expected
    }

    It 'keeps form feeds, NEL, vertical tabs and the Unicode separators' {
        $text = "a`fb" + [char]0x85 + 'c' + [char]0x2028 + 'd' + [char]0x2029 + 'e' + [char]0x0B + 'f'
        ConvertTo-QuietLfText $text | Should -BeExactly $text
    }

    It 'accepts the text from the pipeline position and returns one string' {
        $result = @(ConvertTo-QuietLfText "x`r`ny")
        $result.Count | Should -Be 1
        $result[0] | Should -BeOfType [string]
    }

    It 'never leaves a CR, keeps every other character in order and counts one LF per line break' {
        $null = Invoke-QuietProperty -Name 'lf-normalization' -Seed $seed -Count 300 -Generator {
            param($random)
            New-QuietRandomString -Random $random -Alphabet $alphabet -MinLength 0 -MaxLength 40
        } -Property {
            param($text)
            $result = ConvertTo-QuietLfText $text
            if ($result.Contains("`r")) { return $false }
            # Removing every line break from both sides leaves the same character sequence.
            if (($text -replace "[`r`n]", '') -cne ($result -replace "`n", '')) { return $false }
            # Each CRLF pair, lone CR and LF is exactly one LF.
            $breaks = [regex]::Matches($text, "`r`n|`r|`n").Count
            if (($result.ToCharArray() | Where-Object { $_ -eq "`n" }).Count -ne $breaks) { return $false }
            # Idempotent.
            (ConvertTo-QuietLfText $result) -ceq $result
        }
    }
}
