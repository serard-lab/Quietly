#requires -Version 7.7
# The -TargetsOnly mode of the matrix entry point: it names the native Linux targets for the jobs that fan out over
# them, and reads neither an image declaration nor the registry. The registry mode runs on a copied scripts folder
# whose image planner and registry lookup are stubs, so it reaches neither Docker nor a registry.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Select-GitHubCiMatrix.ps1')
    $line='matrix={"include":[{"platform":"debian","rid":"linux-x64","runner":"ubuntu-26.04"},{"platform":"alpine","rid":"linux-musl-x64","runner":"ubuntu-26.04"},{"platform":"debian","rid":"linux-arm64","runner":"ubuntu-24.04-arm"},{"platform":"alpine","rid":"linux-musl-arm64","runner":"ubuntu-24.04-arm"}]}'
    # An empty directory as workspace: the mode must not need a checkout, and must leave it empty.
    $newCase={
        $case=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $workspace=[IO.Path]::Combine($case,'workspace')
        $null=[IO.Directory]::CreateDirectory($workspace)
        [pscustomobject]@{Workspace=$workspace;Output=[IO.Path]::Combine($case,'outputs.txt')}
    }
}

Describe 'Select-GitHubCiMatrix -TargetsOnly' {
    It 'appends the native Linux targets after the outputs already written, without a byte order mark' {
        $case=& $newCase
        [IO.File]::WriteAllText($case.Output,"existing=value`n",[Text.UTF8Encoding]::new($false))
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-TargetsOnly','-WorkspaceRoot',$case.Workspace,'-OutputPath',$case.Output) -Environment @{NO_COLOR='1'}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        [IO.File]::ReadAllText($case.Output)|Should -BeExactly ("existing=value`n"+$line+"`n")
        [IO.File]::ReadAllBytes($case.Output)[0]|Should -Be ([byte][char]'e')
        $result.Output|Should -Match 'GitHub Linux targets: linux-x64@ubuntu-26\.04, linux-musl-x64@ubuntu-26\.04, linux-arm64@ubuntu-24\.04-arm, linux-musl-arm64@ubuntu-24\.04-arm'
        @(Get-ChildItem -LiteralPath $case.Workspace -Force).Count|Should -Be 0 -Because 'the mode saves no selection and resolves no image'
    }

    It 'writes to GITHUB_OUTPUT when no output path is given' {
        $case=& $newCase
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-TargetsOnly','-WorkspaceRoot',$case.Workspace) -Environment @{NO_COLOR='1';GITHUB_OUTPUT=$case.Output}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        [IO.File]::ReadAllText($case.Output)|Should -BeExactly ($line+"`n")
    }

    It 'gives the workflows a matrix that GitHub can expand into one job per target' {
        $case=& $newCase
        $null=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-TargetsOnly','-OutputPath',$case.Output) -Environment @{NO_COLOR='1'}
        $matrix=([IO.File]::ReadAllText($case.Output).TrimEnd("`n") -creplace '\Amatrix=','')|ConvertFrom-Json
        @($matrix.include).Count|Should -Be 4
        foreach($row in $matrix.include){(@($row.PSObject.Properties.Name) -join ',')|Should -BeExactly 'platform,rid,runner'}
        (@($matrix.include.rid|Sort-Object -Unique)).Count|Should -Be 4
    }

    It 'writes nothing with WhatIf' {
        $case=& $newCase
        [IO.File]::WriteAllText($case.Output,"existing=value`n",[Text.UTF8Encoding]::new($false))
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-TargetsOnly','-OutputPath',$case.Output,'-WhatIf') -Environment @{NO_COLOR='1'}
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        [IO.File]::ReadAllText($case.Output)|Should -BeExactly "existing=value`n"
        ($result.Output -replace '\s+',' ')|Should -Match 'Write the native Linux target matrix to the GitHub outputs'
        $result.Output|Should -Not -Match 'GitHub Linux targets:'
    }

    It 'refuses a suite, whose image chains this mode never reads' {
        $case=& $newCase
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-TargetsOnly','-Suite','Core','-OutputPath',$case.Output) -Environment @{NO_COLOR='1'}
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'GitHubMatrixTargetsOnlyTakesNoSuite'
        [IO.File]::Exists($case.Output)|Should -BeFalse
    }

    It 'requires an output file' {
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-TargetsOnly') -Environment @{NO_COLOR='1';GITHUB_OUTPUT=''}
        $result.ExitCode|Should -Not -Be 0
        ($result.Output+$result.Error)|Should -Match 'GitHubOutputPathRequired'
    }
}

Describe 'Select-GitHubCiMatrix with a suite' {
    BeforeAll {
        # The planner stub records the suite it was asked for; the registry stub records what it was given and
        # publishes an image only for the targets listed in FIXTURE_PUBLISHED.
        $planner=@'
param($WorkspaceRoot,$RuntimeIdentifier,[string[]]$Suite,[switch]$PlanOnly)
if(!$PlanOnly){throw 'PlanOnlyRequired'}
[IO.File]::AppendAllText([IO.Path]::Combine($PSScriptRoot,'..','planner.log'),($RuntimeIdentifier+'|'+($Suite -join ',')+"`n"))
[pscustomobject]@{Rid=$RuntimeIdentifier;Platform=$(if($RuntimeIdentifier.Contains('-musl-')){'alpine'}else{'debian'})}
'@
        $registry=@'
function Get-QuietCiRegistryDigest {
    param($Plan,$Token,$Actor,[switch]$IncludeConfiguration)
    [IO.File]::AppendAllText([IO.Path]::Combine($PSScriptRoot,'..','..','registry.log'),($Plan.Rid+'|'+$Token+'|'+$Actor+'|'+$IncludeConfiguration.IsPresent+"`n"))
    if(@($env:FIXTURE_PUBLISHED -split ',') -ccontains $Plan.Rid){return [pscustomobject]@{Reference='ghcr.io/frenchexdev2/quietcli2-ci-'+$Plan.Rid+'@sha256:'+('b'*64)}}
    return $null
}
'@
        $newSelector={
            $case=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
            $scripts=[IO.Path]::Combine($case,'scripts')
            $null=Copy-QuietTestDirectory -Source ([IO.Path]::Combine((Get-QuietTestScriptsRoot),'lib')) -Destination ([IO.Path]::Combine($scripts,'lib'))
            Copy-Item -LiteralPath $entry -Destination $scripts
            [IO.File]::WriteAllText([IO.Path]::Combine($scripts,'New-CiSuiteImage.ps1'),$planner,[Text.UTF8Encoding]::new($false))
            [IO.File]::WriteAllText([IO.Path]::Combine($scripts,'lib','CiImages.psm1'),$registry,[Text.UTF8Encoding]::new($false))
            $output=[IO.Path]::Combine($case,'outputs.txt')
            [IO.File]::WriteAllText($output,"existing=value`n",[Text.UTF8Encoding]::new($false))
            [pscustomobject]@{Root=$case;Entry=[IO.Path]::Combine($scripts,'Select-GitHubCiMatrix.ps1');Checkout=[IO.Path]::Combine($case,'checkout');Output=$output}
        }
        $select={
            param($Case,[string]$Suite,[string]$Published='',[string[]]$Extra=@())
            Invoke-QuietTestScript -ScriptPath $Case.Entry -ArgumentList (@('-WorkspaceRoot',$Case.Checkout,'-Suite',$Suite,'-OutputPath',$Case.Output)+$Extra) -Environment @{NO_COLOR='1';FIXTURE_PUBLISHED=$Published;QUIETCLI_REGISTRY_TOKEN='token-value';GITHUB_ACTOR='actor-name'}
        }
        $readOutputs={
            param($Case)
            $values=[ordered]@{}
            foreach($line in [IO.File]::ReadAllText($Case.Output).TrimEnd("`n").Split("`n")){$at=$line.IndexOf('=');$values[$line.Substring(0,$at)]=$line.Substring($at+1)}
            $values
        }
    }

    It 'plans <Suite> on every target and falls back to local builds when no image is published' -ForEach @(@{Suite='Core'},@{Suite='Git'},@{Suite='Vagrant'},@{Suite='All'}) {
        $case=& $newSelector
        $result=& $select $case $Suite
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $outputs=& $readOutputs $case
        @($outputs.Keys)|Should -Be @('existing','container_matrix','docker_matrix','has_container','has_docker_container_runtime')
        $outputs['existing']|Should -BeExactly 'value'
        $outputs['has_container']|Should -BeExactly 'false'
        $outputs['has_docker_container_runtime']|Should -BeExactly 'true'
        @(($outputs['docker_matrix']|ConvertFrom-Json).include.rid)|Should -Be @('linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')
        $selection=[IO.File]::ReadAllText([IO.Path]::Combine($case.Checkout,'artifacts','github-matrix','selection.json'))|ConvertFrom-Json
        $selection.HasContainer|Should -BeFalse
        @($selection.Fallback.include).Count|Should -Be 4
        @([IO.File]::ReadAllLines([IO.Path]::Combine($case.Root,'planner.log'))|Sort-Object)|Should -Be @(@('linux-arm64','linux-musl-arm64','linux-musl-x64','linux-x64')|ForEach-Object {$_+'|'+$Suite})
        @([IO.File]::ReadAllLines([IO.Path]::Combine($case.Root,'registry.log'))|ForEach-Object {$_.Substring($_.IndexOf('|'))}|Sort-Object -Unique)|Should -Be @('|token-value|actor-name|True')
    }

    It 'runs the published images natively, except on Alpine ARM64' {
        $case=& $newSelector
        $result=& $select $case 'Core' 'linux-x64,linux-musl-arm64'
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        $outputs=& $readOutputs $case
        $outputs['has_container']|Should -BeExactly 'true'
        $container=($outputs['container_matrix']|ConvertFrom-Json).include
        @($container.rid)|Should -Be @('linux-x64')
        $container[0].image|Should -BeExactly ('ghcr.io/frenchexdev2/quietcli2-ci-linux-x64@sha256:'+('b'*64))
        @(($outputs['docker_matrix']|ConvertFrom-Json).include.rid)|Should -Be @('linux-arm64','linux-musl-x64','linux-musl-arm64')
    }

    It 'writes nothing and plans nothing with WhatIf' {
        $case=& $newSelector
        $result=& $select $case 'Core' '' @('-WhatIf')
        $result.ExitCode|Should -Be 0 -Because ($result.Output+$result.Error)
        [IO.File]::ReadAllText($case.Output)|Should -BeExactly "existing=value`n"
        [IO.Directory]::Exists($case.Checkout)|Should -BeFalse
        [IO.File]::Exists([IO.Path]::Combine($case.Root,'planner.log'))|Should -BeFalse
        ($result.Output -replace '\s+',' ')|Should -Match 'Resolve registry image identities and write GitHub matrix outputs'
    }
}
