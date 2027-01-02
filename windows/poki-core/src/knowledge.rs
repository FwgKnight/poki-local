//! Persistent knowledge store for Windows parity (turn 20, sections 6-7).
//! Versioned JSON in the app data folder. No network. Linux tests are not Windows tests.

use crate::json::Json;
use std::fs;
use std::path::{Path, PathBuf};

pub const CURRENT_SCHEMA_VERSION: u32 = 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum LocalMemoryKind {
    UserPreference,
    ConversationSummary,
    AppKnowledge,
    TaskHistory,
    Skill,
    ModelPerformance,
    DiagnosticHistory,
    UserNote,
    GeneralUserMemory,
    NavigationKnowledge,
    VisualKnowledge,
    GoodStrategy,
    FailedStrategy,
    Correction,
    RecordedMacro,
    ModelConfig,
    ExperimentalKnowledge,
    TrainingDataset,
}

impl LocalMemoryKind {
    pub const ALL: [LocalMemoryKind; 18] = [
        LocalMemoryKind::UserPreference, LocalMemoryKind::ConversationSummary, LocalMemoryKind::AppKnowledge,
        LocalMemoryKind::TaskHistory, LocalMemoryKind::Skill, LocalMemoryKind::ModelPerformance,
        LocalMemoryKind::DiagnosticHistory, LocalMemoryKind::UserNote, LocalMemoryKind::GeneralUserMemory,
        LocalMemoryKind::NavigationKnowledge, LocalMemoryKind::VisualKnowledge, LocalMemoryKind::GoodStrategy,
        LocalMemoryKind::FailedStrategy, LocalMemoryKind::Correction, LocalMemoryKind::RecordedMacro,
        LocalMemoryKind::ModelConfig, LocalMemoryKind::ExperimentalKnowledge, LocalMemoryKind::TrainingDataset,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            LocalMemoryKind::UserPreference => "user_preference",
            LocalMemoryKind::ConversationSummary => "conversation_summary",
            LocalMemoryKind::AppKnowledge => "app_knowledge",
            LocalMemoryKind::TaskHistory => "task_history",
            LocalMemoryKind::Skill => "skill",
            LocalMemoryKind::ModelPerformance => "model_performance",
            LocalMemoryKind::DiagnosticHistory => "diagnostic_history",
            LocalMemoryKind::UserNote => "user_note",
            LocalMemoryKind::GeneralUserMemory => "general_user_memory",
            LocalMemoryKind::NavigationKnowledge => "navigation_knowledge",
            LocalMemoryKind::VisualKnowledge => "visual_knowledge",
            LocalMemoryKind::GoodStrategy => "good_strategy",
            LocalMemoryKind::FailedStrategy => "failed_strategy",
            LocalMemoryKind::Correction => "correction",
            LocalMemoryKind::RecordedMacro => "recorded_macro",
            LocalMemoryKind::ModelConfig => "model_config",
            LocalMemoryKind::ExperimentalKnowledge => "experimental_knowledge",
            LocalMemoryKind::TrainingDataset => "training_dataset",
        }
    }

    pub fn parse(value: &str) -> Option<LocalMemoryKind> {
        LocalMemoryKind::ALL.iter().copied().find(|kind| kind.as_str() == value)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct KnowledgeRecordRevision {
    pub version: u32,
    pub profile: String,
    pub title: String,
    pub text: String,
    pub tags: Vec<String>,
    pub saved_at: String,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct MemoryRecord {
    pub id: String,
    pub kind: LocalMemoryKind,
    pub title: String,
    pub text: String,
    pub tags: Vec<String>,
    pub app_bundle_id: Option<String>,
    pub importance: f64,
    pub created_at: String,
    pub updated_at: String,
    pub disabled: bool,
    pub profile: String,
    pub schema_version: u32,
    pub platform: Option<String>,
    pub approved_for_use: bool,
    pub history: Vec<KnowledgeRecordRevision>,
}

impl MemoryRecord {
    pub fn new(id: impl Into<String>, kind: LocalMemoryKind, title: &str, text: &str, profile: &str) -> Self {
        let now = "2027-01-02T00:00:00Z".to_string();
        let needs_approval = matches!(kind, LocalMemoryKind::Skill | LocalMemoryKind::RecordedMacro);
        Self {
            id: id.into(), kind, title: title.to_string(), text: text.to_string(), tags: Vec::new(),
            app_bundle_id: None, importance: 1.0, created_at: now.clone(), updated_at: now,
            disabled: false, profile: profile.to_string(), schema_version: CURRENT_SCHEMA_VERSION,
            platform: Some("windows".to_string()), approved_for_use: !needs_approval, history: Vec::new(),
        }
    }

    pub fn validate(&self) -> Result<(), KnowledgeStoreError> {
        if self.title.trim().is_empty() { return Err(KnowledgeStoreError::InvalidRecord("title is empty".into())); }
        if self.text.trim().is_empty() { return Err(KnowledgeStoreError::InvalidRecord("text is empty".into())); }
        if !self.importance.is_finite() || self.importance < 0.1 || self.importance > 2.0 {
            return Err(KnowledgeStoreError::InvalidRecord("importance must be 0.1..2.0".into()));
        }
        if self.profile.trim().is_empty() { return Err(KnowledgeStoreError::InvalidRecord("profile is empty".into())); }
        if self.schema_version == 0 || self.schema_version > CURRENT_SCHEMA_VERSION {
            return Err(KnowledgeStoreError::InvalidRecord("record schema version is not supported".into()));
        }
        Ok(())
    }

    fn to_json(&self) -> Json {
        Json::object(vec![
            ("id", Json::string(&self.id)),
            ("kind", Json::string(self.kind.as_str())),
            ("title", Json::string(&self.title)),
            ("text", Json::string(&self.text)),
            ("tags", Json::array(self.tags.iter().map(Json::string).collect())),
            ("appBundleID", match &self.app_bundle_id { Some(v) => Json::string(v), None => Json::Null }),
            ("importance", Json::Number(self.importance)),
            ("createdAt", Json::string(&self.created_at)),
            ("updatedAt", Json::string(&self.updated_at)),
            ("disabled", Json::Bool(self.disabled)),
            ("profile", Json::string(&self.profile)),
            ("schemaVersion", Json::Number(self.schema_version as f64)),
            ("platform", match &self.platform { Some(v) => Json::string(v), None => Json::Null }),
            ("approvedForUse", Json::Bool(self.approved_for_use)),
            ("history", Json::array(self.history.iter().map(|h| Json::object(vec![
                ("version", Json::Number(h.version as f64)),
                ("profile", Json::string(&h.profile)),
                ("title", Json::string(&h.title)),
                ("text", Json::string(&h.text)),
                ("tags", Json::array(h.tags.iter().map(Json::string).collect())),
                ("savedAt", Json::string(&h.saved_at)),
                ("reason", Json::string(&h.reason)),
            ])).collect())),
        ])
    }

    pub(crate) fn from_json(value: &Json) -> Result<Self, KnowledgeStoreError> {
        let text = |key: &str| value.get(key).and_then(Json::as_str).map(|s| s.to_string());
        let id = text("id").ok_or_else(|| KnowledgeStoreError::Persistence("record id is missing".into()))?;
        let kind_raw = text("kind").ok_or_else(|| KnowledgeStoreError::Persistence("record kind is missing".into()))?;
        let kind = LocalMemoryKind::parse(&kind_raw)
            .ok_or_else(|| KnowledgeStoreError::Persistence(format!("unknown record kind {kind_raw}")))?;
        let mut tags = Vec::new();
        if let Some(list) = value.get("tags").and_then(Json::as_array) {
            for tag in list { if let Some(tag) = tag.as_str() { tags.push(tag.to_lowercase()); } }
        }
        let mut history = Vec::new();
        if let Some(list) = value.get("history").and_then(Json::as_array) {
            for item in list {
                let field = |key: &str| item.get(key).and_then(Json::as_str).unwrap_or("").to_string();
                history.push(KnowledgeRecordRevision {
                    version: item.get("version").and_then(Json::as_u64).unwrap_or(1) as u32,
                    profile: field("profile"), title: field("title"), text: field("text"),
                    tags: item.get("tags").and_then(Json::as_array).map(|items| items.iter().filter_map(|t| t.as_str().map(|s| s.to_string())).collect()).unwrap_or_default(),
                    saved_at: field("savedAt"), reason: field("reason"),
                });
            }
        }
        Ok(Self {
            id, kind,
            title: text("title").ok_or_else(|| KnowledgeStoreError::Persistence("record title is missing".into()))?,
            text: text("text").ok_or_else(|| KnowledgeStoreError::Persistence("record text is missing".into()))?,
            tags,
            app_bundle_id: text("appBundleID"),
            importance: value.get("importance").and_then(Json::as_f64).unwrap_or(1.0),
            created_at: text("createdAt").unwrap_or_default(),
            updated_at: text("updatedAt").unwrap_or_default(),
            disabled: value.get("disabled").and_then(Json::as_bool).unwrap_or(false),
            profile: text("profile").unwrap_or_else(|| "production".to_string()),
            schema_version: value.get("schemaVersion").and_then(Json::as_u64).unwrap_or(1) as u32,
            platform: text("platform").or_else(|| Some("windows".to_string())),
            approved_for_use: value.get("approvedForUse").and_then(Json::as_bool).unwrap_or(true),
            history,
        })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct KnowledgeProfile {
    pub id: String,
    pub name: String,
    pub kind: String,
    pub created_at: String,
    pub updated_at: String,
    pub copied_from: Option<String>,
}

impl KnowledgeProfile {
    pub fn built_ins() -> Vec<KnowledgeProfile> {
        let now = "2027-01-02T00:00:00Z".to_string();
        vec![
            KnowledgeProfile { id: "production".into(), name: "Production".into(), kind: "production".into(), created_at: now.clone(), updated_at: now.clone(), copied_from: None },
            KnowledgeProfile { id: "experimental".into(), name: "Experimental".into(), kind: "experimental".into(), created_at: now.clone(), updated_at: now.clone(), copied_from: None },
            KnowledgeProfile { id: "clean_slate".into(), name: "Clean Slate".into(), kind: "clean_slate".into(), created_at: now.clone(), updated_at: now, copied_from: None },
        ]
    }

    fn to_json(&self) -> Json {
        Json::object(vec![
            ("id", Json::string(&self.id)), ("name", Json::string(&self.name)),
            ("kind", Json::string(&self.kind)), ("createdAt", Json::string(&self.created_at)),
            ("updatedAt", Json::string(&self.updated_at)),
            ("copiedFrom", match &self.copied_from { Some(v) => Json::string(v), None => Json::Null }),
        ])
    }

    pub(crate) fn from_json(value: &Json) -> Option<Self> {
        let id = value.get("id")?.as_str()?.to_string();
        let name = value.get("name").and_then(Json::as_str).unwrap_or(&id).to_string();
        Some(Self {
            kind: value.get("kind").and_then(Json::as_str).unwrap_or("custom").to_string(),
            created_at: value.get("createdAt").and_then(Json::as_str).unwrap_or("").to_string(),
            updated_at: value.get("updatedAt").and_then(Json::as_str).unwrap_or("").to_string(),
            copied_from: value.get("copiedFrom").and_then(Json::as_str).map(|s| s.to_string()),
            id, name,
        })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum KnowledgeStoreError {
    UnsupportedVersion(u32),
    InvalidRecord(String),
    Profile(String),
    WriteIntoProductionRefused,
    Persistence(String),
    PromotionCheckFailed(String),
}

impl std::fmt::Display for KnowledgeStoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            KnowledgeStoreError::UnsupportedVersion(v) => write!(f, "unsupported knowledge schema version {v}"),
            KnowledgeStoreError::InvalidRecord(reason) => write!(f, "invalid record: {reason}"),
            KnowledgeStoreError::Profile(reason) => write!(f, "profile error: {reason}"),
            KnowledgeStoreError::WriteIntoProductionRefused => write!(f, "Experimental profile cannot write into Production"),
            KnowledgeStoreError::Persistence(reason) => write!(f, "knowledge storage error: {reason}"),
            KnowledgeStoreError::PromotionCheckFailed(reason) => write!(f, "promotion check failed: {reason}"),
        }
    }
}

impl std::error::Error for KnowledgeStoreError {}

#[derive(Debug, Clone, Default)]
pub struct KnowledgeQuery {
    pub text: Option<String>,
    pub kinds: Option<Vec<LocalMemoryKind>>,
    pub tag: Option<String>,
    pub app_bundle_id: Option<String>,
    pub profile: Option<String>,
    pub include_disabled: bool,
    pub limit: Option<usize>,
}

#[derive(Debug)]
pub struct KnowledgeStore {
    path: PathBuf,
    schema_version: u32,
    records: Vec<MemoryRecord>,
    profiles: Vec<KnowledgeProfile>,
    active_profile: String,
}

impl KnowledgeStore {
    /// Opens a store or creates an empty one. Older schema files migrate in place without
    /// dropping records; newer schema files are refused before any write.
    pub fn open(path: impl Into<PathBuf>) -> Result<Self, KnowledgeStoreError> {
        let path = path.into();
        let mut store = Self {
            path, schema_version: CURRENT_SCHEMA_VERSION, records: Vec::new(),
            profiles: KnowledgeProfile::built_ins(), active_profile: "production".into(),
        };
        if !store.path.exists() {
            return Ok(store);
        }
        let text = fs::read_to_string(&store.path)
            .map_err(|e| KnowledgeStoreError::Persistence(format!("cannot read store: {e}")))?;
        if text.trim().is_empty() { return Ok(store); }
        let root = Json::parse(&text)
            .map_err(|e| KnowledgeStoreError::Persistence(format!("cannot parse store: {e}")))?;
        let version = root.get("schemaVersion").and_then(Json::as_u64).unwrap_or(0) as u32;
        if version == 0 || version > CURRENT_SCHEMA_VERSION {
            return Err(KnowledgeStoreError::UnsupportedVersion(version));
        }
        let mut migrated = version < CURRENT_SCHEMA_VERSION;
        let mut records = Vec::new();
        if let Some(items) = root.get("records").and_then(Json::as_array) {
            for item in items {
                let mut record = MemoryRecord::from_json(item)?;
                if record.schema_version > CURRENT_SCHEMA_VERSION {
                    return Err(KnowledgeStoreError::UnsupportedVersion(record.schema_version));
                }
                if record.schema_version < CURRENT_SCHEMA_VERSION || migrated {
                    record.schema_version = CURRENT_SCHEMA_VERSION;
                    if record.platform.is_none() { record.platform = Some("windows".into()); }
                    migrated = true;
                }
                record.validate()?;
                records.push(record);
            }
        }
        let mut profiles = Vec::new();
        if let Some(items) = root.get("profiles").and_then(Json::as_array) {
            for item in items { if let Some(profile) = KnowledgeProfile::from_json(item) { profiles.push(profile); } }
        }
        if profiles.is_empty() { profiles = KnowledgeProfile::built_ins(); }
        store.records = records;
        store.profiles = profiles;
        store.schema_version = CURRENT_SCHEMA_VERSION;
        store.active_profile = root.get("activeProfile").and_then(Json::as_str)
            .unwrap_or("production").to_string();
        store.ensure_built_ins();
        if migrated { store.save()?; }
        Ok(store)
    }

    pub fn path(&self) -> &Path { &self.path }
    pub fn schema_version(&self) -> u32 { self.schema_version }
    pub fn records(&self) -> &[MemoryRecord] { &self.records }
    pub fn profiles(&self) -> &[KnowledgeProfile] { &self.profiles }
    pub fn active_profile(&self) -> &str { &self.active_profile }

    fn ensure_built_ins(&mut self) {
        for profile in KnowledgeProfile::built_ins() {
            if !self.profiles.iter().any(|p| p.id == profile.id) { self.profiles.push(profile); }
        }
        if !self.profiles.iter().any(|p| p.id == self.active_profile) {
            self.active_profile = "production".to_string();
        }
    }

    fn profile_kind(&self, id: &str) -> Option<&str> {
        self.profiles.iter().find(|p| p.id == id).map(|p| p.kind.as_str())
    }

    pub fn set_active_profile(&mut self, id: &str) -> Result<(), KnowledgeStoreError> {
        self.ensure_built_ins();
        if !self.profiles.iter().any(|p| p.id == id) {
            return Err(KnowledgeStoreError::Profile(format!("unknown profile {id}")));
        }
        self.active_profile = id.to_string();
        self.save()
    }

    pub fn add_record(&mut self, mut record: MemoryRecord) -> Result<MemoryRecord, KnowledgeStoreError> {
        self.ensure_built_ins();
        if !self.profiles.iter().any(|p| p.id == record.profile) {
            return Err(KnowledgeStoreError::Profile(format!("unknown profile {}", record.profile)));
        }
        if self.profile_kind(&self.active_profile) == Some("experimental") && record.profile == "production" {
            return Err(KnowledgeStoreError::WriteIntoProductionRefused);
        }
        if record.profile.trim().is_empty() { record.profile = self.active_profile.clone(); }
        if matches!(record.kind, LocalMemoryKind::Skill | LocalMemoryKind::RecordedMacro) {
            record.approved_for_use = false;
        }
        record.schema_version = CURRENT_SCHEMA_VERSION;
        record.tags = record.tags.iter().map(|t| t.to_lowercase()).collect();
        record.validate()?;
        self.records.push(record.clone());
        self.save()?;
        Ok(record)
    }

    pub fn record(&self, id: &str) -> Option<&MemoryRecord> {
        self.records.iter().find(|r| r.id == id)
    }

    /// Moves one Experimental record to Production and keeps the prior revision in its history.
    pub fn promote(&mut self, id: &str, check: impl Fn(&MemoryRecord) -> Option<String>) -> Result<MemoryRecord, KnowledgeStoreError> {
        let index = self.records.iter().position(|r| r.id == id)
            .ok_or_else(|| KnowledgeStoreError::Persistence(format!("record {id} not found")))?;
        if self.records[index].profile != "experimental" {
            return Err(KnowledgeStoreError::PromotionCheckFailed("only Experimental records can be promoted".into()));
        }
        if let Some(reason) = check(&self.records[index]) {
            return Err(KnowledgeStoreError::PromotionCheckFailed(reason));
        }
        let previous = self.records[index].clone();
        let next_version = previous.history.iter().map(|h| h.version).max().unwrap_or(0) + 1;
        self.records[index].history.push(KnowledgeRecordRevision {
            version: next_version, profile: previous.profile.clone(), title: previous.title.clone(),
            text: previous.text.clone(), tags: previous.tags.clone(), saved_at: previous.updated_at.clone(),
            reason: "promoted from Experimental to Production".into(),
        });
        self.records[index].profile = "production".into();
        self.records[index].updated_at = "2027-01-02T00:00:01Z".into();
        let result = self.records[index].clone();
        self.save()?;
        Ok(result)
    }

    fn text_score(record: &MemoryRecord, term: &str) -> f64 {
        let title = record.title.to_lowercase();
        let tags = record.tags.join(" ").to_lowercase();
        let body = record.text.to_lowercase();
        let count = |haystack: &str| haystack.matches(term).count() as f64;
        count(&title) * 3.0 + count(&tags) * 2.0 + count(&body)
    }

    pub fn search(&self, query: &KnowledgeQuery) -> Vec<(f64, MemoryRecord)> {
        let terms: Vec<String> = query.text.as_deref().unwrap_or("")
            .to_lowercase()
            .split(|c: char| !c.is_alphanumeric())
            .filter(|t| !t.is_empty()).map(|t| t.to_string()).collect();
        let mut results: Vec<(f64, MemoryRecord)> = Vec::new();
        for record in &self.records {
            if record.disabled && !query.include_disabled { continue; }
            if let Some(kinds) = &query.kinds {
                if !kinds.contains(&record.kind) { continue; }
            }
            if let Some(tag) = &query.tag {
                if !record.tags.iter().any(|t| t == &tag.to_lowercase()) { continue; }
            }
            if let Some(app) = &query.app_bundle_id {
                let lower = app.to_lowercase();
                if record.app_bundle_id.as_deref().map(|a| a.to_lowercase()) != Some(lower) { continue; }
            }
            if let Some(profile) = &query.profile {
                if &record.profile != profile { continue; }
            }
            let mut score = 0.0;
            let mut all_matched = true;
            for term in &terms {
                let term_score = Self::text_score(record, term);
                if term_score <= 0.0 { all_matched = false; break; }
                score += term_score;
            }
            if !terms.is_empty() && !all_matched { continue; }
            let base = if terms.is_empty() { 1.0 } else { score };
            let final_score = base * record.importance;
            if final_score > 0.0 { results.push((final_score, record.clone())); }
        }
        results.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| a.1.id.cmp(&b.1.id)));
        if let Some(limit) = query.limit { results.truncate(limit); }
        results
    }

    pub(crate) fn merge_import(&mut self, incoming: Vec<MemoryRecord>, profiles: Vec<KnowledgeProfile>, replace: bool) -> Result<usize, KnowledgeStoreError> {
        self.ensure_built_ins();
        for profile in profiles {
            if !self.profiles.iter().any(|p| p.id == profile.id) {
                self.profiles.push(KnowledgeProfile { kind: "custom".into(), ..profile });
            }
        }
        for record in &incoming {
            if !self.profiles.iter().any(|p| p.id == record.profile) {
                return Err(KnowledgeStoreError::Profile(format!("unknown profile {}", record.profile)));
            }
            record.validate()?;
        }
        let mut next = if replace { Vec::new() } else { self.records.clone() };
        let mut changed = 0;
        for mut record in incoming {
            if matches!(record.kind, LocalMemoryKind::Skill | LocalMemoryKind::RecordedMacro) {
                record.approved_for_use = false;
            }
            if let Some(index) = next.iter().position(|r| r.id == record.id) {
                next[index] = record;
            } else {
                next.push(record);
            }
            changed += 1;
        }
        self.records = next;
        self.save()?;
        Ok(changed)
    }

    pub fn save(&self) -> Result<(), KnowledgeStoreError> {
        let envelope = Json::object(vec![
            ("schemaVersion", Json::Number(CURRENT_SCHEMA_VERSION as f64)),
            ("records", Json::array(self.records.iter().map(MemoryRecord::to_json).collect())),
            ("profiles", Json::array(self.profiles.iter().map(KnowledgeProfile::to_json).collect())),
            ("activeProfile", Json::string(&self.active_profile)),
        ]);
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent).map_err(|e| KnowledgeStoreError::Persistence(format!("cannot create folder: {e}")))?;
        }
        let temp = self.path.with_extension("tmp");
        fs::write(&temp, envelope.stringify())
            .map_err(|e| KnowledgeStoreError::Persistence(format!("cannot write store: {e}")))?;
        fs::rename(&temp, &self.path)
            .map_err(|e| KnowledgeStoreError::Persistence(format!("cannot replace store: {e}")))?;
        Ok(())
    }

    pub(crate) fn json_records(&self) -> Vec<Json> { self.records.iter().map(MemoryRecord::to_json).collect() }
    pub(crate) fn json_profiles(&self) -> Vec<Json> { self.profiles.iter().map(KnowledgeProfile::to_json).collect() }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    fn temp_file(label: &str) -> PathBuf {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        std::env::temp_dir().join(format!("poki-knowledge-{}-{}-{}", std::process::id(), label, n)).join("knowledge.json")
    }

    #[test]
    fn store_has_all_kinds_profiles_fields_and_round_trips() {
        assert_eq!(LocalMemoryKind::ALL.len(), 18);
        let path = temp_file("roundtrip");
        {
            let mut store = KnowledgeStore::open(&path).unwrap();
            let mut record = MemoryRecord::new("rec-1", LocalMemoryKind::NavigationKnowledge, "Station exit", "use exit B", "production");
            record.tags = vec!["travel".into(), "route".into()];
            record.importance = 1.5;
            let saved = store.add_record(record).unwrap();
            assert_eq!(saved.schema_version, 2);
            assert_eq!(saved.platform.as_deref(), Some("windows"));
            assert!(!saved.created_at.is_empty() && !saved.updated_at.is_empty());
            let skill = store.add_record(MemoryRecord::new("rec-2", LocalMemoryKind::Skill, "Open camera", "tap shutter", "experimental")).unwrap();
            assert!(!skill.approved_for_use);
        }
        let reopened = KnowledgeStore::open(&path).unwrap();
        assert_eq!(reopened.schema_version, 2);
        assert_eq!(reopened.records().len(), 2);
        let record = reopened.record("rec-1").unwrap();
        assert_eq!(record.kind, LocalMemoryKind::NavigationKnowledge);
        assert_eq!(record.tags, vec!["travel".to_string(), "route".to_string()]);
        assert_eq!(record.importance, 1.5);
        assert_eq!(record.profile, "production");
        assert!(reopened.profiles().iter().any(|p| p.id == "experimental"));
        let text_hits = reopened.search(&KnowledgeQuery { text: Some("station exit".into()), ..Default::default() });
        assert_eq!(text_hits.len(), 1);
        let filtered = reopened.search(&KnowledgeQuery { kinds: Some(vec![LocalMemoryKind::Skill]), ..Default::default() });
        assert_eq!(filtered.len(), 1);
        let by_tag = reopened.search(&KnowledgeQuery { tag: Some("TRAVEL".into()), ..Default::default() });
        assert_eq!(by_tag[0].1.id, "rec-1");
        let by_profile = reopened.search(&KnowledgeQuery { profile: Some("experimental".into()), ..Default::default() });
        assert_eq!(by_profile.len(), 1);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn migration_keeps_v1_records_and_refuses_newer_schema() {
        let path = temp_file("migration");
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let legacy = Json::object(vec![
            ("schemaVersion", Json::Number(1.0)),
            ("records", Json::array(vec![Json::object(vec![
                ("id", Json::string("old-1")), ("kind", Json::string("user_note")),
                ("title", Json::string("Old note")), ("text", Json::string("kept")),
                ("tags", Json::array(vec![])), ("importance", Json::Number(1.0)),
                ("createdAt", Json::string("2027-01-01T00:00:00Z")),
                ("updatedAt", Json::string("2027-01-01T00:00:00Z")),
                ("disabled", Json::Bool(false)),
            ])])),
        ]);
        fs::write(&path, legacy.stringify()).unwrap();
        {
            let mut store = KnowledgeStore::open(&path).unwrap();
            assert_eq!(store.schema_version(), 2);
            assert_eq!(store.records().len(), 1);
            let migrated = store.record("old-1").unwrap();
            assert_eq!(migrated.title, "Old note");
            assert_eq!(migrated.profile, "production");
            assert_eq!(migrated.platform.as_deref(), Some("windows"));
            assert_eq!(migrated.schema_version, 2);
            assert!(migrated.approved_for_use);
            let _ = store.add_record(MemoryRecord::new("new-2", LocalMemoryKind::UserNote, "New", "after migration", "production")).unwrap();
        }
        let reopened = KnowledgeStore::open(&path).unwrap();
        assert_eq!(reopened.records().len(), 2, "migration must not drop old records");

        let future = Json::object(vec![("schemaVersion", Json::Number(99.0)), ("records", Json::array(vec![]))]);
        fs::write(&path, future.stringify()).unwrap();
        assert_eq!(KnowledgeStore::open(&path).unwrap_err(), KnowledgeStoreError::UnsupportedVersion(99));
        assert_eq!(fs::read_to_string(&path).unwrap(), future.stringify(), "refused open changes nothing");
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn promotion_keeps_history_and_experimental_cannot_write_production() {
        let path = temp_file("promote");
        let mut store = KnowledgeStore::open(&path).unwrap();
        store.set_active_profile("experimental").unwrap();
        assert_eq!(
            store.add_record(MemoryRecord::new("bad", LocalMemoryKind::UserNote, "Bad", "write production", "production")).unwrap_err(),
            KnowledgeStoreError::WriteIntoProductionRefused
        );
        store.add_record(MemoryRecord::new("exp", LocalMemoryKind::GoodStrategy, "Path", "open verify", "experimental")).unwrap();
        assert_eq!(store.promote("exp", |_| Some("need evidence".into())).unwrap_err(),
                   KnowledgeStoreError::PromotionCheckFailed("need evidence".into()));
        assert_eq!(store.record("exp").unwrap().profile, "experimental");
        let promoted = store.promote("exp", |_| None).unwrap();
        assert_eq!(promoted.profile, "production");
        assert_eq!(promoted.history.len(), 1);
        assert_eq!(promoted.history[0].profile, "experimental");
        assert_eq!(promoted.history[0].version, 1);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }
}
