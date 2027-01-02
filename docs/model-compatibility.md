# Model compatibility

Status words: `VERIFIED`, `IMPLEMENTED_UNVERIFIED`, `PARTIAL`, `BROKEN`, `PLANNED`,
`BLOCKED_EXTERNAL`, `EXTERNAL_VALIDATION_PENDING`, `NOT_STARTED`.

Matrix terms: theoretically supported; source-compatible; successfully compiled; runtime
verified; hardware verified; unsupported. Only runtime/hardware verified claims need real
evidence. No model is marked runtime verified in this file.

## Pinned iOS local models (MLX, 4-bit, Hugging Face, mlx-community, Apache-2.0)

| Model | Repo | Revision | Weight size | Loading | Basic inference | Streaming | Arithmetic | Tool calls | Vision | Memory/thermal | Overall |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Qwen 3 1.7B | `mlx-community/Qwen3-1.7B-4bit` | `3b1b1768f8f8cf8351c712464f906e86c2b8269e` | ~968 MB | IMPLEMENTED_UNVERIFIED | IMPLEMENTED_UNVERIFIED | IMPLEMENTED_UNVERIFIED | IMPLEMENTED_UNVERIFIED | PARTIAL (parser bridge test) | unsupported (text-only route) | PARTIAL (estimated reserves only) | EXTERNAL_VALIDATION_PENDING |
| Qwen 3.5 2B | `mlx-community/Qwen3.5-2B-4bit` | `674aaa7240b91e8012fcad5d791b7dfe5ba90207` | ~1.72 GB | IMPLEMENTED_UNVERIFIED | IMPLEMENTED_UNVERIFIED | IMPLEMENTED_UNVERIFIED | IMPLEMENTED_UNVERIFIED | PARTIAL (native XML/JSON parser fixtures) | unsupported (text-only route) | PARTIAL (estimated reserves only) | EXTERNAL_VALIDATION_PENDING |

Notes:
- "Qwen 3" and "Qwen 3.5" do not share a chat template or tool format. The fork tests both the
  XML-like `<tool_call><function=...>` form and the JSON `<tool_call>{...}</tool_call>` form.
- Target device: iPhone 16 Pro Max, iOS 27.2.1, A18 Pro, ~8 GB RAM. The app requires at least
  6 GB physical memory to offer download; that gate is not a compatibility guarantee.
- Model config parsing is checked by `LocalModelConfigCheck` (model_type, hidden_size,
  num_hidden_layers, quantization bits). A config pass does not prove runtime support.
- The text-only local route does not interpret images; attachments are refused or marked as
  omitted for the local model.
- Do not infer compatibility from a model name alone. Add a model only after a real isolation
  run and validation pass on the target device.

## Versioned model catalog (turn 5, source only)

- `local-compatible` catalog record types exist in Swift (`LocalModelCatalogEntry` /
  `LocalModelCatalogRecord`, `Runtime/LocalModelManager.swift`) and Rust (`CatalogEntry` / `Catalog`,
  `windows/poki-core/src/catalog.rs`), with a JSON Schema in
  `shared/contracts/model-catalog.schema.json`.
- Both built-in catalogs pin the same revisions: Qwen 3 1.7B
  `3b1b1768f8f8cf8351c712464f906e86c2b8269e` and Qwen 3.5 2B
  `674aaa7240b91e8012fcad5d791b7dfe5ba90207`.
- Entries start with compatibility `likely`, `measured = false`, and no SHA-256 hash. No built-in
  entry claims `tested_on_device`. Real hashes and measured labels are added only after a real
  download and device run.
- Status: `IMPLEMENTED_UNVERIFIED` (pure tests only; no iOS compile, no Windows build).

## Windows local models

- `PARTIAL` source: CPU-only GGUF path is the only intended target. `WindowsCpuProvider` and
  `LlamaCppCpuProvider` report all capabilities false and return `NotAvailable` until llama.cpp
  is linked. No GPU offload. No model is validated on Windows yet.

## Compatibility classification labels (model catalog)

`tested_on_device`; `likely`; `limited`; `not_recommended`; `unsupported`; `unknown`.
These labels are estimates or labels, not measurements, except `tested_on_device`, which
requires `measured = true` and real device evidence. The label list is implemented in the
catalog record types (turn 5); it is not yet shown in a model manager UI.

## Benchmark evidence (turn 5, source only)

`LocalBenchmarkLab` defines strict records (load time, prefill speed, time to first token,
generation speed, peak memory, headroom, failure rate) and refuses to compare runs with
different workloads. Fake-backend tests prove the arithmetic only. No real benchmark has run
on the iPhone, and none on Windows.
