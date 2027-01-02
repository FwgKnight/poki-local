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
| Structural inference source check | `python3 scripts/check-local-inference-source.py` | 9 tests, OK (exit 0) on 2027-01-02 |
| JSON contracts parse check | Python `json.load` of `shared/contracts/*.json` | 5 files valid (exit 0) on 2027-01-02 |

No Swift compile, no Xcode test, no device run, no Windows run was possible here.

## Swift test suites (`native/ios-app/PokiTests/`)

Existing suites gated by `.github/workflows/poki-local-approved.yml` (counts must match):
- `LocalMLXChatTransportTests` (27)
- `AppRoutinePolicyTests` (7)
- `ModelUsesTests` (12)
- `InstalledAppFreshnessTests` (5)

New in this batch: `LocalInferenceIsolationTests` (9 pure tests: context profiles, recommended
profile, pressure guard, config inspection, CSV and text export, error taxonomy, stage order,
legacy record decoding). It is not in the workflow filter yet. Add it to the workflow only after
the active run ends and with owner awareness, because the workflow checks suite counts.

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
