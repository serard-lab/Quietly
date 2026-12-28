#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'AstSearch.psm1')) -DisableNameChecking -ErrorAction Stop
function Get-QuietScriptShouldProcess {
    <#
    .SYNOPSIS
    Classifies a PowerShell file without executing it; mutation previews require the standard API and a guard.
    .PARAMETER Path
    Script or module file to parse.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile($Path,[ref]$tokens,[ref]$errors)
    if($errors.Count){$details=@($errors|ForEach-Object { '{0}:{1}: {2}' -f $_.Extent.StartLineNumber,$_.Extent.StartColumnNumber,$_.Message });throw ('ScriptSafetyParseFailed: '+$Path+'; '+($details -join ' | '))}
    $statements=@(foreach($block in @($ast.BeginBlock,$ast.ProcessBlock,$ast.EndBlock)){if($block){$block.Statements}})
    # Strict mode has no effect to preview: its canonical declaration, which every source starts with, never changes a class.
    $statements=@($statements|Where-Object {$_.Extent.Text -cne 'Set-StrictMode -Version Latest'})
    if(!$ast.ParamBlock -and @($statements|Where-Object {$_ -isnot [Management.Automation.Language.FunctionDefinitionAst]}).Count -eq 0){return 'Library'}
    # A Pester container whose top level only declares Pester blocks has no load-time effect; its
    # effects run inside the ShouldProcess-guarded scripts test runner (Invoke-ScriptsTests.ps1).
    if(!$ast.ParamBlock -and $Path.EndsWith('.Tests.ps1',[StringComparison]::OrdinalIgnoreCase)){
        $container=$true
        foreach($statement in $statements){
            $command=Get-QuietScriptPipelineElements -Statement $statement
            if($command -isnot [Management.Automation.Language.CommandAst] -or $command.GetCommandName() -cnotin @('BeforeAll','AfterAll','BeforeDiscovery','Describe')){$container=$false}
        }
        if($container){return 'TestContainer'}
    }
    # A script library may declare strict mode, exports and a sibling library import.
    # Arbitrary initializer code is executable and still requires its own effect boundary.
    if([IO.Path]::GetExtension($Path) -eq '.psm1' -and !$ast.ParamBlock){
        $declarative=$true
        foreach($statement in $statements){
            if($statement -is [Management.Automation.Language.FunctionDefinitionAst]){continue}
            $command=Get-QuietScriptPipelineElements -Statement $statement
            if($command -isnot [Management.Automation.Language.CommandAst]){$declarative=$false;break}
            $name=$command.GetCommandName()
            $nested=@(Find-QuietAst -Ast $statement -Type ([Management.Automation.Language.CommandAst]))
            if($name -in @('Set-StrictMode','Export-ModuleMember') -and $nested.Count -eq 1){continue}
            # The anchored alias/import patterns already require the named command as the statement's only command.
            if($statement.Extent.Text -cmatch '^Set-Alias -Name [A-Za-z][A-Za-z0-9-]* -Value [A-Za-z][A-Za-z0-9-]*( -WhatIf:\$false)?$'){continue}
            if($statement.Extent.Text -match '^Import-Module \(\[IO\.Path\]::Combine\(\$PSScriptRoot,''[A-Za-z0-9_.-]+\.psm1''\)\) -(?:DisableNameChecking -ErrorAction Stop|ErrorAction Stop -DisableNameChecking)$'){continue}
            $declarative=$false
        }
        if($declarative){return 'Library'}
    }
    $supported=$false
    foreach($attribute in $ast.ParamBlock?.Attributes){
        if($attribute.TypeName.Name -ine 'CmdletBinding'){continue}
        foreach($argument in $attribute.NamedArguments){
            if($argument.ArgumentName -ieq 'SupportsShouldProcess' -and ($argument.ExpressionOmitted -or $argument.Argument.SafeGetValue() -eq $true)){$supported=$true}
        }
    }
    $guard=@(Find-QuietShouldProcessCall -Ast $ast).Count -gt 0
    if($supported -and $guard){return 'ShouldProcess'}
    # A thin entry point forwards its standard parameters to one statically selected local command,
    # optionally after making every error terminating.
    if($statements.Count -eq 3 -and $statements[0] -is [Management.Automation.Language.AssignmentStatementAst] -and $statements[0].Extent.Text -cmatch '\A\$ErrorActionPreference\s*=\s*''Stop''\z'){$statements=@($statements[1],$statements[2])}
    if($supported -and $statements.Count -eq 2 -and [IO.Path]::GetExtension($Path) -eq '.ps1'){
        # Like the call, the import is the only command of its statement: a pipeline yields several and is refused.
        $import=$(Find-QuietAst -Ast $statements[0] -Type ([Management.Automation.Language.CommandAst]) -TopLevel)
        $call=$(Find-QuietAst -Ast $statements[1] -Type ([Management.Automation.Language.CommandAst]) -TopLevel)
        if($import -is [Management.Automation.Language.CommandAst] -and $call -is [Management.Automation.Language.CommandAst] -and $import.Extent.Text -match '^Import-Module \(\[IO\.Path\]::Combine\(\$PSScriptRoot,''lib/([A-Za-z0-9-]+\.psm1)''\)\) -DisableNameChecking -ErrorAction Stop$' -and $call.Extent.Text -cmatch '^Invoke-QuietScript[A-Za-z]+ @PSBoundParameters$'){
            # Resolve only the literal local dependency, without importing the inspected code.
            $literal=[regex]::Match($import.Extent.Text,"'lib/([A-Za-z0-9-]+\.psm1)'")
            $library=[IO.Path]::Combine([IO.Path]::GetDirectoryName($Path),'lib',$literal.Groups[1].Value)
            $libTokens=$null;$libErrors=$null
            $libAst=[Management.Automation.Language.Parser]::ParseFile($library,[ref]$libTokens,[ref]$libErrors)
            $target=$libAst.EndBlock.Statements | Where-Object {$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $call.GetCommandName()}
            if(!$libErrors.Count -and $target -is [Management.Automation.Language.FunctionDefinitionAst]){
                $declared=@($target.Body.ParamBlock.Attributes | Where-Object {$_.TypeName.Name -ieq 'CmdletBinding'} | ForEach-Object {$_.NamedArguments} | Where-Object {$_.ArgumentName -ieq 'SupportsShouldProcess' -and ($_.ExpressionOmitted -or $_.Argument.SafeGetValue() -eq $true)})
                $targetGuard=@(Find-QuietShouldProcessCall -Ast $target.Body)
                if($declared.Count -eq 1 -and $targetGuard.Count){return 'ShouldProcess'}
            }
        }
    }
    return 'Unclassified'
}
function Find-QuietShouldProcessCall {
    <#
    .SYNOPSIS
    Returns the $PSCmdlet.ShouldProcess calls of a parsed source or function body, outside nested script blocks and functions.
    .PARAMETER Ast
    Parsed source or function body.
    #>
    param([Parameter(Mandatory)][Management.Automation.Language.Ast]$Ast)
    foreach($node in Find-QuietAst -Ast $Ast -Type ([Management.Automation.Language.InvokeMemberExpressionAst]) -TopLevel){
        if($node.Member -is [Management.Automation.Language.StringConstantExpressionAst] -and
            $node.Member.Value -ieq 'ShouldProcess' -and
            $node.Expression -is [Management.Automation.Language.VariableExpressionAst] -and
            $node.Expression.VariablePath.UserPath -ieq 'PSCmdlet'){$node}
    }
}
function Get-QuietScriptPipelineElements {
    <#
    .SYNOPSIS
    Emits pipeline elements so only a single command yields a scalar CommandAst.
    .PARAMETER Statement
    Top-level statement in a test container or module.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][Management.Automation.Language.StatementAst]$Statement)
    ($Statement -as [Management.Automation.Language.PipelineAst])?.PipelineElements
}

function Test-QuietScriptShouldProcessPolicy {
    <#
    .SYNOPSIS
    Applies the frozen legacy inventory and hash-bound reviewed read-only exceptions to new scripts.
    .PARAMETER WorkspaceRoot
    Repository to inspect, including its checked-in safety policy.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $policyPath=[IO.Path]::Combine($WorkspaceRoot,'build/script-shouldprocess.json')
    if(!(Test-Path -LiteralPath $policyPath)){throw 'ScriptShouldProcessPolicyMissing'}
    $policy=Get-Content -LiteralPath $policyPath -Raw -Encoding utf8|ConvertFrom-Json
    if($policy.SchemaVersion -ne 1){throw 'ScriptShouldProcessPolicyInvalid'}
    $legacy=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach($path in $policy.LegacyPaths){
        if($path -match '(^/|\\|(^|/)\.\.(/|$))' -or $path -notmatch '\.ps(1|m1)$' -or !$legacy.Add($path)){throw 'ScriptShouldProcessLegacyPathInvalid'}
    }
    $exceptions=@{}
    foreach($exception in $policy.ReadOnlyExceptions){
        if($exception.Path -match '(^/|\\|(^|/)\.\.(/|$))' -or $exception.SHA256 -cnotmatch '^[A-F0-9]{64}$' -or $exception.Reason.Length -lt 30 -or $exceptions.ContainsKey($exception.Path)){throw 'ScriptShouldProcessExceptionInvalid'}
        $exceptions[$exception.Path]=$exception
    }
    $directory=[IO.Path]::GetFullPath($WorkspaceRoot)
    # Git never commits an ignored path, so a checkout leaves ignored scratch scripts and directories out of the walk.
    # The repository is named explicitly, so a .git that is not one is never resolved to an enclosing repository. Every
    # listed line is an ignored path: a failed or partial listing only checks more, so its outcome needs no test.
    $ignored=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $gitDirectory=[IO.Path]::Combine($directory,'.git')
    if(Test-Path -LiteralPath $gitDirectory){
        $null=Invoke-CiProcess -FilePath git -ArgumentList @('-c',('safe.directory='+$directory),'-c','core.quotepath=false',('--git-dir='+$gitDirectory),('--work-tree='+$directory),'ls-files','--others','--ignored','--exclude-standard','--directory') -WorkingDirectory $directory -State $ignored -OnOutput {param($e,$s)if($e.Stream -eq 'stdout'){[void]$s.Add($e.Text.TrimEnd('/'))}}
    }
    $pending=[Collections.Generic.Stack[string]]::new();$pending.Push($directory)
    $checked=0;$grandfathered=0;$readOnly=0;$libraries=0;$testContainers=0
    while($pending.TryPop([ref]$directory)){
        foreach($item in [IO.DirectoryInfo]::new($directory).EnumerateFileSystemInfos()){
            if($item.Name -in @('.git','bin','obj','artifacts','.profilers','.cache','.vs')){continue}
            if($item -is [IO.DirectoryInfo] -and $item.Name -eq 'lib' -and $item.FullName -ne [IO.Path]::GetFullPath([IO.Path]::Combine($WorkspaceRoot,'scripts/lib'))){continue}
            $relative=[IO.Path]::GetRelativePath($WorkspaceRoot,$item.FullName).Split([IO.Path]::DirectorySeparatorChar) -join '/'
            if($ignored.Contains($relative)){continue}
            if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'ScriptSafetyLinkRejected'}
            if($item -is [IO.DirectoryInfo]){$pending.Push($item.FullName);continue}
            if($item.Extension -notin @('.ps1','.psm1')){continue}
            if($item.Extension -eq '.psm1' -and $relative -like 'scripts/*' -and $relative -notlike 'scripts/lib/*'){
                throw ('ScriptLibraryLocationRequired: '+$relative+'; place dependent script modules under scripts/lib/.')
            }
            if($legacy.Contains($relative)){$grandfathered++;continue}
            $kind=Get-QuietScriptShouldProcess $item.FullName
            if($kind -eq 'ShouldProcess'){$checked++;continue}
            if($kind -eq 'Library'){$libraries++;continue}
            if($kind -eq 'TestContainer' -and $relative -like 'test/scripts/*'){$testContainers++;continue}
            if($exceptions.ContainsKey($relative)){
                if((Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash -cne $exceptions[$relative].SHA256){throw ('ScriptShouldProcessExceptionStale: '+$relative)}
                $readOnly++;continue
            }
            throw ('ScriptShouldProcessRequired: '+$relative+'; implement SupportsShouldProcess and a real $PSCmdlet.ShouldProcess guard, or document a reviewed read-only exception.')
        }
    }
    [pscustomobject]@{Check='ScriptShouldProcess';Guarded=$checked;Libraries=$libraries;TestContainers=$testContainers;ReviewedReadOnly=$readOnly;LegacyUnqualified=$grandfathered}
}

Export-ModuleMember -Function 'Get-QuietScriptShouldProcess','Test-QuietScriptShouldProcessPolicy'
