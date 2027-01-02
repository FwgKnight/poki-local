# Project Poki Windows smoke test.
# Status: IMPLEMENTED_UNVERIFIED. Never run on Windows yet.
# Runs the headless CLI and checks the diagnostics table and the model list against expected keys.
# Fails loudly on any mismatch. Uses a temporary store folder so it never touches real user data.
$ErrorActionPreference = "Stop"

if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
    Write-Error "Missing cargo. Install the Rust toolchain first."
    exit 1
}

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$manifest = Join-Path $root "windows/poki-cli/Cargo.toml"
if (-not (Test-Path $manifest)) {
    Write-Error "poki-cli manifest is missing at $manifest."
    exit 1
}

$tempStore = Join-Path ([System.IO.Path]::GetTempPath()) ("poki-smoke-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $tempStore | Out-Null

function Invoke-PokiCli {
    param([string[]]$CliArgs)
    $output = & cargo run --quiet --manifest-path $manifest -- @CliArgs 2>&1
    $code = $LASTEXITCODE
    $text = ($output | Out-String)
    if ($code -ne 0) {
        Write-Error "poki-cli $($CliArgs -join ' ') exited with code $code. Output: $text"
        exit 1
    }
    return $text
}

try {
    # 1. Diagnostics table: header plus every expected key.
    $diag = Invoke-PokiCli -CliArgs @("diagnostics", "--store", $tempStore)
    $expectedKeys = @(
        "provider", "provider_loaded", "backend", "acceleration", "gpu_offload",
        "catalog_version", "store_dir", "installed_models", "verified_models",
        "installed_bytes", "settings"
    )
    if ($diag -notmatch "(?m)^Field\s*\|\s*Value\s*$") {
        Write-Error "Diagnostics table header 'Field | Value' is missing. Output: $diag"
        exit 1
    }
    foreach ($key in $expectedKeys) {
        if ($diag -notmatch ("(?m)^" + [Regex]::Escape($key) + "\s*\|")) {
            Write-Error "Diagnostics table is missing expected key '$key'. Output: $diag"
            exit 1
        }
    }
    if ($diag -notmatch ("(?m)^store_dir\s*\|\s*" + [Regex]::Escape($tempStore) + "\s*$")) {
        Write-Error "Diagnostics table store_dir row does not show the requested store '$tempStore'. Output: $diag"
        exit 1
    }

    # 2. Model list against a fresh empty store: the empty message must name the same store.
    $models = Invoke-PokiCli -CliArgs @("list-models", "--store", $tempStore)
    if ($models.Trim() -ne "no models installed in $tempStore") {
        Write-Error "Model list did not report 'no models installed in $tempStore'. Output: $models"
        exit 1
    }

    Write-Host "Smoke test passed: diagnostics keys and model list are present."
    Write-Host "Store used: $tempStore"
} finally {
    if (Test-Path $tempStore) { Remove-Item -Recurse -Force $tempStore -ErrorAction SilentlyContinue }
}
