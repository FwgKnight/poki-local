# Upstream compatibility (fork `FwgKnight/poki-local`)

Status: source and rules only. `PLANNED` rules have not run yet.

## Base and versions

| Item | Value |
|---|---|
| Upstream repository (read only) | `https://github.com/JosssphZhou/Poki` |
| Upstream base version | `app-0.5.7` |
| Upstream base commit | `6c6eb2cbc33c9b88866bd553b9a9a20321c4706b` |
| Fork repository | `https://github.com/FwgKnight/poki-local` |
| Work branch | `local-debug` |
| Our app version | `0.5.7` (`native/ios-app/VERSION`) |
| Machine-readable version file | `config/compatibility.json` |
| Pinned Xcode | 27.2 (27B52), iOS SDK 27.2, minimum iOS 18.0 (`config/release-toolchain.json`) |

Upstream is never edited or pushed to. All fork work stays on `local-debug` and helper
branches. The fork does not force-push.

## Version fields in `config/compatibility.json`

| Field | Current value | Meaning |
|---|---|---|
| `upstreamVersion`, `upstreamCommit` | `app-0.5.7`, `6c6eb2c...` | The upstream code we forked from |
| `ourVersion` | `0.5.7` | Our app marketing version; source is `native/ios-app/VERSION` |
| `knowledgeSchemaVersion` | `2` | `LocalMemoryStore.currentSchemaVersion`; archive schema maps to it |
| `skillFormatVersion` | `1` | Skill record and grant format; imported skills are unapproved |
| `backupFormatVersion` | `1` | `poki-knowledge-backup` ZIP manifest and checksum schema |
| `modelConfigVersion` | `1` | Local model and settings configuration format |
| `modelCatalogSchemaVersion` | `1` | `LocalModelCatalogRecord` and `shared/contracts/model-catalog.schema.json` |
| `installedModelManifestSchemaVersion` | `1` | Installed model manifest on disk |
| `automationInterfaceVersion` | `1` | `poki-mcp` automation interface; existing permission gate still applies |
| `adapters` | see file | Versions of inference, tokenizer, agent loop, Windows and toolchain adapters |

## Upstream files we changed and why

These are the only files that exist in the upstream base and differ on `local-debug`
(144 changed paths in total: 24 modified upstream files and 120 added fork files).
Added docs, iOS local modules, tests, `shared/contracts/` and `windows/` are fork files,
not upstream edits.

| Upstream file | Why the fork changed it |
|---|---|
| `.gitignore` | Ignore Rust `target/`, local build output and snapshots so no binaries are committed |
| `native/ios-app/Poki/App/AppModel.swift` | Hook local inference selection and diagnostics into the existing app model without changing default cloud behavior |
| `native/ios-app/Poki/App/InstalledApps.swift` | Local app state freshness and allowlist checks used by automation |
| `native/ios-app/Poki/App/PokiApp.swift` | Add the local AI settings entry and new sheets behind flags |
| `native/ios-app/Poki/Chat/ChatModel.swift` | Route only an explicitly selected local model through the local path; cloud path unchanged |
| `native/ios-app/Poki/Chat/ChatView.swift` | Show local model state, diagnostics and confirmation sheet |
| `native/ios-app/Poki/Chat/ComposerTaskSettings.swift` | Keep local model choice with task settings |
| `native/ios-app/Poki/Chat/ModelKeys.swift` | Persist local model selection separately from cloud providers |
| `native/ios-app/Poki/Chat/ModelUses.swift` | Mark which model uses are local-capable |
| `native/ios-app/Poki/Chat/OpenAIClient.swift` | Accept the in-memory local transport without a network destination |
| `native/ios-app/Poki/Chat/PiLoop.swift` | Route the existing agent loop to the local transport while keeping approval checks |
| `native/ios-app/Poki/Chat/PokiDetailsView.swift` | Add local diagnostics details |
| `native/ios-app/Poki/Connect/MemoryLibrary.swift` | Connect the existing memory UI to the extended knowledge store |
| `native/ios-app/Poki/Debug/DiagnosticsView.swift` | Add local diagnostics sections |
| `native/ios-app/Poki/History/BacktapeModel.swift` | Shared serialized MLX generator hooks and timings |
| `native/ios-app/Poki/Runtime/AppLog.swift` | Local log labels and redaction |
| `native/ios-app/Poki/Settings/AccountDecisions.swift` | Offline/local decision path without cloud credentials |
| `native/ios-app/Poki/Settings/LocalModels.swift` | Local model management screen wiring |
| `native/ios-app/Poki/Settings/QuickFixes.swift` | Local model quick-fix entries |
| `native/ios-app/PokiTests/InstalledAppFreshnessTests.swift` | Match the extended app freshness behavior |
| `native/ios-app/PokiTests/ModelUsesTests.swift` | Cover local model uses |
| `native/ios/PokiCore/Sources/PokiCore/Routines.swift` | Offline routine support used by the local path |
| `native/ios/PokiCore/Tests/PokiCoreTests/MemoryImportNoteLimitTests.swift` | Keep old memory tests consistent with the extended store limits |

If upstream changes one of these files, merge it in a `upstream-sync/<version>` branch and
re-apply only the fork hooks above. Do not copy upstream files over the fork blindly.

## Integration and staging branch plan

| Branch | Purpose | Rule |
|---|---|---|
| `main` | Upstream-aligned fork base plus registration-only workflow stubs | No feature work; upstream commits only |
| `upstream-sync/<version>` | Merge one upstream release or commit range | Start from `main`; resolve fork files with the table above; no force-push |
| `staging` (`PLANNED`) | Combined upstream update plus fork changes for testing | Only fast-forward from `local-debug` or `upstream-sync` after review |
| `local-debug` | Active fork work | Small commits; compile check on head; push only by fast-forward |
| `tmp/poki-push-helper-N` | Short-lived branch to move a local bundle when workflow files block direct API writes | Delete after use; not for feature work |
| `release/*` (`PLANNED`) | Signed release cut | Owner approval required |

## Stable and experimental channels

| Channel | Content | Rule |
|---|---|---|
| Stable | Validated fork builds at version `0.5.x`; default off flags stay off; only changes that passed the regression gate | No schema, adapter or model-format break without migration |
| Experimental | New local inference, model catalog, routing and Windows features behind flags | Default off; keep the stable path untouched; data stays in Experimental profile until promoted |

At this moment there is no fork release channel other than `local-debug` source and unsigned
candidate builds. Channel metadata above is a rule for future releases.

## Compatibility adapters we rely on

| Boundary | Adapter or file | Rule |
|---|---|---|
| Model inference | `LocalMLXChatTransport`, `BacktapeModel` | Existing agent loop and OpenAI-completions parser stay unchanged |
| Model files | `ModelFileSystem`, `ModelDownloadSource` | Tests use fakes; device uses the real file system and HTTP source |
| Model catalog | `LocalModelCatalogEntry`, `LocalModelCatalogFilter`, `routingOrder` | Theoretical vs verified evidence is explicit; unknown never counts as supported |
| Knowledge | `LocalMemoryStore` schema 2, `LocalKnowledgeArchive` | One store; old schema migrates; no second memory system |
| Backup | `poki-knowledge-backup` v1 | Checksums and manifest are validated before any write |
| Automation | `poki-mcp` v1 and existing approval gate | Imported skills and macros do not grant permissions |
| Windows | `windows/poki-core`, `windows/poki-inference` | Separate crate boundary; no iOS or Linux evidence is treated as Windows proof |
| Toolchain | `config/release-toolchain.json` | Xcode version and SDK are pinned; a renamed or beta Xcode fails closed |

## Regression gate for promoting an upstream update (rule, `PLANNED`)

Promotion from `upstream-sync/<version>` to `staging` or `local-debug` is blocked until
all of these pass on the same head:

1. Upstream release or commit is named and verified; `config/compatibility.json` is updated.
2. `python3 scripts/check-local-inference-source.py` passes all tests.
3. `cargo test --manifest-path windows/poki-core/Cargo.toml -q` and `cargo test --manifest-path windows/poki-cli/Cargo.toml -q` pass.
4. `.github/workflows/poki-compile-check.yml` `build-for-testing` passes on the head (compile gate).
5. Approved simulator suite passes on the same head, including all local, memory, permission and diagnostics tests.
6. Knowledge schema migration test passes; a schema 1 store and archive open on schema 2 without record loss.
7. Backup export/import round trip, checksum, encryption, secret refusal and rollback tests pass.
8. Permission and approval tests pass: no restored skill or macro grants a permission.
9. Existing default cloud chat path and flags-off behavior are checked; no new network call or credential use by default.
10. Disk, snapshot ZIP, `.sha256` and `INDEX.txt` are refreshed; tracked tree is clean.
11. Owner reviews the diff and approves the promotion. No force-push at any step.

Until a runner can execute gates 4 and 5, this list is a rule and is marked `PLANNED`.
