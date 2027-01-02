# Cloud inference routing and Instant usage audit (turn 22, 2027-01-02)

Detailed audit for the owner's assignment POKI — GPT-6.2 SOL INSTANT ROUTING AND USAGE AUDIT.
Audit is read-only for cloud traffic: no cloud request, no paid API call and no plan usage was
started. Line numbers refer to the turn 22 source tree.

## 1. Answer in plain words

- **Current routing:** Poki iOS sends ChatGPT plan chat through the signed-in Codex path to
  `https://chatgpt.com/backend-api/codex/responses` (test fixture
  `native/ios-app/PokiTests/ChatGPTResponsesTests.swift:53`), with model
  `gpt-6.1-terra` by default for a new ChatGPT account and `gpt-6.2-sol` selectable. The
  separate OpenAI API-key path posts to `https://api.openai.com/v1/responses`
  (`native/ios-app/Poki/Chat/OpenAIClient.swift:23`). Poki Windows has no cloud inference
  client at all.
- **Does Poki waste metered reasoning?** The current code does not skip from an unlimited
  mode to metered reasoning, because there is no verified Instant mode. Under the ChatGPT plan
  path every cloud request can use the plan's included allowance or applicable credits. For
  reasoning models such as `gpt-6.2-sol`, Poki explicitly requests effort `low`
  (`PiLoop.swift:66-71, 565`); it also spends one background request on the same model to name
  the session (`ChatModel.swift:848`, `SessionNamer.swift:15`). That is usage the owner may
  consider wasteful, but OpenAI does not document it as Instant or as unmetered.
- **Is genuine Instant accessible?** **No, not through documented third-party integration.**
  Official docs publish `gpt-6.2-sol`, not an Instant model id, and the plan Responses route
  accepts `low`, `medium`, `high`, `xhigh`, `max`, not `none` or `instant`. "Instant" is a
  ChatGPT app quick-reply level. See `docs/cloud-gpt62-instant-research.md`.
- **Unlimited Instant?** Official docs say text chats on Instant are unlimited inside ChatGPT and
  Codex only. Third-party app plan requests use the plan's included allowance or applicable
  credits. OpenAI says it does not silently switch billing paths; errors stop inference.
  Poki must not claim unlimited Instant or unmetered inference.
- **No hidden Instant guess was added.** No `instant` model id or effort was added. No `low` is
  labelled Instant.

## 2. Existing implementation audit

### Authentication and capabilities

- The official open-source authorization URL is https://auth.openai.com/api/accounts/authorize
  with `client_id=dynamic_agent_client`, `ext_agent_host_id`, PKCE S256, loopback `127.0.0.1`
  only and scope `chatgpt.tokens.use.direct` (`docs/cloud-gpt62-instant-research.md`).
- Models and providers: `native/ios-app/Poki/Chat/ModelKeys.swift:5-13` defines
  `anthropic, openai, chatgpt, deepseek, gemini, openrouter, custom`.
- ChatGPT sign-in uses the embedded Codex app server RPCs `account/login/start`,
  `account/read`, `account/logout` (`Voice/CodexVoice.swift:242, 232, 197`). Browser sign-in
  checks the `auth.openai.com/oauth/authorize` URL and loopback redirect
  `http://127.0.0.1:1455/auth/callback` (`Voice/CodexVoice.swift:252-258`). Device-code sign-in
  uses `auth.openai.com/codex/device` (`Voice/CodexVoice.swift:264-265`).
- Stored Codex credentials require `auth_mode == "chatgpt"`, access token, refresh token and a
  decodable id token (`Chat/CodexAccount.swift:270-273`). The account id claim
  `chatgpt_account_id` is read for the `chatgpt-account-id` header
  (`Chat/CodexAccount.swift:293-301`, `Chat/ModelCatalog.swift:465-471`).
- The legacy text sign-in refresh calls `/api/accounts/oauth/token`; the test fixture checks the
  path and a `chatgpt.tokens.use.direct` scope value
  (`PokiTests/ChatGPTSignInTests.swift:10, 184`). The production refresh helper
  `refreshOpenAIChatGPTToken` is called at `Chat/ChatGPTLogin.swift:218`; its implementation is
  outside this repository.
- **Gap:** this is the Codex CLI sign-in route (`originator=codex_cli_rs`,
  `Voice/CodexVoice.swift:258`), not the documented open-source route with
  `client_id=dynamic_agent_client`, `ext_agent_host_id`, PKCE S256 and explicit
  `chatgpt.tokens.use.direct` scope check. Poki does not check granted scopes at sign-in, and does
  not use `GET api.openai.com/v1/models` for the ChatGPT plan list.
- Model discovery: OpenAI API key uses `GET https://api.openai.com/v1/models`
  (`Chat/ModelCatalog.swift:424`); ChatGPT plan uses
  `GET https://chatgpt.com/backend-api/codex/models?client_version=0.164.0`
  (`Chat/ModelCatalog.swift:463-471`). Both drop entries whose `visibility` is not `"list"`
  (`Chat/ModelCatalog.swift:197`). The list is a catalog, not proof of access.

### Endpoints and request parameters

- Direct OpenAI API-key client (not ChatGPT account):
  `OpenAIClient.swift:23` posts to `https://api.openai.com/v1/responses`. Body includes `model`,
  `instructions`, `input`, `tools`, `parallel_tool_calls: false`, `reasoning.effort`,
  `max_output_tokens`, `prompt_cache_key` and `store: false` (`OpenAIClient.swift:82-95`).
  Reasoning is forced: `none` for fast no-thinking models, else `low`
  (`OpenAIClient.swift:25-40`). This path uses API billing, not the ChatGPT plan.
- ChatGPT account chat: model mapping picks `openai-codex` when a Codex token exists
  (`ModelKeys.swift:238`), credential comes from the Codex token (`ModelKeys.swift:729-731`),
  and PiLoop wraps the transport in `ChatGPTAccount.ResponsesClient`
  (`PiLoop.swift:592-594`). The underlying `openai-codex` provider is from PiSwift; the response
  endpoint in the test fixture is `https://chatgpt.com/backend-api/codex/responses`
  (`ChatGPTResponsesTests.swift:53`). The ChatGPT Responses client retries 408/429/502/503/504
  and network failures up to 2 times before body bytes arrive, maps 401 to sign-in required, and
  redacts private body text (`Chat/ChatGPTLogin.swift:31-125`).
- Response transport streams SSE; metadata-only diagnostics see the completed response.
  `ModelRequestJSON.stablePayload` only sorts JSON keys and function arguments
  (`Chat/ModelRequestJSON.swift:10-79`); it adds no reasoning field.
- `sessionCacheKey` forwards `sessionId`/`prompt_cache_key` only for official OpenAI and ChatGPT
  paths, not custom gateways (`PiLoop.swift:280-296`).
- `PiLoop` reasoning: `defaultThinkingLevel` returns `.off` for fast no-thinking models
  (`gpt-6.1-terra`, `gpt-6-luna`, `gpt-5-nano`, `gpt-4o-mini`), else `.low` for reasoning models
  (`PiLoop.swift:52-71`). For fast models when thinking is off, `openAITerraOffOptions` forces
  `reasoning: {"effort": "none"}`, strips encrypted reasoning and removes a Codex
  `configuration_update` fallback item (`PiLoop.swift:77-120`, applied at `PiLoop.swift:565`).
  For `gpt-6.2-sol`, the default is explicit `low`. The bundled setup comment says GPT-6.2 rejects
  `none` (`ModelCatalog.swift:664-665, 683`).
- PiSwift SDK default: the SDK builds the provider payload from selected model and thinking
  level. Poki sets the thinking level explicitly before the request. No middleware adds a
  reasoning parameter; only the two explicit paths above touch it.
- No `service_tier` field is set by the iOS chat path. (The separate Mac `agent/` defaults to
  `service_tier=priority`/Fast; `agent/model-config.mjs:4`, `agent/README.md:52`.)

### Default model and routing lifecycle

1. Signed-in ChatGPT sets `ModelKeys.selectedProvider = .chatgpt` after sign-in
   (`Chat/ChatGPTLogin.swift:309`).
2. `ModelKeys.model(for:)` returns the saved model only if it is enabled, else the first
   available, else the first built-in (`ModelKeys.swift:513-518`). First ChatGPT built-in is
   `gpt-6.1-terra` (`ModelKeys.swift:100-105`). Default enabled set is
   `gpt-6.1-terra` and `gpt-6.2-sol` (`ModelCatalog.swift:11-19`).
3. `ChatModel.preparedSend` takes the selected provider and model (`ChatModel.swift:830, 839`).
   Plain chat and agent tasks both use PiLoop (`ChatModel.swift:877-884`). Direct OpenAI key
   anthropic-style chat is only taken for `.anthropic`/`.openai` keys, not `.chatgpt`
   (`ChatModel.swift:860`).
4. First message also starts a background `SessionNamer` on the same provider and model with no
   tools (`ChatModel.swift:848`, `Sessions/SessionNamer.swift:15-25`). That is a second cloud
   request and can use plan allowance.
5. `PiLoop` builds the agent stream, sets reasoning options, wraps diagnostics, and calls
   `streamSimple`; streaming runs until `messageEnd`/tool calls (`PiLoop.swift:560-650`, `716-787`).
6. On failure, `PiLoop.run` returns `.failed`; no automatic paid or stronger-model retry was
   found (`PiLoop.swift:759-771`). Model fallback happens only when a saved model is unavailable
   or disabled (`ModelKeys.swift:513-518`, `ModelCatalog.swift:75-77`). Voice backend fallback
   tries selected OpenAI model, then `gpt-6.1-terra`, then `gpt-6.2-sol`
   (`Voice/VoiceLocalExecutor.swift:400-410`).
7. Local Only gate blocks every cloud/account provider (`Runtime/LocalIntegration.swift`,
   tested in `CloudRequestDiagnosticsTests.testLocalOnlyModeStillBlocksEveryCloudProvider`).

### Windows and other integrations

- `windows/poki-core/src/inference.rs:1-6, 157-160` defines a local-provider trait and says a
  provider must never fall back to cloud inference silently. `windows/poki-inference/src/lib.rs`
  has only unavailable/CPU stub/mock providers and explicitly no cloud.
- The Windows Tauri shell and CLI have no OpenAI/ChatGPT client, no auth, no model discovery and
  no cloud request path. The README and package text say no cloud inference is used unless the
  user selects it, but no cloud client exists yet. Therefore **Windows currently consumes zero
  cloud allowance**. This audit adds a diagnostics view/report that says cloud inference is not
  implemented on Windows; it does not add cloud inference.
- The separate Mac `agent/` uses `gpt-6.1-terra`, `low` reasoning and Fast
  (`service_tier=priority`) with pi's OAuth credentials (`agent/pi-session.mjs:76-120`). It is
  outside the iOS/Windows app path and was not changed.

## 3. Instant findings

- No official Instant model id or `instant` effort value exists. `gpt-6.2-sol` is the model id.
  The official plan Responses route allows `low, medium, high, xhigh, max`; `none` is rejected.
- Poki's model list contains no Instant id (`ModelKeys.swift:100-105`), and no Instant mode UI
  exists. The only `SpeedOptions.instant` is the local Quick Requests switch.
- The official third-party app UI guideline that shows Instant is for the ChatGPT app UI, not a
  different model API. The inference docs do not list `instant`. There is no conflict to resolve
  by guessing: Instant is not exposed as an inference parameter.
- A third-party catalog models.dev lists `low..max`, and a reported mid-conversation effort
  change returned 400 `subscription_sharing_unsupported_capability`.
- Working sign-in proves authentication only, not unlimited inference.

## 4. Controlled verification matrix

All tests below are **NOT_RUN_PENDING_OWNER_APPROVAL**. They would consume plan allowance or
API credits if run. Do not run them without explicit owner authorization. Use a disposable
conversation and record only metadata, never prompt/reply text.

| ID | Configuration | Requested model / reasoning | What to record | Status |
| --- | --- | --- | --- | --- |
| T1 | Existing Poki default (ChatGPT sign-in, new chat) | `gpt-6.1-terra`, `reasoning.effort=none` forced by `openAITerraOffOptions` | requested/actual model, returned reasoning metadata, latency, tokens/total, usage allowance error/impact, whether accepted | NOT_RUN_PENDING_OWNER_APPROVAL |
| T2 | GPT-6.2 Sol with reasoning omitted | `gpt-6.2-sol`, omit `reasoning` entirely | same, plus server-side default reasoning metadata if returned | NOT_RUN_PENDING_OWNER_APPROVAL |
| T3 | Explicit Instant selection if supported | `gpt-6.2-sol` or any id, effort `instant` | expect rejection; record exact error code/param. No hidden guess | NOT_RUN_PENDING_OWNER_APPROVAL |
| T4 | Lowest supported reasoning config | `gpt-6.2-sol`, effort `low` (not Instant) | returned model/reasoning, token usage, allowance impact; do not label Instant | NOT_RUN_PENDING_OWNER_APPROVAL |
| T5 | Automatic model selection | omit model or use provider auto route if available | actual returned model, reasoning metadata; whether model differs from requested | NOT_RUN_PENDING_OWNER_APPROVAL |
| T6 | Explicit model selection | `gpt-6.2-sol` via selected model | actual serving model vs requested; server model string | NOT_RUN_PENDING_OWNER_APPROVAL |
| T7 | Conversation continuation | same conversation, full input array, no `previous_response_id`; compare Codex path and documented `/v1/responses` path if authorized | context handling, actual model, latency, tokens, errors | NOT_RUN_PENDING_OWNER_APPROVAL |
| T8 | Reasoning change inside an existing conversation | `gpt-6.2-sol` start `low`, then change to `medium` or omit `none` | expect 400 `subscription_sharing_unsupported_capability` if route rejects; read `error.param` | NOT_RUN_PENDING_OWNER_APPROVAL |
| T9 | Unsupported fields probe (if authorized) | send `previous_response_id` or `max_output_tokens` to documented open-source route | record 400 code/param; not a paid test unless owner approves | NOT_RUN_PENDING_OWNER_APPROVAL |
| T10 | Official open-source SIWC route capability check | `client_id=dynamic_agent_client`, PKCE S256, loopback `127.0.0.1`, check granted scopes for `chatgpt.tokens.use.direct`; read-only model list | granted scopes, `GET /v1/models` visibility/slug catalog, whether plan sharing is eligible. No inference until approved | NOT_RUN_PENDING_OWNER_APPROVAL |

## 5. Limits: Poki vs OpenAI

Poki-caused limits and choices:
- Poki uses the Codex sign-in route, not the documented open-source token-sharing route.
- Poki sends explicit `low` for `gpt-6.2-sol`; it cannot select Instant because no official
  parameter exists.
- Poki defaults to `gpt-6.1-terra` and sends explicit `none` on that fast path; it does not
  offer a verified Instant option.
- Session naming spends an extra same-model request.
- Poki diagnostics previously fell back to the requested model name without marking it
  unverified. Turn 22 fixes that marking.
- Windows has no cloud path yet, so it has no parity with iOS cloud chat.

OpenAI/provider limits:
- No official Instant model id or effort parameter for third-party apps.
- Plan Responses route supports `low..max`; `none`/mid-conversation changes can be rejected.
- Third-party app usage uses plan included allowance or credits; unlimited Instant applies only
  inside ChatGPT and Codex.
- Official open-source route requires `127.0.0.1` loopback (not `localhost`), PKCE S256, scope
  `chatgpt.tokens.use.direct`, `store:false`, `stream:true`, full context each request, no
  `previous_response_id`, no system message items, and no hosted tools/MCP/file search/computer
  use/image generation/tool_search.
- Error codes in `docs/cloud-gpt62-instant-research.md` stop inference; there is no silent
  billing switch.

## 6. Recommended changes and remaining verification

Recommended now (source only, no cloud calls):
- Keep cloud routing metadata-only and mark every server field verified only when present in the
  response; mark metering/allowance as not verified. Turn 22 implements this.
- Never label `low` or any non-verified route as Instant or unlimited. Never add a hidden Instant
  id.
- Keep explicit user model selection and no automatic paid/metered escalation. A future
  Instant-first mode should be added only after T10/T3/T4 prove a genuine Instant configuration;
  it must block automatic escalation, allow explicit owner-authorized escalation, return to
  Instant after it, preserve context, and fall back to local AI rather than paid inference.
- Consider removing the background SessionNamer cloud request or making it opt-in if the owner
  wants to conserve plan allowance. Not changed here because it is existing product behaviour.
- On a separate approved change, consider migrating to the documented open-source SIWC route
  with `client_id=dynamic_agent_client`, `ext_agent_host_id`, loopback 127.0.0.1, PKCE S256 and
  granted-scope verification. Do not rebuild authentication without owner approval.

Remaining verification:
- Run the matrix above with owner approval (or explicit confirmation that plan usage is allowed).
- Check real returned model/reasoning metadata and allowance errors on the owner's account.
- Verify whether the ChatGPT plan route accepts `reasoning.effort=none` for `gpt-6.1-terra`
  (Poki currently sends it); T1 covers this.
- Test Swift UI on iPhone/Xcode; Linux cannot compile it.

## 7. Turn 22 diagnostic changes (source only)

- iOS `Chat/CloudRequestDiagnostics.swift`: report now records auth method, requested model,
  served model with verified flag, requested effort, confirmed effort with verified flag,
  cloud/local execution, metering status (always "not verified" unless provider reports it),
  usage allowance impact, latency, routing decision, escalation/fallback history, and separate
  verified vs inferred/unavailable field lists. Added bounded in-memory `CloudDiagnosticsLog`.
  Added subscription error guidance for the five documented codes. Metadata only; no prompt or
  reply text. Added `Debug/CloudInferenceDiagnosticsView.swift` and a link in
  `Debug/AdvancedDiagnosticsView.swift`.
- Windows Rust `windows/poki-core/src/cloud_diagnostics.rs`: equivalent metadata report and
  diagnostics lines, honest `windows_unavailable()` status since Windows has no cloud client.
  `poki-cli cloud-diagnostics` prints it; Tauri diagnostics tab calls a `cloud_diagnostics`
  command and shows it. No network, no cloud claim.
