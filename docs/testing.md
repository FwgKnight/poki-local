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
| Structural inference source check | `python3 scripts/check-local-inference-source.py` | 14 tests, OK (exit 0) on 2027-01-02 (turn 3) |
| JSON contracts and Windows config parse check | Python `json.load` of `shared/contracts/*.json` and `windows/poki-app/**/*.json` | 8 files valid (exit 0) on 2027-01-02 |
| Rust `poki-core` unit tests | `cargo test --manifest-path windows/poki-core/Cargo.toml` | 10 passed, 0 failed (Linux only, turn 3) |
| Rust `poki-inference` unit tests | `cargo test --manifest-path windows/poki-inference/Cargo.toml` | 4 passed, 0 failed (Linux only, turn 3) |
| `desktop/` workspace metadata | `cargo metadata --locked --format-version 1 --manifest-path desktop/Cargo.toml` | exit 0 (workspace untouched) |

No Swift compile, no Xcode test, no device run, no Windows run was possible here. The Rust
tests ran on Linux and are not Windows tests. The Tauri shell was not compiled because it needs
tauri crates and a real Windows build.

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
