#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Resources.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietAgentTokenCounts {
    <#
    .SYNOPSIS
    Counts the tokens of every Markdown file under .agents with the pinned o200k_base tokenizer.
    .DESCRIPTION
    Returns one record per file, {Path; Tokens}, in ordinal order of the paths. Throws AgentFilesMissing when there is
    no file to count. The tokenizer libraries are those Core pins; a missing one is restored from its pinned package.
    .PARAMETER WorkspaceRoot
    Checkout that holds .agents and the pinned resources of Core.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    $directory=[IO.Path]::Combine($root,'.agents')
    $paths=[string[]]@(if([IO.Directory]::Exists($directory)){[IO.Directory]::EnumerateFiles($directory,'*.md',[IO.SearchOption]::AllDirectories)})
    if(!$paths.Count){throw ('AgentFilesMissing: '+$directory)}
    [Array]::Sort($paths,[StringComparer]::Ordinal)
    # .NET loads these two from the directory of the tokenizer library when it needs them, so they are verified first.
    foreach($name in 'Microsoft.Bcl.Memory','Microsoft.ML.Tokenizers.Data.O200kBase'){
        $null=Ensure-QuietResource -WorkspaceRoot $root -RelativePath ('resources/tokenizers/'+$name+'.dll')
    }
    $type='Microsoft.ML.Tokenizers.TiktokenTokenizer'
    $null=Ensure-QuietResource -WorkspaceRoot $root -RelativePath 'resources/tokenizers/Microsoft.ML.Tokenizers.dll' -AssemblyType $type
    $tokenizer=($type -as [type])::CreateForEncoding('o200k_base')
    foreach($path in $paths){
        [pscustomobject][ordered]@{
            Path=[IO.Path]::GetRelativePath($root,$path).Split([IO.Path]::DirectorySeparatorChar) -join '/'
            Tokens=[int]$tokenizer.CountTokens([IO.File]::ReadAllText($path))
        }
    }
}

function Format-QuietAgentTokenTable {
    <#
    .SYNOPSIS
    Formats token counts as an aligned Markdown table that ends with their total.
    .PARAMETER File
    Records returned by Get-QuietAgentTokenCounts.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$File)
    $total=0
    foreach($item in $File){$total+=$item.Tokens}
    $rows=@($File)+[pscustomobject]@{Path='Total';Tokens=$total}
    $width=[int]($rows|ForEach-Object {$_.Path.Length}|Measure-Object -Maximum).Maximum
    $title='Tokens (o200k_base)'
    '| '+'File'.PadRight($width)+' | '+$title+' |'
    '| '+'-'*$width+' | '+'-'*($title.Length-1)+': |'
    foreach($row in $rows){'| '+$row.Path.PadRight($width)+' | '+([string]$row.Tokens).PadLeft($title.Length)+' |'}
}

Export-ModuleMember -Function Get-QuietAgentTokenCounts,Format-QuietAgentTokenTable
