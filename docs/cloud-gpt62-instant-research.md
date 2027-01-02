# GPT-6.2 Sol Instant: ChatGPT plan access research (2027-01-02)

Research record for turn 22. Sources are official OpenAI documentation unless marked as third-party.
This file records facts only; it does not claim that Poki has verified any live account behaviour.

## Official route for open-source and locally hosted apps

- OpenAI Developers, "Sign in with ChatGPT" token sharing for open-source apps:
  https://developers.openai.com/siwc/token-sharing-open-source
- Authorization URL: https://auth.openai.com/api/accounts/authorize
- Parameters include `client_id=dynamic_agent_client`, `agent_name_hint`, a stable
  `ext_agent_host_id`, PKCE S256, and a loopback redirect on `127.0.0.1` only (no localhost).
  `localhost` is not accepted.
- Scopes: `openid profile email offline_access resource.invoke chatgpt.tokens.use.direct`.
- Token exchange: https://auth.openai.com/api/accounts/oauth/token with no client secret.
- After exchange, check the granted scopes for `chatgpt.tokens.use.direct`. A successful sign-in
  alone does not prove that this scope was granted.
- This is the documented route for open-source and locally hosted apps. It is not the Codex CLI
  sign-in route that Poki uses today.

## Models

- `GET https://api.openai.com/v1/models` with the bearer token.
- Keep only entries with `visibility: "list"`.
- Pass the entry's `slug` as the request `model`.
- The returned list is a catalog, not proof that the signed-in account can use every entry.

## Inference

- `POST https://api.openai.com/v1/responses` with `store: false` and `stream: true`.
- Input is an array containing the full context on every request. Do not use
  `previous_response_id`.
- Do not send system message items. Use `instructions` or developer messages instead.
- Unsupported fields: `background`, `conversation`, `max_output_tokens`, `max_tool_calls`,
  `metadata`, `moderation`, `multi_agent`, `prompt`, `prompt_cache_retention`,
  `safety_identifier`, `temperature`, `top_logprobs`, `top_p`, `truncation`, `user`.
- Tools go in a namespace or an `additional_tools` item. No hosted tools, image generation, file
  search, Code Interpreter, computer use, MCP, or `tool_search`.
- Do not point this flow at `chatgpt.com` `backend-api` endpoints.

## "Instant" is not a model ID

- `GPT-6.2 Sol` has model ID `gpt-6.2-sol`.
- "Instant" is a quick-reply level of that model in the ChatGPT app. It is not a separate model ID.
- The plan Responses route lists effort values `low`, `medium`, `high`, `xhigh`, `max`; `none` is
  rejected.
- There is no official `instant` effort value and no Instant model ID.
- A third-party live catalog (models.dev) lists `low` through `max` for this route.
- A mid-conversation reasoning change returned HTTP 400
  `subscription_sharing_unsupported_capability` on 2026-12-20 in the reported test.
- Never ship a hidden Instant guess. Never call `low` Instant.

## Usage and limits

- Text chats on Instant are unlimited inside ChatGPT and Codex only, subject to abuse safeguards.
- Higher reasoning, Voice, images and deep research count against the allowance.
- Third-party app plan requests "use your plan's included allowance or applicable credits available
  under your plan" (OpenAI Help Center, article 20001542).
- Personal plans can let apps use credits after limits if the user allowed it.
- OpenAI says it does not silently switch a request to another billing path. Errors stop inference.
- Key error codes:
  - `subscription_sharing_usage_limit_exceeded`: HTTP 429. Pause inference and link the user to
    ChatGPT settings → Usage.
  - `subscription_sharing_usage_unavailable`: HTTP 503. Bounded backoff.
  - `subscription_sharing_unsupported_capability`: HTTP 400. Read `error.param`.
  - `subscription_sharing_route_not_supported`: HTTP 403.
  - `subscription_sharing_user_not_eligible`: HTTP 403.

## Bottom line

Through official sources, unlimited GPT-6.2 Sol Instant is not shown to be available to
third-party apps. The open-source token-sharing route uses the plan's included allowance or
credits. Therefore Poki must not label `low` as Instant, must not add an Instant model ID, and must
not claim unmetered cloud inference.
