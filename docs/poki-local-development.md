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
