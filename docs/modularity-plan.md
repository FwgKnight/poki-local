# Modularity plan (fork code)

Rule: split code where the interface already exists. Do not move a working file only for
tidiness. A move that needs Xcode or iPhone proof stays `PLANNED` until that proof exists.

## Current module boundaries (source only)

| Area | Module or files | Interface | Status |
|---|---|---|---|
| Inference | `Chat/LocalMLXChatTransport.swift`, `History/BacktapeModel.swift`, `Runtime/LocalInferenceLifecycle.swift` | Existing OpenAI-completions parser and PiLoop; one resident generator | IMPLEMENTED_UNVERIFIED |
| Model manager | `Runtime/LocalModelManager.swift` | `ModelFileSystem`, `ModelDownloadSource`, `LocalModelCatalogRecord`, `LocalModelCatalogFilter`, `routingOrder` | IMPLEMENTED_UNVERIFIED |
| Backends | `LocalMLXChatTransport` now; GGUF/llama.cpp adapter | `LocalInferenceBackend` seam is documented in `docs/windows-llama-cpp-linking-plan.md`; no second backend added | PARTIAL_UNVERIFIED |
| Routing | `Chat/LocalInferencePolicy.swift`, `Chat/LocalMathRouter.swift`, `LocalModelCatalogRecord.routingOrder` | Pure functions and filters; no cloud fallback | IMPLEMENTED_UNVERIFIED |
| Context | `Runtime/LocalContextCapacity.swift`, `Chat/LocalContextProfile.swift`, `Chat/LocalAgentPrompt.swift` | Prompt budget and context profile types | IMPLEMENTED_UNVERIFIED |
| Knowledge | `Runtime/LocalMemoryStore.swift`, `Runtime/LocalKnowledgeArchive.swift`, `Runtime/LocalKnowledgeBackup.swift` | One store with profiles, archive and backup manager | IMPLEMENTED_UNVERIFIED |
| Skills and macros | `Settings/AppRoutineLibrary.swift`, `Runtime/LocalTaskManager.swift` | Existing task and approval gate; imported skills unapproved | IMPLEMENTED_UNVERIFIED |
| Perception | `Runtime/LocalVisionPipeline.swift` | Existing screen and OCR inputs; text-only model path | PARTIAL_UNVERIFIED |
| Math | `Runtime/LocalMathEngine.swift`, `Chat/LocalMathRouter.swift` | Pure engine plus router; tool permission unchanged | IMPLEMENTED_UNVERIFIED |
| Benchmarking | `Runtime/LocalBenchmarkLab.swift`, `Runtime/LocalLatencyPolicy.swift`, `Runtime/LocalInferenceTimings.swift` | Local timing and benchmark records | IMPLEMENTED_UNVERIFIED |
| Export and import | `Runtime/LocalKnowledgeArchive.swift`, `Runtime/LocalDiagnosticsZip.swift` | Validated archive/ZIP boundary | IMPLEMENTED_UNVERIFIED |
| Windows | `windows/poki-core`, `windows/poki-cli`, `windows/poki-inference`, `windows/poki-app` | Rust crates and commands; no iOS code imported | PARTIAL_UNVERIFIED (tests pass on Linux; needs Windows PC) |
| Local AI UI | `Settings/LocalAIView.swift`, `Settings/LocalKnowledgeBackupView.swift`, `Debug/AdvancedDiagnosticsView.swift` | Views call runtime interfaces; all new links behind flags | IMPLEMENTED_UNVERIFIED |

## Planned moves (need compile proof first)

| Move | Why later | Status |
|---|---|---|
| Split `LocalModelManager.swift` into `LocalModelCatalog.swift`, `LocalModelDownloadEngine.swift`, `LocalModelInstaller.swift` | Swift files in one target; a bad split fails only in Xcode | PLANNED |
| Move local chat transport behind a declared `LocalInferenceBackend` protocol | Must compile and run with MLX on iPhone first | PLANNED |
| Make `LocalMemoryStore` records a separate package module (`PokiKnowledge`) | Needs `project.yml` and test target update and Xcode build | PLANNED |
| Move sharing contracts into a Swift package used by iOS and Windows | Needs generated bindings and CI proof | PLANNED |
| Split Windows `poki-core` into hardware, catalog, store, diagnostics crates | Linux tests exist; would change public API and packaging, needs Windows proof | PLANNED |

No working file was moved in turn 15. New catalog filter and routing types stay in
`LocalModelManager.swift` so the existing model manager wiring is used, not a second one.

## Type-name collision rule

Fork code must use unique local names for top-level types. Upstream owns `ModelCatalog` and
`MemoryKind`; our names are `LocalModelCatalogRecord` (with `LocalModelCatalogEntry`,
`LocalModelCatalogFile`, `LocalModelCatalogFilter`) and `LocalMemoryKind`. The structural check
`test_no_custom_swift_type_collides_with_upstream_type` in
`scripts/check-local-inference-source.py` fails on a collision or a duplicate app-target type.
