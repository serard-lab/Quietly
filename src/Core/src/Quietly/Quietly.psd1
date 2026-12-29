@{
 RootModule='Quietly.psm1'
 ModuleVersion='0.2.0'
 GUID='41464c2f-3715-4bf6-9a08-3a90c3d7aeda'
 Author='Stéphane Erard'
 Description='Streaming Quietly facade with automatic integrated .NET 11 hosting and optional isolated .NET 11 engine.'
 PowerShellVersion='7.7'
 CompatiblePSEditions=@('Core')
 FunctionsToExport=@('Invoke-Quietly')
 AliasesToExport=@('quiet')
 CmdletsToExport=@('New-QuietModule','Get-QuietAgentInstruction','Add-QuietAgentInstruction','Register-QuietHandler','Get-QuietHandler','Unregister-QuietHandler','Out-QuietResult','ConvertTo-QuietJson','ConvertTo-QuietYaml','New-QuietByteRecordFramer','Invoke-QuietRecall','Get-QuietlyConfiguration','Test-QuietlyConfiguration','Import-QuietlyConfiguration','New-QuietlyConfiguration','Get-QuietRecall','New-QuietRecallReference','Export-QuietRecall','Import-QuietRecall','Save-QuietRecall','Get-QuietSavedRecall','Stop-QuietEngine','Get-QuietEngine','Get-QuietlyGain','Repair-QuietlyMeasurementPrivacy')
 VariablesToExport=@()
 PrivateData=@{
  PSData=@{Prerelease='preview1';Tags=@('Quietly','AI','CLI','Windows','Linux','ARM64');LicenseUri='https://opensource.org/license/mit';ProjectUri='https://github.com/serard-lab/Quietly';ReleaseNotes='Breaking: the callbacks are named as event handlers, with no alias: -Output, -StdOut, -StdErr and -Complete are now -OnOutput, -OnStdOut, -OnStdErr and -OnComplete, on quiet, on Invoke-QuietRecall and in the Options of a handler plan; an old name stops with UnknownQuietOption or InvalidQuietHandlerPlanOption. Breaking: the QuietCli names become Quietly. Invoke-QuietCli, Get-QuietCliGain, Repair-QuietCliMeasurementPrivacy and Get-, Test-, Import- and New-QuietCliConfiguration are now Invoke-Quietly, Get-QuietlyGain, Repair-QuietlyMeasurementPrivacy and Get-, Test-, Import- and New-QuietlyConfiguration, with no alias; the QUIETCLI_CONFIG_DIRECTORY override is now QUIETLY_CONFIG_DIRECTORY and the default settings and data folder moves from ~/.quietcli to ~/.quietly, with no migration: move config.yaml and gains.sqlite yourself to keep them; a rejected request is marked QuietlyRequestRejected in Exception.Data; the manifest key PrivateData.QuietCli is now PrivateData.Quietly; the engine assembly is Quietly.Engine and the Linux PTY helper quietly-pty. Breaking: requires PowerShell 7.7 (CLR 11); PowerShell 7.6 can no longer import the module. The net10.0 engine under lib/inprocess is no longer built or shipped, and a CLR below 11 now fails with ManagedEngineRequiresNet11OrLater instead of ManagedEngineRequiresNet10OrLater. Breaking: -Watch now names the paths to watch for file changes, and the two former triggers are renamed with no alias: -Watch 200ms is now -Timer 200ms and -WatchOnKeypress is now -KeyPress; the former -Watch 200ms stops with WatchPathNotFound before the command runs, InvalidWatchInterval is now InvalidTimerInterval and WatchOnKeypressRequiresConsoleInput is now KeyPressRequiresConsoleInput. New: -Watch <path> runs the command again when a file changes under the paths, with -OnWatch, -WatchSkip, -WatchSkipFromFile, -WatchOnly, -WatchOnlyFromFile and -WatchSettle; $runtime.Watch gives each execution its trigger and the changes. Preview of automatic integrated .NET 11 hosting and compiled record framing. Optional isolated .NET 11 engine. Native platform qualification is reported separately.'}
  Quietly=@{SolutionGroup='Core';ProtocolVersion=1;TestsModule='Quietly.Tests';Publishable=$true;PackageName='Quietly';BuildProjects=@(
   @{Project='engine/Quietly.Engine.csproj';Outputs=@{'net11.0'='lib/engine'}}
  )}
 }
}
