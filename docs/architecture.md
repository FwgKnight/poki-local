# Poki architecture inventory

Baseline audit: 2027-01-02, branch `local-debug`, head `3ef55e75e3a7155e4d795ec7004b0c8763ef78b8`.
Upstream reference (read only): `JosssphZhou/Poki`. Fork: `FwgKnight/poki-local`.
This file is the Phase 0 inventory. It complements, and does not replace,
[docs/poki-local-development.md](poki-local-development.md) and
[docs/poki-local-master-roadmap.md](poki-local-master-roadmap.md).

Status words used in this project:
`VERIFIED`, `IMPLEMENTED_UNVERIFIED`, `PARTIAL`, `BROKEN`, `PLANNED`,
`BLOCKED_EXTERNAL`, `EXTERNAL_VALIDATION_PENDING`, `NOT_STARTED`.

`IMPLEMENTED_UNVERIFIED` means source or a structural check exists, but no runtime
test was run on the target platform. A Linux or structural check is never a
Windows or iPhone test.

## Entry points

| Area | Entry point | Status |
| --- | --- | --- |
| iOS app | `native/ios-app/` (`Poki.xcodeproj` generated from `project.yml` / `project-external.yml` + `project-base.yml`) | IMPLEMENTED_UNVERIFIED on iPhone; the running GitHub run compiles the external edition |
| iOS launcher | `native/launcher/` Rust static library linked into the app | IMPLEMENTED_UNVERIFIED |
| iOS core | `native/ios/PokiCore`, `native/ios/PokiLoopback` Swift packages | IMPLEMENTED_UNVERIFIED (tests exist; not run here) |
| Poki MCP daemon | `src/daemon.mjs`, bridge `src/stdio.mjs`, `bin/install-iphone.mjs` | upstream frozen for features; targeted security maintenance |
| Poki CLI | `poki-cli/` paired Mac service | upstream |
| Poki Setup (desktop companion) | `desktop/` Rust workspace (`core`, `cli`, `bridge`, `app/src-tauri` Tauri 2, `mac/` SwiftUI) | upstream; NOT the Windows Poki chat edition |
| Relay / deploy | `deploy/cf-relay/`, `deploy/proxy-modules/` | upstream |
| Docs and skills | `docs/`, `skills/` | maintained |

## Inventory by concern

| Concern | Where | Classification |
| --- | --- | --- |
| SwiftUI app and settings | `native/ios-app/Poki/` (470 Swift files) | IMPLEMENTED_UNVERIFIED |
| Swift tests | `native/ios-app/PokiTests/` (166 files) | source present; only four suites are gated by the fork workflow |
| Rust components | `native/launcher/`, `native/bridge/`, `desktop/` workspace | IMPLEMENTED_UNVERIFIED / upstream |
| Shared libraries | `native/ios/PokiCore`, `native/ios/PokiLoopback`, `desktop/core` | IMPLEMENTED_UNVERIFIED |
| MLX integration | `BacktapeModel.swift`, `LocalMLXChatTransport.swift`, `LocalInferencePolicy.swift`, `ChatSession` from MLX Swift LM | IMPLEMENTED_UNVERIFIED; real-device runtime never confirmed |
| Local chat routing | `ChatModel.swift` lightweight route, `/chat` and `/act` | IMPLEMENTED_UNVERIFIED; pure routing tests exist, simulator not yet passed |
| Progressive inference isolation | `Runtime/LocalInferenceIsolation.swift` (new 2027-01-02) | IMPLEMENTED_UNVERIFIED; pure helpers have tests, MLX stages need iPhone |
| Context profiles | `Chat/LocalContextProfile.swift` (new) | IMPLEMENTED_UNVERIFIED |
| Memory budgeting and pressure guard | `LocalInferencePolicy`, `LocalPressureGuard`, `BacktapeModel.run` | PARTIAL: headroom sampling and refusal work in source; no measured iPhone thresholds |
| Thermal guard | preflight critical check, monitor cancellation | PARTIAL: no battery thresholds or cooling profile yet |
| Qwen-specific parsing | `LocalMLXChatTransport` native tools, `Qwen35ToolCallParser` bridge test | PARTIAL: source-level parsers and fixtures only |
| Model download infrastructure | `BacktapeModel.download/fetch`, file size audit, pinned revisions | IMPLEMENTED_UNVERIFIED; size checks are not cryptographic hashes |
| Model manager / catalog | future milestone described in `poki-local-development.md` | PLANNED |
| Account-powered inference | upstream providers (PiSwift) | preserved; prior device evidence says ~1.3 s for "What is 1+1?" |
| Tool definitions and dispatch | `Harness`, `PiLoop`, structured validation in `LocalMLXChatTransport` | IMPLEMENTED_UNVERIFIED; mock-dispatch tests specified |
| Automation interfaces | upstream launcher/runner, approval gates, routines | upstream; preserved |
| Memory systems | upstream memory features and tests | upstream (not the P4 persistent memory roadmap) |
| Diagnostics | `Runtime/AppLog.swift`, `Runtime/LocalInferenceDiagnostics.swift`, `Debug/DiagnosticsView.swift`, `Chat/ComposerTaskSettings.swift` Chat diagnostics | PARTIAL: JSON/CSV/TXT local exports, error taxonomy, trace; no Advanced Diagnostics Center yet |
| Project-generation scripts | `native/ios-app/scripts/`, `scripts/release/` | upstream |
| Build dependencies | Swift/Xcode 27.x, Rust, Node 24+, Python + PyYAML for the structural check | documented above |
| GitHub workflows | `.github/workflows/*` (upstream many; fork-specific `poki-local-approved.yml`, `poki-local-ipa.yml`, `poki-local-regression.yml`) | manual `workflow_dispatch` only, no custom timeouts |
| Licensing | AGPL-3.0 repo; PiSwift and MLX Swift LM MIT; Qwen checkpoints Apache-2.0; see `THIRD_PARTY_NOTICES.md` | preserved |

## Layers (charter Phase 1 target)

1. User interface — SwiftUI iOS today; Windows UI NOT_STARTED (Tauri shell in `desktop/app` exists for Poki Setup only).
2. Application orchestration — `ChatModel`, `PiLoop` (iOS).
3. Request routing — `LocalInferencePolicy.plainRequest`, `/chat`, `/act`.
4. Inference provider abstraction — `ProviderHTTPClient` (PiSwift); local implementation is the in-memory `LocalMLXChatTransport`.
5. Model management — `BacktapeModel` single resident model.
6. Context management — tokenizer template limit, context profiles, older-observation abbreviation.
7. Tool registry — `Harness` tools, `LocalInferencePolicy.localTools`.
8. Automation execution — upstream `do`/`look`/`find_app`/`finish_task` path.
9. Permission enforcement — existing approval gate; unchanged.
10. Persistent memory — upstream memory; Windows and shared contracts PLANNED.
11. Diagnostics — metadata-only inference records, checkpoints, exports.
12. Platform integration — iOS adapters only; Windows adapters NOT_STARTED.

## Local inference failure hypothesis (charter item 9)

Known evidence from the fork: Qwen 3.5 received ~35,783 prompt bytes, Qwen 3 received ~52,718
prompt bytes; weights appeared to load; generation began; iOS memory warnings occurred; no usable
reply or tool call was produced; Poki restarted; even "What is 1+1?" failed locally. Account
inference answered the same question in ~1.3 s.

This is consistent with memory pressure during template preparation or prefill, but the OS
termination reason is not established. The new isolation sequence exists to find the first failing
stage with real token counts and recorded headroom instead of guessing. Do not record a cause
without a JetsamEvent or crash report from the iPhone.
