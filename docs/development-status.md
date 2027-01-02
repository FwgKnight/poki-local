# Development status

Updated: 2027-01-02 (turn 9). Branch `local-debug`. Turn 1 batch is at
`011ee96a0bc6c5679d87a968e64c4888348a6041`, turn 2 at
`428fbfa3bc17f61ced33a53b855934ebd6bea41e`, turn 3 at
`c78cbbc491e20ab97889c2803e69ada07e03be46`, turn 4 at
`b10425f292c19d8cb254af5f94854041d163a754`, turn 5 at
`4901bf140b7e1064bcc4f305db75236a854afa31`, turn 6 at
`486dd5022e8e0e8c1f43e4ee51c144fa893e6f4b`, turn 7 at
`65dee531c470f5f587d3ea6fdbaa079f14fb3707`, turn 8 at
`534a84c00ea96c3e5e911fee287f54e6bc52c638` (workflow filter commit
`ee337330110ac92df782db87d02fcf6cc7bb38e7`), and turn 9 is the next commit.

Status words: `VERIFIED`, `IMPLEMENTED_UNVERIFIED`, `PARTIAL`, `BROKEN`, `PLANNED`,
`BLOCKED_EXTERNAL`, `EXTERNAL_VALIDATION_PENDING`, `NOT_STARTED`.

## Running build (do not interfere)

- Workflow run `53237023881`, "Poki Local - approved regression and IPA", attempt 3, job `165026955251`.
- Head commit of that run: `df37b110fd1b107dd625c190ab4c5c124ffa4245` (older than branch head).
- State at last check (turn 8): step 7 completed success at 12:42:09Z; step 9 "Build unsigned
  external IPA using upstream pinned toolchain" started 12:42:11Z and was still in progress at
  the turn 8 check (about 50 minutes on step 9 at turn start; normal for an archive). The
  compile-proof job was skipped again because the approved run is still active. No workflow
  edit and no macOS or Windows run was started.
- Job logs are not readable without repository admin rights (API returns 403). The exact hang
  cause is therefore not established.
- The only remote run started was helper run `53298332318` on `ubuntu-latest` (push helper,
  completed success, about one minute). No macOS or Windows runner was started.

## Feature status

| Feature | Status | Evidence / blocker |
| --- | --- | --- |
| Fork workflows manual-only, no custom timeouts | IMPLEMENTED_UNVERIFIED | structural check passes locally |
| Local chat route (`/chat`, arithmetic, greetings) | IMPLEMENTED_UNVERIFIED | pure routing checks pass; simulator suite still running upstream |
| Serialized inference queue and cancellation | IMPLEMENTED_UNVERIFIED | `LocalInferenceLifecycle` actor + `LocalInferenceBackend` protocol; 10 fake-backend tests prove serialization, cancel drain/slot release, idle unload timer, safe switch, reclamation check; not yet wired to MLX, needs iPhone |
| Model validation laboratory (quick/standard/extended, arithmetic, instruction, schema, 8 mock tool cases) | IMPLEMENTED_UNVERIFIED | `LocalValidationLab`; 16 pure tests; source only, no UI wiring yet, tool cases use fake tools only |
| Per-model compatibility matrix record type (6 levels) | IMPLEMENTED_UNVERIFIED | `ModelCompatibilityRecord` / `LocalCompatibilityLevel`; ordering, consistency and Codable tests |
| Memory warning cancellation and 15 s cooldown | IMPLEMENTED_UNVERIFIED | source |
| Context profiles (512 / 1,024 / 2,048 / 4,096 tokens) | IMPLEMENTED_UNVERIFIED | new `LocalContextProfile`; pure tests |
| Real token counting at chat template | IMPLEMENTED_UNVERIFIED | tokenizer guard; isolation stage `tokenization` |
| Progressive 12-stage inference isolation (all or one stage) | IMPLEMENTED_UNVERIFIED | `LocalInferenceIsolation.run` and `runSingle`; MLX stages need iPhone |
| Advanced Diagnostics Center (17 sections, taxonomy, filter, compare, TXT + ZIP bundle) | IMPLEMENTED_UNVERIFIED | `AdvancedDiagnosticsView`, `LocalDiagnosticsSections`, `LocalDiagnosticsZip`, redactor; pure tests added |
| Memory-pressure guard against repeating a failing profile | IMPLEMENTED_UNVERIFIED | new `LocalPressureGuard` |
| Model file audit (sizes + completion marker) | IMPLEMENTED_UNVERIFIED | pure tests exist |
| Diagnostics: JSON, CSV, TXT exports and error taxonomy | IMPLEMENTED_UNVERIFIED | new export functions and taxonomy |
| Persistent interrupted-inference record | IMPLEMENTED_UNVERIFIED | tests specified |
| Qwen native tool-call format bridge | PARTIAL | parser bridge test needs Xcode/MLX |
| Model download resume | IMPLEMENTED_UNVERIFIED | source |
| Account-powered inference | preserved | not re-tested here |
| iPhone install / IPA | EXTERNAL_VALIDATION_PENDING | unsigned IPA from the running workflow; needs owner signing |
| iOS physical-device local inference | EXTERNAL_VALIDATION_PENDING | needs iPhone 16 Pro Max, iOS 27.2.1 |
| Thermal/battery profiles | PARTIAL | critical thermal refusal only; battery thresholds PLANNED |
| Windows core (traits, file-backed model/settings/diagnostics stores, versioned catalog + store integration, shared JSON settings file, feature-flagged CPU-only provider stub, headless CLI, Tauri skeleton, scripts, `check.ps1`) | IMPLEMENTED_UNVERIFIED | `windows/`; `poki-core` 23, `poki-inference` 5 (+5 with `llama-cpp`), `poki-cli` 3 tests pass on Linux; Poki.exe NOT_BUILT; no Windows test; PowerShell scripts never executed |
| Windows local chat / Poki.exe | NOT_STARTED | llama.cpp backend and UI work next; see `windows-development.md` |
| Poki Setup (existing desktop companion) | upstream | not the Windows Poki edition |
| Model catalog / manager (catalog record, installed list with real storage accounting, download queue, pause/resume, retry, partial-file resume, size + SHA-256 check when hash present, revision pinning, atomic completion marker, incomplete cleanup, local directory import) | IMPLEMENTED_UNVERIFIED | `LocalModelManager.swift`; 12 fake-filesystem/fake-source tests; not wired to UI or `BacktapeModel`; real download adapter not written; iPhone evidence needed |
| Benchmark lab (quick/standard/extended/coding/reasoning/tool calling/sustained profiles, strict records, versioned history, CSV/JSON export, workload comparison guard) | IMPLEMENTED_UNVERIFIED | `LocalBenchmarkLab.swift`; 7 tests with fixed-timing fake backend; no real MLX benchmark run; no device numbers |
| Shared settings file (JSON, schema in `shared/contracts/settings.schema.json`) | IMPLEMENTED_UNVERIFIED | Swift `LocalSettingsFile` + Rust `SettingsFile`; both parse the same fields; Windows Settings screen calls `get_settings`/`save_settings` (not compiled) |
| Persistent memory store (8 kinds, index, full-text search, metadata filters, recency/relevance ranking, selected-only prompt block, delete/disable/export/import) | IMPLEMENTED_UNVERIFIED | `LocalMemoryStore.swift`; wired into chat instructions behind flag `poki.local.integration.memory` (default OFF); flag-OFF and flag-ON tests in `LocalIntegrationTests`; iPhone evidence needed |
| Granular permissions + consequential-action gate (9 permission kinds, owner-only grants, persisted grants, refusal paths, untrusted-content rule) | IMPLEMENTED_UNVERIFIED | `LocalPermissionCenter.swift`; wired into `AppModel.runTool` through `LocalToolGate` behind flag `poki.local.integration.permissions` (default OFF; consequential action refuses with `needs_confirmation`); user-facing confirmation sheet not built; iPhone needed |
| Lifecycle queue wired to local chat entry | IMPLEMENTED_UNVERIFIED | `LocalLifecycleEntry` uses `LocalInferenceLifecycle` + `BacktapeLifecycleBackend` behind flag `poki.local.integration.lifecycle` (default OFF); old `BacktapeModel.respond` path unchanged when OFF; streaming callback only in old path |
| Model manager connected to the real local model list | IMPLEMENTED_UNVERIFIED | `LocalModelListBridge` builds catalog entries from `BacktapeModel.choices` (same revisions, files, sizes, no invented hashes); lifecycle path uses the pinned revision; the existing download path in `BacktapeModel` is not replaced |
| Vision and OCR pipeline (capture frame model, normalise/scale/crop/ROI/timestamps/frame compare, OCR adapter, Apple Vision implementation, bounding boxes + confidence, coordinate mapping, accessibility -> OCR -> vision order) | IMPLEMENTED_UNVERIFIED | `LocalVisionPipeline.swift`; 9 tests with fake frames and fake OCR; Apple Vision branch not compiled; not wired to the live screenshot path |
| Routing classifier (chat, coding, reasoning, structured output, automation, vision, memory) + persistent local-only gate | IMPLEMENTED_UNVERIFIED | `LocalTaskClassifier` and `LocalOnlyGate` in `LocalIntegration.swift`; local-only setting default OFF, blocks cloud/account path in `ChatModel.runModel` with clear message; 9 integration tests |
| Consequential-action confirmation flow (queue, exact what/why summary, approve, refuse, timeout, no answer, recorded decisions, single-use approval) | IMPLEMENTED_UNVERIFIED | `LocalConfirmation.swift` + `LocalConfirmationView.swift`; wired in `AppModel.runTool` behind the permissions flag (OFF keeps old behaviour); 6 tests with a fake clock; sheet not embedded in a screen and not compiled; iPhone needed |
| Task manager and repeating routines (6 states, persisted checkpoints with revalidation, repeat rule with count/start/stop/duration/completion/failure threshold/cooldown, honest iOS background limit) | IMPLEMENTED_UNVERIFIED | `LocalTaskManager.swift`; 8 tests with fake clock, fake persistence and fake background policy; no real iOS background scheduling; plain limitation text; iPhone needed |
| Speech adapters (whisper.cpp-shaped adapter behind default-OFF flag, push-to-talk state machine, language and model size selection, cancel, text-to-speech reporting whether a voice needs network) | IMPLEMENTED_UNVERIFIED | `LocalSpeechAdapters.swift`; 5 tests; whisper.cpp not linked and returns `NotAvailable`; no audio runtime and no AVFoundation path yet; iPhone needed |
| Windows app data paths, smoke script, stamped portable ZIP | IMPLEMENTED_UNVERIFIED | `windows/poki-core/src/paths.rs` (3 Rust tests on Linux), `windows/scripts/smoke.ps1`, updated `package-portable.ps1` (version + commit stamp in name, `VERSION.txt`, `BUILD-INFO.txt`, README); scripts never run on Windows |
| Windows Tauri UI skeleton (chat, models, diagnostics, settings screens calling Rust commands) + `poki-cli` table diagnostics | IMPLEMENTED_UNVERIFIED | `windows/poki-app/src/index.html` + `src-tauri/src/main.rs`; NOT_BUILT; never run on Windows; chat returns explicit not-available error |
| Windows headless CLI (`poki-cli list-models`, `diagnostics`) | IMPLEMENTED_UNVERIFIED | `windows/poki-cli`; 3 tests pass on Linux; not run on Windows |
| Windows automation adapter skeleton (Platform trait, explicit NotSupported for all capabilities) | IMPLEMENTED_UNVERIFIED | `windows/poki-core/src/windows_automation.rs`; 2 Rust tests pass on Linux; no UI Automation bindings, every call returns Unsupported; needs a real Windows PC |
| llama.cpp backend | PLANNED | feasibility assessment only; `llama-cpp` feature flag and CPU-only provider stub exist |
| Vision, speech, persistent memory, scheduling | PLANNED | roadmap P4+ |

## Turn 22: GPT-6.2 Sol Instant research, routing audit, cloud diagnostics and Windows icon

Status: docs and source only (`IMPLEMENTED_UNVERIFIED` for Swift/Windows UI); Rust core and CLI
unit tests run on Linux only, not Windows proof. No cloud request, paid API credit or plan usage
was consumed. Unlimited Instant through third-party integration is not supported by official docs;
no Instant id or mode is shipped and `low` is never called Instant. Research:
`docs/cloud-gpt62-instant-research.md`. Audit and matrix:
`docs/cloud-inference-routing-audit.md` (all tests `NOT_RUN_PENDING_OWNER_APPROVAL`).

- iOS cloud diagnostics extended in `Chat/CloudRequestDiagnostics.swift` (auth, requested/served
  model verified flag, requested/confirmed effort, execution, metering not verified, allowance
  impact, latency, routing, escalation/fallback history, verified vs inferred/unavailable fields,
  subscription error guidance, bounded metadata-only log). Dedicated view
  `Debug/CloudInferenceDiagnosticsView.swift` linked from `Debug/AdvancedDiagnosticsView.swift`.
- Windows parity diagnostics: `windows/poki-core/src/cloud_diagnostics.rs`, `poki-cli
  cloud-diagnostics`, Tauri `cloud_diagnostics` command and diagnostics tab card. It reports
  honestly that Windows has no cloud client and makes no network call.
- Windows portable ZIP icon fix: added real `windows/poki-app/src-tauri/icons/icon.ico` from the
  existing `PokiFace.png` asset (256x256 ICO). The Windows workflow was dispatched once; result in
  the turn 22 report.
- Swift tests added but not compiled: four new tests in `CloudRequestDiagnosticsTests.swift`.
- Rust tests added: `cloud_diagnostics` tests in `poki-core`, one CLI test.
- Structural check: `test_turn22_cloud_instant_research_audit_diagnostics_and_icon`.

## What this environment can and cannot check

- Available here: Linux VM, Node 24, Python 3, git, Rust toolchain in `~/.cargo/bin`, no Swift, no Xcode, no Windows.
- So Swift compile checks, Windows builds/tests and all device tests are impossible locally. Rust tests run on Linux.
- Structural Python check and pure Node tests can run.
- Do not call a Linux or structural pass a Windows or iPhone pass.


## Turn 9: on-device P0 fix and Windows self-contained rule (source only, NOT compiled)

Owner on-device facts (iPhone 16 Pro Max, iOS 27.2.1): Qwen 3.5 2B plain chat and structured tool-call validation pass (1.79 s validation, 0.425 s warm first token, 40-43 tok/s). The five `/act` automation attempts failed with `Poki.LocalInputLimit` before generation: 18.5 KB prompt, 5,450-5,462 templated input tokens, 4,096 limit. The working plain chat path is not changed.

| Item | Status | Evidence and gaps |
| --- | --- | --- |
| Compact local agent prompt + dynamic tool exposure + progressive history + bounded recovery (max 3 rebuilds, never identical oversize, specific diagnostic naming the largest part) | IMPLEMENTED_UNVERIFIED | `Chat/LocalAgentPrompt.swift`, wired in `Chat/LocalMLXChatTransport.swift` replacing the old large instruction block and byte-limit prompt path; 9 tests with fake counter; Swift not compiled, on-device token table not yet measured |
| Configurable and automatic context capacity (4,096 / 8,192 / 16,384 / 32,768 / custom / Automatic default; separate max input, total capacity, reserved output; growth, learned good capacity, pressure step-down; model/backend ceilings; benchmark records) | IMPLEMENTED_UNVERIFIED | `Runtime/LocalContextCapacity.swift`, wired into `BacktapeModel` preflight and tokenizer loader limit; 7 tests; needs iPhone benchmark run to record real memory, prefill, speed, heat |
| Tokenizer count in recovery | IMPLEMENTED_UNVERIFIED | `BacktapeModel.countTemplatedTokens` uses the real tokenizer chat template on device; falls back to a byte/4 estimate only when MLX/tokenizer is unavailable; native tool schema overhead is not counted separately in this fallback path |
| Windows hardware detection engine and CPU-only fallback | IMPLEMENTED_UNVERIFIED | `windows/poki-core/src/hardware.rs`; pure recommendation tested on Linux; real probe not built (`UnavailableHardwareProbe`) |
| Windows helper supervision rules | IMPLEMENTED_UNVERIFIED | `windows/poki-core/src/supervision.rs`; pure rules tested on Linux; no process started |
| Windows outputs `Poki-Portable.zip`, `Poki-Setup.exe`, dependency notes, clean-machine checklist | IMPLEMENTED_UNVERIFIED / EXTERNAL_VALIDATION_PENDING | `package-portable.ps1`, new `package-installer.ps1`; `docs/windows-development.md` checklist; never run on Windows |
| Swift compile proof | NOT PROVEN | Run `53307500849` still queued with no xcode-27 runner; no new workflow run dispatched; no compiler errors observed |


## Turn 10: offline math engine, automatic math routing, internal math tool (source only, NOT compiled)

Owner on-device evidence (iPhone 16 Pro Max, iOS 27.2.1, signed IPA): `14 x 93?` failed with `Poki.LocalInputLimit`; `What is 14 multiplied by 93?` and `/chat 14 x 93?` answered 1292; `14 x 93?` in a fresh chat also failed the budget. Correct answer is 1302.

| Item | Status | Evidence and gaps |
| --- | --- | --- |
| Offline exact math engine, Swift and Rust, no network, no external dependency | IMPLEMENTED_UNVERIFIED (Swift) / Rust engine tested on Linux | `Runtime/LocalMathEngine.swift`, `windows/poki-core/src/math_engine.rs`; exact rational arithmetic with checked Int64 overflow; arithmetic, percentages, fractions, powers, roots, unit conversion (length, mass, time, data, temperature), simple linear equations; plain errors for divide by zero, overflow, bad input, incompatible units, no solution, every number; independent check (inverse operation, substitution, reverse conversion) and exact/approximate flag; shared vectors `shared/contracts/math-vectors.json` (44 vectors) exercised by Rust tests on Linux and Swift tests (not compiled) |
| Automatic math routing before automation/model | IMPLEMENTED_UNVERIFIED | `Chat/LocalMathRouter.swift`; `Chat/ChatModel.swift` calls the router before `LocalInferencePolicy.plainRequest` and before any automation/model prompt, so a bare sum never builds a prompt and never hits the 4,096 budget; "open Calculator" and `/act ...` stay automation; `/chat 14 x 93?` strips the prefix and answers 1302 from the engine; `answerLocalMathChat` logs `model_calls=0, tools=0` |
| Small internal math tool for local models | IMPLEMENTED_UNVERIFIED | `LocalMathTool.schema` (one string property, under 600 bytes) added by `LocalAgentPrompt.selectTools` only for non-simple tasks; `LocalMLXChatTransport.send` intercepts a `math` tool call, runs the engine, appends the result to the prompt and regenerates (max 2 internal steps, no Pi dispatch, no automation environment, no agent prompt injected); model format correction limit stays 1 |
| Math benchmark in validation suite, raw vs tool-assisted separated | IMPLEMENTED_UNVERIFIED | `LocalMathBenchmark` with 8 cases and `MathAccuracyReport` fields `rawCorrect/rawTotal` and `assistedCorrect/assistedTotal`, never merged; Swift tests use raw model answers (1292) vs engine answers and assert separate counts; real model runs still need iPhone |
| Fresh-chat budget overflow fixed by routing | IMPLEMENTED_UNVERIFIED | The engine answers before any prompt builder runs; bounded rebuild path from turn 9 is unchanged; unit tests and source check assert the route precedes `plainRequest` |
| Swift compile proof | NOT PROVEN | Run `53307500849` (old head `ee337330`, before turns 9 and 10) still in progress on step 7 since 14:17 UTC; no new run dispatched |


## Turn 11: cloud audit, cloud diagnostics, first-token timing source only (NOT compiled)

| Item | Status | Evidence and gaps |
| --- | --- | --- |
| Compile new Swift code (turns 9 and 10) | NOT STARTED | Run `53307500849` (older head `ee337330`) is still `in_progress` on step 7; no new run dispatched |
| ChatGPT "GPT-6.2 Sol Instant" audit | AUDIT COMPLETE | `docs/cloud-models-audit.md`; official OpenAI docs list `gpt-6.2-sol`, not an Instant model id; Instant is a ChatGPT app mode; no cloud model added, no paid API use. Turn 22 newer official docs and detailed routing audit: `docs/cloud-gpt62-instant-research.md`, `docs/cloud-inference-routing-audit.md`; no cloud calls, matrix NOT_RUN_PENDING_OWNER_APPROVAL |
| Cloud request diagnostics | IMPLEMENTED_UNVERIFIED | `Chat/CloudRequestDiagnostics.swift`: provider, requested model, served model when reported, reasoning setting, usage figures (input, output, total, cached); wired in `PiLoop.swift` (ChatGPT/Codex stream) and `OpenAIClient.swift` (OpenAI key); metadata only, never prompt or reply text; local-only mode still blocks all cloud providers; Swift tests added, not compiled |
| First-token latency breakdown, source only | IMPLEMENTED_UNVERIFIED | `Runtime/LocalInferenceTimings.swift` with 16 distinct marks (model load, tokenizer load, weight load, backend init, warmup, template render, prefill start/end, first token, generation end), cold vs warm report in benchmark lab, marks in `BacktapeModel` behind flag `poki.local.timing.splitFirstToken` (default off, no behaviour change when off); tokenizer load, backend init and warmup are not separately observable inside the MLX factory call, so those marks are defined but not emitted yet; 7 tests added, not compiled |


## Turn 12: first-token latency work (source-only, flags default off)

Status: `IMPLEMENTED_UNVERIFIED` for Swift (not compiled on Linux; no device numbers invented).

Owner device baseline: model load about 2 s, first output 17.87 s, prefill 17.69 s, generation
40.6 tok/s. Warm runs are already fast; the cold path dominates.

All new behaviour is behind flags in `UserDefaults`, all default off:
- `poki.local.latency.keepResident`: keep loaded weights between requests. Unload on idle timeout
  300 s, memory warning, recorded pressure, free headroom below 384 MiB safety reserve + 256 MiB
  guard (640 MiB total), model change, or explicit release. Without the flag the model still unloads
  after every run as before.
- `poki.local.latency.kvReuse`: prefix-check policy for a single conversation cache. Reuse only when
  model/revision/template identity, tool-set signature and conversation match and the cached tokens
  are an exact prefix of the new prompt tokens; otherwise full prefill. The policy and log decision
  are wired into the tokenizer bridge; actual KV injection into the MLX `ChatSession` is not wired
  because the pinned local API was not available to verify here. Treat real cache reuse as pending
  the iPhone build; never claim a speedup from this flag yet.
- `poki.local.latency.templateCache`: bounded 16-entry cache of rendered chat template tokens keyed
  by model/revision identity plus sorted JSON hash of messages, tools and additional context.
- `poki.local.latency.warmupAtLaunch`: optional tiny one-token request at launch after load.
  Cost: weights stay resident (about 1.8 GiB peak MLX measured on device) until idle timeout or
  pressure, and start waits for load (about 2 s) plus the warmup request. Without keepResident the
  model still unloads after the warmup run.

Timing marks inside model load: tokenizer load start/end around tokenizer load, backend init
start/end around MLX cache setup (an honest label: internal Metal/GPU init inside `loadContainer`
is not separable and stays inside weight load, to be measured on device), warmup start/end around
the optional warmup request. Template render, prefill and first-token marks remain as turn 11.

Benchmark: `LocalFirstTokenBenchmark.sequence` / `LocalBenchmarkLab.coldWarmSequence` takes cold,
warm and warm-again summaries for the same prompt and prints every stage in milliseconds with
warm-cold and warm2-warm deltas. Missing marks print `n/a`; tests use fake timelines only.

Tests: `LocalLatencyPolicyTests` (Swift, not compiled here) covers default-off flags, residency
rules and fake-clock idle timer, KV prefix mismatch fallback and key changes, template cache
keying and eviction, warmup off/on decision, and cold/warm/warm2 report text. Structural checks
added to `scripts/check-local-inference-source.py`.


## Turn 13: local UI wiring, Windows math command and llama.cpp plan (source only)

Status: `IMPLEMENTED_UNVERIFIED` for Swift and Tauri; Rust CLI/core math tests run on Linux only.
Run `53307500849` was still in progress, so JOB 1 (approved workflow filter + build) was skipped.

Local UI (all new flags default off):
- Settings › Models › Local now links to `Local AI` (`Settings/LocalAIView.swift`): context capacity
  picker (Automatic default plus 4,096 / 8,192 / 16,384 / 32,768 and Custom), chosen capacity and
  reason, model storage used, feature flag list with on/off state, and the line "Runs on this device
  only. Nothing you type is sent to a network."
- Chat pending approval shows a "Review action and arguments" button only when
  `poki.local.ui.confirmSheet` is on; it opens `LocalApprovalConfirmationSheet` with the exact
  action, app, arguments text and Approve / Refuse. Off by default, so the old approval card is
  unchanged.
- Advanced Diagnostics has a new "Local AI request" section: prompt token table, context capacity
  and why, timing timeline with each stage in ms, and the last math route. Engine answer and model
  text are shown in separate labelled blocks when both exist.
- `poki.local.math.splitAnswer` (default off) records both blocks from the internal math tool path.
- `LocalRequestDiagnosticsStore` keeps metadata in memory only; no new network use.

Windows:
- Tauri command `math_answer(expression)` uses `poki_core::math_engine::route` and `answer`, same
  words as iOS. Empty expression, automation and non-math text return explicit errors.
- `poki-cli math "14 x 93?"` already called the engine; a new CLI test locks the output `1302`,
  `Checked: yes` and the shared Source line. Tauri shell is NOT_BUILT on Linux.
- `docs/windows-llama-cpp-linking-plan.md` gives the crate, CPU/CUDA/Vulkan features, build flags,
  DLL placement in `Poki-Portable.zip`, and unverified items. No linked build is claimed.
- `package-portable.ps1` copies `dist/windows/runtime-dlls/*.dll` when present and writes
  `LLAMA-BACKEND.txt`; `package-installer.ps1` fails loudly when Inno Setup 6, the WebView2
  bootstrapper or the MSVC x64 runtime file is missing, and its Inno Setup script names and
  installs WebView2 and the MSVC 2015-2022 x64 runtime.


## Turn 14, batch 1: persistent knowledge subsystem (sections 6-9 of the extension)

Status: `IMPLEMENTED_UNVERIFIED` for Swift (not compiled on Linux). Run `53307500849` was still in
progress, so JOB 1 (build workflow) was skipped again. No compiler errors were available.

- Extended the existing `LocalMemoryStore` (same storage, no second system): schema version 2,
  18 kinds (old 8 plus general user memory, navigation, visual, good/failed strategy, correction,
  recorded macro, model config, experimental knowledge, training dataset), profile, platform,
  approvedForUse. Version 1 files migrate in place without dropping records; newer versions are
  refused. Search now filters by profile; prompts only see the active profile and approved records.
- Profiles: built-in Production, Experimental, Clean Slate plus user create/copy/rename/delete.
  Experiments cannot write Production. `promote(recordID:check:)` moves one checked record into
  Production. Clean Slate returns empty knowledge and deletes nothing.
- Backups (`LocalKnowledgeArchive.swift`): real stored ZIP `Poki-Knowledge-Backup.zip` with
  manifest (format, schema, build, platform, time, contents, counts, per-file sha256/size,
  archive checksum), selective export, merge/replace/selective import, PBKDF2-HMAC-SHA256 (120,000)
  + AES-256-GCM passphrase encryption, secret scanner refusing passwords/tokens/cookies/keys/certs,
  validation before any write. Imported skills and macros stay unapproved until `approveRecord`.
  Platform metadata is kept across import.
- Scheduling (`LocalKnowledgeBackup.swift`): automatic backup every 24 h, one before each upgrade,
  named checkpoints, retention 10 for automatic/pre-upgrade (named kept), safety backup before
  restore, rollback.
- iOS export/import screen `LocalKnowledgeBackupView` behind `poki.local.knowledge.enabled`
  (default off), using the Files document picker (`.fileExporter` / `.fileImporter`).
- Format and tracker docs: `docs/knowledge-backup-format.md`,
  `docs/master-roadmap-extension-tracker.md` (sections 6-9 each with status word).
- Tests: new `LocalKnowledgeTests.swift` (round trip, corrupt archive, bad checksum, duplicate
  merge, selective restore/replace, migration, profile isolation, promotion, permission non-restore,
  secret refusal, cross-platform metadata, encryption, backups). Existing `LocalMemoryStoreTests`
  updated for 18 kinds and schema 3 refusal. Swift tests not compiled here.

## Turn 15 (2027-01-02)

- Added manual-only `.github/workflows/poki-compile-check.yml`: builds app and tests for testing
  on a hosted macOS runner with no IPA, no signing, no artifact upload and no cache push.
  Registered the workflow on fork `main`; actual jobs run from `local-debug`.
- Compile run state is recorded in the turn 15 report. A queued run is not compile proof.
- Added `config/compatibility.json`, `docs/upstream-compatibility.md` and `docs/modularity-plan.md`.
- Extended the existing `LocalModelManager` catalog with capability flags, memory estimate,
  evidence level, filters and deterministic routing (`IMPLEMENTED_UNVERIFIED`, source only).
- Added `LocalModelCatalogRoutingTests.swift` (not compiled).

## Turn 16 (2027-01-02)

- Added decision engine source (`LocalDecisionEngine.swift`), local perception source
  (`LocalPerception.swift`) and adaptive skills source (`LocalAdaptiveSkills.swift`), all flags
  default off and all `IMPLEMENTED_UNVERIFIED`; no working chat path change.
- `AppleVisionOCRAdapter` now requests Chinese (`zh-Hans`, `zh-Hant`) and English recognition.
- Added tests: `LocalDecisionEngineTests.swift`, `LocalPerceptionTests.swift`,
  `LocalAdaptiveSkillsTests.swift` (not compiled).
- Updated extension tracker sections 10, 11 and 12. Did not dispatch or cancel macOS runs.

## Turn 17 (2027-01-02)

- First real Swift compiler error fixed: our `ModelCatalog` in `Runtime/LocalModelManager.swift`
  collided with upstream `enum ModelCatalog` in `Chat/ModelCatalog.swift`. Renamed our types to
  `LocalModelCatalogRecord`, `LocalModelCatalogEntry`, `LocalModelCatalogFile` and
  `LocalModelCatalogFilter`; updated runtime, tests and docs. Upstream `Chat/ModelCatalog.swift`
  was not changed.
- Collision scan also found our `MemoryKind` colliding with upstream `enum MemoryKind` in
  `Connect/MemoryLibrary.swift`. Renamed ours to `LocalMemoryKind`; upstream file not changed.
- Added a structural collision check in `scripts/check-local-inference-source.py` with an
  explicit upstream owner list and a general duplicate-type scan.
- Added manual-only `.github/workflows/poki-experimental.yml`: experimental unsigned IPA build
  with no regression, memory, fork or simulator tests. Artifact name uses Experimental, short
  commit and build number; IPA is `Poki-experimental-<shortsha>.ipa`.
- Queued run `53317372911` was left in place. See turn 17 report for dispatched run ids and state.

## Turn 18 (2027-01-02)

- Added learning and strategy optimisation source (`Runtime/LocalLearning.swift`), flag
  `poki.local.learning.enabled` default off, `IMPLEMENTED_UNVERIFIED`; no working chat path change.
- Added universal benchmark harness source (`Runtime/LocalBenchmarkHarness.swift`), flag
  `poki.local.benchmark.enabled` default off, `IMPLEMENTED_UNVERIFIED`; no app-specific or
  DragonSanGuo knowledge is included.
- Added fake-run tests `LocalLearningTests.swift` and `LocalBenchmarkHarnessTests.swift` (not
  compiled) and `docs/benchmark-methodology.md`.
- Updated extension tracker sections 13, 14 and 15 with status words.
- Queue at the turn 18 check: compile run `53317372911` ended `completed / failure` with job
  `cancelled` and no compiler output; experimental `53319024550` and Pre-alpha `53318979531`
  were still queued. No compiler error was available to fix and no new run was dispatched.

## Turn 19 (2027-01-02)

- Added operating modes source (`Runtime/LocalOperatingModes.swift`), flag
  `poki.local.operating.modes.enabled` default off and default mode Automatic, source only,
  `IMPLEMENTED_UNVERIFIED`. Twelve modes map to cloud use, model preference, context ceiling,
  learning, benchmark, deterministic-first and verification. Local Only refuses every cloud
  path with a plain message.
- Knowledge portability: archive manifest records `sourceProfile`; import refuses a different
  active profile with `profileMismatch` unless explicitly allowed; unknown record profiles are
  rejected instead of repaired to Production. Promoted records keep their own revision history
  (`KnowledgeRecordRevision`) through promotion, edits and export/import.
- Added tests `LocalOperatingModeTests.swift` and two portability tests in
  `LocalKnowledgeTests.swift` (not compiled). Updated extension tracker sections 4, 6, 7 and 9.
- No new macOS run was dispatched during the turn unless reported; see turn 19 report for the
  queue timeline and any fresh experimental dispatch.

## Turn 20 (2027-01-02)

- No new macOS run was dispatched. Queue checked at start and end; old runs `53319024550` and
  `53318979531` ended `completed / failure` with jobs `cancelled` and empty steps (no compiler
  error); fresh experimental `53320711584` stayed queued at the start check.
- Windows Rust parity (Linux tests only, NOT Windows evidence):
  - `windows/poki-core/src/json.rs`: dependency-free JSON parser/stringifier.
  - `windows/poki-core/src/knowledge.rs`: knowledge store schema 2 with the same 18 kinds,
    profiles, tags, timestamps, importance, revision history, search/filters, versioned JSON,
    migration from older schemas, refusal of newer schemas and no record drop.
  - `windows/poki-core/src/knowledge_archive.rs`: `Poki-Knowledge-Backup.zip` stored ZIP with
    manifest, counts, per-file and archive checksums, export/import and cross-profile refusal.
  - `windows/poki-core/src/modes.rs`: 12 operating modes and Local Only cloud gate matching iOS.
  - `windows/poki-core/src/paths.rs`: app data paths for `knowledge.json`, archive and `mode.json`.
  - `windows/poki-cli/src/lib.rs`: `knowledge add/list/use-profile/export/import` and
    `mode set/show` commands with plain output; data defaults to app data folder.
- Section 20 request diagnostics (source only, flags off by default) extended the existing
  diagnostics types, no second system: Rust `RequestDiagnosticsRecord` in `FileDiagnosticsSink`
  and iOS `LocalRequestDiagnosticsRecord` in `LocalRequestDiagnosticsStore`, shown in the existing
  `AdvancedDiagnosticsView`. Four separate model fields (suggestion, attempted, confirmed,
  verified); no raw user text field.
- Tests: Rust core 50 passed, CLI 7 passed on Linux; new Swift tests
  `LocalRequestDiagnosticsTests.swift` not compiled. Source check script updated.
- Updated extension tracker with Windows parity and section 20. See turn 20 report for queue
  timeline, disk before/after and new remote head.

## Turn 21 (2027-01-02)

- Compile retry policy: dispatched experimental builds and watched queue cancellations. See the
  turn 21 report for each run id, creation time and ending.
- Adaptive skills now persist in the existing knowledge store as `.skill` records tagged
  `adaptive-skill` (`Runtime/LocalAdaptiveSkillStore.swift`). The record text is versioned JSON
  with the skill, compatibility and its own revision history. Save, load, version bump and
  rollback tests reopen the store; rollback keeps the replaced version. Swift tests are not compiled.
- Perception has one frame source behind `LocalPerceptionFrameSource`:
  `LocalScreenshotPipelineFrameSource` uses the existing screenshot PNG data and
  `LocalScreenshotPipeline.frame(fromPNG:)`. The flag-gated `inspect(source:)` does no capture,
  OCR or template work while `poki.local.perception.enabled` is off. Analysis stays local and no
  new permission is requested. Tests use a fake frame source (not compiled).
- Request diagnostics now carry `perceptionMs` and `skillMs` on both platforms; the existing
  `requestLines()` output shows both. Flags remain off by default.
- Added manual Windows workflow `.github/workflows/poki-windows-core.yml` for `windows-latest`:
  runs `cargo test` for `poki-core` and `poki-cli`, builds `Poki-Portable.zip` with
  `windows/scripts/package-portable.ps1` and uploads it. Approved and Experimental workflows were
  not changed. See the turn 21 report for the real Windows run result.
- Updated extension tracker, development status and testing docs. Final queue state and disk
  numbers are in the turn 21 report.
