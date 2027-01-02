# Project Poki Windows test script.
# Status: IMPLEMENTED_UNVERIFIED. Never run on Windows yet. Do not report a Linux run as a Windows test.
# Fails loudly when a required tool is missing. Never skips a suite.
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

Write-Host "Poki core tests"
cargo test --manifest-path (Join-Path $root "windows/poki-core/Cargo.toml")
if ($LASTEXITCODE -ne 0) { Write-Error "poki-core tests failed"; exit 1 }

Write-Host "Poki inference contract tests"
cargo test --manifest-path (Join-Path $root "windows/poki-inference/Cargo.toml")
if ($LASTEXITCODE -ne 0) { Write-Error "poki-inference tests failed"; exit 1 }

Write-Host "Poki headless CLI tests"
cargo test --manifest-path (Join-Path $root "windows/poki-cli/Cargo.toml")
if ($LASTEXITCODE -ne 0) { Write-Error "poki-cli tests failed"; exit 1 }

Write-Host "Poki core, inference and CLI tests passed. The Tauri UI shell build is separate: run build.ps1."
