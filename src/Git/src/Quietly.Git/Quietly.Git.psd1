@{
 RootModule='Quietly.Git.psm1';ModuleVersion='0.2.0';GUID='fb86bdbe-f964-461c-b144-a655e42df279';Author='Stéphane Erard';PowerShellVersion='7.7';CompatiblePSEditions=@('Core')
 RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='0.2.0'})
 Description='Streaming Git handlers for QuietCli2. Fourteen command families; full Git inventory qualification remains incomplete.'
 FunctionsToExport=@('Get-QuietGitCoverage','Remove-QuietGitArtifact');AliasesToExport=@();CmdletsToExport=@();VariablesToExport=@()
 PrivateData=@{
  PSData=@{Prerelease='preview1';Tags=@('QuietCli','Git','AI','Windows','Linux','ARM64');LicenseUri='https://opensource.org/license/mit';ProjectUri='https://github.com/FrenchExDev2/Quietly';ReleaseNotes='Breaking: requires PowerShell 7.7 (CLR 11); PowerShell 7.6 can no longer import the module. The net10.0 parser under lib/parser/net10.0 is no longer built or shipped, and a CLR below 11 now fails with GitParserRequiresNet11OrLater instead of GitParserRequiresNet10OrLater. Preview of compiled local record framing with the matching Core preview dependency. Full command/version qualification remains incomplete.'}
  QuietCli=@{SolutionGroup='Git';Binary='git';TestsModule='Quietly.Git.Tests';Qualification='Partial';Publishable=$true;BuildProjects=@(
   @{Project='engine/QuietCli.Git.Parser.csproj';Outputs=@{'net11.0'='lib/parser/net11.0'}}
  )}
 }
}
