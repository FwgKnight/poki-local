# Release checklist

Status: development edition. No release is approved by this checklist alone.
Owner approval is required for Alpha/Beta/Stable publication. Zero-cost rule: never enable paid
overages, never buy minutes, check free Actions minutes and macOS 10x multiplier before any run.

## Before any remote build

- [ ] No equivalent workflow run is active (`gh run list` or GitHub API).
- [ ] Free Actions allowance is confirmed for the account. If not confirmed, do not start.
- [ ] Local structural checks pass (`python3 scripts/check-local-inference-source.py`).
- [ ] Workflow stays `workflow_dispatch` only, with no custom timeouts.
- [ ] Branch push is a normal fast-forward commit; no force-push, upstream untouched.

## Before publishing an artifact

- [ ] Artifact names and source commit id recorded.
- [ ] Unsigned `Poki.ipa` clearly labelled unsigned; not claimed installable without signing.
- [ ] `Poki.exe` / portable ZIP only for the native Windows edition, never for Poki Setup.
- [ ] Commit, version, build number, test results, known limitations documented.
- [ ] SHA-256 checksums published with the artifact.
- [ ] No signing keys, credentials, pairing records or model weights in the repo or artifact.
- [ ] Licensing notices preserved (AGPL-3.0, THIRD_PARTY_NOTICES).
- [ ] Physical-device verification is stated separately from compilation success.

## Milestone source ZIP (owner standing rule)

- [ ] Fresh versioned source ZIP from `git archive` of the committed tree.
- [ ] `.sha256` sidecar with the same base name.
- [ ] Top-level `.zip/` with `INDEX.txt` listing name, commit, date, sha256.
- [ ] Build output, caches, `.git`, `node_modules`, model weights excluded.

## Known limitations to state in every release note

- Local inference on a physical iPhone is `EXTERNAL_VALIDATION_PENDING`.
- Windows edition is `NOT_STARTED` (evaluation and contracts only).
- Qwen tool calling is `PARTIAL`; no native automation pass on this build.
- No cloud fallback is used by the local route.
