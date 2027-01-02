# Project Poki Windows toolchain check.
# Status: IMPLEMENTED_UNVERIFIED. Never run on Windows yet.
# Verifies the toolchain before any build or test. Fails loudly (exit 1) when a required
# tool is missing. It never installs anything and never reports a missing tool as OK.
$ErrorActionPreference = "Stop"

function Assert-Tool([string]$Name, [string]$Hint) {
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        Write-Error "Missing required tool '$Name'. $Hint"
        exit 1
    }
    $resolved = (Get-Command $Name).Source
    Write-Host "OK tool ${Name}: $resolved"
}

Write-Host "Project Poki Windows toolchain check"

# Rust stable (MSVC) is required for poki-core, poki-inference and the Tauri shell.
Assert-Tool "cargo" "Install the Rust stable toolchain (MSVC) and reopen PowerShell."
Assert-Tool "rustc" "Install the Rust stable toolchain (MSVC) and reopen PowerShell."

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
foreach ($manifest in @(
    "windows/poki-core/Cargo.toml",
    "windows/poki-inference/Cargo.toml",
    "windows/poki-cli/Cargo.toml",
    "windows/poki-app/src-tauri/Cargo.toml"
)) {
    $path = Join-Path $root $manifest
    if (-not (Test-Path $path)) {
        Write-Error "Missing manifest: $path"
        exit 1
    }
    Write-Host "OK manifest: $manifest"
}

# The Tauri shell needs the WebView2 runtime and/or a .NET SDK on the machine.
# Accept either an installed WebView2 runtime or dotnet on PATH; fail loudly if neither exists.
$webView2Guids = @(
    "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}",
    "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}",
    "HKCU:\SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}"
)
$webView2 = $false
foreach ($key in $webView2Guids) {
    if (Test-Path $key) {
        $version = (Get-ItemProperty -Path $key -ErrorAction SilentlyContinue).pv
        if ($version) {
            Write-Host "OK WebView2 runtime: $version"
            $webView2 = $true
            break
        }
    }
}

$dotnet = Get-Command "dotnet" -ErrorAction SilentlyContinue
if ($dotnet) {
    Write-Host "OK dotnet: $($dotnet.Source)"
}

if (-not $webView2 -and -not $dotnet) {
    Write-Error "Missing WebView2 runtime and dotnet. Install the Microsoft Edge WebView2 Evergreen Runtime or the .NET SDK, then rerun check.ps1."
    exit 1
}

Write-Host "Windows toolchain check passed. This is not a build or a test run."
exit 0
