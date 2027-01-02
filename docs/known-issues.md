# Known issues

Status words: `VERIFIED`, `IMPLEMENTED_UNVERIFIED`, `PARTIAL`, `BROKEN`, `PLANNED`,
`BLOCKED_EXTERNAL`, `EXTERNAL_VALIDATION_PENDING`, `NOT_STARTED`.

## KI-001 Local inference gives no usable output and the app restarts (P0)

- Status: `EXTERNAL_VALIDATION_PENDING`, cause not established.
- Evidence: Qwen 3.5 got ~35,783 prompt bytes and Qwen 3 got ~52,718 prompt bytes; weights loaded;
  generation began; memory warnings appeared; no usable reply or tool call; Poki restarted.
  Even "What is 1+1?" failed locally. Account inference answered it in ~1.3 s.
- Hypothesis: memory pressure during template preparation, prefill, KV cache, or Metal work.
  Not confirmed. No JetsamEvent or crash report was analysed.
- Mitigations in source (all `IMPLEMENTED_UNVERIFIED` on iPhone): minimal chat path without
  automation init, token limits from the real tokenizer, context profiles, prefill step size 128,
  release between runs, memory warning cancellation and cooldown, 12-stage isolation report.
- Next step: run "Run inference isolation" in Chat diagnostics on the iPhone with Qwen 3 1.7B,
  then export the record and check iOS Analytics Data for a JetsamEvent.

## KI-002 Fork regression step runs very long in GitHub Actions

- Status: `EXTERNAL_VALIDATION_PENDING`.
- Evidence: run `53237023881` (attempt 3, head `df37b110`) stayed on
  "Fork-specific regression tests" for more than one hour at the last check; earlier attempt
  history shows the same job failing or running long.
- Note: the workflow has no custom timeouts (by design). The step also builds the Rust
  launcher and boots an iOS 27.2 simulator, then runs `xcodebuild test` with ad-hoc signing.
- Do not cancel or edit the workflow while the run is active. Investigate logs after it ends.

## KI-003 No Advanced Diagnostics Center

- Status: `PARTIAL`.
- Chat diagnostics now show device summary, resources, validation, isolation stages, records,
  17 charter sections, comparison and TXT/JSON/CSV/ZIP exports. Live graphs are `PLANNED`;
  Windows has a file-backed diagnostics sink in `poki-core` (not yet shown in a UI).

## KI-004 Context profiles are conservative estimates

- Status: `IMPLEMENTED_UNVERIFIED`.
- Thresholds (384 MiB reserve plus 0 / 128 / 384 / 896 MiB working reserve) are not measured on
  the iPhone 16 Pro Max. They are starting values to calibrate with isolation runs.

## KI-005 Model file checks use sizes, not hashes on iOS

- Status: `PARTIAL`.
- The running iOS download path (`BacktapeModel`) still checks file names and sizes plus a
  completion marker. The new `LocalModelManager` checks size and SHA-256 when a hash is present,
  but the built-in catalog has no trusted hashes yet (it does not invent them), so built-in
  entries are size-checked until real hashes are added. It is not wired into the app yet. On
  Windows, `FileModelStore` (source, Linux unit tests only) verifies by size and SHA-256.

## KI-006 Windows edition does not exist yet

- Status: `NOT_STARTED` application (source foundation `IMPLEMENTED_UNVERIFIED`, `NOT_BUILT`).
- The existing `desktop/` app is Poki Setup, an iPhone signing companion. It is not the Windows
  Poki chat edition and does not provide local inference.
- `windows/` holds `poki-core` (profiles, routing, traits, file-backed model/settings/
  diagnostics stores), `poki-inference` (trait, unavailable/mock providers, feature-flagged
  llama.cpp stub), a Tauri 2 skeleton and PowerShell scripts including `check.ps1`. Rust
  unit tests pass on Linux only; nothing has run on Windows.
- No `Poki.exe` exists until a real Windows build runs.

## KI-008 Approved workflow regression step runs long (read-only)

- Status: `EXTERNAL_VALIDATION_PENDING`.
- Run `53237023881`, job `165026955251`: step 7 "Fork-specific regression tests" finished
  success at 2027-01-02T12:42:09Z after about 86 minutes (slow, not hung per owner). Step 9
  "Build unsigned external IPA using upstream pinned toolchain" started 12:42:11Z and was
  in progress at the last turn 4 check; step 10 pending.
- Job logs need repository admin rights and returned HTTP 403 without a token, so the cause of
  the long step is not known. Do not edit the workflow while the run is active.
  GitHub's default job timeout (6 h) is the only bound because custom timeouts are prohibited.

## KI-009 Model manager and benchmark lab have no device evidence yet

- Status: `IMPLEMENTED_UNVERIFIED`.
- `LocalModelManager` and `LocalBenchmarkLab` are pure Swift with fake file system, fake HTTP
  source and fixed-timing fake backend tests only. No Swift compiler ran in this environment.
- No benchmark numbers on the iPhone exist. No comparison or benchmark result may be reported as
  a device measurement until it comes from a real run on the target iPhone.
- The real download adapter (system HTTP client) is not written; only the rule layer exists.

## KI-012 Integration is behind flags that default OFF

- Status: `IMPLEMENTED_UNVERIFIED`.
- Memory-in-prompt, the tool permission gate and the lifecycle queue are wired behind
  `poki.local.integration.memory`, `poki.local.integration.permissions` and
  `poki.local.integration.lifecycle` (all default OFF, so the old path is unchanged).
- They are not compiled. The permission gate refuses a consequential action with
  `needs_confirmation`; there is no confirmation UI flow yet, so a consequential action cannot
  be approved from the UI until that is built.
- The lifecycle wrapper uses `BacktapeModel.ready` for resident state; it does not read MLX byte
  counters. Streaming is disabled when the lifecycle flag is ON.
- The existing `BacktapeModel` download flow is not replaced by `LocalModelManager`; the bridge
  only shares the real model list, revisions, sizes and files.

## KI-013 Vision and OCR are pure source with fake tests

- Status: `IMPLEMENTED_UNVERIFIED`.
- `LocalVisionPipeline` has fake-frame and fake-OCR tests only. The Apple Vision branch
  (`VNRecognizeTextRequest`) has never been compiled. It is not connected to the live screenshot
  path and no video-frame or memory measurement exists on device.
- Screen understanding order is accessibility text, then OCR, then a vision-model request marker;
  no vision model is bundled or called.

## KI-014 Windows automation is a skeleton only

- Status: `NOT_STARTED` (skeleton `IMPLEMENTED_UNVERIFIED`).
- `WindowsAutomationAdapter` returns `PlatformError::Unsupported` for every capability. UI
  Automation, accessibility inspection, screen capture and input need a real Windows PC and the
  Windows bindings. `ui_automation_linked()` is always false in this source tree.

## KI-015 Confirmation flow is not embedded in a screen yet

- Status: `IMPLEMENTED_UNVERIFIED`.
- `LocalConfirmationQueue` and `LocalConfirmationFlow` are tested with a fake clock: approve,
  refuse, timeout and no-answer paths all refuse execution unless the exact call was approved
  before its expiry, and an approval is single-use.
- `LocalConfirmationSheet` exists but is not presented by the chat screen yet. While the gate
  waits for an answer the tool call is suspended; if nothing presents the sheet the token
  expires and the tool returns `not_sent`. The sheet is not compiled.

## KI-016 Task routines do not use real iOS background scheduling

- Status: `IMPLEMENTED_UNVERIFIED`.
- `LocalTaskManager` is pure logic with an injected background policy. It does not register with
  `BGTaskScheduler`. `SystemBackgroundPolicy` reports no background work unless the caller says
  the app is in the foreground. The limitation text says plainly that iOS gives only a short
  grace period and that unattended runs are not promised.
- Checkpoints are persisted through an injected protocol; the defaults-backed adapter is not
  written yet. Real app-restart behaviour needs an iPhone.

## KI-017 Speech has no audio runtime and no linked whisper.cpp

- Status: `IMPLEMENTED_UNVERIFIED`.
- `WhisperCppSpeechAdapter` returns `NotAvailable` with the flag OFF or with no engine; no
  whisper.cpp library or model is bundled. The push-to-talk state machine and the voice selector
  are tested with fakes only.
- `SystemTextToSpeechAdapter` is not wired to `AVSpeechSynthesizer`; without an injected voice
  list it returns `NotAvailable`. Voices can be selected and marked `requiresNetwork`, but no
  audio is played.

## KI-018 Windows paths, smoke script and stamped package are untested on Windows

- Status: `IMPLEMENTED_UNVERIFIED`.
- `AppPaths` is tested on Linux with fake environment lookups. The scripts `smoke.ps1` and
  `package-portable.ps1` (version + commit stamp) are checked by source structure only and were
  never run on Windows. `Poki.exe` is still NOT_BUILT.

## KI-019 Local automation prompt fix is not compiled or measured on the iPhone yet

- Status: IMPLEMENTED_UNVERIFIED.
- The compact prompt builder is wired into `LocalMLXChatTransport.send`. It was not compiled, so
  real token counts for the new prompt and recovery path are not measured. The tokenizer hook in
  `BacktapeModel.countTemplatedTokens` counts the instructions and prompt through the real chat
  template but passes no native tool schemas, so tool overhead is not counted separately on device.
- `LocalPromptBuilder` replaces the old large instruction constant entirely; the old
  `LocalMLXChatTransport.prompt` helper stays in the file for compatibility but is no longer used
  by `send`.
- The working plain chat path and its 4K profile are unchanged.

## KI-020 Automatic context capacity needs on-device benchmark evidence

- Status: IMPLEMENTED_UNVERIFIED.
- Automatic is the default; manual 4K/8K/16K/32K/custom are advanced options. Capacity growth and
  learned records are pure logic tested with fake numbers. Real memory, prefill time, speed, heat
  and stability per capacity must be measured on the iPhone before any capacity is called safe.

## KI-021 Windows self-contained app rule is design-only until built on Windows

- Status: EXTERNAL_VALIDATION_PENDING.
- Hardware detection is a pure recommendation engine with an explicit unavailable probe; no real
  Windows hardware is read. Helper supervision is pure rules; no process starts. `Poki-Portable.zip`
  and `Poki-Setup.exe` packaging scripts have never run; `Poki.exe` is NOT_BUILT; WebView2, MSVC
  runtime, OCR and SQLite bundling are noted but not implemented. The clean-machine checklist in
  `docs/windows-development.md` is a required gate.

## KI-010 Swift has never been compiled in this environment

- Status: `BLOCKED_EXTERNAL` (compile proof pending the approved workflow).
- All new Swift files (turns 1-6: isolation, diagnostics, lifecycle, validation lab, model
  manager, benchmark lab, settings, memory store, permission center) were checked by structure
  and brace balance only. No Swift compiler or Xcode ran here.
- The compile proof needs new suite entries in `poki-local-approved.yml` and one dispatch of
  that workflow after the active approved run ends. In turn 8 two runs were dispatched (`53305822180` cancelled while queued with no runner; `53307500849` still queued with no xcode-27 runner). No new run was dispatched in turn 9. No Swift file has ever been compiled; the compile remains unproven.
- Expect real compiler errors on the first dispatch. Fix them from the real compiler messages,
  push, and dispatch once per attempt. Do not count any of this Swift as running until then.

## KI-011 Memory store and permissions are not wired to the live app

- Status: `IMPLEMENTED_UNVERIFIED`.
- `LocalMemoryStore` and `LocalPermissionCenter` are pure rule layers with fake persistence
  tests. The chat path does not read memory yet, and the real tool dispatcher does not call the
  permission center yet. Do not report them as active protections on the iPhone until wired and
  tested on the device.

## KI-007 Physical-device gates

- Status: `EXTERNAL_VALIDATION_PENDING` / `BLOCKED_EXTERNAL`.
- Needs a real iPhone 16 Pro Max on iOS 27.2.1 with an owner-signed IPA, and for Windows a real
  Windows x64 PC. No remote build was started in this batch.


## KI-022 Local model arithmetic was wrong and bare sums overflowed the prompt budget

- Status: `IMPLEMENTED_UNVERIFIED` (Swift), Rust engine tested on Linux only.
- Owner device evidence: `14 x 93?` failed with `Poki.LocalInputLimit`; `What is 14 multiplied by
  93?` and `/chat 14 x 93?` answered 1292; fresh-chat `14 x 93?` failed the budget.
- Fix: offline exact rational math engine on iOS and Windows (`LocalMathEngine.swift`,
  `math_engine.rs`), automatic routing before automation/model prompt, internal `math` tool
  intercepted inside the local transport, and a math benchmark that reports raw model accuracy
  and tool-assisted accuracy separately.
- Not yet verified on the iPhone: the Swift engine, routing and transport changes are not
  compiled by the Linux environment. Root causes on device were the model doing arithmetic itself,
  no math route before the automation prompt builder, and no local engine to answer a bare sum.
  Real model raw vs tool-assisted scores still need the iPhone run.


## KI-023 GPT-6.2 Sol Instant is not available through the ChatGPT sign-in path (provider limitation)

- Status: `BLOCKED_EXTERNAL` (provider limitation as far as official docs show).
- OpenAI's model documentation lists `gpt-6.2-sol` as a model ID; "Instant" is a ChatGPT app
  quick-reply level, not a published model ID. Poki's ChatGPT model list has no Instant id or mode
  field. Not officially stated: whether any private backend id exists for Codex-sign-in clients;
  this is not assumed. Audit and sources: `docs/cloud-models-audit.md` (2027-01-02).
- **Turn 22 update:** newer official docs are recorded in `docs/cloud-gpt62-instant-research.md`.
  The official open-source route uses `client_id=dynamic_agent_client`, PKCE S256, loopback
  `127.0.0.1` only, and scope `chatgpt.tokens.use.direct`. The plan Responses route lists
  `low, medium, high, xhigh, max`; `none` is rejected. There is no `instant` effort value or
  Instant model id. Text chats on Instant are unlimited inside ChatGPT and Codex only, subject to
  abuse safeguards; third-party app plan requests use the plan's included allowance or applicable
  credits, and OpenAI does not silently switch billing paths. Never call `low` Instant. Full
  routing audit and controlled test matrix: `docs/cloud-inference-routing-audit.md`.
- Subscription use in third-party apps needs a participating app and owner approval, uses the
  plan's included allowance or applicable credits, and does not include API billing. Do not claim
  unlimited Instant use.
- Diagnostics added: `CloudRequestDiagnostics` logs provider, requested model, served model when
  reported, reasoning setting and available usage figures (metadata only). Turn 22 adds auth
  method, verified vs inferred/unavailable fields, metering status (not verified unless the
  provider reports it), latency, routing decision, escalation/fallback history and subscription
  error guidance, on iOS and Windows (Windows reports cloud not implemented).


## KI-024 First-token latency remains unverified until the iPhone run

- Status: `IMPLEMENTED_UNVERIFIED` (Swift policies, wiring and tests not compiled on Linux).
- Cold path numbers come from the owner's device: load about 2 s, first output 17.87 s, prefill
  17.69 s, generation 40.6 tok/s. The new load marks split tokenizer load, MLX cache backend setup
  and optional warmup; internal Metal/GPU initialization inside `loadContainer` is not separable
  here and remains part of weight load. Whether the 17.69 s prefill includes first-run GPU work
  must be read from the device timeline after the run.
- Actual KV cache injection into MLX `ChatSession` is not wired; only the key/prefix decision and
  logging are present. Template cache, keep-resident unload timers, and launch warmup are wired
  behind default-off flags and need the iPhone build to verify compile and behaviour.
