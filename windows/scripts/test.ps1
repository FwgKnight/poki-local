# Project Poki Windows test script.
# Status: IMPLEMENTED_UNVERIFIED. Never run on Windows yet. Do not report a Linux run as a Windows test.
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

Write-Host "Poki core tests"
cargo test --manifest-path (Join-Path $root "windows/poki-core/Cargo.toml")
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "Poki inference contract tests"
cargo test --manifest-path (Join-Path $root "windows/poki-inference/Cargo.toml")
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "Poki core and inference tests passed. The Tauri UI shell build is separate: run build.ps1."
