#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: Export and synchronize an explicit extension inventory through the selected editor CLI.
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop

function Resolve-DevelopmentEditorCli {
    <#
    .SYNOPSIS
    Resolves Stable/Insiders, including versioned Windows layouts, without executing a CMD wrapper.
    .PARAMETER Insiders
    Selects the Insiders channel.
    .PARAMETER EditorPath
    Explicit native editor executable or Linux CLI.
    #>
    param([switch]$Insiders,[string]$EditorPath)
    $channel=if($Insiders){'Insiders'}else{'Stable'}
    if(!$EditorPath){$EditorPath=Find-DevelopmentEditor -Insiders:$Insiders -Windows $IsWindows -UserPrograms $env:LOCALAPPDATA -MachinePrograms $env:ProgramFiles} # coverage: windows-only
    if(!$EditorPath -or !(Test-Path -LiteralPath $EditorPath -PathType Leaf)){throw "EditorExecutableNotFound: $channel; supply -EditorPath."}
    $EditorPath=[IO.Path]::GetFullPath($EditorPath)
    $prefix=@()
    if($IsWindows){$prefix=@(Resolve-DevelopmentEditorWindowsCli -EditorPath $EditorPath -Insiders:$Insiders)} # coverage: windows-only
    [pscustomobject]@{FilePath=$EditorPath;PrefixArguments=$prefix;Channel=$channel;Windows=[bool]$IsWindows}
}

function Resolve-DevelopmentEditorWindowsCli {
    <#
    .SYNOPSIS
    Finds the CLI script of a Windows editor installation: beside the executable, named by the channel wrapper, or the only versioned one.
    .PARAMETER EditorPath
    Full path of the native editor executable.
    .PARAMETER Insiders
    Reads the wrapper of the Insiders channel.
    #>
    param([Parameter(Mandatory)][string]$EditorPath,[switch]$Insiders)
    # coverage: windows-only begin
    if([IO.Path]::GetExtension($EditorPath) -ine '.exe'){throw 'EditorNativeExecutableRequired: supply Code.exe or Code - Insiders.exe.'}
    $base=Split-Path $EditorPath -Parent
    $cli=[IO.Path]::Combine($base,'resources/app/out/cli.js')
    if(!(Test-Path -LiteralPath $cli)){
        $wrapper=[IO.Path]::Combine($base,$(if($Insiders){'bin/code-insiders.cmd'}else{'bin/code.cmd'}))
        $cli=$null
        if(Test-Path -LiteralPath $wrapper){
            $text=[IO.File]::ReadAllTextAsync($wrapper,[Text.Encoding]::UTF8).GetAwaiter().GetResult()
            $match=[regex]::Match($text,'"%~dp0\.\.[\\/]((?:[a-zA-Z0-9._-]+[\\/])?resources[\\/]app[\\/]out[\\/]cli\.js)"')
            # An unmatched wrapper yields the base directory itself, which the containment check below rejects.
            $candidate=[IO.Path]::GetFullPath(([IO.Path]::Combine($base,$match.Groups[1].Value)))
            if($candidate.StartsWith($base+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $candidate)){$cli=$candidate}
        }
        if(!$cli){
            $candidates=@(Get-ChildItem -LiteralPath $base -Directory|ForEach-Object {[IO.Path]::Combine($_.FullName,'resources/app/out/cli.js')}|Where-Object {Test-Path -LiteralPath $_})
            if($candidates.Count -ne 1){throw 'EditorCliLayoutAmbiguous: cannot select the current versioned CLI.'}
            # PSMutant-Equivalent: 0 -> (-1): the ambiguity refusal above leaves exactly one candidate, which is both the first and the last.
            $cli=$candidates[0]
        }
    }
    $cli
    # coverage: windows-only end
}

function Find-DevelopmentEditor {
    <#
    .SYNOPSIS
    Finds the installed editor of one channel: the per-user then machine Windows layouts, or the PATH CLI elsewhere.
    .PARAMETER Insiders
    Selects the Insiders channel.
    .PARAMETER Windows
    Selects the Windows installation layouts instead of the PATH lookup.
    .PARAMETER UserPrograms
    Per-user application data root (LOCALAPPDATA), searched first on Windows.
    .PARAMETER MachinePrograms
    Machine program files root, searched second on Windows.
    #>
    param([switch]$Insiders,[bool]$Windows,[string]$UserPrograms,[string]$MachinePrograms)
    if(!$Windows){return (Get-Command $(if($Insiders){'code-insiders'}else{'code'}) -CommandType Application -ErrorAction SilentlyContinue|Select-Object -First 1 -ExpandProperty Source)}
    $relative=if($Insiders){'Microsoft VS Code Insiders/Code - Insiders.exe'}else{'Microsoft VS Code/Code.exe'}
    $candidates=@(if($UserPrograms){[IO.Path]::Combine($UserPrograms,'Programs',$relative)};if($MachinePrograms){[IO.Path]::Combine($MachinePrograms,$relative)})
    @($candidates|Where-Object {Test-Path -LiteralPath $_ -PathType Leaf})|Select-Object -First 1
}

function Invoke-DevelopmentEditorCli {
    <#
    .SYNOPSIS
    Executes an exact CLI vector with bounded output and restores all temporary Electron variables.
    .PARAMETER Cli
    Resolved editor CLI.
    .PARAMETER Arguments
    Extension-management arguments.
    #>
    param($Cli,[string[]]$Arguments)
    $previousElectron=$env:ELECTRON_RUN_AS_NODE;$previousDevelopment=$env:VSCODE_DEV
    $state=@{Lines=[Collections.Generic.List[string]]::new();Errors=[Collections.Generic.Queue[string]]::new();Characters=0}
    try{
        if($Cli.Windows){$env:ELECTRON_RUN_AS_NODE='1';$env:VSCODE_DEV=$null}
        $result=Invoke-CiProcess -FilePath $Cli.FilePath -ArgumentList (@($Cli.PrefixArguments)+$Arguments) -TimeoutSeconds 300 -State $state -OnOutput {
            param($e,$s)
            if($e.Stream -eq 'stdout'){
                if($s.Lines.Count -ge 8192 -or $s.Characters+$e.Text.Length -gt 1048576){throw 'EditorCliOutputLimitExceeded'}
                [void]$s.Lines.Add($e.Text);$s.Characters+=$e.Text.Length
            }else{if($s.Errors.Count -ge 8){[void]$s.Errors.Dequeue()};$s.Errors.Enqueue($e.Text)}
        }
        if($result.Outcome -ne 'Success'){throw "EditorCliFailed: exit $($result.ExitCode); $($state.Errors -join ' | '); $($state.Lines -join ' | ')"}
        [pscustomobject]@{Lines=@($state.Lines)}
    }finally{$env:ELECTRON_RUN_AS_NODE=$previousElectron;$env:VSCODE_DEV=$previousDevelopment}
}

function ConvertFrom-EditorExtensionList {
    <#
    .SYNOPSIS
    Validates CLI id@version records and returns a sorted inventory, rejecting malformed records.
    .PARAMETER Lines
    Stdout from --list-extensions --show-versions.
    #>
    param([AllowEmptyCollection()][string[]]$Lines=@())
    $entries=@{}
    if($Lines.Count -gt 4096){throw 'EditorExtensionCountExceeded'}
    foreach($line in $Lines){
        if([string]::IsNullOrWhiteSpace($line)){continue}
        if($line -cnotmatch '^(?<id>[A-Za-z0-9][A-Za-z0-9_-]*\.[A-Za-z0-9][A-Za-z0-9._-]*)@(?<version>[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.-]+)?)$'){throw "EditorExtensionRecordInvalid: $line"}
        $id=$Matches.id.ToLowerInvariant();$version=$Matches.version
        if($entries.ContainsKey($id)){throw "EditorExtensionDuplicate: $id"}
        $entries[$id]=[pscustomobject]@{Id=$id;InstalledVersion=$version;PreRelease=$false}
    }
    @($entries.Values|Sort-Object Id)
}

function Read-EditorExtensionManifest {
    <#
    .SYNOPSIS
    Reads a bounded repository inventory; identifiers cannot become paths or command options.
    .PARAMETER Path
    UTF-8 inventory file.
    #>
    param([string]$Path)
    if((Get-Item -LiteralPath $Path).Length -gt 4194304){throw 'EditorExtensionManifestTooLarge'}
    $document=Get-Content -LiteralPath $Path -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable -DateKind String
    if($document -isnot [Collections.IDictionary] -or $document.SchemaVersion -ne 1 -or !$document.ContainsKey('Extensions') -or $document.Extensions -isnot [array]){throw 'EditorExtensionManifestInvalid'}
    $preferences=@{}
    $lines=@(foreach($entry in $document.Extensions){
        if($entry -isnot [Collections.IDictionary] -or !$entry.ContainsKey('Id') -or !$entry.ContainsKey('InstalledVersion') -or !$entry.ContainsKey('PreRelease') -or $entry.PreRelease -isnot [bool]){throw 'EditorExtensionManifestEntryInvalid'}
        if($entry.Id -isnot [string] -or $entry.InstalledVersion -isnot [string]){throw 'EditorExtensionManifestEntryInvalid'}
        $preferences[$entry.Id]=$entry.PreRelease
        $entry.Id+'@'+$entry.InstalledVersion
    })
    $entries=@(ConvertFrom-EditorExtensionList $lines)
    # The identifiers are unique whatever their case, and a hashtable finds its key whatever its case.
    foreach($entry in $entries){$entry.PreRelease=$preferences[$entry.Id]}
    $entries
}

function Export-EditorExtensionManifest {
    <#
    .SYNOPSIS
    Exports CLI identifiers/versions plus release preferences, excluding local paths and private settings.
    .PARAMETER Cli
    Source editor channel.
    .PARAMETER Path
    Repository snapshot destination.
    .PARAMETER ShouldApply
    ShouldProcess callback, evaluated before any CLI invocation or filesystem mutation.
    .PARAMETER RegistryRoot
    Home directory holding the editor's installed-extension registry; defaults to the user's home.
    #>
    param($Cli,[string]$Path,[scriptblock]$ShouldApply,[string]$RegistryRoot=$HOME)
    if(!(& $ShouldApply $Path ('Export '+$Cli.Channel+' extension inventory'))){return [pscustomobject]@{State='Planned';Path=$Path;Count=$null}}
    $listed=Invoke-DevelopmentEditorCli $Cli @('--list-extensions','--show-versions')
    $entries=@(ConvertFrom-EditorExtensionList $listed.Lines)
    if(!$entries.Count){throw 'EditorExtensionExportEmpty: refusing to replace the saved inventory.'}
    # PSMutant-Equivalent: -ceq -> -eq: Resolve-DevelopmentEditorCli names a channel Stable or Insiders, and neither differs from Insiders by case only.
    $registry=[IO.Path]::Combine($RegistryRoot,$(if($Cli.Channel -ceq 'Insiders'){'.vscode-insiders/extensions/extensions.json'}else{'.vscode/extensions/extensions.json'}))
    if(Test-Path -LiteralPath $registry){
        $metadata=@(Get-Content -LiteralPath $registry -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable -DateKind String)
        foreach($entry in $entries){
            # One matching record is a dictionary; several are an array, which gives no preference.
            $record=$metadata|Where-Object {$_.identifier.id -ieq $entry.Id -and $_.version -ceq $entry.InstalledVersion}
            if($record -is [Collections.IDictionary] -and $record.ContainsKey('metadata')){
                $preference=$record.metadata
                $entry.PreRelease=($preference['preRelease'] -eq $true -or $preference['isPreReleaseVersion'] -eq $true)
            }
        }
    }
    $version=Invoke-DevelopmentEditorCli $Cli @('--version')
    $document=[ordered]@{SchemaVersion=1;SourceEditor=$Cli.Channel;SourceEditorVersion=($version.Lines|Select-Object -First 1);ExportedUtc=[DateTimeOffset]::UtcNow.ToString('o');Extensions=$entries}
    $text=(ConvertTo-QuietLfText ($document|ConvertTo-Json -Depth 6))+"`n"
    [void][IO.Directory]::CreateDirectory((Split-Path ([IO.Path]::GetFullPath($Path)) -Parent))
    $temporary=$Path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try{[void][IO.File]::WriteAllTextAsync($temporary,$text,[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult();[IO.File]::Move($temporary,$Path,$true)}finally{if(Test-Path -LiteralPath $temporary){Remove-Item -LiteralPath $temporary}}
    [pscustomobject]@{State='Success';Path=[IO.Path]::GetFullPath($Path);Count=$entries.Count;Channel=$Cli.Channel}
}

function Sync-EditorExtensionManifest {
    <#
    .SYNOPSIS
    Installs missing listed extensions; Update ensures the latest version of each listed extension only.
    .PARAMETER Cli
    Target editor channel.
    .PARAMETER Entries
    Validated snapshot records.
    .PARAMETER AdditionalExtension
    Required workstation identifiers to ensure alongside the snapshot.
    .PARAMETER Update
    Uses --install-extension ID --force, respecting each extension's prerelease preference.
    .PARAMETER ShouldApply
    Per-extension ShouldProcess callback.
    .PARAMETER Preview
    Plans from the manifest without starting any editor process.
    #>
    param($Cli,[object[]]$Entries,[string[]]$AdditionalExtension=@(),[switch]$Update,[scriptblock]$ShouldApply,[switch]$Preview)
    $selected=@{}
    foreach($entry in $Entries){$selected[$entry.Id]=$entry}
    foreach($id in $AdditionalExtension){
        $record=ConvertFrom-EditorExtensionList @($id+'@0.0.0')
        if(!$selected.ContainsKey($record.Id)){$selected[$record.Id]=$record}
    }
    $installed=@()
    if(!$Preview){$query=Invoke-DevelopmentEditorCli $Cli @('--list-extensions','--show-versions');$installed=@(ConvertFrom-EditorExtensionList $query.Lines|ForEach-Object {$_.Id})}
    $results=[Collections.Generic.List[object]]::new()
    foreach($entry in $selected.Values|Sort-Object Id){
        $action=if($Update){'EnsureLatest'}else{'InstallMissing'}
        $row=[ordered]@{Id=$entry.Id;Action=$action;State='AlreadyInstalled';Error=$null}
        if($Update -or $installed -inotcontains $entry.Id){
            $approved=& $ShouldApply ($Cli.Channel+'/'+$entry.Id) $action
            if($Preview -or !$approved){$row.State='Planned'}
            else{
                try{
                    $arguments=@('--install-extension',$entry.Id)
                    if($Update){$arguments+='--force'}
                    if($entry.PreRelease){$arguments+='--pre-release'}
                    $null=Invoke-DevelopmentEditorCli $Cli $arguments
                    $row.State='Success'
                }catch{$row.State='Failed';$row.Error=$_.Exception.Message}
            }
        }
        [void]$results.Add([pscustomobject]$row)
    }
    $failed=@($results|Where-Object State -EQ Failed).Count
    [pscustomobject]@{State=$(if($failed){'Failed'}elseif(@($results|Where-Object State -EQ Planned).Count){'Planned'}else{'Success'});Channel=$Cli.Channel;Count=$results.Count;Failed=$failed;Results=@($results)}
}

Export-ModuleMember -Function Resolve-DevelopmentEditorCli,ConvertFrom-EditorExtensionList,Read-EditorExtensionManifest,Export-EditorExtensionManifest,Sync-EditorExtensionManifest
