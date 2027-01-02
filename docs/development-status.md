# Development status

Updated: 2027-01-02. Branch `local-debug`, source head `3ef55e75e3a7155e4d795ec7004b0c8763ef78b8`
plus the local 2027-01-02 batch (see `git log`; the commit id is reported in the handoff message).

Status words: `VERIFIED`, `IMPLEMENTED_UNVERIFIED`, `PARTIAL`, `BROKEN`, `PLANNED`,
`BLOCKED_EXTERNAL`, `EXTERNAL_VALIDATION_PENDING`, `NOT_STARTED`.

## Running build (do not interfere)

- Workflow run `53237023881`, "Poki Local - approved regression and IPA", attempt 3.
- Head commit of that run: `df37b110fd1b107dd625c190ab4c5c124ffa4245` (older than branch head).
- State at last check: `in_progress`; step "Fork-specific regression tests" was still running.
- No remote build was started by this batch. Free minutes were not verified because this
  environment has no GitHub billing token; treat free usage as unconfirmed.

## Feature status

| Feature | Status | Evidence / blocker |
| --- | --- | --- |
| Fork workflows manual-only, no custom timeouts | IMPLEMENTED_UNVERIFIED | structural check passes locally |
| Local chat route (`/chat`, arithmetic, greetings) | IMPLEMENTED_UNVERIFIED | pure routing checks pass; simulator suite still running upstream |
| Serialized inference queue and cancellation | IMPLEMENTED_UNVERIFIED | source; needs iPhone |
| Memory warning cancellation and 15 s cooldown | IMPLEMENTED_UNVERIFIED | source |
| Context profiles (512 / 1,024 / 2,048 / 4,096 tokens) | IMPLEMENTED_UNVERIFIED | new `LocalContextProfile`; pure tests |
| Real token counting at chat template | IMPLEMENTED_UNVERIFIED | tokenizer guard; isolation stage `tokenization` |
| Progressive 12-stage inference isolation | IMPLEMENTED_UNVERIFIED | new `LocalInferenceIsolation`; MLX stages need iPhone |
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
| Windows Poki.exe with local chat | NOT_STARTED | evaluation and shared contracts started; see `windows-development.md` |
| Poki Setup (existing desktop companion) | upstream | not the Windows Poki edition |
| Model catalog / manager | PLANNED | roadmap phase 3 |
| llama.cpp backend | PLANNED | feasibility assessment only |
| Vision, speech, persistent memory, scheduling | PLANNED | roadmap P4+ |

## What this environment can and cannot check

- Available here: Linux VM, Node 24, Python 3, git, no Swift, no Xcode, no Cargo, no Windows.
- So Swift and Rust compile checks and all device tests are impossible locally.
- Structural Python check and pure Node tests can run.
- Do not call a Linux or structural pass a Windows or iPhone pass.
