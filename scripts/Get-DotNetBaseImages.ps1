#requires -Version 7.7
<#
.SYNOPSIS
Lists bounded official Debian/Alpine tag metadata without downloading image layers.
.PARAMETER Image
Official repository, debian or alpine.
.PARAMETER Name
Optional Docker Hub tag-name filter, such as bookworm or 3.24.
.PARAMETER Limit
Maximum entries from the first page, default 20; not an exhaustive registry inventory.
#>
[CmdletBinding(SupportsShouldProcess)]
param([ValidateSet('debian','alpine')][string]$Image='debian',[string]$Name,
    [ValidateRange(1,100)][int]$Limit=20)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(!$PSCmdlet.ShouldProcess("docker.io/library/$Image",'List official registry tags and reported platforms')){return}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/DotNetLocks.psm1')) -ErrorAction Stop -DisableNameChecking
$options=@{}+$PSBoundParameters;$options.Confirm=$false
Get-DotNetBaseImageTags @options
