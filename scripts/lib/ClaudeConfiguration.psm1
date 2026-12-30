#requires -Version 7.7
Set-StrictMode -Version Latest

function Get-QuietClaudeJsonMember {
    <#
    .SYNOPSIS
    Lists the members of one JSON object of a tokenized document, in document order: {Name, Key, First, Last}.
    .DESCRIPTION
    Name is the decoded member name; Key, First and Last are the token positions of the name and of the first and last
    token of the value. The document must be valid JSON: ConvertFrom-QuietClaudeConfiguration checks it first.
    .PARAMETER Token
    Tokens of the document: strings, literals and the characters { } [ ] : and ,.
    .PARAMETER Open
    Position of the { that opens the object.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Text.RegularExpressions.Match[]]$Token,[Parameter(Mandatory)][int]$Open)
    $index=$Open+1
    while($Token[$index].Value -ne '}'){
        $first=$index+2
        $last=$first
        $depth=0
        while($true){
            if($Token[$last].Value -in @('{','[')){$depth++}
            if($Token[$last].Value -in @('}',']')){$depth--}
            if($depth -eq 0){break}
            $last++
        }
        [pscustomobject]@{Name=[Text.Json.JsonSerializer]::Deserialize[string]($Token[$index].Value);Key=$index;First=$first;Last=$last}
        $index=$last+1
        if($Token[$index].Value -eq ','){$index++}
    }
}

function ConvertFrom-QuietClaudeConfiguration {
    <#
    .SYNOPSIS
    Reads a Claude Code configuration file into {Text, Projects}, its text and the location of each project entry.
    .DESCRIPTION
    Projects lists the members of the top-level projects object in document order, {Name, Start, End, Content}: Start
    and End delimit the entry in Text, and Content is its value without insignificant white space, so two entries
    that differ by layout only have the same Content. A configuration without projects has none. A file that is not
    strict UTF-8 without BOM, is not a JSON object, repeats a member name or holds a projects value that is not an
    object fails with ClaudeConfigurationInvalid and the file name, never with its content.
    .PARAMETER Bytes
    Content of the file.
    .PARAMETER Name
    File name used in errors.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes,[Parameter(Mandatory)][string]$Name)
    $invalid='ClaudeConfigurationInvalid: '+$Name
    try{
        $text=[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback).GetString($Bytes)
        [Text.Json.JsonDocument]::Parse($text,[Text.Json.JsonDocumentOptions]@{AllowDuplicateProperties=$false}).Dispose()
        $tokens=[Text.RegularExpressions.Match[]]@([regex]::Matches($text,'"(?>[^"\\]+|\\.)*"|[{}\[\]:,]|[^\s{}\[\]:,"]+'))
        if($tokens[0].Value -ne '{'){throw $invalid}
        $projects=Get-QuietClaudeJsonMember -Token $tokens -Open 0 | Where-Object {$_.Name -ceq 'projects'}
        $entries=@(if($null -ne $projects){
            if($tokens[$projects.First].Value -ne '{'){throw $invalid}
            foreach($member in Get-QuietClaudeJsonMember -Token $tokens -Open $projects.First){
                $end=$tokens[$member.Last]
                [pscustomobject]@{
                    Name=$member.Name
                    Start=$tokens[$member.Key].Index
                    End=$end.Index+$end.Length
                    Content=@($tokens[$member.First..$member.Last] | ForEach-Object {$_.Value}) -join "`n"
                }
            }
        })
    }
    # A name that ends in the middle of a surrogate pair is valid JSON but has no decoded form: InvalidOperationException.
    catch [Text.DecoderFallbackException],[Text.Json.JsonException],[InvalidOperationException]{throw $invalid}
    [pscustomobject]@{Text=$text;Projects=[object[]]$entries}
}

function Get-QuietClaudeDuplicateProject {
    <#
    .SYNOPSIS
    Returns the projects listed twice because of the case of the drive letter: {Lower, Upper, Identical}.
    .DESCRIPTION
    Two entries are a pair when their paths differ only by the case of the drive letter, such as c:/code/app and
    C:/code/app. Any other difference of case makes two projects. Identical tells whether both hold the same content.
    .PARAMETER Project
    Project entries of ConvertFrom-QuietClaudeConfiguration.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Project)
    $contents=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach($entry in $Project){$contents[$entry.Name]=$entry.Content}
    foreach($entry in $Project){
        if($entry.Name -cnotmatch '\A[A-Z]:[\\/]'){continue}
        $lower=$entry.Name.Substring(0,1).ToLowerInvariant()+$entry.Name.Substring(1)
        if(!$contents.ContainsKey($lower)){continue}
        [pscustomobject]@{Lower=$lower;Upper=$entry.Name;Identical=$entry.Content -ceq $contents[$lower]}
    }
}

function Get-QuietClaudeTextWithoutProject {
    <#
    .SYNOPSIS
    Returns the text of a configuration without some project entries; every other character is kept as it is.
    .PARAMETER Configuration
    Result of ConvertFrom-QuietClaudeConfiguration.
    .PARAMETER Name
    Exact names of the entries to leave out.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Configuration,[Parameter(Mandatory)][string[]]$Name)
    $text=$Configuration.Text
    $projects=$Configuration.Projects
    $builder=[Text.StringBuilder]::new($text.Substring(0,$projects[0].Start))
    $previous=$null
    $kept=$false
    foreach($entry in $projects){
        if($Name -cnotcontains $entry.Name){
            # The first entry kept starts at its name; each other one brings the comma and the white space before it.
            $start=if($kept){$previous.End}else{$entry.Start}
            [void]$builder.Append($text.Substring($start,$entry.End-$start))
            $kept=$true
        }
        $previous=$entry
    }
    $builder.Append($text.Substring($previous.End)).ToString()
}

function Assert-QuietClaudeStopped {
    <#
    .SYNOPSIS
    Fails with ClaudeStillRunning while a claude process runs, since it would write its own copy over the change.
    .DESCRIPTION
    Under -WhatIf, where nothing is written, it warns instead.
    #>
    [CmdletBinding()]
    param()
    $count=@(Get-Process -Name 'claude' -ErrorAction Ignore).Count
    if($count -eq 0){return}
    $message='ClaudeStillRunning: '+$count+' claude process(es); close every Claude session and the editors that host one'
    if(!$WhatIfPreference){throw $message}
    Write-Warning $message
}

function Get-QuietClaudeBackup {
    <#
    .SYNOPSIS
    Returns the path of the newest <file>.<UTC stamp>.bak next to a configuration file, or nothing without one.
    .PARAMETER Path
    Full path of the configuration file, which may be missing.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $directory=[IO.Path]::GetDirectoryName($Path)
    if(![IO.Directory]::Exists($directory)){return}
    $pattern='\A'+[regex]::Escape([IO.Path]::GetFileName($Path))+'\.[0-9]{8}T[0-9]{9}Z\.bak\z'
    $names=[string[]]@([IO.Directory]::GetFiles($directory) | ForEach-Object {[IO.Path]::GetFileName($_)} | Where-Object {$_ -cmatch $pattern})
    if($names.Count -eq 0){return}
    [Array]::Sort($names,[StringComparer]::Ordinal)
    [IO.Path]::Combine($directory,$names[-1])
}

function Restore-QuietClaudeConfiguration {
    <#
    .SYNOPSIS
    Puts the newest backup of a configuration file back in its place.
    .DESCRIPTION
    The backup becomes the configuration file again, byte for byte, so it no longer exists as a backup and the next
    call restores the one before it. The replaced file is kept as <file>.<UTC stamp>.undone. A backup that is not a
    valid configuration is refused. Returns {Path, Outcome, Removed, Source, Saved}: Outcome Restored, Source the
    backup and Saved the replaced file, if there was one. A change declined by -WhatIf or -Confirm returns nothing.
    .PARAMETER Path
    Full path of the configuration file, which may be missing.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path)
    $backup=Get-QuietClaudeBackup -Path $Path
    if($null -eq $backup){throw ('ClaudeBackupMissing: '+$Path)}
    $null=ConvertFrom-QuietClaudeConfiguration -Bytes ([IO.File]::ReadAllBytes($backup)) -Name $backup
    Assert-QuietClaudeStopped
    $saved=if([IO.File]::Exists($Path)){$Path+'.'+[DateTime]::UtcNow.ToString('yyyyMMdd\THHmmssfff\Z',[Globalization.CultureInfo]::InvariantCulture)+'.undone'}
    $action='Restore '+$backup+$(if($saved){' after a copy to '+$saved})
    if(!$PSCmdlet.ShouldProcess($Path,$action)){return}
    if($saved){[IO.File]::Copy($Path,$saved)}
    [IO.File]::Move($backup,$Path,$true)
    [pscustomobject]@{Path=$Path;Outcome='Restored';Removed=[string[]]@();Source=$backup;Saved=$saved}
}

function Invoke-QuietScriptRemoveDuplicateClaudeProject {
    <#
    .SYNOPSIS
    Removes the projects that a Claude Code configuration lists twice because of the case of the drive letter, or
    undoes it.
    .DESCRIPTION
    An entry is removed only when its twin holds the same content; a pair that differs is kept, with a warning. Every
    other byte of the file stays as it is. The file is first copied to <file>.<UTC stamp>.bak. A file that changes
    during the run fails with ClaudeConfigurationChanged and is left alone. Returns {Path, Outcome, Removed, Source,
    Saved}: Outcome Updated or Unchanged, Removed the entries left out and Saved the backup. A change declined by
    -WhatIf or -Confirm returns nothing. -Undo calls Restore-QuietClaudeConfiguration instead.
    .PARAMETER Keep
    Drive letter case of the entry kept: Lower (default) or Upper.
    .PARAMETER Undo
    Restores the newest backup.
    .PARAMETER Path
    Configuration file; defaults to .claude.json in the user profile.
    #>
    # PSMutant-Equivalent: 'Remove' -> '': without a default, PowerShell still binds a call that names neither -Keep nor -Undo to Remove, the only set with no mandatory parameter.
    [CmdletBinding(SupportsShouldProcess,DefaultParameterSetName='Remove')]
    param(
        [Parameter(ParameterSetName='Remove')][ValidateSet('Lower','Upper',IgnoreCase=$false)][string]$Keep='Lower',
        [Parameter(Mandatory,ParameterSetName='Undo')][switch]$Undo,
        [ValidateNotNullOrEmpty()][string]$Path=[IO.Path]::Combine([Environment]::GetFolderPath('UserProfile'),'.claude.json')
    )
    $Path=$PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)
    if($Undo){return Restore-QuietClaudeConfiguration -Path $Path}
    if(![IO.File]::Exists($Path)){throw ('ClaudeConfigurationMissing: '+$Path)}
    $bytes=[IO.File]::ReadAllBytes($Path)
    $configuration=ConvertFrom-QuietClaudeConfiguration -Bytes $bytes -Name $Path
    $removed=[string[]]@(foreach($pair in Get-QuietClaudeDuplicateProject -Project $configuration.Projects){
        if(!$pair.Identical){Write-Warning ('Both entries kept, their contents differ: '+$pair.Lower);continue}
        # PSMutant-Equivalent: -ceq -> -eq: ValidateSet refuses a value written in another case, so Keep is one of the exact literals Lower and Upper.
        if($Keep -ceq 'Lower'){$pair.Upper}else{$pair.Lower}
    })
    if($removed.Count -eq 0){return [pscustomobject]@{Path=$Path;Outcome='Unchanged';Removed=$removed;Source=$null;Saved=$null}}
    Assert-QuietClaudeStopped
    $text=Get-QuietClaudeTextWithoutProject -Configuration $configuration -Name $removed
    $backup=$Path+'.'+[DateTime]::UtcNow.ToString('yyyyMMdd\THHmmssfff\Z',[Globalization.CultureInfo]::InvariantCulture)+'.bak'
    if(!$PSCmdlet.ShouldProcess($Path,'Remove '+($removed -join ', ')+' after a backup to '+$backup)){return}
    [IO.File]::Copy($Path,$backup)
    if(![Linq.Enumerable]::SequenceEqual[byte]($bytes,[IO.File]::ReadAllBytes($backup))){
        [IO.File]::Delete($backup)
        throw ('ClaudeConfigurationChanged: '+$Path)
    }
    # Written beside the target, then renamed over it: an interrupted write leaves the previous file.
    $next=$Path+'.quiet-new'
    [IO.File]::WriteAllText($next,$text,[Text.UTF8Encoding]::new($false))
    [IO.File]::Move($next,$Path,$true)
    [pscustomobject]@{Path=$Path;Outcome='Updated';Removed=$removed;Source=$null;Saved=$backup}
}

Export-ModuleMember -Function ConvertFrom-QuietClaudeConfiguration,Get-QuietClaudeDuplicateProject,Get-QuietClaudeTextWithoutProject,Get-QuietClaudeBackup,Restore-QuietClaudeConfiguration,Invoke-QuietScriptRemoveDuplicateClaudeProject
