#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop

function ConvertFrom-QuietWslIni {
    <#
    .SYNOPSIS
    Reads a WSL configuration template into its ordered settings, {Section, Key, Value}, and rejects anything else.
    .DESCRIPTION
    A line is blank, a comment starting with # or ;, a [section] header, or key=value inside a section. Section and key
    names are letters, digits, '.', '_' or '-'; the value is the trimmed text after the first '=' and holds no control
    character. A key before any section, a key set twice in one section (ignoring case) or any other line fails with
    the template name and the line number.
    .PARAMETER Text
    Template text.
    .PARAMETER Name
    Template name used in errors.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][string]$Name)
    $settings=[Collections.Generic.List[object]]::new()
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $section=$null
    $lines=$Text -split '\r?\n'
    for($index=0;$index -lt $lines.Count;$index++){
        $line=$lines[$index].Trim()
        if($line.Length -eq 0 -or $line.StartsWith('#') -or $line.StartsWith(';')){continue}
        $header=[regex]::Match($line,'\A\[([A-Za-z0-9._-]+)\]\z')
        if($header.Success){$section=$header.Groups[1].Value;continue}
        $setting=[regex]::Match($line,'\A([A-Za-z0-9._-]+)\s*=\s*([^\x00-\x1F\x7F]*)\z')
        if(!$setting.Success -or $null -eq $section -or !$seen.Add($section+'/'+$setting.Groups[1].Value)){throw ('WslTemplateInvalid: '+$Name+': line '+($index+1))}
        $settings.Add([pscustomobject]@{Section=$section;Key=$setting.Groups[1].Value;Value=$setting.Groups[2].Value})
    }
    $settings.ToArray()
}

function Get-QuietWslTemplateText {
    <#
    .SYNOPSIS
    Returns the text a WSL template writes to its target: the whole template, comments included, with LF line endings.
    .DESCRIPTION
    The template is validated by ConvertFrom-QuietWslIni first. CRLF becomes LF and the text ends with LF unless it is
    empty. Nothing is merged: WSL applies its own default to every key the template does not set.
    .PARAMETER Path
    Template file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $text=[IO.File]::ReadAllText($Path)
    $null=ConvertFrom-QuietWslIni -Text $text -Name ([IO.Path]::GetFileName($Path))
    $text=$text.Replace("`r`n","`n")
    if($text.Length -and !$text.EndsWith("`n")){$text+="`n"}
    $text
}

function Get-QuietWslTemplate {
    <#
    .SYNOPSIS
    Lists the WSL templates of a checkout: {Kind, Name, Path, Local}, Windows first, then distributions in ordinal
    order.
    .DESCRIPTION
    .wsl/wsl.conf.tpl is the template of the Windows .wslconfig (Kind Windows). Each .wsl/<distribution>.wsl.conf is
    the template of /etc/wsl.conf in that distribution (Kind Distribution); a distribution name is a letter or digit
    followed by letters, digits, '.', '_' or '-'. Other files are ignored. .wsl/local/, ignored by Git, holds the
    templates of one workstation in the same layout: a local template replaces the shared one of the same name, and
    Local tells which one is listed.
    .PARAMETER WorkspaceRoot
    Checkout holding the .wsl directory.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $directory=[IO.Path]::Combine($WorkspaceRoot,'.wsl')
    if(![IO.Directory]::Exists($directory)){throw ('WslTemplateDirectoryMissing: '+$directory)}
    $windows=$null
    $distributions=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $suffix='.wsl.conf'
    foreach($local in @($false,$true)){
        $folder=if($local){[IO.Path]::Combine($directory,'local')}else{$directory}
        if(![IO.Directory]::Exists($folder)){continue}
        $path=[IO.Path]::Combine($folder,'wsl.conf.tpl')
        if([IO.File]::Exists($path)){$windows=[pscustomobject]@{Kind='Windows';Name='Windows';Path=$path;Local=$local}}
        foreach($file in @([IO.Directory]::GetFiles($folder) | ForEach-Object {[IO.Path]::GetFileName($_)} | Where-Object {$_.EndsWith($suffix,[StringComparison]::Ordinal)})){
            $name=$file.Substring(0,$file.Length-$suffix.Length)
            if($name -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*\z'){throw ('WslTemplateNameInvalid: '+$file)}
            $distributions[$name]=[pscustomobject]@{Kind='Distribution';Name=$name;Path=[IO.Path]::Combine($folder,$file);Local=$local}
        }
    }
    if($null -ne $windows){$windows}
    $names=[string[]]@($distributions.Keys)
    [Array]::Sort($names,[StringComparer]::Ordinal)
    foreach($name in $names){$distributions[$name]}
}

function ConvertTo-QuietWslLocalTemplateText {
    <#
    .SYNOPSIS
    Returns the text of a local template created from another template: its own header, then the source without the
    comment lines that start it.
    .DESCRIPTION
    The header names the distribution, .wsl/local/<Name>.wsl.conf and the source, so that the copy in the
    distribution tells where it comes from. The text is in LF and ends with LF; a blank line separates the header from
    the settings. The header holds only comments, so a valid source gives a valid template.
    .PARAMETER Text
    Source template text, already validated.
    .PARAMETER Name
    Distribution of the new template.
    .PARAMETER Source
    Path of the source template, relative to the checkout, for the header.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][string]$Name,[Parameter(Mandatory)][string]$Source)
    # The leading comment lines, then the blank lines after them, give way to the new header.
    $body=($Text.Replace("`r`n","`n").TrimEnd("`n")+"`n") -creplace '\A(?:#[^\n]*\n)*(?:[ \t]*\n)*',''
    $header=@(
        '# /etc/wsl.conf of the '+$Name+' distribution.'
        '# Source: .wsl/local/'+$Name+'.wsl.conf in the Quietly checkout, not tracked by Git, created from'
        '# '+$Source+' by scripts/New-WslTemplate.ps1 and copied whole by scripts/Set-WslConfiguration.ps1.'
        '# Edit the source, not this file: the next run replaces it.'
        '# A key not set here takes the WSL default. Changes take effect after: wsl --terminate '+$Name
        '# Reference: https://learn.microsoft.com/windows/wsl/wsl-config#wslconf'
    )
    ($header -join "`n")+"`n"+$(if($body.Length){"`n"+$body})
}

function Invoke-QuietScriptNewWslTemplate {
    <#
    .SYNOPSIS
    Creates .wsl/local/<Distribution>.wsl.conf, a template of one workstation that Git ignores, from another template.
    .DESCRIPTION
    The source is the template named -From, local or shared, as Get-QuietWslTemplate resolves it; it is validated
    first (WslTemplateMissing, WslTemplateInvalid). Its settings and comments are kept; its leading comment lines are
    replaced by a header for the new distribution (ConvertTo-QuietWslLocalTemplateText). An existing local template
    fails with WslTemplateExists unless -Force, which keeps a copy as <file>.<UTC stamp>.bak first. The distribution
    need not be registered yet. Nothing is applied to WSL: Set-WslConfiguration.ps1 or Set-PodmanMachine.ps1 does.
    Returns {Name, Path, Source, Outcome}, Outcome Created or Replaced; a change declined by -WhatIf or -Confirm
    returns nothing.
    .PARAMETER Distribution
    WSL distribution the template configures, exactly as wsl.exe --list prints it.
    .PARAMETER From
    Name of the source template; defaults to podman-machine-default.
    .PARAMETER Force
    Replaces an existing local template after a backup.
    .PARAMETER WorkspaceRoot
    Checkout holding the .wsl directory; defaults to this checkout.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Distribution,
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$From='podman-machine-default',
        [switch]$Force,
        [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($PSScriptRoot))
    )
    # One template at most: Get-QuietWslTemplate lists each distribution name once.
    $source=Get-QuietWslTemplate -WorkspaceRoot $WorkspaceRoot | Where-Object {
        # PSMutant-Equivalent: -ceq -> -eq: a template kind is one of the literals Windows and Distribution, which do not differ by case only.
        $_.Kind -ceq 'Distribution' -and
        $_.Name -ceq $From}
    if($null -eq $source){throw ('WslTemplateMissing: '+$From+'.wsl.conf')}
    $relative=$(if($source.Local){'.wsl/local/'}else{'.wsl/'})+$From+'.wsl.conf'
    $text=ConvertTo-QuietWslLocalTemplateText -Text (Get-QuietWslTemplateText -Path $source.Path) -Name $Distribution -Source $relative
    $directory=[IO.Path]::Combine($WorkspaceRoot,'.wsl','local')
    $path=[IO.Path]::Combine($directory,$Distribution+'.wsl.conf')
    $exists=[IO.File]::Exists($path)
    if($exists -and !$Force){throw ('WslTemplateExists: '+$path)}
    $stamp=[DateTime]::UtcNow.ToString('yyyyMMdd\THHmmss\Z',[Globalization.CultureInfo]::InvariantCulture)
    $backup=$path+'.'+$stamp+'.bak'
    $action=if($exists){'Replace from '+$relative+' after a backup to '+$backup}else{'Create from '+$relative}
    if(!$PSCmdlet.ShouldProcess($path,$action)){return}
    [void][IO.Directory]::CreateDirectory($directory)
    Write-QuietWslWindowsFile -Path $path -Text $text -Backup $backup
    [pscustomobject]@{Name=$Distribution;Path=$path;Source=$source.Path;Outcome=$(if($exists){'Replaced'}else{'Created'})}
}

function Get-QuietWslDistributionCompletion {
    <#
    .SYNOPSIS
    Returns the distributions that have a .wsl/<distribution>.wsl.conf template and start with a typed word, ignoring
    case, for the Tab completion of -Distribution and -From. Returns nothing when the checkout has no .wsl directory.
    .PARAMETER WorkspaceRoot
    Default checkout holding the .wsl directory.
    .PARAMETER Argument
    $PSBoundParameters of the completer block. wordToComplete is the text typed so far; empty completes every
    distribution. fakeBoundParameters holds the parameters typed so far: its WorkspaceRoot entry replaces the default.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][Collections.IDictionary]$Argument)
    $root=[string]($Argument['fakeBoundParameters']['WorkspaceRoot'] ?? $WorkspaceRoot)
    if(![IO.Directory]::Exists([IO.Path]::Combine($root,'.wsl'))){return}
    @(Get-QuietWslTemplate -WorkspaceRoot $root) |
        Where-Object {$_.Kind -ceq 'Distribution' -and $_.Name.StartsWith($Argument['wordToComplete'],[StringComparison]::OrdinalIgnoreCase)} |
        ForEach-Object {$_.Name}
}

function Invoke-QuietWslCommand {
    <#
    .SYNOPSIS
    Runs wsl.exe with UTF-8 messages and returns {Outcome, ExitCode, Output, Error}: its standard output lines and the
    first line of its standard error.
    .PARAMETER ArgumentList
    Exact wsl.exe argument vector.
    .PARAMETER InputText
    Optional standard input.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$ArgumentList,[AllowEmptyString()][string]$InputText)
    $state=[pscustomobject]@{Output=[Collections.Generic.List[string]]::new();Error=$null}
    $parameters=@{FilePath='wsl.exe';ArgumentList=$ArgumentList;TimeoutSeconds=300;State=$state;OnOutput={param($record,$state)
        # wsl.exe writes its own messages in UTF-16 unless WSL_UTF8 is set; dropping NUL keeps an old wsl.exe readable.
        $text=$record.Text.Replace([string][char]0,'')
        if($record.Stream -ceq 'stdout'){$state.Output.Add($text)}elseif($null -eq $state.Error -and $text.Trim().Length){$state.Error=$text.Trim()}
    }}
    if($PSBoundParameters.ContainsKey('InputText')){$parameters.InputText=$InputText}
    $previous=$env:WSL_UTF8
    $env:WSL_UTF8='1'
    try{$result=Invoke-CiProcess @parameters}
    catch [Management.Automation.CommandNotFoundException]{throw 'WslUnavailable: wsl.exe was not found.'}
    finally{$env:WSL_UTF8=$previous}
    [pscustomobject]@{Outcome=$result.Outcome;ExitCode=$result.ExitCode;Output=[string[]]$state.Output.ToArray();Error=$state.Error}
}

function Get-QuietWslDistribution {
    <#
    .SYNOPSIS
    Returns the names of the WSL distributions registered for the current user.
    #>
    [CmdletBinding()]
    param()
    $result=Invoke-QuietWslCommand -ArgumentList @('--list','--quiet')
    if($result.Outcome -cne 'Success'){throw ('WslListFailed: exit '+$result.ExitCode+': '+$result.Error)}
    [string[]]@($result.Output | ForEach-Object {$_.Trim()} | Where-Object {$_.Length})
}

function Get-QuietWslRegisteredCompletion {
    <#
    .SYNOPSIS
    Returns the registered WSL distributions that start with a typed word, ignoring case, in ordinal order, for the
    Tab completion of New-WslTemplate.ps1 -Distribution. Returns nothing when wsl.exe cannot list them.
    .PARAMETER Argument
    $PSBoundParameters of the completer block; only wordToComplete, the text typed so far, is read. Empty completes
    every distribution.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.IDictionary]$Argument)
    try{$names=[string[]]@(Get-QuietWslDistribution)}catch{return}
    [Array]::Sort($names,[StringComparer]::Ordinal)
    $names | Where-Object {$_.StartsWith($Argument['wordToComplete'],[StringComparison]::OrdinalIgnoreCase)}
}

function Stop-QuietWslDistribution {
    <#
    .SYNOPSIS
    Terminates a running WSL distribution (wsl.exe --terminate); a stopped one stays stopped.
    .PARAMETER Distribution
    Registered distribution name.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Distribution)
    $result=Invoke-QuietWslCommand -ArgumentList @('--terminate',$Distribution)
    if($result.Outcome -cne 'Success'){throw ('WslDistributionStopFailed: '+$Distribution+': exit '+$result.ExitCode+': '+$result.Error)}
}

function Read-QuietWslDistributionFile {
    <#
    .SYNOPSIS
    Returns the text of a file inside a WSL distribution, read as root, or $null when the file does not exist.
    .DESCRIPTION
    Lines are joined with LF and the text ends with LF unless the file is empty.
    .PARAMETER Distribution
    Registered distribution name.
    .PARAMETER Path
    Absolute path inside the distribution.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Distribution,[Parameter(Mandatory)][string]$Path)
    $script='if [ -e "$1" ]; then exec cat -- "$1"; fi; exit 3'
    $result=Invoke-QuietWslCommand -ArgumentList @('--distribution',$Distribution,'--user','root','--exec','sh','-c',$script,'sh',$Path)
    if($result.ExitCode -eq 3){return}
    if($result.Outcome -cne 'Success'){throw ('WslDistributionReadFailed: '+$Distribution+': exit '+$result.ExitCode+': '+$result.Error)}
    if(!$result.Output.Count){return ''}
    ($result.Output -join "`n")+"`n"
}

function Write-QuietWslDistributionFile {
    <#
    .SYNOPSIS
    Replaces a file inside a WSL distribution, as root, after copying an existing one to a backup path.
    .DESCRIPTION
    The text goes to a sibling file through standard input, then is renamed over the target, so a failed write leaves
    the previous file in place. An existing backup is never replaced: the write then fails.
    .PARAMETER Distribution
    Registered distribution name.
    .PARAMETER Path
    Absolute path inside the distribution.
    .PARAMETER Text
    New content, at most 16 KiB.
    .PARAMETER Backup
    Absolute path that receives a copy of the existing file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Distribution,[Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][string]$Backup)
    $script='set -e; if [ -e "$1" ]; then [ ! -e "$2" ]; cp -p -- "$1" "$2"; fi; cat > "$1.quiet-new"; mv -f -- "$1.quiet-new" "$1"'
    $result=Invoke-QuietWslCommand -ArgumentList @('--distribution',$Distribution,'--user','root','--exec','sh','-c',$script,'sh',$Path,$Backup) -InputText $Text
    if($result.Outcome -cne 'Success'){throw ('WslDistributionWriteFailed: '+$Distribution+': exit '+$result.ExitCode+': '+$result.Error)}
}

function Read-QuietWslWindowsFile {
    <#
    .SYNOPSIS
    Returns the text of a Windows file, or $null when it does not exist.
    .PARAMETER Path
    File to read.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if([IO.File]::Exists($Path)){[IO.File]::ReadAllText($Path)}
}

function Write-QuietWslWindowsFile {
    <#
    .SYNOPSIS
    Replaces a Windows file with UTF-8 text after copying an existing one to a backup path.
    .DESCRIPTION
    The text goes to a sibling file, then is renamed over the target, so a failed write leaves the previous file. An
    existing backup is never replaced: the write then fails.
    .PARAMETER Path
    Target file.
    .PARAMETER Text
    New content.
    .PARAMETER Backup
    File that receives a copy of the existing target.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][string]$Backup)
    if([IO.File]::Exists($Path)){[IO.File]::Copy($Path,$Backup)}
    $next=$Path+'.quiet-new'
    [IO.File]::WriteAllText($next,$Text,[Text.UTF8Encoding]::new($false))
    [IO.File]::Move($next,$Path,$true)
}

function Invoke-QuietScriptSetWslConfiguration {
    <#
    .SYNOPSIS
    Copies the WSL templates of a checkout to the Windows .wslconfig and to /etc/wsl.conf of each distribution.
    .DESCRIPTION
    .wsl/wsl.conf.tpl replaces <UserProfile>/.wslconfig; .wsl/<distribution>.wsl.conf replaces /etc/wsl.conf of that
    distribution, written as root through wsl.exe. Each template is validated, then copied whole by
    Get-QuietWslTemplateText, comments included and with LF line endings; nothing is merged, since WSL applies its own
    default to every key a template does not set. A file that would not change is not written. A file that changes is
    first copied to <file>.<UTC stamp>.bak. A distribution that has a template but is not registered is reported
    Missing, unless it was named, which fails. Reading a distribution starts it. Returns one {Kind, Name, Target, Outcome, Restart} per
    template applied or found missing; a change declined by -WhatIf or -Confirm returns nothing. Target is the
    .wslconfig path or <distribution>:/etc/wsl.conf, Outcome is Created, Updated, Unchanged or Missing, and Restart the
    command that applies a change.
    .PARAMETER WorkspaceRoot
    Checkout holding the .wsl directory; defaults to this checkout.
    .PARAMETER Scope
    All (default), Windows or Distributions.
    .PARAMETER Distribution
    Only these distributions; each needs its template and must be registered.
    .PARAMETER UserProfile
    Folder holding .wslconfig; defaults to the user profile.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$WorkspaceRoot=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($PSScriptRoot)),
        [ValidateSet('All','Windows','Distributions',IgnoreCase=$false)][string]$Scope='All',
        [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string[]]$Distribution=@(),
        [string]$UserProfile=[Environment]::GetFolderPath('UserProfile')
    )
    $templates=@(Get-QuietWslTemplate -WorkspaceRoot $WorkspaceRoot)
    $work=[Collections.Generic.List[object]]::new()
    # PSMutant-Equivalent: -cin -> -in: ValidateSet refuses a scope written in another case, so the scope is one of the exact literals All, Windows and Distributions.
    if($Scope -cin @('All','Windows')){
        # PSMutant-Equivalent: -ceq -> -eq: a template kind is one of the literals Windows and Distribution, which do not differ by case only.
        $windows=@($templates | Where-Object {$_.Kind -ceq 'Windows'})
        # PSMutant-Equivalent: -ceq -> -eq: ValidateSet refuses a scope written in another case, so the scope is one of the exact literals All, Windows and Distributions.
        if(!$windows.Count -and $Scope -ceq 'Windows'){throw 'WslTemplateMissing: wsl.conf.tpl'}
        foreach($template in $windows){
            $path=[IO.Path]::Combine($UserProfile,'.wslconfig')
            $work.Add([pscustomobject]@{Template=$template;Windows=$true;Path=$path;Target=$path;Restart='wsl.exe --shutdown';Missing=$false})
        }
    }
    # PSMutant-Equivalent: -cin -> -in: ValidateSet refuses a scope written in another case, so the scope is one of the exact literals All, Windows and Distributions.
    if($Scope -cin @('All','Distributions')){
        # PSMutant-Equivalent: -ceq -> -eq: a template kind is one of the literals Windows and Distribution, which do not differ by case only.
        $chosen=@($templates | Where-Object {$_.Kind -ceq 'Distribution'})
        foreach($name in $Distribution){if(@($chosen | Where-Object {$_.Name -ceq $name}).Count -eq 0){throw ('WslTemplateMissing: '+$name+'.wsl.conf')}}
        if($Distribution.Count){$chosen=@($chosen | Where-Object {$Distribution -ccontains $_.Name})}
        $registered=@(if($chosen.Count){Get-QuietWslDistribution})
        foreach($template in $chosen){
            $missing=$registered -cnotcontains $template.Name
            if($missing -and $Distribution.Count){throw ('WslDistributionMissing: '+$template.Name)}
            $path='/etc/wsl.conf'
            $work.Add([pscustomobject]@{Template=$template;Windows=$false;Path=$path;Target=$template.Name+':'+$path;Restart='wsl.exe --terminate '+$template.Name;Missing=$missing})
        }
    }
    $stamp=[DateTime]::UtcNow.ToString('yyyyMMdd\THHmmss\Z',[Globalization.CultureInfo]::InvariantCulture)
    foreach($item in $work){
        $template=$item.Template
        $windowsTarget=$item.Windows
        $report=[pscustomobject]@{Kind=$template.Kind;Name=$template.Name;Target=$item.Target;Outcome='Missing';Restart=$null}
        if($item.Missing){$report;continue}
        $text=Get-QuietWslTemplateText -Path $template.Path
        $current=if($windowsTarget){Read-QuietWslWindowsFile -Path $item.Path}else{Read-QuietWslDistributionFile -Distribution $template.Name -Path $item.Path}
        if($null -ne $current -and $text -ceq $current){$report.Outcome='Unchanged';$report;continue}
        $backup=$item.Path+'.'+$stamp+'.bak'
        $action=if($null -eq $current){'Create from '+$template.Path}else{'Replace with '+$template.Path+' after a backup to '+$backup}
        if(!$PSCmdlet.ShouldProcess($item.Target,$action)){continue}
        if($windowsTarget){Write-QuietWslWindowsFile -Path $item.Path -Text $text -Backup $backup}
        else{Write-QuietWslDistributionFile -Distribution $template.Name -Path $item.Path -Text $text -Backup $backup}
        $report.Outcome=if($null -eq $current){'Created'}else{'Updated'}
        $report.Restart=$item.Restart
        $report
    }
}

Export-ModuleMember -Function ConvertFrom-QuietWslIni,ConvertTo-QuietWslLocalTemplateText,Invoke-QuietScriptNewWslTemplate,Get-QuietWslRegisteredCompletion,Get-QuietWslDistributionCompletion,Get-QuietWslTemplateText,Get-QuietWslTemplate,Get-QuietWslDistribution,Stop-QuietWslDistribution,Read-QuietWslDistributionFile,Write-QuietWslDistributionFile,Invoke-QuietScriptSetWslConfiguration
