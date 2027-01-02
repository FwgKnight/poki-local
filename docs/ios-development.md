# iOS development

Baseline: branch `local-debug`. Target: iPhone 16 Pro Max, iOS 27.2.1, Xcode 27.x, unsigned
external IPA built by the manual workflow and signed by the owner's signing arrangement.

Related documents: [poki-local-development.md](poki-local-development.md) (design and audit),
[poki-local-master-roadmap.md](poki-local-master-roadmap.md) (roadmap),
[physical-iphone.md](physical-iphone.md), [device-test-checklist.md](device-test-checklist.md),
[testing.md](testing.md), [diagnostics.md](diagnostics.md).

## Local inference path (current source)

1. `ChatModel.swift` routes plain questions (`1+1`, greetings, `/chat ...`) to the lightweight
   local path. No agent tools, connectors, screenshots or web calls initialize there.
2. `LocalMLXChatTransport` is an in-memory `ProviderHTTPClient`. It uses the reserved host
   `poki-local.invalid`; it never opens a socket and never falls back to a cloud provider.
3. `BacktapeModel.respond` serializes runs, checks file audit, memory headroom and thermal state,
   picks a context profile, loads the MLX `ModelContainer`, creates a `ChatSession`, streams
   text, drains and clears the session, and releases weights between runs.
4. `BacktapeTokenizer` counts real tokens from the template and enforces the profile's input
   token limit. Bytes are never used as a token count.

## Context profiles (new)

| Profile | Input token limit | Reserved output | Working reserve above weights |
| --- | --- | --- | --- |
| Minimal | 512 | 128 | 0 MiB |
| Conservative | 1,024 | 256 | 128 MiB |
| Balanced | 2,048 | 384 | 384 MiB |
| Extended | 4,096 | 512 | 896 MiB |

`LocalInferencePolicy.recommendedProfile` picks the largest profile that fits after loading,
given `minimumHeadroom` (384 MiB) plus the profile's working reserve. `LocalPressureGuard`
refuses a repeat of the same or larger profile after memory pressure and enforces a 15 s
cooldown. A smaller profile is allowed. Values are conservative estimates and need calibration
on the iPhone.

## Progressive isolation (new)

Chat diagnostics → "Run inference isolation" runs
`LocalInferenceIsolation.run` over the 12 stages in order:
configParse → tokenizerLoad → tokenization → weightLoad → tensorAllocation → prefill →
singleToken → multiToken → gpuSync → decode → streaming → unload.
The report names the first failing stage and records elapsed time, headroom and MLX peak per
stage. It uses no tools and no network. Stage results are metadata only.

## Physical-device gate (still open)

1. Install the owner-signed external IPA; start with Qwen 3 1.7B.
2. Run isolation in Chat diagnostics. Export JSON/CSV/TXT. Check iOS Analytics Data for a
   JetsamEvent if the app exits.
3. Test cold and warm "What is 1+1?", "Say hello.", "Return the number 7.",
   "What is the capital of France?", "Explain gravity in one sentence.", then cancellation,
   ten short prompts, and `/act Open Calculator` with on-screen verification of 5535.
4. Only then try Qwen 3.5 2B and longer tasks.

Until a physical device runs these, every Swift change here is `IMPLEMENTED_UNVERIFIED`.
