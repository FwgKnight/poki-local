# Poki for Windows — foundation (status: NOT_BUILT)

Native Windows edition. Target executable: `Poki.exe`. Repository: `FwgKnight/poki-local`.
This is **not** Poki Setup (`desktop/`). Poki Setup is the iPhone signing companion.

Status words: `VERIFIED`, `IMPLEMENTED_UNVERIFIED`, `PARTIAL`, `BROKEN`, `PLANNED`,
`BLOCKED_EXTERNAL`, `EXTERNAL_VALIDATION_PENDING`, `NOT_STARTED`.

| Part | Path | Status |
| --- | --- | --- |
| Core (profiles, pressure guard, request routing) | `windows/poki-core` | IMPLEMENTED_UNVERIFIED (tests run on Linux, not Windows) |
| Inference provider trait and mock provider | `windows/poki-inference` | IMPLEMENTED_UNVERIFIED |
| llama.cpp backend (GGUF, CPU/CUDA/AMD) | `windows/poki-inference` | PLANNED — not linked, not verified |
| Tauri 2 shell skeleton | `windows/poki-app` | IMPLEMENTED_UNVERIFIED — NOT_BUILT, no `Poki.exe` exists |
| Build/test/package scripts | `windows/scripts` | IMPLEMENTED_UNVERIFIED — never run on Windows |
| Windows automation, resource monitor, diagnostics UI | — | PLANNED |

`Poki.exe` does not exist until a real Windows build runs and is checked. Do not claim it.

## Layout

```
windows/
  poki-core/        pure Rust library, no UI and no network
  poki-inference/   InferenceProvider trait, request/response types, unavailable and mock providers
  poki-app/         Tauri 2 skeleton (productName Poki, binary poki.exe)
  scripts/          PowerShell build, test and portable ZIP packaging
```

These crates are outside the `desktop/` Cargo workspace on purpose. Adding them to that
workspace requires a locked `Cargo.lock` update with a real Cargo build, which has not run here.

## Build on a real Windows PC

```powershell
# from the repository root, PowerShell 7+
pwsh windows/scripts/test.ps1
pwsh windows/scripts/build.ps1 -Configuration Release
pwsh windows/scripts/package-portable.ps1 -Version 0.1.0-dev
```

Requirements: Windows 10/11 x64, Rust stable (MSVC toolchain), Node 20+ only if the UI starts
using a bundler, WebView2 runtime (present on Windows 11), and PowerShell 7+. No administrator
rights are required for ordinary use.

## Next steps

1. Build and test `poki-core` and `poki-inference` on Windows.
2. Add the llama.cpp backend behind `InferenceProvider` with CPU first.
3. Build the Tauri shell, verify `Poki.exe` launches and starts without a model or network.
4. Add local chat, model import, streaming, cancellation, unload and diagnostics.
5. Add Windows automation adapters (UI Automation first).
