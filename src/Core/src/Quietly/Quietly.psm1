#requires -Version 7.7
Set-StrictMode -Version Latest
#requires -PSEdition Core
$script:QuietRoot=$PSScriptRoot
$script:QuietSession=[guid]::NewGuid().ToString('N')
$script:QuietManagedAssembly=$null
$script:QuietUtf8=[Text.UTF8Encoding]::new($false,$true)
foreach($source in @('Protocol','Invoke')){. ([IO.Path]::Combine($PSScriptRoot,"src/$source.ps1"))}
$script:QuietProtocol=Read-QuietProtocolSpecification ([IO.Path]::Combine($PSScriptRoot,'protocol.json'))
# The verified engine assembly also carries the compiled cmdlets; importing it here avoids compiling their scripts.
Import-QuietManagedEngine
[Quietly.QuietSession]::Initialize($PSScriptRoot, $ExecutionContext.SessionState.Module.Name)
Import-Module -Assembly $script:QuietManagedAssembly
$script:QuietSession=[Quietly.QuietSession]::SessionId
$script:QuietMetadataAdapter=[Quietly.MetadataAdapter]::Instance
[void]$ExecutionContext.SessionState.InvokeProvider.Item.Set('Alias:quiet','Invoke-Quietly')
$ExecutionContext.SessionState.Module.OnRemove={Stop-QuietEngine}
Export-ModuleMember -Function Invoke-Quietly -Alias quiet
Export-ModuleMember -Cmdlet New-QuietCall,New-QuietModule,Get-QuietAgentInstruction,Add-QuietAgentInstruction,Register-QuietHandler,Get-QuietHandler,Unregister-QuietHandler,Register-QuietOutputHandler,Get-QuietOutputHandler,Unregister-QuietOutputHandler,Out-QuietResult,ConvertTo-QuietJson,ConvertTo-QuietYaml,New-QuietByteRecordFramer,Get-QuietlyConfiguration,Test-QuietlyConfiguration,Import-QuietlyConfiguration,New-QuietlyConfiguration,Invoke-QuietRecall,Get-QuietRecall,New-QuietRecallReference,Export-QuietRecall,Import-QuietRecall,Save-QuietRecall,Get-QuietSavedRecall,Stop-QuietEngine,Get-QuietEngine,Get-QuietlyGain,Repair-QuietlyMeasurementPrivacy
