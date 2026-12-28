#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name ReportPaths
    $workspace=[IO.Path]::Combine($TestDrive,'workspace')
    [void][IO.Directory]::CreateDirectory($workspace)
}

Describe 'Get-QuietReportRoot' {
    It 'keeps the CI artifact path contract' {
        Get-QuietReportRoot -WorkspaceRoot $workspace -Category 'mutation' -ContinuousIntegration $true |
            Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetFullPath($workspace),'artifacts','mutation'))
    }

    It 'stays in the ignored .tmp folder of the workspace outside CI' {
        Get-QuietReportRoot -WorkspaceRoot $workspace -Category 'mutation' -ContinuousIntegration $false |
            Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetFullPath($workspace),'.tmp','mutation'))
    }

    It 'separates local report roots for distinct workspaces' {
        $other=[IO.Path]::Combine($TestDrive,'other-workspace')
        [void][IO.Directory]::CreateDirectory($other)
        $first=Get-QuietReportRoot -WorkspaceRoot $workspace -Category 'tests' -ContinuousIntegration $false
        $second=Get-QuietReportRoot -WorkspaceRoot $other -Category 'tests' -ContinuousIntegration $false
        $first|Should -Not -BeExactly $second
    }

    It 'resolves a relative workspace against the current location' {
        Push-Location $TestDrive
        try {
            Get-QuietReportRoot -WorkspaceRoot 'workspace' -Category 'tests' -ContinuousIntegration $true |
                Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetFullPath($workspace),'artifacts','tests'))
        } finally { Pop-Location }
    }

    It 'defaults to CI paths when the CI environment says true' {
        $oldCi=$env:CI;$oldActions=$env:GITHUB_ACTIONS
        try {
            $env:CI='true';Remove-Item Env:GITHUB_ACTIONS -ErrorAction SilentlyContinue
            Get-QuietReportRoot -WorkspaceRoot $workspace -Category 'tests' |
                Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetFullPath($workspace),'artifacts','tests'))
            $env:CI='false';$env:GITHUB_ACTIONS='true'
            Get-QuietReportRoot -WorkspaceRoot $workspace -Category 'tests' |
                Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetFullPath($workspace),'artifacts','tests'))
        } finally {
            if($null -eq $oldCi){Remove-Item Env:CI -ErrorAction SilentlyContinue}else{$env:CI=$oldCi}
            if($null -eq $oldActions){Remove-Item Env:GITHUB_ACTIONS -ErrorAction SilentlyContinue}else{$env:GITHUB_ACTIONS=$oldActions}
        }
    }

    It 'stays local when <Variable> says true in another case' -ForEach @(@{Variable='CI'},@{Variable='GITHUB_ACTIONS'}) {
        $oldCi=$env:CI;$oldActions=$env:GITHUB_ACTIONS
        try {
            $env:CI='false';$env:GITHUB_ACTIONS='false'
            Set-Item -LiteralPath "Env:$Variable" -Value 'True'
            Get-QuietReportRoot -WorkspaceRoot $workspace -Category 'tests' |
                Should -BeExactly ([IO.Path]::Combine([IO.Path]::GetFullPath($workspace),'.tmp','tests'))
        } finally {
            if($null -eq $oldCi){Remove-Item Env:CI -ErrorAction SilentlyContinue}else{$env:CI=$oldCi}
            if($null -eq $oldActions){Remove-Item Env:GITHUB_ACTIONS -ErrorAction SilentlyContinue}else{$env:GITHUB_ACTIONS=$oldActions}
        }
    }

    It 'rejects category values that could escape the report directory' -ForEach @(
        @{Category='../outside'}
        @{Category='Uppercase'}
        @{Category='two words'}
        @{Category=''}
    ) {
        {Get-QuietReportRoot -WorkspaceRoot $workspace -Category $Category -ContinuousIntegration $true} |
            Should -Throw
    }

    It 'isolates generated Unicode workspaces locally and keeps their CI artifact path' {
        $temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
        $null=Invoke-QuietProperty -Name 'report-root-isolation' -Seed (Get-QuietTestSeed) -Count 200 -Generator {
            param($random)
            [IO.Path]::Combine($temp,'checkout-é-'+(New-QuietRandomString -Random $random -Alphabet 'abcé漢0123456789' -MinLength 1 -MaxLength 16))
        } -Property {
            param($root)
            $local=Get-QuietReportRoot $root tests -ContinuousIntegration $false
            $local -ceq [IO.Path]::Combine($root,'.tmp','tests') -and
                $local -cne (Get-QuietReportRoot $root tests -ContinuousIntegration $true) -and
                (Get-QuietReportRoot $root tests -ContinuousIntegration $true) -ceq [IO.Path]::Combine($root,'artifacts','tests') -and
                $local -ceq (Get-QuietReportRoot ($root+[IO.Path]::DirectorySeparatorChar) tests -ContinuousIntegration $false) -and
                $local -cne (Get-QuietReportRoot ($root+'-other') tests -ContinuousIntegration $false) -and
                $local -cne (Get-QuietReportRoot $root containers -ContinuousIntegration $false)
        }
    }

    It 'rejects generated path-like and non-ASCII categories in both modes' {
        $random=[Random]::new((Get-QuietTestSeed))
        $bad=@('../escape','/root','a/b','a\b','..','测试')+@(1..100|ForEach-Object {'../'+$random.Next()})
        foreach($category in $bad){
            foreach($ci in @($true,$false)){
                {Get-QuietReportRoot -WorkspaceRoot $workspace -Category $category -ContinuousIntegration $ci} | Should -Throw -Because "category '$category' must stay a single lowercase name"
            }
        }
    }
}
