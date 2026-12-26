<#
.SYNOPSIS
  Prepares this repository to analyse Windows programs with Ghidra.
.DESCRIPTION
  Downloads Ghidra and, if needed, a Java 21 development kit into one folder, checks both downloads
  against their published SHA-256 checksums, builds REA and writes rea.cmd to the repository folder.
  It needs no administrator rights and changes no system settings. To undo it, delete the tools
  folder and rea.cmd.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\setup-ghidra-windows.ps1
#>
param([string]$Tools = (Join-Path $env:LOCALAPPDATA "rea-tools"))

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue" # the progress bar makes downloads many times slower
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$repository = Split-Path $PSScriptRoot -Parent
$tar = Join-Path $env:SystemRoot "System32\tar.exe"

$ghidraName = "ghidra_12.1.4_PUBLIC"
$ghidraUrl = "https://github.com/NationalSecurityAgency/ghidra/releases/download/Ghidra_12.1.4_build/ghidra_12.1.4_PUBLIC_20260921.zip"
$ghidraSha256 = "ddac49f903da9d5bac833e5cc79395098b9c33cfd3279be5f31bd00387d2d4db"

function Invoke-Step([string]$Program, [string[]]$Arguments) {
  & $Program @Arguments
  if ($LASTEXITCODE -ne 0) { throw "$Program $($Arguments -join ' ') failed with code $LASTEXITCODE." }
}

# Unpacks into a temporary folder first, so an interrupted run never leaves half a tool behind
function Install-Zip([string]$Url, [string]$Sha256, [string]$Destination) {
  $zip = Join-Path $Tools "download.zip"
  $partial = Join-Path $Tools "unpacking"
  if (Test-Path $partial) { Remove-Item $partial -Recurse -Force }
  Write-Host "Downloading $Url"
  Invoke-WebRequest -Uri $Url -OutFile $zip -UseBasicParsing
  $actual = (Get-FileHash $zip -Algorithm SHA256).Hash
  if ($actual -ne $Sha256) {
    Remove-Item $zip
    throw "The download from $Url does not match its checksum, so it was deleted."
  }
  New-Item -ItemType Directory $partial | Out-Null
  Invoke-Step $tar @("-xf", $zip, "-C", $partial)
  $root = @(Get-ChildItem $partial -Directory)
  if ($root.Count -ne 1) { throw "The download from $Url does not have the expected layout." }
  Move-Item $root[0].FullName $Destination
  Remove-Item $partial, $zip -Recurse -Force
}

function Test-Jdk([string]$Folder) {
  if (-not $Folder) { return $false }
  $release = Join-Path $Folder "release"
  if (-not (Test-Path (Join-Path $Folder "bin\javac.exe")) -or -not (Test-Path $release)) { return $false }
  $text = Get-Content $release -Raw
  return $text -match 'JAVA_VERSION="(\d+)' -and [int]$Matches[1] -ge 21 -and $text -match 'OS_ARCH="(x86_64|amd64)"'
}

if (-not [Environment]::Is64BitOperatingSystem) { throw "This needs 64-bit Windows." }
if (-not (Get-Command node -ErrorAction SilentlyContinue)) { throw "Install Node.js 24 from https://nodejs.org, then run this again." }
New-Item -ItemType Directory -Force $Tools | Out-Null

$ghidra = Join-Path $Tools $ghidraName
if (-not (Test-Path $ghidra)) { Install-Zip $ghidraUrl $ghidraSha256 $ghidra }
Write-Host "Ghidra: $ghidra"

$java = $env:JAVA_HOME
if (-not (Test-Jdk $java)) {
  $java = Join-Path $Tools "jdk-21"
  if (-not (Test-Jdk $java)) {
    $api = "https://api.adoptium.net/v3/assets/latest/21/hotspot?architecture=x64&image_type=jdk&os=windows&vendor=eclipse"
    $package = @(Invoke-RestMethod $api)[0].binary.package
    if (Test-Path $java) { Remove-Item $java -Recurse -Force }
    Install-Zip $package.link $package.checksum $java
  }
}
Write-Host "Java: $java"

Push-Location $repository
try {
  Invoke-Step "npm.cmd" @("ci", "--no-audit", "--no-fund")
  # The Windows part is C++. The published package of the same version has it ready, so no compiler is needed.
  $native = Join-Path $repository "native\windows\build"
  if (-not (Test-Path (Join-Path $native "rea-windows-x64.node"))) {
    $version = (Get-Content package.json -Raw | ConvertFrom-Json).version
    $unpacked = Join-Path $Tools "rea-package"
    if (Test-Path $unpacked) { Remove-Item $unpacked -Recurse -Force }
    New-Item -ItemType Directory $unpacked | Out-Null
    Invoke-Step "npm.cmd" @("pack", "rea-agents@$version", "--pack-destination", $unpacked)
    Invoke-Step $tar @("-xzf", (Get-ChildItem $unpacked -Filter *.tgz)[0].FullName, "-C", $unpacked)
    New-Item -ItemType Directory -Force $native | Out-Null
    Copy-Item (Join-Path $unpacked "package\native\windows\build\*") $native
    Remove-Item $unpacked -Recurse -Force
  }
  Invoke-Step "npm.cmd" @("run", "build")
} finally {
  Pop-Location
}

@"
@echo off
rem Written by scripts\setup-ghidra-windows.ps1. The settings apply only to this command.
setlocal
set "GHIDRA_INSTALL_DIR=$ghidra"
set "JAVA_HOME=$java"
set "REA_ANALYSIS_PROVIDER=ghidra"
node "%~dp0scripts\rea.mjs" %*
"@ | Set-Content (Join-Path $repository "rea.cmd") -Encoding Default

Write-Host ""
Write-Host "Ready. Try it on a program that every Windows PC has:"
Write-Host "  .\rea.cmd analyze C:\Windows\System32\where.exe"
