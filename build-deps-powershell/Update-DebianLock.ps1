#requires -Version 7.7
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
  # Use the same image (ideally the same digest) as the Dockerfile build stage.
  [string]$BaseImage = "docker.io/library/debian:bookworm-slim",

  # Direct packages to resolve. Newly installed/upgraded dependencies from
  # the same APT transaction are also included in the generated lock.
  [string[]]$Packages = @(
    "curl",
    "build-essential",
    "libssl-dev",
    "zlib1g-dev",
    "libcurl4-openssl-dev",
    "libexpat1-dev",
    "linux-libc-dev"
  ),

  [string]$OutputPath = (
    [IO.Path]::Combine((Get-Location).Path,"tools-versions.debian.lock")
  ),

  [string]$PodmanCommand = "podman"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Step {
  param([string]$Message)
  Write-Host "==> $Message" -ForegroundColor Cyan
}

# Quote an argument safely for the POSIX shell inside the container.
function ConvertTo-ShellArgument {
  param([Parameter(Mandatory)][string]$Value)
  return "'" + $Value.Replace("'", "'\''") + "'"
}

# Parse dpkg-query records. The package field may contain an architecture
# suffix (for example libc6:amd64); keep it exactly as dpkg reports it.
function Get-InstalledPackageMap {
  param(
    [string[]]$Lines,
    [string]$Section
  )

  $result = @{}
  foreach ($line in $Lines) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }

    $parts = $line -split "`t", 2
    if ($parts.Count -ne 2 -or
      [string]::IsNullOrWhiteSpace($parts[0]) -or
      [string]::IsNullOrWhiteSpace($parts[1])) {
      throw "Invalid dpkg database record in '$Section': $line"
    }

    $name = $parts[0].Trim()
    $version = $parts[1].Trim()
    if ($result.ContainsKey($name)) {
      throw "Duplicate dpkg package in '$Section' snapshot: $name"
    }
    $result[$name] = $version
  }
  return $result
}

function Get-MarkerSection {
  param(
    [string[]]$Lines,
    [string]$StartMarker,
    [string]$EndMarker
  )

  $start = [Array]::IndexOf($Lines, $StartMarker)
  $end = [Array]::IndexOf($Lines, $EndMarker)
  if ($start -lt 0 -or $end -le $start) {
    throw "Missing or invalid container markers: '$StartMarker' / '$EndMarker'."
  }
  if ($end -eq ($start + 1)) { return @() }
  return @($Lines[($start + 1)..($end - 1)])
}

if (-not $Packages -or $Packages.Count -eq 0) {
  throw "At least one Debian package is required."
}
$Packages = @(
  $Packages |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ } |
    Sort-Object -Unique
)
if ($Packages.Count -eq 0) { throw "No valid package names were provided." }

foreach ($package in $Packages) {
  if ($package -notmatch '^[A-Za-z0-9+_.:-]+$') {
    throw "Invalid Debian package name: $package"
  }
}
if (-not (Get-Command $PodmanCommand -ErrorAction SilentlyContinue)) {
  throw "Podman executable not found: $PodmanCommand"
}

if (-not $PSCmdlet.ShouldProcess(
    $OutputPath,
    'Resolve Debian dependencies and generate package lock'
)) {
  return
}

Write-Step "Base image: $BaseImage"
Write-Step "Requested packages: $($Packages -join ', ')"

$packageArguments = (
  $Packages | ForEach-Object { ConvertTo-ShellArgument $_ }
) -join " "

# dpkg-query is the authoritative source for installed package versions.
# APT's progress and diagnostics are sent to stderr; stdout contains only
# markers and tab-separated package snapshots.
$containerScript = @"
set -eu

snapshot() {
    dpkg-query -W \
        -f='`${db:Status-Abbrev}`t`${binary:Package}`t`${Version}\n' |
    awk -F '\t' '
        `$1 ~ /^ii/ {
            print `$2 "\t" `$3
        }
    ' |
    sort
}

echo __DEBIAN_LOCK_BEFORE__
snapshot

apt-get update >&2

DEBIAN_FRONTEND=noninteractive apt-get install \
    -y \
    --no-install-recommends \
    $packageArguments >&2

echo __DEBIAN_LOCK_AFTER__
snapshot
"@

Write-Step "Pulling base image if necessary"
& $PodmanCommand pull $BaseImage
if ($LASTEXITCODE -ne 0) {
  throw "Unable to pull base image: $BaseImage"
}

Write-Step "Resolving Debian dependencies"
$stderrPath = [System.IO.Path]::GetTempFileName()
try {
  # Capture stderr separately. Do not merge it into stdout: that stream
  # contains the structured dpkg snapshots consumed below.
  $rawOutput = @(
    & $PodmanCommand run `
      --rm `
      --pull=never `
      --entrypoint sh `
      $BaseImage `
      -c $containerScript 2> $stderrPath
  )
  $containerExitCode = $LASTEXITCODE
  $stderrOutput = @(Get-Content -LiteralPath $stderrPath -ErrorAction SilentlyContinue)
}
finally {
  Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue
}

if ($containerExitCode -ne 0) {
  $diagnostic = @($rawOutput) + @($stderrOutput)
  throw @"
Debian dependency resolution failed.
Base image: $BaseImage
Packages:   $($Packages -join ', ')
Exit code:  $containerExitCode

Container output:
$($diagnostic -join [Environment]::NewLine)
"@
}

$lines = @($rawOutput | ForEach-Object { "$_".TrimEnd() })

Write-Step "Parsing dpkg package snapshots"
$beforeLines = Get-MarkerSection -Lines $lines `
  -StartMarker "__DEBIAN_LOCK_BEFORE__" `
  -EndMarker "__DEBIAN_LOCK_AFTER__"

$afterMarker = [Array]::IndexOf($lines, "__DEBIAN_LOCK_AFTER__")
if ($afterMarker -lt 0) { throw "Missing final dpkg snapshot marker." }

$afterLines = @()
if ($afterMarker -lt ($lines.Count - 1)) {
  $afterLines = @($lines[($afterMarker + 1)..($lines.Count - 1)])
}

$before = Get-InstalledPackageMap -Lines $beforeLines -Section "before"
$after = Get-InstalledPackageMap -Lines $afterLines -Section "after"
if ($after.Count -eq 0) {
  throw "The dpkg installed-package snapshot is empty."
}

Write-Step "Building lock entries"
$lockPackages = [System.Collections.Generic.HashSet[string]]::new(
  [System.StringComparer]::Ordinal
)

# Resolve each requested package to its installed dpkg package name.
# This accepts a multiarch result such as package:amd64 when the input was
# simply package, while retaining the exact dpkg name in the lockfile.
foreach ($requested in $Packages) {
  $matches = @(
    $after.Keys | Where-Object {
      $_ -eq $requested -or $_ -like "$requested`:*"
    }
  )
  if ($matches.Count -eq 0) {
    throw "Requested Debian package was not installed: $requested"
  }
  foreach ($match in $matches) { [void]$lockPackages.Add($match) }
}

# Include packages that were newly installed or upgraded by this APT run.
foreach ($package in $after.Keys) {
  $changed = (
    -not $before.ContainsKey($package) -or
    $before[$package] -ne $after[$package]
  )
  if ($changed) { [void]$lockPackages.Add($package) }
}

$lockEntries = @(
  foreach ($package in $lockPackages) {
    [PSCustomObject]@{
      Distribution = "debian"
      Package = $package
      Version = $after[$package]
    }
  }
) | Sort-Object Package

if ($lockEntries.Count -lt $Packages.Count) {
  throw "Incomplete Debian lock output."
}

# Write atomically as UTF-8 without BOM.
$outputDirectory = Split-Path -Parent $OutputPath
if ($outputDirectory -and -not (Test-Path -LiteralPath $outputDirectory)) {
  New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
}
$tempPath = "$OutputPath.tmp"
$lockLines = @(
  "# Generated by Update-DebianLock.ps1."
  "# Requested packages and newly installed/upgraded dependencies."
  "# All versions were observed after one APT transaction."
  "# Format: distribution<TAB>package<TAB>version"
)
foreach ($entry in $lockEntries) {
  $lockLines += "$($entry.Distribution)`t$($entry.Package)`t$($entry.Version)"
}
try {
  # LF on every host: the repository stores text with LF only.
  [System.IO.File]::WriteAllText(
    $tempPath,
    ((@($lockLines) -join "`n") + "`n"),
    [System.Text.UTF8Encoding]::new($false)
  )
  Move-Item -LiteralPath $tempPath -Destination $OutputPath -Force
}
finally {
  if (Test-Path -LiteralPath $tempPath) {
    Remove-Item -LiteralPath $tempPath -Force
  }
}

Write-Host ""
Write-Host "Debian lock successfully generated." -ForegroundColor Green
$lockEntries | Format-Table Package, Version -AutoSize
Write-Host "Packages locked: $($lockEntries.Count)"
Write-Host "Output: $OutputPath"
