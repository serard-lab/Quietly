#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: Track owned temporary workstations and release only their inactive resources.
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop

function Write-WorkstationOwnership {
    <#
    .SYNOPSIS
    Atomically persists an ownership receipt beside a run's evidence.
    .PARAMETER RunDirectory
    Owned run directory.
    .PARAMETER Receipt
    Closed ownership metadata, never credentials or native business output.
    #>
    param([string]$RunDirectory,$Receipt)
    $path=[IO.Path]::Combine($RunDirectory,'ownership.json');$temporary=$path+'.'+[guid]::NewGuid().ToString('N')
    [void][IO.File]::WriteAllTextAsync($temporary,(ConvertTo-QuietLfText ($Receipt|ConvertTo-Json -Depth 12))+"`n",[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
    [IO.File]::Move($temporary,$path,$true)
}

function Get-WorkstationHostName {
    <#
    .SYNOPSIS
    Returns the name of this machine, which an ownership receipt records and compares exactly.
    #>
    [Environment]::MachineName
}

function Register-WorkstationRun {
    <#
    .SYNOPSIS
    Registers a temporary run and its actual worker identity before creating resources.
    .PARAMETER RunDirectory
    Existing owned run directory.
    .PARAMETER WorkspaceRoot
    Source workspace owning this run.
    .PARAMETER PodmanIdentity
    Explicit hostname/store identity of the engine creating disposable resources.
    #>
    param([string]$RunDirectory,[string]$WorkspaceRoot,$PodmanIdentity)
    $receipt=@{SchemaVersion=1;Kind='QuietCli.DevelopmentWorkstation';RunId=[IO.Path]::GetFileName($RunDirectory);Workspace=[IO.Path]::GetFullPath($WorkspaceRoot);Directory=[IO.Path]::GetFullPath($RunDirectory);Owner=@{Host=(Get-WorkstationHostName);User=[Environment]::UserName;ProcessId=$PID;ProcessStartedUtc=(Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')};State='Running';CreatedUtc=[DateTimeOffset]::UtcNow.ToString('o');FinishedUtc=$null;Resources=@()}
    $receipt.PodmanIdentity=$PodmanIdentity
    Write-WorkstationOwnership $RunDirectory $receipt
    $receipt
}

function Add-WorkstationResource {
    <#
    .SYNOPSIS
    Declares a uniquely labelled container or image before its creation.
    .PARAMETER RunDirectory
    Registered run.
    .PARAMETER Kind
    Container or Image.
    .PARAMETER Name
    Exact owned resource name.
    #>
    param([string]$RunDirectory,[ValidateSet('Container','Image')][string]$Kind,[string]$Name)
    $receipt=Get-Content -LiteralPath ([IO.Path]::Combine($RunDirectory,'ownership.json')) -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable -DateKind String
    if($Name -cnotmatch '\A(localhost/)?quietcli-workstation-[a-z0-9-]+\z'){throw 'WorkstationResourceNameInvalid'}
    $receipt.Resources+=@{Kind=$Kind;Name=$Name;Label=$receipt.RunId;State='Registered'}
    Write-WorkstationOwnership $RunDirectory $receipt
}

function Test-WorkstationOwnerActive {
    <#
    .SYNOPSIS
    Checks a PID together with its creation time; foreign or unverifiable ownership stays protected.
    .PARAMETER Owner
    Persisted worker identity.
    #>
    param($Owner)
    # A persisted identity may lack any field: strict mode refuses an absent member, so fields are read by name and a gap stays protected.
    # The check below returns for a missing owner before any field is read.
    $field={param([string]$Name) if($Owner -is [Collections.IDictionary]){$Owner[$Name]}else{$Owner.PSObject.Properties[$Name]?.Value}}
    if(!$Owner -or (& $field 'Host') -cne (Get-WorkstationHostName)){return $true}
    $processId=& $field 'ProcessId';$started=& $field 'ProcessStartedUtc'
    if(!$processId -or !$started){return $true}
    $process=Get-Process -Id $processId -ErrorAction SilentlyContinue
    if(!$process){return $false}
    try{
        # The cast takes a DateTimeOffset, a DateTime or an invariant date text; anything else fails and stays protected.
        $recorded=[DateTimeOffset]$started
        return $process.StartTime.ToUniversalTime().Ticks -eq $recorded.UtcTicks
    }catch{return $true}
}

function Test-WorkstationDirectoryBoundary {
    <#
    .SYNOPSIS
    Rejects recursive deletion outside the selected report root or through filesystem links.
    .PARAMETER Root
    Explicit managed report root.
    .PARAMETER Path
    Candidate run directory.
    #>
    param([string]$Root,[string]$Path)
    $rootFull=[IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $pathFull=[IO.Path]::GetFullPath($Path)
    $comparison=if($IsWindows){[StringComparison]::OrdinalIgnoreCase}else{[StringComparison]::Ordinal} # coverage: windows-only
    if(!$pathFull.StartsWith($rootFull+[IO.Path]::DirectorySeparatorChar,$comparison)){return $false}
    # The loops advance in their headers, so every walk ends even when its body does nothing.
    for($current=[IO.DirectoryInfo]::new($pathFull);$current;$current=$current.Parent){if($current.Attributes -band [IO.FileAttributes]::ReparsePoint){return $false};if($current.FullName -eq $rootFull){break}}
    $pending=[Collections.Generic.Stack[string]]::new();$pending.Push($pathFull);$directory=$null
    while($pending.TryPop([ref]$directory)){foreach($entry in [IO.DirectoryInfo]::new($directory).EnumerateFileSystemInfos()){
        if($entry.Attributes -band [IO.FileAttributes]::ReparsePoint){return $false}
        if($entry -is [IO.DirectoryInfo]){$pending.Push($entry.FullName)}
    }}
    return $true
}

function Get-WorkstationCleanupDecision {
    <#
    .SYNOPSIS
    Classifies an owned run independently from age-based retention and without changing it.
    .PARAMETER RunDirectory
    Run to inspect.
    .PARAMETER WorkspaceRoot
    Expected owning workspace.
    #>
    param([string]$RunDirectory,[string]$WorkspaceRoot)
    $path=[IO.Path]::Combine($RunDirectory,'ownership.json')
    if(!(Test-Path -LiteralPath $path)){return [pscustomobject]@{State='Unmanaged';Reason='No ownership receipt; preserved';Receipt=$null}}
    try{$receipt=Get-Content -LiteralPath $path -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable -DateKind String}catch{return [pscustomobject]@{State='Protected';Reason='Unreadable ownership receipt';Receipt=$null}}
    if($receipt -isnot [Collections.IDictionary]){return [pscustomobject]@{State='Protected';Reason='Ownership receipt must be an object';Receipt=$null}}
    foreach($field in @('SchemaVersion','Kind','Directory','Workspace','RunId','Owner','State','Resources','CreatedUtc','FinishedUtc')){if(!$receipt.Contains($field)){return [pscustomobject]@{State='Protected';Reason='Incomplete ownership receipt';Receipt=$null}}}
    if($receipt.SchemaVersion -ne 1 -or $receipt.Kind -cne 'QuietCli.DevelopmentWorkstation' -or $receipt.Directory -ne [IO.Path]::GetFullPath($RunDirectory) -or $receipt.Workspace -ne [IO.Path]::GetFullPath($WorkspaceRoot) -or $receipt.RunId -cne [IO.Path]::GetFileName($RunDirectory)){return [pscustomobject]@{State='Protected';Reason='Ownership identity mismatch';Receipt=$receipt}}
    foreach($resource in $receipt.Resources){if($resource.Label -cne $receipt.RunId){return [pscustomobject]@{State='Protected';Reason='Resource belongs to another run';Receipt=$receipt}}}
    if(Test-WorkstationOwnerActive $receipt.Owner){return [pscustomobject]@{State='Active';Reason="Worker $($receipt.Owner.ProcessId) is active or cannot be verified";Receipt=$receipt}}
    [pscustomobject]@{State='Inactive';Reason=$(if($receipt.State -ceq 'Running'){'Abandoned worker; retained until the age policy expires'}else{$receipt.State});Receipt=$receipt}
}

function Invoke-WorkstationResourceCommand {
    <#
    .SYNOPSIS
    Executes one bounded Podman metadata/removal command independently of the product engine.
    .PARAMETER Arguments
    Exact Podman arguments.
    #>
    param([string[]]$Arguments)
    $data=@{Text=[Text.StringBuilder]::new()}
    $result=Invoke-CiProcess podman $Arguments -TimeoutSeconds 30 -State $data -OnOutput {param($e,$s)if($e.Stream -eq 'stdout'){if($s.Text.Length+$e.Text.Length -gt 1048576){throw 'WorkstationResourceMetadataTooLarge'};[void]$s.Text.AppendLine($e.Text)}}
    [pscustomobject]@{Outcome=$result.Outcome;ExitCode=$result.ExitCode;Text=$data.Text.ToString()}
}

function Get-WorkstationPodmanIdentity {
    <#
    .SYNOPSIS
    Reads the current engine/store identity so a later default-connection change cannot hide resources.
    #>
    $query=Invoke-WorkstationResourceCommand @('info','--format','json')
    if($query.Outcome -ne 'Success'){throw 'WorkstationPodmanIdentityUnavailable'}
    $info=$query.Text|ConvertFrom-Json
    # podman info may omit either section: strict mode refuses an absent member, so the fields are read by name.
    $section={param($Value,[string]$Name) if($null -ne $Value){$Value.PSObject.Properties[$Name]?.Value}}
    $hostname=& $section (& $section $info 'host') 'hostname'
    $graphRoot=& $section (& $section $info 'store') 'graphRoot'
    if(!$hostname -or !$graphRoot){throw 'WorkstationPodmanIdentityIncomplete'}
    [pscustomobject]@{Hostname=$hostname;GraphRoot=$graphRoot}
}

function Test-WorkstationPodmanIdentity {
    <#
    .SYNOPSIS
    Protects resources when their original engine/store cannot be verified.
    .PARAMETER Expected
    Engine identity recorded before resource creation.
    #>
    param($Expected)
    if(!$Expected){return $false}
    try{$actual=Get-WorkstationPodmanIdentity;return $actual.Hostname -ceq $Expected.Hostname -and $actual.GraphRoot -ceq $Expected.GraphRoot}catch{return $false}
}

function Remove-WorkstationOwnedResource {
    <#
    .SYNOPSIS
    Removes an inactive resource only when its exact ownership label matches; never uses force or prune.
    .PARAMETER Resource
    Declared resource identity.
    .PARAMETER Preview
    Reads metadata only; does not invoke removal.
    #>
    param($Resource,[switch]$Preview)
    if($Resource.Kind -cnotin @('Container','Image') -or $Resource.Name -cnotmatch '\A(localhost/)?quietcli-workstation-[a-z0-9-]+\z' -or !$Resource.Label){return 'Unverified'}
    $kind=$Resource.Kind.ToLowerInvariant()
    # PSMutant-Equivalent: -ceq -> -eq: the kind is one of the exact literals Container and Image checked above, which do not differ from Image by case only.
    $image=$Resource.Kind -ceq 'Image'
    $exists=Invoke-WorkstationResourceCommand @($kind,'exists',$Resource.Name)
    if($exists.ExitCode -eq 1){return 'Absent'}
    if($exists.Outcome -ne 'Success'){return 'Unverified'}
    $inspection=Invoke-WorkstationResourceCommand @($kind,'inspect',$Resource.Name)
    if($inspection.Outcome -ne 'Success'){return 'Unverified'}
    # An inspection may lack any of these members: strict mode refuses an absent one, so they are read by name and a gap reads as Foreign.
    $field={param($Value,[string]$Name) if($null -ne $Value){$Value.PSObject.Properties[$Name]?.Value}}
    try{$record=@($inspection.Text|ConvertFrom-Json)|Select-Object -First 1;$labels=if($image){& $field $record 'Labels'}else{& $field (& $field $record 'Config') 'Labels'}}catch{return 'Unverified'}
    if((& $field $labels 'io.frenchexdev.quietcli.workstation.run') -cne $Resource.Label){return 'Foreign'}
    if(!$image -and (& $field (& $field $record 'State') 'Running')){return 'InUse'}
    if($image){
        $references=Invoke-WorkstationResourceCommand @('ps','--all','--filter',('ancestor='+$Resource.Name),'--format','{{.ID}}')
        if($references.Outcome -ne 'Success'){return 'Unverified'}
        $Resource.Consumers=@()
        if($references.Text.Trim()){$Resource.Consumers=@($references.Text.Trim() -split '\r?\n');return 'InUse'}
    }
    if($Preview){return 'Eligible'}
    $remove=Invoke-WorkstationResourceCommand @($kind,'rm',$Resource.Name)
    if($remove.Outcome -eq 'Success'){return 'Removed'}
    return 'InUseOrFailed'
}

function Complete-WorkstationRun {
    <#
    .SYNOPSIS
    Releases only finished owned resources and saves a terminal ownership receipt, keeping evidence.
    .PARAMETER RunDirectory
    Registered run.
    .PARAMETER State
    Terminal worker outcome.
    #>
    param([string]$RunDirectory,[string]$State)
    $receipt=Get-Content -LiteralPath ([IO.Path]::Combine($RunDirectory,'ownership.json')) -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable -DateKind String
    $resources=@($receipt.Resources|Sort-Object Kind)
    # The engine is queried only when there is something to release.
    $sameEngine=$resources.Count -and (Test-WorkstationPodmanIdentity $receipt.PodmanIdentity)
    foreach($resource in $resources){
        try{$resource.State=if($sameEngine){Remove-WorkstationOwnedResource $resource}else{'UnverifiedEngine'}}catch{$resource.State='Unverified';$resource.Error=$_.Exception.Message}
    }
    $receipt.State=$State;$receipt.FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o')
    Write-WorkstationOwnership $RunDirectory $receipt
    $receipt
}

Export-ModuleMember -Function Register-WorkstationRun,Add-WorkstationResource,Complete-WorkstationRun,Get-WorkstationCleanupDecision,Test-WorkstationOwnerActive,Test-WorkstationDirectoryBoundary,Remove-WorkstationOwnedResource,Get-WorkstationPodmanIdentity,Test-WorkstationPodmanIdentity
