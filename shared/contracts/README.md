# Shared data contracts

Versioned JSON Schemas shared by the iOS edition and the planned Windows edition.
Data only. Changing a schema requires a version bump and a migration note.

- `inference-record.schema.json` — one local inference telemetry record (metadata only).
- `diagnostic-export.schema.json` — bounded history export of inference records.
- `tool-definition.schema.json` — one tool declaration for the unified registry.
- `conversation.schema.json` — conversation with messages.
- `model-metadata.schema.json` — installed model descriptor and compatibility label.
- `model-catalog.schema.json` — versioned model catalog with pinned revision, file list,
  optional SHA-256 per file and compatibility label (turn 5).
- `settings.schema.json` — strict JSON settings file shared by iOS and Windows (turn 5).

Never put prompts, replies, screen content, tool arguments or credentials in diagnostic exports.
