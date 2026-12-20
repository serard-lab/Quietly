#requires -Version 7.7
# Contract between ci.yml, the reviewed host lock and Get-GitHubCiWindowsMatrix: production qualifies GA PowerShell
# in both hosting modes on native x64 and ARM64, and the next-version preview stays an explicit opt-in.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-QuietTestLibrary -Name GitHubCi
    $root=Get-QuietTestWorkspaceRoot
    # The pinned YAML parser shipped with Core.
    $null=[Reflection.Assembly]::LoadFrom([IO.Path]::Combine($root,'src','Core','src','Quietly','resources','yaml','YamlDotNet.dll'))
    $text=[IO.File]::ReadAllText([IO.Path]::Combine($root,'.github','workflows','ci.yml'),[Text.Encoding]::UTF8)
    $workflow=[YamlDotNet.Serialization.DeserializerBuilder]::new().Build().Deserialize($text)
    $lock=Get-Content -LiteralPath ([IO.Path]::Combine($root,'build','powershell-hosts.lock.json')) -Raw -Encoding utf8|ConvertFrom-Json
}

Describe 'Reviewed Windows host matrix' {
    It 'selects four GA rows and eight reports from the reviewed lock' {
        $selection=Get-GitHubCiWindowsMatrix -HostLock $lock
        $selection.WindowsTargets|Should -Be 4
        $selection.ExpectedReports|Should -Be 8
        @($selection.Matrix.include|Where-Object channel -cne 'stable')|Should -BeNullOrEmpty
    }

    It 'pins one stable <Rid> archive and runs it in <Mode> hosting with its own version and runtime' -ForEach @(
        @{Rid='win-x64';Mode='Process'}
        @{Rid='win-x64';Mode='InProcess'}
        @{Rid='win-arm64';Mode='Process'}
        @{Rid='win-arm64';Mode='InProcess'}
    ) {
        $hostSpec=@($lock.Hosts|Where-Object {$_.Rid -ceq $Rid -and $_.Channel -ceq 'stable'})
        $hostSpec|Should -HaveCount 1
        $hostSpec[0].SHA256|Should -MatchExactly '^[A-F0-9]{64}$'
        $row=@((Get-GitHubCiWindowsMatrix -HostLock $lock).Matrix.include|Where-Object {$_.rid -ceq $Rid -and $_.channel -ceq 'stable' -and $_.mode -ceq $Mode})
        $row|Should -HaveCount 1
        $row[0].host_version|Should -BeExactly $lock.StableVersion
        $row[0].runtime_major|Should -Be $hostSpec[0].RuntimeMajor
    }
}

Describe 'ci.yml consumption of the host matrix' {
    It 'keeps run_preview an opt-in boolean that defaults to false on <Trigger>' -ForEach @(
        @{Trigger='workflow_call'}
        @{Trigger='workflow_dispatch'}
    ) {
        $option=$workflow['on'][$Trigger]['inputs']['run_preview']
        $option|Should -Not -BeNullOrEmpty
        $option['type']|Should -BeExactly 'boolean'
        [string]$option['default']|Should -BeExactly 'false'
    }

    It 'plans the matrix from the lock, forwarding only the explicit preview input' {
        $planner=$workflow['jobs']['linux-matrix']
        $step=@($planner['steps']|Where-Object {[string]$_['id'] -ceq 'windows_matrix'})
        $step|Should -HaveCount 1
        [string]$step[0]['env']['INCLUDE_PREVIEW']|Should -BeExactly '${{ inputs.run_preview }}'
        [string]$step[0]['run']|Should -BeLike './scripts/Select-PowerShellCiMatrix.ps1 -IncludePreview:($env:INCLUDE_PREVIEW -ceq ''true'')*'
        [string]$planner['outputs']['windows_matrix']|Should -BeExactly '${{ steps.windows_matrix.outputs.windows_matrix }}'
        [string]$planner['outputs']['expected_reports']|Should -BeExactly '${{ steps.windows_matrix.outputs.expected_reports }}'
    }

    It 'runs the Windows job from the planned matrix' {
        [string]$workflow['jobs']['windows']['strategy']['matrix']|Should -BeExactly '${{ fromJson(needs.linux-matrix.outputs.windows_matrix) }}'
    }

    It 'makes the combined performance report expect every planned report' {
        $report=$workflow['jobs']['performance-results']
        $step=@($report['steps']|Where-Object {$_['env'] -and $_['env'].ContainsKey('EXPECTED_REPORTS')})
        $step|Should -HaveCount 1
        [string]$step[0]['env']['EXPECTED_REPORTS']|Should -BeExactly '${{ needs.linux-matrix.outputs.expected_reports }}'
        ([string]$step[0]['run']).Contains('-ExpectedReports ([int]$env:EXPECTED_REPORTS)')|Should -BeTrue
    }

    It 'requires the host matrix, Linux and performance evidence before qualification' {
        $needs=[string[]]@($workflow['jobs']['qualification-gate']['needs'])
        @($needs|Select-Object -Unique)|Should -HaveCount $needs.Count
        foreach($required in 'windows','linux-result','linux-matrix','performance-results'){$needs|Should -Contain $required}
    }
}
