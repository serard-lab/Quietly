#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'TestCaseMetadata'
    $script:unit={@{TestKind='Unit';Dependencies=@()}}
    $script:integration={@{TestKind='Integration';Dependencies=@('FileSystem')}}
    $script:runner={
        param([string]$Body,[string]$Name='Invoke-QuietBoxTests')
        New-QuietTestFile ([IO.Path]::Combine($TestDrive,'runner-'+[guid]::NewGuid().ToString('N'),'Box.Tests.psm1')) "function $Name {`n`$cases=@{}`n$Body`n}"
    }
    $script:metadata="`$caseMetadata=@{alpha=@{TestKind='Unit';Dependencies=@()};extra=@{TestKind='Integration';Dependencies=@('FileSystem','GitProcess');EnabledWhen='QUIETLY_BOX_EXTRA=1'}}"
}

Describe 'Assert-QuietTestCaseMetadata' {
    It 'accepts complete unit and integration classifications' {
        $metadata=@{a=(& $script:unit);b=@{TestKind='Integration';Dependencies=@('NativeProcess','EngineState');NativeTransport='OwnedFixture';EnabledWhen='QUIETLY_X=1'}}
        {Assert-QuietTestCaseMetadata -CaseNames @('a','b') -Metadata $metadata}|Should -Not -Throw
    }

    It 'accepts the dependency <_>' -ForEach @('FileSystem','NativeProcess','GitProcess','DotNetBuild','EngineState','ProcessEnvironment') {
        {Assert-QuietTestCaseMetadata -CaseNames @('a') -Metadata @{a=@{TestKind='Integration';Dependencies=@($_)}}}|Should -Not -Throw
    }

    It 'accepts the native transport <_>' -ForEach @('Stubbed','OwnedFixture') {
        {Assert-QuietTestCaseMetadata -CaseNames @('a') -Metadata @{a=@{TestKind='Unit';Dependencies=@();NativeTransport=$_}}}|Should -Not -Throw
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='a duplicate case';Names=@('a','A');Metadata={@{a=(& $script:unit)}};Error='TestCaseMetadataDuplicate: A'}
        @{Label='a blank case';Names=@(' ');Metadata={@{}};Error='TestCaseMetadataDuplicate:  '}
        @{Label='a case without metadata';Names=@('a','b');Metadata={@{a=(& $script:unit)}};Error='TestCaseMetadataMissing: b'}
        @{Label='a metadata key in another case';Names=@('a');Metadata={@{A=(& $script:unit)}};Error='TestCaseMetadataMissing: a'}
        @{Label='a non-hashtable entry';Names=@('a');Metadata={@{a='Unit'}};Error='TestCaseMetadataKindInvalid: a'}
        @{Label='an unknown kind';Names=@('a');Metadata={@{a=@{TestKind='unit';Dependencies=@()}}};Error='TestCaseMetadataKindInvalid: a'}
        @{Label='a missing kind';Names=@('a');Metadata={@{a=@{Dependencies=@()}}};Error='TestCaseMetadataKindInvalid: a'}
        @{Label='missing dependencies';Names=@('a');Metadata={@{a=@{TestKind='Unit'}}};Error='TestCaseMetadataDependenciesInvalid: a'}
        @{Label='scalar dependencies';Names=@('a');Metadata={@{a=@{TestKind='Integration';Dependencies='FileSystem'}}};Error='TestCaseMetadataDependenciesInvalid: a'}
        @{Label='an unknown dependency';Names=@('a');Metadata={@{a=@{TestKind='Integration';Dependencies=@('Network')}}};Error='TestCaseMetadataDependenciesInvalid: a'}
        @{Label='a dependency in another case';Names=@('a');Metadata={@{a=@{TestKind='Integration';Dependencies=@('filesystem')}}};Error='TestCaseMetadataDependenciesInvalid: a'}
        @{Label='a repeated dependency';Names=@('a');Metadata={@{a=@{TestKind='Integration';Dependencies=@('FileSystem','FileSystem')}}};Error='TestCaseMetadataDependenciesInvalid: a'}
        @{Label='a unit test with effects';Names=@('a');Metadata={@{a=@{TestKind='Unit';Dependencies=@('FileSystem')}}};Error='TestCaseMetadataUnitHasDependencies: a'}
        @{Label='an integration test without effects';Names=@('a');Metadata={@{a=@{TestKind='Integration';Dependencies=@()}}};Error='TestCaseMetadataIntegrationNeedsDependencies: a'}
        @{Label='an unknown field';Names=@('a');Metadata={@{a=@{TestKind='Unit';Dependencies=@();Owner='me'}}};Error='TestCaseMetadataFieldInvalid: a / Owner'}
        @{Label='a field in another case';Names=@('a');Metadata={@{a=@{testkind='Unit';Dependencies=@()}}};Error='TestCaseMetadataFieldInvalid: a / testkind'}
        @{Label='a transport in another case';Names=@('a');Metadata={@{a=@{TestKind='Unit';Dependencies=@();NativeTransport='stubbed'}}};Error='TestCaseMetadataTransportInvalid: a'}
        @{Label='an unknown transport';Names=@('a');Metadata={@{a=@{TestKind='Unit';Dependencies=@();NativeTransport='Real'}}};Error='TestCaseMetadataTransportInvalid: a'}
        @{Label='a condition outside the Quietly namespace';Names=@('a');Metadata={@{a=@{TestKind='Unit';Dependencies=@();EnabledWhen='PATH=1'}}};Error='TestCaseMetadataConditionInvalid: a'}
        @{Label='a condition with another value';Names=@('a');Metadata={@{a=@{TestKind='Unit';Dependencies=@();EnabledWhen='QUIETLY_X=yes'}}};Error='TestCaseMetadataConditionInvalid: a'}
        @{Label='a condition in lower case';Names=@('a');Metadata={@{a=@{TestKind='Unit';Dependencies=@();EnabledWhen='quietly_x=1'}}};Error='TestCaseMetadataConditionInvalid: a'}
        @{Label='an orphan entry that differs by case only';Names=@('a');Metadata={'{"a":{"TestKind":"Unit","Dependencies":[]},"A":{"TestKind":"Unit","Dependencies":[]}}'|ConvertFrom-Json -AsHashtable};Error='TestCaseMetadataOrphan: A'}
        @{Label='an orphan entry';Names=@('a');Metadata={@{a=(& $script:unit);z=(& $script:unit)}};Error='TestCaseMetadataOrphan: z'}
    ) {
        {Assert-QuietTestCaseMetadata -CaseNames $Names -Metadata (& $Metadata)}|Should -Throw -ExpectedMessage $Error
    }
}

Describe 'Get-QuietTestCaseInventory' {
    It 'reads literal registrations, guarded registrations and metadata without running the runner' {
        $marker=[IO.Path]::Combine($TestDrive,'ran-'+[guid]::NewGuid().ToString('N'))
        $path=& $script:runner (@(
            "[IO.File]::WriteAllText('$marker','x')"
            "`$cases['alpha']={1}"
            "if(`$env:QUIETLY_BOX_EXTRA -eq '1'){`$cases['extra']={2}}"
            $script:metadata
        ) -join "`n")
        $inventory=Get-QuietTestCaseInventory -Path $path -RunnerName 'Invoke-QuietBoxTests'
        $inventory.CaseNames|Should -Be @('alpha','extra')
        $inventory.Count|Should -Be 2
        $inventory.Metadata.extra.EnabledWhen|Should -BeExactly 'QUIETLY_BOX_EXTRA=1'
        Test-Path -LiteralPath $marker|Should -BeFalse
    }

    It 'adds the literal registrations of declared helper sources' {
        $path=& $script:runner (@(
            "`$cases['alpha']={1}"
            'foreach($entry in $helper.GetEnumerator()){$cases[$entry.Key]=$entry.Value}'
            "`$caseMetadata=@{alpha=@{TestKind='Unit';Dependencies=@()};helped=@{TestKind='Unit';Dependencies=@()}}"
        ) -join "`n")
        $helper=New-QuietTestFile ([IO.Path]::Combine([IO.Path]::GetDirectoryName($path),'Cases.ps1')) "`$other=1`n`$cases['helped']={3}"
        (Get-QuietTestCaseInventory -Path $path -RunnerName 'Invoke-QuietBoxTests' -CaseSources @($helper)).CaseNames|Should -Be @('alpha','helped')
    }

    It 'keeps the guard of a helper registration' {
        $path=& $script:runner (@(
            'foreach($entry in $helper.GetEnumerator()){$cases[$entry.Key]=$entry.Value}'
            "`$caseMetadata=@{helped=@{TestKind='Unit';Dependencies=@();EnabledWhen='QUIETLY_BOX_HELPED=1'}}"
        ) -join "`n")
        $helper=New-QuietTestFile ([IO.Path]::Combine([IO.Path]::GetDirectoryName($path),'Cases.ps1')) "if(`$env:QUIETLY_BOX_HELPED -eq '1'){`$cases['helped']={3}}"
        (Get-QuietTestCaseInventory -Path $path -RunnerName 'Invoke-QuietBoxTests' -CaseSources @($helper)).Metadata.helped.EnabledWhen|Should -BeExactly 'QUIETLY_BOX_HELPED=1'
    }

    It 'reads the variables of the catalogue without regard to case, as PowerShell does' {
        $path=& $script:runner (@(
            "`$Cases['alpha']={1}"
            'foreach($entry in $helper.GetEnumerator()){$cases[$entry.Key]=$entry.Value}'
            "`$CaseMetadata=@{alpha=@{TestKind='Unit';Dependencies=@()};helped=@{TestKind='Unit';Dependencies=@()}}"
        ) -join "`n")
        $helper=New-QuietTestFile ([IO.Path]::Combine([IO.Path]::GetDirectoryName($path),'Cases.ps1')) "`$Cases['helped']={3}"
        (Get-QuietTestCaseInventory -Path $path -RunnerName 'Invoke-QuietBoxTests' -CaseSources @($helper)).CaseNames|Should -Be @('alpha','helped')
    }

    It 'registers a literal case whose value comes from an entry' {
        $path=& $script:runner (@(
            "`$cases['alpha']=`$entry.Value"
            "`$caseMetadata=@{alpha=@{TestKind='Unit';Dependencies=@()};helped=@{TestKind='Unit';Dependencies=@()}}"
        ) -join "`n")
        $helper=New-QuietTestFile ([IO.Path]::Combine([IO.Path]::GetDirectoryName($path),'Cases.ps1')) "`$cases['helped']={3}"
        (Get-QuietTestCaseInventory -Path $path -RunnerName 'Invoke-QuietBoxTests' -CaseSources @($helper)).CaseNames|Should -Be @('alpha','helped')
    }

    It 'refuses the forwarding loop <Loop>, which is not written as reviewed' -ForEach @(
        @{Loop='$cases[$entry.key]=$entry.Value'}
        @{Loop='$cases[$entry.Key]=$entry.value'}
        @{Loop='$cases[$entry.Key]+=$entry.Value'}
    ) {
        $path=& $script:runner "$Loop`n`$caseMetadata=@{helped=@{TestKind='Unit';Dependencies=@()}}"
        $helper=New-QuietTestFile ([IO.Path]::Combine([IO.Path]::GetDirectoryName($path),'Cases.ps1')) "`$cases['helped']={3}"
        {Get-QuietTestCaseInventory -Path $path -RunnerName 'Invoke-QuietBoxTests' -CaseSources @($helper)}|Should -Throw -ExpectedMessage 'TestCaseMetadataRegistrationMustBeLiteral'
    }

    It 'refuses a helper that is not valid UTF-8<Label>' -ForEach @(@{Label='';Prefix=[byte[]]@()},@{Label=' after a byte order mark';Prefix=[byte[]](0xEF,0xBB,0xBF)}) {
        $path=& $script:runner (@(
            'foreach($entry in $helper.GetEnumerator()){$cases[$entry.Key]=$entry.Value}'
            "`$caseMetadata=@{helped=@{TestKind='Unit';Dependencies=@()}}"
        ) -join "`n")
        $helper=[IO.Path]::Combine([IO.Path]::GetDirectoryName($path),'Cases.ps1')
        [IO.File]::WriteAllBytes($helper,[byte[]]($Prefix+[Text.Encoding]::ASCII.GetBytes("`$cases['helped']={3} # ")+[byte]0xFF))
        $failure={Get-QuietTestCaseInventory -Path $path -RunnerName 'Invoke-QuietBoxTests' -CaseSources @($helper)}|Should -Throw -PassThru
        $failure.Exception.GetBaseException()|Should -BeOfType ([Text.DecoderFallbackException])
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='a computed case name';Body="`$cases[`$name]={1}`n`$caseMetadata=@{}";Error='TestCaseMetadataRegistrationMustBeLiteral'}
        @{Label='an appended case';Body="`$cases['a']+={1}`n`$caseMetadata=@{}";Error='TestCaseMetadataRegistrationMustBeLiteral'}
        @{Label='a forwarding loop without helpers';Body="`$cases[`$entry.Key]=`$entry.Value`n`$caseMetadata=@{}";Error='TestCaseMetadataRegistrationMustBeLiteral'}
        @{Label='a runner without cases';Body="`$caseMetadata=@{}";Error='TestCaseMetadataCatalogueMissingOrDuplicate'}
        @{Label='a runner without metadata';Body="`$cases['a']={1}";Error='TestCaseMetadataCatalogueMissingOrDuplicate'}
        @{Label='two metadata declarations';Body="`$cases['a']={1}`n`$caseMetadata=@{a=@{TestKind='Unit';Dependencies=@()}}`n`$caseMetadata=@{}";Error='TestCaseMetadataCatalogueMissingOrDuplicate'}
        @{Label='computed metadata';Body="`$cases['a']={1}`n`$caseMetadata=New-Metadata";Error='TestCaseMetadataMustBeLiteral'}
        @{Label='metadata that is not a table';Body="`$cases['a']={1}`n`$caseMetadata=1";Error='TestCaseMetadataMustBeLiteral'}
        @{Label='metadata reading a variable';Body="`$cases['a']={1}`n`$caseMetadata=@{a=@{TestKind=`$kind;Dependencies=@()}}";Error='TestCaseMetadataMustBeLiteral'}
        @{Label='an incomplete classification';Body="`$cases['a']={1}`n`$caseMetadata=@{a=@{TestKind='Unit'}}";Error='TestCaseMetadataDependenciesInvalid: a'}
        @{Label='a guard with an else branch';Body="if(`$env:QUIETLY_A -eq '1'){`$cases['a']={1}}else{}`n`$caseMetadata=@{a=@{TestKind='Unit';Dependencies=@()}}";Error='TestCaseMetadataConditionalRegistrationUnsupported'}
        @{Label='an arbitrary guard';Body="if(`$env:QUIETLY_A -eq 'yes'){`$cases['a']={1}}`n`$caseMetadata=@{a=@{TestKind='Unit';Dependencies=@()}}";Error='TestCaseMetadataConditionalRegistrationUnsupported'}
        @{Label='a guard missing from the metadata';Body="if(`$env:QUIETLY_A -ceq '1'){`$cases['a']={1}}`n`$caseMetadata=@{a=@{TestKind='Unit';Dependencies=@()}}";Error='TestCaseMetadataConditionMismatch: a'}
        @{Label='a guard on another variable';Body="if(`$env:QUIETLY_A -eq '1'){`$cases['a']={1}}`n`$caseMetadata=@{a=@{TestKind='Unit';Dependencies=@();EnabledWhen='QUIETLY_B=1'}}";Error='TestCaseMetadataConditionMismatch: a'}
        @{Label='a condition without a guard';Body="`$cases['a']={1}`n`$caseMetadata=@{a=@{TestKind='Unit';Dependencies=@();EnabledWhen='QUIETLY_A=1'}}";Error='TestCaseMetadataUnexpectedCondition: a'}
    ) {
        $path=& $script:runner $Body
        {Get-QuietTestCaseInventory -Path $path -RunnerName 'Invoke-QuietBoxTests'}|Should -Throw -ExpectedMessage $Error
    }

    It 'requires exactly one runner and parsable sources' {
        $path=& $script:runner "`$cases['a']={1}" -Name 'Invoke-QuietOtherTests'
        {Get-QuietTestCaseInventory -Path $path -RunnerName 'Invoke-QuietBoxTests'}|Should -Throw -ExpectedMessage 'TestCaseMetadataRunnerMissingOrDuplicate'
        $valid=& $script:runner "`$cases['a']={1}`n`$caseMetadata=@{a=@{TestKind='Unit';Dependencies=@()}}" -Name 'invoke-quietboxtests'
        {Get-QuietTestCaseInventory -Path $valid -RunnerName 'Invoke-QuietBoxTests'}|Should -Throw -ExpectedMessage 'TestCaseMetadataRunnerMissingOrDuplicate'
        [IO.File]::AppendAllText($path,"`n& {function Invoke-QuietOtherTests {}}")
        {Get-QuietTestCaseInventory -Path $path -RunnerName 'Invoke-QuietOtherTests'}|Should -Throw -ExpectedMessage 'TestCaseMetadataRunnerMissingOrDuplicate'
        $broken=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'broken.psm1')) 'function Invoke-QuietBoxTests {'
        {Get-QuietTestCaseInventory -Path $broken -RunnerName 'Invoke-QuietBoxTests'}|Should -Throw -ExpectedMessage "TestCaseMetadataParseFailed: $broken"
        $valid=& $script:runner "`$cases['a']={1}`n`$caseMetadata=@{a=@{TestKind='Unit';Dependencies=@()}}"
        $helper=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'helper-broken.ps1')) '$cases['
        {Get-QuietTestCaseInventory -Path $valid -RunnerName 'Invoke-QuietBoxTests' -CaseSources @($helper)}|Should -Throw -ExpectedMessage "TestCaseMetadataParseFailed: $helper"
        $computed=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'helper-computed.ps1')) '$cases[$name]={1}'
        {Get-QuietTestCaseInventory -Path $valid -RunnerName 'Invoke-QuietBoxTests' -CaseSources @($computed)}|Should -Throw -ExpectedMessage 'TestCaseMetadataRegistrationMustBeLiteral'
    }
}

Describe 'Get-QuietCompanionTestInventory' {
    BeforeEach {
        $directory=[IO.Path]::Combine($TestDrive,'companion-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'Box.Tests.psm1')) "function Invoke-QuietBoxTests {`n`$cases=@{}`n`$cases['alpha']={1}`nforeach(`$entry in `$h.GetEnumerator()){`$cases[`$entry.Key]=`$entry.Value}`n`$caseMetadata=@{alpha=@{TestKind='Unit';Dependencies=@()};helped=@{TestKind='Unit';Dependencies=@()}}`n}"
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'Cases.ps1')) "`$cases['helped']={2}"
        $writeManifest={param([string]$Catalogue,[string]$Root="'Box.Tests.psm1'") New-QuietTestFile ([IO.Path]::Combine($directory,'Box.Tests.psd1')) "@{ RootModule = $Root; PrivateData = @{ Quietly = @{ TestCatalogue = $Catalogue } } }"}
    }

    It 'resolves the declared runner and sources' {
        $manifest=& $writeManifest "@{ Runner = 'Invoke-QuietBoxTests'; Sources = @('Cases.ps1') }"
        $inventory=Get-QuietCompanionTestInventory -ManifestPath $manifest
        $inventory.CaseNames|Should -Be @('alpha','helped')
        $inventory.RunnerName|Should -BeExactly 'Invoke-QuietBoxTests'
        $inventory.ManifestPath|Should -BeExactly $manifest
    }

    It 'rejects the declaration <Label>' -ForEach @(
        @{Label='when it is missing';Catalogue='$null';Error='TestCaseMetadataCatalogueDeclarationInvalid'}
        @{Label='with an extra key';Catalogue="@{ Runner = 'Invoke-QuietBoxTests'; Sources = @(); Extra = 1 }";Error='TestCaseMetadataCatalogueDeclarationInvalid'}
        @{Label='with another runner shape';Catalogue="@{ Runner = 'Run-Box'; Sources = @() }";Error='TestCaseMetadataCatalogueDeclarationInvalid'}
        @{Label='with a runner in lower case';Catalogue="@{ Runner = 'invoke-quietboxtests'; Sources = @() }";Error='TestCaseMetadataCatalogueDeclarationInvalid'}
        @{Label='given as a list';Catalogue="@('Invoke-QuietBoxTests','Cases.ps1')";Error='TestCaseMetadataCatalogueDeclarationInvalid'}
        @{Label='with a source extension in upper case';Catalogue="@{ Runner = 'Invoke-QuietBoxTests'; Sources = @('Cases.PS1') }";Error='TestCaseMetadataSourceInvalid'}
        @{Label='with scalar sources';Catalogue="@{ Runner = 'Invoke-QuietBoxTests'; Sources = 'Cases.ps1' }";Error='TestCaseMetadataCatalogueDeclarationInvalid'}
        @{Label='with a source outside the directory';Catalogue="@{ Runner = 'Invoke-QuietBoxTests'; Sources = @('../Cases.ps1') }";Error='TestCaseMetadataSourceInvalid'}
        @{Label='with a non-script source';Catalogue="@{ Runner = 'Invoke-QuietBoxTests'; Sources = @('Cases.txt') }";Error='TestCaseMetadataSourceInvalid'}
        @{Label='with the root module repeated';Catalogue="@{ Runner = 'Invoke-QuietBoxTests'; Sources = @('box.tests.psm1') }";Error='TestCaseMetadataSourceInvalid'}
    ) {
        $manifest=& $writeManifest $Catalogue
        {Get-QuietCompanionTestInventory -ManifestPath $manifest}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects a manifest without Quietly private data' {
        $manifest=New-QuietTestFile ([IO.Path]::Combine($directory,'Box.Tests.psd1')) "@{ RootModule = 'Box.Tests.psm1' }"
        {Get-QuietCompanionTestInventory -ManifestPath $manifest}|Should -Throw -ExpectedMessage 'TestCaseMetadataCatalogueDeclarationInvalid'
    }

    It 'rejects a linked source' {
        $manifest=& $writeManifest "@{ Runner = 'Invoke-QuietBoxTests'; Sources = @('Cases.ps1') }"
        Mock Get-Item -ModuleName TestCaseMetadata {if($LiteralPath -like '*Cases.ps1'){[pscustomobject]@{FullName=$LiteralPath;Attributes=[IO.FileAttributes]::ReparsePoint}}else{Microsoft.PowerShell.Management\Get-Item -LiteralPath $LiteralPath -Force}}
        {Get-QuietCompanionTestInventory -ManifestPath $manifest}|Should -Throw -ExpectedMessage 'TestCaseMetadataSourceLinkRejected'
    }

    It 'requires a script module root' {
        $manifest=& $writeManifest "@{ Runner = 'Invoke-QuietBoxTests'; Sources = @() }" "'Box.Tests.dll'"
        {Get-QuietCompanionTestInventory -ManifestPath $manifest}|Should -Throw -ExpectedMessage 'TestCaseMetadataRootModuleInvalid'
    }

    It 'fails when a declared source is missing' {
        $manifest=& $writeManifest "@{ Runner = 'Invoke-QuietBoxTests'; Sources = @('Missing.ps1') }"
        {Get-QuietCompanionTestInventory -ManifestPath $manifest}|Should -Throw
    }

    It 'rejects a manifest that is not valid UTF-8<Label>' -ForEach @(@{Label='';Prefix=[byte[]]@()},@{Label=' after a byte order mark';Prefix=[byte[]](0xEF,0xBB,0xBF)}) {
        $manifest=& $writeManifest "@{ Runner = 'Invoke-QuietBoxTests'; Sources = @('Cases.ps1') }"
        [IO.File]::WriteAllBytes($manifest,[byte[]]($Prefix+[IO.File]::ReadAllBytes($manifest)+[Text.Encoding]::ASCII.GetBytes('# ')+[byte]0xFF))
        $failure={Get-QuietCompanionTestInventory -ManifestPath $manifest}|Should -Throw -PassThru
        $failure.Exception.GetBaseException()|Should -BeOfType ([Text.DecoderFallbackException])
    }
}

Describe 'Get-QuietActiveCaseMetadata' {
    BeforeEach {
        $saved=$env:QUIETLY_BOX_EXTRA
    }
    AfterEach {
        $env:QUIETLY_BOX_EXTRA=$saved
    }

    It 'keeps optional cases only when their variable is exactly 1' {
        $metadata=@{always=(& $script:unit);extra=@{TestKind='Integration';Dependencies=@('FileSystem');EnabledWhen='QUIETLY_BOX_EXTRA=1'}}
        $env:QUIETLY_BOX_EXTRA=$null
        @((Get-QuietActiveCaseMetadata $metadata).Keys)|Should -Be @('always')
        $env:QUIETLY_BOX_EXTRA='true'
        @((Get-QuietActiveCaseMetadata $metadata).Keys)|Should -Be @('always')
        $env:QUIETLY_BOX_EXTRA='1'
        @((Get-QuietActiveCaseMetadata $metadata).Keys|Sort-Object)|Should -Be @('always','extra')
    }

    It 'compares the whole value after the first equals sign, case included' {
        $metadata=@{extra=@{EnabledWhen='QUIETLY_BOX_EXTRA=1=On'}}
        $env:QUIETLY_BOX_EXTRA='1=On'
        @((Get-QuietActiveCaseMetadata $metadata).Keys)|Should -Be @('extra')
        $env:QUIETLY_BOX_EXTRA='1=ON'
        (Get-QuietActiveCaseMetadata $metadata).Count|Should -Be 0
    }
}
