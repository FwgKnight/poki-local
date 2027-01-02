# Project Poki portable ZIP packaging script.
# Status: IMPLEMENTED_UNVERIFIED. Never run on Windows yet.
# Fails loudly when a required tool is missing. Never skips a step.
param(
    [string]$Version = "0.1.0-dev"
)
$ErrorActionPreference = "Stop"

if (-not (Get-Command Compress-Archive -ErrorAction SilentlyContinue)) {
    Write-Error "Missing PowerShell cmdlet Compress-Archive. Use PowerShell 5.1 or newer."
    exit 1
}
if (-not (Test-Path (Join-Path $PSScriptRoot "build.ps1"))) {
    Write-Error "build.ps1 is missing next to package-portable.ps1."
    exit 1
}

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

& (Join-Path $PSScriptRoot "build.ps1") -Configuration Release
if ($LASTEXITCODE -ne 0) { Write-Error "Build step failed; no package created."; exit 1 }

$exe = Join-Path $root "dist/windows/Poki.exe"
if (-not (Test-Path $exe)) {
    Write-Error "Poki.exe is missing at $exe. Build it on Windows first."
    exit 1
}

$staging = Join-Path $root "dist/windows/portable/Poki-$Version"
if (Test-Path $staging) { Remove-Item -Recurse -Force $staging }
New-Item -ItemType Directory -Force -Path $staging | Out-Null
Copy-Item $exe (Join-Path $staging "Poki.exe")
$readme = @(
    "Poki for Windows portable build $Version",
    "No model weights are included. Import or download a compatible model inside Poki.",
    "No cloud inference is used unless the user selects it.",
    "Known limits: Poki.exe is built from source skeleton; check test results before use."
) -join "`r`n"
Set-Content -Path (Join-Path $staging "README.txt") -Value $readme -Encoding UTF8

$zip = Join-Path $root "dist/windows/Poki-portable-$Version-win-x64.zip"
if (Test-Path $zip) { Remove-Item -Force $zip }
Compress-Archive -Path (Join-Path $staging "*") -DestinationPath $zip -ErrorAction Stop
$hash = (Get-FileHash -Algorithm SHA256 -Path $zip -ErrorAction Stop).Hash.ToLower()
Set-Content -Path "$zip.sha256" -Value "$hash  $(Split-Path -Leaf $zip)" -Encoding ASCII
Write-Host "Portable ZIP: $zip"
Write-Host "SHA256: $hash"
