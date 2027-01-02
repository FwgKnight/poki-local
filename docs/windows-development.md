# Windows development

Status: evaluation done, source foundation started (`windows/`), application `NOT_BUILT`. `Poki.exe` does not exist yet.
Target deliverable: `Poki.exe` (native Windows 10/11 x64), plus portable ZIP and optional
installer. One repository only: `FwgKnight/poki-local`. The name is Poki everywhere.

## What exists today in the repository

- `desktop/`: Rust workspace (`core`, `cli`, `bridge`, `app/src-tauri`, `mac/`). The Tauri 2 +
  React app is **Poki Setup**, an iPhone signing and pairing companion. It is not the Windows
  Poki chat edition and has no local inference.
- `desktop/app/src-tauri/tauri.windows.conf.json` shows the Windows packaging pattern already in
  use (NSIS/MSI via Tauri, resources beside the app, build number from `git rev-list --count`).
- `.github/workflows/desktop.yml` builds Poki Setup on `windows-2022` with Rust, Node 22 and Tauri.
- No Windows local inference, no Windows tool registry, no Windows automation, no Poki chat UI.

## Framework evaluation (charter item 60)

| Candidate | Reuse of existing repo | Local inference fit | Verdict |
| --- | --- | --- | --- |
| Rust + Tauri 2 + React | High: same stack as `desktop/app`; existing Windows packaging and CI pattern | Rust process can link llama.cpp directly, no server required | **Chosen** for the first Poki.exe |
| Rust + native desktop UI (egui / iced) | Medium: new UI code; Rust core reusable | Good | Fallback if WebView2 is a problem on a target machine |
| Qt | Low: no Qt in repo; new toolchain | Good | Rejected for now (extra dependency) |
| Electron / web-only | Low | Needs a sidecar process | Rejected (heavier, not native Rust core) |

Reasons for Tauri 2: it is already built and tested on Windows in this repo, it produces a
native `Poki.exe` with a WebView2 window, it supports a Rust core with direct llama.cpp FFI, and
it keeps Poki Setup and Poki as separate applications that share patterns, not a repository.

## Dependency isolation plan

- `desktop/poki-core` (new crate, `PLANNED`): platform-independent request routing, context
  budgeting, model metadata, tool schemas, diagnostic records, settings. No UI, no network.
- `desktop/poki-inference` (new crate, `PLANNED`): llama.cpp backend (GGUF, CPU first, CUDA/AMD
  when detected, configurable GPU offload, quantized KV cache where supported). Must not start
  an HTTP server. Optional; core app starts without it.
- `desktop/poki-windows` (new crate or Tauri app, `PLANNED`): Windows adapters (UI Automation,
  window enumeration, app launch, screen capture, input, clipboard), resource monitor, and the
  Poki.exe shell.
- Optional modules (OCR, vision, speech, memory, benchmarking) load only when enabled; a missing
  module must not prevent startup. Unsupported capabilities return explicit errors.

## First steps completed in this batch

- Architecture decision recorded above.
- Versioned shared data contracts started in `shared/contracts/` (JSON Schema, draft-free simple
  subset for easy validation in Swift, Rust and JavaScript):
  - `inference-record.schema.json`
  - `diagnostic-export.schema.json`
  - `tool-definition.schema.json`
  - `conversation.schema.json`
  - `model-metadata.schema.json`
- Rationale: iOS diagnostics and the future Windows core must read and write the same records.
  These files are data only. They do not change iOS behavior.

## Turn 2 source foundation (`windows/`)

- `windows/poki-core`: Rust library with context profiles, recommended profile, `PressureGuard`,
  and plain-request routing. 4 unit tests pass on Linux; not a Windows test.
- `windows/poki-inference`: `InferenceProvider` trait, capabilities, memory report,
  `UnavailableProvider` (explicit errors, never fake success), `MockProvider` for contract tests.
  3 unit tests pass on Linux.
- `windows/poki-app`: Tauri 2 skeleton (`productName` Poki, binary `poki.exe`), static status
  page, status command. NOT_BUILT; tauri crates not fetched here.
- `windows/scripts`: `build.ps1`, `test.ps1`, `package-portable.ps1` (portable ZIP + SHA256).
  Never run on Windows yet.
- Outside the `desktop/` workspace so `Cargo.lock` for upstream Poki Setup is not touched.

## Turn 3 trait layer

- `poki-core::inference`: `InferenceProvider`, capability and memory types, `InferenceError`
  with stable diagnostic `code()` and taxonomy `error_class()` (`ErrorClass`).
- `poki-core::traits`: `Platform` with `PlatformKind` (iOS / Windows) and `Capability`,
  `ModelStore` with path-traversal validation, `DiagnosticsSink` with `DiagnosticEvent` and
  `redact_diagnostic`, `SettingsStore` with allowed keys and type checks. Unsupported
  capabilities return `PlatformError::Unsupported`; a supported capability without an
  adapter returns an explicit failure, never `Ok(())`.
- `poki-inference`: re-exports the core contract; `LlamaCppCpuProvider` is a CPU-only
  llama.cpp stub whose load, tokenize and generate calls all return
  `InferenceError::NotAvailable` until the library is linked; capabilities are all false.
- PowerShell scripts now fail loudly when `cargo`, `rustc`, `Compress-Archive` or a required
  path is missing (`exit 1`), and never skip a step.
- Rust tests: `poki-core` 10 passed, `poki-inference` 4 passed on Linux (not Windows tests).

## Turn 4 second slice

- `poki-core::store`: pure-Rust SHA-256 and `FileModelStore` with install (write files +
  `manifest.txt`), list, verify by size and SHA-256, file hash lookup and remove. Rejects path
  traversal, duplicate names and empty installs; removes a partial install when verification
  fails.
- `poki-core::settings`: `FileSettingsStore` (`key=value` with `b:`/`i:`/`t:` prefixes), atomic
  temp-file replace, validated against `DEFAULT_SETTING_KEYS`; unknown keys and bad types are
  rejected without writing.
- `poki-core::diagnostics`: `FileDiagnosticsSink`, bounded to 100 events, atomic replace,
  escapes separators, re-redacts details defensively on record.
- `poki-inference`: `llama-cpp` feature flag added. `LlamaCppCpuProvider` reports
  `llama.cpp-cpu-unlinked` by default and `llama.cpp-cpu` with the feature, but still returns
  `InferenceError::NotAvailable` with a "not linked" message and all-false capabilities until
  a real library is linked. Feature flag never fakes inference.
- `windows/scripts/check.ps1`: verifies `cargo`, `rustc`, the three Cargo manifests, and fails
  loudly (`exit 1`) when both WebView2 runtime and `dotnet` are missing. Not run on Windows yet.
- Rust tests on Linux: `poki-core` 18 passed (3 store, 3 settings, 2 diagnostics added),
  `poki-inference` 4 passed with default features and 4 with `--features llama-cpp`.
- No Windows build or test was run; Windows CI was not started.

## Next implementation steps (in order)

1. Build `windows/poki-app` on a real Windows PC and fix compile/launch issues.
2. Add llama.cpp GGUF CPU inference in `windows/poki-inference` behind `InferenceProvider`;
   no Ollama and no external server. Verify with a small Qwen GGUF on real Windows hardware.
3. Add local chat, model import, streaming, cancellation, unload and diagnostics UI.
4. Add Windows resource monitoring and memory-aware loading.
5. Add Windows automation adapters (UI Automation first, coordinates only when verified).
6. Test the PowerShell scripts and the portable ZIP on a clean Windows PC.

## Acceptance criteria (not yet met)

Poki.exe launches; interface loads; model import works; a compatible local model answers
correctly; streaming works; diagnostics record inference; unloading works; CPU-only mode works;
accelerated backend verified where hardware exists; offline local chat; a controlled Windows tool
call succeeds; portable package runs on a clean compatible PC.

## What needs a real Windows PC

Everything runtime-related: compilation, WebView2 launch, llama.cpp CPU/GPU inference,
automation, packaging smoke test. Nothing in this Linux environment is a Windows test.
