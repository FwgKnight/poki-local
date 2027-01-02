# Poki knowledge backup format (turn 14)

Status: `IMPLEMENTED_UNVERIFIED` (Swift source only; no iPhone build yet).

## Store

`LocalMemoryStore` is the one memory system. It grew from schema version 1 to 2:

- 18 kinds, kept apart by `LocalMemoryKind.rawValue` (the old 8 plus 10 new knowledge kinds):
  `general_user_memory`, `app_knowledge`, `skill`, `navigation_knowledge`, `visual_knowledge`,
  `task_history`, `good_strategy`, `failed_strategy`, `correction`, `recorded_macro`,
  `model_performance`, `model_config`, `user_preference`, `experimental_knowledge`,
  `training_dataset`, `diagnostic_history`, `conversation_summary`, `user_note`.
- Each record: id, kind, title, text, tags, appBundleID, importance, createdAt, updatedAt,
  disabled, profile, schemaVersion, platform, approvedForUse.
- The same `DefaultsMemoryPersistence` / file-backed storage is used. A new app build does not
  clear it. Records stay readable when the model changes because they are not tied to a model.
- Version 1 files and records load and migrate in memory to version 2 (profile `production`,
  platform `ios`, schema 2) and are saved back without dropping anything. Newer versions are
  refused with a clear error.

## Profiles

Built-ins: Production, Experimental, Clean Slate. Users can create, copy, rename, delete custom
profiles. Experimental cannot write Production; `promote(recordID:check:)` moves one record from
Experimental to Production only when the check returns nil. Clean Slate returns no learned
knowledge to prompts and deletes nothing.

## Backup file: `Poki-Knowledge-Backup.zip`

Stored (uncompressed) ZIP with real CRC32 and central directory, path traversal and duplicate names
refused, 200 MiB total limit.

Plain entries:

- `manifest.json`:
  `format` (`poki-knowledge-backup`), `schemaVersion` (1), `pokiBuild`, `platform`, `createdAt`
  (ISO 8601), `contents` (sorted paths), `recordCounts` (by kind), `files` (path, sha256, bytes),
  `archiveChecksum`, `encrypted`.
- `records.json` (array of records), `profiles.json` (array of profiles).

Encrypted entries: `manifest.json` with `encrypted=true` plus `encrypted.bin`. No plaintext records
file is written.

`archiveChecksum` = SHA-256 hex of this canonical text:
`format=...|schema=...|build=...|platform=...|created=...|encrypted=...|contents=<sorted,>|counts=<kind:count; sorted>|files=<path:sha256:bytes; sorted>`.

Export selections: all, one kind, one profile, one app (bundle id), macros, strategies, datasets,
model configs, benchmark results. Import: whole backup or part, merge or replace, named checkpoint.

## Encryption

Optional passphrase. Key derivation: PBKDF2-HMAC-SHA256, 120,000 iterations, random 16-byte salt
(stored base64). Cipher: AES-256-GCM with random nonce, combined sealed box base64 in `combined`.
Envelope JSON: `kdf`, `iterations`, `salt`, `combined`. A wrong passphrase or changed bytes fails
the GCM tag and reports `wrongPassphraseOrCorrupt`; the plaintext is never returned.

## Secret scan

Before export and again on import, title/text/tags are scanned for private keys, certificates,
passwords/passcodes, API keys, access/refresh/auth tokens, bearer tokens, `sk-...` keys, session
cookies and signing identity/provisioning data. Any match refuses the whole export/import. Error
text names the record id and secret kind only, never the secret value.

## Validation, permissions, migration

- Import checks ZIP structure, every file checksum and size, the whole-archive checksum, format,
  schema version (newer refused, older migrated) and record validation before writing anything.
- Imported `skill` and `recorded_macro` records always get `approvedForUse=false`. No record grants
  a tool permission. A restored backup does not restore old permissions; the owner calls
  `approveRecord(id:)` to use a skill or macro.
- Cross-platform metadata (`platform`: `ios`, `windows`, `android`, `any`) is kept through export
  and import.

## iOS Files export

`LocalKnowledgeBackupView` (behind `poki.local.knowledge.enabled`, default off) uses SwiftUI
`.fileExporter` to save `Poki-Knowledge-Backup.zip` through the Files document picker, so the file
survives app deletion, and `.fileImporter` to read one back. Needs the iPhone build to verify.

## Backups

`LocalKnowledgeBackupManager` writes automatic backups on a schedule (default 24 h), one before
each upgrade, named manual checkpoints, and a safety checkpoint before every restore. Automatic
and pre-upgrade backups follow a retention count (default 10); named checkpoints are kept.
Rollback restores a named checkpoint or backup into the store with replace mode.
