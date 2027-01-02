# Master Roadmap Extension tracker (Batch 1)

Status words: `IMPLEMENTED_UNVERIFIED` = source written and structural checks pass, Swift not
compiled on Linux and not run on iPhone; `PARTIAL_UNVERIFIED` = source present, needs the
described runtime or platform proof; `PLANNED` = not built yet.

## Section 2: Hugging Face model manager and catalog (source only)

Status words are defined at the top. Work is wired into the existing `LocalModelManager`; no second model manager was added.

| Item | Status | Notes |
|---|---|---|
| Catalog record from Hugging Face source with pinned repository and revision | PARTIAL_UNVERIFIED | Existing `ModelCatalogEntry` with source and pinned revision; no live Hugging Face fetch added |
| License, size, context and file list fields | IMPLEMENTED_UNVERIFIED | Existing fields plus validation |
| Capability fields (chat, tool calling, vision, math, structured output) | IMPLEMENTED_UNVERIFIED | `ModelCapabilityFlags`; nil means unknown and fails a required filter |
| Memory estimate fields (weights, KV per token, overhead, safety margin) | IMPLEMENTED_UNVERIFIED | `ModelMemoryEstimate`; returns nil when KV is unknown, never guesses |
| Filters by format, quantization, size, context, capability, compatibility, role, memory | IMPLEMENTED_UNVERIFIED | `ModelCatalogFilter` and `ModelCatalog.filtered(by:)` |
| Theoretical vs verified compatibility kept apart | IMPLEMENTED_UNVERIFIED | `ModelEvidenceLevel`; `tested_on_device` and `verified_on_device` require measured evidence |
| Catalog schema updated | IMPLEMENTED_UNVERIFIED | `shared/contracts/model-catalog.schema.json` optional fields |
| New tests | IMPLEMENTED_UNVERIFIED | `LocalModelCatalogRoutingTests.swift` (not compiled) |
| Live Hugging Face download and real iPhone proof | PLANNED | Needs network policy approval and a compile/device run |

## Section 3: Model routing (source only)

| Item | Status | Notes |
|---|---|---|
| Deterministic route by role from catalog | IMPLEMENTED_UNVERIFIED | `ModelCatalog.routingOrder(for:filter:contextTokens:)` |
| Order verified evidence first, then compatibility, then smaller size, then id | IMPLEMENTED_UNVERIFIED | Pure sort rule |
| Required capability filter | IMPLEMENTED_UNVERIFIED | Unknown capability is treated as not supported |
| Memory limit filter uses known estimate only | IMPLEMENTED_UNVERIFIED | Unknown KV does not pass a memory cap |
| Manager exposes filtered catalog, recommendation and evidence | IMPLEMENTED_UNVERIFIED | `LocalModelManager.catalogEntries`, `recommendedModel`, `compatibilityEvidence`, `hasVerifiedCompatibility` |
| No cloud fallback when no local model matches | IMPLEMENTED_UNVERIFIED | Returns nil; does not call a cloud model |
| Default chat path unchanged | IMPLEMENTED_UNVERIFIED | New methods are additive; existing download and chat path not changed |
| Real iPhone compile and route test | PLANNED | Needs compile-check run and device |

## Section 6: Persistent knowledge store

| Item | Status | Notes |
|---|---|---|
| Versioned store with 18 kinds kept apart, record schema, ids, profile, tags, times, importance | IMPLEMENTED_UNVERIFIED | `LocalMemoryStore` schema 2; extends the existing store, no second system |
| Search by text and by filter (kind, tag, app, profile) | IMPLEMENTED_UNVERIFIED | `MemoryQuery` text/kind/tag/app/profile |
| Store readable when model changes; new app build keeps it | IMPLEMENTED_UNVERIFIED | same persistence key; tested with reopen |
| Production, Experimental, Clean Slate and user-made profiles CRUD | IMPLEMENTED_UNVERIFIED | create, copy, rename, export/import via archive, delete |
| Experiments cannot write Production | IMPLEMENTED_UNVERIFIED | `writeIntoProductionRefused` guard |
| Promotion from Experimental to Production after a check | IMPLEMENTED_UNVERIFIED | `promote(recordID:check:)` |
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
| Real iPhone compile and run | PLANNED | blocked by active run `53307500849`; no Xcode on Linux |
