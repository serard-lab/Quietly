#requires -Version 7.7
<#
.SYNOPSIS
Resolves the Git module's CI image build arguments and Containerfile fragment.

.DESCRIPTION
Resolves the Git module's CI image configuration using its own dependency and
upstream source locks.

The script:
- Reads the Debian or Alpine dependency lock from build-deps-powershell.
- Pins every required package to its locked version.
- Resolves runtime package versions through explicit development-package aliases.
- Reads the Git source URL and SHA-256 from the module's upstream source lock.
- Produces the build arguments and Containerfile stages required by the CI image.
- Tracks all configuration and lock files used to produce the result.

The script operates exclusively on the Git module's configuration.
It never reads or modifies Core.

The script fails if a required dependency, source definition, or lock entry
cannot be resolved or validated.

.PARAMETER WorkspaceRoot
Root directory of the monorepo.

Must contain the repository workspace layout and build-deps-powershell directory.

.PARAMETER Platform
Target Linux distribution.

Accepted values:
- debian
- alpine

Determines which dependency lock and package names are used.

.OUTPUTS
System.Management.Automation.PSCustomObject

Returns an object containing:
- Arguments: Git source URL and SHA-256 build arguments.
- InputPaths: Repository-relative paths used to resolve the configuration.
- Containerfile: Platform-specific build stages and package definitions.

.EXAMPLE
$result = .\Get-CiImageArguments.ps1 `
    -WorkspaceRoot 'C:\code\Quietly' `
    -Platform debian

Resolves the Git CI image configuration for Debian.

.EXAMPLE
$result = .\Get-CiImageArguments.ps1 `
    -WorkspaceRoot 'C:\code\Quietly' `
    -Platform alpine

Resolves the Git CI image configuration for Alpine.

.EXAMPLE
$result.Containerfile.Stages

Displays the resolved Containerfile stages.

.NOTES
The dependency lock files are maintained by build-deps-powershell.

The Git source version and checksum are maintained by the Git module's own
metadata/locks files.

Runtime package aliases reuse the version of their corresponding development
package to avoid duplicate version entries in the dependency lock.

The returned InputPaths must be included in the caller's build dependency
tracking to ensure that changes to any lock or source definition invalidate
the relevant build cache.

The script requires:
- PowerShell 7 or later.
- A valid monorepo workspace layout.
- Existing Debian or Alpine dependency lock files.
- Valid Git module source lock metadata.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$WorkspaceRoot,

    [Parameter(Mandatory)]
    [ValidateSet('debian', 'alpine')]
    [string]$Platform
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Workspace
# ---------------------------------------------------------------------------

Import-Module (
    [IO.Path]::Combine(
        $PSScriptRoot,
        '../../../../../scripts/lib/WorkspaceLayout.psm1'
    )
) -DisableNameChecking -ErrorAction Stop

$moduleRoot = [IO.Path]::GetRelativePath(
    $WorkspaceRoot,
    (Resolve-QuietWorkspacePath $WorkspaceRoot 'Quietly.Git')
).Replace('\', '/')

# ---------------------------------------------------------------------------
# Dependency lock
# ---------------------------------------------------------------------------

$dependencyLockRelative = "build-deps-powershell/tools-versions.$Platform.lock"
$dependencyLockPath = [IO.Path]::Combine($WorkspaceRoot,$dependencyLockRelative)

if (-not (Test-Path -LiteralPath $dependencyLockPath -PathType Leaf)) {
    throw "CiModuleGitDependencyLockMissing: $dependencyLockPath"
}

# Format:
# distribution<TAB>package<TAB>version

$lockedVersions = @{}

$lines = Get-Content -LiteralPath $dependencyLockPath -Encoding utf8

foreach ($line in $lines) {

    if ([string]::IsNullOrWhiteSpace($line)) {
        continue
    }

    if ($line.StartsWith('#')) {
        continue
    }

    $fields = $line -split "`t", 3

    if ($fields.Count -ne 3) {
        throw "CiModuleGitDependencyLockInvalidLine: $line"
    }

    $distribution = $fields[0]
    $package = $fields[1]
    $version = $fields[2]

    if ($distribution -cne $Platform) {
        throw "CiModuleGitDependencyLockDistributionMismatch: $line"
    }

    if ($package -notmatch '^[a-zA-Z0-9][a-zA-Z0-9+.-]*$') {
        throw "CiModuleGitDependencyLockInvalidPackage: $package"
    }

    if ($version -notmatch '^[a-zA-Z0-9][a-zA-Z0-9.+:~_-]*$') {
        throw "CiModuleGitDependencyLockInvalidVersion: $package=$version"
    }

    if ($lockedVersions.ContainsKey($package)) {
        throw "CiModuleGitDependencyLockDuplicate: $package"
    }

    $lockedVersions[$package] = $version
}

if ($lockedVersions.Count -eq 0) {
    throw 'CiModuleGitDependencyLockEmpty'
}

# ---------------------------------------------------------------------------
# Runtime package aliases
#
# The runtime package version follows its corresponding development package.
# This avoids maintaining duplicate version entries in the lock.
# ---------------------------------------------------------------------------

$runtimeAliases = if ($Platform -ceq 'debian') {
    @{
        'libcurl4'  = 'libcurl4-openssl-dev'
        'libexpat1' = 'libexpat1-dev'
    }
}
else {
    @{
        'libcurl' = 'curl-dev'
        'expat'   = 'expat-dev'
    }
}

# ---------------------------------------------------------------------------
# Package resolution
# ---------------------------------------------------------------------------

function Resolve-LockedPackageSpec {
    <#
    .SYNOPSIS
    Resolves a package name to its locked installation specification.

    .DESCRIPTION
    Retrieves the exact package version from the dependency lock.

    If the requested package is a runtime package with a configured alias,
    its version is inherited from the corresponding development package.

    Returns a package specification in the format:
    package=version

    Fails if neither the requested package nor its alias source is present
    in the dependency lock.

    .PARAMETER Package
    Name of the Debian or Alpine package to resolve.

    .OUTPUTS
    System.String

    Returns the package name and its locked version, separated by '='.

    .EXAMPLE
    Resolve-LockedPackageSpec -Package 'curl'

    Returns the locked curl package specification.

    .EXAMPLE
    Resolve-LockedPackageSpec -Package 'libcurl4'

    Resolves libcurl4 using its configured development-package alias
    when a direct lock entry is unavailable.

    .NOTES
    Uses the script-scoped dependency lock and runtime alias definitions.
    Does not query package repositories or resolve versions dynamically.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$Package
    )

    $version = $lockedVersions[$Package]

    if (-not $version -and $runtimeAliases.ContainsKey($Package)) {
        $sourcePackage = $runtimeAliases[$Package]
        $version = $lockedVersions[$sourcePackage]
    }

    if (-not $version) {
        throw "CiModuleGitDependencyNotLocked: $Package ($Platform)"
    }

    return "$Package=$version"
}

<#
.SYNOPSIS
Resolves multiple package names into locked installation specifications.

.DESCRIPTION
Resolves each requested package through Resolve-LockedPackageSpec.

Preserves the input package order and combines the resulting specifications
into a space-separated string suitable for the Containerfile package
installation arguments.

Fails if any requested package cannot be resolved.

.PARAMETER Packages
Array of Debian or Alpine package names to resolve.

.OUTPUTS
System.String

Returns a space-separated list of package=version specifications.

.EXAMPLE
Resolve-LockedPackages -Packages @('curl', 'build-essential')

Returns the locked specifications for both packages.

.EXAMPLE
$toolsPackages = Resolve-LockedPackages -Packages $toolsPackageNames

Resolves all build-tool dependencies for the selected platform.

.NOTES
Delegates individual package resolution to Resolve-LockedPackageSpec.
No package version is selected dynamically.
#>
function Resolve-LockedPackages {
    param(
        [Parameter(Mandatory)]
        [string[]]$Packages
    )

    $resolved = foreach ($package in $Packages) {
        Resolve-LockedPackageSpec -Package $package
    }

    return ($resolved -join ' ')
}

# ---------------------------------------------------------------------------
# Upstream Git source lock
# ---------------------------------------------------------------------------

$lock = Get-Content (
    [IO.Path]::Combine($WorkspaceRoot,"$moduleRoot/metadata/locks/ci-image.lock.json")
) -Encoding utf8 -Raw | ConvertFrom-Json

if ($lock.SchemaVersion -ne 1) {
    throw 'CiModuleGitLockSchemaMismatch'
}

$upstream = Get-Content (
    [IO.Path]::Combine($WorkspaceRoot,"$moduleRoot/metadata/locks/UpstreamSources.json")
) -Encoding utf8 -Raw | ConvertFrom-Json

$source = @(
    $upstream.Sources |
        Where-Object Version -CEQ $lock.GitVersion
)

if (
    $source.Count -ne 1 -or
    $source[0].SHA256 -notmatch '^[a-fA-F0-9]{64}$' -or
    $source[0].URL -cne (
        'https://codeload.github.com/git/git/tar.gz/refs/tags/v' +
        $lock.GitVersion
    )
) {
    throw 'CiModuleGitSourceInvalid'
}

$arguments = [ordered]@{
    GIT_URL    = $source[0].URL
    GIT_SHA256 = $source[0].SHA256
}

# ---------------------------------------------------------------------------
# Build dependencies
# ---------------------------------------------------------------------------

$toolsPackageNames = if ($Platform -ceq 'debian') {
    @(
        'curl'
        'build-essential'
        'libssl-dev'
        'zlib1g-dev'
        'libcurl4-openssl-dev'
        'libexpat1-dev'
    )
}
else {
    @(
        'curl'
        'build-base'
        'openssl-dev'
        'zlib-dev'
        'curl-dev'
        'expat-dev'
        'linux-headers'
    )
}

$ciPackageNames = if ($Platform -ceq 'debian') {
    @(
        'libcurl4'
        'libexpat1'
    )
}
else {
    @(
        'libcurl'
        'expat'
    )
}

$toolsPackages = Resolve-LockedPackages -Packages $toolsPackageNames
$ciPackages = Resolve-LockedPackages -Packages $ciPackageNames

# ---------------------------------------------------------------------------
# Containerfile fragment
# ---------------------------------------------------------------------------

$containerfile = [pscustomobject]@{
    Platform = $Platform

    Objective = "Add Git, compiled from source pinned by SHA-256, on top of the verified Core image."

    Stages = @(
        [pscustomobject]@{
            Name        = 'tools'
            Packages    = $toolsPackages
            Args        = @('GIT_URL', 'GIT_SHA256')
            FetchScript = 'fetch-git-tools.sh'
        }

        [pscustomobject]@{
            Name = 'ci'

            Packages = $ciPackages

            Copy = @(
                [pscustomobject]@{
                    Stage = 'tools'
                    Spec  = '/opt/git /opt/git'
                }
            )

            PathPrefix = '/opt/git/bin'
        }
    )
}

# ---------------------------------------------------------------------------
# Input tracking
# ---------------------------------------------------------------------------

$paths = @(
    "$moduleRoot/metadata/locks/ci-image.lock.json"
    "$moduleRoot/metadata/locks/UpstreamSources.json"
    "$moduleRoot/.github/containers/fetch-git-tools.sh"
    $dependencyLockRelative
)

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

[pscustomobject]@{
    Arguments     = $arguments
    InputPaths    = $paths
    Containerfile = $containerfile
}