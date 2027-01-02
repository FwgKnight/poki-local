//! Shared platform traits for the Windows and iOS editions: model store, diagnostics sink,
//! settings and platform capabilities. Unsupported capabilities return explicit errors and are
//! never reported as success.

use crate::inference::{InferenceError, ModelDescriptor};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlatformKind {
    Ios,
    Windows,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Capability {
    AppLaunch,
    ScreenCapture,
    AccessibilityInspection,
    InputExecution,
    DeviceInfo,
    FileAccess,
    Notifications,
    LocalStorage,
    ModelInference,
    ResourceMonitoring,
    SecureCredentialStorage,
}

impl Capability {
    pub const ALL: [Capability; 11] = [
        Capability::AppLaunch,
        Capability::ScreenCapture,
        Capability::AccessibilityInspection,
        Capability::InputExecution,
        Capability::DeviceInfo,
        Capability::FileAccess,
        Capability::Notifications,
        Capability::LocalStorage,
        Capability::ModelInference,
        Capability::ResourceMonitoring,
        Capability::SecureCredentialStorage,
    ];
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PlatformError {
    Unsupported(Capability),
    MissingPermission(Capability),
    Failed(&'static str),
}

impl std::fmt::Display for PlatformError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PlatformError::Unsupported(capability) => {
                write!(f, "capability not supported on this platform: {capability:?}")
            }
            PlatformError::MissingPermission(capability) => {
                write!(f, "permission missing for capability: {capability:?}")
            }
            PlatformError::Failed(why) => write!(f, "platform operation failed: {why}"),
        }
    }
}

impl std::error::Error for PlatformError {}

pub trait Platform {
    fn kind(&self) -> PlatformKind;
    fn supports(&self, capability: Capability) -> bool;

    /// Adapters implement real actions. The default explicitly fails: it never pretends an action
    /// was performed.
    fn perform(&self, capability: Capability) -> Result<(), PlatformError> {
        if self.supports(capability) {
            Err(PlatformError::Failed("capability has no adapter implementation yet"))
        } else {
            Err(PlatformError::Unsupported(capability))
        }
    }
}

// MARK: Model store

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredModel {
    pub id: String,
    pub revision: String,
    pub size_bytes: u64,
    pub verified: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StoreError {
    InvalidName(&'static str),
    NotFound(String),
    AlreadyInstalled(String),
    Storage(&'static str),
}

impl std::fmt::Display for StoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            StoreError::InvalidName(why) => write!(f, "invalid model name: {why}"),
            StoreError::NotFound(id) => write!(f, "model not found: {id}"),
            StoreError::AlreadyInstalled(id) => write!(f, "model already installed: {id}"),
            StoreError::Storage(why) => write!(f, "model storage error: {why}"),
        }
    }
}

impl std::error::Error for StoreError {}

/// Rejects path traversal and empty names before any file operation.
pub fn validate_model_id(id: &str) -> Result<(), StoreError> {
    if id.is_empty() {
        return Err(StoreError::InvalidName("empty"));
    }
    if id.contains('/') || id.contains('\\') || id.contains("..") || id.contains('\0') {
        return Err(StoreError::InvalidName("path separators and traversal are not allowed"));
    }
    if id.len() > 128 {
        return Err(StoreError::InvalidName("too long"));
    }
    Ok(())
}

pub trait ModelStore {
    fn list(&self) -> Vec<StoredModel>;
    fn inspect(&self, id: &str) -> Result<StoredModel, StoreError>;
    fn install(&mut self, model: StoredModel, files: &[(String, u64)]) -> Result<(), StoreError>;
    fn remove(&mut self, id: &str) -> Result<(), StoreError>;
    fn unload_provider(&mut self, _provider: &mut dyn crate::inference::InferenceProvider) -> Result<(), InferenceError> {
        Ok(())
    }
}

// MARK: Diagnostics sink

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiagnosticEvent {
    pub kind: String,
    pub stage: String,
    pub code: Option<String>,
    pub detail: String,
}

impl DiagnosticEvent {
    pub fn new(kind: &str, stage: &str, code: Option<&str>, detail: &str) -> Self {
        Self {
            kind: kind.to_string(),
            stage: stage.to_string(),
            code: code.map(|c| c.to_string()),
            detail: redact_diagnostic(detail),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DiagnosticsError {
    Storage(&'static str),
}

impl std::fmt::Display for DiagnosticsError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            DiagnosticsError::Storage(why) => write!(f, "diagnostics storage failed: {why}"),
        }
    }
}

impl std::error::Error for DiagnosticsError {}

pub trait DiagnosticsSink {
    fn record(&mut self, event: DiagnosticEvent) -> Result<(), DiagnosticsError>;
    fn recent(&self, limit: usize) -> Vec<DiagnosticEvent>;
}

/// Second defensive layer for diagnostic text. Removes refresh-token shapes and key=value secrets.
pub fn redact_diagnostic(text: &str) -> String {
    let mut words: Vec<String> = Vec::new();
    let raw: Vec<&str> = text.split_whitespace().collect();
    let mut index = 0;
    while index < raw.len() {
        let word = raw[index];
        let lower = word.to_lowercase();
        let flagged_key = ["token=", "secret=", "password=", "passcode=", "api_key=", "apikey=", "authorization:", "cookie:"]
            .iter()
            .any(|key| lower.contains(key));
        if flagged_key {
            if let Some(position) = word.find('=') {
                let (key, _) = word.split_at(position + 1);
                words.push(format!("{key}[redacted]"));
            } else {
                words.push("[redacted]".to_string());
            }
            index += 1;
            continue;
        }
        if lower == "bearer" && index + 1 < raw.len() {
            words.push(word.to_string());
            words.push("[redacted]".to_string());
            index += 2;
            continue;
        }
        if lower.starts_with("sk-") && word.len() >= 11 {
            words.push("[redacted]".to_string());
            index += 1;
            continue;
        }
        words.push(word.to_string());
        index += 1;
    }
    words.join(" ")
}

// MARK: Settings

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SettingValue {
    Bool(bool),
    Text(String),
    Integer(i64),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SettingsError {
    UnknownKey(String),
    WrongType(&'static str),
    Storage(&'static str),
}

impl std::fmt::Display for SettingsError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SettingsError::UnknownKey(key) => write!(f, "unknown setting: {key}"),
            SettingsError::WrongType(why) => write!(f, "wrong setting type: {why}"),
            SettingsError::Storage(why) => write!(f, "settings storage failed: {why}"),
        }
    }
}

impl std::error::Error for SettingsError {}

pub const DEFAULT_SETTING_KEYS: &[&str] = &[
    "local_only",
    "context_profile",
    "max_output_tokens",
    "diagnostics_enabled",
];

pub trait SettingsStore {
    fn allowed_keys(&self) -> &'static [&'static str];
    fn get(&self, key: &str) -> Result<Option<SettingValue>, SettingsError>;
    fn set(&mut self, key: &str, value: SettingValue) -> Result<(), SettingsError>;
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    #[derive(Default)]
    struct WindowsStubPlatform;
    impl Platform for WindowsStubPlatform {
        fn kind(&self) -> PlatformKind {
            PlatformKind::Windows
        }
        fn supports(&self, capability: Capability) -> bool {
            matches!(capability, Capability::DeviceInfo | Capability::LocalStorage)
        }
    }

    #[test]
    fn platform_reports_unsupported_and_never_fakes_success() {
        let platform = WindowsStubPlatform;
        assert_eq!(platform.kind(), PlatformKind::Windows);
        assert_eq!(platform.perform(Capability::AppLaunch), Err(PlatformError::Unsupported(Capability::AppLaunch)));
        assert_eq!(platform.perform(Capability::ScreenCapture), Err(PlatformError::Unsupported(Capability::ScreenCapture)));
        // Supported capability without an adapter is still an error, not Ok(()).
        assert_eq!(platform.perform(Capability::DeviceInfo), Err(PlatformError::Failed("capability has no adapter implementation yet")));
    }

    #[test]
    fn model_store_rejects_path_traversal_and_duplicates() {
        assert!(validate_model_id("qwen3-1.7b").is_ok());
        for bad in ["", "../x", "a/b", "a\\b", "a..b", "bad\0name"] {
            assert!(matches!(validate_model_id(bad), Err(StoreError::InvalidName(_))), "{bad}");
        }
        // Contract test with an in-memory store.
        #[derive(Default)]
        struct MemoryStore(HashMap<String, StoredModel>);
        impl ModelStore for MemoryStore {
            fn list(&self) -> Vec<StoredModel> {
                self.0.values().cloned().collect()
            }
            fn inspect(&self, id: &str) -> Result<StoredModel, StoreError> {
                self.0.get(id).cloned().ok_or_else(|| StoreError::NotFound(id.to_string()))
            }
            fn install(&mut self, model: StoredModel, files: &[(String, u64)]) -> Result<(), StoreError> {
                validate_model_id(&model.id)?;
                if self.0.contains_key(&model.id) {
                    return Err(StoreError::AlreadyInstalled(model.id));
                }
                let total: u64 = files.iter().map(|(_, size)| *size).sum();
                if files.is_empty() || total != model.size_bytes || !model.verified {
                    return Err(StoreError::Storage("incomplete or unverified model"));
                }
                self.0.insert(model.id.clone(), model);
                Ok(())
            }
            fn remove(&mut self, id: &str) -> Result<(), StoreError> {
                self.0.remove(id).map(|_| ()).ok_or_else(|| StoreError::NotFound(id.to_string()))
            }
        }
        let mut store = MemoryStore::default();
        let good = StoredModel { id: "qwen3".into(), revision: "rev".into(), size_bytes: 30, verified: true };
        store.install(good.clone(), &[("config.json".into(), 10), ("model.safetensors".into(), 20)]).unwrap();
        assert_eq!(store.inspect("qwen3"), Ok(good.clone()));
        assert_eq!(store.install(good.clone(), &[("a".into(), 30)]), Err(StoreError::AlreadyInstalled("qwen3".into())));
        assert_eq!(store.remove("missing"), Err(StoreError::NotFound("missing".into())));
        assert_eq!(store.remove("qwen3"), Ok(()));
        assert!(matches!(store.inspect("qwen3"), Err(StoreError::NotFound(_))));
        let unverified = StoredModel { id: "other".into(), revision: "r".into(), size_bytes: 10, verified: false };
        assert!(matches!(store.install(unverified, &[("a".into(), 10)]), Err(StoreError::Storage(_))));
    }

    #[test]
    fn diagnostics_sink_bounds_history_and_redacts() {
        #[derive(Default)]
        struct MemorySink(Vec<DiagnosticEvent>);
        impl DiagnosticsSink for MemorySink {
            fn record(&mut self, event: DiagnosticEvent) -> Result<(), DiagnosticsError> {
                self.0.push(event);
                if self.0.len() > 100 {
                    self.0.remove(0);
                }
                Ok(())
            }
            fn recent(&self, limit: usize) -> Vec<DiagnosticEvent> {
                let start = self.0.len().saturating_sub(limit);
                self.0[start..].to_vec()
            }
        }
        let mut sink = MemorySink::default();
        for i in 0..120 {
            sink.record(DiagnosticEvent::new("inference", "loading", None, &format!("step {i}"))).unwrap();
        }
        assert_eq!(sink.recent(200).len(), 100);
        assert_eq!(sink.recent(2).len(), 2);
        let event = DiagnosticEvent::new("error", "preflight", Some("memory_or_thermal_preflight"),
                                         "Authorization: Bearer abcdef123 token=xyz999 sk-1234567890abc");
        assert!(!event.detail.contains("abcdef123"));
        assert!(!event.detail.contains("xyz999"));
        assert!(!event.detail.contains("sk-1234567890abc"));
        assert!(event.detail.contains("[redacted]"));
    }

    #[test]
    fn settings_rejects_unknown_keys_and_wrong_types() {
        #[derive(Default)]
        struct MemorySettings(HashMap<String, SettingValue>);
        impl SettingsStore for MemorySettings {
            fn allowed_keys(&self) -> &'static [&'static str] {
                DEFAULT_SETTING_KEYS
            }
            fn get(&self, key: &str) -> Result<Option<SettingValue>, SettingsError> {
                Ok(self.0.get(key).cloned())
            }
            fn set(&mut self, key: &str, value: SettingValue) -> Result<(), SettingsError> {
                if !self.allowed_keys().contains(&key) {
                    return Err(SettingsError::UnknownKey(key.to_string()));
                }
                match (key, &value) {
                    ("local_only", SettingValue::Bool(_)) => {}
                    ("diagnostics_enabled", SettingValue::Bool(_)) => {}
                    ("context_profile", SettingValue::Text(text)) if ["minimal", "conservative", "balanced", "extended"].contains(&text.as_str()) => {}
                    ("max_output_tokens", SettingValue::Integer(n)) if (1..=4096).contains(n) => {}
                    _ => return Err(SettingsError::WrongType("value does not match setting type")),
                }
                self.0.insert(key.to_string(), value);
                Ok(())
            }
        }
        let mut settings = MemorySettings::default();
        assert_eq!(settings.get("local_only"), Ok(None));
        settings.set("local_only", SettingValue::Bool(true)).unwrap();
        assert_eq!(settings.get("local_only"), Ok(Some(SettingValue::Bool(true))));
        assert_eq!(settings.set("local_only", SettingValue::Text("yes".into())), Err(SettingsError::WrongType("value does not match setting type")));
        assert_eq!(settings.set("cloud_fallback", SettingValue::Bool(true)), Err(SettingsError::UnknownKey("cloud_fallback".into())));
        assert_eq!(settings.set("context_profile", SettingValue::Text("huge".into())), Err(SettingsError::WrongType("value does not match setting type")));
        assert_eq!(settings.set("context_profile", SettingValue::Text("minimal".into())), Ok(()));
        assert_eq!(settings.set("max_output_tokens", SettingValue::Integer(0)), Err(SettingsError::WrongType("value does not match setting type")));
    }
}
