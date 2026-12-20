#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:module=Import-QuietTestLibrary -Name 'RuntimeDiagnosis'
    $script:scriptsRoot=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($script:module.Path),'..'))
    $script:probe={
        param([hashtable]$Change=@{})
        $probe=@{SchemaVersion=1;Phase='Complete';Linux=$true;ProcessArchitecture='x64';OSArchitecture='x64';ElfMachine=62;FrameworkMajor=11;Libc='Gnu';RuntimeIdentifier='linux-x64'
            RawNative=@{Outcome='Success';HashMatches=$true};ExpectedNative=@{Outcome='Success';HashMatches=$true}}
        foreach($key in $Change.Keys){$probe[$key]=$Change[$key]}
        $probe
    }
    $script:observation={param([string]$Name,$Probe,[string]$Outcome='Success') @{Name=$Name;Outcome=$Outcome;Probe=$Probe}}
    $script:image=@{Architecture='amd64';Os='linux'}
    # ErrorAction Stop turns any error written while reading malformed or missing evidence into a test failure.
    $script:diagnose={param($Observations,$Image=$script:image,[string]$Rid='linux-x64') Get-QuietRuntimeDiagnosis -Image $Image -Observations $Observations -ExpectedRuntimeIdentifier $Rid -ErrorAction Stop}
    $script:inspect='Inspect retained startup/native-load diagnostics before choosing an image or code change.'
    $script:transcribe={
        param([scriptblock]$Action)
        $transcript=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=& $Action}finally{$null=Stop-Transcript}
        ([IO.File]::ReadAllText($transcript)) -replace '\s+',' '
    }
}

Describe 'Get-QuietRuntimeDiagnosis' {
    It 'observes no mismatch when the default host loads verified native assets' {
        $diagnosis=& $script:diagnose @(& $script:observation 'Default' (& $script:probe))
        $diagnosis.Decision|Should -BeExactly 'NoMismatchObserved'
        $diagnosis.SchemaVersion|Should -Be 1
        @($diagnosis.Findings)|Should -HaveCount 0
        @($diagnosis.NextSteps)|Should -HaveCount 0
        $diagnosis.UsableProbeCount|Should -Be 1
        @($diagnosis.ReportedRuntimeIdentifiers)|Should -Be @('linux-x64')
        $diagnosis.RecreateUnchangedContainerFixesIssue|Should -BeNullOrEmpty
        $diagnosis.WholeProductCompatibilityProven|Should -BeFalse
        $diagnosis.Qualification|Should -BeExactly 'DiagnosticOnly'
    }

    It 'accepts the musl ARM64 identity of its own target' {
        $probe=& $script:probe @{ProcessArchitecture='arm64';OSArchitecture='arm64';ElfMachine=[uint16]183;Libc='Musl';RuntimeIdentifier='linux-musl-arm64';SchemaVersion=[long]1;FrameworkMajor=[long]11}
        $diagnosis=Get-QuietRuntimeDiagnosis -Image @{Architecture='arm64';Os='linux'} -Observations @(& $script:observation 'Default' $probe) -ExpectedRuntimeIdentifier 'linux-musl-arm64' -ExpectedRuntimeMajor 11
        $diagnosis.Decision|Should -BeExactly 'NoMismatchObserved'
    }

    It 'reads parsed JSON reports like dictionaries' {
        $json=ConvertTo-Json -InputObject @(& $script:observation 'Default' (& $script:probe)) -Depth 6
        (Get-QuietRuntimeDiagnosis -Image ($script:image|ConvertTo-Json|ConvertFrom-Json) -Observations @($json|ConvertFrom-Json) -ExpectedRuntimeIdentifier 'linux-x64').Decision|Should -BeExactly 'NoMismatchObserved'
    }

    It 'reports an architecture mismatch from <Label>' -ForEach @(
        @{Label='the image';Image=@{Architecture='arm64';Os='linux'};Change=@{};Rid='linux-x64'}
        @{Label='the process';Image=@{Architecture='amd64';Os='linux'};Change=@{ProcessArchitecture='arm64'};Rid='linux-x64'}
        @{Label='the operating system';Image=@{Architecture='x64';Os='linux'};Change=@{OSArchitecture='arm64'};Rid='linux-x64'}
        @{Label='an amd64 image for an ARM64 target';Image=@{Architecture='amd64';Os='linux'};Change=@{ProcessArchitecture='arm64';OSArchitecture='arm64';ElfMachine=183};Rid='linux-arm64'}
        @{Label='an x64 image for an ARM64 target';Image=@{Architecture='x64';Os='linux'};Change=@{ProcessArchitecture='arm64';OSArchitecture='arm64';ElfMachine=183};Rid='linux-arm64'}
        @{Label='an x64 process on an ARM64 target';Image=@{Architecture='arm64';Os='linux'};Change=@{ProcessArchitecture='x64';OSArchitecture='arm64';ElfMachine=183};Rid='linux-arm64'}
        @{Label='an x64 image named in another case';Image=@{Architecture='AMD64';Os='linux'};Change=@{};Rid='linux-x64'}
        @{Label='an ARM64 image named in another case';Image=@{Architecture='ARM64';Os='linux'};Change=@{ProcessArchitecture='arm64';OSArchitecture='arm64';ElfMachine=183};Rid='linux-arm64'}
        @{Label='a process architecture in another case';Image=@{Architecture='amd64';Os='linux'};Change=@{ProcessArchitecture='X64'};Rid='linux-x64'}
        @{Label='an operating system architecture in another case';Image=@{Architecture='amd64';Os='linux'};Change=@{OSArchitecture='X64'};Rid='linux-x64'}
        @{Label='an x64 operating system on an ARM64 target';Image=@{Architecture='arm64';Os='linux'};Change=@{ProcessArchitecture='arm64';OSArchitecture='x64';ElfMachine=183};Rid='linux-arm64'}
    ) {
        $diagnosis=& $script:diagnose @(& $script:observation 'Default' (& $script:probe $Change)) $Image $Rid
        $diagnosis.Decision|Should -BeExactly 'ArchitectureMismatch'
        if($Label -like '*in another case'){$diagnosis.UsableProbeCount|Should -Be ($Label -like '*image*' ? 1 : 0)}
        $diagnosis.RecreateUnchangedContainerFixesIssue|Should -BeExactly $false
        $diagnosis.NextSteps|Should -Be @('Select a native image matching the requested architecture; do not waive the architecture guard.')
    }

    It 'accepts the <Name> image name of an x64 target' -ForEach @(@{Name='x64'},@{Name='amd64'}) {
        $diagnosis=& $script:diagnose @(& $script:observation 'Default' (& $script:probe)) @{Architecture=$Name;Os='linux'}
        $diagnosis.Decision|Should -BeExactly 'NoMismatchObserved'
    }

    It 'is inconclusive without a known linux image identity' -ForEach @(
        @{Image=@{Architecture='amd64';Os='windows'}}
        @{Image=@{Architecture='riscv64';Os='linux'}}
        @{Image=@{Architecture='amd64';Os='Linux'}}
        @{Image=$null}
    ) {
        (& $script:diagnose @(& $script:observation 'Default' (& $script:probe)) $Image).Decision|Should -BeExactly 'Inconclusive'
    }

    It 'separates an unavailable host from an incomplete probe' {
        (& $script:diagnose @()).Decision|Should -BeExactly 'HostUnavailable'
        (& $script:diagnose $null).Decision|Should -BeExactly 'HostUnavailable'
        # A failed default host with nothing usable is no bootstrap fault: no runtime root was shown to work.
        $failed=& $script:diagnose @(& $script:observation 'Default' (& $script:probe) 'Failed')
        $failed.Decision|Should -BeExactly 'HostUnavailable'
        $failed.BootstrapConfigurationProblem|Should -BeExactly $false
        @($failed.Findings)|Should -HaveCount 0
        $failed.NextSteps|Should -Be @($script:inspect)
        $failed.RecreateUnchangedContainerFixesIssue|Should -BeNullOrEmpty
        $incomplete=& $script:diagnose @(& $script:observation 'Default' (& $script:probe @{Phase='Startup'}))
        $incomplete.Decision|Should -BeExactly 'Inconclusive'
        $incomplete.NextSteps|Should -Be @($script:inspect)
        (& $script:diagnose @(& $script:observation 'Default' (& $script:probe @{SchemaVersion=2}))).Decision|Should -BeExactly 'Inconclusive'
    }

    It 'ignores a complete probe whose <Field> is <Value>' -ForEach @(
        @{Field='Linux';Value='true'}
        @{Field='ElfMachine';Value=183}
        @{Field='ElfMachine';Value='62'}
        @{Field='Libc';Value='Musl'}
        @{Field='Libc';Value='gnu'}
        @{Field='Phase';Value='complete'}
        @{Field='FrameworkMajor';Value=12}
        @{Field='RuntimeIdentifier';Value=''}
        @{Field='ProcessArchitecture';Value=$null}
    ) {
        $diagnosis=& $script:diagnose @(& $script:observation 'Default' (& $script:probe @{$Field=$Value}))
        $diagnosis.Decision|Should -BeExactly 'Inconclusive'
        $diagnosis.UsableProbeCount|Should -Be 0
    }

    It 'reads the outcome Success and the name Default in their exact case' {
        # An outcome in another case is no successful process at all.
        (& $script:diagnose @(& $script:observation 'Default' (& $script:probe) 'success')).Decision|Should -BeExactly 'HostUnavailable'
        # A host named default is not the default host: nothing was observed about it.
        (& $script:diagnose @(& $script:observation 'default' (& $script:probe))).Decision|Should -BeExactly 'Inconclusive'
        # Nor does its success clear a failed default host.
        (& $script:diagnose @((& $script:observation 'Default' $null 'Failed'),(& $script:observation 'default' (& $script:probe)))).Decision|Should -BeExactly 'BootstrapConfiguration'
    }

    It 'diagnoses a bootstrap fault when only an explicit runtime root works' {
        $diagnosis=& $script:diagnose @((& $script:observation 'Default' $null 'Failed'),(& $script:observation 'Explicit' (& $script:probe)))
        $diagnosis.Decision|Should -BeExactly 'BootstrapConfiguration'
        $diagnosis.BootstrapConfigurationProblem|Should -BeTrue
        $diagnosis.Findings|Should -Be @('DefaultHostFailsButExplicitRuntimeRootWorks')
        $diagnosis.NextSteps|Should -Be @('Correct the PowerShell runtime-root configuration; rebuild only if the image recipe changes.')
        $diagnosis.RecreateUnchangedContainerFixesIssue|Should -BeExactly $false
    }

    It 'diagnoses asset selection when the raw RID asset is missing but the expected asset loads' {
        $probe=& $script:probe @{RuntimeIdentifier='ubuntu.24.04-x64';RawNative=@{Outcome='Missing'}}
        $diagnosis=& $script:diagnose @(& $script:observation 'Default' $probe)
        $diagnosis.Decision|Should -BeExactly 'AssetSelection'
        $diagnosis.Findings|Should -Be @('ReportedRidDiffersFromRequestedPortableTarget','RawRidAssetMissingButExpectedAssetLoadsWithVerifiedHash')
        @($diagnosis.ReportedRuntimeIdentifiers)|Should -Be @('ubuntu.24.04-x64')
        $diagnosis.NextSteps|Should -Be @('Review raw-RID resource paths and CI identity comparisons; qualify any explicit portable-RID mapping before adopting it.')
        $diagnosis.RecreateUnchangedContainerFixesIssue|Should -BeExactly $false
        $combined=& $script:diagnose @((& $script:observation 'Default' $null 'Failed'),(& $script:observation 'Explicit' $probe))
        $combined.Decision|Should -BeExactly 'BootstrapAndAssetSelection'
        $combined.NextSteps|Should -Be @('Correct the PowerShell runtime-root configuration; rebuild only if the image recipe changes.','Review raw-RID resource paths and CI identity comparisons; qualify any explicit portable-RID mapping before adopting it.')
        $combined.RecreateUnchangedContainerFixesIssue|Should -BeExactly $false
    }

    It 'is inconclusive about a different RID whose raw asset still loads' {
        $diagnosis=& $script:diagnose @(& $script:observation 'Default' (& $script:probe @{RuntimeIdentifier='ubuntu.24.04-x64'}))
        $diagnosis.Decision|Should -BeExactly 'Inconclusive'
        $diagnosis.Findings|Should -Be @('ReportedRidDiffersFromRequestedPortableTarget')
    }

    It 'compares the reported RID and the raw outcome in their exact case' {
        $failed=& $script:diagnose @(& $script:observation 'Default' (& $script:probe @{RuntimeIdentifier='LINUX-X64';RawNative=@{Outcome='Failed';HashMatches=$true}}))
        $failed.Decision|Should -BeExactly 'Inconclusive'
        $failed.Findings|Should -Be @('ReportedRidDiffersFromRequestedPortableTarget')
        $missing=& $script:diagnose @(& $script:observation 'Default' (& $script:probe @{RuntimeIdentifier='ubuntu.24.04-x64';RawNative=@{Outcome='missing'}}))
        $missing.Decision|Should -BeExactly 'Inconclusive'
        $missing.AssetSelectionProblem|Should -BeExactly $false
    }

    It 'reports unusable native assets for <Label>' -ForEach @(
        @{Label='an expected asset outcome in another case';Change=@{ExpectedNative=@{Outcome='success';HashMatches=$true}}}
        @{Label='a raw asset outcome in another case';Change=@{RawNative=@{Outcome='success';HashMatches=$true}}}
        @{Label='an unverified expected asset';Change=@{ExpectedNative=@{Outcome='Success';HashMatches=$false}}}
        @{Label='a failed expected asset';Change=@{ExpectedNative=@{Outcome='Failed';HashMatches=$true}}}
        @{Label='a textual hash result';Change=@{ExpectedNative=@{Outcome='Success';HashMatches='true'}}}
        @{Label='a failed raw asset of the requested RID';Change=@{RawNative=@{Outcome='Failed';HashMatches=$true}}}
        @{Label='an unverified raw asset of the requested RID';Change=@{RawNative=@{Outcome='Success';HashMatches=$false}}}
    ) {
        $diagnosis=& $script:diagnose @(& $script:observation 'Default' (& $script:probe $Change))
        $diagnosis.Decision|Should -BeExactly 'NativeAssetsUnusable'
        $diagnosis.Findings|Should -Contain 'ExpectedNativeAssetNotSuccessfullyLoaded'
        $diagnosis.NextSteps|Should -Be @($script:inspect)
    }

    It 'is inconclusive without a default-host observation' {
        (& $script:diagnose @(& $script:observation 'Explicit' (& $script:probe))).Decision|Should -BeExactly 'Inconclusive'
    }

    It 'diagnoses asset selection for any generated Alpine identity of its own architecture' {
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
        $null=Invoke-QuietProperty -Name 'runtime-diagnosis-asset-selection' -Seed (Get-QuietTestSeed) -Count 200 -Generator {
            param($random)
            $arm=$random.Next(2) -eq 1;$suffix=if($arm){'arm64'}else{'x64'}
            [pscustomobject]@{Arm=$arm;Rid=('linux-musl-'+$suffix);Reported=('alpine.'+$random.Next(3,9)+'.'+$random.Next(0,30)+'-'+$suffix)}
        } -Property {
            param($case)
            $probe=& $script:probe @{RuntimeIdentifier=$case.Reported;Libc='Musl';ProcessArchitecture=$(if($case.Arm){'arm64'}else{'x64'});OSArchitecture=$(if($case.Arm){'arm64'}else{'x64'});ElfMachine=$(if($case.Arm){183}else{62});RawNative=@{Outcome='Missing';HashMatches=$true}}
            $result=& $script:diagnose @(& $script:observation 'Default' $probe) @{Architecture=$(if($case.Arm){'arm64'}else{'amd64'});Os='linux'} $case.Rid
            $result.Decision -ceq 'AssetSelection' -and $result.ReportedRuntimeIdentifiers[0] -ceq $case.Reported -and !$result.WholeProductCompatibilityProven
        }
    }

    It 'never reports a healthy host from a malformed <Field>' -ForEach @(
        @{Field='SchemaVersion'},@{Field='Phase'},@{Field='Linux'},@{Field='RuntimeIdentifier'},@{Field='ElfMachine'},@{Field='FrameworkMajor'},@{Field='Libc'}
    ) {
        $healthy=& $script:probe
        $random=[Random]::new((Get-QuietTestSeed))
        # A single-element array must stay an array, even when its element is otherwise valid.
        foreach($bad in @($null,@{},@('malformed',$random.Next().ToString()),'unrecognized',[object[]]@($healthy[$Field]))){
            $probe=& $script:probe;$probe[$Field]=$bad
            $result=& $script:diagnose @(& $script:observation 'Default' $probe)
            $result.Decision|Should -Not -BeExactly 'NoMismatchObserved' -Because "$Field=$($bad|ConvertTo-Json -Compress)"
            $result.WholeProductCompatibilityProven|Should -BeFalse
        }
    }

    It 'rejects a non-portable target and an unsupported runtime major' {
        {Get-QuietRuntimeDiagnosis -Image $script:image -Observations @() -ExpectedRuntimeIdentifier 'win-x64'}|Should -Throw
        {Get-QuietRuntimeDiagnosis -Image $script:image -Observations @() -ExpectedRuntimeIdentifier 'linux-x64' -ExpectedRuntimeMajor 10}|Should -Throw
    }
}

Describe 'Copy-QuietRuntimeProbeInputs' {
    It 'stages the probe and its libraries with their relative paths' {
        $destination=[IO.Path]::Combine($TestDrive,'probe-'+[guid]::NewGuid().ToString('N'))
        $result=Copy-QuietRuntimeProbeInputs -ScriptsRoot $script:scriptsRoot -Destination $destination -Confirm:$false
        $result.Files|Should -Be 5
        $result.Destination|Should -BeExactly $destination
        $copied=@(Get-ChildItem -LiteralPath $destination -Recurse -File|ForEach-Object {[IO.Path]::GetRelativePath($destination,$_.FullName).Replace('\','/')}|Sort-Object)
        $copied|Should -Be @('lib/BinaryHeaders.psm1','lib/Probe-ContainerRuntime.psm1','lib/RuntimeDiagnosis.psm1','lib/TextLines.psm1','Probe-ContainerRuntime.ps1')
        foreach($relative in $copied){
            (Get-FileHash -LiteralPath ([IO.Path]::Combine($destination,$relative))).Hash|Should -Be (Get-FileHash -LiteralPath ([IO.Path]::Combine($script:scriptsRoot,$relative))).Hash
        }
    }

    It 'stages every library the probe imports, so the guest can load it' {
        $destination=[IO.Path]::Combine($TestDrive,'closure-'+[guid]::NewGuid().ToString('N'))
        $null=Copy-QuietRuntimeProbeInputs -ScriptsRoot $script:scriptsRoot -Destination $destination -Confirm:$false
        $imports=foreach($file in Get-ChildItem -LiteralPath $destination -Recurse -File){
            $ast=[Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$null,[ref]$null)
            foreach($command in $ast.FindAll({param($node)$node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Import-Module'},$true)){
                $literal=[regex]::Match($command.Extent.Text,"Combine\(\`$PSScriptRoot,'([^']+)'\)")
                $literal.Success|Should -BeTrue -Because $command.Extent.Text
                [pscustomobject]@{Importer=$file.FullName;Target=[IO.Path]::GetFullPath([IO.Path]::Combine($file.DirectoryName,$literal.Groups[1].Value))}
            }
        }
        @($imports).Count|Should -BeGreaterThan 2
        foreach($import in $imports){[IO.File]::Exists($import.Target)|Should -BeTrue -Because ($import.Importer+' imports '+$import.Target)}
    }

    It 'copies nothing when an input is missing' {
        $source=[IO.Path]::Combine($TestDrive,'scripts-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($source,'Probe-ContainerRuntime.ps1')) '1'
        $destination=[IO.Path]::Combine($TestDrive,'probe-'+[guid]::NewGuid().ToString('N'))
        {Copy-QuietRuntimeProbeInputs -ScriptsRoot $source -Destination $destination -Confirm:$false}|Should -Throw -ExpectedMessage 'RuntimeProbeInputMissing: lib/Probe-ContainerRuntime.psm1'
        Test-Path -LiteralPath $destination|Should -BeFalse
    }

    It 'stages nothing under WhatIf' {
        $destination=[IO.Path]::Combine($TestDrive,'probe-'+[guid]::NewGuid().ToString('N'))
        & $script:transcribe {Copy-QuietRuntimeProbeInputs -ScriptsRoot $script:scriptsRoot -Destination $destination -WhatIf|Should -BeNullOrEmpty}|
            Should -BeLike ('*What if: Performing the operation "Stage the runtime probe and its library dependencies" on target "'+$destination+'"*')
        Test-Path -LiteralPath $destination|Should -BeFalse
    }
}
