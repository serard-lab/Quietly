#requires -Version 7.7
#ScriptsImpact: RequiresBuild
# The companion test modules load the orchestration helpers of scripts/lib privately: importing one in a clean process
# emits no warning and leaves the caller without those helpers, and inside Core.Tests they come from scripts/lib.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $root=Get-QuietTestWorkspaceRoot
    $helpers=@('Invoke-CiProcess','Write-WorkspaceJson','ConvertTo-QuietByteCount','Get-QuietWorkspaceProjects')
    $probe=[IO.Path]::Combine($TestDrive,'probe.ps1')
    [IO.File]::WriteAllText($probe,@'
param([string]$Root,[string]$Companion,[string]$OutputPath,[string]$Helpers)
$ErrorActionPreference='Stop'
$names=$Helpers.Split(',')
$result=[ordered]@{Before=@();Warnings=@();After=@();Sources=[ordered]@{};ByteCount=$null;Error=$null}
try{
    $result.Before=@($names|Where-Object {Test-Path ('Function:'+$_)})
    # The order of the test worker: each product, then its test module; companions require Core.Tests.
    $module=$null
    foreach($product in @('Core',$Companion)|Select-Object -Unique){
        $name=if($product -ceq 'Core'){'Quietly'}else{"Quietly.$product"}
        Import-Module ([IO.Path]::Combine($Root,"src/$product/src/$name/$name.psd1")) -ErrorAction Stop
        $warnings=@()
        $imported=Import-Module ([IO.Path]::Combine($Root,"src/$product/test/$name.Tests/$name.Tests.psd1")) -PassThru -DisableNameChecking -WarningVariable warnings -ErrorAction Stop 3>$null
        $result.Warnings+=@($warnings|ForEach-Object {$product+': '+[string]$_})
        if($product -ceq 'Core'){$module=$imported}
    }
    $result.After=@($names|Where-Object {Test-Path ('Function:'+$_)})
    if($Companion -ceq 'Core'){
        $inside=& $module {
            param($names)
            $sources=[ordered]@{}
            foreach($name in $names){$sources[$name]=[string](Get-Command $name -CommandType Function -ErrorAction Stop).ScriptBlock.File}
            [pscustomobject]@{Sources=$sources;ByteCount=(ConvertTo-QuietByteCount '1 KiB')}
        } $names
        $result.Sources=$inside.Sources;$result.ByteCount=$inside.ByteCount
    }
}catch{$result.Error=$_.Exception.Message}
[IO.File]::WriteAllText($OutputPath,($result|ConvertTo-Json -Depth 4),[Text.UTF8Encoding]::new($false))
'@,[Text.UTF8Encoding]::new($false))
    $run={
        param([string]$Companion)
        $output=[IO.Path]::Combine($TestDrive,$Companion+'-'+[guid]::NewGuid().ToString('N')+'.json')
        $process=Invoke-QuietTestScript -ScriptPath $probe -ArgumentList @($root,$Companion,$output,($helpers -join ',')) -Environment @{NO_COLOR='1'} -TimeoutSeconds 180
        $process.ExitCode|Should -Be 0 -Because ($process.Output+$process.Error)
        [IO.File]::ReadAllText($output)|ConvertFrom-Json -AsHashtable
    }
}

Describe 'Companion test module helpers' {
    It 'imports the <Companion> test module without warnings and without leaking the helpers' -ForEach @(@{Companion='Core'},@{Companion='Git'},@{Companion='Vagrant'}) {
        $result=& $run $Companion
        $result.Error|Should -BeNullOrEmpty
        @($result.Before)|Should -HaveCount 0 -Because 'the probe starts without the helpers'
        @($result.Warnings)|Should -HaveCount 0
        @($result.After)|Should -HaveCount 0 -Because 'the helpers stay private to the test module'
    }

    It 'resolves the helpers of Core.Tests from scripts/lib' {
        $result=& $run 'Core'
        $result.Error|Should -BeNullOrEmpty
        $library=[IO.Path]::GetFullPath([IO.Path]::Combine($root,'scripts','lib'))+[IO.Path]::DirectorySeparatorChar
        foreach($name in $helpers){
            $file=[string]$result.Sources[$name]
            $file|Should -Not -BeNullOrEmpty -Because $name
            [IO.Path]::GetFullPath($file).StartsWith($library,[StringComparison]::OrdinalIgnoreCase)|Should -BeTrue -Because "$name comes from $file"
            [IO.File]::ReadAllText($file)|Should -Match ('(?m)^function '+[regex]::Escape($name)+'\b')
        }
        $result.ByteCount|Should -Be 1024
    }
}
