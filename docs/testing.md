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
| Structural inference source check | `python3 scripts/check-local-inference-source.py` | 17 tests, OK (exit 0) on 2027-01-02 (turn 4) |
| JSON contracts and Windows config parse check | Python `json.load` of `shared/contracts/*.json` and `windows/poki-app/**/*.json` | 8 files valid (exit 0) on 2027-01-02 |
| Rust `poki-core` unit tests | `cargo test --manifest-path windows/poki-core/Cargo.toml` | 18 passed, 0 failed (Linux only, turn 4) |
| Rust `poki-inference` unit tests | `cargo test --manifest-path windows/poki-inference/Cargo.toml` | 4 passed, 0 failed (Linux only, turn 4) |
| Rust `poki-inference` with `llama-cpp` feature flag | `cargo test --manifest-path windows/poki-inference/Cargo.toml --features llama-cpp` | 4 passed, 0 failed (Linux only, turn 4) |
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
