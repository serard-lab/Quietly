@{
 RootModule='Quietly.Vagrant.psm1';ModuleVersion='0.2.0';GUID='7f3b2c1a-9e4d-4a8f-b3c6-2d5e8f1a4c70';Author='Stéphane Erard';PowerShellVersion='7.7';CompatiblePSEditions=@('Core')
 RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='0.2.0'})
 Description='Streaming Vagrant handlers for Quietly (up/provision via --machine-readable). Qualification against a real vagrant binary remains partial.'
 FunctionsToExport=@();AliasesToExport=@();CmdletsToExport=@();VariablesToExport=@()
 PrivateData=@{
  PSData=@{Prerelease='preview1';Tags=@('Quietly','Vagrant','AI','Windows','Linux');LicenseUri='https://opensource.org/license/mit';ProjectUri='https://github.com/serard-lab/Quietly';ReleaseNotes='New: under -Redact of the caller, Core masks each line before the handler parses it, so a registered value reaches no event, lane or result. Breaking: needs the Core preview that names line endings (-RecordDelimiter LF); an older Core fails the import with QuietCompanionCommandContractRequired. Breaking: requires the matching Core preview, whose callbacks are now -OnOutput, -OnStdOut, -OnStdErr and -OnComplete. Breaking: the QuietCli names become Quietly. The manifest key PrivateData.QuietCli is now PrivateData.Quietly; Invoke-QuietCli is now Invoke-Quietly in the matching Core preview. Breaking: requires PowerShell 7.7 (CLR 11); PowerShell 7.6 can no longer import the module. Initial preview: up/provision handlers over --machine-readable, -Listeners/-UI integration.'}
  Quietly=@{SolutionGroup='Vagrant';Binary='vagrant';TestsModule='Quietly.Vagrant.Tests';Qualification='Partial';Publishable=$false}
 }
}
