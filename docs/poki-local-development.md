# Poki Local — experimental development branch

Base: upstream app-0.5.7, 6c6eb2cbc33c9b88866bd553b9a9a20321c4706b. Fork: FwgKnight/poki-local. Upstream unchanged.

## Licensing

AGPL-3.0; preserve copyright, notices and corresponding source on distribution. PiSwift and MLX Swift LM are MIT; upstream identifies pinned Qwen 3 and Qwen 3.5 quantized checkpoints as Apache-2.0. Do not reuse excluded upstream brand assets in a distributed fork unless separately authorized; audit the build assets and replace with distinct branding before release. Do not bundle credentials, pairing records or user data.

## First implementation

- ModelUses.swift explicitly excluded Chat. Expose only downloaded Qwen choices in the local Chat role (not Apple Intelligence yet).
- BacktapeModel is a shared, serialized MLX generator with pinned downloads, cancellation, revision checks and one cached weight set. Preserve its management rather than another model server.
- PiLoop retains its Agent, Harness tools, approval checks, cancellation, result reporting, and automation backends. The local route supplies an in-memory ProviderHTTPClient to the existing OpenAI-completions parser. The reserved invalid hostname is a sentinel, not a network destination.
- The prompt uses text and schemas and demands one JSON reply or one named tool call. Unknown or invalid output rejects without execution. Tool input validation, approval and action execution continue through the existing agent.
- Local selection persists until explicitly changed; missing or removed weights fail instead of falling back to a cloud chat model. Local chat suppresses cloud model credentials, cloud decision calls and in-chat external connectors, and skips cloud session naming. This is not a system-wide firewall: provider discovery, relays, device setup and other optional services require a separate network audit.
- Text-only experimental path: screenshots are not interpreted by the text-only Qwen transport. Test accessibility-tree based Calculator and Clock first. Vision, structured tool reliability, context budgeting and model memory need real-device measurement.
- No claim of measured offline operation, exact device compatibility or signed build until CI and physical device tests pass.

## TITAN roadmap

1. Reuse the authorized native automation interface and approval gate rather than inventing touch injection. Add a deterministic macro representation: version, target bundle, orientation, coordinate system, relative monotonic times, contact identifiers and paths.
2. Validate targets, allowlists and orientation before every run. Explicit start/stop, cancellation, max duration/repetitions, no background action outside the authorized target.
3. Use app state / OCR assertions only when required; exact playback should not call a model. Use local Qwen optionally for ambiguous state recovery.
4. Test timing and one/two/five-finger synthesis in an owned touch lab, compare observed event times, and keep raw cross-app physical recording as a separate unsolved task.
5. Confirm whether screen reads, HID input, developer disk remount and local transport work on iPhone 16 Pro Max iOS 27.2.1 after reboot and in airplane mode. First model download and provisioning may require internet. No personal computer should be required.
6. Add import/export of compatible licensed models with pinned manifests and checksums; benchmark Qwen3 1.7B and Qwen3.5 2B before adding larger models.

## Acceptance gates

- CI: compile all targets and simulator tests including LocalMLXChatTransportTests; existing cloud provider and automation tests must still pass.
- Real device: install the external unsigned IPA through an authorized phone-only signer with correct entitlements, then configure on-device pairing and DDI. Preserve existing Poki installation until the fork is proven.
- Compare local chat with cloud baseline: plain chat, Calculator 123 × 45, Clock timer without starting, multi-app navigation, permission rejection, cancelled action, missing/switched model, invalid JSON, unknown tool, offline after download, thermal/memory use. Verify no cloud token consumption using network monitoring and account usage. 
- Release only after all gates, distinct branding/bundle identity review, and full corresponding source availability.


## App-specific deterministic game workflows

Each installed bundle has a local profile, notes, saved skills and one editable workflow. A workflow has ordered stages, each with a unique combination of screen-tree markers and the name of an existing, eligible skill. The user configures the loop start, cycle count (or until stopped), poll interval, state wait limit and session deadline. It can begin from a uniquely recognized live stage. Checkpoints record stage, cycle count and whether the preceding action is unverified; never treat a persisted checkpoint as proof of the current screen.

Example for Depth Walker (illustrative; confirm actual visible labels on-device): Continue -> Guild/map selection -> battle report -> dismiss reports and return to map selection. During auto-battle, wait locally for report markers, polling at 10 seconds by default. Save short routines for each transition, not a single long AI task. A completed cycle is counted only once the final skill and expected loop-start screen are confirmed. If the game is interrupted mid-battle, resume must see a unique known state; an unknown screen waits without input until the deadline, and conflicting markers stop.

The runner uses the existing authorized look/do engine, no PiLoop and no AI repair. It does not store each poll in the conversation. It rejects cross-app, stale, secret, parameterized or changed skills and stops on wrong app, ambiguity, refused permissions, failure, timeout or cancellation. The time cap is checked between native operations; existing OS background lifecycle limits still apply. The until-stopped choice is bounded by 120 minutes and 1000 cycles; no unattended permanent daemon is promised.

Still needed: actual device verification of screen-tree markers in games, local OCR/template fallback for canvas-only games, multiple named workflows per app, structured map preferences and statistics, teach/record UI, local-only guided recovery requiring owner review, export/import, timing/multi-touch, and confirmed no-cloud network traces. Do not claim those are implemented by this initial workflow layer.


## Future: unified local model catalog and device compatibility

Goal: replace the hardcoded two-model picker with a searchable catalog of publicly available downloadable weights, managed entirely on the iPhone. This is a future milestone, not a claim of implemented support. Keep the current pinned Qwen models and existing Chat/Decisions/Senses routes working during migration.

### Source and trust

- Use the Hugging Face Hub as the single catalog and artifact origin (https://huggingface.co/docs/huggingface_hub/package_reference/hf_api). List broad downloadable model families; do not confuse Hub availability with compatibility, publisher trust or licensing.
- Prefer original publisher repositories and reviewed MLX conversions (including curated mlx-community entries), clearly distinguish official publishers from community conversions, and link to the model card and original model. Record publisher, repository ID, immutable commit revision, license and artifact provenance. No arbitrary URLs, executable remote model code, pickle weights, or automatic acceptance of unreviewed conversions.
- Enumerate compatible safetensors, configuration and tokenizer artifacts using Hub metadata. Pin the resolved revision before download; validate required files, sizes, supported architecture/quantization, sha256 where trustworthy published hashes exist, and an approved manifest; reject mismatches and unsafe paths. Display approval/verification status separately from compatibility. Require consent for gated/licensed repositories; do not promise proprietary cloud-only models are downloadable or free.
- Cache searchable metadata locally, support pagination, manual refresh, last-updated time and offline browsing of cached entries. Do not download weights on catalog refresh.

### Device compatibility and listing

- Show model name/family, parameters (total and active for MoE), architecture, quantization, exact download size, estimated peak working memory and context limit, license, source, download status, model revision, supported roles (chat/tool calling, decisions, senses, vision, etc.), and benchmark status.
- Compatibility labels: Tested on this device (successful bounded benchmark with measured throughput and peak memory at a specified context); Likely compatible (conservative estimate only); Limited (short context or lower quantization required, with reason); Not recommended (memory/thermal/performance risk); Unsupported (missing architecture, model format, tokenizer, modality, or license); Unknown (insufficient metadata). Distinguish installed from running and do not imply a successful chat benchmark proves tool use or vision.
- Compare supported architecture against the actual pinned runtime, not the latest upstream registry. Determine free disk space, OS and device features, current memory headroom (os_proc_available_memory, advisory and dynamic), model resident weights, KV cache at selected context, scratch buffers and measured overhead. Reserve enough memory for iOS and automation rather than equating model file size with RAM. Recheck at download/load and when context increases; default to conservative safety margin. Reference: https://developer.apple.com/documentation/os/os_proc_available_memory and https://github.com/ml-explore/mlx-swift-lm.
- Device target: iPhone 16 Pro Max on iOS 27.2.1; evaluate hardware/runtime capabilities on the phone itself. Do not advertise model-specific compatibility as verified until actual tests. Start with small Qwen, Gemma, Llama, Phi and other compatible families; larger models and vision variants are candidates, not guarantees. Provide filters for compatible only, family, size, quantization, capability, license and downloaded models. Show why a model cannot run with a disabled load action.
- Separate installation from residency: eventually let users retain multiple verified models on disk, load one weight set at a time, unload idle, cancel inference safely and recover previous working model if a new load fails. Offer storage cleanup, download pause/resume, progress, checksum verification, atomic installation and deliberate deletion. No cloud fallback when a selected local model is missing or fails.

### Benchmark, tool routing and acceptance

- Provide an explicit on-device benchmark with bounded prompts/outputs, context lengths, tokens/s, time to first token, peak memory, thermal state and permission-gated tool-call correctness. Abort on memory warnings or severe thermal pressure, no unattended stress tests. Persist results keyed by device, runtime, model revision, quantization and context; invalidate stale results.
- Add an adapter registry for the actual supported architectures and chat templates; validate JSON tool-call outputs and retain the existing permission gates. Never infer tool or vision support from a model's name alone. Local Chat, Decisions and Senses may select verified compatible installed models; serialize inference and switch/unload weights safely.
- Acceptance: catalog pagination/offline cache, trust and license labels, malicious/malformed manifest rejection, interrupted download recovery, checksum failure, disk/RAM insufficiency, incompatible model format, local role selection, cancellation, multiple installed models with one resident, device benchmark and no cloud inference/network fallback. All installation/setup/operation remain phone-only. No changes to upstream Poki.

## Local inference stability revision (pre-build)

### Audit evidence

- Both reported Qwen requests loaded weights and reached generation, but the old chat route sent 35,783 and 52,718 bytes of agent context even for small tasks; memory warnings preceded cancellation or process restart. No tool call was observed. This is consistent with memory pressure during template preparation/prefill, but the exact iOS termination reason is not established without Analytics Data / a JetsamEvent or crash report.
- Chat and decision/senses inference shared the same serialized MLX path. Dropping the cached reference on a warning did not cancel or await the in-flight generation. The old transport's 64 KB guard was not a token budget, and the first text was hidden until a complete provider response.
- Account tool dispatch previously worked on the target device, including recovery from `not_sent`; this revision keeps the account engine and actual permission gates intact. Account behavior needs a new regression pass.

### Implemented in source

- Explicit `/chat` and `/act` routing with conservative automatic recognition of arithmetic and common questions. Plain chat uses real local weights, no phone preparation, agent tools, connectors, or HTTP provider; streams visible text at up to four updates per second and retains at most two small preceding conversational pairs. Attachments/continuations remain on the agent path. Ambiguous requests remain agent tasks.
- New local agent iterations use fresh task context and a compact safety prompt, exposing only the selected on-device tool set. No external browser tools or store lookup. Full tool schemas and latest evidence are preserved; older large observations are abbreviated. If the fully rendered native template exceeds 4,096 tokens, stop instead of silently truncating critical data. Output is capped at 512 tokens, plain chat at 384. Automation still validates the complete tool call with the existing Pi agent before dispatch.
- Check process-available memory at load and after loading, and poll once per second during load/generation. Conservative initial thresholds: weights bytes + 768 MiB before a cold load, 384 MiB headroom while active, cancel on critical thermal state or memory warning, 15-second cooldown after pressure. Thresholds are advisory and need to be calibrated on the physical device. Release weights after each request, constrain MLX free-cache reserve to 64 MiB when MLX is directly importable, use 128-token prefill chunks, and explicitly drain/clear the pinned ChatSession before the next request. These trade warm-call speed for stability. KV quantization and larger context are deferred until per-model/device tests.
- Always record critical inference stages and sampled available RAM, MLX memory (if accessible), thermal state, exact rendered prompt token count, first output latency, generation counts/timings and cancellation in bounded local metadata. Atomic Application Support trace and active-inference marker survive ordinary process restarts; the marker means interrupted, not necessarily jetsam. No raw prompts, screenshots, credentials or hidden reasoning intentionally logged. Debug mode adds detailed task/tool events. Share trace in the existing diagnostics view. No placeholder claimed to be a crash report.
- Validation in Chat diagnostics runs real local weights on 1+1 and a structured find_app candidate, without dispatching any tool, then reports and logs results. A format pass is not a native automation pass. Additional Swift XCTest cases cover routing, memory thresholds, thinking-tag filtering and tool allowlist. The offline structural checker (`python scripts/check-local-inference-source.py`, requires PyYAML) checks workflow YAML and shell syntax plus source invariants. The source snapshot was tested without a Swift compiler or Xcode; simulator/device tests remain unexecuted.
- Removed custom timeouts from the three fork workflows (including job-level overrides), left manual dispatch only, and disabled cancel-in-progress. GitHub's own hosted execution and queue policies still apply. No Actions run or IPA build authorized by this revision.

### Next physical-device gate (after explicit build approval)

1. Install an authorized signed candidate without replacing the working upstream app if possible. Start with Qwen3 1.7B, record validation from Chat diagnostics; repeat with Qwen3.5 2B and fresh diagnostics. Record any memory warning or refusal, not just success.
2. In airplane mode with models already downloaded and native local connection configured: `1+1`, `/chat Explain gravity in one sentence`, cancel during generation, retry, ten sequential short prompts, then longer bounded prompts. Verify streaming, visible error on refusal, and no process restart. Check iOS Settings > Privacy & Security > Analytics & Improvements > Analytics Data for Poki/JetsamEvent if an exit occurs.
3. Run `/act Open Calculator`, then `/act Open Calculator, enter 123 × 45, and leave the result displayed`. Confirm on-screen 5535 instead of only trusting completion text. Try Clock, permission rejection, task cancellation, unknown app, and refusal to bypass mandatory approval. Verify tool error recovery with no unsafe replay. Check a cloud-selected task separately.
4. Only proceed to app-specific saved workflows and prolonged usage once local chat and native control pass independently. On-device process limits vary; a sustained run is not yet certified. Offline setup after reboot, device pairing and native automation availability remain separate gates.

### Separate llama.cpp feasibility assessment (not integrated)

The upstream project provides an iOS SwiftUI example and an XCFramework integration path (https://github.com/ggml-org/llama.cpp/blob/master/examples/llama.swiftui/README.md and https://github.com/ggml-org/llama.cpp/blob/master/docs/xcframework.md). GGUF is different from current MLX safetensors; each model requires a separately reviewed compatible GGUF artifact, provenance, license and hash. A pinned llama.cpp binary/source build plus existing Poki AGPL-3.0 obligations and third-party notices must be reviewed before integration (llama.cpp itself is MIT; model licensing is separate). Use a separate backend adapter without changing Pi permission checks or adding a network listener. Compare small quantized Qwen GGUF CPU/Metal inference with MLX at equal token budgets; measure actual headroom, time-to-first-token, throughput, format correctness, thermal behavior, cancellation/drain and 30-minute repeat tests. Runtime support for the exact device/iOS version, GPU kernels, Qwen3.5 architecture, tool templates and signing is not established by the example. Do not add a second resident runtime, dependency, IPA build or cloud fallback until the current baseline is validated and the owner approves the separate experiment.
