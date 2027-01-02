# Project Poki Windows build script.
# Status: IMPLEMENTED_UNVERIFIED. Never run on Windows yet. Produces dist/windows/Poki.exe only when
# the Tauri shell compiles on a real Windows machine. Do not claim Poki.exe exists before that.
param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Release"
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

Write-Host "Building poki-core and poki-inference ($Configuration)"
$flag = if ($Configuration -eq "Release") { "--release" } else { "" }
foreach ($manifest in @("windows/poki-core/Cargo.toml", "windows/poki-inference/Cargo.toml")) {
    $path = Join-Path $root $manifest
    if ($flag) { cargo build $flag --manifest-path $path } else { cargo build --manifest-path $path }
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

Write-Host "Building Poki Tauri shell ($Configuration)"
$app = Join-Path $root "windows/poki-app/src-tauri/Cargo.toml"
if ($flag) { cargo build $flag --manifest-path $app } else { cargo build --manifest-path $app }
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$binDir = Split-Path -Parent $app
$exe = Join-Path $binDir "target/$($Configuration.ToLower())/poki.exe"
if (-not (Test-Path $exe)) {
    Write-Error "Poki.exe was not produced. Do not report the build as successful."
    exit 1
}
$dist = Join-Path $root "dist/windows"
New-Item -ItemType Directory -Force -Path $dist | Out-Null
Copy-Item -Force $exe (Join-Path $dist "Poki.exe")
Write-Host "Built $(Join-Path $dist 'Poki.exe')"
