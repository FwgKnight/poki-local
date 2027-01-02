# Project Poki portable ZIP packaging script.
# Status: IMPLEMENTED_UNVERIFIED. Never run on Windows yet.
# Fails loudly when a required tool is missing. Never skips a step.
# The package is stamped with the version and the source commit (VERSION.txt + BUILD-INFO.txt,
# README.txt and the ZIP file name).
param(
    [string]$Version = "0.1.0-dev",
    [string]$Commit = ""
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

if ([string]::IsNullOrWhiteSpace($Commit)) {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Error "Missing git and no -Commit given; cannot stamp the package with a commit."
        exit 1
    }
    $resolved = & git -C $root rev-parse --short=9 HEAD 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($resolved)) {
        Write-Error "Cannot read the source commit from git at $root. Pass -Commit explicitly."
        exit 1
    }
    $Commit = $resolved.Trim()
}
if ($Commit -notmatch '^[0-9a-fA-F]{7,40}$') {
    Write-Error "Commit '$Commit' is not a git commit id."
    exit 1
}

& (Join-Path $PSScriptRoot "build.ps1") -Configuration Release
if ($LASTEXITCODE -ne 0) { Write-Error "Build step failed; no package created."; exit 1 }

$exe = Join-Path $root "dist/windows/Poki.exe"
if (-not (Test-Path $exe)) {
    Write-Error "Poki.exe is missing at $exe. Build it on Windows first."
    exit 1
}

$builtAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
$staging = Join-Path $root "dist/windows/portable/Poki-$Version-$Commit"
if (Test-Path $staging) { Remove-Item -Recurse -Force $staging }
New-Item -ItemType Directory -Force -Path $staging | Out-Null
Copy-Item $exe (Join-Path $staging "Poki.exe")
# llama.cpp runtime DLLs: when a linked build exists, dist/windows/runtime-dlls holds the DLL set
# produced on Windows. Copy it next to Poki.exe. Without it the package stays explicit that local
# inference is not linked; see docs/windows-llama-cpp-linking-plan.md.
$dllDir = Join-Path $root "dist/windows/runtime-dlls"
if (Test-Path $dllDir) {
    $dlls = Get-ChildItem -Path $dllDir -Filter *.dll -File
    if ($dlls.Count -eq 0) {
        Write-Error "dist/windows/runtime-dlls exists but contains no DLL files; no package created."
        exit 1
    }
    foreach ($dll in $dlls) { Copy-Item $dll.FullName (Join-Path $staging $dll.Name) }
    $backendStatus = "llama.cpp DLLs copied next to Poki.exe: " + (($dlls | ForEach-Object { $_.Name }) -join ", ")
} else {
    $backendStatus = "llama.cpp is NOT linked in this build; local inference is unavailable. See docs/windows-llama-cpp-linking-plan.md."
}
Set-Content -Path (Join-Path $staging "LLAMA-BACKEND.txt") -Value $backendStatus -Encoding ASCII
Set-Content -Path (Join-Path $staging "VERSION.txt") -Value $Version -Encoding ASCII
Set-Content -Path (Join-Path $staging "BUILD-INFO.txt") -Value @(
    "name=Poki for Windows portable",
    "version=$Version",
    "commit=$Commit",
    "built_at_utc=$builtAt",
    "configuration=Release"
) -Encoding ASCII
$readme = @(
    "Poki for Windows portable build $Version (commit $Commit)",
    "Built at $builtAt UTC.",
    "No model weights are included. Import or download a compatible model inside Poki.",
    "Requirements: WebView2 runtime (Windows 11 has it; the installer bootstraps it on Windows 10), MSVC 2015-2022 x64 runtime, local OCR data files, bundled SQLite. No Python, Node, Rust, server, Docker, Ollama or separate llama.cpp is needed.",
    "No cloud inference is used unless the user selects it.",
    "Known limits: Poki.exe is built from source skeleton; check test results before use.",
    "Local inference backend: $backendStatus"
) -join "`r`n"
Set-Content -Path (Join-Path $staging "README.txt") -Value $readme -Encoding UTF8

$zip = Join-Path $root "dist/windows/Poki-Portable.zip"
if (Test-Path $zip) { Remove-Item -Force $zip }
Compress-Archive -Path (Join-Path $staging "*") -DestinationPath $zip -ErrorAction Stop
$hash = (Get-FileHash -Algorithm SHA256 -Path $zip -ErrorAction Stop).Hash.ToLower()
Set-Content -Path "$zip.sha256" -Value "$hash  $(Split-Path -Leaf $zip)" -Encoding ASCII
Write-Host "Portable ZIP: $zip"
Write-Host "Version: $Version"
Write-Host "Commit: $Commit"
Write-Host "SHA256: $hash"
