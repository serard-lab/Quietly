@{
 RootModule='Quietly.Git.psm1';ModuleVersion='0.2.0';GUID='fb86bdbe-f964-461c-b144-a655e42df279';Author='Stéphane Erard';PowerShellVersion='7.7';CompatiblePSEditions=@('Core')
 RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='0.2.0'})
 Description='Streaming Git handlers for Quietly. Fourteen command families; full Git inventory qualification remains incomplete.'
 FunctionsToExport=@('Get-QuietGitCoverage','Remove-QuietGitArtifact');AliasesToExport=@();CmdletsToExport=@();VariablesToExport=@()
 PrivateData=@{
  PSData=@{Prerelease='preview1';Tags=@('Quietly','Git','AI','Windows','Linux','ARM64');LicenseUri='https://opensource.org/license/mit';ProjectUri='https://github.com/serard-lab/Quietly';ReleaseNotes='Breaking: needs the Core preview that names line endings (-RecordDelimiter LF); an older Core fails the import with QuietCompanionCommandContractRequired. Breaking: requires the matching Core preview, whose callbacks are now -OnOutput, -OnStdOut, -OnStdErr and -OnComplete. Breaking: the QuietCli names become Quietly. The manifest key PrivateData.QuietCli is now PrivateData.Quietly and the parser assembly is Quietly.Git.Parser; Invoke-QuietCli is now Invoke-Quietly in the matching Core preview. Breaking: requires PowerShell 7.7 (CLR 11); PowerShell 7.6 can no longer import the module. The net10.0 parser under lib/parser/net10.0 is no longer built or shipped, and a CLR below 11 now fails with GitParserRequiresNet11OrLater instead of GitParserRequiresNet10OrLater. Preview of compiled local record framing with the matching Core preview dependency. Full command/version qualification remains incomplete. The parser ships precompiled (ReadyToRun) for the six release RIDs under lib/parser/net11.0/<rid>; the module loads the slot of the host RID and falls back to the portable IL build.'}
  Quietly=@{SolutionGroup='Git';Binary='git';TestsModule='Quietly.Git.Tests';Qualification='Partial';Publishable=$true;BuildProjects=@(
   @{Project='engine/Quietly.Git.Parser.csproj';Outputs=@{'net11.0'='lib/parser/net11.0'}}
  )}
 }
}
