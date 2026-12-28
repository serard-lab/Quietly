#requires -Version 7.7
Set-StrictMode -Version Latest

Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
function Test-QuietPowerShellSources {
    <#
    .SYNOPSIS
    Parses project and entry-point sources and requires readable function help without executing inspected code.
    .PARAMETER WorkspaceRoot
    Checkout or exported index snapshot containing inert project declarations and scripts.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $root=[IO.Path]::GetFullPath($WorkspaceRoot)
    $directories=@((Get-QuietWorkspaceProjects $root).Path)+@('scripts')
    $files=0;$functions=0
    # GetEncoding, unlike UTF8Encoding, still refuses invalid bytes after a byte order mark.
    $strictUtf8=[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback)
    $accumulatedErrors = @()
    foreach($directory in $directories){
        $pending=[Collections.Generic.Stack[string]]::new()
        $pending.Push((Resolve-QuietWorkspacePath -WorkspaceRoot $root -RelativePath $directory))
        while($pending.Count){
            foreach($file in Get-ChildItem -LiteralPath $pending.Pop() -Force -ErrorAction SilentlyContinue){
                # Preserve the owning Tooling case's generated/library exclusion boundary.
                if($file.PSIsContainer -and $file.Name -in @('bin','obj','lib','artifacts','.git','.cache','.dotnet')){continue}
                if($file.Attributes -band [IO.FileAttributes]::ReparsePoint){$accumulatedErrors += 'PowerShellSourceLinkRejected: ' + $file.FullName}
                if($file.PSIsContainer){$pending.Push($file.FullName);continue}
                if($file.Extension -notin @('.ps1','.psm1')){continue}
                $files++
                $tokens=$null;$errors=$null
                $text=[IO.File]::ReadAllTextAsync($file.FullName,$strictUtf8).GetAwaiter().GetResult()
                $ast=[Management.Automation.Language.Parser]::ParseInput($text,$file.FullName,[ref]$tokens,[ref]$errors)
                if($errors.Count){$accumulatedErrors += 'PowerShell syntax: ' + $file.Name + ': ' + $errors[0].Message}
                foreach($function in $ast.FindAll({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)){
                    $help=$function.GetHelpContent()
                    if(!$help -or [string]::IsNullOrWhiteSpace($help.Synopsis)){$accumulatedErrors += 'Unreadable function help: ' + $file.Name + ' / ' + $function.Name}
                    $functions++
                }
            }
        }
    }
    # Callers such as the shared check registry discard the result: a defect must stop them, not be returned.
    # Every defect is listed, the first one giving the diagnostic category.
    if($accumulatedErrors.Count){throw ($accumulatedErrors -join "`n")}
    [pscustomobject]@{Check='PowerShellSources';Files=$files;Functions=$functions;State='Success'}
}
Export-ModuleMember -Function Test-QuietPowerShellSources
