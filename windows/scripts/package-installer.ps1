# Project Poki Windows installer packaging script.
# Status: IMPLEMENTED_UNVERIFIED / EXTERNAL_VALIDATION_PENDING. Never run on Windows yet.
# Output name is fixed: Poki-Setup.exe. Fails loudly when a required tool is missing.
# The installer must bundle or bootstrap: WebView2 runtime, MSVC 2015-2022 x64 runtime, local OCR
# data files and SQLite. The user never installs Python, Node, Rust, servers, Docker, Ollama or
# llama.cpp by hand; Poki.exe starts everything after a double-click.
param(
    [string]$Version = "0.1.0-dev",
    [string]$Commit = ""
)
$ErrorActionPreference = "Stop"

$iscc = Get-Command ISCC -ErrorAction SilentlyContinue
if (-not $iscc) {
    $candidates = @(
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
    ) | Where-Object { $_ -and (Test-Path $_) }
    if ($candidates.Count -gt 0) {
        $iscc = [pscustomobject]@{ Source = $candidates[0] }
    }
}
if (-not $iscc) {
    Write-Error "EXTERNAL_VALIDATION_PENDING: Inno Setup 6 (ISCC.exe) is missing. It is required to build Poki-Setup.exe. Install Inno Setup 6 on Windows, then run again. Poki-Setup.exe installs two prerequisites: WebView2 runtime and the Microsoft Visual C++ 2015-2022 x64 runtime."
    exit 1
}

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$portable = Join-Path $root "dist/windows/Poki-Portable.zip"
if (-not (Test-Path $portable)) {
    Write-Error "Poki-Portable.zip is missing at $portable. Run package-portable.ps1 first."
    exit 1
}
if ([string]::IsNullOrWhiteSpace($Commit)) {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Error "Missing git and no -Commit given; cannot stamp the installer."
        exit 1
    }
    $resolved = & git -C $root rev-parse --short=9 HEAD 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($resolved)) {
        Write-Error "Cannot read the source commit from git at $root. Pass -Commit explicitly."
        exit 1
    }
    $Commit = $resolved.Trim()
}

# Prerequisites the installer must install. Each must exist as a real file next to this script's
# prerequisites folder; a missing file fails loudly instead of silently shipping an incomplete installer.
$prereqDir = Join-Path $root "windows/prerequisites"
$webView2 = Join-Path $prereqDir "MicrosoftEdgeWebView2Setup.exe"
$vcRuntime = Join-Path $prereqDir "vc_redist.x64.exe"
$missing = @()
if (-not (Test-Path $webView2)) { $missing += "WebView2 runtime bootstrapper (MicrosoftEdgeWebView2Setup.exe) at $webView2" }
if (-not (Test-Path $vcRuntime)) { $missing += "MSVC 2015-2022 x64 runtime (vc_redist.x64.exe) at $vcRuntime" }
if ($missing.Count -gt 0) {
    Write-Error ("EXTERNAL_VALIDATION_PENDING: missing installer prerequisites: " + ($missing -join "; ") + ". Poki-Setup.exe must install WebView2 runtime and the MSVC 2015-2022 x64 runtime; no installer was created.")
    exit 1
}

$setupDir = Join-Path $root "dist/windows/setup"
New-Item -ItemType Directory -Force -Path $setupDir | Out-Null
$iss = @"
[Setup]
AppName=Poki
AppVersion=$Version
AppPublisher=Poki
DefaultDirName={autopf}\Poki
DefaultGroupName=Poki
OutputDir=$setupDir
OutputBaseFilename=Poki-Setup
Compression=lzma2
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64compatible
; Prerequisites installed by this installer: WebView2 runtime (Windows 11 includes it; Windows 10
; gets the Evergreen bootstrapper below) and the Microsoft Visual C++ 2015-2022 x64 runtime.
; Local OCR data files and SQLite travel with the payload. Missing prerequisite files fail the
; packaging script before this file is written.
[Files]
Source: "$root\dist\windows\portable\Poki-$Version-$Commit\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion
Source: "$webView2"; DestDir: "{tmp}"; Flags: deleteafterinstall
Source: "$vcRuntime"; DestDir: "{tmp}"; Flags: deleteafterinstall
[Run]
Filename: "{app}\Poki.exe"; Description: "Start Poki"; Flags: nowait postinstall skipifsilent
Filename: "{tmp}\MicrosoftEdgeWebView2Setup.exe"; Parameters: "/silent /install"; StatusMsg: "Installing WebView2 runtime"; Flags: waituntilterminated runhidden
Filename: "{tmp}\vc_redist.x64.exe"; Parameters: "/install /quiet /norestart"; StatusMsg: "Installing Microsoft Visual C++ 2015-2022 x64 runtime"; Flags: waituntilterminated runhidden
"@
$issPath = Join-Path $setupDir "Poki.iss"
Set-Content -Path $issPath -Value $iss -Encoding UTF8
& $iscc.Source $issPath
if ($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $setupDir "Poki-Setup.exe"))) {
    Write-Error "Installer build failed; Poki-Setup.exe was not created."
    exit 1
}
$out = Join-Path $root "dist/windows/Poki-Setup.exe"
Copy-Item (Join-Path $setupDir "Poki-Setup.exe") $out -Force
$hash = (Get-FileHash -Algorithm SHA256 -Path $out -ErrorAction Stop).Hash.ToLower()
Set-Content -Path "$out.sha256" -Value "$hash  Poki-Setup.exe" -Encoding ASCII
Write-Host "Installer: $out"
Write-Host "Version: $Version Commit: $Commit"
Write-Host "SHA256: $hash"
