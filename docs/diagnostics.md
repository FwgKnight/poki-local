# Diagnostics

Status words: `VERIFIED`, `IMPLEMENTED_UNVERIFIED`, `PARTIAL`, `PLANNED`,
`EXTERNAL_VALIDATION_PENDING`, `NOT_STARTED`.

## What exists

- **Trace (`AppLog.trace` / `localEvent`)**: metadata lines in
  `Application Support/Poki/LocalDiagnostics/trace.txt`, bounded to 600 lines, atomic writes.
  Typed text is stripped by `StepLabels.withoutTypedText`. Never store prompts, replies, screen
  content, tool arguments or credentials.
- **Active marker**: `inference-active.txt`, written when an inference run starts and removed
  when it ends. A leftover marker on relaunch means "interrupted"; it does not prove a crash.
- **Inference history**: `inference-history.json`, schema version 1, limit 100 records,
  `recover()` marks unfinished runs as `interrupted` with code `process_exit_unknown`.
- **Validation history**: `validation-history.json`, limit 30.
- **Chat diagnostics** (`ComposerTaskSettings.swift`): device summary, resources, file audit,
  validation controls, inference isolation button and report, last 10 records, exports.
- **Exports (new)**: JSON (`inferenceHistoryJSON`), CSV (`inferenceHistoryCSV`), TXT report
  (`inferenceReportText`). All are metadata only.
- **Error taxonomy (new)**: `LocalInferenceErrorKind` lists model, tokenizer, template, backend,
  memory, GPU, prompt, generation, structured output, tool, automation, thermal, storage,
  cancellation, suspected termination and unknown failures, each with a troubleshooting hint.
  `classify(failureCode:)` maps stored codes and returns `unknown_failure` for anything else.

## Record fields (`LocalInferenceRecord`)

id, model, revision, build, route, started, stage, outcome, ended, failureCode,
firstOutputSeconds, promptTokens, generatedTokens, prefillSeconds, decodeSeconds,
tokensPerSecond, minimumHeadroomBytes, peakMLXBytes, maximumThermalState, and new optional
contextProfile and recoverySteps.

Stages: preflight, loading, weightsLoaded, preparingTemplate, firstOutput, decoding, draining,
finished.
Outcomes: running, succeeded, emptyOutput, refused, cancelled, failed, interrupted.

## Privacy rules

- No raw prompts, generated text, hidden reasoning, screenshots, tool arguments or keys.
- Diagnostics storage is excluded from backup.
- Exports are share-sheet only; nothing is uploaded automatically.

## Still planned (charter Phase 4)

Advanced Diagnostics Center sections (CPU, GPU, battery, network, lifecycle, live graphs),
persistent crash checkpoints beyond the active marker, ZIP bundles, comparison views,
MetricKit integration, and Windows diagnostics (WER / crash dumps). None of these exist yet.
