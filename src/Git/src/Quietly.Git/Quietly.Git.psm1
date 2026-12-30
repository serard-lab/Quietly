#requires -Version 7.7
Set-StrictMode -Version Latest
# A named line ending (LF, CRLF) needs the Core that ships Quietly.TextFraming: an older one would split on the two letters.
# IsRedacted tells a handler that Core masks what it reads: an exact copy of a blob is refused then.
# The same Core frames the byte records of a plan (RecordByte), which this module no longer cuts itself.
# NoBudget tells a handler that the caller lifted the output budgets: status then lists every change. The Core that has it
# also reads a record whole, which this module relies on since it sets no record limit of its own.
# Register-QuietOutputHandler lets the module decode the paths Git quotes before Core masks a record: without it a redaction would miss them.
if (-not [Quietly.Cmdlets.QuietRuntime].GetMethod('InvokeCompanionCommand') -or -not ('Quietly.TextFraming' -as [type]) -or -not [Quietly.Cmdlets.QuietRuntime].GetProperty('IsRedacted') -or -not [Quietly.Cmdlets.QuietRuntime].GetProperty('NoBudget') -or -not (Get-Command -Name Register-QuietOutputHandler -CommandType Cmdlet -ErrorAction Ignore)) {
    throw 'QuietCompanionCommandContractRequired: update Quietly before importing the Git companion.'
}
$script:GitRoot=$PSScriptRoot
$script:GitModuleManifest=Import-PowerShellDataFile ([IO.Path]::Combine($PSScriptRoot,'Quietly.Git.psd1'))
$script:GitModuleVersion=[string]$script:GitModuleManifest.ModuleVersion
if($script:GitModuleManifest.PrivateData.PSData.ContainsKey('Prerelease') -and $script:GitModuleManifest.PrivateData.PSData.Prerelease){$script:GitModuleVersion+='-'+$script:GitModuleManifest.PrivateData.PSData.Prerelease}
$script:GitContractRoot=$PSScriptRoot
$script:GitInventory=Get-Content -LiteralPath ([IO.Path]::Combine($PSScriptRoot,'metadata/Git.Inventory.json')) -Encoding utf8 -Raw|ConvertFrom-Json -AsHashtable -Depth 50
$script:GitSpecifications=Get-Content -LiteralPath ([IO.Path]::Combine($PSScriptRoot,'metadata/Git.Contracts.json')) -Encoding utf8 -Raw|ConvertFrom-Json -AsHashtable -Depth 50
$script:GitParserAssembly=$null
$script:GitArtifacts=@{}
$script:GitHandlerCatalogue=Get-Content -LiteralPath ([IO.Path]::Combine($PSScriptRoot,'metadata/Git.HandlerCatalogue.json')) -Encoding utf8 -Raw|ConvertFrom-Json -AsHashtable
foreach($source in @('Managed','StatusRecords','StatusState','Records','Diff','History','Repository','Semantics','RepositoryCommands','Queries','Attribution','PathQueries','IndexOperations','Revisions','Commands')){. ([IO.Path]::Combine($PSScriptRoot,"src/$source.ps1"))}
# The verified parser assembly also carries the compiled cmdlets (invocation binding, version and query projection).
Import-QuietGitParser
Import-Module -Assembly $script:GitParserAssembly
[Quietly.Git.GitArgumentSchemaStore]::Root=$script:GitContractRoot
$script:GitExecutors=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
foreach($entry in $script:GitHandlerCatalogue.Handlers.GetEnumerator()){
    if($entry.Value -notmatch '^Invoke-QuietGit[A-Za-z]+$'){throw 'InvalidGitHandlerFunction'}
    $script:GitExecutors.Add($entry.Key,(Get-Command $entry.Value -CommandType Function -ErrorAction Stop))
}
$script:GitHandlerCatalogue.Commands=@($script:GitExecutors.Keys)
Register-QuietHandler -Id 'Quietly.Git' -Definition @{
 Binary='git';ModuleVersion=$script:GitModuleVersion;VersionRange='stable >=2.40.0 <2.57.0, including .windows.N'
 Summary='Observed Git operation.';Qualification='Partial'
 Documentation=@('https://git-scm.com/docs/git','https://git-scm.com/docs/git-status','https://git-scm.com/docs/git-commit','https://git-scm.com/docs/git-push')
 SupportedForms=@($script:GitExecutors.Keys)
 ProbeFactory={param($runtime)
    $options=@{
        Role='Probe';WorkingDirectory=$runtime.Request.WorkingDirectory;Environment=$runtime.Request.Environment;TimeoutSeconds=$runtime.Request.TimeoutSeconds
        Data=[Text.StringBuilder]::new()
        OnOutput={param($e,$r)if($e.Stream -eq 'stdout'){if($r.Data.Length+$e.Text.Length -gt 1024){throw 'VersionProbeTooLarge'};[void]$r.Data.Append($e.Text)}}
        OnComplete={param($r)if($r.Data.ToString() -notmatch '^git version (\S+)'){throw 'UnexpectedGitVersion'};$Matches[1]}
    }
    @{Arguments=@('--version');Options=$options}
 }
 TestVersion={param($version)if($version -notmatch '^(2\.\d+\.\d+)(?:\.windows\.\d+)?$'){return $false};$numeric=[version]$Matches[1];$numeric -ge [version]'2.40.0' -and $numeric -lt [version]'2.57.0'}
 Match={param($request,$version)$parsed=Get-GitInvocation @{ArgumentList=$request.ArgumentList};!$parsed['Error']}
 CallbackFactory={param($runtime)Invoke-QuietGitCommand $runtime -Prepare}
 Execute={param($runtime)Invoke-QuietGitCommand $runtime}
}
# Git quotes a path that holds a quote, a backslash, a control byte or, unless core.quotePath is false, a non-ASCII byte.
# Under a redaction that quoted form would be another spelling of a value the caller registered. Core runs this handler on
# each line of every git call of a redacted call tree, the caller's own included, before it masks the line: a path Git
# quoted is then read as its bytes. NUL-terminated records are never quoted, and a call outside a redaction is left alone.
# The quoted form has not changed across Git versions: the handler reads every version and probes none.
Register-QuietOutputHandler -Handler 'git.v1' -Binary 'git' -VersionRange 'every version: the quoted form of a path is stable' -Match {param($request,$runtime)$runtime.IsRedacted -and $request['RecordByte'] -ne 0} -StdOut {param($e,$r)
    if(!$e.State.ContainsKey('Lines')){
        $parsed=Get-GitInvocation @{ArgumentList=$r.Request.ArgumentList}
        $e.State['Lines']=if($parsed['Error']){[Quietly.Git.GitQuotedOutput]::new($null,[string[]]@())}else{[Quietly.Git.GitQuotedOutput]::new([string]$parsed.Name,[string[]]@($parsed.Arguments))}
    }
    if($e.Kind -ceq 'Text'){$e.State['Lines'].Decode([string]$e.Text)}elseif($r.Request['RecordByte'] -eq 10){,$e.State['Lines'].Decode([byte[]]$e.Bytes)}
}
$ExecutionContext.SessionState.Module.OnRemove={Unregister-QuietHandler -Id 'Quietly.Git';Unregister-QuietOutputHandler -Handler 'git.v1'}
Export-ModuleMember -Function Get-QuietGitCoverage,Remove-QuietGitArtifact
