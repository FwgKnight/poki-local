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

## Windows local models

- `PLANNED`: GGUF models through a llama.cpp backend, CPU first, CUDA/AMD acceleration when
  available, configurable GPU offload. No model is validated on Windows yet.

## Compatibility classification labels (model manager, planned)

Tested on this device; Likely compatible; Limited; Not recommended; Unsupported; Unknown.
Distinguish estimates from measurements. These labels belong to the planned catalog (Phase 6)
and are not yet implemented.
