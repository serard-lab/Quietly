@{
 RootModule='Quietly.psm1'
 ModuleVersion='0.2.0'
 GUID='41464c2f-3715-4bf6-9a08-3a90c3d7aeda'
 Author='Stéphane Erard'
 Description='Streaming QuietCli2 facade with automatic integrated .NET 11 hosting and optional isolated .NET 11 engine.'
 PowerShellVersion='7.7'
 CompatiblePSEditions=@('Core')
 FunctionsToExport=@('Invoke-QuietCli')
 AliasesToExport=@('quiet')
 CmdletsToExport=@('New-QuietModule','Get-QuietAgentInstruction','Add-QuietAgentInstruction','Register-QuietHandler','Get-QuietHandler','Unregister-QuietHandler','Out-QuietResult','ConvertTo-QuietJson','ConvertTo-QuietYaml','New-QuietByteRecordFramer','Invoke-QuietRecall','Get-QuietCliConfiguration','Test-QuietCliConfiguration','Import-QuietCliConfiguration','New-QuietCliConfiguration','Get-QuietRecall','New-QuietRecallReference','Export-QuietRecall','Import-QuietRecall','Save-QuietRecall','Get-QuietSavedRecall','Stop-QuietEngine','Get-QuietEngine','Get-QuietCliGain','Repair-QuietCliMeasurementPrivacy')
 VariablesToExport=@()
 PrivateData=@{
  PSData=@{Prerelease='preview1';Tags=@('QuietCli','AI','CLI','Windows','Linux','ARM64');LicenseUri='https://opensource.org/license/mit';ProjectUri='https://github.com/FrenchExDev2/Quietly';ReleaseNotes='Breaking: requires PowerShell 7.7 (CLR 11); PowerShell 7.6 can no longer import the module. The net10.0 engine under lib/inprocess is no longer built or shipped, and a CLR below 11 now fails with ManagedEngineRequiresNet11OrLater instead of ManagedEngineRequiresNet10OrLater. Preview of automatic integrated .NET 11 hosting and compiled record framing. Optional isolated .NET 11 engine. Native platform qualification is reported separately.'}
  QuietCli=@{SolutionGroup='Core';ProtocolVersion=1;TestsModule='Quietly.Tests';Publishable=$true;PackageName='Quietly';BuildProjects=@(
   @{Project='engine/QuietCli.Engine.csproj';Outputs=@{'net11.0'='lib/engine'}}
  )}
 }
}
