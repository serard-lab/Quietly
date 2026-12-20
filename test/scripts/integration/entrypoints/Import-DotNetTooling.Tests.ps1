#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Import-DotNetTooling.ps1')
    $layout=[ordered]@{
        'scripts/Test-DotNetReadiness.ps1'='scripts/Test-DotNetReadiness.ps1'
        'scripts/Install-DotNet.ps1'='scripts/Install-DotNet.ps1'
        'scripts/Update-DotNetGlobalJson.ps1'='scripts/Update-DotNetGlobalJson.ps1'
        'scripts/DotNetReadiness.psm1'='scripts/lib/DotNetReadiness.psm1'
        'scripts/DotNetProvisioning.psm1'='scripts/lib/DotNetProvisioning.psm1'
        'Doc/Net/DotNetReadiness.md'='docs/README-dotnet-readiness.md'
        'Doc/Net/DotNetProvisioning.md'='docs/README-dotnet-provisioning.md'
    }
    # Writes the source tree with CRLF line endings, as a Windows checkout of the shared workspace has them.
    $newSource={param([string]$Name,[hashtable]$Text=@{})
        $root=[IO.Path]::Combine($TestDrive,$Name,'source')
        foreach($relative in $layout.Keys){
            $path=[IO.Path]::Combine($root,$relative)
            $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
            $content=if($Text.ContainsKey($relative)){$Text[$relative]}else{"# initial é`r`nsecond line`r`n"}
            [IO.File]::WriteAllText($path,$content,[Text.UTF8Encoding]::new($false))
        }
        $root
    }
    $import={param([string]$Source,[string]$Destination,[string[]]$Extra=@('-Confirm:$false'))
        Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-SourceWorkspace',$Source,'-DestinationRoot',$Destination)+$Extra)
    }
}

Describe 'Import-DotNetTooling' {
    It 'previews the copies and creates nothing under WhatIf' {
        $source=& $newSource 'preview'
        $destination=[IO.Path]::Combine($TestDrive,'preview','destination')
        $result=& $import $source $destination @('-WhatIf')
        $result.ExitCode|Should -Be 0 -Because $result.Error
        $result.Output|Should -Match 'DotNetReadiness'
        Test-Path -LiteralPath $destination|Should -BeFalse
    }

    It 'copies the seven sources into the repository layout as UTF-8 with LF' {
        $source=& $newSource 'copy'
        $destination=[IO.Path]::Combine($TestDrive,'copy','destination')
        $result=& $import $source $destination
        $result.ExitCode|Should -Be 0 -Because $result.Error
        foreach($target in $layout.Values){
            [IO.File]::ReadAllText([IO.Path]::Combine($destination,$target),[Text.Encoding]::UTF8)|Should -BeExactly "# initial é`nsecond line`n" -Because $target
        }
        @(Get-ChildItem -LiteralPath $destination -Recurse -File).Count|Should -Be 7
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($destination,'scripts')) -Filter '*.psm1' -File).Count|Should -Be 0
        [IO.File]::ReadAllBytes([IO.Path]::Combine($destination,'scripts/lib/DotNetReadiness.psm1'))[0]|Should -Not -Be 0xEF
    }

    It 'adapts the module paths of entry points and the checkout paths of libraries' {
        $source=& $newSource 'adapt' @{
            'scripts/Install-DotNet.ps1'="Import-Module (Join-Path `$PSScriptRoot 'DotNetReadiness.psm1')`nImport-Module (Join-Path `$PSScriptRoot 'DotNetProvisioning.psm1')`n"
            'scripts/DotNetProvisioning.psm1'="(Join-Path `$PSScriptRoot '../Net/FrenchExDev/global.json')`n(Join-Path `$PSScriptRoot '../Net/FrenchExDev/.dotnet')`n(Join-Path `$PSScriptRoot '../Net/FrenchExDev')`n(Join-Path `$PSScriptRoot '../PoSh/FrenchExDev/QuietCliEcosystem/FrenchExDev2.QuietCli.PoSh')`n"
            'Doc/Net/DotNetReadiness.md'="'DotNetReadiness.psm1' (Join-Path `$PSScriptRoot '../Net/FrenchExDev')`n"
        }
        $destination=[IO.Path]::Combine($TestDrive,'adapt','destination')
        $result=& $import $source $destination
        $result.ExitCode|Should -Be 0 -Because $result.Error
        [IO.File]::ReadAllText([IO.Path]::Combine($destination,'scripts/Install-DotNet.ps1'))|Should -BeExactly "Import-Module (Join-Path `$PSScriptRoot 'lib/DotNetReadiness.psm1')`nImport-Module (Join-Path `$PSScriptRoot 'lib/DotNetProvisioning.psm1')`n"
        [IO.File]::ReadAllText([IO.Path]::Combine($destination,'scripts/lib/DotNetProvisioning.psm1'))|Should -BeExactly "(Join-Path `$PSScriptRoot '../../global.json')`n(Join-Path `$PSScriptRoot '../../.dotnet')`n(Join-Path `$PSScriptRoot '../..')`n(Join-Path `$PSScriptRoot '../..')`n"
        [IO.File]::ReadAllText([IO.Path]::Combine($destination,'docs/README-dotnet-readiness.md'))|Should -BeExactly "'DotNetReadiness.psm1' (Join-Path `$PSScriptRoot '../Net/FrenchExDev')`n" -Because 'a guide is copied without path adaptation'
    }

    It 'preserves a maintained copy and still copies the missing files' {
        $source=& $newSource 'preserve'
        $destination=[IO.Path]::Combine($TestDrive,'preserve','destination')
        $maintained=New-QuietTestFile ([IO.Path]::Combine($destination,'scripts/lib/DotNetReadiness.psm1')) "# maintained copy`n"
        $result=& $import $source $destination
        $result.ExitCode|Should -Be 0 -Because $result.Error
        [IO.File]::ReadAllText($maintained)|Should -BeExactly "# maintained copy`n"
        @(Get-ChildItem -LiteralPath $destination -Recurse -File).Count|Should -Be 7
    }

    It 'refuses an incomplete source before copying anything' {
        $source=& $newSource 'missing'
        Remove-Item -LiteralPath ([IO.Path]::Combine($source,'Doc/Net/DotNetProvisioning.md'))
        $destination=[IO.Path]::Combine($TestDrive,'missing','destination')
        $result=& $import $source $destination
        $result.ExitCode|Should -Not -Be 0
        $result.Error+$result.Output|Should -Match 'Missing source: Doc/Net/DotNetProvisioning\.md'
        Test-Path -LiteralPath $destination|Should -BeFalse
    }
}
