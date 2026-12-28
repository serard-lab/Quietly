#requires -Version 7.7
Set-StrictMode -Version Latest
function Initialize-QuietTestConfiguration {
    <#
    .SYNOPSIS
    Creates an owned YAML configuration for a test worker, independent of product imports.
    .PARAMETER DatabasePath
    Private database belonging to the worker.
    .PARAMETER Hosting
    Explicit test hosting mode; defaults to Auto.
    .PARAMETER Enabled
    Whether the worker persists telemetry.
    .PARAMETER SupportPath
    Script that defines the companion snapshot accessor; defaults to the one of this checkout.
    #>
    param([Parameter(Mandatory)][string]$DatabasePath,[string]$Hosting='Auto',[bool]$Enabled=$true,[string]$SupportPath=[IO.Path]::Combine($PSScriptRoot,'../../src/Core/test/Quietly.Tests/Configuration.TestSupport.ps1'))
    . $SupportPath
    $directory=[IO.Path]::Combine(([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($DatabasePath))),('config-'+[IO.Path]::GetFileNameWithoutExtension($DatabasePath)))
    [void][IO.Directory]::CreateDirectory($directory)
    $databaseLiteral=ConvertTo-Json -InputObject ([IO.Path]::GetFullPath($DatabasePath)) -Compress
    $boolean=if($Enabled){'true'}else{'false'}
    $text="schemaVersion: 1`ntelemetry:`n  database: $databaseLiteral`n  enabled: $boolean`nengine:`n  hosting: $Hosting`n"
    [void][IO.File]::WriteAllTextAsync(([IO.Path]::Combine($directory,'config.yaml')),$text,[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
    $env:QUIETLY_CONFIG_DIRECTORY=$directory
}

Export-ModuleMember -Function 'Initialize-QuietTestConfiguration'
