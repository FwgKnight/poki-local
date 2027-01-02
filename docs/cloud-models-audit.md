# Cloud model audit: ChatGPT sign-in and "GPT-6.2 Sol Instant" (turn 11, 2027-01-02)

Audit only. No new cloud model was added. No paid API use was started. Line numbers below refer to
the turn 11 source tree (`native/ios-app/Poki/Chat/...`).

**Turn 22 update (2027-01-02):** newer official docs are recorded in
`docs/cloud-gpt62-instant-research.md`. They describe the official open-source token-sharing route
(`client_id=dynamic_agent_client`, PKCE S256, loopback `127.0.0.1`, scope
`chatgpt.tokens.use.direct`), the plan Responses route (`low..max`, no `none`/`instant`), and why
third-party app usage still uses the plan allowance or credits. `Instant` remains not a model id
and not an effort value; unlimited Instant is limited to ChatGPT and Codex. The full turn 22
routing audit and test matrix are in `docs/cloud-inference-routing-audit.md`.

## Answer in plain words

**No: "GPT-6.2 Sol Instant" is not a reachable model ID through Poki's ChatGPT sign-in today.**

- OpenAI's own model documentation lists **GPT-6.2 Sol** with model ID `gpt-6.2-sol`. It does **not**
  list a separate model called "GPT-6.2 Sol Instant". "Instant" appears in the ChatGPT help pages as
  a quick-reply mode/level in the ChatGPT app, not as a model ID in the API model list.
- Poki's ChatGPT sign-in path asks the provider for the plan's model list and keeps the models the
  provider marks visible. Poki's built-in fallback list for the ChatGPT account has only
  `gpt-6.1-terra`, `gpt-6.2-sol`, `gpt-6.2-astra` and `gpt-6.1-sol` (`ModelKeys.swift:100-105`).
  There is no `instant` id, no mode field and no reasoning-level UI anywhere in the cloud path.
- Therefore Instant is not shown to be available through the authorized integration. It is not
  proven to be "excluded only by Poki's own lists": the provider's public documentation does not
  publish an Instant model ID or say that a third-party app can select Instant. This is a provider
  limitation as far as the official sources show. Not officially stated: whether the provider's
  private backend accepts some hidden id for Instant for Codex-sign-in clients. That is an
  assumption, not a fact.
- The owner's subscription can be used in third-party apps only when the app is a participating
  app and the user approves sharing the plan allowance ("Sign in with ChatGPT"). This is not
  unlimited use: requests use the plan's included allowance or applicable credits, and the API
  platform is billed separately. Poki does not claim unlimited Instant use.

## Sources checked (accessed 2027-01-02)

| Source | Date on page | What it says |
| --- | --- | --- |
| OpenAI Developers, GPT-6.2 Sol model page: https://developers.openai.com/api/docs/models/gpt-6.2-sol | No date shown | "Model ID: `gpt-6.2-sol`." |
| OpenAI Developers, All models: https://developers.openai.com/api/docs/models/all | No date shown | Lists GPT-6.2 Sol and ID `gpt-6.2-sol`; no "GPT-6.2 Sol Instant" entry. |
| OpenAI Help Center, "Choosing a model in ChatGPT": https://help.openai.com/en/articles/20001354-choosing-a-model-in-chatgpt | No date shown | "For a quick reply, use **Instant**." Describes GPT-6.2 Sol and Instant separately; Instant is a mode in ChatGPT. |
| OpenAI Help Center, "Using your ChatGPT plan in other apps and sites": https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites | "Updated: yesterday" (relative to 2027-01-02) | Go/Plus/Pro/Business users can let participating apps use their ChatGPT plan for AI requests; eligible requests use the plan's included allowance or applicable credits. |
| OpenAI Help Center, "Sign in with ChatGPT": https://help.openai.com/en/articles/20001410-sign-in-with-chatgpt | No date shown | A participating tool can separately request permission to use plan usage after sign-in. |
| OpenAI Developers, Codex authentication: https://developers.openai.com/codex/auth | No date shown | Codex supports "Sign in with ChatGPT for subscription access" and API-key usage-based access. Does not by itself allow unrelated third-party apps to use Codex auth. |
| OpenAI Help Center, "What is ChatGPT Plus?": https://help.openai.com/en/articles/6950777-what-is-chatgpt-plus | No date shown | "API usage is separate and billed independently." Sharing the plan allowance requires approval. |

## Existing cloud paths in Poki (audit)

### Providers and model lists

- Provider list: `ModelKeys.swift:7` (`anthropic, openai, chatgpt, deepseek, gemini, openrouter, custom`).
- Hardcoded built-in chat model IDs:
  - `ModelKeys.swift:83-86` Anthropic (`claude-sonnet-5-5`, `claude-opus-5-5`, `claude-haiku-5-5`).
  - `ModelKeys.swift:90-95` OpenAI key: `gpt-6.1-terra`, `gpt-6.2-sol`, `gpt-6.2-astra`, `gpt-6.1-sol`.
  - `ModelKeys.swift:100-105` ChatGPT account: `gpt-6.1-terra`, `gpt-6.2-sol`, `gpt-6.2-astra`, `gpt-6.1-sol`.
  - `ModelKeys.swift:109-112` DeepSeek; `ModelKeys.swift:115-120` Gemini; `ModelKeys.swift:122-128` OpenRouter.
- Default on-models: `ModelCatalog.swift:11-19` (`gpt-6.1-terra`, `gpt-6.2-sol` for OpenAI/ChatGPT).
- Model filter: `ModelCatalog.swift:405-415` (`usable`: `gpt-` or `o` prefix for OpenAI/ChatGPT).
  Provider list is requested and stored at `ModelCatalog.swift:116-176`; discovery drops items whose
  `visibility` is not `"list"` (`ModelCatalog.swift:195-205`).
- ChatGPT model discovery request: `ModelCatalog.swift:462-474`, URL
  `https://chatgpt.com/backend-api/codex/models?client_version=0.164.0`, sent only to `chatgpt.com`
  with the Codex sign-in token and account id (`ModelCatalog.swift:467-471`).
- Bundled setups for ids the PiSwift catalog lacks: `ModelCatalog.swift:663-704`; `gpt-6.2-sol`
  copies `gpt-6.1-sol` (`ModelCatalog.swift:682-683`). No Instant entry.
- No occurrence of an `instant` model ID or Instant mode in `native/ios-app/Poki` (only
  `SpeedOptions.instant`, the local "Quick Requests" switch, `Settings/SpeedOptions.swift:7-10`,
  and unrelated `ContinuousClock.Instant` values).

### Sign-in and request construction

- ChatGPT sign-in and token storage: `ChatGPTLogin.swift:4-40` (`ChatGPTAccount`), token read/refresh
  `ChatGPTLogin.swift:174-188`; `CodexAccount.swift:10-79` reads the Codex Keychain entry.
- Direct OpenAI-key chat client (not the ChatGPT account): `OpenAIClient.swift:7-17`, endpoint
  `https://api.openai.com/v1/responses` (`OpenAIClient.swift:19`). Reasoning effort is forced by
  model name: `none` for fast no-thinking models, else `low` (`OpenAIClient.swift:24-41`), put in
  `reasoning: {"effort": ...}` (`OpenAIClient.swift:83-96`). Tools are OpenAI function tools with
  `strict: false` (`OpenAIClient.swift:88`). `store: false` (`OpenAIClient.swift:94`).
- Pi chat/agent path for every provider, including the ChatGPT account: `PiLoop.swift:514-624`.
  The model is `provider.piModel(model)` (`ChatModel.swift:879-884`), which maps ChatGPT to provider
  `openai-codex` when a Codex token exists (`ModelKeys.swift:234-240`). The ChatGPT transport wraps
  requests in `ChatGPTAccount.ResponsesClient` (`PiLoop.swift:583-586`) and the model id is sent by
  PiSwift as `model.id`; Poki itself sets no model id override.
- Reasoning setting: `PiLoop.swift:52-70` (fast no-thinking models return `.off`; otherwise `.low`
  when the model reasons). `openAITerraOffOptions` (`PiLoop.swift:77-119`) forces `reasoning: {"effort": "none"}` and strips
  `reasoning.encrypted_content` for fast models when thinking is off . This
  is the only forced reasoning setting; it can make a request use less reasoning than the provider
  default for those four model families (`gpt-6.1-terra`, `gpt-6-luna`, `gpt-5-nano`, `gpt-4o-mini`).
- Tools in requests: `PiLoop.swift:646-671` (`prepareRequest`) and `PiLoop.swift:705-710`
  (`availableTools(...) + shelf.tools`). Chat/agent uses the agent tool list; plain local chat uses
  no tools (`ChatModel.swift:1071-1143`). Session naming uses the same model with no tools
  (`SessionNamer.swift:11-26`).

### Plain chat versus agent request

| | Plain chat (cloud) | Agent request (cloud) |
| --- | --- | --- |
| Entry | `ChatModel.swift:830-884` builds the same `PreparedSend`; `PiLoop` runs the agent loop with the plain request | Same `PreparedSend`, task instructions and tools |
| Model | Owner-selected provider/model (`ModelKeys.swift:524-533`); default first available, usually `gpt-6.1-terra` | Same selected model |
| Reasoning effort | Fast no-thinking models `.off` → `effort: "none"`; reasoning models `.low` | Same |
| Tools | The cloud Pi path still passes the agent tool set when it runs as an agent; the local plain-chat path passes tools=0 (`ChatModel.swift:1099`) | Full agent tool list plus task instructions, result cards, memory and shelf tools (`PiLoop.swift:646-710`) |
| Quick Request | Local only (`Settings/SpeedOptions.swift`; `ChatModel.swift:840-842`) | Not used |

### Where a model can be substituted or escalated without the user asking

- `ModelKeys.model(for:)` falls back to the first available or first built-in model when the saved
  id is not enabled `ModelKeys.swift:513-518`. Turning a model off in ModelCatalog can also move
  the chat's selected model to the first remaining one (`ModelCatalog.swift:75-77`).
- `ModelCatalog.enabled` turns on each new default once after an update (`ModelCatalog.swift:38-47`);
  GPT-6.2 Sol was added as a default in this series (`ModelCatalog.swift:40-41, 66`).
- Voice backend model fallback list: `VoiceLocalExecutor.swift:400-404` tries the selected OpenAI
  model, then `gpt-6.1-terra`, then `gpt-6.2-sol`.
- Session naming uses the chat's own selected model (`SessionNamer.swift:11-16`), so it spends plan
  usage on the same model in the background.
- `ModelUses.swift:352-370, 381-412`: the Models page "Chat" pick is the selected provider/model;
  nothing switches to a stronger model automatically after a failure — a failed cloud request ends
  as failed (`PiLoop.swift:759-771`). No paid API fallback was found.
- No hidden model id list, no model escalation on error, and no Instant mode were found. The only
  silent change is the model-list fallback above when a saved id is not available/enabled.

## Decision

Because official sources do not publish a distinct Instant model ID or a documented way for a
third-party app to select Instant, no cloud model was implemented and no Instant-only mode was
added. This is recorded as a provider limitation in `docs/known-issues.md` (KI-023). If OpenAI later
publishes an Instant model id or mode field for API/Codex clients, Poki can add it as an explicit
model choice; it must stay an explicit choice and never silently switch to a paid or limited model.

Turn 22 research: `docs/cloud-gpt62-instant-research.md`. Turn 22 audit and matrix:
`docs/cloud-inference-routing-audit.md`.

## Diagnostics added regardless (turn 11)

- `Chat/CloudRequestDiagnostics.swift`: metadata-only `CloudRequestReport` with provider name,
  requested model, served model when the provider reports it (falls back to requested model),
  reasoning setting, and available usage figures (input, output, total, cached input tokens).
- Wired for Pi/Codex streams with `CloudDiagnosticHTTPClient` (`PiLoop.swift` options chain; reads
  only the completed response metadata, never prompt or reply text) and for the direct OpenAI-key
  client (`OpenAIClient.swift` response metadata). Logged under `cloud-diagnostics`.
- Local-only mode still refuses every cloud/account provider (`LocalOnlyGate.refusal`,
  `Runtime/LocalIntegration.swift:357-372`); test added in `CloudRequestDiagnosticsTests`.
