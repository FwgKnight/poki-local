# Master Roadmap Extension tracker (Batch 1)

Status words: `IMPLEMENTED_UNVERIFIED` = source written and structural checks pass, Swift not
compiled on Linux and not run on iPhone; `PARTIAL_UNVERIFIED` = source present, needs the
described runtime or platform proof; `PLANNED` = not built yet.

## Section 2: Hugging Face model manager and catalog (source only)

Status words are defined at the top. Work is wired into the existing `LocalModelManager`; no second model manager was added.

| Item | Status | Notes |
|---|---|---|
| Catalog record from Hugging Face source with pinned repository and revision | PARTIAL_UNVERIFIED | Existing `LocalModelCatalogEntry` with source and pinned revision; no live Hugging Face fetch added |
| License, size, context and file list fields | IMPLEMENTED_UNVERIFIED | Existing fields plus validation |
| Capability fields (chat, tool calling, vision, math, structured output) | IMPLEMENTED_UNVERIFIED | `ModelCapabilityFlags`; nil means unknown and fails a required filter |
| Memory estimate fields (weights, KV per token, overhead, safety margin) | IMPLEMENTED_UNVERIFIED | `ModelMemoryEstimate`; returns nil when KV is unknown, never guesses |
| Filters by format, quantization, size, context, capability, compatibility, role, memory | IMPLEMENTED_UNVERIFIED | `LocalModelCatalogFilter` and `LocalModelCatalogRecord.filtered(by:)` |
| Theoretical vs verified compatibility kept apart | IMPLEMENTED_UNVERIFIED | `ModelEvidenceLevel`; `tested_on_device` and `verified_on_device` require measured evidence |
| Catalog schema updated | IMPLEMENTED_UNVERIFIED | `shared/contracts/model-catalog.schema.json` optional fields |
| New tests | IMPLEMENTED_UNVERIFIED | `LocalModelCatalogRoutingTests.swift` (not compiled) |
| Live Hugging Face download and real iPhone proof | PLANNED | Needs network policy approval and a compile/device run |

## Section 3: Model routing (source only)

| Item | Status | Notes |
|---|---|---|
| Deterministic route by role from catalog | IMPLEMENTED_UNVERIFIED | `LocalModelCatalogRecord.routingOrder(for:filter:contextTokens:)` |
| Order verified evidence first, then compatibility, then smaller size, then id | IMPLEMENTED_UNVERIFIED | Pure sort rule |
| Required capability filter | IMPLEMENTED_UNVERIFIED | Unknown capability is treated as not supported |
| Memory limit filter uses known estimate only | IMPLEMENTED_UNVERIFIED | Unknown KV does not pass a memory cap |
| Manager exposes filtered catalog, recommendation and evidence | IMPLEMENTED_UNVERIFIED | `LocalModelManager.catalogEntries`, `recommendedModel`, `compatibilityEvidence`, `hasVerifiedCompatibility` |
| No cloud fallback when no local model matches | IMPLEMENTED_UNVERIFIED | Returns nil; does not call a cloud model |
| Default chat path unchanged | IMPLEMENTED_UNVERIFIED | New methods are additive; existing download and chat path not changed |
| Real iPhone compile and route test | PLANNED | Needs compile-check run and device |

## Section 4: Operating modes (source only)

Flag `poki.local.operating.modes.enabled` is default off. One stored mode value defaults to
Automatic. Source only, `IMPLEMENTED_UNVERIFIED`; no screen work and no working chat path change.

| Mode | Cloud allowed | Model preference | Context ceiling | Learning | Benchmark | Deterministic first | Verification | Status |
|---|---|---|---|---|---|---|---|---|
| Automatic | yes | balanced | 4096 | off | off | off | standard | IMPLEMENTED_UNVERIFIED |
| Local Only | no | local first | 4096 | off | off | on | standard | IMPLEMENTED_UNVERIFIED |
| Hybrid | yes | local first | 4096 | off | off | off | standard | IMPLEMENTED_UNVERIFIED |
| Cloud Preferred | yes | cloud first | 4096 | off | off | off | standard | IMPLEMENTED_UNVERIFIED |
| Maximum Speed | yes | fastest | 2048 | off | off | off | low | IMPLEMENTED_UNVERIFIED |
| Maximum Accuracy | yes | most accurate | 8192 | off | off | on | strict | IMPLEMENTED_UNVERIFIED |
| Battery Saver | no | smallest local | 2048 | off | off | on | standard | IMPLEMENTED_UNVERIFIED |
| Learning | yes | balanced | 4096 | on | off | off | standard | IMPLEMENTED_UNVERIFIED |
| Benchmark | yes | balanced | 4096 | off | on | on | strict | IMPLEMENTED_UNVERIFIED |
| Experimental | no | local first | 4096 | on | on | off | standard | IMPLEMENTED_UNVERIFIED |
| Clean Slate | no | local first | 2048 | off | off | on | standard | IMPLEMENTED_UNVERIFIED |
| Custom | from overrides | from overrides | from overrides | from overrides | from overrides | from overrides | from overrides | IMPLEMENTED_UNVERIFIED |

- `LocalOperatingModePolicy` maps each mode to every controlled setting.
- Local Only uses one cloud gate for every cloud path and returns a plain message: the cloud path was refused and nothing was sent.
- Tests: `LocalOperatingModeTests.swift` (not compiled).

## Windows parity (turn 20, Rust core on Linux tests; NOT Windows proof)

All items are `IMPLEMENTED_UNVERIFIED` on Windows. Rust unit tests run on Linux only; no
Windows runtime test and no Windows UI build.

| Item | Status | Notes |
|---|---|---|
| Knowledge store in Rust: 18 kinds, profile, tags, timestamps, importance, schema version, search and filters, versioned JSON in app data folder | IMPLEMENTED_UNVERIFIED | `windows/poki-core/src/knowledge.rs`, `paths.knowledge_file`; migrates older files, refuses newer schemas, never drops records; Linux tests pass |
| Knowledge export/import in Rust: same ZIP shape, manifest, counts, checksums, cross-profile refusal | IMPLEMENTED_UNVERIFIED | `windows/poki-core/src/knowledge_archive.rs`; `Poki-Knowledge-Backup.zip` stored ZIP; Linux tests for round trip, corrupt archive, bad checksum and profile mismatch |
| Operating modes in Rust: 12 modes and Local Only cloud gate matching iOS | IMPLEMENTED_UNVERIFIED | `windows/poki-core/src/modes.rs`; Linux tests for each mode and Local Only refusal |
| `poki-cli` commands: `knowledge add/list/use-profile/export/import`, `mode set/show` | IMPLEMENTED_UNVERIFIED | Plain output tested on Linux; not run on Windows |
| Windows core workflow: manual dispatch on `windows-latest`, `cargo test` for core and CLI, `package-portable.ps1`, upload `Poki-Portable.zip` | IMPLEMENTED_UNVERIFIED | Turn 21: `.github/workflows/poki-windows-core.yml`; free hosted runner only, no custom timeout; result recorded in turn 21 report |
| Real Windows PC run of new commands | PLANNED | Cloud `windows-latest` run is separate from the owner's PC; check the turn 21 report for the actual result |

## Section 20: Request diagnostics (source only, both platforms)

Flag `poki.local.requestDiagnostics.enabled` is default off on iOS; Rust request diagnostics flag is
off by default. Source only, `IMPLEMENTED_UNVERIFIED`.

| Item | Status | Notes |
|---|---|---|
| One structured record per request in the existing diagnostics type | IMPLEMENTED_UNVERIFIED | Extended `LocalRequestDiagnosticsStore` (`LocalRequestDiagnosticsRecord`) and Rust `FileDiagnosticsSink` (`RequestDiagnosticsRecord`); no second diagnostics system |
| Holds mode, model, backend, why chosen, app/screen state, memory ids, skill/confidence, path, local/cloud, escalation, context, tool calls/validated arguments, verification, recoveries, timings, memory/heat, final outcome | IMPLEMENTED_UNVERIFIED | Both platforms; tool call stores name, validated flag and argument keys only |
| Four separate fields: model suggestion, attempted, confirmed, verified | IMPLEMENTED_UNVERIFIED | `modelSuggestion`, `modelAttempted`, `modelConfirmed`, `modelVerified` on both platforms |
| No raw user text by default | IMPLEMENTED_UNVERIFIED | No raw user text field in either record; tests check serialized output has no user text field; flag off records nothing |
| UI reads the record | IMPLEMENTED_UNVERIFIED | Existing `AdvancedDiagnosticsView` adds a "Structured request record" disclosure in "Local AI request" |
| Skill and perception timing in the record | IMPLEMENTED_UNVERIFIED | Turn 21: `perceptionMs` and `skillMs` on both `LocalRequestTimingDiagnostics` and Rust `RequestTimingDiagnostics`; shown in `requestLines()`; not compiled |
| Real device/Windows proof | PLANNED | Needs Xcode compile and Windows run |

## Section 6: Persistent knowledge store

| Item | Status | Notes |
|---|---|---|
| Versioned store with 18 kinds kept apart, record schema, ids, profile, tags, times, importance | IMPLEMENTED_UNVERIFIED | `LocalMemoryStore` schema 2; extends the existing store, no second system |
| Search by text and by filter (kind, tag, app, profile) | IMPLEMENTED_UNVERIFIED | `MemoryQuery` text/kind/tag/app/profile |
| Store readable when model changes; new app build keeps it | IMPLEMENTED_UNVERIFIED | same persistence key; tested with reopen |
| Production, Experimental, Clean Slate and user-made profiles CRUD | IMPLEMENTED_UNVERIFIED | create, copy, rename, export/import via archive, delete |
| Experiments cannot write Production | IMPLEMENTED_UNVERIFIED | `writeIntoProductionRefused` guard |
| Promotion from Experimental to Production after a check | IMPLEMENTED_UNVERIFIED | `promote(recordID:check:)`; appends a revision to the record's own history |
| Keeps its own version history after promotion and export/import | IMPLEMENTED_UNVERIFIED | `KnowledgeRecordRevision` history keeps the Experimental entry across promotion, edits and archive round trip; tests only in `LocalKnowledgeTests.swift` |
| Clean Slate runs with no learned knowledge, deletes nothing | IMPLEMENTED_UNVERIFIED | `selectForPrompt` returns empty block |

## Section 7: Export and import

| Item | Status | Notes |
|---|---|---|
| `Poki-Knowledge-Backup.zip` with manifest, counts, per-file and whole-archive checksum | IMPLEMENTED_UNVERIFIED | stored ZIP, real CRC32, `LocalKnowledgeArchive` |
| Export all, kind, profile, app profile, macros, strategies, datasets, model configs, benchmarks | IMPLEMENTED_UNVERIFIED | `KnowledgeExportSelection` |
| Import whole/part, merge or replace, restore named checkpoint | IMPLEMENTED_UNVERIFIED | `restore` and backup manager |
| Optional passphrase encryption with real KDF | IMPLEMENTED_UNVERIFIED | PBKDF2-HMAC-SHA256 120,000 + AES-256-GCM |
| Refuse tokens, passwords, cookies, certificates, signing data on export/import | IMPLEMENTED_UNVERIFIED | `KnowledgeSecretScanner` |
| Validate imported archive before use; reject corrupt/checksum/schema problems | IMPLEMENTED_UNVERIFIED | `inspect` runs before any write |
| Imported skill grants no permission and runs nothing until owner approves | IMPLEMENTED_UNVERIFIED | imported skill/macro `approvedForUse=false`; `approveRecord` |
| Export from one profile cannot silently land in another on import | IMPLEMENTED_UNVERIFIED | manifest records `sourceProfile`; import refuses a profile mismatch with `profileMismatch` unless explicit opt-in; unknown record profile is rejected, not repaired to Production |
| iOS export through Files document picker so file survives app delete | IMPLEMENTED_UNVERIFIED | `LocalKnowledgeBackupView` `.fileExporter` / `.fileImporter`, flag default off |

## Section 8: Backups and migration

| Item | Status | Notes |
|---|---|---|
| Automatic local backups on a schedule | IMPLEMENTED_UNVERIFIED | `LocalKnowledgeBackupManager.automaticBackupIfDue`, default 24 h |
| Backup before each upgrade | IMPLEMENTED_UNVERIFIED | `backupBeforeUpgrade` |
| Named manual checkpoints, retention count, rollback | IMPLEMENTED_UNVERIFIED | default retention 10; named checkpoints kept; `rollback` |
| Migration for older schema versions without silent data loss | IMPLEMENTED_UNVERIFIED | store v1 to v2 and archive schema 1 record migration |
| Cross-platform transfer; platform-specific skills marked | IMPLEMENTED_UNVERIFIED | `platform` field kept; `ios`/`windows`/`android`/`any` |

## Section 9: Tests

| Item | Status | Notes |
|---|---|---|
| Export/import round trip | IMPLEMENTED_UNVERIFIED | `LocalKnowledgeTests.testExportImportRoundTrip...` |
| Corrupt archive and bad checksum rejection | IMPLEMENTED_UNVERIFIED | `testCorruptArchiveAndBadChecksumRejected` |
| Duplicate merge, selective restore | IMPLEMENTED_UNVERIFIED | `testSelectiveExportAndRestoreAndDuplicateMergeAndReplace` |
| Schema migration | IMPLEMENTED_UNVERIFIED | `testSchemaMigrationKeepsOldRecordsAndRejectsUnknownFuture` |
| Profile isolation and promotion rules | IMPLEMENTED_UNVERIFIED | `testProfilesCRUDIsolationExperimentalAndCleanSlate`, `testPromotionRules...` |
| Restored backup does not bring back old permissions | IMPLEMENTED_UNVERIFIED | restored skill/macro unapproved until owner approval |
| Secrets refused | IMPLEMENTED_UNVERIFIED | `testSecretsRefusedOnExportAndImportWithoutLeakingValues` |
| Cross-platform metadata kept | IMPLEMENTED_UNVERIFIED | platform assertions in round-trip test |
| Encryption, schedule/checkpoint/retention/rollback | IMPLEMENTED_UNVERIFIED | `testPassphraseEncryption...`, `testBackupsSchedule...` |
| Portability tests for profile mismatch and promoted history | IMPLEMENTED_UNVERIFIED | `testExportTakenInOneProfileCannotSilentlyLandInAnotherOnImport`, `testPromotedExperimentKeepsItsOwnVersionHistoryAcrossExportAndImport`; not compiled |
| Real iPhone compile and run | PLANNED | blocked by queued macOS runs; no Xcode on Linux |

## Section 10: Hierarchical decision engine (source only)

Flag `poki.local.decision.engine.enabled` is default off. Source only, `IMPLEMENTED_UNVERIFIED`.

| Item | Status | Notes |
|---|---|---|
| Ordered steps: read app state, recognize screen, app knowledge, verified skill, routine, verify, light local model, strong local model, cloud if allowed and worth it, record outcome | IMPLEMENTED_UNVERIFIED | `LocalDecisionEngine.decide`; each step adds `DecisionStepEvidence` with level, duration and evidence |
| Verified skill or routine skips all model calls | IMPLEMENTED_UNVERIFIED | Test proves zero local and cloud model calls when a verified routine succeeds |
| Unverified skill does not run | IMPLEMENTED_UNVERIFIED | Only `verified == true` matches run; otherwise falls through to local model |
| Cloud only when mode allows it and it is worth it | IMPLEMENTED_UNVERIFIED | `DecisionMode.localOnly` and `localWithCloudFallback`; separate skip reason |
| Outcome recorded | IMPLEMENTED_UNVERIFIED | `recordOutcome` called once per decision with evidence |
| Fake state, fake skills and fake model tests | IMPLEMENTED_UNVERIFIED | `LocalDecisionEngineTests.swift` (not compiled) |
| Real iPhone compile and default-path integration | PLANNED | Not wired to the working chat path; needs compile proof |

## Section 11: Local perception (source only)

Flag `poki.local.perception.enabled` is default off. Source only, `IMPLEMENTED_UNVERIFIED`.

| Item | Status | Notes |
|---|---|---|
| OCR adapter protocol, Apple Vision implementation with Chinese, NotAvailable fallback | IMPLEMENTED_UNVERIFIED | Existing `OCRAdapter` and `AppleVisionOCRAdapter` now request `zh-Hans`, `zh-Hant`, `en-US`; `NotAvailableOCRAdapter` throws `.notAvailable` |
| Template and icon matching on a small knowledge library | IMPLEMENTED_UNVERIFIED | `LocalTemplateMatcher` full-frame scan; `PerceptionKnowledgeLibrary` with size and count bounds |
| Screen fingerprint from a cropped region hash | IMPLEMENTED_UNVERIFIED | `ScreenFingerprintHasher` SHA-256 over cropped grayscale bytes only |
| Region comparison reports changed areas | IMPLEMENTED_UNVERIFIED | `LocalRegionComparer.compare` returns changed flag, ratio and bounding box per named region |
| UI state classes normal, loading, dialog, interrupted, unknown | IMPLEMENTED_UNVERIFIED | `LocalUIStateClass` and `LocalPerceptionUIState.classify`; Chinese sample loading text covered |
| Skip work on unchanged frames | IMPLEMENTED_UNVERIFIED | `LocalPerceptionGate.shouldProcess`; service test proves OCR runs once |
| Event-driven plus configurable periodic check | IMPLEMENTED_UNVERIFIED | `LocalPerceptionSchedule.shouldCheck(event:now:)`; periodic interval 0 disables |
| No fixed coordinates across devices or app versions | IMPLEMENTED_UNVERIFIED | Normalized regions and full-frame template scan; compatibility note on templates |
| Fake image and fake OCR tests including Chinese and loading screen | IMPLEMENTED_UNVERIFIED | `LocalPerceptionTests.swift` (not compiled) |
| One real frame source behind a protocol, existing screenshot pipeline implementation, fake for tests, default-off flag, no new permissions | IMPLEMENTED_UNVERIFIED | Turn 21: `LocalPerceptionFrameSource`, `LocalScreenshotPipelineFrameSource` using `LocalScreenshotPipeline.frame(fromPNG:)`, flag-gated `inspect(source:)`; fake source and flag-off test in `LocalPerceptionTests.swift` (not compiled) |
| Real iPhone Vision Chinese OCR and device frames | PLANNED | Needs iPhone and compile run |

## Section 12: Adaptive skills (source only)

Flag `poki.local.adaptive.skills.enabled` is default off. Source only, `IMPLEMENTED_UNVERIFIED`.

| Item | Status | Notes |
|---|---|---|
| Versioned skill record with preconditions, app and screen state, typed parameters, expected outcome, alternate paths, verification, recovery, known failures, confidence, history, timing, compatibility | IMPLEMENTED_UNVERIFIED | `AdaptiveSkill` schema 1, `AdaptiveSkillStats`, `AdaptiveSkillHistoryEntry` |
| Parameterized skills such as find general by name | IMPLEMENTED_UNVERIFIED | `{{name}}` substitution and typed parameter checks |
| Recorded macros as skill parts with screen check before run | IMPLEMENTED_UNVERIFIED | Macro step needs screen check; refusal happens before macro runner call |
| Refuse to run when precondition or verification cannot be satisfied, with reason | IMPLEMENTED_UNVERIFIED | `AdaptiveSkillError.preconditionRefused`, `macroScreenCheckRefused`, `verificationFailed` |
| Alternate paths and recovery path | IMPLEMENTED_UNVERIFIED | Alternate condition hook; recovery steps run after primary error or failed verification |
| Success history and success rate update | IMPLEMENTED_UNVERIFIED | `recordOutcome` updates attempts, successes, failures, rate, timing, confidence and history |
| No promotion from a single success | IMPLEMENTED_UNVERIFIED | `AdaptiveSkillPromotionRule` needs at least 3 attempts, 0.8 success rate, 2 consecutive successes |
| Tests: substitution, refusal, failed verification, recovery, repeated success rate, no single-success promotion | IMPLEMENTED_UNVERIFIED | `LocalAdaptiveSkillsTests.swift` (not compiled) |
| Persist adaptive skills in the knowledge store as their own `.skill` kind with version, history and compatibility; save, load, version bump and rollback tests | IMPLEMENTED_UNVERIFIED | Turn 21: `LocalAdaptiveSkillStore.swift` stores versioned `AdaptiveSkillStoredPayload` in `LocalMemoryStore` `.skill` records tagged `adaptive-skill`; tests reopen the store, bump 3 to 4, roll back 4 to 3 and keep one record; Swift not compiled |
| Real iPhone execution and permission integration | PLANNED | Existing permission gate and compile run required |

## Section 13: Learning and optimisation (source only)

Flag `poki.local.learning.enabled` is default off. Source only, `IMPLEMENTED_UNVERIFIED`.

| Item | Status | Notes |
|---|---|---|
| Record each finished task with outcome, time, actions, wasted actions, wrong turns, recovery attempts, local/cloud calls, tokens, perception time, skill lookup time, resources and confidence | IMPLEMENTED_UNVERIFIED | `AdaptiveTaskRunRecord` and `AdaptiveResourceUsage`; every field is explicit input, none guessed |
| Compare strategies for the same objective on reliability, speed, cost and risk; keep a reliable alternative | IMPLEMENTED_UNVERIFIED | `StrategyComparison`, `StrategyComparator`, `rankedComparisons`, `reliableAlternative`; reliability is the first rule |
| Promotion thresholds: at least three attempts, minimum success rate and two successes in a row | IMPLEMENTED_UNVERIFIED | `StrategyPromotionRule` (3 attempts, 0.8 success rate, 2 consecutive successes) |
| Version each strategy and allow rollback | IMPLEMENTED_UNVERIFIED | `AdaptiveStrategyVersion`, `addVersion`, `promote`, `rollback`, `backupVersion` |
| Fake-run tests, including faster but less reliable loses | IMPLEMENTED_UNVERIFIED | `LocalLearningTests.swift` (not compiled) |
| Real iPhone strategy learning | PLANNED | Needs compile proof and device runs |

## Section 14: Benchmark harness (source only)

Flag `poki.local.benchmark.enabled` is default off. Source only, `IMPLEMENTED_UNVERIFIED`.
No preloaded app knowledge is shipped.

| Item | Status | Notes |
|---|---|---|
| Generic harness: target app, objective text, recorded frames, report of what happened | IMPLEMENTED_UNVERIFIED | `BenchmarkFrame`, `BenchmarkObjective`, `BenchmarkReplayInput`, `BenchmarkHarnessRun` |
| Offline replay of same input to compare two builds or two models | IMPLEMENTED_UNVERIFIED | Injected `BenchmarkRunner`; same objective order; `LocalBenchmarkComparisons.compare` |
| Live mode classifies objective by type, complexity, familiarity, navigation and workload | IMPLEMENTED_UNVERIFIED | `BenchmarkClassifier` generic text and frame rules only; familiarity supplied from real history |
| Normalise results by category | IMPLEMENTED_UNVERIFIED | `BenchmarkClassification.categoryKey`, `BenchmarkReport.categoryMetrics` |
| Metrics: completion rate, median time, slow-case time, errors, recovery success, inference calls, cloud calls | IMPLEMENTED_UNVERIFIED | `BenchmarkMetricsCalculator`; slow case is 90th percentile |
| Compare clean slate vs learned, local vs hybrid, model A vs B, cold vs warm | IMPLEMENTED_UNVERIFIED | `LocalBenchmarkComparisons.standardComparisons` |
| Keep datasets and results across upgrades | IMPLEMENTED_UNVERIFIED | Versioned `BenchmarkArchive`, `BenchmarkArchiveStore`; legacy dataset list migrates, future schema refused |
| Fake-run tests | IMPLEMENTED_UNVERIFIED | `LocalBenchmarkHarnessTests.swift` (not compiled) |
| Real live benchmark on iPhone | PLANNED | DragonSanGuo is the first live target only; zero preloaded knowledge; needs compile proof and device runs |

## Section 15: Benchmark methodology and live target

| Item | Status | Notes |
|---|---|---|
| `docs/benchmark-methodology.md` states success and failure plainly | IMPLEMENTED_UNVERIFIED | Written; no result numbers claimed |
| No app-specific knowledge shipped | IMPLEMENTED_UNVERIFIED | Source and tests contain no app-specific rules or answers |
| DragonSanGuo marked only as first live target with zero preloaded knowledge | IMPLEMENTED_UNVERIFIED | Method and tracker only; no DragonSanGuo knowledge in source |
| Real benchmark results on a phone | PLANNED | Needs Xcode compile and owner live runs |

## Cloud inference routing and Instant audit (turn 22, source/docs only, no cloud calls)

All items are `IMPLEMENTED_UNVERIFIED` or audit-only. No cloud request, paid credit or plan usage
was consumed. Unlimited Instant is not supported by official third-party docs; no Instant id or
mode is shipped, and `low` is never called Instant. Full evidence and matrix:
`docs/cloud-inference-routing-audit.md`; research: `docs/cloud-gpt62-instant-research.md`.

| Item | Status | Notes |
|---|---|---|
| Existing cloud pipeline audit with file/line evidence | AUDIT COMPLETE | iOS ChatGPT uses Codex path to `chatgpt.com/backend-api/codex/responses`; OpenAI key path uses `api.openai.com/v1/responses`; Windows has no cloud client |
| GPT-6.2 Sol Instant availability | BLOCKED_EXTERNAL | No official Instant model id or effort; plan route uses `low..max`, not `none`/`instant`; third-party plan use is allowance/credits, not unlimited |
| Controlled verification matrix (10 tests) | NOT_RUN_PENDING_OWNER_APPROVAL | No cloud request made; every row marked `NOT_RUN_PENDING_OWNER_APPROVAL` in the audit doc |
| Instant-first operating mode | NOT_IMPLEMENTED | Conditional on genuine Instant support; not supported. Existing Local Only/Hybrid/Automatic modes remain unchanged |
| Cloud inference diagnostics (iOS) | IMPLEMENTED_UNVERIFIED | `CloudRequestDiagnostics` extended: auth, requested/served model with verified flag, requested/confirmed effort, execution, metering (not verified), allowance impact, latency, routing, escalation/fallback, verified vs inferred fields, subscribed error guidance; dedicated `CloudInferenceDiagnosticsView`; Swift not compiled |
| Cloud inference diagnostics (Windows) | IMPLEMENTED_UNVERIFIED | `cloud_diagnostics.rs`: equivalent metadata report with honest `windows_unavailable` status; `poki-cli cloud-diagnostics` and Tauri diagnostics card; Linux tests only, Windows run reported separately |
| Windows portable icon fix | IMPLEMENTED_UNVERIFIED | Real `windows/poki-app/src-tauri/icons/icon.ico` from existing `PokiFace.png`; workflow dispatched once, result in turn 22 report |
| Remaining verification | PLANNED | Owner approval for matrix; iPhone/Xcode compile; Windows workflow result; future official Instant support or approved migration to open-source SIWC route |
