#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
function Wait-QuietWorkspaceJsonRetry {
    <#
    .SYNOPSIS
    Waits before the next attempt to replace a locked destination.
    .PARAMETER Milliseconds
    Duration of the wait.
    #>
    param([Parameter(Mandatory)][int]$Milliseconds)
    [void][Threading.Tasks.Task]::Delay($Milliseconds).GetAwaiter().GetResult()
}
function Move-QuietWorkspaceJsonTemporary {
    <#
    .SYNOPSIS
    Moves the written temporary file over the destination in one step, replacing an existing file.
    .PARAMETER Source
    Complete temporary file in the destination directory.
    .PARAMETER Destination
    Full destination path.
    #>
    param([Parameter(Mandatory)][string]$Source,[Parameter(Mandatory)][string]$Destination)
    [IO.File]::Move($Source,$Destination,$true)
}
function Write-WorkspaceJson {
    <#
.SYNOPSIS
Publishes UTF-8 JSON atomically, creating missing destination directories for reports and monitors.
    .PARAMETER Path
    Destination JSON path.
    .PARAMETER Value
    State metadata.
    #>
    param([string]$Path,$Value)
    $Path=[IO.Path]::GetFullPath($Path,$PWD.Path)
    $temporary=$Path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    $json=ConvertTo-QuietLfText (ConvertTo-Json -InputObject $Value -Depth 32)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    try{
        [void][IO.File]::WriteAllTextAsync($temporary,$json,[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
        # On Windows a reader can hold the destination for a moment: an access refusal (5), a sharing violation (32) or
        # a lock violation (33) on an existing destination is retried after each of these waits, in milliseconds. They
        # grow to two seconds in all, because a loaded machine can hold a file far longer than a reader needs. The
        # failure after the last wait, and any other one, is raised from the catch.
        $delays=@(20,40,80,160,320,640,740)
        for($attempt=0;$attempt -le $delays.Count;$attempt++){
            try{Move-QuietWorkspaceJsonTemporary -Source $temporary -Destination $Path;break}catch{
                $code=$_.Exception.GetBaseException().HResult -band 65535
                if(!$IsWindows -or $attempt -eq $delays.Count -or $code -notin @(5,32,33) -or ![IO.File]::Exists($Path)){throw}
                Wait-QuietWorkspaceJsonRetry -Milliseconds $delays[$attempt]
            }
        }
    # File.Delete of an absent file returns without error, so the moved temporary needs no existence check.
    }finally{[IO.File]::Delete($temporary)}
}
Export-ModuleMember -Function 'Write-WorkspaceJson'
