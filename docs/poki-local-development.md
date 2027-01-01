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
