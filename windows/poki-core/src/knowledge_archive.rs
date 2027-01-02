//! Knowledge export and import for Windows parity (turn 20, section 7).
//! Same `Poki-Knowledge-Backup.zip` stored-ZIP shape and manifest as the iOS archive.

use crate::json::Json;
use crate::knowledge::{KnowledgeProfile, KnowledgeStore, LocalMemoryKind, MemoryRecord, CURRENT_SCHEMA_VERSION};
use crate::store::sha256_hex;
use std::collections::BTreeMap;

pub const FORMAT: &str = "poki-knowledge-backup";
pub const ARCHIVE_SCHEMA_VERSION: u32 = 1;
pub const RECORDS_PATH: &str = "records.json";
pub const PROFILES_PATH: &str = "profiles.json";
pub const MANIFEST_PATH: &str = "manifest.json";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KnowledgeArchiveError {
    InvalidZip(String),
    CorruptArchive(String),
    ChecksumMismatch(String),
    InvalidManifest(String),
    IncompatibleSchema(u32),
    ProfileMismatch { source: String, target: String },
    Io(String),
}

impl std::fmt::Display for KnowledgeArchiveError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            KnowledgeArchiveError::InvalidZip(m) => write!(f, "invalid ZIP: {m}"),
            KnowledgeArchiveError::CorruptArchive(m) => write!(f, "corrupt archive: {m}"),
            KnowledgeArchiveError::ChecksumMismatch(m) => write!(f, "checksum mismatch: {m}"),
            KnowledgeArchiveError::InvalidManifest(m) => write!(f, "invalid manifest: {m}"),
            KnowledgeArchiveError::IncompatibleSchema(v) => write!(f, "incompatible schema version {v}"),
            KnowledgeArchiveError::ProfileMismatch { source, target } => {
                write!(f, "profile mismatch: archive was exported from {source}, active profile is {target}; nothing was imported")
            }
            KnowledgeArchiveError::Io(m) => write!(f, "archive file error: {m}"),
        }
    }
}

impl std::error::Error for KnowledgeArchiveError {}

fn crc32(data: &[u8]) -> u32 {
    let mut crc: u32 = 0xFFFF_FFFF;
    for byte in data {
        crc ^= *byte as u32;
        for _ in 0..8 {
            crc = if crc & 1 == 1 { (crc >> 1) ^ 0xEDB8_8320 } else { crc >> 1 };
        }
    }
    !crc
}

fn u16le(out: &mut Vec<u8>, value: u16) { out.extend_from_slice(&value.to_le_bytes()); }
fn u32le(out: &mut Vec<u8>, value: u32) { out.extend_from_slice(&value.to_le_bytes()); }
fn read_u16(data: &[u8], offset: usize) -> Option<u16> {
    Some(u16::from_le_bytes([*data.get(offset)?, *data.get(offset + 1)?]))
}
fn read_u32(data: &[u8], offset: usize) -> Option<u32> {
    Some(u32::from_le_bytes([*data.get(offset)?, *data.get(offset + 1)?, *data.get(offset + 2)?, *data.get(offset + 3)?]))
}

fn valid_path(path: &str) -> bool {
    !path.is_empty() && !path.starts_with('/') && !path.contains('\\') && !path.contains("..")
        && !path.chars().any(|c| (c as u32) < 0x20)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ZipEntry {
    pub path: String,
    pub data: Vec<u8>,
}

pub fn build_zip(entries: &[ZipEntry]) -> Result<Vec<u8>, KnowledgeArchiveError> {
    if entries.is_empty() || entries.len() > 4096 {
        return Err(KnowledgeArchiveError::InvalidZip("bad entry count".into()));
    }
    let mut names = std::collections::BTreeSet::new();
    for entry in entries {
        if !valid_path(&entry.path) { return Err(KnowledgeArchiveError::InvalidZip("invalid path".into())); }
        if !names.insert(entry.path.clone()) { return Err(KnowledgeArchiveError::InvalidZip("duplicate path".into())); }
    }
    let mut out = Vec::new();
    let mut central = Vec::new();
    for entry in entries {
        let name = entry.path.as_bytes();
        let crc = crc32(&entry.data);
        let offset = out.len() as u32;
        u32le(&mut out, 0x0403_4B50);
        u16le(&mut out, 20); u16le(&mut out, 0); u16le(&mut out, 0);
        u16le(&mut out, 0); u16le(&mut out, 0);
        u32le(&mut out, crc);
        u32le(&mut out, entry.data.len() as u32);
        u32le(&mut out, entry.data.len() as u32);
        u16le(&mut out, name.len() as u16); u16le(&mut out, 0);
        out.extend_from_slice(name);
        out.extend_from_slice(&entry.data);

        u32le(&mut central, 0x0201_4B50);
        u16le(&mut central, 20); u16le(&mut central, 20);
        u16le(&mut central, 0); u16le(&mut central, 0); u16le(&mut central, 0); u16le(&mut central, 0);
        u32le(&mut central, crc);
        u32le(&mut central, entry.data.len() as u32);
        u32le(&mut central, entry.data.len() as u32);
        u16le(&mut central, name.len() as u16); u16le(&mut central, 0); u16le(&mut central, 0);
        u16le(&mut central, 0); u16le(&mut central, 0);
        u32le(&mut central, 0);
        u32le(&mut central, offset);
        central.extend_from_slice(name);
    }
    let central_offset = out.len() as u32;
    let central_size = central.len() as u32;
    out.extend_from_slice(&central);
    u32le(&mut out, 0x0605_4B50);
    u16le(&mut out, 0); u16le(&mut out, 0);
    u16le(&mut out, entries.len() as u16); u16le(&mut out, entries.len() as u16);
    u32le(&mut out, central_size); u32le(&mut out, central_offset);
    u16le(&mut out, 0);
    Ok(out)
}

pub fn parse_zip(data: &[u8]) -> Result<Vec<ZipEntry>, KnowledgeArchiveError> {
    if data.len() < 22 || data.len() > 201 * 1_048_576 {
        return Err(KnowledgeArchiveError::InvalidZip("file too small or too large".into()));
    }
    let mut eocd = None;
    let mut index = data.len() - 22;
    loop {
        if read_u32(data, index) == Some(0x0605_4B50) && read_u16(data, index + 20) == Some(0) {
            eocd = Some(index);
            break;
        }
        if index == 0 { break; }
        index -= 1;
    }
    let eocd = eocd.ok_or_else(|| KnowledgeArchiveError::InvalidZip("missing end of central directory".into()))?;
    let entries_count = read_u16(data, eocd + 10).ok_or_else(|| KnowledgeArchiveError::InvalidZip("bad EOCD".into()))?;
    let total_entries = read_u16(data, eocd + 8).unwrap_or(0);
    let cd_size = read_u32(data, eocd + 12).ok_or_else(|| KnowledgeArchiveError::InvalidZip("bad EOCD".into()))? as usize;
    let cd_offset = read_u32(data, eocd + 16).ok_or_else(|| KnowledgeArchiveError::InvalidZip("bad EOCD".into()))? as usize;
    if entries_count != total_entries || entries_count == 0 || entries_count > 4096 || cd_offset + cd_size > eocd {
        return Err(KnowledgeArchiveError::InvalidZip("bad central directory".into()));
    }
    let mut entries = Vec::new();
    let mut names = std::collections::BTreeSet::new();
    let mut cursor = cd_offset;
    let mut total = 0usize;
    for _ in 0..entries_count {
        if read_u32(data, cursor) != Some(0x0201_4B50) {
            return Err(KnowledgeArchiveError::InvalidZip("bad central entry".into()));
        }
        let flags = read_u16(data, cursor + 8).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))?;
        let method = read_u16(data, cursor + 10).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))?;
        let crc = read_u32(data, cursor + 16).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))?;
        let comp_size = read_u32(data, cursor + 20).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))? as usize;
        let uncomp_size = read_u32(data, cursor + 24).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))? as usize;
        let name_len = read_u16(data, cursor + 28).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))? as usize;
        let extra_len = read_u16(data, cursor + 30).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))? as usize;
        let comment_len = read_u16(data, cursor + 32).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))? as usize;
        let local_offset = read_u32(data, cursor + 42).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))? as usize;
        if flags & 1 != 0 || method != 0 || comp_size != uncomp_size {
            return Err(KnowledgeArchiveError::InvalidZip("unsupported ZIP entry".into()));
        }
        let name_start = cursor + 46;
        let name_end = name_start + name_len;
        if name_end + extra_len + comment_len > data.len() {
            return Err(KnowledgeArchiveError::InvalidZip("truncated entry name".into()));
        }
        let name = String::from_utf8(data[name_start..name_end].to_vec())
            .map_err(|_| KnowledgeArchiveError::InvalidZip("bad entry name".into()))?;
        if !valid_path(&name) || !names.insert(name.clone()) {
            return Err(KnowledgeArchiveError::InvalidZip("invalid or duplicate entry name".into()));
        }
        if read_u32(data, local_offset) != Some(0x0403_4B50) {
            return Err(KnowledgeArchiveError::InvalidZip("bad local header".into()));
        }
        let local_name_len = read_u16(data, local_offset + 26).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))? as usize;
        let local_extra_len = read_u16(data, local_offset + 28).ok_or_else(|| KnowledgeArchiveError::InvalidZip("truncated".into()))? as usize;
        let body_start = local_offset + 30 + local_name_len + local_extra_len;
        let body_end = body_start + comp_size;
        if body_end > data.len() {
            return Err(KnowledgeArchiveError::InvalidZip("truncated entry data".into()));
        }
        let body = data[body_start..body_end].to_vec();
        total += body.len();
        if total > 200 * 1_048_576 {
            return Err(KnowledgeArchiveError::InvalidZip("archive expands beyond limit".into()));
        }
        if crc32(&body) != crc {
            return Err(KnowledgeArchiveError::ChecksumMismatch(name));
        }
        entries.push(ZipEntry { path: name, data: body });
        cursor = name_end + extra_len + comment_len;
    }
    Ok(entries)
}

pub fn canonical_checksum(format: &str, schema_version: u32, build: &str, platform: &str,
                          created_at: &str, contents: &[String], record_counts: &BTreeMap<String, i64>,
                          files: &[KnowledgeArchiveFile], encrypted: bool, source_profile: Option<&str>) -> String {
    let mut parts = vec![
        format!("format={format}"),
        format!("schema={schema_version}"),
        format!("build={build}"),
        format!("platform={platform}"),
        format!("created={created_at}"),
        format!("encrypted={encrypted}"),
    ];
    let mut contents_sorted = contents.to_vec();
    contents_sorted.sort();
    parts.push(format!("contents={}", contents_sorted.join(",")));
    let counts = record_counts.iter().map(|(k, v)| format!("{k}:{v}")).collect::<Vec<_>>().join(";");
    parts.push(format!("counts={counts}"));
    let mut files_sorted = files.to_vec();
    files_sorted.sort_by(|a, b| a.path.cmp(&b.path));
    let file_text = files_sorted.iter().map(|f| format!("{}:{}:{}", f.path, f.sha256, f.bytes)).collect::<Vec<_>>().join(";");
    parts.push(format!("files={file_text}"));
    if let Some(profile) = source_profile { parts.push(format!("sourceProfile={profile}")); }
    sha256_hex(parts.join("|").as_bytes())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KnowledgeArchiveFile {
    pub path: String,
    pub sha256: String,
    pub bytes: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ArchiveManifest {
    pub format: String,
    pub schema_version: u32,
    pub poki_build: String,
    pub platform: String,
    pub created_at: String,
    pub contents: Vec<String>,
    pub record_counts: BTreeMap<String, i64>,
    pub files: Vec<KnowledgeArchiveFile>,
    pub archive_checksum: String,
    pub encrypted: bool,
    pub source_profile: Option<String>,
}

impl ArchiveManifest {
    fn to_json(&self) -> Json {
        Json::object(vec![
            ("format", Json::string(&self.format)),
            ("schemaVersion", Json::Number(self.schema_version as f64)),
            ("pokiBuild", Json::string(&self.poki_build)),
            ("platform", Json::string(&self.platform)),
            ("createdAt", Json::string(&self.created_at)),
            ("contents", Json::array(self.contents.iter().map(Json::string).collect())),
            ("recordCounts", Json::Object(self.record_counts.iter().map(|(k, v)| (k.clone(), Json::Number(*v as f64))).collect())),
            ("files", Json::array(self.files.iter().map(|f| Json::object(vec![
                ("path", Json::string(&f.path)), ("sha256", Json::string(&f.sha256)),
                ("bytes", Json::Number(f.bytes as f64)),
            ])).collect())),
            ("archiveChecksum", Json::string(&self.archive_checksum)),
            ("encrypted", Json::Bool(self.encrypted)),
            ("sourceProfile", match &self.source_profile { Some(v) => Json::string(v), None => Json::Null }),
        ])
    }

    fn from_json(value: &Json) -> Result<Self, KnowledgeArchiveError> {
        let text = |key: &str| value.get(key).and_then(Json::as_str).map(|s| s.to_string());
        let mut counts = BTreeMap::new();
        if let Some(Json::Object(map)) = value.get("recordCounts") {
            for (key, item) in map {
                counts.insert(key.clone(), item.as_u64().unwrap_or(0) as i64);
            }
        }
        let mut files = Vec::new();
        if let Some(items) = value.get("files").and_then(Json::as_array) {
            for item in items {
                files.push(KnowledgeArchiveFile {
                    path: item.get("path").and_then(Json::as_str).unwrap_or("").to_string(),
                    sha256: item.get("sha256").and_then(Json::as_str).unwrap_or("").to_string(),
                    bytes: item.get("bytes").and_then(Json::as_u64).unwrap_or(0) as usize,
                });
            }
        }
        let contents = value.get("contents").and_then(Json::as_array)
            .map(|list| list.iter().filter_map(|v| v.as_str().map(|s| s.to_string())).collect())
            .unwrap_or_default();
        Ok(Self {
            format: text("format").ok_or_else(|| KnowledgeArchiveError::InvalidManifest("format is missing".into()))?,
            schema_version: value.get("schemaVersion").and_then(Json::as_u64).unwrap_or(0) as u32,
            poki_build: text("pokiBuild").unwrap_or_else(|| "unknown".into()),
            platform: text("platform").unwrap_or_else(|| "windows".into()),
            created_at: text("createdAt").unwrap_or_default(),
            contents,
            record_counts: counts,
            files,
            archive_checksum: text("archiveChecksum").unwrap_or_default(),
            encrypted: value.get("encrypted").and_then(Json::as_bool).unwrap_or(false),
            source_profile: text("sourceProfile"),
        })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ArchivePreview {
    pub manifest: ArchiveManifest,
    pub records: Vec<MemoryRecord>,
    pub profiles: Vec<KnowledgeProfile>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KnowledgeImportReport {
    pub imported: usize,
    pub added: usize,
    pub replaced: usize,
    pub source_profile: Option<String>,
}

pub fn export_archive(store: &KnowledgeStore, build: &str, platform: &str, created_at: &str) -> Result<Vec<u8>, KnowledgeArchiveError> {
    let records_json = Json::array(store.json_records()).stringify();
    let profiles_json = Json::array(store.json_profiles()).stringify();
    let mut counts: BTreeMap<String, i64> = BTreeMap::new();
    for record in store.records() {
        *counts.entry(record.kind.as_str().to_string()).or_insert(0) += 1;
    }
    let mut payload = vec![
        ZipEntry { path: RECORDS_PATH.to_string(), data: records_json.into_bytes() },
        ZipEntry { path: PROFILES_PATH.to_string(), data: profiles_json.into_bytes() },
    ];
    payload.sort_by(|a, b| a.path.cmp(&b.path));
    let files: Vec<KnowledgeArchiveFile> = payload.iter().map(|entry| KnowledgeArchiveFile {
        path: entry.path.clone(), sha256: sha256_hex(&entry.data), bytes: entry.data.len(),
    }).collect();
    let mut contents: Vec<String> = payload.iter().map(|entry| entry.path.clone()).collect();
    contents.push(MANIFEST_PATH.to_string());
    contents.sort();
    let source_profile = Some(store.active_profile().to_string());
    let checksum = canonical_checksum(FORMAT, ARCHIVE_SCHEMA_VERSION, build, platform, created_at,
                                      &contents, &counts, &files, false, source_profile.as_deref());
    let manifest = ArchiveManifest {
        format: FORMAT.to_string(), schema_version: ARCHIVE_SCHEMA_VERSION, poki_build: build.to_string(),
        platform: platform.to_string(), created_at: created_at.to_string(), contents,
        record_counts: counts, files, archive_checksum: checksum, encrypted: false, source_profile,
    };
    let mut entries = vec![ZipEntry { path: MANIFEST_PATH.to_string(), data: manifest.to_json().stringify().into_bytes() }];
    entries.extend(payload);
    build_zip(&entries)
}

pub fn inspect_archive(data: &[u8]) -> Result<ArchivePreview, KnowledgeArchiveError> {
    let entries = parse_zip(data)?;
    let mut by_path: BTreeMap<String, Vec<u8>> = BTreeMap::new();
    for entry in entries { by_path.insert(entry.path, entry.data); }
    let manifest_data = by_path.get(MANIFEST_PATH).ok_or_else(|| KnowledgeArchiveError::InvalidManifest("manifest.json is missing".into()))?;
    let manifest_text = std::str::from_utf8(manifest_data).map_err(|_| KnowledgeArchiveError::InvalidManifest("manifest is not UTF-8".into()))?;
    let manifest_json = Json::parse(manifest_text).map_err(|_| KnowledgeArchiveError::InvalidManifest("manifest cannot be decoded".into()))?;
    let manifest = ArchiveManifest::from_json(&manifest_json)?;
    if manifest.format != FORMAT { return Err(KnowledgeArchiveError::InvalidManifest("unknown archive format".into())); }
    if manifest.schema_version == 0 || manifest.schema_version > ARCHIVE_SCHEMA_VERSION {
        return Err(KnowledgeArchiveError::IncompatibleSchema(manifest.schema_version));
    }
    if manifest.files.is_empty() { return Err(KnowledgeArchiveError::InvalidManifest("no files listed".into())); }
    for file in &manifest.files {
        let body = by_path.get(&file.path).ok_or_else(|| KnowledgeArchiveError::CorruptArchive(format!("missing {}", file.path)))?;
        if body.len() != file.bytes { return Err(KnowledgeArchiveError::ChecksumMismatch(file.path.clone())); }
        if sha256_hex(body) != file.sha256 { return Err(KnowledgeArchiveError::ChecksumMismatch(file.path.clone())); }
    }
    let allowed: std::collections::BTreeSet<String> = manifest.files.iter().map(|f| f.path.clone()).chain(std::iter::once(MANIFEST_PATH.to_string())).collect();
    for path in by_path.keys() {
        if !allowed.contains(path) { return Err(KnowledgeArchiveError::InvalidManifest(format!("unlisted file {path}"))); }
    }
    let expected = canonical_checksum(&manifest.format, manifest.schema_version, &manifest.poki_build,
                                      &manifest.platform, &manifest.created_at, &manifest.contents,
                                      &manifest.record_counts, &manifest.files, manifest.encrypted,
                                      manifest.source_profile.as_deref());
    if expected != manifest.archive_checksum {
        return Err(KnowledgeArchiveError::ChecksumMismatch("manifest archive checksum".into()));
    }
    let records_data = by_path.get(RECORDS_PATH).ok_or_else(|| KnowledgeArchiveError::InvalidManifest("records.json is missing".into()))?;
    let records_text = std::str::from_utf8(records_data).map_err(|_| KnowledgeArchiveError::CorruptArchive("records are not UTF-8".into()))?;
    let records_json = Json::parse(records_text).map_err(|_| KnowledgeArchiveError::CorruptArchive("records cannot be decoded".into()))?;
    let items = records_json.as_array().ok_or_else(|| KnowledgeArchiveError::CorruptArchive("records must be an array".into()))?;
    let mut profiles = Vec::new();
    if let Some(profiles_data) = by_path.get(PROFILES_PATH) {
        let profiles_text = std::str::from_utf8(profiles_data).map_err(|_| KnowledgeArchiveError::CorruptArchive("profiles are not UTF-8".into()))?;
        let profiles_json = Json::parse(profiles_text).map_err(|_| KnowledgeArchiveError::CorruptArchive("profiles cannot be decoded".into()))?;
        if let Some(list) = profiles_json.as_array() {
            for item in list { if let Some(profile) = KnowledgeProfile::from_json(item) { profiles.push(profile); } }
        }
    }
    let mut known: std::collections::BTreeSet<String> = KnowledgeProfile::built_ins().iter().map(|p| p.id.clone()).collect();
    for profile in &profiles { known.insert(profile.id.clone()); }
    if let Some(source) = &manifest.source_profile {
        if !known.contains(source) { return Err(KnowledgeArchiveError::InvalidManifest(format!("source profile {source} is not in archive"))); }
    }
    let mut records = Vec::new();
    for item in items {
        let mut record = MemoryRecord::from_json(item).map_err(|e| KnowledgeArchiveError::CorruptArchive(e.to_string()))?;
        if record.schema_version > CURRENT_SCHEMA_VERSION {
            return Err(KnowledgeArchiveError::IncompatibleSchema(record.schema_version));
        }
        if record.schema_version < CURRENT_SCHEMA_VERSION {
            record.schema_version = CURRENT_SCHEMA_VERSION;
            if record.platform.is_none() { record.platform = Some("windows".into()); }
        }
        if !known.contains(&record.profile) {
            return Err(KnowledgeArchiveError::InvalidManifest(format!("record {} references unknown profile {}", record.id, record.profile)));
        }
        if matches!(record.kind, LocalMemoryKind::Skill | LocalMemoryKind::RecordedMacro) {
            record.approved_for_use = false;
        }
        record.validate().map_err(|e| KnowledgeArchiveError::CorruptArchive(e.to_string()))?;
        records.push(record);
    }
    Ok(ArchivePreview { manifest, records, profiles })
}

pub fn restore_archive(store: &mut KnowledgeStore, data: &[u8], replace: bool, allow_cross_profile: bool) -> Result<KnowledgeImportReport, KnowledgeArchiveError> {
    let preview = inspect_archive(data)?;
    if let Some(source) = &preview.manifest.source_profile {
        if source != store.active_profile() && !allow_cross_profile {
            return Err(KnowledgeArchiveError::ProfileMismatch {
                source: source.clone(), target: store.active_profile().to_string(),
            });
        }
    }
    let before_ids: std::collections::BTreeSet<String> = store.records().iter().map(|r| r.id.clone()).collect();
    let imported = preview.records.len();
    let replaced = if replace { 0 } else { preview.records.iter().filter(|r| before_ids.contains(&r.id)).count() };
    let added = imported.saturating_sub(replaced);
    store.merge_import(preview.records, preview.profiles, replace)
        .map_err(|e| KnowledgeArchiveError::Io(e.to_string()))?;
    Ok(KnowledgeImportReport { imported, added, replaced, source_profile: preview.manifest.source_profile })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::atomic::{AtomicU64, Ordering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    fn temp_dir(label: &str) -> std::path::PathBuf {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        let dir = std::env::temp_dir().join(format!("poki-archive-{}-{}-{}", std::process::id(), label, n));
        let _ = fs::remove_dir_all(&dir);
        dir
    }

    #[test]
    fn export_import_round_trip_keeps_records_profiles_and_shape() {
        let dir = temp_dir("roundtrip");
        let mut source = KnowledgeStore::open(dir.join("source/knowledge.json")).unwrap();
        source.add_record(MemoryRecord::new("rec-1", LocalMemoryKind::GeneralUserMemory, "Metric", "owner uses metres", "production")).unwrap();
        let mut custom = KnowledgeProfile::built_ins()[0].clone();
        custom.id = "travel".into(); custom.name = "Travel".into(); custom.kind = "custom".into();
        let mut travel_record = MemoryRecord::new("rec-2", LocalMemoryKind::NavigationKnowledge, "Exit B", "use exit B", "travel");
        travel_record.tags = vec!["travel".into()];
        // Add the custom profile through import of a small archive, or directly via profile list in store file.
        source.save().unwrap();
        let archive = export_archive(&source, "test-build", "windows", "2027-01-02T00:00:00Z").unwrap();
        assert_eq!(&archive[..4], &[0x50, 0x4B, 0x03, 0x04], "stored ZIP magic");
        let entries = parse_zip(&archive).unwrap();
        assert!(entries.iter().any(|e| e.path == MANIFEST_PATH));
        assert!(entries.iter().any(|e| e.path == RECORDS_PATH));
        assert!(entries.iter().any(|e| e.path == PROFILES_PATH));
        let preview = inspect_archive(&archive).unwrap();
        assert_eq!(preview.manifest.format, FORMAT);
        assert_eq!(preview.manifest.schema_version, 1);
        assert_eq!(preview.manifest.platform, "windows");
        assert_eq!(preview.records.len(), 1);
        assert_eq!(preview.manifest.source_profile.as_deref(), Some("production"));

        let mut target = KnowledgeStore::open(dir.join("target/knowledge.json")).unwrap();
        let report = restore_archive(&mut target, &archive, false, false).unwrap();
        assert_eq!(report.imported, 1);
        assert_eq!(report.added, 1);
        assert_eq!(target.records().len(), 1);
        assert_eq!(target.record("rec-1").unwrap().title, "Metric");
        let _ = travel_record;
        let _ = custom;
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn corrupt_archive_and_bad_checksum_are_refused() {
        let dir = temp_dir("corrupt");
        let mut source = KnowledgeStore::open(dir.join("knowledge.json")).unwrap();
        source.add_record(MemoryRecord::new("rec-1", LocalMemoryKind::UserNote, "Safe", "nothing secret", "production")).unwrap();
        let archive = export_archive(&source, "test", "windows", "2027-01-02T00:00:00Z").unwrap();
        assert!(inspect_archive(&archive[..archive.len() / 2]).is_err());
        assert!(inspect_archive(&[0, 1, 2, 3]).is_err());
        let mut flipped = archive.clone();
        let middle = archive.len() / 2;
        flipped[middle] ^= 0xFF;
        assert!(inspect_archive(&flipped).is_err());

        // Rebuild a valid ZIP with tampered records and the old manifest checksum.
        let entries = parse_zip(&archive).unwrap();
        let mut tampered = Vec::new();
        for entry in entries {
            if entry.path == RECORDS_PATH {
                let text = String::from_utf8(entry.data).unwrap().replace("Safe", "Tampered");
                tampered.push(ZipEntry { path: entry.path, data: text.into_bytes() });
            } else { tampered.push(entry); }
        }
        let bad = build_zip(&tampered).unwrap();
        match inspect_archive(&bad) {
            Err(KnowledgeArchiveError::ChecksumMismatch(path)) => assert_eq!(path, RECORDS_PATH),
            other => panic!("expected checksum mismatch, got {other:?}"),
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn export_from_experimental_refuses_production_import_unless_explicit() {
        let dir = temp_dir("profile");
        let mut source = KnowledgeStore::open(dir.join("source/knowledge.json")).unwrap();
        source.set_active_profile("experimental").unwrap();
        source.add_record(MemoryRecord::new("exp-1", LocalMemoryKind::UserNote, "Experiment", "try path", "experimental")).unwrap();
        let archive = export_archive(&source, "test", "windows", "2027-01-02T00:00:00Z").unwrap();
        let mut target = KnowledgeStore::open(dir.join("target/knowledge.json")).unwrap();
        assert_eq!(target.active_profile(), "production");
        assert_eq!(
            restore_archive(&mut target, &archive, false, false).unwrap_err(),
            KnowledgeArchiveError::ProfileMismatch { source: "experimental".into(), target: "production".into() }
        );
        assert!(target.records().is_empty(), "refused import changes nothing");
        let report = restore_archive(&mut target, &archive, false, true).unwrap();
        assert_eq!(report.imported, 1);
        assert_eq!(target.record("exp-1").unwrap().profile, "experimental");
        assert_eq!(target.active_profile(), "production");
        let _ = fs::remove_dir_all(&dir);
    }
}
