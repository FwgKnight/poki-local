# Project Poki Windows build script.
# Status: IMPLEMENTED_UNVERIFIED. Never run on Windows yet. Produces dist/windows/Poki.exe only when
# the Tauri shell compiles on a real Windows machine. Do not claim Poki.exe exists before that.
# Fails loudly when a required tool is missing. Never skips a step.
param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Release"
)
$ErrorActionPreference = "Stop"

function Assert-Tool([string]$Name, [string]$Hint) {
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        Write-Error "Missing required tool '$Name'. $Hint"
        exit 1
    }
}

Assert-Tool "cargo" "Install the Rust stable toolchain (MSVC) and reopen PowerShell."
Assert-Tool "rustc" "Install the Rust stable toolchain (MSVC) and reopen PowerShell."

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$flag = if ($Configuration -eq "Release") { "--release" } else { "" }

Write-Host "Building poki-core and poki-inference ($Configuration)"
foreach ($manifest in @("windows/poki-core/Cargo.toml", "windows/poki-inference/Cargo.toml", "windows/poki-cli/Cargo.toml")) {
    $path = Join-Path $root $manifest
    if ($flag) { cargo build $flag --manifest-path $path } else { cargo build --manifest-path $path }
    if ($LASTEXITCODE -ne 0) { Write-Error "Build failed for $manifest"; exit 1 }
}

$app = Join-Path $root "windows/poki-app/src-tauri/Cargo.toml"
$distDir = Join-Path $root "windows/poki-app/src"
if (-not (Test-Path $distDir)) {
    Write-Error "Frontend folder missing: $distDir. The Tauri build needs it."
    exit 1
}

Write-Host "Building Poki Tauri shell ($Configuration)"
if ($flag) { cargo build $flag --manifest-path $app } else { cargo build --manifest-path $app }
if ($LASTEXITCODE -ne 0) { Write-Error "Tauri shell build failed"; exit 1 }

$binDir = Split-Path -Parent $app
$exe = Join-Path $binDir "target/$($Configuration.ToLower())/poki.exe"
if (-not (Test-Path $exe)) {
    Write-Error "Poki.exe was not produced at $exe. Do not report the build as successful."
    exit 1
}
$dist = Join-Path $root "dist/windows"
New-Item -ItemType Directory -Force -Path $dist | Out-Null
Copy-Item -Force $exe (Join-Path $dist "Poki.exe")
Write-Host "Built $(Join-Path $dist 'Poki.exe')"
