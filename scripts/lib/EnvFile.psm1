#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'TextLines.psm1')) -DisableNameChecking -ErrorAction Stop
function Read-QuietEnvText {
    <#
    .SYNOPSIS
    Reads at most one MiB of strict UTF-8 dotenv text without evaluating its contents.
    .PARAMETER Path
    Exact dotenv file; an absent file returns null.
    .PARAMETER Raw
    Preserves the BOM and original line endings for exact write-idempotence comparisons.
    #>
    param([Parameter(Mandatory)][string]$Path,[switch]$Raw)
    if(![IO.File]::Exists($Path)){return}
    $stream=[IO.FileStream]::new($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try{
        # One byte past the limit is enough to detect an oversized file; the read stops early at the end of the file.
        $buffer=[byte[]]::new(1048577)
        $count=$stream.ReadAtLeastAsync([Memory[byte]]::new($buffer),$buffer.Length,$false).AsTask().GetAwaiter().GetResult()
        if($count -gt 1048576){throw 'EnvFileSizeLimit'}
        $text=(Get-QuietEnvEncoding).GetString($buffer,0,$count)
        if($Raw){return $text}
        if($text.Length -and $text[0] -eq [char]0xfeff){$text=$text.Substring(1)}
        return ConvertTo-QuietLfText $text
    }finally{$stream.Dispose()}
}
function Get-QuietEnvEncoding {
    <#
    .SYNOPSIS
    Returns the strict UTF-8 encoding without BOM used by every dotenv read, size check and write: invalid text fails instead of being replaced.
    #>
    [Text.UTF8Encoding]::new($false,$true)
}
function Wait-QuietEnvPublishRetry {
    <#
    .SYNOPSIS
    Waits before the next attempt to replace a dotenv file another process holds.
    .PARAMETER Milliseconds
    Duration of the wait.
    #>
    param([Parameter(Mandatory)][int]$Milliseconds)
    [void][Threading.Tasks.Task]::Delay($Milliseconds).GetAwaiter().GetResult()
}
function Move-QuietEnvTemporary {
    <#
    .SYNOPSIS
    Moves a written temporary file over the dotenv path in one step: File.Replace over an existing destination, File.Move otherwise.
    .PARAMETER Temporary
    Complete temporary file in the destination directory.
    .PARAMETER Path
    Full dotenv path.
    #>
    param([Parameter(Mandatory)][string]$Temporary,[Parameter(Mandatory)][string]$Path)
    if([IO.File]::Exists($Path)){[IO.File]::Replace($Temporary,$Path,[NullString]::Value)}else{[IO.File]::Move($Temporary,$Path)}
}
function Publish-QuietEnvFile {
    <#
    .SYNOPSIS
    Moves a written temporary file over the dotenv path in one step, retrying a destination briefly held elsewhere.
    .DESCRIPTION
    Move-QuietEnvTemporary performs the move. On Windows a scanner
    or an indexer can hold the destination for a moment: a sharing violation (32), a lock violation (33), an access
    refusal (5) or a destination that cannot be removed (1175) is retried up to 9 times, 50 ms apart; any other
    failure, and the last one, is raised unchanged. On another platform every failure is raised at once.
    .PARAMETER Temporary
    Complete temporary file in the destination directory.
    .PARAMETER Path
    Full dotenv path.
    #>
    param([Parameter(Mandatory)][string]$Temporary,[Parameter(Mandatory)][string]$Path)
    # Ten attempts at most: the last failure, or any other one, is raised from the catch below.
    for($attempt=0;$attempt -le 9;$attempt++){
        try{
            Move-QuietEnvTemporary -Temporary $Temporary -Path $Path
            return
        }catch{
            $code=$_.Exception.GetBaseException().HResult -band 65535
            if(!$IsWindows -or $attempt -ge 9 -or $code -notin @(5,32,33,1175)){throw}
            Wait-QuietEnvPublishRetry -Milliseconds 50
        }
    }
}
function ConvertFrom-QuietEnvLiteral {
    <#
    .SYNOPSIS
    Decodes one single-line dotenv literal with no interpolation or command evaluation.
    .PARAMETER Text
    Raw assignment value, including optional quotes and trailing comment.
    #>
    param([AllowEmptyString()][string]$Text)
    $value=$Text.Trim()
    if(!$value -or $value.StartsWith('#')){return ''}
    if($value[0] -notin @([char]34,[char]39)){return ([regex]::Replace($value,'\s+#.*\z','')).TrimEnd()}
    $quote=$value[0];$result=[Text.StringBuilder]::new()
    for($index=1;$index -lt $value.Length;$index++){
        $character=$value[$index]
        # A backslash that ends the text has no next character: strict mode refuses an index past the end, so it is bounded.
        if($quote -eq [char]34 -and $character -eq [char]92 -and $index+1 -lt $value.Length -and $value[$index+1] -in @([char]34,[char]92)){
            [void]$result.Append($value[++$index]);continue
        }
        if($character -eq $quote){
            $tail=$value.Substring($index+1).Trim()
            if($tail -and !$tail.StartsWith('#')){throw 'EnvValueTrailingContent'}
            return $result.ToString()
        }
        [void]$result.Append($character)
    }
    throw 'EnvValueUnclosedQuote'
}
function Get-QuietEnvValue {
    <#
    .SYNOPSIS
    Reads only the requested case-sensitive key and rejects ambiguous duplicate assignments.
    .PARAMETER Path
    Dotenv file path.
    .PARAMETER Key
    Identifier to read; absent files or keys return null, unlike an assigned empty string.
    #>
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][ValidatePattern('\A[A-Za-z_][A-Za-z0-9_]*\z')][string]$Key)
    $text=Read-QuietEnvText $Path
    if($null -eq $text){return}
    $pattern='^\s*(?:export\s+)?'+[regex]::Escape($Key)+'\s*=(?<value>.*)$'
    $found=$false;$value=$null
    foreach($line in $text.Split("`n")){
        $match=[regex]::Match($line,$pattern)
        if(!$match.Success){continue}
        if($found){throw ('EnvKeyDuplicate: '+$Key)}
        $found=$true;$value=ConvertFrom-QuietEnvLiteral $match.Groups['value'].Value
    }
    return $value
}
function Set-QuietEnvValue {
    <#
    .SYNOPSIS
    Atomically sets one quoted dotenv key, preserving unrelated lines and emitting metadata without values.
    .PARAMETER Path
    File to create or update; writes use UTF-8 without a BOM and LF line endings.
    .PARAMETER Key
    Case-sensitive identifier; duplicate assignments for this key are consolidated.
    .PARAMETER Value
    Literal single-line value; variables and commands are never evaluated.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][ValidatePattern('\A[A-Za-z_][A-Za-z0-9_]*\z')][string]$Key,[Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    if($Value.IndexOfAny([char[]]@([char]0,[char]10,[char]13)) -ge 0){throw 'EnvValueMustBeSingleLine'}
    $pathFull=[IO.Path]::GetFullPath($Path,$PWD.Path)
    # Any link at the path (file symbolic link, directory symbolic link or junction) is refused, never followed.
    if([IO.Path]::Exists($pathFull) -and ([IO.File]::GetAttributes($pathFull) -band [IO.FileAttributes]::ReparsePoint)){throw 'EnvFileWriteLinkRejected'}
    $before=Read-QuietEnvText $pathFull -Raw
    $lines=[Collections.Generic.List[string]]::new()
    if($null -ne $before -and $before.Length){
        $content=$before
        if($content[0] -eq [char]0xfeff){$content=$content.Substring(1)}
        $content=ConvertTo-QuietLfText $content
        if($content.EndsWith("`n")){$content=$content.Substring(0,$content.Length-1)}
        foreach($line in $content.Split("`n")){$lines.Add($line)}
    }
    $pattern='^\s*(?:export\s+)?'+[regex]::Escape($Key)+'\s*='
    $indices=[Collections.Generic.List[int]]::new();$position=0
    foreach($line in $lines){if($line -cmatch $pattern){$indices.Add($position)};$position++}
    $literal=$Key+'="'+$Value.Replace('\','\\').Replace('"','\"')+'"'
    if($indices.Count){
        $lines[$indices[0]]=$literal
        for($index=$indices.Count-1;$index -gt 0;$index--){$lines.RemoveAt($indices[$index])}
    }else{$lines.Add($literal)}
    $after=($lines -join "`n")+"`n"
    if((Get-QuietEnvEncoding).GetByteCount($after) -gt 1048576){throw 'EnvFileSizeLimit'}
    $changed=$null -eq $before -or $before -cne $after
    if(!$changed){return [pscustomobject]@{Path=$pathFull;Key=$Key;Changed=$false}}
    if(!$PSCmdlet.ShouldProcess($pathFull,('Set dotenv key '+$Key))){return}
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($pathFull))
    $temporary=$pathFull+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try{
        [void][IO.File]::WriteAllTextAsync($temporary,$after,(Get-QuietEnvEncoding)).GetAwaiter().GetResult()
        if(!$IsWindows){[IO.File]::SetUnixFileMode($temporary,([IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite))}
        Publish-QuietEnvFile -Temporary $temporary -Path $pathFull
    # File.Delete of an absent file returns without error, so the published temporary needs no existence check.
    }finally{[IO.File]::Delete($temporary)}
    [pscustomobject]@{Path=$pathFull;Key=$Key;Changed=$true}
}

Export-ModuleMember -Function 'Read-QuietEnvText','ConvertFrom-QuietEnvLiteral','Get-QuietEnvValue','Set-QuietEnvValue'
