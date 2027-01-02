# Testing

Status words: `VERIFIED`, `IMPLEMENTED_UNVERIFIED`, `PARTIAL`, `PLANNED`,
`EXTERNAL_VALIDATION_PENDING`, `NOT_STARTED`.

Evidence ladder (never skip a rung and call it the next one):
source inspection → pure test → mocked provider/tool test → Xcode compile → simulator →
owner-signed physical iPhone → offline airplane mode → sustained regression.
A Linux pass is not a Windows test. A simulator pass is not an iPhone test.

## What ran in this batch (Linux VM, no Swift/Cargo)

| Check | Command | Result |
| --- | --- | --- |
| Structural inference source check | `python3 scripts/check-local-inference-source.py` | 33 tests, OK (exit 0) on 2027-01-02 (turn 9) |
| JSON contracts and Windows config parse check | Python `json.load` of `shared/contracts/*.json` and `windows/poki-app/**/*.json` | 10 contract files valid, exit 0 on 2027-01-02 (turn 5) |
| Rust `poki-core` unit tests | `cargo test --manifest-path windows/poki-core/Cargo.toml` | 37 passed, 0 failed (Linux only, turn 9) |
| Rust `poki-inference` unit tests | `cargo test --manifest-path windows/poki-inference/Cargo.toml` | 5 passed, 0 failed (Linux only, turn 6) |
| Rust `poki-inference` with `llama-cpp` feature flag | `cargo test --manifest-path windows/poki-inference/Cargo.toml --features llama-cpp` | 5 passed, 0 failed (Linux only, turn 5) |
| Rust `poki-cli` headless tests | `cargo test --manifest-path windows/poki-cli/Cargo.toml` | 3 passed, 0 failed (Linux only, turn 8) |
| `desktop/` workspace metadata | `cargo metadata --locked --format-version 1 --manifest-path desktop/Cargo.toml` | exit 0 (workspace untouched) |

No Swift compile, no Xcode test, no device run, no Windows run was possible here. The Rust
tests ran on Linux and are not Windows tests. The Tauri shell was not compiled because it needs
tauri crates and a real Windows build. PowerShell scripts have not been executed (no Windows
PowerShell here).

## Swift test suites (`native/ios-app/PokiTests/`)

Existing suites gated by `.github/workflows/poki-local-approved.yml` (counts must match):
- `LocalMLXChatTransportTests` (27)
- `AppRoutinePolicyTests` (7)
- `ModelUsesTests` (12)
- `InstalledAppFreshnessTests` (5)

Added in turn 1: `LocalInferenceIsolationTests` (9 pure tests: context profiles, recommended
profile, pressure guard, config inspection, CSV and text export, error taxonomy, stage order,
legacy record decoding).
Added in turn 2: `AdvancedDiagnosticsTests` (6 pure tests: comparison deltas, missing values,
bundle sections and error summary, explicit exclusions, taxonomy coverage).
Turn 3 adds 5 tests there (redaction, ZIP metadata files and scrubbed trace, ZIP structure
and CRC, all 17 diagnostics sections, isolation summary ordering) and 1 guard test in
`LocalInferenceIsolationTests` (10 tests total). `AdvancedDiagnosticsTests` now has 11 tests.
Neither suite is in the workflow filter yet. Add them to the workflow only after the active run
ends and with owner awareness, because the workflow checks suite counts.

Added in turn 4 (pure, no MLX, not in the workflow filter):
- `LocalInferenceLifecycleTests` (10 tests) with a thread-safe `FakeLifecycleBackend` and
  `TestClock`: FIFO order and max concurrency 1, active cancellation drains and releases the
  slot, cancelled waiter never runs, queue depth limit, idle unload before/after the warm
  timer, no idle unload during an active request, safe model switch, failed-load recovery,
  reclamation leak reported and blocking loads until allocations return, shutdown.

Added in turn 5 (pure, no MLX, not in the workflow filter yet):
- `LocalModelManagerTests` (12 tests): catalog validation and pinned revisions, enqueue and
  revision guard, download with SHA-256 verification before install, hash mismatch, size
  mismatch, retry with partial-file Range resume, source without Range restarts from zero,
  pause/resume, FIFO queue, local directory import with catalog verification, missing marker
  or tampered file hides the model, incomplete-download cleanup, shared settings file shape.
  Uses `FakeModelFileSystem` and `FakeDownloadSource` only.
- `LocalBenchmarkLabTests` (7 tests): all seven profiles have distinct deterministic
  workloads, fixed-backend numbers are exact (load 1.5 s, prefill 30 tok/s, TTFT 0.8 s,
  generation 10 tok/s, peak/headroom memory, failure rate), failures change outcome, backend
  load/unload counts, record validation rejects negative or impossible values, history limit,
  JSON/CSV round trip and version refusal, comparison guard refuses different workloads.
- `LocalSettingsFile` is checked inside `LocalModelManagerTests` against the shared schema keys.
- No workflow suite entry was added because `poki-local-approved.yml` must not be edited while
  the approved run is active. Add these suites after the run ends.

Added in turn 6 (pure, no MLX, not in the workflow filter yet — approved run still active):
- `LocalMemoryStoreTests` (10 tests) with `InMemoryMemoryPersistence`: all 8 memory kinds persist
  and reload, relevance ranking (title 3, tags 2, body 1, importance, 30-day recency), recency
  weighting, all-term case-insensitive search, kind/tag/app/disabled filters, update and delete,
  validation, only selected enabled records enter the prompt block, export/import merge/replace
  with version guard, corrupt/future file rejection.
- `LocalPermissionTests` (9 tests): all 9 permission kinds grant/revoke/persist, untrusted
  sources cannot grant or revoke, every missing-permission refusal path, multi-permission
  refusal, consequential-action forced confirmation, declined/expired/mismatched/reused
  confirmation refusals, revoke or global disable after confirmation, untrusted model text
  cannot grant or skip confirmation, corrupt/future permission file fails to load.
- The Tauri shell screens and the `poki-cli` table output are checked by source structure only.
  They were not compiled or run on Windows.

Added in turn 7 (pure, no MLX, not in the workflow filter yet — approved run still active):
- `LocalIntegrationTests` (9 tests): integration flags default OFF and toggle; memory instructions
  unchanged when flag OFF; only selected enabled records appended when flag ON; tool gate allows
  all when flag OFF; missing-permission and revocation refusals when flag ON; consequential
  action `needs_confirmation` refusal; model-list bridge matches the real `BacktapeModel.choices`
  revisions, sizes and files; classifier covers all 7 categories deterministically; persistent
  local-only gate blocks cloud providers with a clear message and keeps local work.
- `LocalVisionPipelineTests` (9 tests) with a `FakeOCRAdapter` and fake frames: invalid frame /
  region, normalise bounds, scale never upscales, normalised crop and clamp, ROI union and
  padding, frame comparison ratio and bounding box, OCR adapter shape and Apple Vision
  `NotAvailable` off Apple, coordinate mapping fit/fill and clamp, accessibility -> OCR -> vision
  order, OCR failure keeps empty without vision substitution.

Added in turn 8 (pure, not in the workflow filter yet — approved run still active):
- `LocalConfirmationTests` (6 tests): summary shows exactly what would run and why; approve path
  records an approval and is single-use; refuse path never runs and cannot be approved later;
  timeout path turns a late approval into `timed_out` and expires pending actions; no-answer
  dismiss never runs; flags OFF keep the old gate behaviour and create no prompt.
- `LocalTaskManagerTests` (8 tests): lifecycle states active/queued/paused/completed/failed/
  cancelled; pause and resume revalidate the checkpoint; checkpoints survive a reload into a new
  manager and a stale checkpoint pauses the task; revalidation rejects wrong task, future time
  and unsupported version; repeat rule start, stop, max runs, completion condition, cooldown and
  max duration; failure threshold pauses the routine; fake background policy `allowed = false`
  skips routines and records the reason; routine tick starts a due queued routine.
- `LocalSpeechTests` (5 tests): push-to-talk press/release/partial/final, cancel in listening
  and processing, late result after cancel ignored, restart after cancel and after failure;
  whisper adapter reports `NotAvailable` with the flag off and when the engine is not linked;
  injected fake engine checks model size, language and cancel; text-to-speech reports
  `needsNetwork`, refuses when only a network voice exists and network is not allowed, and
  `NotAvailable` without voices.
- PowerShell `smoke.ps1` and stamped `package-portable.ps1` are checked by source structure only.
  They were not run on Windows.
- `LocalValidationLabTests` (16 tests): deterministic arithmetic/instruction/structured checks
  pass under the extended profile, wrong answers fail by category, profile check counts,
  JSON Schema subset validation, one regression test per mock tool case (8) plus extra
  harness negatives, compatibility level ordering, record consistency and Codable round trip.

Other checks documented by upstream: `npm test` (root Node tests), `cargo test` for `desktop/`
and `native/launcher/`, `swift test --package-path native/ios/PokiCore`.

## Physical iPhone test plan (open)

Use the isolation report first to find the first failing stage. Then run the prompts in
`ios-development.md`, then tool-call and automation tests with on-screen verification.
Record model, revision, build, headroom, thermal state and outcome for every run.
Never start unattended stress or sustained thermal tests.

## Failure fixtures to keep using

Missing or corrupt model files, stale completion marker, invalid config, unknown tool, invalid
arguments, malformed JSON, interrupted generation, cancellation, memory pressure,
owner denial, unavailable acceleration. Pure fixtures exist for model audit, schema validation,
routing, and now config parsing and pressure guard.


Added in turn 9 (pure, not compiled — run `53307500849` is still queued with no runner):
- `LocalAgentPromptTests` (9 tests): fresh launch compact prompt and minimal tool set; launch in an
  existing chat compacts old history; discovery then launch stages; big app inventory and skill
  library dropped; long history with oversized schema rebuilds within budget; impossible budget
  fails with a specific diagnostic naming the largest part and no identical retry; dynamic
  selection keeps original schemas and never invents tools; structured call validation, permission
  refusal and local-only routing stay intact; old lightweight chat path unchanged.
- `LocalContextCapacityTests` (7 tests): Automatic is the default and all settings round-trip;
  automatic picks the largest safe capacity and splits total capacity, max input and reserved
  output; safe expansion for oversized requests and refusal to grow past the safe limit; learned
  hardware record skips failed capacities and remembers good ones; every manual setting plus
  model/backend ceilings; benchmark records memory, prefill, speed, heat and stability; manager
  bridge supports automatic and manual.
- Rust `hardware` (5 tests) and `supervision` (4 tests) on Linux only: CUDA/Vulkan/CPU fallback
  recommendation, driver/VRAM/RAM rules, explicit unavailable probe, auto/hidden/single-instance
  helper, restart backoff and limit, background-mode exit rule.
- PowerShell `package-installer.ps1` is checked by source structure only; never run on Windows.


## Turn 10: math engine, routing, internal math tool and benchmark

- Shared vectors: `shared/contracts/math-vectors.json` (44 cases) cover the owner's four cases
  (`14 x 93` -> 1302; `What is 14 multiplied by 93?` -> 1302; `/chat 14 x 93?` -> 1302; bare `14 x 93`
  with and without question mark), arithmetic, fractions, percentages, powers, roots (exact and
  rounded), unit and temperature conversion, linear equations, and every plain error.
- Rust on Linux: `cargo test --manifest-path windows/poki-core/Cargo.toml` runs `math_engine` tests
  that load the shared vectors from disk and check route/answer agreement, plus the owner-case and
  automation routing test. `cargo test --manifest-path windows/poki-cli/Cargo.toml` covers the CLI
  `math` command (verify with `cargo run --manifest-path windows/poki-cli/Cargo.toml -- math "14 x 93?"`).
- Swift tests (not compiled here): `LocalMathTests.swift` (10 tests) load the same shared vectors,
  cover the owner's four cases, fresh-chat and existing-chat routing, unit conversion, percentage,
  money sums without drift, plain errors, independent check flags, "open Calculator" automation,
  math tool size and prompt injection, builder exposure, and raw vs tool-assisted benchmark
  separation. The fresh-chat test also checks in `ChatModel.swift` source that the math route
  comes before the plain-chat prompt. Swift is `IMPLEMENTED_UNVERIFIED` until the approved
  workflow compiles and runs it.
- `python3 scripts/check-local-inference-source.py` has 34 structural tests, including the turn-10
  check for engine, router, ChatModel order, transport interception, builder schema, shared
  vectors, Rust engine/CLI, Swift test names and docs.


## Turn 11: cloud diagnostics and first-token timing

- `CloudRequestDiagnosticsTests` (6 tests, Swift, not compiled here): report keeps provider,
  requested model, provider-reported served model, reasoning setting and usage figures; missing
  served model falls back to requested model; missing usage says "not reported"; SSE parser reads
  only completed metadata and never reply text; local-only mode refuses every cloud provider; fast
  no-thinking models report `none`, reasoning models default to `low`, off reports `off`.
- `LocalInferenceTimingsTests` (5 tests, Swift, not compiled here): all 16 required stages exist;
  prefill (17.69 s fixture) is reported separately from weight loading; missing marks report n/a;
  cold vs warm report includes both timelines and deltas; flag defaults off.
- `python3 scripts/check-local-inference-source.py` has 35 structural tests, including turn 11
  checks for audit doc, diagnostics wiring, timing marks, flag default, tests and docs.
- Cloud audit sources and quotes are in `docs/cloud-models-audit.md` (accessed 2027-01-02).


## Turn 12 latency tests

- Swift unit test class `LocalLatencyPolicyTests` in `native/ios-app/PokiTests/LocalLatencyPolicyTests.swift`
  covers residency rules, fake-clock idle unload, KV prefix fallback, template cache keying, warmup
  flag off/on, and the cold/warm/warm2 benchmark text. Not compiled on Linux; run it in the approved
  iPhone CI workflow once that run is updated.
- Structural check: `python3 scripts/check-local-inference-source.py` includes
  `test_turn12_latency_policy`.
- Rust/Python suites are unchanged by turn 12; still run `cargo test --manifest-path
  windows/poki-core/Cargo.toml`, `cargo test --manifest-path windows/poki-cli/Cargo.toml` and the
  source check above.


## Turn 13 local UI and Windows math tests

- Swift unit test class `LocalAIWiringTests` in `native/ios-app/PokiTests/LocalAIWiringTests.swift`
  covers default-off UI flags, flag list rows, settings status/device-only line, approval
  confirmation fields, separate engine/model math blocks and diagnostics line builders.
  Foundation only, no UIKit; not compiled on Linux.
- Rust: `cargo test --manifest-path windows/poki-core/Cargo.toml` (39) and
  `cargo test --manifest-path windows/poki-cli/Cargo.toml` (4, including
  `math_command_prints_1302_with_check_in_ios_words`).
- Manual Linux check: `cargo run --manifest-path windows/poki-cli/Cargo.toml -- math "14 x 93?"`
  prints `1302`, working, `Checked: yes` and the Source line. This is Linux CLI evidence only, not
  Windows and not Tauri UI evidence.
- Structural check: `python3 scripts/check-local-inference-source.py` includes
  `test_turn13_ui_windows_math_and_llama_plan`.


## Turn 14 knowledge tests

- Swift unit test class `LocalKnowledgeTests` in `native/ios-app/PokiTests/LocalKnowledgeTests.swift`
  covers kind separation, profiles, promotion, export/import round trip, selections, encryption,
  corrupt archives, checksums, secret refusal, schema migration, backups and rollback. Foundation
  only, no UIKit; not compiled on Linux.
- `LocalMemoryStoreTests` kept and updated to the new schema version and 18 kinds.
- Structural check: `python3 scripts/check-local-inference-source.py` includes
  `test_turn14_knowledge_subsystem`.

## Turn 15 checks

- Compile proof: `.github/workflows/poki-compile-check.yml`, manual dispatch on `local-debug`.
  Command: `xcodebuild build-for-testing -project native/ios-app/Poki.xcodeproj -scheme Poki -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath build/compile-check -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO`.
  This runs on the macOS runner only; a queued run proves nothing.
- Source checks: `python3 scripts/check-local-inference-source.py` (includes turn 15 checks).
- Rust: `cargo test --manifest-path windows/poki-core/Cargo.toml -q` and
  `cargo test --manifest-path windows/poki-cli/Cargo.toml -q` (Linux only, not Windows proof).
- `LocalModelCatalogRoutingTests.swift` must run on Xcode or iPhone; not yet run.

## Turn 16 checks

- Added Swift tests (not compiled): `LocalDecisionEngineTests`, `LocalPerceptionTests`,
  `LocalAdaptiveSkillsTests`. They cover zero model calls with a verified skill, ordered model
  fallback, cloud refusal, Chinese loading OCR, fake template match, fingerprint, region changes,
  unchanged-frame skip, schedule, parameter substitution, precondition refusal, macro screen
  check, failed verification, recovery, success rate update and no single-success promotion.
- Linux source check: `python3 scripts/check-local-inference-source.py`.
- Existing math, routing, knowledge and latency Swift tests were not changed; their source
  markers still pass the structural check. They still need Xcode to run.

## Turn 17 checks

- Collision rule: `python3 scripts/check-local-inference-source.py` includes
  `test_no_custom_swift_type_collides_with_upstream_type`. It lists explicit upstream owners
  (`ModelCatalog`, `MemoryKind`, `MemorySource`, `MemoryItem`, `ModelProvider`,
  `ChatModelChoice`, `TaskRecord`, `ChatModel`, `VoiceDirect`, `BacktapeModel`, `ModelKeys`,
  `PokiStorage`) and rejects custom declarations of generic names (`Diagnostics`,
  `LocalContext`, `ModelInfo`, `ContextProfile`, `Permission`). It also fails on any duplicate
  non-private top-level Swift type name across files in the app target.
- Experimental build workflow: `.github/workflows/poki-experimental.yml`, manual dispatch only.
  It runs dependency prep, pinned toolchain, project generation, compile, package and upload of
  `Poki-experimental-<shortsha>.ipa`. It has no test steps. A queued or failed run is not proof.
- Swift tests remain uncompiled until a macOS runner finishes.

## Turn 18 checks

- Added Swift tests (not compiled): `LocalLearningTests` and `LocalBenchmarkHarnessTests`.
  Learning tests use fake runs for field capture, promotion thresholds, faster-but-less-reliable
  losing, versioning, backup alternative and rollback. Benchmark tests use a fake runner for
  generic classification, metrics, category splits, build comparison, standard comparisons,
  time-limit failure, archive reload/future-schema refusal and default-off flags.
- Linux source check: `python3 scripts/check-local-inference-source.py` includes
  `test_turn18_learning_benchmark_and_methodology`. It also checks the new source and tests have
  no DragonSanGuo or app-specific knowledge.
- Queue check: compile run `53317372911` ended `completed / failure` with job `cancelled` and no
  steps; experimental `53319024550` and Pre-alpha `53318979531` stayed queued. A queued or
  cancelled run is not compile proof.

## Turn 19 checks

- Added Swift tests (not compiled): `LocalOperatingModeTests` checks default Automatic, flag
  default off, all 12 mode mappings, Custom overrides, and Local Only refusal with a plain
  message for every cloud path tried.
- Added two tests in `LocalKnowledgeTests`: export from Experimental cannot import silently into
  a Production-active store (`profileMismatch`, nothing changes); explicit opt-in keeps the
  record in Experimental; unknown profile metadata is rejected. Promotion keeps a
  `KnowledgeRecordRevision` Experimental entry through edits and export/import.
- Linux source check: `python3 scripts/check-local-inference-source.py` includes
  `test_turn19_operating_modes_and_knowledge_portability`.
- Rust checks on Linux: `cargo test --manifest-path windows/poki-core/Cargo.toml -q` and
  `cargo test --manifest-path windows/poki-cli/Cargo.toml -q`. These are not Windows or iOS proof.

## Turn 20 Windows parity and request diagnostics

- Rust tests: `cargo test --manifest-path windows/poki-core/Cargo.toml` covers JSON round trip,
  knowledge store round trip/migration/refusal/search/promotion/revisions, archive round trip,
  corrupt archive, bad checksum, profile mismatch, all 12 modes, Local Only gate and the
  default-off structured request record with four model fields.
- CLI tests: `cargo test --manifest-path windows/poki-cli/Cargo.toml` covers `knowledge add`,
  `list`, `export`, `import`, repeat import, profile mismatch refusal, `mode show` and
  `mode set local-only`.
- Swift tests: `LocalRequestDiagnosticsTests.swift` covers default-off flag, recording through
  the existing `LocalRequestDiagnosticsStore`, all record fields, four separate model fields,
  no raw user text field and `requestLines()`. Not compiled on Linux.
- Structural check: `python3 scripts/check-local-inference-source.py` includes
  `test_turn20_windows_parity_and_request_diagnostics`.
- Linux test passes are not Windows or iOS evidence.

## Turn 21 skill persistence, perception frame source, timing and Windows workflow

- Swift tests added (not compiled on Linux): `LocalAdaptiveSkillsTests.testAdaptiveSkillSaveLoadVersionBumpAndRollbackSurviveRestart`,
  `LocalPerceptionTests.testFrameSourceIsFlagGatedAndFakeSourceFeedsPerception`,
  `LocalPerceptionTests.testScreenshotFrameSourceUsesPipelineAndRefusesBadImage`, and the
  `skillMs` / `perceptionMs` timing checks in `LocalRequestDiagnosticsTests`.
- Rust tests: `cargo test --manifest-path windows/poki-core/Cargo.toml` includes `skillMs` and
  `perceptionMs` in the structured request diagnostics test.
- CLI tests: `cargo test --manifest-path windows/poki-cli/Cargo.toml`.
- Structural check: `python3 scripts/check-local-inference-source.py` includes
  `test_turn21_skill_persistence_perception_source_and_windows_workflow`.
- Windows workflow: `.github/workflows/poki-windows-core.yml` runs real `windows-latest` tests,
  packages `Poki-Portable.zip` and uploads it. Its result is reported in the turn 21 report, not
  assumed from Linux.

## Turn 22 GPT-6.2 Sol Instant research, routing audit, cloud diagnostics and icon

- Research doc: `docs/cloud-gpt62-instant-research.md` records only official-source facts and
  third-party notes: official open-source token-sharing route, model catalog rules, Responses
  unsupported fields, no Instant model id/effort, usage limits and error codes.
- Audit and controlled matrix: `docs/cloud-inference-routing-audit.md` contains file/line evidence
  and ten tests all marked `NOT_RUN_PENDING_OWNER_APPROVAL`. No cloud request was made.
- Swift tests added (not compiled on Linux) in `CloudRequestDiagnosticsTests.swift`:
  `testReportSeparatesVerifiedServerFieldsFromInferredFieldsAndNeverClaimsUnmetered`,
  `testMissingServerFieldsAreMarkedInferredAndFallbackModelIsNotVerified`,
  `testSubscriptionErrorGuidanceCoversAllDocumentedCodesWithoutBillingSwitch`,
  `testCloudDiagnosticsLogStoresOnlyMetadataAndIgnoresReplyText`. They check verified vs
  inferred fields, no Instant/unlimited/unmetered claim, error guidance and metadata-only log.
- Dedicated views added: `Debug/CloudInferenceDiagnosticsView.swift`, linked from
  `Debug/AdvancedDiagnosticsView.swift`.
- Rust tests: `cargo test --manifest-path windows/poki-core/Cargo.toml -q` includes
  `cloud_diagnostics` tests for honest Windows status, verified vs inferred JSON and error
  guidance. `cargo test --manifest-path windows/poki-cli/Cargo.toml -q` includes
  `cloud_diagnostics_is_honest_about_no_windows_cloud_client`.
- Structural check: `python3 scripts/check-local-inference-source.py` includes
  `test_turn22_cloud_instant_research_audit_diagnostics_and_icon`. It also checks the real
  Windows icon file exists and is a valid ICO header.
- Windows icon: `windows/poki-app/src-tauri/icons/icon.ico` is generated from the existing
  `native/ios-app/Poki/Chat/PokiFace.png` asset (256x256). The Windows workflow is dispatched
  once for this turn; its actual result is in the turn 22 report.
